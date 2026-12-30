package shader
import "core:fmt"
import "core:strings"

/*
Function and statement emission for the GLSL ES 3.00 backend.

`glsl_emit_shader` is the driver: it writes the preamble (see
back_glsl_globals.odin), the on-demand helpers (back_glsl_helpers.odin), every
reachable helper function in dependency order and finally the entry point as
`void main()`. GLSL has no forward declarations, so helpers are emitted
callee-first and recursive calls are rejected.

The entry point is lowered rather than translated: its `@location`/`@builtin`
inputs become locals initialised from the IO declarations, its result is
written to the IO outputs (or builtins such as `gl_Position`) and a `return`
inside WGSL becomes "write outputs, run the epilogue, `return;`".

WGSL constructs without a GLSL ES 3.00 equivalent (storage textures, atomics,
barriers, debugPrintf) fail with `glsl-unsupported` instead of emitting
something that would not compile.
*/

/*
Writes `indent` levels of four-space indentation.

Inputs:

- `sb`: destination builder.
- `indent`: indentation level (0 = none).
*/
glsl_write_indent_n :: proc(sb: ^strings.Builder, indent: int) {
    // Four spaces per indentation level.
    for _ in 0 ..< indent {
        strings.write_string(sb, "    ")
    }
}

/*
Emits one complete GLSL ES 3.00 shader for the entry point of `e`.

Inputs:

- `e`: emitter with scan/validation results already computed.

Note:

- Order is fixed: preamble declarations, helper functions, helper function
  bodies (callee first), then `main`. Every stage aborts as soon as the
  emitter fails.
*/
glsl_emit_shader :: proc(e: ^Glsl_Emitter) {
    glsl_emit_preamble_declarations(e)
    if e.failed {
        return
    }
    glsl_emit_helper_functions(e)
    if e.failed {
        return
    }

    // Collect specialized helper variants in callee-first order.
    order: [dynamic]int
    order.allocator = context.temp_allocator
    state := make([]u8, len(e.function_variants), context.temp_allocator)
    for vi in 0 ..< len(e.function_variants) {
        glsl_function_emit_order_dfs(e, vi, state, &order)
        if e.failed {
            return
        }
    }
    // Emit the helper variant bodies, then the entry point.
    for vi in order {
        glsl_emit_regular_function(e, vi)
        if e.failed {
            return
        }
    }
    // `main` last: everything it references is already declared.
    glsl_emit_entry_main(e)
}

/*
Appends one helper variant to the emit order after its callees (post-order
DFS).

Inputs:

- `e`: emitter.
- `vi`: variant index to schedule.
- `state`: per-variant visit state (0 = unseen, 1 = visiting, 2 = emitted).
- `order`: emit order of variant indices.

Note:

- GLSL requires a callee to be declared before its caller, so post-order is
  the only valid order. The entry point is emitted separately as `main`;
  reaching another entry point or a recursive variant cycle is an error.
*/
glsl_function_emit_order_dfs :: proc(
    e: ^Glsl_Emitter,
    vi: int,
    state: []u8,
    order: ^[dynamic]int,
) {
    if e.failed || vi < 0 || vi >= len(e.function_variants) {
        return
    }
    fh := e.function_variants[vi].fn
    if int(fh) >= len(e.m.functions) {
        return
    }
    // The entry point is emitted as `main`, never as a helper.
    if fh == e.entry_fn_id {
        return
    }
    // Other entry points of the module are not callable.
    if e.is_entry_fn[fh] {
        glsl_emit_error(
            e,
            e.m.functions[int(fh)].span,
            "calling an entry point from another shader function is not supported",
        )
        return
    }
    if state[vi] == 2 {
        return
    }
    if state[vi] == 1 {
        glsl_emit_error(
            e,
            e.m.functions[int(fh)].span,
            "recursive function calls are not supported in GLSL",
        )
        return
    }
    // Mark as visiting so a cycle is detected.
    state[vi] = 1
    // Callees must be emitted before their caller.
    for callee in e.function_variants[vi].callees {
        glsl_function_emit_order_dfs(e, callee, state, order)
        if e.failed {
            return
        }
    }
    state[vi] = 2
    // Post-order: the variant itself comes last.
    append(order, vi)
}

/*
Assigns the GLSL name of every parameter of a function.

Inputs:

- `e`: emitter.
- `fn`: function being emitted.

Returns:

- Temp-allocated slice parallel to `fn.arguments`; image and sampler
  parameters get an empty name because specialization removes them from the
  GLSL signature.
*/
glsl_build_arg_names :: proc(e: ^Glsl_Emitter, fn: ^Ir_Function) -> []string {
    names := make([]string, len(fn.arguments), context.temp_allocator)
    for arg, i in fn.arguments {
        if glsl_is_handle_param_type(e, arg.ty) {
            names[i] = ""
            continue
        }
        names[i] = glsl_arg_name(i, arg.name)
    }
    return names
}

/*
Writes the GLSL return type of a function (`void` without a result).

Inputs:

- `e`: emitter.
- `fn`: function being emitted.

Returns:

- False when the return type cannot be spelled (a diagnostic was recorded by
  `glsl_write_return_type`).
*/
glsl_emit_function_return_type :: proc(e: ^Glsl_Emitter, fn: ^Ir_Function) -> bool {
    // A function without a result is `void` in GLSL.
    if result, has := fn.result.?; has {
        return glsl_write_return_type(e, e.sb, result.ty)
    }
    strings.write_string(e.sb, "void")
    return true
}

