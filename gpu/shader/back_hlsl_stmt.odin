package shader
import "core:fmt"
import "core:strings"

/*
Statement and function emission for the HLSL backend.

Everything that writes executable HLSL lives here: the function bodies in their
dependency order, the entry point wrapper with its IO structs, and one writer
per statement kind. The writers share a few conventions. Expressions that need
temporaries hoist them into the statement they belong to, every value a pointer
addresses is lowered to a buffer or a groupshared word plus a byte offset, and
diagnostics go through the emitter so emission stops as soon as the shader can
no longer be written.
*/

/*
Writes one indentation level per block depth.

Inputs:

- `sb`: builder receiving the indentation.
- `indent`: number of levels to write.
*/
hlsl_write_indent_n :: proc(sb: ^strings.Builder, indent: int) {
    // One level is four spaces for every statement written here.
    for _ in 0 ..< indent {
        strings.write_string(sb, "    ")
    }
}

/*
Emits the whole shader: preamble, helper functions, bodies and the entry point.

Regular functions are emitted in dependency order, so every callee is written
before the function that calls it, and the entry point wrapper is written last.

Inputs:

- `e`: emitter holding the scanned and validated module.
*/
hlsl_emit_shader :: proc(e: ^Hlsl_Emitter) {
    // Declarations first, because everything after them may reference them.
    hlsl_emit_preamble_declarations(e)
    if e.failed {
        return
    }
    hlsl_emit_helper_functions(e)
    if e.failed {
        return
    }

    order: [dynamic]Ir_Function_Handle
    order.allocator = context.temp_allocator
    state := make([]u8, len(e.m.functions), context.temp_allocator)
    for fh in e.reachable_order {
        // Functions are emitted after the functions they call.
        hlsl_function_emit_order_dfs(e, fh, state, &order)
        if e.failed {
            return
        }
    }
    for fh in order {
        hlsl_emit_regular_function(e, fh)
        if e.failed {
            return
        }
    }
    // The entry wrapper comes last, after the functions it calls.
    hlsl_emit_entry_main(e)
}

/*
Appends one function to the emission order after its callees.

The state array detects recursion, and a callee that is itself an entry point is
rejected, because HLSL cannot call an entry point from another function.

Inputs:

- `e`: emitter holding the call graph.
- `fh`: function to order.
- `state`: per-function walk state (0 unvisited, 1 in progress, 2 ordered).
- `order`: list the function is appended to after its callees.
*/
hlsl_function_emit_order_dfs :: proc(
    e: ^Hlsl_Emitter,
    fh: Ir_Function_Handle,
    state: []u8,
    order: ^[dynamic]Ir_Function_Handle,
) {
    if e.failed || int(fh) >= len(e.m.functions) {
        return
    }
    // The entry point itself is written by its own wrapper.
    if fh == e.entry_fn_id {
        return
    }
    if e.is_entry_fn[fh] {
        hlsl_emit_error(
            e,
            e.m.functions[int(fh)].span,
            "calling an entry point from another shader function is not supported",
        )
        return
    }
    if state[int(fh)] == 2 {
        return
    }
    // Still open, so the call graph has a cycle.
    if state[int(fh)] == 1 {
        hlsl_emit_error(
            e,
            e.m.functions[int(fh)].span,
            "recursive function calls are not supported in HLSL",
        )
        return
    }
    state[int(fh)] = 1
    if edges, has := e.callees[fh]; has {
        for callee in edges {
            hlsl_function_emit_order_dfs(e, callee, state, order)
            if e.failed {
                return
            }
        }
    }
    state[int(fh)] = 2
    // A function is ordered once every callee is.
    append(order, fh)
}

/*
Returns the HLSL parameter names of a function.

Inputs:

- `e`: emitter owning the temporary allocator.
- `fn`: function whose parameters are named.

Returns:

- One name per parameter, in declaration order.
*/
hlsl_build_arg_names :: proc(e: ^Hlsl_Emitter, fn: ^Ir_Function) -> []string {
    names := make([]string, len(fn.arguments), context.temp_allocator)
    for arg, i in fn.arguments {
        // Parameter names follow the WGSL argument names.
        names[i] = hlsl_arg_name(i, arg.name)
    }
    return names
}

/*
Writes the return type of a regular function.

Inputs:

- `e`: emitter holding the module and the builder.
- `fn`: function being emitted.

Returns:

- True when the return type was written, false after a diagnostic.
*/
hlsl_emit_function_return_type :: proc(e: ^Hlsl_Emitter, fn: ^Ir_Function) -> bool {
    if result, has := fn.result.?; has {
        return hlsl_write_return_type(e, e.sb, result.ty)
    }
    // A function without a result returns nothing.
    strings.write_string(e.sb, "void")
    return true
}

/*
Writes the parameter list of one function variant.

Pointers have no HLSL equivalent, so each one is lowered: a workgroup pointer
becomes the offset of its flat groupshared slot, a storage pointer becomes the
buffer plus offset pair of the variant's class, and any other pointer passes
its pointee as `in` or `inout`.

Inputs:

- `e`: emitter holding the module and the names of the current variant.
- `fh`: function handle; unused, kept for symmetry with the caller.
- `fn`: function whose parameters are written.
- `arg_names`: HLSL name of each parameter.

Returns:

- True when the parameter list was written, false after a diagnostic.
*/
hlsl_emit_function_parameters :: proc(
    e: ^Hlsl_Emitter,
    fh: Ir_Function_Handle,
    fn: ^Ir_Function,
    arg_names: []string,
) -> bool {
    sb := e.sb
    first := true
    _ = fh
    for arg, i in fn.arguments {
        if !first {
            strings.write_string(sb, ", ")
        }
        first = false

        #partial switch inner in ir_type_get(e.m, arg.ty).inner {
        case Ir_Pointer_Type:
            // A workgroup pointer becomes the offset of its groupshared slot.
            if inner.address_space == .Work_Group && e.workgroup_flat {
                off_name := i < len(e.cur_workgroup_off_names) ? e.cur_workgroup_off_names[i] : ""
                if len(off_name) == 0 {
                    hlsl_emit_error(
                        e,
                        arg.span,
                        "internal error: missing workgroup pointer parameter name",
                    )
                    return false
                }
                strings.write_string(sb, "uint ")
                strings.write_string(sb, off_name)
                continue
            }
            // A storage pointer becomes the buffer plus offset pair of the variant.
            if inner.address_space == .Storage {
                class: u8 = 't'
                if i < len(e.cur_storage_arg_classes) {
                    class = e.cur_storage_arg_classes[i]
                }
                buf_name := i < len(e.cur_storage_buf_names) ? e.cur_storage_buf_names[i] : ""
                off_name := i < len(e.cur_storage_off_names) ? e.cur_storage_off_names[i] : ""
                if len(buf_name) == 0 || len(off_name) == 0 {
                    hlsl_emit_error(
                        e,
                        arg.span,
                        "internal error: missing storage pointer parameter names",
                    )
                    return false
                }
                strings.write_string(
                    sb,
                    class == 'u' ? "RWByteAddressBuffer " : "ByteAddressBuffer ",
                )
                strings.write_string(sb, buf_name)
                strings.write_string(sb, ", uint ")
                strings.write_string(sb, off_name)
                continue
            }
            // A local pointer keeps its pointee, passed in or inout.
            if inner.access == .Read {
                strings.write_string(sb, "in ")
            } else {
                strings.write_string(sb, "inout ")
            }
            if !hlsl_write_type_decl(e, sb, inner.base, arg_names[i]) {
                return false
            }
        case Ir_Image_Type:
            if inner.class == .External {
                base := arg_names[i]
                fmt.sbprintf(
                    sb,
                    "Texture2D<float4> %s, Texture2D<float4> %s, Texture2D<float4> %s, %s %s",
                    hlsl_external_texture_arg_plane_name(base, 0),
                    hlsl_external_texture_arg_plane_name(base, 1),
                    hlsl_external_texture_arg_plane_name(base, 2),
                    EXTERNAL_TEXTURE_PARAMS_TYPE,
                    hlsl_external_texture_arg_params_name(base),
                )
                continue
            }
            if !hlsl_write_image_type(e, sb, inner, arg.span) {
                return false
            }
            strings.write_byte(sb, ' ')
            strings.write_string(sb, arg_names[i])
        case Ir_Sampler_Type:
            strings.write_string(sb, hlsl_write_sampler_state_type(inner.comparison))
            strings.write_byte(sb, ' ')
            strings.write_string(sb, arg_names[i])
        case:
            if !hlsl_write_type_decl(e, sb, arg.ty, arg_names[i]) {
                return false
            }
        }
    }
    return true
}

/*
Writes one variant of a regular function.

Locals are zero-initialized at the top of the body, matching WGSL, and a path
that falls off the end of a value-returning function returns a zero value, so
the generated HLSL compiles.

Inputs:

- `e`: emitter holding the current variant names and the builder.
- `fh`: function handle used to build the function name.
- `fn`: function being emitted.
*/
hlsl_emit_regular_function_variant :: proc(
    e: ^Hlsl_Emitter,
    fh: Ir_Function_Handle,
    fn: ^Ir_Function,
) {
    e.call_results = make(map[Ir_Expr_Handle]string, context.temp_allocator)
    sb := e.sb
    if !hlsl_emit_function_return_type(e, fn) {
        return
    }
    strings.write_byte(sb, ' ')
    strings.write_string(sb, e.function_names[fh])
    strings.write_byte(sb, '(')
    if !hlsl_emit_function_parameters(e, fh, fn, e.cur_arg_names) {
        return
    }
    strings.write_string(sb, ") {\n")

    for lh in fn.locals {
        if int(lh) >= len(e.m.locals) {
            continue
        }
        info := e.m.locals[int(lh)]
        hlsl_write_indent_n(sb, 1)
        if !hlsl_write_type_decl(e, sb, info.ty, hlsl_local_name(e, lh)) {
            return
        }
        strings.write_string(sb, " = ")
        if !hlsl_write_zero_value(e, sb, info.ty) {
            return
        }
        strings.write_string(sb, ";\n")
    }

    if !hlsl_emit_stmt_list(e, fn.body, 1) {
        return
    }
    if e.failed {
        return
    }
    // A path that falls off the end still has to return a value.
    if e.cur_has_return {
        needs_tail := len(fn.body) == 0
        if !needs_tail {
            last := ir_statement_get(e.m, fn.body[len(fn.body) - 1])
            _, is_return := last.kind.(Ir_Stmt_Return)
            needs_tail = !is_return
        }
        if needs_tail {
            hlsl_write_indent_n(sb, 1)
            strings.write_string(sb, "return ")
            if !hlsl_write_zero_value(e, sb, e.cur_ret_ty) {
                return
            }
            strings.write_string(sb, ";\n")
        }
    }
    strings.write_string(sb, "}\n\n")
}

