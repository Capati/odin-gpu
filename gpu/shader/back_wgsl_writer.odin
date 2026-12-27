package shader
import "base:runtime"
import "core:fmt"
import "core:strings"

/*
WGSL source writer for the typed IR.

The writer prints a `Module` back to WGSL source. It covers the subset of the
language the IR models and is the inverse of the front end, which makes it the
tool for the round-trip tests (WGSL -> IR -> WGSL -> IR) and for debugging the
lowering. It is not a source formatter: comments, the original formatting and
the spelling of expressions that the lowering desugared are not preserved.

A write is two passes. `wgslgen_write_module_to` first runs `wgslgen_scan_module`
to decide which module-level directives are needed, then
`wgslgen_write_module_parts` emits directives, structs, constants, overrides,
globals and functions in that order.
Directives cannot be derived from the declaration tables alone: `enable f16`
has no extension-feature bit and several extensions are implied by expression
or statement kinds, so the pre-scan walks the type, expression and statement
tables. Module-scope `diagnostic(...)` severity overrides are re-emitted from
the modes recorded on the module.

Values that cannot be written inline keep their meaning through hoisting: call
results, atomic results, ray query results and struct bases that were loaded
through a pointer chain become `let` bindings in a prelude buffer, which is
flushed before the statement that needs them.

Literals are spelled so that they survive a lexer round-trip: the `i32` and
`i64` minima are written as a subtraction of representable values, NaN and the
infinities as `bitcast` calls over the raw bit pattern, and floats always carry
a decimal point or an exponent plus the type suffix.
*/

/*
Mutable state of one module write.

A writer is created per `wgslgen_write_module_to` call, borrows the module and
the output builder, and owns every temporary allocation it makes: the name maps,
the generated names and the temp counter.
*/
Wgslgen_Writer :: struct {
    // Module being written; the writer only reads it.
    m:                ^Ir_Module,
    // Builder the module text is appended to.
    sb:               ^strings.Builder,
    // Function whose body is currently being written.
    cur_fn:           ^Ir_Function,
    // Whether `cur_fn` is valid; set only while a function body is written.
    has_cur_fn:       bool,
    // Whether the module needs `enable f16;`.
    uses_f16:         bool,
    // Whether an `immediate` address space was seen. Recorded by the
    // pre-scan; the write does not emit a directive for it.
    uses_immediate:   bool,
    // Whether the module needs `enable packed_4x8_integer_dot_product;`.
    uses_packed_dot:  bool,
    // Whether the module needs `enable subgroups;`.
    uses_subgroups:   bool,
    // Current block nesting depth, in indentation levels.
    indent:           int,
    // Local handle to unique name for the function being written.
    local_names:      map[Ir_Local_Handle]string,
    // Call result expression to the `let` binding that holds it.
    call_result:      map[Ir_Expr_Handle]string,
    // Atomic result expression to the `let` binding that holds it.
    atomic_result:    map[Ir_Expr_Handle]string,
    // Ray query result expression to the `let` binding that holds it.
    ray_query_result: map[Ir_Expr_Handle]string,
    // Counter behind the generated `_tmp`, `_rq` and `_val` names. It restarts
    // at zero for every function, while `used_names` remembers the names
    // already handed out, so a later function never repeats an earlier one.
    temp_counter:     int,
    // Names of predeclared result structs, which must not be redeclared.
    predeclared:      map[string]bool,
    // Every string the writer allocated, freed with the writer state.
    owned_strings:    [dynamic]string,
    // Buffer statement preludes are hoisted into; nil outside a statement.
    pre:              ^strings.Builder,
    // Names a generated name must not capture: module-scope names, arguments,
    // locals and every temporary handed out so far. It is never cleared, so it
    // only grows during a write.
    used_names:       map[string]bool,
}

/*
Writes `m` to WGSL and returns the source.

The module is not modified: every table it owns is only read while the text is
built.

Inputs:

- `m`: Module to write; only read.
- `allocator`: Allocator of the returned buffer, defaulting to the context
  allocator.

Returns:

- The WGSL source, whose backing buffer the caller releases with
  `delete(source, allocator)`.
*/
wgslgen_write_module :: proc(m: ^Ir_Module, allocator: runtime.Allocator) -> string {
    // The builder becomes the returned string, so it is created on the
    // caller's allocator instead of being copied out of a temporary one.
    old_allocator := context.allocator
    context.allocator = allocator
    defer context.allocator = old_allocator
    sb := strings.builder_make(allocator)
    wgslgen_write_module_to(&sb, m)
    return strings.to_string(sb)
}

/*
Writes `m` to `sb` and leaves the builder allocated for the caller.

This is the whole write: it allocates the per-write state, registers the
predeclared struct names, runs the directive pre-scan and emits the module
parts. Every temporary allocation is released by the deferred cleanup, so the
caller only owns the contents of the builder.
*/
wgslgen_write_module_to :: proc(sb: ^strings.Builder, m: ^Ir_Module) {
    // The writer borrows the module and the output builder; every other
    // allocation it makes is released before this proc returns.
    w := Wgslgen_Writer {
        m  = m,
        sb = sb,
    }
    w.owned_strings.allocator = context.allocator
    w.local_names = make(map[Ir_Local_Handle]string)
    w.call_result = make(map[Ir_Expr_Handle]string)
    w.atomic_result = make(map[Ir_Expr_Handle]string)
    w.ray_query_result = make(map[Ir_Expr_Handle]string)
    w.predeclared = make(map[string]bool)
    w.used_names = make(map[string]bool)
    w.predeclared["RayDesc"] = true
    w.predeclared["RayIntersection"] = true
    w.predeclared["__frexp_result_f32"] = true
    w.predeclared["__frexp_result_f16"] = true
    w.predeclared["__modf_result_f32"] = true
    w.predeclared["__modf_result_f16"] = true
    w.predeclared["__atomic_compare_exchange_result_i32"] = true
    w.predeclared["__atomic_compare_exchange_result_u32"] = true
    w.predeclared["__atomic_compare_exchange_result_i64"] = true
    w.predeclared["__atomic_compare_exchange_result_u64"] = true
    for base in ([?]string{"__frexp_result_", "__modf_result_"}) {
        name_f32 := wgslgen_writer_make_name(&w, "%sf32", base)
        name_f16 := wgslgen_writer_make_name(&w, "%sf16", base)
        w.predeclared[name_f32] = true
        w.predeclared[name_f16] = true
        for n in 2 ..= 4 {
            name_vec_f32 := wgslgen_writer_make_name(&w, "%svec%d_f32", base, n)
            name_vec_f16 := wgslgen_writer_make_name(&w, "%svec%d_f16", base, n)
            w.predeclared[name_vec_f32] = true
            w.predeclared[name_vec_f16] = true
        }
    }

    // Release the per-write state: the name maps, the owned names and the
    // predeclared name table.
    defer {
        delete(w.local_names)
        delete(w.call_result)
        delete(w.atomic_result)
        delete(w.ray_query_result)
        delete(w.predeclared)
        delete(w.used_names)
        for name in w.owned_strings {
            delete(name)
        }
        delete(w.owned_strings)
    }

    // The pre-scan decides which directives are needed; the second pass writes
    // the module with the state it collected.
    wgslgen_scan_module(&w)
    wgslgen_write_module_parts(&w)
}

/*
Formats a name and takes ownership of it.

`fmt.aprintf` allocates, so the result is recorded in `owned_strings` to keep
it valid for the whole write and to have it freed with the writer state.
*/
@(private = "file")
wgslgen_writer_make_name :: proc(w: ^Wgslgen_Writer, format: string, args: ..any) -> string {
    // `fmt.aprintf` allocates on the context allocator, so the pointer has to
    // be recorded to be freed with the rest of the write.
    name := fmt.aprintf(format, ..args)
    append(&w.owned_strings, name)
    return name
}

/*
Returns an unused name of the form `<prefix><n>`.

The counter is shared by every temporary of the current function and each
candidate is checked against `used_names`, so a generated name never captures a
module-scope name, an argument or a local.
*/
@(private = "file")
wgslgen_writer_new_temp :: proc(w: ^Wgslgen_Writer, prefix: string) -> string {
    // Skip candidates that a module-scope name, an argument, a local or an
    // earlier temporary already took.
    for {
        name := wgslgen_writer_make_name(w, "%s%d", prefix, w.temp_counter)
        w.temp_counter += 1
        if !w.used_names[name] {
            w.used_names[name] = true
            return name
        }
    }
}

/*
Collects the module-level directives the write has to emit.

`required_features` already carries the extensions the lowering validated, but
`enable f16` has no feature bit and the packed dot product and subgroups
extensions can be implied by an expression or statement kind, so the type,
expression, statement, constant, override and function tables are scanned too.
*/
wgslgen_scan_module :: proc(w: ^Wgslgen_Writer) {
    m := w.m
    // The two extensions the lowering records as feature bits are taken
    // straight from them; every other directive is discovered below.
    if .Packed_4x8_Integer_Dot_Product in m.required_features {
        w.uses_packed_dot = true
    }
    if .Subgroups in m.required_features {
        w.uses_subgroups = true
    }
    // `enable f16` has no feature bit, so the type table is walked for any
    // f16 scalar, however deeply it is nested.
    for t in m.types {
        #partial switch inner in t.inner {
        case Ir_Scalar_Type:
            if inner.kind == .F16 {
                w.uses_f16 = true
            }
        case Ir_Vector_Type:
            if inner.scalar == .F16 {
                w.uses_f16 = true
            }
        case Ir_Matrix_Type:
            if inner.scalar == .F16 {
                w.uses_f16 = true
            }
        case Ir_Atomic_Type:
            if inner.scalar == .F16 {
                w.uses_f16 = true
            }
        case Ir_Cooperative_Matrix_Type:
            if inner.scalar == .F16 {
                w.uses_f16 = true
            }
        case Ir_Pointer_Type:
            if inner.address_space == .Immediate {
                w.uses_immediate = true
            }
        }
    }
    // The immediate address space can also show up on a global declaration.
    for g in m.globals {
        if g.address_space == .Immediate {
            w.uses_immediate = true
        }
    }
    // Subgroup expressions imply `enable subgroups;` on their own, because a
    // module can reach them without an `enable` directive in its source.
    for e in m.expressions {
        #partial switch _ in e.kind {
        case Ir_Expr_Subgroup_Collective,
             Ir_Expr_Subgroup_Ballot,
             Ir_Expr_Subgroup_Elect,
             Ir_Expr_Subgroup_Gather:
            w.uses_subgroups = true
        }
    }
    // A subgroup barrier is a statement, so it needs its own pass.
    for s in m.statements {
        if barrier, is_barrier := s.kind.(Ir_Stmt_Barrier);
           is_barrier && barrier.kind == .Subgroup {
            w.uses_subgroups = true
        }
    }
    // Check constants and overrides for f16 types not otherwise referenced.
    for c in m.constants {
        if wgslgen_type_uses_f16(w, c.ty) {
            w.uses_f16 = true
        }
    }
    for o in m.overrides {
        if wgslgen_type_uses_f16(w, o.ty) {
            w.uses_f16 = true
        }
    }
    // Function signatures are the last place an f16 type can hide without a
    // declaration that mentions it.
    for f in m.functions {
        if res, has := f.result.?; has && wgslgen_type_uses_f16(w, res.ty) {
            w.uses_f16 = true
        }
        for arg in f.arguments {
            if wgslgen_type_uses_f16(w, arg.ty) {
                w.uses_f16 = true
            }
        }
    }
}