/*
Writes the GLSL parameter list of a specialized function variant.

Inputs:

- `e`: emitter.
- `fn`: function.
- `arg_names`: names from `glsl_build_arg_names`.

Returns:

- False when a parameter type cannot be spelled.

Note:

- Image and sampler parameters are specialized away and omitted from the GLSL
  signature. Pointers become `in`/`inout` parameters and value parameters keep
  their names.
*/
glsl_emit_function_parameters :: proc(
    e: ^Glsl_Emitter,
    fn: ^Ir_Function,
    arg_names: []string,
) -> bool {
    sb := e.sb
    first := true
    for arg, i in fn.arguments {
        if glsl_is_handle_param_type(e, arg.ty) {
            continue
        }
        if !first {
            strings.write_string(sb, ", ")
        }
        first = false

        #partial switch inner in ir_type_get(e.m, arg.ty).inner {
        // Piggy-backed pointers become `in`/`inout` value parameters.
        case Ir_Pointer_Type:
            if inner.access == .Read {
                strings.write_string(sb, "in ")
            } else {
                strings.write_string(sb, "inout ")
            }
            if !glsl_write_type_decl(e, sb, inner.base, arg_names[i]) {
                return false
            }
        case:
            if !glsl_write_type_decl(e, sb, arg.ty, arg_names[i]) {
                return false
            }
        }
    }
    return true
}

/*
Emits one specialized helper function: signature, locals and body.

Inputs:

- `e`: emitter.
- `vi`: variant index in `e.function_variants`.

Note:

- Every local of the IR function is declared at the top of the body, which
  keeps GLSL scoping simple and matches WGSL's function-scope locals. When the
  body can fall off the end, a `return <zero>;` tail is added so GLSL (which
  requires every path to return) stays valid.
*/
glsl_emit_regular_function :: proc(e: ^Glsl_Emitter, vi: int) {
    if e.failed || vi < 0 || vi >= len(e.function_variants) {
        return
    }
    variant := &e.function_variants[vi]
    fh := variant.fn
    if int(fh) >= len(e.m.functions) {
        return
    }
    fn := &e.m.functions[int(fh)]
    // Bind the per-variant emission context.
    e.cur_fn = fn
    e.cur_fn_id = fh
    e.cur_variant = vi
    e.cur_bindings = variant.bindings
    e.cur_is_entry = false
    e.cur_has_return = fn.result != nil
    e.cur_ret_ty = Ir_Type_Handle(0xFFFF_FFFF)
    if result, has := fn.result.?; has {
        e.cur_ret_ty = result.ty
    }
    e.cur_arg_names = glsl_build_arg_names(e, fn)
    e.call_results = make(map[Ir_Expr_Handle]string, context.temp_allocator)

    sb := e.sb
    if !glsl_emit_function_return_type(e, fn) {
        return
    }
    strings.write_byte(sb, ' ')
    strings.write_string(sb, glsl_ensure_variant_name(e, vi))
    strings.write_byte(sb, '(')
    if !glsl_emit_function_parameters(e, fn, e.cur_arg_names) {
        return
    }
    strings.write_string(sb, ") {\n")

    // Declare every local at the top of the body with a zero value.
    for lh in fn.locals {
        if int(lh) >= len(e.m.locals) {
            continue
        }
        info := e.m.locals[int(lh)]
        glsl_write_indent_n(sb, 1)
        if !glsl_write_type_decl(e, sb, info.ty, glsl_local_name(e, lh)) {
            return
        }
        strings.write_string(sb, " = ")
        if !glsl_write_zero_value(e, sb, info.ty) {
            return
        }
        strings.write_string(sb, ";\n")
    }

    if !glsl_emit_stmt_list(e, fn.body, 1) {
        return
    }
    if e.failed {
        return
    }
    // GLSL requires a return on every path.
    if e.cur_has_return {
        needs_tail := len(fn.body) == 0
        if !needs_tail {
            last := ir_statement_get(e.m, fn.body[len(fn.body) - 1])
            _, is_return := last.kind.(Ir_Stmt_Return)
            needs_tail = !is_return
        }
        if needs_tail {
            glsl_write_indent_n(sb, 1)
            strings.write_string(sb, "return ")
            if !glsl_write_zero_value(e, sb, e.cur_ret_ty) {
                return
            }
            strings.write_string(sb, ";\n")
        }
    }
    strings.write_string(sb, "}\n\n")
}

/*
One array dimension of a workgroup variable being zero-initialized.

The index name is allocated while walking the type and reused when the leaf
loop reconstructs the dimension index from the flattened element index.
*/
Glsl_Workgroup_Zero_Dim :: struct {
    index: string,
    count: u32,
}