/*
Emits every variant of one regular function.

A function with storage pointer parameters is emitted once per distinct
combination of buffer classes its call sites need, because each variant takes a
`ByteAddressBuffer` or a `RWByteAddressBuffer` per parameter.

Inputs:

- `e`: emitter holding the module, the names and the parameter class masks.
- `fh`: handle of the function to emit.
*/
hlsl_emit_regular_function :: proc(e: ^Hlsl_Emitter, fh: Ir_Function_Handle) {
    if e.failed || int(fh) >= len(e.m.functions) {
        return
    }
    fn := &e.m.functions[int(fh)]
    e.cur_fn = fn
    e.cur_fn_id = fh
    e.cur_is_entry = false
    e.cur_has_return = fn.result != nil
    e.cur_ret_ty = Ir_Type_Handle(0xFFFF_FFFF)
    if result, has := fn.result.?; has {
        e.cur_ret_ty = result.ty
    }
    e.cur_arg_names = hlsl_build_arg_names(e, fn)

    workgroup_off_names := make([]string, len(fn.arguments), context.temp_allocator)
    // Workgroup pointer parameters take a `uint` offset inside the variant.
    if e.workgroup_flat {
        for arg, i in fn.arguments {
            if ptr, is_ptr := ir_type_get(e.m, arg.ty).inner.(Ir_Pointer_Type);
               is_ptr && ptr.address_space == .Work_Group {
                workgroup_off_names[i] = fmt.aprintf(
                    "%s_off",
                    e.cur_arg_names[i],
                    allocator = context.temp_allocator,
                )
            }
        }
    }
    e.cur_workgroup_off_names = workgroup_off_names

    storage_indices: [dynamic]int
    storage_indices.allocator = context.temp_allocator
    for arg, i in fn.arguments {
        if ptr, is_ptr := ir_type_get(e.m, arg.ty).inner.(Ir_Pointer_Type);
           is_ptr && ptr.address_space == .Storage {
            append(&storage_indices, i)
        }
    }
    variant_count := 1
    for idx in storage_indices {
        mask := e.storage_param_masks[hlsl_storage_param_key(fh, u32(idx))]
        if mask == 0 {
            mask = 3
        }
        choices := (mask & 1 != 0 ? 1 : 0) + (mask & 2 != 0 ? 1 : 0)
        variant_count *= max(choices, 1)
    }
    // One variant per buffer class combination, capped to stay readable.
    if variant_count > 32 {
        hlsl_emit_unsupported(
            e,
            fn.span,
            "HLSL storage pointer parameters require too many buffer-type overload variants (%d)",
            variant_count,
        )
        return
    }

    for combo in 0 ..< variant_count {
        classes := make([]u8, len(fn.arguments), context.temp_allocator)
        buf_names := make([]string, len(fn.arguments), context.temp_allocator)
        off_names := make([]string, len(fn.arguments), context.temp_allocator)
        remaining := combo
        for idx in storage_indices {
            mask := e.storage_param_masks[hlsl_storage_param_key(fh, u32(idx))]
            if mask == 0 {
                mask = 3
            }
            options: [2]u8
            option_count := 0
            if mask & 1 != 0 {
                options[option_count] = 't'
                option_count += 1
            }
            if mask & 2 != 0 {
                options[option_count] = 'u'
                option_count += 1
            }
            if option_count == 0 {
                options[0] = 'u'
                option_count = 1
            }
            pick := remaining % option_count
            remaining /= option_count
            classes[idx] = options[pick]
            original := e.cur_arg_names[idx]
            buf_names[idx] = fmt.aprintf("%s_buf", original, allocator = context.temp_allocator)
            off_names[idx] = fmt.aprintf("%s_off", original, allocator = context.temp_allocator)
        }
        e.cur_storage_arg_classes = classes
        e.cur_storage_buf_names = buf_names
        e.cur_storage_off_names = off_names
        hlsl_emit_regular_function_variant(e, fh, fn)
        if e.failed {
            return
        }
    }
}

/*
Builds the IO struct field name of one entry point IO path.

Inputs:

- `prefix`: `oda_in` or `oda_out`, depending on the direction.
- `path`: dotted path of the value inside the entry point signature.

Returns:

- The field name, allocated with the temporary allocator.
*/
hlsl_io_field_name :: proc(prefix, path: string) -> string {
    // The prefix keeps input and output fields apart.
    return fmt.aprintf("%s_%s", prefix, path, allocator = context.temp_allocator)
}

/*
Reports whether an entry point IO binding becomes a struct field.

The builtins the wrapper rebuilds from other system values carry no field of
their own.

Inputs:

- `e`: emitter holding the module; unused, kept for the shared signature.
- `binding`: binding of one entry point IO value.

Returns:

- True when the value needs a field in `oda_ep_in` or `oda_ep_out`.
*/
hlsl_entry_io_needs_field :: proc(e: ^Hlsl_Emitter, binding: Maybe(Ir_Io_Binding)) -> bool {
    if b, has := binding.?; has {
        // Builtins the wrapper recomputes carry no field of their own.
        if bi, is_builtin := b.(Ir_Io_Builtin); is_builtin {
            return(
                bi.builtin != .Num_Workgroups &&
                bi.builtin != .Workgroup_Index &&
                bi.builtin != .Global_Invocation_Index \
            )
        }
        return true
    }
    return false
}

/*
One array dimension of a workgroup variable being zero-initialized.

The index name is allocated while walking the type and reused when the leaf
loop reconstructs the dimension index from the flattened element index.
*/
Hlsl_Workgroup_Zero_Dim :: struct {
    index: string,
    count: u32,
}

/*
Writes assignments that zero one workgroup memory lvalue in place.

Aggregate zero constructors return whole arrays and structs by value, which
makes FXC allocate a temp array sized like the workgroup array per thread.
Zeroing through typed lvalue assignments instead keeps the generated shader
within normal register limits. The strategy mirrors Naga's HLSL
`write_compute_workgroup_init` and Tint's `ZeroInitWorkgroupMemory` transform:
all array dimensions are flattened into one leaf-element count distributed
across the workgroup by linear local index, and nested indices are rebuilt
from that flat index. Non-array leaves are written by thread 0 so no two
invocations race on the same groupshared slot. The `[loop]` attribute keeps
DXC from expanding a large initialization loop during optimization.

Inputs:

- `e`: emitter holding the module types and global names.
- `sb`: builder receiving the generated statements.
- `lvalue`: HLSL lvalue naming the workgroup variable or element to clear.
- `ty`: WGSL type of the lvalue.
- `indent`: indentation level for emitted statements.
- `threads`: linear workgroup thread count.
- `dimensions`: active array dimensions from the enclosing lvalue chain.

Returns:

- True when the statements were written, false on an unsupported type.
*/
hlsl_write_workgroup_zero_lvalue :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    lvalue: string,
    ty: Ir_Type_Handle,
    indent: int,
    threads: u32,
    dimensions: ^[dynamic]Hlsl_Workgroup_Zero_Dim,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    case Ir_Array_Type:
        count, ok := hlsl_array_count(e.m, ty)
        if !ok || count == 0 {
            hlsl_emit_unsupported(
                e,
                t.span,
                "HLSL cannot zero-initialize this workgroup array",
            )
            return false
        }
        zero_index := hlsl_fresh_temp(e, "oda_zero_i_")
        append(dimensions, Hlsl_Workgroup_Zero_Dim{index = zero_index, count = count})
        element_lvalue := fmt.tprintf("%s[%s]", lvalue, zero_index)
        ok = hlsl_write_workgroup_zero_lvalue(
            e,
            sb,
            element_lvalue,
            inner.base,
            indent,
            threads,
            dimensions,
        )
        pop(dimensions)
        return ok
    case Ir_Struct_Type:
        hlsl_ensure_struct_names(e, ty)
        for member, i in inner.members {
            member_lvalue := fmt.tprintf(
                "%s.%s",
                lvalue,
                hlsl_struct_field_name(e, ty, i),
            )
            if !hlsl_write_workgroup_zero_lvalue(
                e,
                sb,
                member_lvalue,
                member.ty,
                indent,
                threads,
                dimensions,
            ) {
                return false
            }
        }
        return true
    }
    if len(dimensions) > 0 {
        total: u32 = 1
        for dim in dimensions^ {
            total *= dim.count
        }
        flat_index := hlsl_fresh_temp(e, "oda_zero_flat_")
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "[loop]\n")
        hlsl_write_indent_n(sb, indent)
        fmt.sbprintf(sb, "for (uint %s = ", flat_index)
        strings.write_string(sb, e.workgroup_index_field)
        fmt.sbprintf(sb, "; %s < %du; %s += %du", flat_index, total, flat_index, threads)
        strings.write_string(sb, ") {\n")
        stride := total
        for dim, i in dimensions^ {
            stride /= dim.count
            value := flat_index
            if stride != 1 {
                value = fmt.tprintf("%s / %du", flat_index, stride)
            }
            if i != 0 {
                if stride != 1 {
                    value = fmt.tprintf("(%s)", value)
                }
                value = fmt.tprintf("%s %% %du", value, dim.count)
            }
            hlsl_write_indent_n(sb, indent + 1)
            fmt.sbprintf(sb, "uint %s = %s;\n", dim.index, value)
        }
        hlsl_write_indent_n(sb, indent + 1)
        strings.write_string(sb, lvalue)
        strings.write_string(sb, " = ")
        if !hlsl_write_zero_value(e, sb, ty) {
            return false
        }
        strings.write_string(sb, ";\n")
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    }
    // A non-array top-level value is written by thread 0 only, so no two
    // invocations race on the same groupshared slot.
    hlsl_write_indent_n(sb, indent)
    fmt.sbprintf(sb, "if (%s == 0u) {{\n", e.workgroup_index_field)
    hlsl_write_indent_n(sb, indent + 1)
    strings.write_string(sb, lvalue)
    strings.write_string(sb, " = ")
    if !hlsl_write_zero_value(e, sb, ty) {
        return false
    }
    strings.write_string(sb, ";\n")
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

/*
Reports whether the entry point has to zero its workgroup memory.

Inputs:

- `e`: emitter holding the entry point stage and the used globals.

Returns:

- True for a compute entry point that uses workgroup memory.
*/
hlsl_entry_needs_workgroup_init :: proc(e: ^Hlsl_Emitter) -> bool {
    // Only compute shaders own workgroup memory.
    if e.ep.stage != .Compute {
        return false
    }
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        // One used workgroup global is enough to need the initialization.
        if e.used_globals[gh] && e.m.globals[i].address_space == .Work_Group {
            return true
        }
    }
    return false
}

/*
Reports whether the entry wrapper needs an input struct parameter.

Inputs:

- `e`: emitter holding the entry point and the linear index flags.

Returns:

- True when an input value, a synthetic index or the workgroup initialization
  needs the `oda_ep_in` parameter.
*/
hlsl_entry_has_input_fields :: proc(e: ^Hlsl_Emitter) -> bool {
    if hlsl_entry_needs_workgroup_init(e) {
        return true
    }
    if e.need_linear_workgroup_index || e.need_linear_global_index {
        return true
    }
    // A bound argument or a struct argument needs a field.
    for arg in e.entry_fn.arguments {
        if hlsl_entry_io_needs_field(e, arg.binding) {
            // A leaf binding; argument binding covers simple/struct-bound args.
            return true
        }
        if _, is_struct := ir_type_get(e.m, arg.ty).inner.(Ir_Struct_Type); is_struct {
            return true
        }
    }
    return false
}

/*
Returns the HLSL semantic of one entry point IO binding.

Inputs:

- `e`: emitter holding the entry point stage.
- `ty`: type of the value; unused, kept for the shared signature.
- `binding`: binding to spell.
- `is_output`: true when the binding belongs to the entry point result.

Returns:

- The semantic name and true, or an empty string and false when the binding has
  no HLSL semantic.
*/
hlsl_write_io_semantic :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Ir_Io_Binding,
    is_output: bool,
) -> (
    semantic: string,
    ok: bool,
) {
    stage := e.ep.stage
    #partial switch b in binding {
    case Ir_Io_Location:
        // Fragment outputs are render targets; every other location is a texcoord.
        if stage == .Fragment && is_output {
            return fmt.aprintf("SV_Target%d", b.location, allocator = context.temp_allocator), true
        }
        return fmt.aprintf("TEXCOORD%d", b.location, allocator = context.temp_allocator), true
    case Ir_Io_Builtin:
        #partial switch b.builtin {
        case .Vertex_Index:
            return "SV_VertexID", true
        case .Instance_Index:
            return "SV_InstanceID", true
        case .Position:
            return "SV_Position", true
        case .Frag_Depth:
            #partial switch b.depth_mode {
            case .Greater:
                return "SV_DepthGreaterEqual", true
            case .Less:
                return "SV_DepthLessEqual", true
            }
            return "SV_Depth", true
        case .Front_Facing:
            return "SV_IsFrontFace", true
        case .Sample_Index:
            return "SV_SampleIndex", true
        case .Sample_Mask:
            if is_output {
                return "SV_SampleMask", true
            }
            return "SV_Coverage", true
        case .Frag_Coord:
            return "SV_Position", true
        case .Global_Invocation_Id:
            return "SV_DispatchThreadID", true
        case .Local_Invocation_Id:
            return "SV_GroupThreadID", true
        case .Local_Invocation_Index:
            return "SV_GroupIndex", true
        case .Workgroup_Id:
            return "SV_GroupID", true
        case .Num_Workgroups:
            return "", true
        case:
            return "", false
        }
    }
    return "", false
}