/*
Reports whether `ty` mentions `f16`, directly or through a nested type.

The search follows pointer, array and binding array bases and inspects every
struct member, so a type that only exists in the type table still pulls in
`enable f16;`.
*/
wgslgen_type_uses_f16 :: proc(w: ^Wgslgen_Writer, ty: Ir_Type_Handle) -> bool {
    // An invalid handle carries no type at all, so it cannot mention `f16`.
    if ty == Ir_Type_Handle(0xFFFF_FFFF) {
        return false
    }
    t := ir_type_get(w.m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        return inner.kind == .F16
    case Ir_Vector_Type:
        return inner.scalar == .F16
    case Ir_Matrix_Type:
        return inner.scalar == .F16
    case Ir_Atomic_Type:
        return inner.scalar == .F16
    case Ir_Cooperative_Matrix_Type:
        return inner.scalar == .F16
    case Ir_Pointer_Type:
        return wgslgen_type_uses_f16(w, inner.base)
    case Ir_Array_Type:
        return wgslgen_type_uses_f16(w, inner.base)
    case Ir_Struct_Type:
        // A struct has no scalar kind of its own; only its members can use
        // `f16`.
        for member in inner.members {
            if wgslgen_type_uses_f16(w, member.ty) {
                return true
            }
        }
    case Ir_Binding_Array_Type:
        return wgslgen_type_uses_f16(w, inner.base)
    }
    return false
}

/*
Returns the WGSL spelling of a diagnostic severity mode.

`.Default` means the module carried no `diagnostic` directive for the rule and
is never written; it maps to `error` because that is the language default.
*/
@(private = "file")
wgslgen_writer_diagnostic_mode_name :: proc(mode: Ir_Diagnostic_Mode) -> string {
    // One case per mode, so a new mode cannot be written as an empty keyword.
    switch mode {
    case .Default:
        return "error"
    case .Error:
        return "error"
    case .Warning:
        return "warning"
    case .Info:
        return "info"
    case .Off:
        return "off"
    }
    return "error"
}

/*
Emits the directives and every module-scope declaration of the module.

Directives come first, `enable` before `requires` before `diagnostic`, followed
by structs, named constants, overrides, globals and functions. A blank line
separates each non-empty group.
*/
wgslgen_write_module_parts :: proc(w: ^Wgslgen_Writer) {
    m := w.m
    if w.uses_f16 {
        strings.write_string(w.sb, "enable f16;\n")
    }
    if w.uses_packed_dot || .Packed_4x8_Integer_Dot_Product in m.required_features {
        strings.write_string(w.sb, "enable packed_4x8_integer_dot_product;\n")
    }
    if w.uses_subgroups || .Subgroups in m.required_features {
        strings.write_string(w.sb, "enable subgroups;\n")
    }
    if .Clip_Distances in m.required_features {
        strings.write_string(w.sb, "enable clip_distances;\n")
    }
    if .Primitive_Index in m.required_features {
        strings.write_string(w.sb, "enable primitive_index;\n")
    }
    if .Draw_Index in m.required_features {
        strings.write_string(w.sb, "enable draw_index;\n")
    }
    if .Dual_Source_Blending in m.required_features {
        strings.write_string(w.sb, "enable dual_source_blending;\n")
    }
    if .Per_Vertex in m.required_features {
        strings.write_string(w.sb, "enable per_vertex;\n")
    }
    if .Debug_Printf in m.required_features {
        strings.write_string(w.sb, "enable debug_printf;\n")
    }
    if .Binding_Array in m.required_features {
        strings.write_string(w.sb, "enable binding_array;\n")
    }
    if .Cooperative_Matrix in m.required_features {
        strings.write_string(w.sb, "enable cooperative_matrix;\n")
    }
    if .Ray_Query in m.required_features {
        strings.write_string(w.sb, "enable ray_query;\n")
    }
    if .Mesh_Shader in m.required_features {
        strings.write_string(w.sb, "enable mesh_shader;\n")
    }
    if .Ray_Tracing_Pipeline in m.required_features {
        strings.write_string(w.sb, "enable ray_tracing_pipeline;\n")
    }
    if .Ray_Tracing_Invocation_Reorder in m.required_features {
        strings.write_string(w.sb, "enable ray_tracing_invocation_reorder;\n")
    }
    if .Subgroup_Size_Control in m.required_features {
        strings.write_string(w.sb, "enable subgroup_size_control;\n")
    }
    if .Atomic_Vec2u_Min_Max in m.required_features {
        strings.write_string(w.sb, "enable atomic_vec2u_min_max;\n")
    }
    if .Fragment_Depth in m.required_features {
        strings.write_string(w.sb, "requires fragment_depth;\n")
    }
    if .Linear_Indexing in m.required_features {
        strings.write_string(w.sb, "requires linear_indexing;\n")
    }
    if .Subgroup_Id in m.required_features {
        strings.write_string(w.sb, "requires subgroup_id;\n")
    }
    if .Readonly_Readwrite_Storage_Textures in m.required_features {
        strings.write_string(w.sb, "requires readonly_and_readwrite_storage_textures;\n")
    }
    if .Texture_Formats_Tier1 in m.required_features {
        strings.write_string(w.sb, "requires texture_formats_tier1;\n")
    }
    if .Uniform_Buffer_Standard_Layout in m.required_features {
        strings.write_string(w.sb, "requires uniform_buffer_standard_layout;\n")
    }
    if .Texture_And_Sampler_Let in m.required_features {
        strings.write_string(w.sb, "requires texture_and_sampler_let;\n")
    }
    if .Pointer_Composite_Access in m.required_features {
        strings.write_string(w.sb, "requires pointer_composite_access;\n")
    }
    if .Swizzle_Assignment in m.required_features {
        strings.write_string(w.sb, "requires swizzle_assignment;\n")
    }
    if .Unrestricted_Pointer_Parameters in m.required_features {
        strings.write_string(w.sb, "requires unrestricted_pointer_parameters;\n")
    }
    if .Unrestricted_Aliasing in m.required_features {
        strings.write_string(w.sb, "requires unrestricted_aliasing;\n")
    }
    if .Buffer_View in m.required_features {
        strings.write_string(w.sb, "requires buffer_view;\n")
    }
    if .Subgroup_Uniformity in m.required_features {
        strings.write_string(w.sb, "requires subgroup_uniformity;\n")
    }
    // Module-scope diagnostic severity overrides. The IR keeps the resolved
    // mode rather than the directive, so the only way the written module is
    // validated with the same rules is to emit the directive again.
    if m.derivative_uniformity_mode != .Default {
        fmt.sbprintf(
            w.sb,
            "diagnostic(%s, derivative_uniformity);\n",
            wgslgen_writer_diagnostic_mode_name(m.derivative_uniformity_mode),
        )
    }
    if m.subgroup_uniformity_mode != .Default {
        fmt.sbprintf(
            w.sb,
            "diagnostic(%s, subgroup_uniformity);\n",
            wgslgen_writer_diagnostic_mode_name(m.subgroup_uniformity_mode),
        )
    }
    if w.uses_f16 ||
       w.uses_packed_dot ||
       w.uses_subgroups ||
       card(m.required_features) > 0 ||
       m.derivative_uniformity_mode != .Default ||
       m.subgroup_uniformity_mode != .Default {
        strings.write_byte(w.sb, '\n')
    }

    // Struct declarations (skipping predeclared result structs).
    struct_count := 0
    for t in m.types {
        if st, is_struct := t.inner.(Ir_Struct_Type); is_struct {
            if w.predeclared[st.name] {
                continue
            }
            wgslgen_write_struct_def(w, st)
            struct_count += 1
        }
    }
    if struct_count > 0 {
        strings.write_byte(w.sb, '\n')
    }

    // Named constants.
    named_const_count := 0
    for c in m.constants {
        if len(c.name) == 0 {
            continue
        }
        fmt.sbprintf(w.sb, "const %s: ", c.name)
        wgslgen_write_type(w, c.ty)
        strings.write_string(w.sb, " = ")
        wgslgen_write_const_value(w, c.ty, c.value)
        strings.write_string(w.sb, ";\n")
        named_const_count += 1
    }
    if named_const_count > 0 {
        strings.write_byte(w.sb, '\n')
    }

    // Overrides.
    for o in m.overrides {
        if id, has_id := o.id.?; has_id {
            fmt.sbprintf(w.sb, "@id(%d) ", id)
        }
        fmt.sbprintf(w.sb, "override %s: ", o.name)
        wgslgen_write_type(w, o.ty)
        if init_expr, has_init := o.init_expr.?; has_init {
            strings.write_string(w.sb, " = ")
            wgslgen_write_expr(w, init_expr)
        }
        strings.write_string(w.sb, ";\n")
    }
    if len(m.overrides) > 0 {
        strings.write_byte(w.sb, '\n')
    }

    // Global variables.
    for g in m.globals {
        if binding, has_binding := g.binding.?; has_binding {
            fmt.sbprintf(w.sb, "@group(%d) @binding(%d) ", binding.group, binding.binding)
        }
        strings.write_string(w.sb, "var")
        if g.address_space != .Handle && g.address_space != .Private {
            fmt.sbprintf(w.sb, "<%s", ir_address_space_name(g.address_space))
            if g.address_space == .Storage {
                fmt.sbprintf(w.sb, ", %s", ir_access_mode_name(g.access))
            }
            strings.write_byte(w.sb, '>')
        } else if g.address_space == .Private {
            strings.write_string(w.sb, "<private>")
        }
        fmt.sbprintf(w.sb, " %s: ", g.name)
        wgslgen_write_type(w, g.ty)
        if init_const, has_init := g.init.?; has_init {
            strings.write_string(w.sb, " = ")
            wgslgen_write_const_value(w, g.ty, init_const)
        } else if init_expr, has_init_expr := g.init_expr.?; has_init_expr {
            strings.write_string(w.sb, " = ")
            wgslgen_write_expr(w, init_expr)
        }
        strings.write_string(w.sb, ";\n")
    }
    if len(m.globals) > 0 {
        strings.write_byte(w.sb, '\n')
    }

    // Functions.
    for &f, fi in m.functions {
        if fi > 0 {
            strings.write_byte(w.sb, '\n')
        }
        wgslgen_write_function(w, &f, Ir_Function_Handle(fi))
    }
}