/*
Writes in-place zero assignments for one workgroup variable.

This mirrors Tint's `ZeroInitWorkgroupMemory` transform and Naga's workgroup
initialization: all array dimensions are flattened into one leaf-element
count distributed across the workgroup by linear local invocation index, and
nested indices are rebuilt from that flat index. Non-array leaves are written
by invocation 0. Distributing the loop avoids one invocation serializing a
large workgroup array and keeps each invocation's stores contiguous.

Inputs:

- `e`: emitter holding the module types and global names.
- `sb`: builder receiving the generated statements.
- `lvalue`: GLSL lvalue naming the workgroup variable or element to clear.
- `ty`: WGSL type of the lvalue.
- `indent`: indentation level for emitted statements.
- `threads`: linear workgroup thread count.
- `dimensions`: active array dimensions from the enclosing lvalue chain.

Returns:

- True when the statements were written, false on an unsupported type.
*/
glsl_write_workgroup_zero_lvalue :: proc(
    e: ^Glsl_Emitter,
    sb: ^strings.Builder,
    lvalue: string,
    ty: Ir_Type_Handle,
    indent: int,
    threads: u32,
    dimensions: ^[dynamic]Glsl_Workgroup_Zero_Dim,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    case Ir_Array_Type:
        count, ok := glsl_array_count(e.m, ty)
        if !ok || count == 0 {
            glsl_emit_unsupported(
                e,
                t.span,
                "GLSL cannot zero-initialize this workgroup array",
            )
            return false
        }
        zero_index := glsl_fresh_temp(e, "oda_zero_i_")
        append(dimensions, Glsl_Workgroup_Zero_Dim{index = zero_index, count = count})
        element_lvalue := fmt.tprintf("%s[%s]", lvalue, zero_index)
        ok = glsl_write_workgroup_zero_lvalue(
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
        for member, i in inner.members {
            member_lvalue := fmt.tprintf(
                "%s.%s",
                lvalue,
                glsl_struct_field_name(e, ty, i),
            )
            if !glsl_write_workgroup_zero_lvalue(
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
        flat_index := glsl_fresh_temp(e, "oda_zero_flat_")
        glsl_write_indent_n(sb, indent)
        fmt.sbprintf(sb, "for (uint %s = gl_LocalInvocationIndex; ", flat_index)
        fmt.sbprintf(sb, "%s < %du; %s += %du", flat_index, total, flat_index, threads)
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
            glsl_write_indent_n(sb, indent + 1)
            fmt.sbprintf(sb, "uint %s = %s;\n", dim.index, value)
        }
        glsl_write_indent_n(sb, indent + 1)
        strings.write_string(sb, lvalue)
        strings.write_string(sb, " = ")
        if !glsl_write_zero_value(e, sb, ty) {
            return false
        }
        strings.write_string(sb, ";\n")
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    }
    // A non-array top-level value is written by invocation 0 only, so no two
    // invocations race on the same shared slot.
    glsl_write_indent_n(sb, indent)
    strings.write_string(sb, "if (gl_LocalInvocationIndex == 0u) {\n")
    glsl_write_indent_n(sb, indent + 1)
    strings.write_string(sb, lvalue)
    strings.write_string(sb, " = ")
    if !glsl_write_zero_value(e, sb, ty) {
        return false
    }
    strings.write_string(sb, ";\n")
    glsl_write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

/*
Zero-initializes the workgroup variables used by a compute entry point.

Inputs:

- `e`: emitter whose preamble has declared the `shared` globals.

Returns:

- True on success or for non-compute stages, false after a diagnostic.

Note:

- Mirrors Naga's GLSL `write_workgroup_variables_initialization` and Tint's
  `ZeroInitWorkgroupMemory` transform, followed by `memoryBarrierShared()`
  and `barrier()` so every invocation observes the cleared shared memory.
*/
glsl_emit_workgroup_init :: proc(e: ^Glsl_Emitter) -> bool {
    if e.ep.stage != .Compute {
        return true
    }
    sb := e.sb
    threads :=
        u32(e.ep.workgroup_size[0]) *
        u32(e.ep.workgroup_size[1]) *
        u32(e.ep.workgroup_size[2])
    if threads == 0 {
        threads = 1
    }
    wrote := false
    dimensions := make([dynamic]Glsl_Workgroup_Zero_Dim, 0, 4, context.temp_allocator)
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] || e.m.globals[i].address_space != .Work_Group {
            continue
        }
        if !glsl_write_workgroup_zero_lvalue(
            e,
            sb,
            e.global_names[gh],
            e.m.globals[i].ty,
            1,
            threads,
            &dimensions,
        ) {
            return false
        }
        wrote = true
    }
    if wrote {
        glsl_write_indent_n(sb, 1)
        strings.write_string(sb, "memoryBarrierShared();\n")
        glsl_write_indent_n(sb, 1)
        strings.write_string(sb, "barrier();\n")
    }
    return true
}