/*
Returns the interpolation qualifiers of one entry point IO binding.

Only values passed between the vertex and fragment stages are qualified:
`nointerpolation` for values HLSL cannot interpolate, plus the centroid or
sample qualifiers the WGSL interpolation attribute asks for.

Inputs:

- `e`: emitter holding the module.
- `ty`: type of the value.
- `binding`: binding of the value.
- `stage`: entry point stage.
- `is_output`: true for the entry point result.

Returns:

- The qualifier text including its trailing space, or an empty string.
*/
hlsl_write_io_qualifiers :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Ir_Io_Binding,
    stage: Ir_Shader_Stage,
    is_output: bool,
) -> string {
    // Only values passed between the vertex and fragment stages interpolate.
    if stage == .Compute || stage == .Vertex && is_output == false {
        return ""
    }
    bi, is_loc := binding.(Ir_Io_Location)
    if !is_loc {
        return ""
    }
    if !((stage == .Vertex && is_output) || (stage == .Fragment && !is_output)) {
        return ""
    }
    // Integer and bool values cannot be interpolated at all.
    flat := hlsl_is_flat_io_type(e, ty)
    if interp, has_interp := bi.interpolation.?; has_interp {
        if interp.type == .Flat {
            flat = true
        }
    }
    if flat {
        return "nointerpolation "
    }
    qual := ""
    if interp, has_interp := bi.interpolation.?; has_interp {
        if interp.type == .Linear {
            qual = "noperspective "
        }
        #partial switch interp.sampling {
        case .Centroid:
            qual = strings.concatenate({qual, "centroid "})
        case .Sample:
            qual = strings.concatenate({qual, "sample "})
        case:
        }
    }
    if len(qual) == 0 {
        return ""
    }
    return qual
}

/*
Returns the element count of a WGSL clip-distance array type.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect.

Returns:

- The element count (1..8) and true for `array<f32, N>`, or (0, false)
  otherwise.
*/
hlsl_clip_distance_count :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> (u32, bool) {
    if int(ty) >= len(m.types) {
        return 0, false
    }
    arr, is_arr := ir_type_get(m, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return 0, false
    }
    base, is_scalar := ir_type_get(m, arr.base).inner.(Ir_Scalar_Type)
    if !is_scalar || base.kind != .F32 {
        return 0, false
    }
    size, is_const := arr.size.(Ir_Array_Const)
    if !is_const || size.count < 1 || size.count > 8 {
        return 0, false
    }
    return size.count, true
}

/*
Returns the HLSL field name of one split clip-distance output chunk.

Inputs:

- `is_output`: direction of the IO field (clip distances are output-only).
- `path`: entry point IO path of the clip-distance array.
- `chunk`: chunk index (0 for distances 0..3, 1 for distances 4..7).

Returns:

- The generated field name allocated with the temporary allocator.
*/
hlsl_clip_distance_field_name :: proc(
    is_output: bool,
    path: string,
    chunk: int,
) -> string {
    prefix := is_output ? "oda_out" : "oda_in"
    base := hlsl_io_field_name(prefix, path)
    return fmt.aprintf("%s_clip%d", base, chunk, allocator = context.temp_allocator)
}

/*
Writes the HLSL type of one clip-distance chunk.

Inputs:

- `sb`: builder receiving the type name.
- `count`: chunk component count (1..4).

Returns:

- False when the vector type name cannot be spelled.
*/
hlsl_write_clip_distance_chunk_type :: proc(sb: ^strings.Builder, count: u32) -> bool {
    if count == 1 {
        strings.write_string(sb, "float")
        return true
    }
    return hlsl_write_vector_type_name(sb, .F32, u8(count))
}

/*
Emits the HLSL output fields for a WGSL `clip_distances` builtin.

Like Tint's HLSL shader-IO pass, the WGSL `array<f32, N>` is split into one or
two fields: `SV_ClipDistance0` carries elements 0..3 (as `float`..`float4`) and
`SV_ClipDistance1` carries elements 4..7 when present.

Inputs:

- `e`: emitter holding the module.
- `sb`: builder receiving the field declarations.
- `ty`: WGSL array type of the clip distances.
- `path`: entry point IO path used to name the fields.

Returns:

- True when the fields were written, false after a diagnostic.
*/
hlsl_emit_clip_distance_fields :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
    path: string,
) -> bool {
    count, ok := hlsl_clip_distance_count(e.m, ty)
    if !ok {
        hlsl_emit_unsupported(
            e,
            ir_type_get(e.m, ty).span,
            "HLSL clip_distances must be a fixed array<f32, 1..8>",
        )
        return false
    }
    chunks := 1 if count <= 4 else 2
    for chunk in 0 ..< chunks {
        size: u32
        if chunk == 0 {
            size = min(count, 4)
        } else {
            size = count - 4
        }
        field := hlsl_clip_distance_field_name(true, path, chunk)
        strings.write_string(sb, "    ")
        if !hlsl_write_clip_distance_chunk_type(sb, size) {
            return false
        }
        strings.write_byte(sb, ' ')
        strings.write_string(sb, field)
        fmt.sbprintf(sb, " : SV_ClipDistance%d;\n", chunk)
    }
    return true
}

/*
Writes one field of an entry point IO struct.

A builtin uses the fixed HLSL type of its system value, a location uses the
WGSL value type, and the field carries the semantic that binds it.

Inputs:

- `e`: emitter holding the entry point stage.
- `sb`: builder receiving the field.
- `ty`: type of the value.
- `binding`: binding of the value.
- `path`: IO path that names the field.
- `is_output`: true when the field belongs to the result struct.

Returns:

- True when the field was written, false when the binding needs no field or a
  diagnostic was recorded.
*/
hlsl_emit_io_struct_field :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
    binding: Ir_Io_Binding,
    path: string,
    is_output: bool,
) -> bool {
    if !hlsl_entry_io_needs_field(e, binding) {
        return false
    }
    // Clip distances expand into one or two output fields with SV_ClipDistance.
    if bi, is_builtin := binding.(Ir_Io_Builtin);
       is_builtin && bi.builtin == .Clip_Distances {
        if !is_output {
            hlsl_emit_unsupported(
                e,
                e.ep.span,
                "HLSL supports clip distances only as a vertex shader output",
            )
            return false
        }
        return hlsl_emit_clip_distance_fields(e, sb, ty, path)
    }
    // A binding without a semantic has no place in the struct.
    semantic, sem_ok := hlsl_write_io_semantic(e, ty, binding, is_output)
    if !sem_ok {
        hlsl_emit_unsupported(e, e.ep.span, "unsupported HLSL entry point IO binding")
        return false
    }
    qual := hlsl_write_io_qualifiers(e, ty, binding, e.ep.stage, is_output)
    field := hlsl_io_field_name(is_output ? "oda_out" : "oda_in", path)
    strings.write_string(sb, "    ")
    strings.write_string(sb, qual)
    #partial switch bi in binding {
    case Ir_Io_Location:
        if !hlsl_write_type_decl(e, sb, ty, field) {
            return false
        }
    case Ir_Io_Builtin:
        #partial switch bi.builtin {
        // Each builtin has the fixed type of its system value.
        case .Vertex_Index, .Instance_Index, .Sample_Index, .Sample_Mask:
            strings.write_string(sb, "uint ")
            strings.write_string(sb, field)
        case .Front_Facing:
            strings.write_string(sb, "bool ")
            strings.write_string(sb, field)
        case .Position, .Frag_Coord:
            strings.write_string(sb, "float4 ")
            strings.write_string(sb, field)
        case .Frag_Depth:
            strings.write_string(sb, "float ")
            strings.write_string(sb, field)
        case .Global_Invocation_Id, .Local_Invocation_Id, .Workgroup_Id:
            if !hlsl_write_type_decl(e, sb, ty, field) {
                return false
            }
        case .Local_Invocation_Index:
            strings.write_string(sb, "uint ")
            strings.write_string(sb, field)
        case:
            hlsl_emit_unsupported(e, e.ep.span, "unsupported HLSL entry point builtin")
            return false
        }
    }
    fmt.sbprintf(sb, " : %s;\n", semantic)
    return true
}

/*
One field of an entry point IO struct before it is written.

The fields are collected from the entry point signature and sorted before
emission, so the order does not depend on the order the values appear in.
*/
Hlsl_IO_Struct_Field :: struct {
    // Type of the value the field carries.
    ty:      Ir_Type_Handle,
    // Binding that decides the semantic and the field type.
    binding: Ir_Io_Binding,
    // IO path of the value, used to build the field name.
    path:    string,
    // True when the field is a builtin rather than a location.
    builtin: bool,
    // Sort key: shader location, or the builtin index for builtins.
    order:   u32,
}

/*
Orders two IO struct fields for emission.

Inputs:

- `a`: first field to compare.
- `b`: second field to compare.

Returns:

- True when `a` is emitted before `b`.
*/
hlsl_io_field_less :: proc(a, b: Hlsl_IO_Struct_Field) -> bool {
    // User locations come first, builtins follow.
    if a.builtin != b.builtin {
        return !a.builtin
    }
    return a.order < b.order
}