/*
Writes the WGSL spelling of `ty`.

Pointers include their address space and, for the storage space, the access
mode. Arrays and binding arrays include the override name when their size is an
override, and omit the size when it is runtime-sized.
*/
@(private = "file")
wgslgen_write_type :: proc(w: ^Wgslgen_Writer, ty: Ir_Type_Handle) {
    // One case per type the IR can spell. The switch is partial because an
    // invalid handle has nothing to write, not even a placeholder.
    t := ir_type_get(w.m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        // Scalars, vectors, matrices and atomics are spelled from their scalar
        // kind; only the constructor around it differs.
        strings.write_string(w.sb, ir_scalar_kind_name(inner.kind))
    case Ir_Vector_Type:
        fmt.sbprintf(w.sb, "vec%d<%s>", inner.size, ir_scalar_kind_name(inner.scalar))
    case Ir_Matrix_Type:
        fmt.sbprintf(
            w.sb,
            "mat%dx%d<%s>",
            inner.columns,
            inner.rows,
            ir_scalar_kind_name(inner.scalar),
        )
    case Ir_Atomic_Type:
        // The vector atomics are the only ones that are not a bare scalar.
        if inner.vector_size == 2 {
            fmt.sbprintf(w.sb, "atomic<vec2<%s>>", ir_scalar_kind_name(inner.scalar))
        } else {
            fmt.sbprintf(w.sb, "atomic<%s>", ir_scalar_kind_name(inner.scalar))
        }
    case Ir_Pointer_Type:
        // Pointers carry their address space, and the storage space also
        // carries the access mode.
        fmt.sbprintf(w.sb, "ptr<%s, ", ir_address_space_name(inner.address_space))
        wgslgen_write_type(w, inner.base)
        if inner.address_space == .Storage {
            fmt.sbprintf(w.sb, ", %s", ir_access_mode_name(inner.access))
        }
        strings.write_byte(w.sb, '>')
    case Ir_Array_Type:
        // The element type comes first; the size is a literal count, an
        // override name or nothing at all for a runtime-sized array.
        strings.write_string(w.sb, "array<")
        wgslgen_write_type(w, inner.base)
        #partial switch size in inner.size {
        case Ir_Array_Const:
            fmt.sbprintf(w.sb, ", %d", size.count)
        case Ir_Array_Override:
            o := w.m.overrides[int(size.handle)]
            fmt.sbprintf(w.sb, ", %s", o.name)
        case Ir_Array_Dynamic:
        // runtime-sized
        }
        strings.write_byte(w.sb, '>')
    case Ir_Struct_Type:
        // A struct is referred to by name; its declaration was written by
        // `wgslgen_write_struct_def`.
        strings.write_string(w.sb, inner.name)
    case Ir_Image_Type:
        wgslgen_write_image_type(w, inner)
    case Ir_Sampler_Type:
        strings.write_string(w.sb, inner.comparison ? "sampler_comparison" : "sampler")
    case Ir_Cooperative_Matrix_Type:
        fmt.sbprintf(
            w.sb,
            "coop_mat%dx%d<%s, %s>",
            inner.columns,
            inner.rows,
            ir_scalar_kind_name(inner.scalar),
            ir_cooperative_role_name(inner.role),
        )
    case Ir_Acceleration_Structure_Type:
        strings.write_string(w.sb, "acceleration_structure")
    case Ir_Ray_Query_Type:
        strings.write_string(w.sb, "ray_query")
    case Ir_Hit_Object_Type:
        strings.write_string(w.sb, "hit_object")
    case Ir_Buffer_Type:
        // A buffer type is a bare `buffer` unless it names a size, which goes
        // in a single type argument.
        strings.write_string(w.sb, "buffer")
        #partial switch size in inner.size {
        case Ir_Array_Const:
            fmt.sbprintf(w.sb, "<%d>", size.count)
        case Ir_Array_Override:
            o := w.m.overrides[int(size.handle)]
            fmt.sbprintf(w.sb, "<%s>", o.name)
        case Ir_Array_Dynamic:
        }
    case Ir_Binding_Array_Type:
        // Same size spellings as a plain array, but the element type comes
        // first in the argument list.
        strings.write_string(w.sb, "binding_array<")
        wgslgen_write_type(w, inner.base)
        #partial switch size in inner.size {
        case Ir_Array_Const:
            fmt.sbprintf(w.sb, ", %d", size.count)
        case Ir_Array_Override:
            o := w.m.overrides[int(size.handle)]
            fmt.sbprintf(w.sb, ", %s", o.name)
        case Ir_Array_Dynamic:
        }
        strings.write_byte(w.sb, '>')
    }
}

/*
Writes the WGSL spelling of an image type.

Sampled textures are spelled `texture_*<scalar>`, depth textures
`texture_depth_*`, storage textures `texture_storage_*<format, access>` and
external textures `texture_external`. A depth or storage dimension WGSL has no
name for falls back to the 2D spelling instead of emitting a partial
declaration.
*/
@(private = "file")
wgslgen_write_image_type :: proc(w: ^Wgslgen_Writer, image: Ir_Image_Type) {
    switch image.class {
    // Sampled textures name their dimension and the sampled scalar type; depth
    // textures are spelled by dimension alone and storage textures carry a
    // format and an access mode.
    case .Sampled:
        #partial switch image.dimension {
        case .D1:
            strings.write_string(w.sb, "texture_1d")
        case .D2:
            strings.write_string(w.sb, "texture_2d")
        case .D2_Array:
            strings.write_string(w.sb, "texture_2d_array")
        case .D3:
            strings.write_string(w.sb, "texture_3d")
        case .Cube:
            strings.write_string(w.sb, "texture_cube")
        case .Cube_Array:
            strings.write_string(w.sb, "texture_cube_array")
        case .D2_Multisampled:
            strings.write_string(w.sb, "texture_multisampled_2d")
        }
        fmt.sbprintf(w.sb, "<%s>", ir_scalar_kind_name(image.scalar))
    case .Depth:
        #partial switch image.dimension {
        case .D2:
            strings.write_string(w.sb, "texture_depth_2d")
        case .D2_Array:
            strings.write_string(w.sb, "texture_depth_2d_array")
        case .Cube:
            strings.write_string(w.sb, "texture_depth_cube")
        case .Cube_Array:
            strings.write_string(w.sb, "texture_depth_cube_array")
        case .D2_Multisampled:
            strings.write_string(w.sb, "texture_depth_multisampled_2d")
        case:
            strings.write_string(w.sb, "texture_depth_2d")
        }
    case .Storage:
        #partial switch image.dimension {
        case .D1:
            strings.write_string(w.sb, "texture_storage_1d")
        case .D2:
            strings.write_string(w.sb, "texture_storage_2d")
        case .D2_Array:
            strings.write_string(w.sb, "texture_storage_2d_array")
        case .D3:
            strings.write_string(w.sb, "texture_storage_3d")
        case:
            strings.write_string(w.sb, "texture_storage_2d")
        }
        fmt.sbprintf(
            w.sb,
            "<%s, %s>",
            ir_texel_format_name(image.format),
            ir_access_mode_name(image.access),
        )
    case .External:
        // External textures take no type argument.
        strings.write_string(w.sb, "texture_external")
    }
}

/*
Rounds `n` up to the next multiple of the power-of-two `alignment`.
*/
@(private = "file")
wgslgen_round_up :: proc(n, alignment: u32) -> u32 {
    // An alignment of zero or one cannot move anything, so it is returned as
    // is instead of underflowing the mask below.
    if alignment <= 1 {
        return n
    }
    // The alignment is a power of two, so masking off its low bits rounds up.
    return (n + alignment - 1) & ~(alignment - 1)
}

/*
Returns the natural size and alignment of `ty` in bytes.

The values follow the WGSL layout rules: vectors pad to their alignment,
matrices are column-major with a padded column stride, and arrays use the
element stride recorded in the IR. They are what `wgslgen_write_struct_def`
compares against to decide which explicit `@align` and `@size` attributes a
struct member needs.

Returns:

- `size`: Natural size in bytes, or zero for a runtime-sized array.
- `align`: Natural alignment in bytes. A struct that was never laid out can
  report zero, so callers clamp it with `max(align, 1)`.
*/
@(private = "file")
wgslgen_natural_layout :: proc(w: ^Wgslgen_Writer, handle: Ir_Type_Handle) -> (size, align: u32) {
    t := ir_type_get(w.m, handle)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        // A scalar is as aligned as it is wide.
        s := ir_scalar_kind_size(inner.kind)
        return s, s
    case Ir_Atomic_Type:
        s := ir_scalar_kind_size(inner.scalar)
        if inner.vector_size == 2 {
            return s * 2, s * 2
        }
        return s, s
    case Ir_Vector_Type:
        // vec2 aligns to two elements while vec3 and vec4 align to four.
        elem := ir_scalar_kind_size(inner.scalar)
        factor: u32 = inner.size == 2 ? 2 : 4
        return u32(inner.size) * elem, factor * elem
    case Ir_Matrix_Type:
        // Columns are padded to their alignment, which is also the alignment of
        // the matrix itself.
        elem := ir_scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        col_size := u32(inner.rows) * elem
        col_stride := wgslgen_round_up(col_size, col_align)
        return u32(inner.columns) * col_stride, col_align
    case Ir_Pointer_Type:
        return 8, 8
    case Ir_Array_Type:
        // The stride recorded in the IR already includes the array padding; the
        // alignment is the alignment of the element.
        _, base_align := wgslgen_natural_layout(w, inner.base)
        count: u32 = 0
        #partial switch size in inner.size {
        case Ir_Array_Const:
            count = size.count
        }
        return count * inner.stride, base_align
    case Ir_Struct_Type:
        // Structs keep the size and alignment computed when they were lowered.
        return inner.size, inner.alignment
    case Ir_Image_Type, Ir_Sampler_Type:
        return 0, 1
    }
    return 0, 1
}

/*
Writes one struct declaration with the member offsets recorded in the IR.

Members keep their IR order. The recorded offsets are reproduced with `@align`
and `@size` only where the natural layout would place a member elsewhere, so
the written struct has the layout the lowering computed. A member that pads to
the next member or to the end of the struct gets an explicit `@size` because
its natural size is smaller than its footprint.
*/
@(private = "file")
wgslgen_write_struct_def :: proc(w: ^Wgslgen_Writer, st: Ir_Struct_Type) {
    strings.write_string(w.sb, "struct ")
    strings.write_string(w.sb, st.name)
    strings.write_string(w.sb, " {\n")
    // `offset` tracks where the natural layout would place the next member;
    // every member then reproduces its recorded offset from it.
    offset: u32 = 0
    struct_align := max(st.alignment, 1)
    for member, i in st.members {
        natural_size, natural_align := wgslgen_natural_layout(w, member.ty)
        desired_align := max(natural_align, 1)
        place := wgslgen_round_up(offset, desired_align)
        emit_align: u32 = 0
        if place != member.offset {
            // Find the smallest power-of-two alignment that moves the member to
            // the recorded offset.
            a := desired_align
            for a <= (u32(1) << 30) {
                if wgslgen_round_up(offset, a) == member.offset {
                    emit_align = a
                    break
                }
                a <<= 1
            }
            place = member.offset
        }
        if i == 0 && struct_align > max(emit_align, desired_align) {
            // Explicit member alignment can raise the struct alignment without
            // changing offsets; reproduce it on the first member.
            emit_align = struct_align
        }

        strings.write_string(w.sb, "    ")
        if emit_align != 0 {
            fmt.sbprintf(w.sb, "@align(%d) ", emit_align)
        }

        // The member's footprint runs to the next member, or to the end of the
        // struct for the last one.
        next_offset: u32
        if i + 1 < len(st.members) {
            next_offset = st.members[i + 1].offset
        } else {
            next_offset = st.size
        }
        footprint := next_offset - place
        // A runtime-sized array fills the rest of the struct by itself and
        // cannot take a `@size` attribute.
        is_runtime_array := false
        if arr, is_arr := ir_type_get(w.m, member.ty).inner.(Ir_Array_Type); is_arr {
            if _, is_dyn := arr.size.(Ir_Array_Dynamic); is_dyn {
                is_runtime_array = true
            }
        }
        // Only a member whose footprint is larger than its natural size needs
        // the padding spelled out.
        if !is_runtime_array && footprint > natural_size {
            fmt.sbprintf(w.sb, "@size(%d) ", footprint)
        }
        if binding, has_binding := member.binding.?; has_binding {
            wgslgen_write_io_binding_attrs(w, binding)
            strings.write_byte(w.sb, ' ')
        }
        fmt.sbprintf(w.sb, "%s: ", member.name)
        wgslgen_write_type(w, member.ty)
        strings.write_string(w.sb, ",\n")
        offset = next_offset
    }
    strings.write_string(w.sb, "}\n")
}

/*
Writes a scalar value with the suffix of its type.

Values that WGSL cannot spell as a literal are written as an expression that
produces them: the `i32` and `i64` minima as a subtraction of representable
values and floats through `wgslgen_write_float_literal`.
*/
@(private = "file")
wgslgen_write_scalar_literal :: proc(
    w: ^Wgslgen_Writer,
    kind: Ir_Scalar_Kind,
    value: Ir_Scalar_Value,
) {
    // The payload decides the spelling; the type only supplies the suffix, so
    // the cases are matched on the value itself.
    #partial switch v in value {
    case bool:
        strings.write_string(w.sb, v ? "true" : "false")
    case i32:
        if v == min(i32) {
            // `-2147483648i` would overflow the positive literal; express the
            // minimum value as a subtraction of representable literals.
            strings.write_string(w.sb, "(-2147483647i - 1i)")
        } else {
            fmt.sbprintf(w.sb, "%di", v)
        }
    case u32:
        fmt.sbprintf(w.sb, "%du", v)
    case i64:
        if v == min(i64) {
            strings.write_string(w.sb, "(-9223372036854775807li - 1li)")
        } else {
            fmt.sbprintf(w.sb, "%dli", v)
        }
    case u64:
        fmt.sbprintf(w.sb, "%dlu", v)
    case f32:
        wgslgen_write_float_literal(w, f64(v), 9, "f", .F32)
    case f16:
        wgslgen_write_float_literal(w, f64(v), 5, "h", .F16)
    case f64:
        wgslgen_write_float_literal(w, v, 17, "lf", .F64)
    case:
        _ = kind
        strings.write_string(w.sb, "0")
    }
}