/*
Emits `void main()` for the entry point.

Inputs:

- `e`: emitter; `e.entry_fn` is the WGSL entry point.

Note:

- Compute entry points zero-initialize used workgroup globals first. Entry
  parameters become locals initialised from the IO variables or builtins,
  locals are zero-initialised, private globals with non-constant initializers
  are initialised first, then the body runs and the epilogue writes
  `gl_Position`/`gl_PointSize` if the body did not return.
*/
glsl_emit_entry_main :: proc(e: ^Glsl_Emitter) {
    fn := e.entry_fn
    e.cur_fn = fn
    e.cur_fn_id = e.entry_fn_id
    e.cur_variant = 0
    if len(e.function_variants) > 0 {
        e.cur_bindings = e.function_variants[0].bindings
    }
    e.cur_is_entry = true
    e.cur_has_return = fn.result != nil
    e.cur_ret_ty = Ir_Type_Handle(0xFFFF_FFFF)
    if result, has := fn.result.?; has {
        e.cur_ret_ty = result.ty
    }
    e.cur_arg_names = glsl_build_arg_names(e, fn)
    e.call_results = make(map[Ir_Expr_Handle]string, context.temp_allocator)

    sb := e.sb
    // Entry points have no parameters and no return value.
    strings.write_string(sb, "void main() {\n")
    if !glsl_emit_workgroup_init(e) {
        return
    }

    // Entry parameters become locals initialised from the IO declarations.
    for arg, i in fn.arguments {
        if e.cur_arg_names[i] == "" {
            continue
        }
        glsl_write_indent_n(sb, 1)
        if !glsl_write_type_decl(e, sb, arg.ty, e.cur_arg_names[i]) {
            return
        }
        strings.write_string(sb, " = ")
        if !glsl_write_entry_input_value(e, arg.ty, arg.binding) {
            return
        }
        strings.write_string(sb, ";\n")
    }

    for lh in fn.locals {
        if int(lh) >= len(e.m.locals) {
            continue
        }
        info := e.m.locals[int(lh)]
        glsl_write_indent_n(sb, 1)
        if !glsl_write_type_decl(e, sb, info.ty, glsl_local_name(e, lh)) {
            return
        }
        strings.write_string(sb, " = ")
        if !glsl_write_zero_value(e, sb, info.ty) {
            return
        }
        strings.write_string(sb, ";\n")
    }

    // Non-constant global initializers run before the body.
    glsl_emit_private_global_inits(e)
    if e.failed {
        return
    }

    if !glsl_emit_stmt_list(e, fn.body, 1) {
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
    // Falling off the end still has to write the outputs.
    if !last_return {
        glsl_emit_entry_epilogue(e, 1)
    }
    strings.write_string(sb, "}\n")
}

/*
Writes the expression that reads an entry point input value.

Inputs:

- `e`: emitter.
- `ty`: input type.
- `binding`: IO binding of the value.

Returns:

- False when the value has no usable binding (a diagnostic is recorded).

Note:

- Locations read the emitted `in` variable (or the shared varying), builtins
  map to `gl_VertexID`, `gl_InstanceID` plus the `first_instance` uniform,
  `gl_FragCoord`, `gl_FrontFacing`, `gl_PointCoord`, `gl_SampleID`,
  `gl_SampleMaskIn[0]` and `gl_ViewID_OVR`; struct inputs are assembled into a
  constructor of per-member reads.
*/
glsl_write_entry_input_value :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
) -> bool {
    if b, has := binding.?; has {
        #partial switch bi in b {
        case Ir_Io_Location:
            strings.write_string(e.sb, glsl_location_io_name(e.ep.stage, false, bi.location))
            return true
        case Ir_Io_Builtin:
            #partial switch bi.builtin {
            // Builtin inputs map to the GLSL ES 3.00 builtins.
            case .Vertex_Index:
                strings.write_string(e.sb, "uint(gl_VertexID)")
            case .Instance_Index:
                // GL's `gl_InstanceID` never includes the draw's
                // `first_instance`, so the runtime supplies it through a
                // uniform (matching Dawn/Tint's immediate offset).
                strings.write_string(e.sb, "(uint(gl_InstanceID) + oda_first_instance)")
            case .Position, .Frag_Coord:
                strings.write_string(e.sb, "gl_FragCoord")
            case .Front_Facing:
                strings.write_string(e.sb, "gl_FrontFacing")
            case .Point_Coord:
                strings.write_string(e.sb, "gl_PointCoord")
            case .Sample_Index:
                strings.write_string(e.sb, "uint(gl_SampleID)")
            case .Sample_Mask:
                strings.write_string(e.sb, "uint(gl_SampleMaskIn[0])")
            case .View_Index:
                strings.write_string(e.sb, "uint(gl_ViewID_OVR)")
            case .Local_Invocation_Id:
                strings.write_string(e.sb, "gl_LocalInvocationID")
            case .Local_Invocation_Index:
                strings.write_string(e.sb, "gl_LocalInvocationIndex")
            case .Global_Invocation_Id:
                strings.write_string(e.sb, "gl_GlobalInvocationID")
            case .Workgroup_Id:
                strings.write_string(e.sb, "gl_WorkGroupID")
            case .Num_Workgroups:
                strings.write_string(e.sb, "gl_NumWorkGroups")
            case:
                glsl_emit_unsupported(e, e.ep.span, "unsupported entry point input builtin")
                return false
            }
            return true
        }
    }
    if int(ty) >= len(e.m.types) {
        glsl_emit_error(e, e.ep.span, "invalid entry point input type")
        return false
    }
    // Struct inputs are assembled member by member.
    if st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); is_struct {
        glsl_ensure_struct_names(e, ty)
        fmt.sbprintf(e.sb, "%s(", e.struct_names[ty])
        for member, i in st.members {
            if i > 0 {
                strings.write_string(e.sb, ", ")
            }
            if !glsl_write_entry_input_value(e, member.ty, member.binding) {
                return false
            }
        }
        strings.write_byte(e.sb, ')')
        return true
    }
    glsl_emit_error(e, e.ep.span, "entry point input has no IO binding")
    return false
}

/*
Writes the vertex epilogue that fixes up GLSL-specific defaults.

Inputs:

- `e`: emitter.
- `indent`: indentation level of the statements.

Note:

- WebGPU clip space has Y pointing up from a top-left framebuffer origin while
  GL window coordinates start at the bottom-left, so `gl_Position.y` is
  negated (matching Dawn/Tint and Naga's `ADJUST_COORDINATE_SPACE`). This
  stores WebGPU row 0 at GL texture row 0, keeping offscreen attachments
  aligned with sampled texture coordinates.
- WebGPU clip space has z in [0, 1] while GL uses [-1, 1], so `gl_Position.z`
  is remapped; `gl_PointSize` defaults to 1.0 when the shader does not write
  it. Fragment shaders need nothing here.
*/
glsl_emit_entry_epilogue :: proc(e: ^Glsl_Emitter, indent: int) {
    // Only vertex shaders need clip-space and point-size fixups.
    if e.ep.stage == .Vertex {
        if e.io_has_position_out {
            glsl_write_indent_n(e.sb, indent)
            // WebGPU's top-left framebuffer origin to GL's bottom-left origin.
            strings.write_string(e.sb, "gl_Position.y = -gl_Position.y;\n")
            glsl_write_indent_n(e.sb, indent)
            // [0, 1] depth to GL's [-1, 1].
            strings.write_string(e.sb, "gl_Position.z = gl_Position.z * 2.0 - gl_Position.w;\n")
        }
        // WebGL2 has no default point size, so set 1.0.
        if !e.io_has_point_size_out {
            glsl_write_indent_n(e.sb, indent)
            strings.write_string(e.sb, "gl_PointSize = 1.0;\n")
        }
    }
}