/*
Collects every leaf IO field of one entry point value.

A value bound by location or builtin becomes one field, while a struct value
contributes the fields of its members, each with the path of the member.

Inputs:

- `e`: emitter holding the module.
- `ty`: type of the value.
- `binding`: binding of the value, if it has one.
- `path`: IO path of the value.
- `fields`: list the collected fields are appended to.

Returns:

- True when the value was collected, false when it has no binding HLSL can
  express.
*/
hlsl_collect_io_struct_fields :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    path: string,
    fields: ^[dynamic]Hlsl_IO_Struct_Field,
) -> bool {
    if b, has := binding.?; has {
        // A binding the wrapper recomputes contributes no field.
        if !hlsl_entry_io_needs_field(e, binding) {
            return true
        }
        // The sort key is the location, or the builtin index for builtins.
        builtin := false
        order: u32
        #partial switch bi in b {
        case Ir_Io_Location:
            order = bi.location
        case Ir_Io_Builtin:
            builtin = true
            order = u32(bi.builtin)
        }
        append(fields, Hlsl_IO_Struct_Field {
            ty      = ty,
            binding = b,
            path    = path,
            builtin = builtin,
            order   = order,
        })
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    if st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); is_struct {
        for member, i in st.members {
            child_path := fmt.aprintf("%s_%d", path, i, allocator = context.temp_allocator)
            if !hlsl_collect_io_struct_fields(e, member.ty, member.binding, child_path, fields) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Writes the IO struct fields in their final register order.

Locations come first in ascending shader location and the builtins follow, so
the vertex output and the fragment input of the same value share one register.

Inputs:

- `e`: emitter holding the entry point stage.
- `sb`: builder receiving the fields.
- `fields`: fields to sort and write.
- `is_output`: true when the fields belong to the result struct.

Returns:

- True when every field was written, false after a diagnostic.
*/
hlsl_emit_sorted_io_fields :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    fields: []Hlsl_IO_Struct_Field,
    is_output: bool,
) -> bool {
    // Vertex outputs and fragment inputs must assign matching hardware
    // registers. HLSL assigns registers in declaration order, so emit user
    // locations (sorted ascending) before built-ins on both sides. This
    // mirrors Naga/Tint and avoids D3D11 stage-linkage register mismatches.
    ordered := make([]Hlsl_IO_Struct_Field, len(fields), context.temp_allocator)
    copy(ordered, fields)
    for i in 1 ..< len(ordered) {
        key := ordered[i]
        j := i
        for j > 0 && hlsl_io_field_less(key, ordered[j - 1]) {
            ordered[j] = ordered[j - 1]
            j -= 1
        }
        ordered[j] = key
    }
    for field in ordered {
        if !hlsl_emit_io_struct_field(e, sb, field.ty, field.binding, field.path, is_output) {
            return false
        }
    }
    return true
}

/*
Emits the `oda_ep_in` and `oda_ep_out` structs of the entry wrapper.

The input struct also declares the synthetic fields the wrapper needs:
`SV_GroupIndex` when workgroup memory has to be initialized, and the linear
indices when the shader uses `workgroup_index` or `global_invocation_index`.

Inputs:

- `e`: emitter holding the entry point and the collected IO information.
*/
hlsl_emit_entry_io_structs :: proc(e: ^Hlsl_Emitter) {
    fn := e.entry_fn
    in_sb := strings.builder_make(context.temp_allocator)
    in_fields: [dynamic]Hlsl_IO_Struct_Field
    in_fields.allocator = context.temp_allocator
    for arg, i in fn.arguments {
        path := fmt.aprintf("%d", i, allocator = context.temp_allocator)
        if _, has := arg.binding.?; has {
            if !hlsl_collect_io_struct_fields(e, arg.ty, arg.binding, path, &in_fields) {
                return
            }
        } else if _, is_struct := ir_type_get(e.m, arg.ty).inner.(Ir_Struct_Type); is_struct {
            if !hlsl_collect_io_struct_fields(e, arg.ty, arg.binding, path, &in_fields) {
                return
            }
        }
    }
    needs_wg_init := hlsl_entry_needs_workgroup_init(e)
    needs_linear_wg := e.need_linear_workgroup_index || e.need_linear_global_index
    needs_linear_lidx := e.need_linear_global_index
    lin_lidx_field := hlsl_io_field_name("oda_in", "lin_lidx")
    lin_lidx_expr := fmt.aprintf("oda_in.%s", lin_lidx_field, allocator = context.temp_allocator)
    has_in := len(in_fields) > 0 || needs_wg_init || needs_linear_wg || needs_linear_lidx
    if needs_wg_init {
        // Reuse the entry point's local_invocation_index field when present;
        // otherwise declare a synthetic SV_GroupIndex parameter.
        index_found := false
        for field in in_fields {
            if bi, is_builtin := field.binding.(Ir_Io_Builtin);
               is_builtin && bi.builtin == .Local_Invocation_Index {
                e.workgroup_index_field = fmt.aprintf(
                    "oda_in.%s",
                    hlsl_io_field_name("oda_in", field.path),
                    allocator = context.temp_allocator,
                )
                index_found = true
                break
            }
        }
        if !index_found {
            if needs_linear_lidx {
                e.workgroup_index_field = lin_lidx_expr
            } else {
                e.workgroup_index_field = "oda_in.oda_in_group_index"
            }
        }
    }
    if len(in_fields) > 0 {
        if !hlsl_emit_sorted_io_fields(e, &in_sb, in_fields[:], false) {
            return
        }
    }
    if needs_wg_init && e.workgroup_index_field == "oda_in.oda_in_group_index" {
        strings.write_string(&in_sb, "    uint oda_in_group_index : SV_GroupIndex;\n")
    }
    if needs_linear_wg {
        fmt.sbprintf(
            &in_sb,
            "    uint3 %s : SV_GroupID;\n",
            hlsl_io_field_name("oda_in", "lin_wgid"),
        )
    }
    if needs_linear_lidx {
        // The synthetic group index is only declared when no linear index is
        // read, so the two `SV_GroupIndex` fields never collide.
        fmt.sbprintf(&in_sb, "    uint %s : SV_GroupIndex;\n", lin_lidx_field)
    }
    if has_in {
        strings.write_string(e.sb, "struct oda_ep_in {\n")
        strings.write_string(e.sb, strings.to_string(in_sb))
        strings.write_string(e.sb, "};\n\n")
    }
    if result, has := fn.result.?; has {
        out_sb := strings.builder_make(context.temp_allocator)
        out_fields: [dynamic]Hlsl_IO_Struct_Field
        out_fields.allocator = context.temp_allocator
        if !hlsl_collect_io_struct_fields(e, result.ty, result.binding, "r", &out_fields) {
            return
        }
        if !hlsl_emit_sorted_io_fields(e, &out_sb, out_fields[:], true) {
            return
        }
        strings.write_string(e.sb, "struct oda_ep_out {\n")
        strings.write_string(e.sb, strings.to_string(out_sb))
        strings.write_string(e.sb, "};\n\n")
    }
}

/*
Writes the expression that reads one entry point input value.

The builtins are rebuilt here: the vertex and instance indices get their offset
contract added, `frag_coord` divides out the perspective, and the linear
workgroup indices are recomputed from the dispatch sizes and the group index.

Inputs:

- `e`: emitter holding the entry point stage and the workgroup size.
- `ty`: type of the value; unused, kept for the shared signature.
- `binding`: binding that decides how the value is read.
- `path`: IO path that names the field.

Returns:

- True when the expression was written, false for a binding with no reader.
*/
hlsl_emit_entry_input_value :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Ir_Io_Binding,
    path: string,
) -> bool {
    sb := e.sb
    field := hlsl_io_field_name("oda_in", path)
    #partial switch b in binding {
    case Ir_Io_Location:
        strings.write_string(sb, "oda_in.")
        strings.write_string(sb, field)
        return true
    case Ir_Io_Builtin:
        #partial switch b.builtin {
        case .Vertex_Index:
            // The vertex and instance offsets are applied where the value is read.
            strings.write_string(sb, "(oda_first_vertex + oda_in.")
            strings.write_string(sb, field)
            strings.write_byte(sb, ')')
            return true
        case .Instance_Index:
            strings.write_string(sb, "(oda_first_instance + oda_in.")
            strings.write_string(sb, field)
            strings.write_byte(sb, ')')
            return true
        case .Position, .Frag_Coord:
            // `frag_coord` is recovered from the position by dividing out w.
            if e.ep.stage == .Fragment {
                strings.write_string(sb, "float4(oda_in.")
                strings.write_string(sb, field)
                strings.write_string(sb, ".xyz, 1.0 / oda_in.")
                strings.write_string(sb, field)
                strings.write_string(sb, ".w)")
            } else {
                strings.write_string(sb, "oda_in.")
                strings.write_string(sb, field)
            }
            return true
        case .Num_Workgroups:
            strings.write_string(sb, "oda_num_workgroups")
            return true
        // The linear indices are rebuilt from the dispatch sizes.
        case .Workgroup_Index:
            wg_field := hlsl_io_field_name("oda_in", "lin_wgid")
            fmt.sbprintf(
                sb,
                "(((oda_in.%s.z * oda_num_workgroups.y) + oda_in.%s.y) * " +
                "oda_num_workgroups.x + oda_in.%s.x)",
                wg_field,
                wg_field,
                wg_field,
            )
            return true
        case .Global_Invocation_Index:
            wg_field := hlsl_io_field_name("oda_in", "lin_wgid")
            lid_field := hlsl_io_field_name("oda_in", "lin_lidx")
            invocations :=
                u64(e.ep.workgroup_size[0]) *
                u64(e.ep.workgroup_size[1]) *
                u64(e.ep.workgroup_size[2])
            if invocations == 0 {
                invocations = 1
            }
            fmt.sbprintf(
                sb,
                "((((oda_in.%s.z * oda_num_workgroups.y) + oda_in.%s.y) * " +
                "oda_num_workgroups.x + oda_in.%s.x) * %du + oda_in.%s)",
                wg_field,
                wg_field,
                wg_field,
                invocations,
                lid_field,
            )
            return true
        case:
            strings.write_string(sb, "oda_in.")
            strings.write_string(sb, field)
            return true
        }
    }
    _ = ty
    return false
}