/*
Writes a floating point literal of `kind` with `precision` significant digits.

WGSL has no literal spelling for NaN or the infinities, so they are written as
`bitcast` calls over the raw bit pattern of the value. Finite values use enough
significant digits to read back as the same value (9 for `f32`, 5 for `f16`,
17 for `f64`) and always end in a decimal point or an exponent plus the type
suffix, so the lexer cannot read them as an integer literal.
*/
@(private = "file")
wgslgen_write_float_literal :: proc(
    w: ^Wgslgen_Writer,
    value: f64,
    precision: int,
    suffix: string,
    kind: Ir_Scalar_Kind,
) {
    // WGSL has no literal spelling for NaN or the infinities, so they are
    // written as a bitcast of the raw bit pattern.
    if value != value {     // NaN
        if kind == .F16 {
            strings.write_string(w.sb, "bitcast<f16>(0x7e00u)")
        } else if kind == .F32 {
            strings.write_string(w.sb, "bitcast<f32>(0x7fc00000u)")
        } else {
            strings.write_string(w.sb, "bitcast<f64>(0x7ff8000000000000lu)")
        }
        return
    }
    if abs(value) > 1.7976931348623157e308 {
        negative := value < 0
        if kind == .F16 {
            strings.write_string(
                w.sb,
                negative ? "bitcast<f16>(0xfc00u)" : "bitcast<f16>(0x7c00u)",
            )
        } else if kind == .F32 {
            strings.write_string(
                w.sb,
                negative ? "bitcast<f32>(0xff800000u)" : "bitcast<f32>(0x7f800000u)",
            )
        } else if negative {
            strings.write_string(w.sb, "bitcast<f64>(0xfff0000000000000lu)")
        } else {
            strings.write_string(w.sb, "bitcast<f64>(0x7ff0000000000000lu)")
        }
        return
    }
    // Print the value, then make sure the text cannot be read back as an
    // integer literal.
    start := strings.builder_len(w.sb^)
    fmt.sbprintf(w.sb, "%.*g", precision, value)
    text := strings.to_string(w.sb^)[start:]
    has_dot_or_exp := false
    for i in 0 ..< len(text) {
        c := text[i]
        if c == '.' || c == 'e' || c == 'E' {
            has_dot_or_exp = true
            break
        }
    }
    if !has_dot_or_exp {
        strings.write_string(w.sb, ".0")
    }
    strings.write_string(w.sb, suffix)
}

/*
Writes a constant value in the context of its type.

Scalars carry their suffix, vectors and matrices are a constructor call over
their components, arrays are `array<T, N>(...)` and structs are a named
constructor whose components are written member by member. `Const_Zero` is
written as the zero value of the type rather than as a component list.
*/
@(private = "file")
wgslgen_write_const_value :: proc(w: ^Wgslgen_Writer, ty: Ir_Type_Handle, value: Ir_Const_Value) {
    // Zero constants are written as the zero value of the type so the type
    // stays spelled out in the output.
    #partial switch v in value {
    case Ir_Const_Zero:
        wgslgen_write_zero_value(w, ty)
    case Ir_Const_Scalar:
        kind, _ := wgslgen_scalar_kind_of_type(w, ty)
        wgslgen_write_scalar_literal(w, kind, v.value)
    case Ir_Const_Composite:
        t := ir_type_get(w.m, ty)
        #partial switch inner in t.inner {
        case Ir_Vector_Type:
            wgslgen_write_type(w, ty)
            strings.write_byte(w.sb, '(')
            for comp, i in v.components {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                wgslgen_write_const_scalar(w, inner.scalar, comp)
            }
            strings.write_byte(w.sb, ')')
        case Ir_Matrix_Type:
            wgslgen_write_type(w, ty)
            strings.write_byte(w.sb, '(')
            for comp, i in v.components {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                wgslgen_write_const_scalar(w, inner.scalar, comp)
            }
            strings.write_byte(w.sb, ')')
        case Ir_Array_Type:
            strings.write_string(w.sb, "array<")
            wgslgen_write_type(w, inner.base)
            fmt.sbprintf(w.sb, ", %d>(", len(v.components))
            for comp, i in v.components {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                wgslgen_write_const_value(w, inner.base, comp)
            }
            strings.write_byte(w.sb, ')')
        case Ir_Struct_Type:
            // A struct constant is a named constructor; each component is
            // written in the type of the member it fills.
            fmt.sbprintf(w.sb, "%s(", inner.name)
            for comp, i in v.components {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                member_ty: Ir_Type_Handle = Ir_Type_Handle(0)
                if i < len(inner.members) {
                    member_ty = inner.members[i].ty
                }
                wgslgen_write_const_value(w, member_ty, comp)
            }
            strings.write_byte(w.sb, ')')
        case:
            strings.write_string(w.sb, "0")
        }
    }
}

/*
Writes one scalar leaf of a composite constant.

A leaf is either a scalar in `kind`'s type or a zero, which is written as the
scalar kind's own zero value so the composite stays well typed.
*/
@(private = "file")
wgslgen_write_const_scalar :: proc(
    w: ^Wgslgen_Writer,
    kind: Ir_Scalar_Kind,
    value: Ir_Const_Value,
) {
    // A leaf is either a scalar of `kind` or a hole that is written as zero.
    #partial switch v in value {
    case Ir_Const_Scalar:
        wgslgen_write_scalar_literal(w, kind, v.value)
    case Ir_Const_Zero:
        wgslgen_write_scalar_literal(w, kind, wgslgen_zero_scalar(kind))
    case:
        strings.write_string(w.sb, "0")
    }
}

/*
Returns the zero value of `kind` as a `Scalar_Value`.

One case per scalar kind, so a new kind shows up here as a compile error.
*/
@(private = "file")
wgslgen_zero_scalar :: proc(kind: Ir_Scalar_Kind) -> Ir_Scalar_Value {
    // The literal is built in the kind's own type so the composite it lands in
    // stays well typed.
    switch kind {
    case .Bool:
        return false
    case .I32:
        return i32(0)
    case .U32:
        return u32(0)
    case .F32:
        return f32(0)
    case .F16:
        return f16(0)
    case .I64:
        return i64(0)
    case .U64:
        return u64(0)
    case .F64:
        return f64(0)
    }
    return i32(0)
}

/*
Writes the zero value of `ty` as an empty constructor call.

Every WGSL type spells its zero value as `<type>()`, so this is also how an
`Ir_Const_Zero` component of a composite is reproduced in the output.
*/
@(private = "file")
wgslgen_write_zero_value :: proc(w: ^Wgslgen_Writer, ty: Ir_Type_Handle) {
    // The type name is written first, then the empty argument list that makes
    // it a value construction.
    wgslgen_write_type(w, ty)
    strings.write_string(w.sb, "()")
}

/*
Returns the scalar kind of a scalar, vector or matrix type.

Only those three kinds have a literal suffix; `ok` is false for handles and for
an invalid type handle, in which case the returned kind is `.Bool`.

Returns:

- `kind`: Scalar kind of the type, or `.Bool` when there is none.
- `ok`: Whether `ty` has a literal suffix at all.
*/
@(private = "file")
wgslgen_scalar_kind_of_type :: proc(
    w: ^Wgslgen_Writer,
    ty: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    ok: bool,
) {
    // An invalid handle has no type behind it, so it is rejected before the
    // type table is touched.
    if ty == Ir_Type_Handle(0xFFFF_FFFF) {
        return .Bool, false
    }
    // Only scalars and the composites that carry one have a literal suffix.
    t := ir_type_get(w.m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        return inner.kind, true
    case Ir_Vector_Type:
        return inner.scalar, true
    case Ir_Matrix_Type:
        return inner.scalar, true
    }
    return .Bool, false
}

/*
Writes the attributes of one IO binding.

Builtins are `@builtin(name)` with an optional depth mode and locations are
`@location(n)` with an optional `@interpolate(...)`, followed by `@invariant`,
`@blend_src(n)` and `@per_primitive` where they apply. The attributes are
written in a fixed order so the output is stable, and the default interpolation
sampling is omitted because it is implied.
*/
@(private = "file")
wgslgen_write_io_binding_attrs :: proc(w: ^Wgslgen_Writer, binding: Ir_Io_Binding) {
    // The binding is a union of exactly two shapes: a builtin or a location.
    #partial switch b in binding {
    case Ir_Io_Builtin:
        // The depth mode is only meaningful for a builtin that carries one, and
        // it goes inside the same attribute as the name.
        fmt.sbprintf(w.sb, "@builtin(%s", ir_builtin_name(b.builtin))
        #partial switch b.depth_mode {
        case .Less:
            strings.write_string(w.sb, ", less")
        case .Greater:
            strings.write_string(w.sb, ", greater")
        }
        strings.write_byte(w.sb, ')')
        if b.invariant {
            strings.write_string(w.sb, " @invariant")
        }
    case Ir_Io_Location:
        // A location always writes its number; the interpolation, invariant,
        // blend source and per-primitive attributes follow it in that order.
        fmt.sbprintf(w.sb, "@location(%d)", b.location)
        if interpolation, has_interp := b.interpolation.?; has_interp {
            // The type is always written because the sampling mode, the part
            // that can be implied, is the second argument.
            strings.write_string(w.sb, " @interpolate(")
            switch interpolation.type {
            case .Perspective:
                strings.write_string(w.sb, "perspective")
            case .Linear:
                strings.write_string(w.sb, "linear")
            case .Flat:
                strings.write_string(w.sb, "flat")
            case .Per_Vertex:
                strings.write_string(w.sb, "per_vertex")
            }
            switch interpolation.sampling {
            case .Default:
            // omitted
            case .Center:
                strings.write_string(w.sb, ", center")
            case .Centroid:
                strings.write_string(w.sb, ", centroid")
            case .Sample:
                strings.write_string(w.sb, ", sample")
            case .First:
                strings.write_string(w.sb, ", first")
            case .Either:
                strings.write_string(w.sb, ", either")
            }
            strings.write_byte(w.sb, ')')
        }
        if b.invariant {
            strings.write_string(w.sb, " @invariant")
        }
        if blend_src, has_blend := b.blend_src.?; has_blend {
            fmt.sbprintf(w.sb, " @blend_src(%d)", blend_src)
        }
        if b.per_primitive {
            strings.write_string(w.sb, " @per_primitive")
        }
    }
}

/*
Returns the name of the global `handle` refers to.

An empty or out-of-range reference yields `"?"` instead of failing, because the
writer has no error channel: a broken reference must stay visible in the output
rather than panic during a debug write.
*/
@(private = "file")
wgslgen_writer_global_name :: proc(w: ^Wgslgen_Writer, handle: Maybe(Ir_Global_Handle)) -> string {
    // The optional handle is dereferenced first, then range checked against the
    // module's global table, because a lowered module can carry a stale handle.
    if h, has := handle.?; has && int(h) < len(w.m.globals) {
        return w.m.globals[int(h)].name
    }
    return "?"
}

/*
Finds the entry point that wraps `fn_handle`, or nil when the function is not
an entry point.

Returns:

- The entry point stored in the module, not a copy, so callers read its
  attributes without duplicating them.
- Whether an entry point was found.
*/
@(private = "file")
wgslgen_find_entry_point :: proc(
    w: ^Wgslgen_Writer,
    fn_handle: Ir_Function_Handle,
) -> (
    ^Ir_Entry_Point,
    bool,
) {
    // Entry points are few, so a linear scan over them is cheaper than building
    // a handle-to-entry-point table for the whole write.
    for i in 0 ..< len(w.m.entry_points) {
        if w.m.entry_points[i].function == fn_handle {
            return &w.m.entry_points[i], true
        }
    }
    return nil, false
}