/*
Writes the lvalue of an entry point output.

Inputs:

- `e`: emitter.
- `ty`: output type (unused, kept for symmetry)
- `binding`: IO binding of the output.

Returns:

- False (with a diagnostic) for builtins that have no GLSL equivalent.

Note:

- Locations map to the emitted `out` variable or shared varying; builtins map
  to `gl_Position`, `gl_PointSize`, `gl_FragDepth` and `gl_SampleMask[0]`.
*/
glsl_write_output_target :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Ir_Io_Binding,
) -> bool {
    #partial switch bi in binding {
    // Output locations write the emitted `out` variable or varying.
    case Ir_Io_Location:
        strings.write_string(e.sb, glsl_location_io_name(e.ep.stage, true, bi.location))
        return true
    case Ir_Io_Builtin:
        #partial switch bi.builtin {
        case .Position:
            strings.write_string(e.sb, "gl_Position")
            return true
        case .Point_Size:
            strings.write_string(e.sb, "gl_PointSize")
            return true
        case .Frag_Depth:
            strings.write_string(e.sb, "gl_FragDepth")
            return true
        case .Sample_Mask:
            strings.write_string(e.sb, "gl_SampleMask[0]")
            return true
        case:
            glsl_emit_unsupported(e, e.ep.span, "unsupported entry point output builtin")
            return false
        }
    }
    _ = ty
    return false
}

/*
Writes the assignments that store one value into the entry point outputs.

Inputs:

- `e`: emitter.
- `ty`: output type.
- `binding`: IO binding.
- `value_expr`: expression holding the value.
- `indent`: indentation level.

Returns:

- False when the output has no usable binding or target.

Note:

- Struct outputs recurse per member, so a struct split across locations writes
  every member variable.
*/
glsl_emit_entry_output_value_expr :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    value_expr: string,
    indent: int,
) -> bool {
    if b, has := binding.?; has {
        glsl_write_indent_n(e.sb, indent)
        // `gl_SampleMask` is an `int` array, so the value is converted.
        if builtin, is_builtin := b.(Ir_Io_Builtin);
           is_builtin && builtin.builtin == .Sample_Mask {
            strings.write_string(e.sb, "gl_SampleMask[0] = int(")
            strings.write_string(e.sb, value_expr)
            strings.write_string(e.sb, ");\n")
            return true
        }
        if !glsl_write_output_target(e, ty, b) {
            return false
        }
        strings.write_string(e.sb, " = ")
        strings.write_string(e.sb, value_expr)
        strings.write_string(e.sb, ";\n")
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    // Struct outputs are stored member by member.
    if st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); is_struct {
        for member, i in st.members {
            field := glsl_struct_field_name(e, ty, i)
            child_expr := fmt.aprintf(
                "%s.%s",
                value_expr,
                field,
                allocator = context.temp_allocator,
            )
            if !glsl_emit_entry_output_value_expr(
                e,
                member.ty,
                member.binding,
                child_expr,
                indent,
            ) {
                return false
            }
        }
        return true
    }
    glsl_emit_error(e, e.ep.span, "entry point output has no IO binding")
    return false
}

/*
Emits a `return` inside the entry point.

Inputs:

- `e`: emitter.
- `value`: returned expression, when the entry point returns a value.
- `indent`: indentation level.

Returns:

- False when the value or the outputs cannot be emitted.

Note:

- The value is first stored in a temporary so it can be read several times
  (once per output), then the outputs are written, the epilogue runs and a
  plain `return;` ends the shader.
*/
glsl_emit_entry_return :: proc(
    e: ^Glsl_Emitter,
    value: Maybe(Ir_Expr_Handle),
    indent: int,
) -> bool {
    // Store the value first: it may feed several outputs.
    if value_handle, has_value := value.?; has_value {
        if result, has_result := e.entry_fn.result.?; has_result {
            temp := glsl_fresh_temp(e, "oda_ret_")
            glsl_write_indent_n(e.sb, indent)
            if !glsl_write_type_decl(e, e.sb, result.ty, temp) {
                return false
            }
            strings.write_string(e.sb, " = ")
            glsl_write_expr(e, value_handle)
            strings.write_string(e.sb, ";\n")
            if e.failed {
                return false
            }
            if !glsl_emit_entry_output_value_expr(e, result.ty, result.binding, temp, indent) {
                return false
            }
        }
    }
    // Always run the epilogue before returning.
    glsl_emit_entry_epilogue(e, indent)
    glsl_write_indent_n(e.sb, indent)
    strings.write_string(e.sb, "return;\n")
    return true
}