/*
Writes the assignments that unpack one entry point input into its value.

Inputs:

- `e`: emitter holding the entry point information.
- `ty`: type of the value.
- `binding`: binding of the value, if it has one.
- `path`: IO path of the value.
- `target`: HLSL name of the value being assigned.
- `indent`: indentation level of the emitted statements.

Returns:

- True when the value was unpacked, false for a struct that has no binding.
*/
hlsl_emit_entry_input_assign_rec :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    path: string,
    target: string,
    indent: int,
) -> bool {
    if b, has := binding.?; has {
        hlsl_write_indent_n(e.sb, indent)
        strings.write_string(e.sb, target)
        strings.write_string(e.sb, " = ")
        // A bound value is one assignment; a struct is unpacked member by member.
        if !hlsl_emit_entry_input_value(e, ty, b, path) {
            return false
        }
        strings.write_string(e.sb, ";\n")
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    if st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); is_struct {
        for member, i in st.members {
            child_target := fmt.aprintf(
                "%s.%s",
                target,
                hlsl_struct_field_name(e, ty, i),
                allocator = context.temp_allocator,
            )
            child_path := fmt.aprintf("%s_%d", path, i, allocator = context.temp_allocator)
            if !hlsl_emit_entry_input_assign_rec(
                e,
                member.ty,
                member.binding,
                child_path,
                child_target,
                indent,
            ) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Writes the local declarations that unpack every entry point argument.

Inputs:

- `e`: emitter holding the entry point and the argument names.
- `fn`: entry point function.
- `indent`: indentation level of the emitted statements.

Returns:

- True when every argument was unpacked, false after a diagnostic.
*/
hlsl_emit_entry_inputs :: proc(e: ^Hlsl_Emitter, fn: ^Ir_Function, indent: int) -> bool {
    sb := e.sb
    for arg, i in fn.arguments {
        path := fmt.aprintf("%d", i, allocator = context.temp_allocator)
        name := e.cur_arg_names[i]
        // A bound argument reads its field; a struct argument is unpacked.
        if b, has := arg.binding.?; has {
            hlsl_write_indent_n(sb, indent)
            if !hlsl_write_type_decl(e, sb, arg.ty, name) {
                return false
            }
            strings.write_string(sb, " = ")
            if !hlsl_emit_entry_input_value(e, arg.ty, b, path) {
                return false
            }
            strings.write_string(sb, ";\n")
        } else {
            hlsl_write_indent_n(sb, indent)
            if !hlsl_write_type_decl(e, sb, arg.ty, name) {
                return false
            }
            strings.write_string(sb, " = ")
            // The value starts zeroed before a struct argument is filled in.
            if !hlsl_write_zero_value(e, sb, arg.ty) {
                return false
            }
            strings.write_string(sb, ";\n")
            if !hlsl_emit_entry_input_assign_rec(e, arg.ty, arg.binding, path, name, indent) {
                return false
            }
        }
    }
    return true
}

/*
Writes the assignments that fill one result struct's clip-distance fields.

The WGSL result holds one `array<f32, N>`, while the HLSL output struct holds
one or two `SV_ClipDistanceN` vector fields. Each chunk is constructed from the
array elements (or zeroed when the wrapper falls off the end).

Inputs:

- `e`: emitter holding the module.
- `ty`: WGSL array type of the clip distances.
- `path`: IO path of the clip-distance value inside the result.
- `value_expr`: HLSL expression of the array value; ignored when `zero` is true.
- `zero`: true to zero-initialize the fields instead of reading `value_expr`.
- `indent`: indentation level of the emitted assignments.

Returns:

- True when the assignments were written, false after a diagnostic.
*/
hlsl_emit_entry_clip_distance_output :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    path: string,
    value_expr: string,
    zero: bool,
    indent: int,
) -> bool {
    count, ok := hlsl_clip_distance_count(e.m, ty)
    if !ok {
        hlsl_emit_unsupported(
            e,
            ir_type_get(e.m, ty).span,
            "HLSL clip_distances must be a fixed array<f32, 1..8>",
        )
        return false
    }
    chunks := 1 if count <= 4 else 2
    for chunk in 0 ..< chunks {
        size: u32
        offset: u32
        if chunk == 0 {
            size = min(count, 4)
            offset = 0
        } else {
            size = count - 4
            offset = 4
        }
        hlsl_write_indent_n(e.sb, indent)
        strings.write_string(e.sb, "oda_ret.")
        strings.write_string(e.sb, hlsl_clip_distance_field_name(true, path, chunk))
        strings.write_string(e.sb, " = ")
        if zero {
            if size == 1 {
                strings.write_string(e.sb, "0.0")
            } else {
                hlsl_write_zero_vector(e.sb, .F32, u8(size))
            }
        } else if size == 1 {
            fmt.sbprintf(e.sb, "%s[%d]", value_expr, offset)
        } else {
            if !hlsl_write_vector_type_name(e.sb, .F32, u8(size)) {
                return false
            }
            strings.write_byte(e.sb, '(')
            for i in 0 ..< size {
                if i > 0 {
                    strings.write_string(e.sb, ", ")
                }
                fmt.sbprintf(e.sb, "%s[%d]", value_expr, offset + i)
            }
            strings.write_byte(e.sb, ')')
        }
        strings.write_string(e.sb, ";\n")
    }
    return true
}

/*
Writes the assignments that fill the result struct from one value.

Inputs:

- `e`: emitter holding the entry point information.
- `ty`: type of the value.
- `binding`: binding of the value, if it has one.
- `path`: IO path of the value.
- `value_expr`: HLSL expression holding the value.
- `indent`: indentation level of the emitted statements.

Returns:

- True when the fields were assigned, false for a value without a binding.
*/
hlsl_emit_entry_output_assign_rec :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    path: string,
    value_expr: string,
    indent: int,
) -> bool {
    sb := e.sb
    if b, has := binding.?; has {
        if bi, ok := b.(Ir_Io_Builtin); ok {
            if bi.builtin == .Num_Workgroups {
                return true
            }
            if bi.builtin == .Clip_Distances {
                return hlsl_emit_entry_clip_distance_output(
                    e,
                    ty,
                    path,
                    value_expr,
                    false,
                    indent,
                )
            }
        }
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "oda_ret.")
        strings.write_string(sb, hlsl_io_field_name("oda_out", path))
        strings.write_string(sb, " = ")
        // The result field of this path is assigned the value expression.
        strings.write_string(sb, value_expr)
        strings.write_string(sb, ";\n")
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    if st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); is_struct {
        for member, i in st.members {
            child_value := fmt.aprintf(
                "%s.%s",
                value_expr,
                hlsl_struct_field_name(e, ty, i),
                allocator = context.temp_allocator,
            )
            child_path := fmt.aprintf("%s_%d", path, i, allocator = context.temp_allocator)
            if !hlsl_emit_entry_output_assign_rec(
                e,
                member.ty,
                member.binding,
                child_path,
                child_value,
                indent,
            ) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Writes the assignments that zero-initialize the result struct.

Every path that leaves the entry point without returning a value uses this, so
the generated shader always returns a fully initialized result.

Inputs:

- `e`: emitter holding the entry point information.
- `ty`: type of the value.
- `binding`: binding of the value, if it has one.
- `path`: IO path of the value.
- `indent`: indentation level of the emitted statements.

Returns:

- True when the fields were zeroed, false for a value without a binding.

Note:

- Builtins the wrapper rebuilds, such as `num_workgroups`, are left untouched.
*/
hlsl_emit_entry_output_zero_rec :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    path: string,
    indent: int,
) -> bool {
    sb := e.sb
    if b, has := binding.?; has {
        if bi, ok := b.(Ir_Io_Builtin); ok {
            if bi.builtin == .Num_Workgroups {
                return true
            }
            if bi.builtin == .Clip_Distances {
                return hlsl_emit_entry_clip_distance_output(
                    e,
                    ty,
                    path,
                    "",
                    true,
                    indent,
                )
            }
        }
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "oda_ret.")
        strings.write_string(sb, hlsl_io_field_name("oda_out", path))
        strings.write_string(sb, " = ")
        // Every field starts zeroed, so no result field is left uninitialized.
        if !hlsl_write_zero_value(e, sb, ty) {
            return false
        }
        strings.write_string(sb, ";\n")
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    if st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); is_struct {
        for member, i in st.members {
            child_path := fmt.aprintf("%s_%d", path, i, allocator = context.temp_allocator)
            if !hlsl_emit_entry_output_zero_rec(e, member.ty, member.binding, child_path, indent) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Emits the `oda_main` entry wrapper of the shader.

The wrapper takes the IO struct, unpacks the arguments, initializes the private
globals and the workgroup memory, calls the WGSL entry point and converts its
result into the output struct. The entry point attributes, `numthreads` and
`earlydepthstencil`, are written here as well.

Inputs:

- `e`: emitter holding the entry point, the IO structs and the builder.
*/
hlsl_emit_entry_main :: proc(e: ^Hlsl_Emitter) {
    fn := e.entry_fn
    e.cur_fn = fn
    e.cur_fn_id = e.entry_fn_id
    e.cur_is_entry = true
    e.cur_has_return = fn.result != nil
    e.cur_ret_ty = Ir_Type_Handle(0xFFFF_FFFF)
    if result, has := fn.result.?; has {
        e.cur_ret_ty = result.ty
    }
    e.cur_arg_names = hlsl_build_arg_names(e, fn)
    e.cur_workgroup_off_names = nil
    e.call_results = make(map[Ir_Expr_Handle]string, context.temp_allocator)

    sb := e.sb
    // The stage decides the entry point attributes.
    if e.ep.stage == .Compute {
        fmt.sbprintf(
            sb,
            "[numthreads(%d, %d, %d)]\n",
            e.ep.workgroup_size[0],
            e.ep.workgroup_size[1],
            e.ep.workgroup_size[2],
        )
    }
    // A forced early depth test becomes the HLSL attribute.
    if e.ep.stage == .Fragment {
        if edt, has := e.ep.early_depth_test.?; has && edt.force {
            strings.write_string(sb, "[earlydepthstencil]\n")
        }
    }

    has_result := fn.result != nil
    if has_result {
        strings.write_string(sb, "oda_ep_out ")
    } else {
        strings.write_string(sb, "void ")
    }
    strings.write_string(sb, "oda_main(")
    if hlsl_entry_has_input_fields(e) {
        strings.write_string(sb, "oda_ep_in oda_in")
    }
    strings.write_string(sb, ") {\n")

    // Arguments and locals are unpacked first, then the private globals run.
    if !hlsl_emit_entry_inputs(e, fn, 1) {
        return
    }
    for lh in fn.locals {
        if int(lh) >= len(e.m.locals) {
            continue
        }
        info := e.m.locals[int(lh)]
        hlsl_write_indent_n(sb, 1)
        if !hlsl_write_type_decl(e, sb, info.ty, hlsl_local_name(e, lh)) {
            return
        }
        strings.write_string(sb, " = ")
        if !hlsl_write_zero_value(e, sb, info.ty) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    // Private globals with expression initializers run once per invocation.
    hlsl_emit_private_global_inits(e)
    if e.failed {
        return
    }
    if hlsl_entry_needs_workgroup_init(e) {
        threads :=
            u32(e.ep.workgroup_size[0]) *
            u32(e.ep.workgroup_size[1]) *
            u32(e.ep.workgroup_size[2])
        if threads == 0 {
            threads = 1
        }
        // The flat word array is zeroed as a whole instead of per global.
        if e.workgroup_flat {
            zero_index := hlsl_fresh_temp(e, "oda_wg_zero_")
            hlsl_write_indent_n(sb, 1)
            fmt.sbprintf(
                sb,
                "for (uint %s = %s; %s < %du; %s += %du) {{\n",
                zero_index,
                e.workgroup_index_field,
                zero_index,
                e.workgroup_total_size / 4,
                zero_index,
                threads,
            )
            hlsl_write_indent_n(sb, 2)
            fmt.sbprintf(sb, "oda_wg_mem[%s] = 0u;\n", zero_index)
            hlsl_write_indent_n(sb, 1)
            strings.write_string(sb, "}\n")
        } else {
            dimensions := make(
                [dynamic]Hlsl_Workgroup_Zero_Dim,
                0,
                4,
                context.temp_allocator,
            )
            for i in 0 ..< len(e.m.globals) {
                gh := Ir_Global_Handle(i)
                if !e.used_globals[gh] || e.m.globals[i].address_space != .Work_Group {
                    continue
                }
                if !hlsl_write_workgroup_zero_lvalue(
                    e,
                    sb,
                    e.global_names[gh],
                    e.m.globals[i].ty,
                    1,
                    threads,
                    &dimensions,
                ) {
                    return
                }
            }
        }
        hlsl_write_indent_n(sb, 1)
        strings.write_string(sb, "GroupMemoryBarrierWithGroupSync();\n")
        if e.failed {
            return
        }
    }
    if !hlsl_emit_stmt_list(e, fn.body, 1) {
        return
    }
    if e.failed {
        return
    }
    last_return := false
    if len(fn.body) > 0 {
        last := ir_statement_get(e.m, fn.body[len(fn.body) - 1])
        _, is_return := last.kind.(Ir_Stmt_Return)
        last_return = is_return
    }
    // A path that falls off the end still returns a built result.
    if !last_return {
        if has_result {
            hlsl_write_indent_n(sb, 1)
            strings.write_string(sb, "oda_ep_out oda_ret;\n")
            if result, has := fn.result.?; has {
                if !hlsl_emit_entry_output_zero_rec(e, result.ty, result.binding, "r", 1) {
                    return
                }
            }
            hlsl_write_indent_n(sb, 1)
            strings.write_string(sb, "return oda_ret;\n")
        } else {
            hlsl_write_indent_n(sb, 1)
            strings.write_string(sb, "return;\n")
        }
    }
    strings.write_string(sb, "}\n")
}

/*
Writes a `return` statement of the entry wrapper.

A returned value is stored in a temporary and then assigned into a fresh result
struct, so every return path of the wrapper builds the same struct.

Inputs:

- `e`: emitter holding the entry point result type and binding.
- `value`: expression being returned, if the entry point has a result.
- `indent`: indentation level of the emitted statements.

Returns:

- True when the return was written, false after a diagnostic.
*/
hlsl_emit_entry_return :: proc(
    e: ^Hlsl_Emitter,
    value: Maybe(Ir_Expr_Handle),
    indent: int,
) -> bool {
    sb := e.sb
    if result, has_result := e.entry_fn.result.?; has_result {
        // The value is built first, then converted into the result struct.
        temp := hlsl_fresh_temp(e, "oda_ret_val_")
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_type_decl(e, sb, result.ty, temp) {
            return false
        }
        strings.write_string(sb, " = ")
        // A bare return produces the zero value of the result type.
        if value_handle, has_value := value.?; has_value {
            hlsl_write_expr(e, value_handle)
        } else {
            if !hlsl_write_zero_value(e, sb, result.ty) {
                return false
            }
        }
        strings.write_string(sb, ";\n")
        if e.failed {
            return false
        }
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "oda_ep_out oda_ret;\n")
        if !hlsl_emit_entry_output_assign_rec(e, result.ty, result.binding, "r", temp, indent) {
            return false
        }
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "return oda_ret;\n")
        return true
    }
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "return;\n")
    return true
}

/*
Emits a list of statements at one indentation level.

Inputs:

- `e`: emitter holding the module and the builder.
- `stmts`: statements to emit.
- `indent`: indentation level of the emitted statements.

Returns:

- True when every statement was emitted, false after a diagnostic.
*/
hlsl_emit_stmt_list :: proc(e: ^Hlsl_Emitter, stmts: []Ir_Stmt_Handle, indent: int) -> bool {
    for sh in stmts {
        if e.failed {
            return false
        }
        // Emission stops at the first statement that failed.
        if !hlsl_emit_stmt(e, sh, indent) {
            return false
        }
    }
    return true
}

/*
Emits one statement into the current builder.

The statement is rendered into its own builders first, so the temporaries an
expression hoists, such as those of an atomic or a storage store, end up before
the statement itself.

Inputs:

- `e`: emitter holding the module and the builder.
- `sh`: statement to emit.
- `indent`: indentation level of the emitted statement.

Returns:

- True when the statement was emitted, false after a diagnostic.
*/
hlsl_emit_stmt :: proc(e: ^Hlsl_Emitter, sh: Ir_Stmt_Handle, indent: int) -> bool {
    if e.failed || int(sh) >= len(e.m.statements) {
        return !e.failed
    }
    outer_sb := e.sb
    outer_hoist := e.hoist
    outer_indent := e.cur_indent
    // The statement is rendered apart from the builder it is copied into.
    stmt_sb := strings.builder_make(context.temp_allocator)
    hoist_sb := strings.builder_make(context.temp_allocator)
    e.sb = &stmt_sb
    e.hoist = &hoist_sb
    e.cur_indent = indent
    ok := hlsl_emit_stmt_inner(e, sh, indent)
    e.sb = outer_sb
    e.hoist = outer_hoist
    e.cur_indent = outer_indent
    if !ok || e.failed {
        return false
    }
    // Hoisted temporaries come before the statement that uses them.
    if strings.builder_len(hoist_sb) > 0 {
        strings.write_string(outer_sb, strings.to_string(hoist_sb))
    }
    strings.write_string(outer_sb, strings.to_string(stmt_sb))
    return true
}

/*
The memory one atomic statement works on.

Storage atomics are emitted as methods on the addressable buffer, so the buffer
name is part of the record, while workgroup atomics address a groupshared
variable directly.
*/
Hlsl_Atomic_Pointer_Info :: struct {
    // Address space of the atomic pointer.
    space:  Ir_Address_Space,
    // Scalar kind of the value the atomic operates on.
    scalar: Ir_Scalar_Kind,
    // Buffer identifier for storage atomics.
    buf:    string,
}

/*
Reports whether a pointer expression roots at a function parameter.

Inputs:

- `e`: emitter holding the module.
- `handle`: pointer, member access, index or load expression.

Returns:

- True when the pointer chain starts at a function parameter.
*/
hlsl_pointer_chain_is_argument :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case Ir_Expr_Function_Argument:
        return true
    case Ir_Expr_Access:
        return hlsl_pointer_chain_is_argument(e, kind.base)
    // Member and index steps keep walking down to the root of the chain.
    case Ir_Expr_Access_Index:
        return hlsl_pointer_chain_is_argument(e, kind.base)
    case Ir_Expr_Load:
        return hlsl_pointer_chain_is_argument(e, kind.pointer)
    }
    return false
}