/*
Writes one function, its entry point attributes and its locals.

Entry point attributes are written only for functions that have an entry point,
and argument and result IO attributes only for those same functions. Every
local is declared at the top of the body with a name that cannot capture a
module-scope name, because the IR hoists declarations that the source may have
placed after their first use; declaring them at the top keeps that hoisting
visible and valid.
*/
@(private = "file")
wgslgen_write_function :: proc(
    w: ^Wgslgen_Writer,
    fn: ^Ir_Function,
    fn_handle: Ir_Function_Handle,
) {
    // Entry point attributes: the stage attribute first, then the payload and
    // workgroup attributes the stage allows, then the execution mode overrides.
    if ep, is_entry := wgslgen_find_entry_point(w, fn_handle); is_entry {
        switch ep.stage {
        case .Vertex:
            strings.write_string(w.sb, "@vertex ")
        case .Fragment:
            strings.write_string(w.sb, "@fragment ")
        case .Compute:
            strings.write_string(w.sb, "@compute ")
        case .Task:
            strings.write_string(w.sb, "@task ")
        case .Mesh:
            strings.write_string(w.sb, "@mesh(")
            strings.write_string(w.sb, wgslgen_writer_global_name(w, ep.mesh_output))
            strings.write_string(w.sb, ") ")
        case .Ray_Generation:
            strings.write_string(w.sb, "@ray_generation ")
        case .Miss:
            strings.write_string(w.sb, "@miss ")
        case .Any_Hit:
            strings.write_string(w.sb, "@any_hit ")
        case .Closest_Hit:
            strings.write_string(w.sb, "@closest_hit ")
        }
        if ep.task_payload != nil {
            strings.write_string(w.sb, "@payload(")
            strings.write_string(w.sb, wgslgen_writer_global_name(w, ep.task_payload))
            strings.write_string(w.sb, ") ")
        }
        if ep.incoming_payload != nil {
            strings.write_string(w.sb, "@incoming_payload(")
            strings.write_string(w.sb, wgslgen_writer_global_name(w, ep.incoming_payload))
            strings.write_string(w.sb, ") ")
        }
        if ep.stage == .Compute || ep.stage == .Task || ep.stage == .Mesh {
            strings.write_string(w.sb, "@workgroup_size(")
            #unroll for i in 0 ..< 3 {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                if expr, has_expr := ep.workgroup_size_exprs[i].?; has_expr {
                    wgslgen_write_expr(w, expr)
                } else {
                    fmt.sbprintf(w.sb, "%d", ep.workgroup_size[i])
                }
            }
            strings.write_string(w.sb, ") ")
        }
        if sg, has_sg := ep.subgroup_size.?; has_sg {
            fmt.sbprintf(w.sb, "@subgroup_size(%d) ", sg)
        } else if sg_expr, has_sg_expr := ep.subgroup_size_expr.?; has_sg_expr {
            strings.write_string(w.sb, "@subgroup_size(")
            wgslgen_write_expr(w, sg_expr)
            strings.write_string(w.sb, ") ")
        }
        if edt, has_edt := ep.early_depth_test.?; has_edt {
            if edt.force {
                strings.write_string(w.sb, "@early_depth_test(force) ")
            } else if cons, has_cons := edt.conservative.?; has_cons {
                strings.write_string(w.sb, "@early_depth_test(")
                switch cons {
                case .Greater:
                    strings.write_string(w.sb, "greater_equal")
                case .Less:
                    strings.write_string(w.sb, "less_equal")
                case .Unchanged:
                    strings.write_string(w.sb, "unchanged")
                }
                strings.write_string(w.sb, ") ")
            }
        }
    }

    // Build unique local names. Locals are hoisted to the top of the function,
    // so they must not collide with parameters or with any module-scope name
    // (hoisting could otherwise change which declaration an identifier refers
    // to when the original source declared a local after using a global).
    clear(&w.local_names)
    clear(&w.call_result)
    clear(&w.atomic_result)
    clear(&w.ray_query_result)
    for g in w.m.globals {
        w.used_names[g.name] = true
    }
    for c in w.m.constants {
        if len(c.name) > 0 {
            w.used_names[c.name] = true
        }
    }
    for o in w.m.overrides {
        w.used_names[o.name] = true
    }
    for f in w.m.functions {
        w.used_names[f.name] = true
    }
    for t in w.m.types {
        if st, is_struct := t.inner.(Ir_Struct_Type); is_struct {
            w.used_names[st.name] = true
        }
    }
    for arg in fn.arguments {
        if len(arg.name) > 0 && arg.name != "_" {
            w.used_names[arg.name] = true
        }
    }
    for local_handle in fn.locals {
        local := w.m.locals[int(local_handle)]
        base := local.name
        if len(base) == 0 {
            // A local the lowering never named still needs a writable name.
            base = "v"
        }
        name := base
        suffix := 2
        // Walk the suffixes until a name is free; each candidate is recorded so
        // two locals of one function can never share a name.
        for w.used_names[name] {
            name = wgslgen_writer_make_name(w, "%s_%d", base, suffix)
            suffix += 1
        }
        w.used_names[name] = true
        w.local_names[local_handle] = name
    }
    w.cur_fn = fn
    w.has_cur_fn = true
    w.indent = 0
    w.temp_counter = 0
    // The body is written with the function current; anything that runs after
    // this proc sees no current function again.
    defer {
        w.cur_fn = nil
        w.has_cur_fn = false
    }

    // Signature: name, parameters with their IO attributes, then the result.
    strings.write_string(w.sb, "fn ")
    strings.write_string(w.sb, fn.name)
    strings.write_byte(w.sb, '(')
    for arg, i in fn.arguments {
        if i > 0 {
            strings.write_string(w.sb, ", ")
        }
        if binding, has_binding := arg.binding.?; has_binding {
            // Only entry points spell their IO attributes; the same binding on a
            // helper would not be valid WGSL.
            if wgslgen_fn_has_entry(w, fn_handle) {
                wgslgen_write_io_binding_attrs(w, binding)
                strings.write_byte(w.sb, ' ')
            }
        }
        strings.write_string(w.sb, arg.name)
        strings.write_string(w.sb, ": ")
        wgslgen_write_type(w, arg.ty)
    }
    strings.write_byte(w.sb, ')')
    if res, has_res := fn.result.?; has_res {
        strings.write_string(w.sb, " -> ")
        if binding, has_binding := res.binding.?; has_binding {
            if wgslgen_fn_has_entry(w, fn_handle) {
                wgslgen_write_io_binding_attrs(w, binding)
                strings.write_byte(w.sb, ' ')
            }
        }
        wgslgen_write_type(w, res.ty)
    }
    strings.write_string(w.sb, " {\n")

    // Local variable declarations at function top.
    for local_handle in fn.locals {
        local := w.m.locals[int(local_handle)]
        wgslgen_write_indent(w, 1)
        fmt.sbprintf(w.sb, "var %s: ", w.local_names[local_handle])
        wgslgen_write_type(w, local.ty)
        strings.write_string(w.sb, ";\n")
    }

    // The body follows the declarations, each statement writing its own
    // indentation and hoisting its temporaries.
    for stmt in fn.body {
        wgslgen_write_stmt(w, stmt)
    }
    strings.write_string(w.sb, "}\n")
}

/*
Reports whether `fn_handle` is an entry point and therefore carries IO
attributes.
*/
@(private = "file")
wgslgen_fn_has_entry :: proc(w: ^Wgslgen_Writer, fn_handle: Ir_Function_Handle) -> bool {
    // The lookup only has to answer whether an entry point exists, so the entry
    // point itself is discarded.
    _, ok := wgslgen_find_entry_point(w, fn_handle)
    return ok
}

/*
Appends `depth` levels of four-space indentation to `sb`.
*/
@(private = "file")
wgslgen_write_indent_to :: proc(sb: ^strings.Builder, depth: int) {
    // Indentation is always four spaces per level, whatever the nesting.
    for _ in 0 ..< depth {
        strings.write_string(sb, "    ")
    }
}

/*
Appends `depth` levels of indentation to the buffer being written.
*/
@(private = "file")
wgslgen_write_indent :: proc(w: ^Wgslgen_Writer, depth: int) {
    // The buffer is the one currently being written, which is a prelude or a
    // statement buffer while a statement is being hoisted.
    wgslgen_write_indent_to(w.sb, depth)
}

/*
Writes a statement list one level deeper than the current indentation.

The previous indentation is restored afterwards, so a caller can write the
statements of a block and then its closing brace.
*/
@(private = "file")
wgslgen_write_stmt_list :: proc(w: ^Wgslgen_Writer, stmts: []Ir_Stmt_Handle, depth: int) {
    // The indentation in force belongs to the enclosing block; the caller gets
    // it back once the list is written.
    old_indent := w.indent
    w.indent = depth
    // Each statement is a unit of its own, so a prelude hoisted for one cannot
    // leak into the next.
    for stmt in stmts {
        wgslgen_write_stmt(w, stmt)
    }
    w.indent = old_indent
}

/*
Writes one statement after hoisting the temporaries its expressions need.

The statement is written into a scratch buffer with a prelude buffer of its
own. Expressions that cannot be inlined (call results, atomic results, ray
query results and struct bases whose pointer chain the written source no longer
has) append a `let` binding to the prelude, which is flushed before the
statement text. Nested statements use the same mechanism, so a prelude only
ever escapes to the statement that produced it.
*/
@(private = "file")
wgslgen_write_stmt :: proc(w: ^Wgslgen_Writer, handle: Ir_Stmt_Handle) {
    // Write into fresh buffers first: the prelude has to reach the output
    // ahead of the statement that produced it.
    parent_sb := w.sb
    parent_pre := w.pre
    pre: strings.Builder
    strings.builder_init(&pre, context.allocator)
    defer strings.builder_destroy(&pre)
    buf: strings.Builder
    strings.builder_init(&buf, context.allocator)
    defer strings.builder_destroy(&buf)
    w.pre = &pre
    w.sb = &buf
    wgslgen_write_stmt_inner(w, handle)
    w.sb = parent_sb
    w.pre = parent_pre
    if strings.builder_len(pre) > 0 {
        strings.write_string(parent_sb, strings.to_string(pre))
    }
    strings.write_string(parent_sb, strings.to_string(buf))
}