/*
Emits a list of statements in order.

Inputs:

- `e`: emitter.
- `stmts`: statement handles.
- `indent`: indentation level.

Returns:

- False as soon as the emitter fails.
*/
glsl_emit_stmt_list :: proc(e: ^Glsl_Emitter, stmts: []Ir_Stmt_Handle, indent: int) -> bool {
    // Statements are emitted in order and stop at the first failure.
    for sh in stmts {
        if e.failed {
            return false
        }
        if !glsl_emit_stmt(e, sh, indent) {
            return false
        }
    }
    return true
}

/*
Emits one statement.

Inputs:

- `e`: emitter.
- `sh`: statement handle.
- `indent`: indentation level.

Returns:

- False on a diagnostic (unsupported statement or emission failure).

Note:

- Every WGSL statement that GLSL ES 3.00 can express is lowered structurally
  (`if`/`else`, `switch`, `loop`, `return`, `discard`, `break`, `continue`)
  and expression statements get an explicit temporary so side effects are
  kept.
*/
glsl_emit_stmt :: proc(e: ^Glsl_Emitter, sh: Ir_Stmt_Handle, indent: int) -> bool {
    if e.failed || int(sh) >= len(e.m.statements) {
        return !e.failed
    }
    // Dispatch on the statement kind.
    stmt := ir_statement_get(e.m, sh)
    sb := e.sb
    #partial switch kind in stmt.kind {
    // Assignment to a pointer (local, global, UBO member, ...).
    case Ir_Stmt_Store:
        glsl_write_indent_n(sb, indent)
        if !glsl_write_lvalue(e, kind.pointer) {
            return false
        }
        strings.write_string(sb, " = ")
        glsl_write_expr(e, kind.value)
        strings.write_string(sb, ";\n")
        return !e.failed
    // Bare blocks keep their scope.
    case Ir_Stmt_Block:
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "{\n")
        if !glsl_emit_stmt_list(e, kind.stmts, indent + 1) {
            return false
        }
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    // `if`/`else` map directly; an empty reject list omits the `else`.
    case Ir_Stmt_If:
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "if (")
        glsl_write_expr(e, kind.condition)
        if e.failed {
            return false
        }
        strings.write_string(sb, ") {\n")
        if !glsl_emit_stmt_list(e, kind.accept, indent + 1) {
            return false
        }
        if len(kind.reject) > 0 {
            glsl_write_indent_n(sb, indent)
            strings.write_string(sb, "} else {\n")
            if !glsl_emit_stmt_list(e, kind.reject, indent + 1) {
                return false
            }
        }
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    case Ir_Stmt_Switch:
        return glsl_emit_switch_stmt(e, kind, indent)
    case Ir_Stmt_Loop:
        return glsl_emit_loop_stmt(e, kind, indent)
    // Entry return writes the outputs; helper return is a plain `return`.
    case Ir_Stmt_Return:
        if e.cur_is_entry {
            return glsl_emit_entry_return(e, kind.value, indent)
        }
        glsl_write_indent_n(sb, indent)
        if value, has := kind.value.?; has {
            strings.write_string(sb, "return ")
            glsl_write_expr(e, value)
            strings.write_string(sb, ";\n")
        } else {
            strings.write_string(sb, "return;\n")
        }
        return !e.failed
    case Ir_Stmt_Call:
        return glsl_emit_call_stmt(e, kind, stmt.span, indent)
    // Keep the side effect: store the expression in a temporary.
    case Ir_Stmt_Eval:
        expr := &e.m.expressions[int(kind.expr)]
        temp := glsl_fresh_temp(e, "oda_eval_")
        glsl_write_indent_n(sb, indent)
        if !glsl_write_type_decl(e, sb, expr.ty, temp) {
            return false
        }
        strings.write_string(sb, " = ")
        glsl_write_expr(e, kind.expr)
        strings.write_string(sb, ";\n")
        return !e.failed
    // `discard` and the loop control statements map one to one.
    case Ir_Stmt_Discard:
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "discard;\n")
        return true
    case Ir_Stmt_Break:
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "break;\n")
        return true
    case Ir_Stmt_Continue:
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "continue;\n")
        return true
    case Ir_Stmt_Image_Store:
        if !glsl_target_supports_compute(e.target) {
            glsl_emit_unsupported(
                e,
                stmt.span,
                "GLSL ES 3.00 (WebGL2) does not support storage textures",
            )
            return false
        }
        image_expr := &e.m.expressions[int(kind.image)]
        image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type)
        if !is_image || image.class != .Storage {
            glsl_emit_error(e, stmt.span, "textureStore operand is not a storage texture")
            return false
        }
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "imageStore(")
        if !glsl_write_image_sampler_operand(e, kind.image) {
            return false
        }
        strings.write_string(sb, ", ")
        if !glsl_write_image_integer_coord(e, image, kind.coordinate, kind.array_index) {
            return false
        }
        strings.write_string(sb, ", ")
        glsl_write_expr(e, kind.value)
        strings.write_string(sb, ");\n")
        return !e.failed
    case Ir_Stmt_Image_Atomic:
        glsl_emit_unsupported(
            e,
            stmt.span,
            "GLSL ES 3.00 (WebGL2) does not support atomic textures",
        )
        return false
    case Ir_Stmt_Debug_Printf:
        glsl_emit_unsupported(e, stmt.span, "GLSL ES 3.00 (WebGL2) does not support debugPrintf")
        return false
    case Ir_Stmt_Barrier:
        if !glsl_target_supports_compute(e.target) || kind.kind == .Subgroup {
            glsl_emit_unsupported(
                e,
                stmt.span,
                "GLSL ES 3.00 (WebGL2) does not support shader barriers",
            )
            return false
        }
        switch kind.kind {
        case .Workgroup:
            // Naga's GLSL backend emits both the shared-memory barrier and
            // the control barrier for a WGSL workgroupBarrier.
            glsl_write_indent_n(sb, indent)
            strings.write_string(sb, "memoryBarrierShared();\n")
            glsl_write_indent_n(sb, indent)
            strings.write_string(sb, "barrier();\n")
        case .Storage:
            glsl_write_indent_n(sb, indent)
            strings.write_string(sb, "memoryBarrierBuffer();\n")
        case .Texture:
            glsl_write_indent_n(sb, indent)
            strings.write_string(sb, "memoryBarrierImage();\n")
        case .Subgroup:
        }
        return true
    case Ir_Stmt_Atomic:
        glsl_emit_unsupported(e, stmt.span, "GLSL ES 3.00 (WebGL2) does not support atomics")
        return false
    }
    return true
}