/*
Resolves the memory an atomic pointer targets.

Only storage and workgroup memory can hold atomics, and the atomic has to be an
`i32` or `u32` value; anything else is reported as unsupported here.

Inputs:

- `e`: emitter holding the module and the current variant names.
- `handle`: pointer expression the atomic operates on.
- `span`: source span used for diagnostics.

Returns:

- The resolved target and true, or `{}` and false after a diagnostic.
*/
hlsl_atomic_pointer_target :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    span: Diag_Span,
) -> (
    target: Hlsl_Atomic_Pointer_Info,
    ok: bool,
) {
    if int(handle) >= len(e.m.expressions) {
        hlsl_emit_error(e, span, "invalid atomic pointer expression")
        return {}, false
    }
    ptr_ty := e.m.expressions[int(handle)].ty
    ptr, is_ptr := ir_type_get(e.m, ptr_ty).inner.(Ir_Pointer_Type)
    if !is_ptr {
        hlsl_emit_unsupported(e, span, "HLSL atomic operations require a pointer")
        return {}, false
    }
    atomic, is_atomic := ir_type_get(e.m, ptr.base).inner.(Ir_Atomic_Type)
    if !is_atomic {
        hlsl_emit_unsupported(e, span, "HLSL atomic pointer does not target an atomic type")
        return {}, false
    }
    if atomic.scalar != .I32 && atomic.scalar != .U32 {
        hlsl_emit_unsupported(e, span, "HLSL atomics only support i32 and u32")
        return {}, false
    }
    #partial switch ptr.address_space {
    case .Storage:
        base, base_ok := hlsl_storage_pointer_base(e, handle)
        if !base_ok {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL cannot resolve the storage buffer for this atomic operation",
            )
            return {}, false
        }
        target = Hlsl_Atomic_Pointer_Info {
            space  = .Storage,
            scalar = atomic.scalar,
            buf    = base.buf_name,
        }
    // Workgroup atomics need a groupshared variable, not a pointer.
    case .Work_Group:
        if !e.workgroup_flat && hlsl_pointer_chain_is_argument(e, handle) {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL atomics cannot target workgroup pointer parameters " +
                "(Interlocked requires a groupshared variable)",
            )
            return {}, false
        }
        target = Hlsl_Atomic_Pointer_Info {
            space  = .Work_Group,
            scalar = atomic.scalar,
        }
    case:
        hlsl_emit_unsupported(
            e,
            span,
            "HLSL atomics are only supported in storage and workgroup memory",
        )
        return {}, false
    }
    return target, true
}

/*
Returns the zero literal of an atomic scalar kind.

Inputs:

- `scalar`: scalar kind of the atomic.

Returns:

- `0u` for an unsigned atomic and `0` otherwise.
*/
hlsl_atomic_zero_literal :: proc(scalar: Ir_Scalar_Kind) -> string {
    // The literal matches the signedness of the atomic.
    return scalar == .I32 ? "0" : "0u"
}

/*
Returns the HLSL intrinsic of an atomic operation.

`atomicLoad` maps to `InterlockedOr` with a zero operand, which reads the value
without changing it, and the store variants HLSL does not have report false.

Inputs:

- `fun`: atomic operation to name.

Returns:

- The intrinsic name and true, or an empty string and false for an operation
  HLSL cannot express.
*/
hlsl_atomic_op_function_name :: proc(fun: Ir_Atomic_Fun) -> (name: string, ok: bool) {
    // Each atomic operation maps to the intrinsic HLSL actually provides.
    switch fun {
    case .Load:
        return "InterlockedOr", true
    case .Store, .Exchange:
        return "InterlockedExchange", true
    case .Add, .Subtract:
        return "InterlockedAdd", true
    case .Max:
        return "InterlockedMax", true
    case .Min:
        return "InterlockedMin", true
    case .And:
        return "InterlockedAnd", true
    case .Or:
        return "InterlockedOr", true
    case .Xor:
        return "InterlockedXor", true
    case .Compare_Exchange_Weak:
        return "InterlockedCompareExchange", true
    case .Store_Max, .Store_Min:
        return "", false
    }
    return "", false
}

/*
Emits one atomic statement.

The statement becomes a call to the matching `Interlocked*` intrinsic, which
also returns the old value, so the result expression reads a temporary the call
fills in. Signed max and min on flat workgroup memory, which the raw groupshared
array cannot express, are emitted as a compare-exchange loop instead.

Inputs:

- `e`: emitter holding the module, the current variant and the builder.
- `kind`: atomic statement to emit.
- `span`: source span used for diagnostics.
- `indent`: indentation level of the emitted statements.

Returns:

- True when the statement was emitted, false after a diagnostic.
*/
hlsl_emit_atomic_stmt :: proc(
    e: ^Hlsl_Emitter,
    kind: Ir_Stmt_Atomic,
    span: Diag_Span,
    indent: int,
) -> bool {
    sb := e.sb
    target, target_ok := hlsl_atomic_pointer_target(e, kind.pointer, span)
    if !target_ok {
        return false
    }
    offset := ""
    workgroup_offset := ""
    if target.space == .Storage {
        base, base_ok := hlsl_storage_pointer_base(e, kind.pointer)
        if !base_ok {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL cannot resolve the storage buffer for this atomic operation",
            )
            return false
        }
        ptr_ty := e.m.expressions[int(kind.pointer)].ty
        ptr, is_ptr := ir_type_get(e.m, ptr_ty).inner.(Ir_Pointer_Type)
        // A write needs a writable buffer or pointer.
        if base.has_global {
            if e.m.globals[int(base.global)].access == .Read {
                hlsl_emit_error(e, span, "atomic operation on a read-only storage buffer")
                return false
            }
        } else if is_ptr && ptr.access == .Read {
            hlsl_emit_error(e, span, "atomic operation on a read-only storage pointer")
            return false
        }
        // The byte offset of the atomic inside the buffer.
        off, off_ok := hlsl_storage_offset_text(e, kind.pointer)
        if !off_ok {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL cannot compute the storage offset for this atomic operation",
            )
            return false
        }
        offset = off
    } else if target.space == .Work_Group && e.workgroup_flat {
        off, off_ok := hlsl_workgroup_offset_text(e, kind.pointer)
        if !off_ok {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL cannot compute the workgroup memory offset for this atomic operation",
            )
            return false
        }
        workgroup_offset = off
    }
    fn_name, fn_ok := hlsl_atomic_op_function_name(kind.fun)
    if !fn_ok {
        hlsl_emit_unsupported(e, span, "unsupported HLSL atomic operation")
        return false
    }
    zero_text := hlsl_atomic_zero_literal(target.scalar)
    is_compare_exchange := kind.fun == .Compare_Exchange_Weak
    is_store := kind.fun == .Store
    res_handle, has_res := kind.result.?
    res_ty: Ir_Type_Handle
    if has_res && int(res_handle) < len(e.m.expressions) {
        res_ty = e.m.expressions[int(res_handle)].ty
    }

    out_temp := ""
    result_temp := ""
    old_temp := ""
    cmp_temp := ""

    if is_compare_exchange {
        if int(res_ty) >= len(e.m.types) {
            hlsl_emit_error(e, span, "compare-exchange result type is missing")
            return false
        }
        if _, is_struct := ir_type_get(e.m, res_ty).inner.(Ir_Struct_Type); !is_struct {
            hlsl_emit_error(e, span, "internal error: compare-exchange result is not a struct")
            return false
        }
        hlsl_ensure_struct_names(e, res_ty)
        result_temp = hlsl_fresh_temp(e, "oda_atomic_")
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_type_decl(e, sb, res_ty, result_temp) {
            return false
        }
        strings.write_string(sb, " = ")
        if !hlsl_write_zero_value(e, sb, res_ty) {
            return false
        }
        strings.write_string(sb, ";\n")
        if has_res {
            e.call_results[res_handle] = result_temp
        }
        old_temp = hlsl_fresh_temp(e, "oda_atomic_old_")
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_scalar_type(sb, target.scalar) {
            return false
        }
        fmt.sbprintf(sb, " %s = %s;\n", old_temp, zero_text)
        cmp_temp = hlsl_fresh_temp(e, "oda_atomic_cmp_")
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_scalar_type(sb, target.scalar) {
            return false
        }
        fmt.sbprintf(sb, " %s = ", cmp_temp)
        if cmp, has := kind.compare.?; has {
            hlsl_write_expr(e, cmp)
        } else {
            strings.write_string(sb, zero_text)
        }
        strings.write_string(sb, ";\n")
        if e.failed {
            return false
        }
        out_temp = old_temp
    // A discarded result still needs a temporary for the intrinsic call.
    } else if is_store || !has_res {
        out_temp = hlsl_fresh_temp(e, "oda_atomic_discard_")
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_scalar_type(sb, target.scalar) {
            return false
        }
        fmt.sbprintf(sb, " %s = %s;\n", out_temp, zero_text)
        if has_res {
            e.call_results[res_handle] = out_temp
        }
    } else {
        out_temp = hlsl_fresh_temp(e, "oda_atomic_")
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_scalar_type(sb, target.scalar) {
            return false
        }
        fmt.sbprintf(sb, " %s = %s;\n", out_temp, zero_text)
        if has_res {
            e.call_results[res_handle] = out_temp
        }
    }

    // Signed max and min on the raw groupshared array need a compare-exchange loop.
    if e.workgroup_flat &&
       target.space == .Work_Group &&
       target.scalar == .I32 &&
       (kind.fun == .Max || kind.fun == .Min) {
        // The flat groupshared backing array is uint. Signed i32 max/min must
        // be compare-exchanged so HLSL does not select an unsigned operation.
        val_temp := hlsl_fresh_temp(e, "oda_atomic_val_")
        hlsl_write_indent_n(sb, indent)
        fmt.sbprintf(sb, "int %s = ", val_temp)
        if value, has := kind.value.?; has {
            hlsl_write_expr(e, value)
        } else {
            strings.write_string(sb, zero_text)
        }
        strings.write_string(sb, ";\n")
        old_bits := hlsl_fresh_temp(e, "oda_atomic_bits_")
        cur_temp := hlsl_fresh_temp(e, "oda_atomic_cur_")
        new_temp := hlsl_fresh_temp(e, "oda_atomic_new_")
        prev_temp := hlsl_fresh_temp(e, "oda_atomic_prev_")
        hlsl_write_indent_n(sb, indent)
        fmt.sbprintf(sb, "uint %s = 0u;\n", old_bits)
        hlsl_write_indent_n(sb, indent)
        fmt.sbprintf(
            sb,
            "InterlockedCompareExchange(oda_wg_mem[((%s) >> 2u)], 0u, 0u, %s);\n",
            workgroup_offset,
            old_bits,
        )
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "while (true) {\n")
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "int %s = asint(%s);\n", cur_temp, old_bits)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(
            sb,
            "int %s = %s(%s, %s);\n",
            new_temp,
            kind.fun == .Max ? "max" : "min",
            cur_temp,
            val_temp,
        )
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", prev_temp)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(
            sb,
            "InterlockedCompareExchange(oda_wg_mem[((%s) >> 2u)], asuint(%s), %s, %s);\n",
            workgroup_offset,
            new_temp,
            old_bits,
            prev_temp,
        )
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "if (%s == %s) {{ break; }}\n", prev_temp, old_bits)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "%s = %s;\n", old_bits, prev_temp)
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        hlsl_write_indent_n(sb, indent)
        fmt.sbprintf(sb, "%s = asint(%s);\n", out_temp, old_bits)
        if e.failed {
            return false
        }
        return true
    }

    hlsl_write_indent_n(sb, indent)
    if target.space == .Storage {
        strings.write_string(sb, target.buf)
        strings.write_byte(sb, '.')
        strings.write_string(sb, fn_name)
        strings.write_byte(sb, '(')
        strings.write_string(sb, offset)
        strings.write_string(sb, ", ")
    } else {
        strings.write_string(sb, fn_name)
        strings.write_byte(sb, '(')
        if e.workgroup_flat && target.space == .Work_Group {
            fmt.sbprintf(sb, "oda_wg_mem[((%s) >> 2u)]", workgroup_offset)
        } else if !hlsl_write_lvalue(e, kind.pointer) {
            return false
        }
        strings.write_string(sb, ", ")
    }

    // The intrinsic takes the value first; only the operand differs per operation.
    switch kind.fun {
    case .Load:
        strings.write_string(sb, zero_text)
    case .Subtract:
        strings.write_string(sb, "-(")
        if value, has := kind.value.?; has {
            hlsl_write_expr(e, value)
        }
        strings.write_byte(sb, ')')
    case .Store, .Add, .Max, .Min, .And, .Or, .Xor, .Exchange:
        if value, has := kind.value.?; has {
            hlsl_write_expr(e, value)
        }
    case .Store_Max, .Store_Min:
        hlsl_emit_unsupported(e, span, "HLSL does not support atomicStoreMin/atomicStoreMax")
        return false
    case .Compare_Exchange_Weak:
        strings.write_string(sb, cmp_temp)
        strings.write_string(sb, ", ")
        if value, has := kind.value.?; has {
            hlsl_write_expr(e, value)
        }
    }
    fmt.sbprintf(sb, ", %s);\n", out_temp)
    if e.failed {
        return false
    }

    if is_compare_exchange {
        old_field := hlsl_struct_field_name(e, res_ty, 0)
        exchanged_field := hlsl_struct_field_name(e, res_ty, 1)
        hlsl_write_indent_n(sb, indent)
        fmt.sbprintf(sb, "%s.%s = %s;\n", result_temp, old_field, old_temp)
        hlsl_write_indent_n(sb, indent)
        fmt.sbprintf(sb, "%s.%s = (%s == %s);\n", result_temp, exchanged_field, old_temp, cmp_temp)
    }
    return true
}