/*
Writes the text and indentation of one statement into the current buffer.

Blocks, branches, loops and switch clauses indent their bodies one level
deeper. A `continuing` block is emitted whenever the loop has continuing
statements or a `break if`, which is the only way WGSL spells a loop
continuation.
*/
@(private = "file")
wgslgen_write_stmt_inner :: proc(w: ^Wgslgen_Writer, handle: Ir_Stmt_Handle) {
    // Every case writes its own indentation, so the same statement prints
    // correctly at any nesting depth.
    stmt := ir_statement_get(w.m, handle)
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Store:
        wgslgen_write_indent(w, w.indent)
        wgslgen_write_pointer_target(w, kind.pointer)
        strings.write_string(w.sb, " = ")
        wgslgen_write_expr(w, kind.value)
        strings.write_string(w.sb, ";\n")

    case Ir_Stmt_Block:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "{\n")
        wgslgen_write_stmt_list(w, kind.stmts, w.indent + 1)
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "}\n")

    case Ir_Stmt_If:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "if ")
        wgslgen_write_expr(w, kind.condition)
        strings.write_string(w.sb, " {\n")
        wgslgen_write_stmt_list(w, kind.accept, w.indent + 1)
        wgslgen_write_indent(w, w.indent)
        strings.write_byte(w.sb, '}')
        if len(kind.reject) > 0 {
            strings.write_string(w.sb, " else {\n")
            wgslgen_write_stmt_list(w, kind.reject, w.indent + 1)
            wgslgen_write_indent(w, w.indent)
            strings.write_byte(w.sb, '}')
        }
        strings.write_byte(w.sb, '\n')

    case Ir_Stmt_Switch:
        // Every clause is written as a block, and `default` is combined with
        // the selectors when the clause covers both.
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "switch ")
        wgslgen_write_expr(w, kind.selector)
        strings.write_string(w.sb, " {\n")
        for case_ in kind.cases {
            wgslgen_write_indent(w, w.indent + 1)
            has_selectors := len(case_.selectors) > 0
            if has_selectors {
                strings.write_string(w.sb, "case ")
                for sel, i in case_.selectors {
                    if i > 0 {
                        strings.write_string(w.sb, ", ")
                    }
                    wgslgen_write_expr(w, sel.value)
                }
                if case_.is_default {
                    strings.write_string(w.sb, ", default")
                }
                strings.write_string(w.sb, ": {\n")
            } else {
                strings.write_string(w.sb, "default: {\n")
            }
            wgslgen_write_stmt_list(w, case_.body, w.indent + 2)
            wgslgen_write_indent(w, w.indent + 1)
            strings.write_string(w.sb, "}\n")
        }
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "}\n")

    case Ir_Stmt_Loop:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "loop {\n")
        wgslgen_write_stmt_list(w, kind.body, w.indent + 1)
        break_if, has_break_if := kind.break_if.?
        if len(kind.continuing) > 0 || has_break_if {
            wgslgen_write_indent(w, w.indent + 1)
            strings.write_string(w.sb, "continuing {\n")
            wgslgen_write_stmt_list(w, kind.continuing, w.indent + 2)
            if has_break_if {
                wgslgen_write_indent(w, w.indent + 2)
                strings.write_string(w.sb, "break if ")
                wgslgen_write_expr(w, break_if)
                strings.write_string(w.sb, ";\n")
            }
            wgslgen_write_indent(w, w.indent + 1)
            strings.write_string(w.sb, "}\n")
        }
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "}\n")

    case Ir_Stmt_Return:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "return")
        if value, has_value := kind.value.?; has_value {
            strings.write_byte(w.sb, ' ')
            wgslgen_write_expr(w, value)
        }
        strings.write_string(w.sb, ";\n")

    case Ir_Stmt_Call:
        // A call that produces a result becomes a `let` binding whose name is
        // recorded for the `Expr_Call_Result` that reads it.
        fn := w.m.functions[int(kind.function)]
        wgslgen_write_indent(w, w.indent)
        if result_handle, has_result := kind.result.?; has_result {
            name := wgslgen_writer_new_temp(w, "_tmp")
            w.call_result[result_handle] = name
            fmt.sbprintf(w.sb, "let %s = ", name)
        }
        strings.write_string(w.sb, fn.name)
        strings.write_byte(w.sb, '(')
        for arg, i in kind.args {
            if i > 0 {
                strings.write_string(w.sb, ", ")
            }
            wgslgen_write_expr(w, arg)
        }
        strings.write_string(w.sb, ");\n")

    case Ir_Stmt_Image_Store:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "textureStore(")
        wgslgen_write_expr(w, kind.image)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, array_index)
        }
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.value)
        strings.write_string(w.sb, ");\n")

    case Ir_Stmt_Image_Atomic:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, ir_texture_atomic_fun_name(kind.fun))
        strings.write_byte(w.sb, '(')
        wgslgen_write_expr(w, kind.image)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, array_index)
        }
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.value)
        strings.write_string(w.sb, ");\n")

    case Ir_Stmt_Debug_Printf:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "debugPrintf(\"")
        strings.write_string(w.sb, kind.format)
        strings.write_byte(w.sb, '"')
        for arg in kind.args {
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, arg)
        }
        strings.write_string(w.sb, ");\n")

    case Ir_Stmt_Cooperative_Store:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, kind.row_major ? "coopStoreT(" : "coopStore(")
        wgslgen_write_expr(w, kind.target)
        strings.write_string(w.sb, ", ")
        wgslgen_write_pointer_value(w, kind.pointer)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.stride)
        strings.write_string(w.sb, ");\n")

    case Ir_Stmt_Ray_Query:
        wgslgen_write_indent(w, w.indent)
        switch kind.kind {
        case .Initialize:
            strings.write_string(w.sb, "rayQueryInitialize(")
            wgslgen_write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ", ")
            if acc, has := kind.acceleration_structure.?; has {
                wgslgen_write_expr(w, acc)
            }
            strings.write_string(w.sb, ", ")
            if desc, has := kind.descriptor.?; has {
                wgslgen_write_expr(w, desc)
            }
            strings.write_string(w.sb, ");\n")
        case .Proceed:
            if result_handle, has_result := kind.result.?; has_result {
                name := wgslgen_writer_new_temp(w, "_rq")
                w.ray_query_result[result_handle] = name
                fmt.sbprintf(w.sb, "let %s = ", name)
            }
            strings.write_string(w.sb, "rayQueryProceed(")
            wgslgen_write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ");\n")
        case .Generate_Intersection:
            strings.write_string(w.sb, "rayQueryGenerateIntersection(")
            wgslgen_write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ", ")
            if hit_t, has := kind.hit_t.?; has {
                wgslgen_write_expr(w, hit_t)
            }
            strings.write_string(w.sb, ");\n")
        case .Confirm_Intersection:
            strings.write_string(w.sb, "rayQueryConfirmIntersection(")
            wgslgen_write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ");\n")
        case .Terminate:
            strings.write_string(w.sb, "rayQueryTerminate(")
            wgslgen_write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ");\n")
        }

    case Ir_Stmt_Trace_Ray:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "traceRay(")
        wgslgen_write_expr(w, kind.acceleration_structure)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.descriptor)
        strings.write_string(w.sb, ", ")
        wgslgen_write_pointer_value(w, kind.payload)
        strings.write_string(w.sb, ");\n")

    case Ir_Stmt_Hit_Object:
        wgslgen_write_indent(w, w.indent)
        switch kind.kind {
        case .Trace_Ray:
            strings.write_string(w.sb, "hitObjectTraceRay(")
            wgslgen_write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ", ")
            if acc, has := kind.acceleration_structure.?; has {
                wgslgen_write_expr(w, acc)
            }
            strings.write_string(w.sb, ", ")
            if desc, has := kind.descriptor.?; has {
                wgslgen_write_expr(w, desc)
            }
            strings.write_string(w.sb, ", ")
            if payload, has := kind.payload.?; has {
                wgslgen_write_pointer_value(w, payload)
            }
            strings.write_string(w.sb, ");\n")
        case .Record_Miss:
            strings.write_string(w.sb, "hitObjectRecordMiss(")
            wgslgen_write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ", ")
            if desc, has := kind.descriptor.?; has {
                wgslgen_write_expr(w, desc)
            }
            strings.write_string(w.sb, ");\n")
        case .Record_From_Query:
            strings.write_string(w.sb, "hitObjectRecordFromQuery(")
            wgslgen_write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ", ")
            if query, has := kind.query.?; has {
                wgslgen_write_pointer_value(w, query)
            }
            strings.write_string(w.sb, ");\n")
        case .Record_Empty:
            strings.write_string(w.sb, "hitObjectRecordEmpty(")
            wgslgen_write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ");\n")
        case .Execute_Shader:
            strings.write_string(w.sb, "hitObjectExecuteShader(")
            wgslgen_write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ", ")
            if payload, has := kind.payload.?; has {
                wgslgen_write_pointer_value(w, payload)
            }
            strings.write_string(w.sb, ");\n")
        case .Reorder:
            strings.write_string(w.sb, "reorderThread(")
            wgslgen_write_pointer_value(w, kind.hit_object)
            if hint, has := kind.hint.?; has {
                strings.write_string(w.sb, ", ")
                wgslgen_write_expr(w, hint)
                if bits, has_bits := kind.bits.?; has_bits {
                    strings.write_string(w.sb, ", ")
                    wgslgen_write_expr(w, bits)
                }
            }
            strings.write_string(w.sb, ");\n")
        }

    case Ir_Stmt_Reorder_Thread:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "reorderThread(")
        wgslgen_write_expr(w, kind.hint)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.bits)
        strings.write_string(w.sb, ");\n")

    case Ir_Stmt_Barrier:
        wgslgen_write_indent(w, w.indent)
        switch kind.kind {
        case .Workgroup:
            strings.write_string(w.sb, "workgroupBarrier();\n")
        case .Storage:
            strings.write_string(w.sb, "storageBarrier();\n")
        case .Texture:
            strings.write_string(w.sb, "textureBarrier();\n")
        case .Subgroup:
            strings.write_string(w.sb, "subgroupBarrier();\n")
        }

    case Ir_Stmt_Atomic:
        wgslgen_write_indent(w, w.indent)
        fn_name := ir_atomic_fun_name(kind.fun)
        if result_handle, has_result := kind.result.?; has_result {
            name := wgslgen_writer_new_temp(w, "_tmp")
            w.atomic_result[result_handle] = name
            fmt.sbprintf(w.sb, "let %s = ", name)
        }
        strings.write_string(w.sb, fn_name)
        strings.write_byte(w.sb, '(')
        wgslgen_write_pointer_value(w, kind.pointer)
        if compare, has_compare := kind.compare.?; has_compare {
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, compare)
        }
        if value, has_value := kind.value.?; has_value {
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, value)
        }
        strings.write_string(w.sb, ");\n")

    case Ir_Stmt_Break:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "break;\n")
    case Ir_Stmt_Continue:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "continue;\n")
    case Ir_Stmt_Discard:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "discard;\n")
    case Ir_Stmt_Eval:
        wgslgen_write_indent(w, w.indent)
        strings.write_string(w.sb, "_ = ")
        wgslgen_write_expr(w, kind.expr)
        strings.write_string(w.sb, ";\n")
    }
}

/*
Reports whether an expression is an addressable location in the written source.

Globals in the handle address space are values (textures, samplers), so they
are written as values; every other global, every local and every member or
element access is written as an lvalue instead of a dereference.
*/
@(private = "file")
wgslgen_is_location_expr :: proc(w: ^Wgslgen_Writer, handle: Ir_Expr_Handle) -> bool {
    // Handle-space globals are values, so only addressable expressions are
    // locations in the written source.
    e := &w.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case Ir_Expr_Local_Variable:
        return true
    case Ir_Expr_Global_Reference:
        g := w.m.globals[int(kind.global)]
        return g.address_space != .Handle
    case Ir_Expr_Access, Ir_Expr_Access_Index:
        return true
    }
    return false
}

/*
Writes the addressable form of the pointer expression `handle`.

Globals, locals, arguments and member or element accesses are written as
lvalues; any other pointer value is dereferenced so the result can still be
used as an assignment target.
*/
@(private = "file")
wgslgen_write_lvalue :: proc(w: ^Wgslgen_Writer, handle: Ir_Expr_Handle) {
    // Named locations are the common case and need no dereference.
    e := &w.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case Ir_Expr_Global_Reference:
        g := w.m.globals[int(kind.global)]
        strings.write_string(w.sb, g.name)
        return
    case Ir_Expr_Local_Variable:
        strings.write_string(w.sb, w.local_names[kind.local])
        return
    case Ir_Expr_Function_Argument:
        arg := w.cur_fn.arguments[int(kind.index)]
        strings.write_string(w.sb, arg.name)
        return
    case Ir_Expr_Access:
        wgslgen_write_pointer_target(w, kind.base)
        strings.write_byte(w.sb, '.')
        wgslgen_write_struct_member_name(w, kind.base, kind.index)
        return
    case Ir_Expr_Access_Index:
        wgslgen_write_pointer_target(w, kind.base)
        strings.write_byte(w.sb, '[')
        wgslgen_write_expr(w, kind.index)
        strings.write_byte(w.sb, ']')
        return
    }
    // Arbitrary pointer value: dereference it.
    strings.write_string(w.sb, "(*")
    wgslgen_write_expr(w, handle)
    strings.write_byte(w.sb, ')')
}