/*
Emits a `switch` statement.

Inputs:

- `e`: emitter.
- `kind`: switch statement.
- `indent`: indentation level.

Returns:

- False when the selector handle is out of range, when the selector is not
  `i32`/`u32`, when a case label is not a constant, or when emission fails.

Note:

- GLSL ES 3.00 only allows integer selectors, so float/bool switches are
  rejected. Each WGSL case body is wrapped in its own block terminated by
  `break;` because WGSL cases never fall through.
*/
glsl_emit_switch_stmt :: proc(e: ^Glsl_Emitter, kind: Ir_Stmt_Switch, indent: int) -> bool {
    sb := e.sb
    // Check the selector handle before reading the expression it names.
    if int(kind.selector) >= len(e.m.expressions) {
        glsl_emit_error(e, {}, "switch selector handle out of range in GLSL ES backend")
        return false
    }
    selector_expr := &e.m.expressions[int(kind.selector)]
    sel_shape, shape_ok := glsl_get_type_shape(e.m, selector_expr.ty)
    sel_span := selector_expr.span
    // GLSL only allows integer switch selectors.
    if !shape_ok ||
       sel_shape.kind != .Scalar ||
       (sel_shape.scalar != .I32 && sel_shape.scalar != .U32) {
        glsl_emit_unsupported(e, sel_span, "GLSL ES 3.00 switch selector must be i32 or u32")
        return false
    }
    glsl_write_indent_n(sb, indent)
    strings.write_string(sb, "switch (")
    glsl_write_expr(e, kind.selector)
    if e.failed {
        return false
    }
    strings.write_string(sb, ") {\n")
    // Every case body is a block ending in `break`.
    for c in kind.cases {
        if c.is_default {
            glsl_write_indent_n(sb, indent + 1)
            strings.write_string(sb, "default:\n")
        }
        for sel in c.selectors {
            value, ok := glsl_eval_const_scalar_expr(e.m, sel.value)
            if !ok {
                glsl_emit_unsupported(
                    e,
                    sel.span,
                    "GLSL ES switch case label is not a scalar constant",
                )
                return false
            }
            glsl_write_indent_n(sb, indent + 1)
            strings.write_string(sb, "case ")
            glsl_write_scalar_literal(sb, sel_shape.scalar, value)
            strings.write_string(sb, ":\n")
        }
        glsl_write_indent_n(sb, indent + 1)
        strings.write_string(sb, "{\n")
        if !glsl_emit_stmt_list(e, c.body, indent + 2) {
            return false
        }
        glsl_write_indent_n(sb, indent + 2)
        strings.write_string(sb, "break;\n")
        glsl_write_indent_n(sb, indent + 1)
        strings.write_string(sb, "}\n")
    }
    glsl_write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

/*
Emits a `loop` statement, including its continuing block.

Inputs:

- `e`: emitter.
- `kind`: loop statement.
- `indent`: indentation level.

Returns:

- False when the body or the continuing block cannot be emitted.

Note:

- Without `continuing`/`break if` this is a plain `while (true)`. Otherwise
  the loop is wrapped in an extra block with a `bool` gate: the first
  iteration skips the continuing block, later iterations run it before the
  body, and `break if` breaks right after it. Because the gate is checked at
  the top of every iteration, a `continue` in the body still runs the
  continuing block, exactly like WGSL.
*/
glsl_emit_loop_stmt :: proc(e: ^Glsl_Emitter, kind: Ir_Stmt_Loop, indent: int) -> bool {
    sb := e.sb
    // Without continuing the loop is a plain `while (true)`.
    has_continuing := len(kind.continuing) > 0 || kind.break_if != nil
    if !has_continuing {
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "while (true) {\n")
        if !glsl_emit_stmt_list(e, kind.body, indent + 1) {
            return false
        }
        glsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    }
    // Unique gate variable per loop.
    gate := fmt.aprintf("oda_loop_init_%d", e.loop_counter, allocator = context.temp_allocator)
    e.loop_counter += 1
    glsl_write_indent_n(sb, indent)
    strings.write_string(sb, "{\n")
    glsl_write_indent_n(sb, indent + 1)
    fmt.sbprintf(sb, "bool %s = true;\n", gate)
    glsl_write_indent_n(sb, indent + 1)
    strings.write_string(sb, "while (true) {\n")
    glsl_write_indent_n(sb, indent + 2)
    fmt.sbprintf(sb, "if (!%s) {{\n", gate)
    if !glsl_emit_stmt_list(e, kind.continuing, indent + 3) {
        return false
    }
    // `break if` runs after the continuing block.
    if break_if, has_break_if := kind.break_if.?; has_break_if {
        glsl_write_indent_n(sb, indent + 3)
        strings.write_string(sb, "if (")
        glsl_write_expr(e, break_if)
        if e.failed {
            return false
        }
        strings.write_string(sb, ") {\n")
        glsl_write_indent_n(sb, indent + 4)
        strings.write_string(sb, "break;\n")
        glsl_write_indent_n(sb, indent + 3)
        strings.write_string(sb, "}\n")
    }
    glsl_write_indent_n(sb, indent + 2)
    strings.write_string(sb, "}\n")
    glsl_write_indent_n(sb, indent + 2)
    fmt.sbprintf(sb, "%s = false;\n", gate)
    if !glsl_emit_stmt_list(e, kind.body, indent + 2) {
        return false
    }
    glsl_write_indent_n(sb, indent + 1)
    strings.write_string(sb, "}\n")
    glsl_write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

/*
Emits a call statement to a helper function.

Inputs:

- `e`: emitter.
- `call`: call statement.
- `span`: source location.
- `indent`: indentation level.

Returns:

- False on an internal error or emission failure.

Note:

- Calls to entry points and to out-of-range functions are rejected. A call
  with a result becomes `T oda_call_N = fn(...);` and the temporary is
  recorded so later reads of the result expression use it. Image and sampler
  arguments are specialized away and uniform-pointer arguments are
  materialised as struct values.
*/
glsl_emit_call_stmt :: proc(
    e: ^Glsl_Emitter,
    call: Ir_Stmt_Call,
    span: Diag_Span,
    indent: int,
) -> bool {
    // Validate the callee before touching it.
    if int(call.function) >= len(e.m.functions) {
        glsl_emit_error(e, span, "call to out-of-range function")
        return false
    }
    callee := &e.m.functions[int(call.function)]
    if e.is_entry_fn[call.function] {
        glsl_emit_error(e, span, "calling an entry point is not allowed")
        return false
    }
    caller_ctx := Glsl_Scan_Ctx {
        e        = e,
        fn       = e.cur_fn,
        fn_id    = e.cur_fn_id,
        variant  = e.cur_variant,
        bindings = e.cur_bindings,
    }
    callee_variant, resolved := glsl_resolve_call_variant(e, &caller_ctx, call, span)
    if !resolved {
        return false
    }
    fn_name := glsl_ensure_variant_name(e, callee_variant)
    sb := e.sb
    glsl_write_indent_n(sb, indent)

    temp := ""
    // A call with a result binds it to a temporary.
    if result_handle, has := call.result.?; has {
        res_expr := &e.m.expressions[int(result_handle)]
        temp = glsl_fresh_temp(e, "oda_call_")
        if !glsl_write_type_decl(e, sb, res_expr.ty, temp) {
            return false
        }
        strings.write_string(sb, " = ")
        e.call_results[result_handle] = temp
    }
    strings.write_string(sb, fn_name)
    strings.write_byte(sb, '(')
    first := true
    // Image and sampler arguments are specialized away; only value and
    // pointer parameters are passed.
    for param, i in callee.arguments {
        if glsl_is_handle_param_type(e, param.ty) {
            continue
        }
        if i >= len(call.args) {
            glsl_emit_error(e, span, "call argument count mismatch")
            return false
        }
        if !first {
            strings.write_string(sb, ", ")
        }
        first = false
        if ptr, is_ptr := ir_type_get(e.m, param.ty).inner.(Ir_Pointer_Type);
           is_ptr && ptr.address_space == .Uniform {
            if !glsl_write_uniform_pointer_argument(e, call.args[i]) {
                return false
            }
        } else {
            glsl_write_expr(e, call.args[i])
            if e.failed {
                return false
            }
        }
    }
    strings.write_string(sb, ");\n")
    return !e.failed
}

/*
Writes a call argument that is a pointer into a uniform buffer.

Inputs:

- `e`: emitter.
- `arg`: argument expression handle.

Returns:

- False when emission failed.

Note:

- GLSL has no pointers into uniform blocks, so the argument is passed by
  value: a whole UBO struct is rebuilt with `glsl_write_ubo_struct_value`, a
  tight `matCx2` (or an element of it) is read column by column, and anything
  else falls through to the normal expression emitter.
*/
glsl_write_uniform_pointer_argument :: proc(e: ^Glsl_Emitter, arg: Ir_Expr_Handle) -> bool {
    if int(arg) >= len(e.m.expressions) {
        return false
    }
    arg_expr := &e.m.expressions[int(arg)]
    // Whole UBO struct passed by value.
    if global_ref, is_global := arg_expr.kind.(Ir_Expr_Global_Reference); is_global {
        if int(global_ref.global) < len(e.m.globals) {
            g := &e.m.globals[int(global_ref.global)]
            if g.address_space == .Uniform {
                if _, is_struct := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type); is_struct {
                    return glsl_write_ubo_struct_value(e, global_ref.global, g.ty)
                }
            }
        }
    }
    if _, ok := glsl_resolve_ubo_tight_matrix_ptr(e, arg); ok {
        return glsl_try_write_ubo_tight_load(e, arg)
    }
    if int(arg) < len(e.m.expressions) {
        if acc, is_acc := arg_expr.kind.(Ir_Expr_Access_Index); is_acc {
            if _, ok := glsl_resolve_ubo_tight_matrix_ptr(e, acc.base); ok {
                return glsl_try_write_ubo_tight_load(e, arg)
            }
        }
    }
    glsl_write_expr(e, arg)
    return !e.failed
}