/*
Emits one statement into the builders the caller prepared.

`hlsl_emit_stmt` sets the statement builders and the indentation up; this is the
part that turns each statement kind into HLSL.

Inputs:

- `e`: emitter holding the module, the builder and the current function.
- `sh`: statement to emit.
- `indent`: indentation level of the emitted statement.

Returns:

- True when the statement was emitted, false after a diagnostic.
*/
hlsl_emit_stmt_inner :: proc(e: ^Hlsl_Emitter, sh: Ir_Stmt_Handle, indent: int) -> bool {
    if e.failed || int(sh) >= len(e.m.statements) {
        return !e.failed
    }
    stmt := ir_statement_get(e.m, sh)
    sb := e.sb
    #partial switch kind in stmt.kind {
    // A store is specialized for storage and workgroup memory first.
    case Ir_Stmt_Store:
        if hlsl_try_emit_storage_store(e, kind.pointer, kind.value, indent) {
            return !e.failed
        }
        if hlsl_try_emit_workgroup_store(e, kind.pointer, kind.value, indent) {
            return !e.failed
        }
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_lvalue(e, kind.pointer) {
            return false
        }
        strings.write_string(sb, " = ")
        hlsl_write_expr(e, kind.value)
        strings.write_string(sb, ";\n")
        return !e.failed
    case Ir_Stmt_Block:
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "{\n")
        if !hlsl_emit_stmt_list(e, kind.stmts, indent + 1) {
            return false
        }
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    case Ir_Stmt_If:
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "if (")
        hlsl_write_expr(e, kind.condition)
        if e.failed {
            return false
        }
        strings.write_string(sb, ") {\n")
        if !hlsl_emit_stmt_list(e, kind.accept, indent + 1) {
            return false
        }
        if len(kind.reject) > 0 {
            hlsl_write_indent_n(sb, indent)
            strings.write_string(sb, "} else {\n")
            if !hlsl_emit_stmt_list(e, kind.reject, indent + 1) {
                return false
            }
        }
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    case Ir_Stmt_Switch:
        return hlsl_emit_switch_stmt(e, kind, indent)
    case Ir_Stmt_Loop:
        return hlsl_emit_loop_stmt(e, kind, indent)
    // The entry wrapper returns through its result struct.
    case Ir_Stmt_Return:
        if e.cur_is_entry {
            return hlsl_emit_entry_return(e, kind.value, indent)
        }
        hlsl_write_indent_n(sb, indent)
        if value, has := kind.value.?; has {
            strings.write_string(sb, "return ")
            hlsl_write_expr(e, value)
            strings.write_string(sb, ";\n")
        } else {
            strings.write_string(sb, "return;\n")
        }
        return !e.failed
    case Ir_Stmt_Call:
        return hlsl_emit_call_stmt(e, kind, stmt.span, indent)
    case Ir_Stmt_Eval:
        expr := &e.m.expressions[int(kind.expr)]
        temp := hlsl_fresh_temp(e, "oda_eval_")
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_type_decl(e, sb, expr.ty, temp) {
            return false
        }
        strings.write_string(sb, " = ")
        hlsl_write_expr(e, kind.expr)
        strings.write_string(sb, ";\n")
        return !e.failed
    case Ir_Stmt_Discard:
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "discard;\n")
        return true
    case Ir_Stmt_Break:
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "break;\n")
        return true
    case Ir_Stmt_Continue:
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "continue;\n")
        return true
    case Ir_Stmt_Image_Store:
        return hlsl_emit_image_store_stmt(e, kind, stmt.span, indent)
    case Ir_Stmt_Image_Atomic:
        hlsl_emit_unsupported(e, stmt.span, "HLSL backend does not support atomic textures")
        return false
    case Ir_Stmt_Debug_Printf:
        hlsl_emit_unsupported(e, stmt.span, "HLSL backend does not support debugPrintf")
        return false
    // Barriers map to the group barriers HLSL provides.
    case Ir_Stmt_Barrier:
        hlsl_write_indent_n(sb, indent)
        switch kind.kind {
        case .Workgroup:
            strings.write_string(sb, "GroupMemoryBarrierWithGroupSync();\n")
        case .Storage, .Texture:
            strings.write_string(sb, "DeviceMemoryBarrierWithGroupSync();\n")
        case .Subgroup:
            hlsl_emit_unsupported(e, stmt.span, "HLSL backend does not support subgroup barriers")
            return false
        }
        return true
    case Ir_Stmt_Atomic:
        return hlsl_emit_atomic_stmt(e, kind, stmt.span, indent)
    }
    return true
}

/*
Emits a `switch` statement.

WGSL switch cases fall through to an implicit break and may carry several
selectors, so every case body is wrapped in a block followed by a `break`. The
selector has to fold to an `i32` or `u32` value, because HLSL requires constant
case labels.

Inputs:

- `e`: emitter holding the module and the builder.
- `kind`: switch statement to emit.
- `indent`: indentation level of the emitted statement.

Returns:

- True when the statement was emitted, false after a diagnostic.
*/
hlsl_emit_switch_stmt :: proc(e: ^Hlsl_Emitter, kind: Ir_Stmt_Switch, indent: int) -> bool {
    sb := e.sb
    // The selector is read before it is validated, so the handle is checked
    // first.
    if int(kind.selector) >= len(e.m.expressions) {
        return !e.failed
    }
    selector_expr := &e.m.expressions[int(kind.selector)]
    sel_span := selector_expr.span
    sel_shape, shape_ok := hlsl_get_type_shape(e.m, selector_expr.ty)
    // HLSL case labels have to be i32 or u32 constants.
    if !shape_ok ||
       sel_shape.kind != .Scalar ||
       (sel_shape.scalar != .I32 && sel_shape.scalar != .U32) {
        hlsl_emit_unsupported(e, sel_span, "HLSL switch selector must be i32 or u32")
        return false
    }
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "switch (")
    hlsl_write_expr(e, kind.selector)
    if e.failed {
        return false
    }
    strings.write_string(sb, ") {\n")
    // Each case body is wrapped in a block followed by a break.
    for c in kind.cases {
        if c.is_default {
            hlsl_write_indent_n(sb, indent + 1)
            strings.write_string(sb, "default:\n")
        }
        for sel in c.selectors {
            value, ok := hlsl_eval_const_scalar_expr(e.m, sel.value)
            if !ok {
                hlsl_emit_unsupported(
                    e,
                    sel.span,
                    "HLSL switch case label is not a scalar constant",
                )
                return false
            }
            hlsl_write_indent_n(sb, indent + 1)
            strings.write_string(sb, "case ")
            hlsl_write_scalar_literal(sb, sel_shape.scalar, value)
            strings.write_string(sb, ":\n")
        }
        hlsl_write_indent_n(sb, indent + 1)
        strings.write_string(sb, "{\n")
        if !hlsl_emit_stmt_list(e, c.body, indent + 2) {
            return false
        }
        hlsl_write_indent_n(sb, indent + 2)
        strings.write_string(sb, "break;\n")
        hlsl_write_indent_n(sb, indent + 1)
        strings.write_string(sb, "}\n")
    }
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

/*
Writes one step of the loop bounding guard.

The counter is a `uint2` of remaining iterations per dimension: an exhausted
counter breaks out of the loop, and otherwise the guard pays for the iteration
it is about to allow.

Inputs:

- `e`: emitter holding the builder.
- `bound_name`: name of the counter temporary.
- `indent`: indentation level of the emitted statements.
*/
hlsl_emit_loop_bound_guard :: proc(e: ^Hlsl_Emitter, bound_name: string, indent: int) {
    sb := e.sb
    hlsl_write_indent_n(sb, indent)
    // An exhausted counter ends the loop before the iteration runs.
    fmt.sbprintf(sb, "if (all(%s == uint2(0u, 0u))) {{ break; }}\n", bound_name)
    hlsl_write_indent_n(sb, indent)
    fmt.sbprintf(sb, "%s -= uint2(%s.y == 0u, 1u);\n", bound_name, bound_name)
}

/*
Emits a `loop` statement.

Without a continuing block the loop is a plain `while (true)`. With one, the
continuing block has to run between iterations rather than after the body, so
the loop is wrapped in a gate: the first pass skips the continuing block and
every later pass runs it first. `break if` becomes a break inside the
continuing block.

Inputs:

- `e`: emitter holding the module, the builder and the loop options.
- `kind`: loop statement to emit.
- `indent`: indentation level of the emitted statement.

Returns:

- True when the statement was emitted, false after a diagnostic.
*/
hlsl_emit_loop_stmt :: proc(e: ^Hlsl_Emitter, kind: Ir_Stmt_Loop, indent: int) -> bool {
    sb := e.sb
    bound_name := ""
    if e.options.force_loop_bounding {
        bound_name = hlsl_fresh_temp(e, "oda_lb_")
        hlsl_write_indent_n(sb, indent)
        fmt.sbprintf(sb, "uint2 %s = uint2(4294967295u, 4294967295u);\n", bound_name)
    }
    has_continuing := len(kind.continuing) > 0 || kind.break_if != nil
    if !has_continuing {
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "while (true) {\n")
        if len(bound_name) > 0 {
            hlsl_emit_loop_bound_guard(e, bound_name, indent + 1)
        }
        if !hlsl_emit_stmt_list(e, kind.body, indent + 1) {
            return false
        }
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    }
    gate := fmt.aprintf("oda_loop_init_%d", e.loop_counter, allocator = context.temp_allocator)
    e.loop_counter += 1
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "{\n")
    hlsl_write_indent_n(sb, indent + 1)
    fmt.sbprintf(sb, "bool %s = true;\n", gate)
    hlsl_write_indent_n(sb, indent + 1)
    strings.write_string(sb, "while (true) {\n")
    if len(bound_name) > 0 {
        // The bound counter was declared in the outer scope; emit the guard
        // inside the loop regardless of the gate state.
        hlsl_emit_loop_bound_guard(e, bound_name, indent + 2)
    }
    hlsl_write_indent_n(sb, indent + 2)
    fmt.sbprintf(sb, "if (!%s) {{\n", gate)
    if !hlsl_emit_stmt_list(e, kind.continuing, indent + 3) {
        return false
    }
    if break_if, has_break_if := kind.break_if.?; has_break_if {
        hlsl_write_indent_n(sb, indent + 3)
        strings.write_string(sb, "if (")
        hlsl_write_expr(e, break_if)
        if e.failed {
            return false
        }
        strings.write_string(sb, ") {\n")
        hlsl_write_indent_n(sb, indent + 4)
        strings.write_string(sb, "break;\n")
        hlsl_write_indent_n(sb, indent + 3)
        strings.write_string(sb, "}\n")
    }
    hlsl_write_indent_n(sb, indent + 2)
    strings.write_string(sb, "}\n")
    hlsl_write_indent_n(sb, indent + 2)
    fmt.sbprintf(sb, "%s = false;\n", gate)
    if !hlsl_emit_stmt_list(e, kind.body, indent + 2) {
        return false
    }
    hlsl_write_indent_n(sb, indent + 1)
    strings.write_string(sb, "}\n")
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