/*
Writes a pointer expression as an assignment target or as the source of a load.

Locations are written as lvalues and any other pointer value is dereferenced,
so both spellings denote the same storage in the output.
*/
@(private = "file")
wgslgen_write_pointer_target :: proc(w: ^Wgslgen_Writer, handle: Ir_Expr_Handle) {
    // A location is already addressable; anything else needs a dereference.
    if wgslgen_is_location_expr(w, handle) {
        wgslgen_write_lvalue(w, handle)
        return
    }
    strings.write_string(w.sb, "(*")
    wgslgen_write_expr(w, handle)
    strings.write_byte(w.sb, ')')
}

/*
Writes a pointer expression as a value, for example as the pointer argument of
`arrayLength`, an atomic builtin or `workgroupUniformLoad`.

Locations are written with a leading `&` because the builtin expects a pointer
value; other pointer expressions are already values.
*/
@(private = "file")
wgslgen_write_pointer_value :: proc(w: ^Wgslgen_Writer, handle: Ir_Expr_Handle) {
    // A location denotes the storage itself, so its address has to be taken;
    // any other pointer expression is already the value the builtin wants.
    if wgslgen_is_location_expr(w, handle) {
        strings.write_byte(w.sb, '&')
        wgslgen_write_lvalue(w, handle)
        return
    }
    wgslgen_write_expr(w, handle)
}

/*
Writes the name of member `index` of the struct the access applies to.

The base expression may hold the struct itself or a pointer to it, so one
pointer level is unwrapped first. A member index the struct does not have is
written as `field<n>` to keep the output readable instead of failing.
*/
@(private = "file")
wgslgen_write_struct_member_name :: proc(
    w: ^Wgslgen_Writer,
    base_handle: Ir_Expr_Handle,
    index: u32,
) {
    // The base expression may hold the struct itself or a pointer to it.
    base := &w.m.expressions[int(base_handle)]
    struct_ty := base.ty
    if ptr_info, is_ptr := wgslgen_type_pointer_for_writer(w, base.ty); is_ptr {
        struct_ty = ptr_info
    }
    t := ir_type_get(w.m, struct_ty)
    if st, is_struct := t.inner.(Ir_Struct_Type); is_struct && int(index) < len(st.members) {
        strings.write_string(w.sb, st.members[int(index)].name)
        return
    }
    fmt.sbprintf(w.sb, "field%d", index)
}

/*
Unwraps one pointer level of `ty`.

The type itself is returned when it is not a pointer, so callers can use the
result unconditionally as the type whose members they need.
*/
@(private = "file")
wgslgen_type_pointer_for_writer :: proc(
    w: ^Wgslgen_Writer,
    ty: Ir_Type_Handle,
) -> (
    base: Ir_Type_Handle,
    is_ptr: bool,
) {
    // A non-pointer type is returned unchanged, so callers can use the result
    // as the type whose members they need either way.
    t := ir_type_get(w.m, ty)
    if p, ok := t.inner.(Ir_Pointer_Type); ok {
        return p.base, true
    }
    return ty, false
}

/*
Writes `ty` followed by an open parenthesis: the prefix of a constructor or
conversion call.
*/
@(private = "file")
wgslgen_write_type_prefix :: proc(w: ^Wgslgen_Writer, ty: Ir_Type_Handle) {
    // The type name and the open parenthesis are always adjacent, so callers
    // only have to write the arguments and the closing parenthesis.
    wgslgen_write_type(w, ty)
    strings.write_byte(w.sb, '(')
}

/*
Writes the base of a value member or element access.

When the base is a load from an addressable location, the loaded value is
hoisted into a `let` binding in the current prelude and the binding name is
written instead. That keeps the written source free of pointer chains the IR
had already resolved, at the cost of one temporary per access. Outside a
statement there is no prelude, so the value is written inline.
*/
@(private = "file")
wgslgen_write_value_access_base :: proc(w: ^Wgslgen_Writer, base_handle: Ir_Expr_Handle) {
    base := &w.m.expressions[int(base_handle)]
    if load, is_load := base.kind.(Ir_Expr_Load);
       is_load && wgslgen_is_location_expr(w, load.pointer) && w.pre != nil {
        // Hoist the loaded value into a let binding so that the rewritten
        // source accesses it as a value rather than through an addressable
        // pointer chain.
        temp := wgslgen_writer_new_temp(w, "_val")
        wgslgen_write_indent_to(w.pre, w.indent)
        fmt.sbprintf(w.pre, "let %s = ", temp)
        target := w.sb
        w.sb = w.pre
        wgslgen_write_expr(w, base_handle)
        w.sb = target
        strings.write_string(w.pre, ";\n")
        strings.write_string(w.sb, temp)
        return
    }
    wgslgen_write_expr(w, base_handle)
}

/*
Writes the WGSL spelling of one expression into the current buffer.

Binary and unary operators are fully parenthesised, so the result is
independent of precedence and of the order the IR happens to nest operands in.
Loads and lvalues go through the pointer helpers so the `&` and `*` of the
written source keep matching the pointer typing of the IR, and values that only
exist as hoisted bindings are read back through their name.
*/
@(private = "file")
wgslgen_write_expr :: proc(w: ^Wgslgen_Writer, handle: Ir_Expr_Handle) {
    // Literals and constants are written in place.
    e := &w.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case Ir_Expr_Literal:
        kind_kind, _ := wgslgen_scalar_kind_of_type(w, e.ty)
        wgslgen_write_scalar_literal(w, kind_kind, kind.value)
    case Ir_Expr_Zero_Value:
        wgslgen_write_zero_value(w, e.ty)
    case Ir_Expr_Compose:
        wgslgen_write_type_prefix(w, e.ty)
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(w.sb, ", ")
            }
            wgslgen_write_expr(w, comp)
        }
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Constant:
        c := w.m.constants[int(kind.constant)]
        if len(c.name) > 0 {
            strings.write_string(w.sb, c.name)
        } else {
            wgslgen_write_const_value(w, c.ty, c.value)
        }
    case Ir_Expr_Override:
        o := w.m.overrides[int(kind.handle)]
        strings.write_string(w.sb, o.name)
    case Ir_Expr_Global_Reference:
        g := w.m.globals[int(kind.global)]
        if g.address_space == .Handle {
            strings.write_string(w.sb, g.name)
        } else {
            strings.write_byte(w.sb, '&')
            strings.write_string(w.sb, g.name)
        }
    case Ir_Expr_Local_Variable:
        strings.write_byte(w.sb, '&')
        strings.write_string(w.sb, w.local_names[kind.local])
    case Ir_Expr_Function_Argument:
        if w.has_cur_fn {
            arg := w.cur_fn.arguments[int(kind.index)]
            strings.write_string(w.sb, arg.name)
        } else {
            strings.write_string(w.sb, "_arg")
        }
    case Ir_Expr_Load:
        // Loads and pointer accesses are written through the lvalue of their
        // pointer, never through an explicit dereference when the pointer is a
        // named location.
        wgslgen_write_pointer_target(w, kind.pointer)
    case Ir_Expr_Access:
        strings.write_byte(w.sb, '&')
        wgslgen_write_lvalue(w, handle)
    case Ir_Expr_Access_Index:
        strings.write_byte(w.sb, '&')
        wgslgen_write_lvalue(w, handle)
    case Ir_Expr_Access_Value:
        wgslgen_write_value_access_base(w, kind.base)
        strings.write_byte(w.sb, '.')
        // The member name is resolved the same way as for a pointer access, so
        // a base that still carries a pointer type names the right member.
        wgslgen_write_struct_member_name(w, kind.base, kind.index)
    case Ir_Expr_Access_Index_Value:
        wgslgen_write_value_access_base(w, kind.base)
        strings.write_byte(w.sb, '[')
        wgslgen_write_expr(w, kind.index)
        strings.write_byte(w.sb, ']')
    case Ir_Expr_Swizzle:
        wgslgen_write_expr(w, kind.base)
        strings.write_byte(w.sb, '.')
        for i in 0 ..< int(kind.size) {
            c := kind.components[i]
            strings.write_byte(w.sb, c == 0 ? 'x' : c == 1 ? 'y' : c == 2 ? 'z' : 'w')
        }
    case Ir_Expr_Splat:
        wgslgen_write_type_prefix(w, e.ty)
        wgslgen_write_expr(w, kind.value)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Unary:
        // Operators are parenthesised, so precedence and associativity of the
        // output do not depend on how the IR nests its operands.
        strings.write_byte(w.sb, '(')
        switch kind.op {
        case .Negate:
            strings.write_byte(w.sb, '-')
        case .Logical_Not:
            strings.write_byte(w.sb, '!')
        case .Bitwise_Not:
            strings.write_byte(w.sb, '~')
        }
        wgslgen_write_expr(w, kind.operand)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Binary:
        strings.write_byte(w.sb, '(')
        wgslgen_write_expr(w, kind.left)
        strings.write_byte(w.sb, ' ')
        strings.write_string(w.sb, wgslgen_binary_op_text(kind.op))
        strings.write_byte(w.sb, ' ')
        wgslgen_write_expr(w, kind.right)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Select:
        strings.write_string(w.sb, "select(")
        wgslgen_write_expr(w, kind.reject)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.accept)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.condition)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Call_Result:
        // Read the result of a hoisted statement back through its binding.
        if name, ok := w.call_result[handle]; ok {
            strings.write_string(w.sb, name)
        } else {
            strings.write_string(w.sb, "_call_result")
        }
    case Ir_Expr_Math:
        wgslgen_write_math_expr(w, kind)
    case Ir_Expr_Relational:
        strings.write_string(w.sb, kind.fun == .All ? "all(" : "any(")
        wgslgen_write_expr(w, kind.argument)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Derivative:
        // The builtin name is the axis name with an optional precision suffix:
        // dpdx, dpdxCoarse, dpdxFine, dpdy, ..., fwidthCoarse and so on.
        axis_name := kind.axis == .X ? "dpdx" : kind.axis == .Y ? "dpdy" : "fwidth"
        strings.write_string(w.sb, axis_name)
        if kind.control == .Coarse {
            strings.write_string(w.sb, "Coarse")
        } else if kind.control == .Fine {
            strings.write_string(w.sb, "Fine")
        }
        strings.write_byte(w.sb, '(')
        wgslgen_write_expr(w, kind.expr)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_As:
        wgslgen_write_type_prefix(w, e.ty)
        wgslgen_write_expr(w, kind.expr)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Bitcast:
        strings.write_string(w.sb, "bitcast<")
        wgslgen_write_type(w, e.ty)
        strings.write_string(w.sb, ">(")
        wgslgen_write_expr(w, kind.expr)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Array_Length:
        strings.write_string(w.sb, "arrayLength(")
        wgslgen_write_pointer_value(w, kind.array)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Image_Sample:
        // Image operations delegate to the helpers below, which pick the
        // builtin name from the operand kinds.
        wgslgen_write_image_sample(w, kind)
    case Ir_Expr_Image_Load:
        wgslgen_write_image_load(w, kind)
    case Ir_Expr_Image_Query:
        wgslgen_write_image_query(w, kind)
    case Ir_Expr_Image_Gather:
        wgslgen_write_image_gather(w, kind)
    case Ir_Expr_Atomic_Result:
        if name, ok := w.atomic_result[handle]; ok {
            strings.write_string(w.sb, name)
        } else {
            strings.write_string(w.sb, "_atomic_result")
        }
    case Ir_Expr_Workgroup_Uniform_Load:
        strings.write_string(w.sb, "workgroupUniformLoad(")
        wgslgen_write_pointer_value(w, kind.pointer)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Subgroup_Collective:
        strings.write_string(w.sb, ir_subgroup_collective_name(kind.op, kind.collective_op))
        strings.write_byte(w.sb, '(')
        wgslgen_write_expr(w, kind.argument)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Subgroup_Ballot:
        strings.write_string(w.sb, "subgroupBallot(")
        if predicate, has := kind.predicate.?; has {
            wgslgen_write_expr(w, predicate)
        }
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Subgroup_Elect:
        strings.write_string(w.sb, "subgroupElect()")
    case Ir_Expr_Subgroup_Gather:
        strings.write_string(w.sb, ir_subgroup_gather_name(kind.mode))
        strings.write_byte(w.sb, '(')
        wgslgen_write_expr(w, kind.argument)
        if index, has := kind.index.?; has {
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, index)
        }
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Cooperative_Load:
        strings.write_string(w.sb, kind.row_major ? "coopLoadT<" : "coopLoad<")
        wgslgen_write_type(w, e.ty)
        strings.write_string(w.sb, ">(")
        wgslgen_write_pointer_value(w, kind.pointer)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.stride)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Cooperative_Multiply_Add:
        strings.write_string(w.sb, "coopMultiplyAdd(")
        wgslgen_write_expr(w, kind.a)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.b)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.c)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Ray_Query_Result:
        if name, ok := w.ray_query_result[handle]; ok {
            strings.write_string(w.sb, name)
        } else {
            strings.write_string(w.sb, "_ray_query_result")
        }
    case Ir_Expr_Ray_Query_Get_Intersection:
        // The committed and the candidate intersection have separate queries.
        if kind.committed {
            strings.write_string(w.sb, "rayQueryGetCommittedIntersection(")
        } else {
            strings.write_string(w.sb, "rayQueryGetCandidateIntersection(")
        }
        wgslgen_write_pointer_value(w, kind.query)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Hit_Object_Query:
        switch kind.query {
        case .Is_Empty:
            strings.write_string(w.sb, "hitObjectIsEmpty(")
        case .Is_Hit:
            strings.write_string(w.sb, "hitObjectIsHit(")
        case .Is_Miss:
            strings.write_string(w.sb, "hitObjectIsMiss(")
        case .Intersection:
            strings.write_string(w.sb, "hitObjectGetIntersection(")
        }
        wgslgen_write_pointer_value(w, kind.hit_object)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Buffer_View:
        strings.write_string(w.sb, "bufferView<")
        if ptr_base, has_ptr := wgslgen_type_pointer_for_writer(w, e.ty); has_ptr {
            wgslgen_write_type(w, ptr_base)
        }
        strings.write_string(w.sb, ">(")
        wgslgen_write_pointer_value(w, kind.buffer)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.offset)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Buffer_Array_View:
        strings.write_string(w.sb, "bufferArrayView<")
        if ptr_base, has_ptr := wgslgen_type_pointer_for_writer(w, e.ty); has_ptr {
            wgslgen_write_type(w, ptr_base)
        }
        strings.write_string(w.sb, ">(")
        wgslgen_write_pointer_value(w, kind.buffer)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.offset)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.size)
        strings.write_byte(w.sb, ')')
    case Ir_Expr_Buffer_Length:
        strings.write_string(w.sb, "bufferLength(")
        wgslgen_write_pointer_value(w, kind.buffer)
        strings.write_byte(w.sb, ')')
    }
}

/*
Returns the WGSL operator token of a binary operation.

Every operator the IR models has a spelling here; the `?` returned for an
unknown value marks the output as broken instead of silently dropping it.
*/
@(private = "file")
wgslgen_binary_op_text :: proc(op: Ir_Binary_Op) -> string {
    // Every operator the IR models has a spelling here.
    #partial switch op {
    case .Add:
        return "+"
    case .Subtract:
        return "-"
    case .Multiply:
        return "*"
    case .Divide:
        return "/"
    case .Modulo:
        return "%"
    case .And:
        return "&"
    case .Or:
        return "|"
    case .Xor:
        return "^"
    case .Shift_Left:
        return "<<"
    case .Shift_Right:
        return ">>"
    case .Logical_And:
        return "&&"
    case .Logical_Or:
        return "||"
    case .Equal:
        return "=="
    case .Not_Equal:
        return "!="
    case .Less:
        return "<"
    case .Less_Equal:
        return "<="
    case .Greater:
        return ">"
    case .Greater_Equal:
        return ">="
    }
    return "?"
}

/*
Writes a math builtin call over the IR arguments in source order.
*/
@(private = "file")
wgslgen_write_math_expr :: proc(w: ^Wgslgen_Writer, kind: Ir_Expr_Math) {
    // A math builtin is a plain call over its arguments in source order.
    strings.write_string(w.sb, ir_math_fun_name(kind.fun))
    strings.write_byte(w.sb, '(')
    for arg, i in kind.args {
        if i > 0 {
            strings.write_string(w.sb, ", ")
        }
        wgslgen_write_expr(w, arg)
    }
    strings.write_byte(w.sb, ')')
}

/*
Writes a texture sampling call.

The builtin name depends on whether the sample compares against a depth
reference and on how the level of detail is chosen: `textureSample`,
`textureSampleLevel`, `textureSampleBias`, `textureSampleGrad`,
`textureSampleBaseClampToEdge` or one of the `textureSampleCompare` forms. The
argument order follows WGSL: image, sampler, coordinate, optional array index,
then the level, gradient, bias, depth reference or fixed level, and finally the
optional offset.
*/
@(private = "file")
wgslgen_write_image_sample :: proc(w: ^Wgslgen_Writer, kind: Ir_Expr_Image_Sample) {
    // The image type decides how a fixed level of zero or one is typed: depth
    // textures take an integer level, colour textures a float one.
    image_expr := &w.m.expressions[int(kind.image)]
    image_tag, _ := ir_type_get(w.m, image_expr.ty).inner.(Ir_Image_Type)

    // A depth reference turns the sample into a comparison, which is spelled
    // only as `textureSampleCompare` or `textureSampleCompareLevel`.
    depth_ref, is_compare := kind.depth_ref.?
    name: string
    if is_compare {
        if _, is_zero := kind.level.(Ir_Sample_Zero); is_zero {
            name = "textureSampleCompareLevel"
        } else {
            name = "textureSampleCompare"
        }
    } else {
        switch level in kind.level {
        case Ir_Sample_Auto:
            name = "textureSample"
        case Ir_Sample_Exact:
            name = "textureSampleLevel"
        case Ir_Sample_Bias:
            name = "textureSampleBias"
        case Ir_Sample_Gradient:
            name = "textureSampleGrad"
        case Ir_Sample_Base_Clamp:
            name = "textureSampleBaseClampToEdge"
        case Ir_Sample_Zero, Ir_Sample_One:
            name = "textureSampleLevel"
        }
    }

    strings.write_string(w.sb, name)
    strings.write_byte(w.sb, '(')
    // Image, sampler and coordinate are always present and always in this order.
    wgslgen_write_expr(w, kind.image)
    strings.write_string(w.sb, ", ")
    wgslgen_write_expr(w, kind.sampler)
    strings.write_string(w.sb, ", ")
    wgslgen_write_expr(w, kind.coordinate)
    // The array index of an array texture comes before the level argument.
    if array_index, has_ai := kind.array_index.?; has_ai {
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, array_index)
    }
    if is_compare {
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, depth_ref)
    } else {
        switch level in kind.level {
        case Ir_Sample_Auto:
        // no extra argument
        case Ir_Sample_Exact:
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, level.expr)
        case Ir_Sample_Bias:
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, level.expr)
        case Ir_Sample_Gradient:
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, level.dx)
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, level.dy)
        case Ir_Sample_Base_Clamp:
        // no extra argument
        case Ir_Sample_Zero:
            strings.write_string(w.sb, image_tag.class == .Depth ? ", 0i" : ", 0.0")
        case Ir_Sample_One:
            strings.write_string(w.sb, image_tag.class == .Depth ? ", 1i" : ", 1.0")
        }
    }
    if offset, has_offset := kind.offset.?; has_offset {
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, offset)
    }
    strings.write_byte(w.sb, ')')
}

/*
Writes a texture load call.

`textureLoad` takes the coordinate, an optional array index and then either a
sample index for a multisampled texture or a mip level for every other texture.
*/
@(private = "file")
wgslgen_write_image_load :: proc(w: ^Wgslgen_Writer, kind: Ir_Expr_Image_Load) {
    // textureLoad(t, coords, [array_index], [level|sample_index]): a
    // multisampled texture takes a sample index, every other one a mip level.
    strings.write_string(w.sb, "textureLoad(")
    wgslgen_write_expr(w, kind.image)
    strings.write_string(w.sb, ", ")
    wgslgen_write_expr(w, kind.coordinate)
    if array_index, has_ai := kind.array_index.?; has_ai {
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, array_index)
    }
    if sample_index, has_sample := kind.sample_index.?; has_sample {
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, sample_index)
    } else if level, has_level := kind.level.?; has_level {
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, level)
    }
    strings.write_byte(w.sb, ')')
}

/*
Writes one texture query call.

`textureDimensions` takes an optional level; the layer, level and sample counts
take no argument beyond the texture.
*/
@(private = "file")
wgslgen_write_image_query :: proc(w: ^Wgslgen_Writer, kind: Ir_Expr_Image_Query) {
    // Each query maps to one texture builtin; only textureDimensions takes a
    // level argument.
    switch kind.kind {
    case .Size:
        strings.write_string(w.sb, "textureDimensions(")
        wgslgen_write_expr(w, kind.image)
        if level, has_level := kind.level.?; has_level {
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, level)
        }
        strings.write_byte(w.sb, ')')
    case .Layers:
        strings.write_string(w.sb, "textureNumLayers(")
        wgslgen_write_expr(w, kind.image)
        strings.write_byte(w.sb, ')')
    case .Levels:
        strings.write_string(w.sb, "textureNumLevels(")
        wgslgen_write_expr(w, kind.image)
        strings.write_byte(w.sb, ')')
    case .Samples:
        strings.write_string(w.sb, "textureNumSamples(")
        wgslgen_write_expr(w, kind.image)
        strings.write_byte(w.sb, ')')
    }
}

/*
Writes a texture gather call.

A gather with a depth reference is `textureGatherCompare(image, sampler,
coordinate, [array_index], depth_ref, [offset])`. Without a comparison the
component comes first for colour textures, while a depth texture is gathered as
`textureGather(image, sampler, coordinate, ...)` without a component.
*/
@(private = "file")
wgslgen_write_image_gather :: proc(w: ^Wgslgen_Writer, kind: Ir_Expr_Image_Gather) {
    if depth_ref, is_compare := kind.depth_ref.?; is_compare {
        strings.write_string(w.sb, "textureGatherCompare(")
        wgslgen_write_expr(w, kind.image)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.sampler)
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, array_index)
        }
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, depth_ref)
        if offset, has_offset := kind.offset.?; has_offset {
            strings.write_string(w.sb, ", ")
            wgslgen_write_expr(w, offset)
        }
        strings.write_byte(w.sb, ')')
        return
    }
    // Depth textures gathered without comparison use the argument order
    // textureGather(t, s, coords, ...) without a component argument.
    is_depth_gather := false
    image_expr := &w.m.expressions[int(kind.image)]
    if image, is_image := ir_type_get(w.m, image_expr.ty).inner.(Ir_Image_Type);
       is_image && image.class == .Depth {
        is_depth_gather = true
    }
    strings.write_string(w.sb, "textureGather(")
    if !is_depth_gather {
        fmt.sbprintf(w.sb, "%d, ", kind.component)
    }
    wgslgen_write_expr(w, kind.image)
    strings.write_string(w.sb, ", ")
    wgslgen_write_expr(w, kind.sampler)
    strings.write_string(w.sb, ", ")
    wgslgen_write_expr(w, kind.coordinate)
    if array_index, has_ai := kind.array_index.?; has_ai {
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, array_index)
    }
    if offset, has_offset := kind.offset.?; has_offset {
        strings.write_string(w.sb, ", ")
        wgslgen_write_expr(w, offset)
    }
    strings.write_byte(w.sb, ')')
}