/*
Emits a call to a non-entry function.

HLSL has no indirect pointers, so each pointer argument is lowered the way the
callee's variant expects: a uniform pointer passes the buffer value, an
immediate pointer passes the offset word, a storage pointer passes its buffer
and offset pair, and a workgroup pointer passes its flat offset.

Inputs:

- `e`: emitter holding the module, the builder and the current variant.
- `call`: call statement to emit.
- `span`: source span used for diagnostics.
- `indent`: indentation level of the emitted statement.

Returns:

- True when the call was emitted, false after a diagnostic.
*/
hlsl_emit_call_stmt :: proc(
    e: ^Hlsl_Emitter,
    call: Ir_Stmt_Call,
    span: Diag_Span,
    indent: int,
) -> bool {
    if int(call.function) >= len(e.m.functions) {
        hlsl_emit_error(e, span, "call to out-of-range function")
        return false
    }
    callee := &e.m.functions[int(call.function)]
    // An entry point is never a callable function in HLSL.
    if e.is_entry_fn[call.function] {
        hlsl_emit_error(e, span, "calling an entry point is not allowed")
        return false
    }
    fn_name := hlsl_ensure_function_name(e, call.function)
    sb := e.sb
    hlsl_write_indent_n(sb, indent)

    temp := ""
    // The result lands in a temporary that later expressions read.
    if result_handle, has := call.result.?; has {
        res_expr := &e.m.expressions[int(result_handle)]
        temp = hlsl_fresh_temp(e, "oda_call_")
        if !hlsl_write_type_decl(e, sb, res_expr.ty, temp) {
            return false
        }
        strings.write_string(sb, " = ")
        e.call_results[result_handle] = temp
    }
    strings.write_string(sb, fn_name)
    strings.write_byte(sb, '(')
    for param, i in callee.arguments {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        if i >= len(call.args) {
            hlsl_emit_error(e, span, "call argument count mismatch")
            return false
        }
        // An external texture expands into several HLSL arguments.
        if image, is_image := ir_type_get(e.m, param.ty).inner.(Ir_Image_Type);
           is_image && image.class == .External {
            if !hlsl_write_external_texture_parts(e, call.args[i]) {
                return false
            }
            if e.failed {
                return false
            }
            continue
        }
        // Pointers are lowered per address space.
        if ptr, is_ptr := ir_type_get(e.m, param.ty).inner.(Ir_Pointer_Type); is_ptr {
            switch ptr.address_space {
            case .Uniform:
                if !hlsl_write_uniform_pointer_argument(e, call.args[i]) {
                    return false
                }
            case .Immediate:
                if !hlsl_try_write_immediate_load(e, call.args[i], ptr.base) {
                    hlsl_write_expr(e, call.args[i])
                }
            case .Storage:
                if !hlsl_write_storage_pointer_argument(e, call.args[i], span) {
                    return false
                }
            case .Work_Group:
                if e.workgroup_flat {
                    offset, off_ok := hlsl_workgroup_offset_text(e, call.args[i])
                    if !off_ok {
                        hlsl_emit_unsupported(
                            e,
                            span,
                            "HLSL cannot compute the workgroup memory offset " +
                            "for a pointer argument",
                        )
                        return false
                    }
                    strings.write_string(sb, offset)
                } else {
                    hlsl_write_expr(e, call.args[i])
                }
            case .Ir_Function, .Private, .Handle:
                hlsl_write_expr(e, call.args[i])
            case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
                hlsl_emit_unsupported(
                    e,
                    span,
                    "HLSL backend does not support pointer parameters in this address space",
                )
                return false
            }
            if e.failed {
                return false
            }
        } else {
            hlsl_write_expr(e, call.args[i])
            if e.failed {
                return false
            }
        }
    }
    strings.write_string(sb, ");\n")
    return !e.failed
}

/*
Writes the value a uniform pointer argument passes to a callee.

A struct uniform passes a copy of the buffer value, a tight matrix or an access
into one passes the rebuilt value, and everything else passes whatever its
expression already produces.

Inputs:

- `e`: emitter holding the module, the uniform buffers and the builder.
- `arg`: pointer expression being passed.

Returns:

- True when the argument was written, false after a diagnostic.
*/
hlsl_write_uniform_pointer_argument :: proc(e: ^Hlsl_Emitter, arg: Ir_Expr_Handle) -> bool {
    if int(arg) >= len(e.m.expressions) {
        return false
    }
    // A block-representation buffer is read from its block instance.
    if _, block_ok := hlsl_block_ubo_for_pointer(e, arg); block_ok {
        return hlsl_write_block_ubo_pointer_value(e, arg)
    }
    arg_expr := &e.m.expressions[int(arg)]
    if global_ref, is_global := arg_expr.kind.(Ir_Expr_Global_Reference); is_global {
        if int(global_ref.global) < len(e.m.globals) {
            g := &e.m.globals[int(global_ref.global)]
            if g.address_space == .Uniform {
                if _, is_struct := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type); is_struct {
                    return hlsl_write_ubo_struct_value(e, global_ref.global, g.ty)
                }
            }
        }
    }
    if _, ok := hlsl_resolve_ubo_tight_matrix_ptr(e, arg); ok {
        return hlsl_try_write_ubo_tight_load(e, arg)
    }
    if int(arg) < len(e.m.expressions) {
        if acc, is_acc := arg_expr.kind.(Ir_Expr_Access_Index); is_acc {
            if _, ok := hlsl_resolve_ubo_tight_matrix_ptr(e, acc.base); ok {
                return hlsl_try_write_ubo_tight_load(e, arg)
            }
        }
    }
    hlsl_write_expr(e, arg)
    return !e.failed
}

/*
Writes the buffer and offset pair a storage pointer argument passes.

Inputs:

- `e`: emitter holding the module and the current variant names.
- `arg`: pointer expression being passed.
- `span`: source span used for diagnostics.

Returns:

- True when the argument was written, false after a diagnostic.
*/
hlsl_write_storage_pointer_argument :: proc(
    e: ^Hlsl_Emitter,
    arg: Ir_Expr_Handle,
    span: Diag_Span,
) -> bool {
    // The callee takes the buffer and the byte offset as two parameters.
    base, base_ok := hlsl_storage_pointer_base(e, arg)
    if !base_ok {
        hlsl_emit_unsupported(
            e,
            span,
            "HLSL cannot resolve the storage buffer for a pointer argument",
        )
        return false
    }
    offset, off_ok := hlsl_storage_offset_text(e, arg)
    if !off_ok {
        hlsl_emit_unsupported(
            e,
            span,
            "HLSL cannot compute the storage offset for a pointer argument",
        )
        return false
    }
    strings.write_string(e.sb, base.buf_name)
    strings.write_string(e.sb, ", ")
    strings.write_string(e.sb, offset)
    return !e.failed
}

/*
Writes the texture argument of one callee parameter.

A texture forwarded from the caller's own parameter is passed straight through,
and a module-scope texture passes the combined sampler uniform that links it to
the sampler the callee samples it with.

Inputs:

- `e`: emitter holding the module, the recorded sampler pairs and the names.
- `callee_fh`: function being called.
- `param_index`: index of the image parameter in the callee.
- `args`: arguments of the call.
- `span`: source span used for diagnostics.

Returns:

- True when the argument was written, false after a diagnostic.
*/
hlsl_write_call_image_argument :: proc(
    e: ^Hlsl_Emitter,
    callee_fh: Ir_Function_Handle,
    param_index: int,
    args: []Ir_Expr_Handle,
    span: Diag_Span,
) -> bool {
    sb := e.sb
    // The caller's context resolves the argument to a global or a parameter.
    caller_ctx := Hlsl_Scan_Ctx {
        e     = e,
        fn    = e.cur_fn,
        fn_id = e.cur_fn_id,
    }
    arg_origin := hlsl_resolve_handle_origin(&caller_ctx, args[param_index])
    key := Hlsl_Param_Key {
        fn  = callee_fh,
        arg = u32(param_index),
    }
    source, has_source := e.image_param_source[key]

    switch arg_origin.kind {
    // The caller forwards its own texture parameter unchanged.
    case .Wgsl_Param:
        if int(arg_origin.param) >= len(e.cur_arg_names) ||
           len(e.cur_arg_names[int(arg_origin.param)]) == 0 {
            hlsl_emit_error(e, span, "invalid texture parameter forwarding")
            return false
        }
        strings.write_string(sb, e.cur_arg_names[int(arg_origin.param)])
        return true
    case .Global:
        tex := arg_origin.global
        // The sampler comes from the caller's argument the callee samples with.
        if has_source && source.kind == .Wgsl_Param {
            if int(source.param) >= len(args) {
                hlsl_emit_error(e, span, "invalid sampler argument forwarding")
                return false
            }
            samp_origin := hlsl_resolve_handle_origin(&caller_ctx, args[int(source.param)])
            if samp_origin.kind != .Global {
                hlsl_emit_unsupported(
                    e,
                    span,
                    "cannot form a combined HLSL sampler from a non-global sampler argument",
                )
                return false
            }
            ir_pair_key := Hlsl_Sampler_Pair_Key {
                texture = tex,
                sampler = samp_origin.global,
            }
            name, ok := e.sampler_pair_names[ir_pair_key]
            if !ok {
                hlsl_emit_error(
                    e,
                    span,
                    "internal error: missing combined sampler for texture helper call",
                )
                return false
            }
            strings.write_string(sb, name)
            return true
        }
        if has_source && source.kind == .Global {
            ir_pair_key := Hlsl_Sampler_Pair_Key {
                texture = tex,
                sampler = source.global,
            }
            name, ok := e.sampler_pair_names[ir_pair_key]
            if !ok {
                hlsl_emit_error(
                    e,
                    span,
                    "internal error: missing combined sampler for texture helper call",
                )
                return false
            }
            strings.write_string(sb, name)
            return true
        }
        name, ok := e.texture_sampler_name[tex]
        if !ok {
            hlsl_emit_error(
                e,
                span,
                "internal error: missing standalone sampler uniform for texture helper call",
            )
            return false
        }
        strings.write_string(sb, name)
        return true
    case .None:
        hlsl_emit_unsupported(e, span, "unsupported texture argument in HLSL helper call")
        return false
    }
    return false
}

/*
Emits a `textureStore` statement.

The coordinate is widened to the `int2` or `int3` HLSL indexes storage textures
with, and the stored value is trimmed to the components the texel format keeps.

Inputs:

- `e`: emitter holding the module and the builder.
- `kind`: image store statement to emit.
- `span`: source span used for diagnostics.
- `indent`: indentation level of the emitted statement.

Returns:

- True when the statement was emitted, false for an unsupported dimension or a
  texture that is not a storage texture.
*/
hlsl_emit_image_store_stmt :: proc(
    e: ^Hlsl_Emitter,
    kind: Ir_Stmt_Image_Store,
    span: Diag_Span,
    indent: int,
) -> bool {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type)
    // Only storage textures can be written.
    if !is_image || image.class != .Storage {
        hlsl_emit_error(e, span, "textureStore operand is not a storage texture")
        return false
    }
    hlsl_write_indent_n(sb, indent)
    if !hlsl_write_image_handle_operand(e, kind.image) {
        return false
    }
    strings.write_byte(sb, '[')
    // The HLSL index type depends on the texture dimension.
    #partial switch image.dimension {
    case .D1:
        strings.write_string(sb, "int(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_byte(sb, ')')
    case .D2:
        strings.write_string(sb, "int2(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_byte(sb, ')')
    case .D2_Array:
        strings.write_string(sb, "int3(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if idx, has := kind.array_index.?; has {
            hlsl_write_expr(e, idx)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case .D3:
        strings.write_string(sb, "int3(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_byte(sb, ')')
    case:
        hlsl_emit_error(e, span, "unsupported storage texture dimension")
        return false
    }
    strings.write_string(sb, "] = ")
    // The stored value is trimmed to the components the format keeps.
    components := hlsl_storage_texture_component_count(image.format)
    if components == 1 {
        strings.write_string(sb, "(")
        hlsl_write_expr(e, kind.value)
        strings.write_string(sb, ").x")
    } else if components == 2 {
        strings.write_string(sb, "(")
        hlsl_write_expr(e, kind.value)
        strings.write_string(sb, ").xy")
    } else {
        hlsl_write_expr(e, kind.value)
    }
    strings.write_string(sb, ";\n")
    return !e.failed
}

/*
Writes the resource identifier of a storage texture operand.

A module-scope texture uses its declared name and a texture parameter uses the
name the current variant gave it.

Inputs:

- `e`: emitter holding the module, the names and the current argument names.
- `handle`: expression that produced the texture handle.

Returns:

- True when the operand was written, false after a diagnostic.
*/
hlsl_write_image_handle_operand :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        // A module-scope texture is identified by its declared name.
        name, ok := e.global_names[kind.global]
        if !ok {
            hlsl_emit_error(e, expr.span, "internal error: missing image global name")
            return false
        }
        strings.write_string(e.sb, name)
        return true
    case Ir_Expr_Function_Argument:
        if int(kind.index) < len(e.cur_arg_names) && len(e.cur_arg_names[int(kind.index)]) > 0 {
            strings.write_string(e.sb, e.cur_arg_names[int(kind.index)])
            return true
        }
    }
    hlsl_write_expr(e, handle)
    return !e.failed
}
