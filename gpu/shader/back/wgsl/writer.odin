// WGSL source writer for the typed IR.
//
// The writer emits valid WGSL for core IR modules. It is used for round-trip
// testing (WGSL -> IR -> WGSL -> IR) and as a debugging aid; it is not meant to
// preserve source formatting.
package wgslgen

import "core:fmt"
import "core:strings"

import ir "../../ir"

Writer :: struct {
    m:                ^ir.Module,
    sb:               ^strings.Builder,
    cur_fn:           ^ir.Function,
    has_cur_fn:       bool,
    uses_f16:         bool,
    uses_immediate:   bool,
    uses_packed_dot:  bool,
    uses_subgroups:   bool,
    indent:           int,
    local_names:      map[ir.Local_Handle]string,
    call_result:      map[ir.Expr_Handle]string,
    atomic_result:    map[ir.Expr_Handle]string,
    ray_query_result: map[ir.Expr_Handle]string,
    temp_counter:     int,
    predeclared:      map[string]bool,
    owned_strings:    [dynamic]string,
    pre:              ^strings.Builder,
    pre_buf:          strings.Builder,
    used_names:       map[string]bool,
}

write_module :: proc(m: ^ir.Module, allocator := context.allocator) -> string {
    sb := strings.builder_make(allocator)
    write_module_to(&sb, m)
    return strings.to_string(sb)
}

write_module_to :: proc(sb: ^strings.Builder, m: ^ir.Module) {
    w := Writer {
        m  = m,
        sb = sb,
    }
    w.owned_strings.allocator = context.allocator
    w.local_names = make(map[ir.Local_Handle]string)
    w.call_result = make(map[ir.Expr_Handle]string)
    w.atomic_result = make(map[ir.Expr_Handle]string)
    w.ray_query_result = make(map[ir.Expr_Handle]string)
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
        name_f32 := writer_make_name(&w, "%sf32", base)
        name_f16 := writer_make_name(&w, "%sf16", base)
        w.predeclared[name_f32] = true
        w.predeclared[name_f16] = true
        for n in 2 ..= 4 {
            name_vec_f32 := writer_make_name(&w, "%svec%d_f32", base, n)
            name_vec_f16 := writer_make_name(&w, "%svec%d_f16", base, n)
            w.predeclared[name_vec_f32] = true
            w.predeclared[name_vec_f16] = true
        }
    }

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

    scan_module(&w)
    write_module_parts(&w)
}

@(private = "file")
writer_make_name :: proc(w: ^Writer, format: string, args: ..any) -> string {
    name := fmt.aprintf(format, ..args)
    append(&w.owned_strings, name)
    return name
}

@(private = "file")
writer_new_temp :: proc(w: ^Writer, prefix: string) -> string {
    for {
        name := writer_make_name(w, "%s%d", prefix, w.temp_counter)
        w.temp_counter += 1
        if !w.used_names[name] {
            w.used_names[name] = true
            return name
        }
    }
}

// -----------------------------------------------------------------------------
// Pre-scan: directives
// -----------------------------------------------------------------------------

scan_module :: proc(w: ^Writer) {
    m := w.m
    if .Packed_4x8_Integer_Dot_Product in m.required_features {
        w.uses_packed_dot = true
    }
    if .Subgroups in m.required_features {
        w.uses_subgroups = true
    }
    for t in m.types {
        #partial switch inner in t.inner {
        case ir.Scalar_Type:
            if inner.kind == .F16 {
                w.uses_f16 = true
            }
        case ir.Vector_Type:
            if inner.scalar == .F16 {
                w.uses_f16 = true
            }
        case ir.Matrix_Type:
            if inner.scalar == .F16 {
                w.uses_f16 = true
            }
        case ir.Atomic_Type:
            if inner.scalar == .F16 {
                w.uses_f16 = true
            }
        case ir.Cooperative_Matrix_Type:
            if inner.scalar == .F16 {
                w.uses_f16 = true
            }
        case ir.Pointer_Type:
            if inner.address_space == .Immediate {
                w.uses_immediate = true
            }
        }
    }
    for g in m.globals {
        if g.address_space == .Immediate {
            w.uses_immediate = true
        }
    }
    for e in m.expressions {
        if e.ty != ir.Type_Handle(0xFFFF_FFFF) {
            // no-op: types were already scanned
        }
        #partial switch _ in e.kind {
        case ir.Expr_Subgroup_Collective,
             ir.Expr_Subgroup_Ballot,
             ir.Expr_Subgroup_Elect,
             ir.Expr_Subgroup_Gather:
            w.uses_subgroups = true
        }
    }
    for s in m.statements {
        if barrier, is_barrier := s.kind.(ir.Stmt_Barrier);
           is_barrier && barrier.kind == .Subgroup {
            w.uses_subgroups = true
        }
    }
    // Check constants and overrides for f16 types not otherwise referenced.
    for c in m.constants {
        if type_uses_f16(w, c.ty) {
            w.uses_f16 = true
        }
    }
    for o in m.overrides {
        if type_uses_f16(w, o.ty) {
            w.uses_f16 = true
        }
    }
    for f in m.functions {
        if res, has := f.result.?; has && type_uses_f16(w, res.ty) {
            w.uses_f16 = true
        }
        for arg in f.arguments {
            if type_uses_f16(w, arg.ty) {
                w.uses_f16 = true
            }
        }
    }
}

type_uses_f16 :: proc(w: ^Writer, ty: ir.Type_Handle) -> bool {
    if ty == ir.Type_Handle(0xFFFF_FFFF) {
        return false
    }
    t := ir.type_get(w.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return inner.kind == .F16
    case ir.Vector_Type:
        return inner.scalar == .F16
    case ir.Matrix_Type:
        return inner.scalar == .F16
    case ir.Atomic_Type:
        return inner.scalar == .F16
    case ir.Cooperative_Matrix_Type:
        return inner.scalar == .F16
    case ir.Pointer_Type:
        return type_uses_f16(w, inner.base)
    case ir.Array_Type:
        return type_uses_f16(w, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_uses_f16(w, member.ty) {
                return true
            }
        }
    case ir.Binding_Array_Type:
        return type_uses_f16(w, inner.base)
    }
    return false
}

// -----------------------------------------------------------------------------
// Module parts
// -----------------------------------------------------------------------------

write_module_parts :: proc(w: ^Writer) {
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
    if w.uses_f16 || w.uses_packed_dot || w.uses_subgroups || card(m.required_features) > 0 {
        strings.write_byte(w.sb, '\n')
    }

    // Struct declarations (skipping predeclared result structs).
    struct_count := 0
    for t in m.types {
        if st, is_struct := t.inner.(ir.Struct_Type); is_struct {
            if w.predeclared[st.name] {
                continue
            }
            write_struct_def(w, st)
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
        write_type(w, c.ty)
        strings.write_string(w.sb, " = ")
        write_const_value(w, c.ty, c.value)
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
        write_type(w, o.ty)
        if init_expr, has_init := o.init_expr.?; has_init {
            strings.write_string(w.sb, " = ")
            write_expr(w, init_expr)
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
            fmt.sbprintf(w.sb, "<%s", ir.address_space_name(g.address_space))
            if g.address_space == .Storage {
                fmt.sbprintf(w.sb, ", %s", ir.access_mode_name(g.access))
            }
            strings.write_byte(w.sb, '>')
        } else if g.address_space == .Private {
            strings.write_string(w.sb, "<private>")
        }
        fmt.sbprintf(w.sb, " %s: ", g.name)
        write_type(w, g.ty)
        if init_const, has_init := g.init.?; has_init {
            strings.write_string(w.sb, " = ")
            write_const_value(w, g.ty, init_const)
        } else if init_expr, has_init_expr := g.init_expr.?; has_init_expr {
            strings.write_string(w.sb, " = ")
            write_expr(w, init_expr)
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
        write_function(w, &f, ir.Function_Handle(fi))
    }
}

// -----------------------------------------------------------------------------
// Types and literals
// -----------------------------------------------------------------------------

@(private = "file")
write_type :: proc(w: ^Writer, ty: ir.Type_Handle) {
    t := ir.type_get(w.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        strings.write_string(w.sb, ir.scalar_kind_name(inner.kind))
    case ir.Vector_Type:
        fmt.sbprintf(w.sb, "vec%d<%s>", inner.size, ir.scalar_kind_name(inner.scalar))
    case ir.Matrix_Type:
        fmt.sbprintf(
            w.sb,
            "mat%dx%d<%s>",
            inner.columns,
            inner.rows,
            ir.scalar_kind_name(inner.scalar),
        )
    case ir.Atomic_Type:
        if inner.vector_size == 2 {
            fmt.sbprintf(w.sb, "atomic<vec2<%s>>", ir.scalar_kind_name(inner.scalar))
        } else {
            fmt.sbprintf(w.sb, "atomic<%s>", ir.scalar_kind_name(inner.scalar))
        }
    case ir.Pointer_Type:
        fmt.sbprintf(w.sb, "ptr<%s, ", ir.address_space_name(inner.address_space))
        write_type(w, inner.base)
        if inner.address_space == .Storage {
            fmt.sbprintf(w.sb, ", %s", ir.access_mode_name(inner.access))
        }
        strings.write_byte(w.sb, '>')
    case ir.Array_Type:
        strings.write_string(w.sb, "array<")
        write_type(w, inner.base)
        #partial switch size in inner.size {
        case ir.Array_Const:
            fmt.sbprintf(w.sb, ", %d", size.count)
        case ir.Array_Override:
            o := w.m.overrides[int(size.handle)]
            fmt.sbprintf(w.sb, ", %s", o.name)
        case ir.Array_Dynamic:
        // runtime-sized
        }
        strings.write_byte(w.sb, '>')
    case ir.Struct_Type:
        strings.write_string(w.sb, inner.name)
    case ir.Image_Type:
        write_image_type(w, inner)
    case ir.Sampler_Type:
        strings.write_string(w.sb, inner.comparison ? "sampler_comparison" : "sampler")
    case ir.Cooperative_Matrix_Type:
        fmt.sbprintf(
            w.sb,
            "coop_mat%dx%d<%s, %s>",
            inner.columns,
            inner.rows,
            ir.scalar_kind_name(inner.scalar),
            ir.cooperative_role_name(inner.role),
        )
    case ir.Acceleration_Structure_Type:
        strings.write_string(w.sb, "acceleration_structure")
    case ir.Ray_Query_Type:
        strings.write_string(w.sb, "ray_query")
    case ir.Hit_Object_Type:
        strings.write_string(w.sb, "hit_object")
    case ir.Buffer_Type:
        strings.write_string(w.sb, "buffer")
        #partial switch size in inner.size {
        case ir.Array_Const:
            fmt.sbprintf(w.sb, "<%d>", size.count)
        case ir.Array_Override:
            o := w.m.overrides[int(size.handle)]
            fmt.sbprintf(w.sb, "<%s>", o.name)
        case ir.Array_Dynamic:
        }
    case ir.Binding_Array_Type:
        strings.write_string(w.sb, "binding_array<")
        write_type(w, inner.base)
        #partial switch size in inner.size {
        case ir.Array_Const:
            fmt.sbprintf(w.sb, ", %d", size.count)
        case ir.Array_Override:
            o := w.m.overrides[int(size.handle)]
            fmt.sbprintf(w.sb, ", %s", o.name)
        case ir.Array_Dynamic:
        }
        strings.write_byte(w.sb, '>')
    }
}

@(private = "file")
write_image_type :: proc(w: ^Writer, image: ir.Image_Type) {
    switch image.class {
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
        fmt.sbprintf(w.sb, "<%s>", ir.scalar_kind_name(image.scalar))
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
            ir.texel_format_name(image.format),
            ir.access_mode_name(image.access),
        )
    case .External:
        strings.write_string(w.sb, "texture_external")
    }
}

@(private = "file")
round_up :: proc(n, alignment: u32) -> u32 {
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

@(private = "file")
natural_layout :: proc(w: ^Writer, handle: ir.Type_Handle) -> (size, align: u32) {
    t := ir.type_get(w.m, handle)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        s := ir.scalar_kind_size(inner.kind)
        return s, s
    case ir.Atomic_Type:
        s := ir.scalar_kind_size(inner.scalar)
        if inner.vector_size == 2 {
            return s * 2, s * 2
        }
        return s, s
    case ir.Vector_Type:
        elem := ir.scalar_kind_size(inner.scalar)
        factor: u32 = inner.size == 2 ? 2 : 4
        return u32(inner.size) * elem, factor * elem
    case ir.Matrix_Type:
        elem := ir.scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        col_size := u32(inner.rows) * elem
        col_stride := round_up(col_size, col_align)
        return u32(inner.columns) * col_stride, col_align
    case ir.Pointer_Type:
        return 8, 8
    case ir.Array_Type:
        _, base_align := natural_layout(w, inner.base)
        count: u32 = 0
        #partial switch size in inner.size {
        case ir.Array_Const:
            count = size.count
        }
        return count * inner.stride, base_align
    case ir.Struct_Type:
        return inner.size, inner.alignment
    case ir.Image_Type, ir.Sampler_Type:
        return 0, 1
    }
    return 0, 1
}

@(private = "file")
write_struct_def :: proc(w: ^Writer, st: ir.Struct_Type) {
    strings.write_string(w.sb, "struct ")
    strings.write_string(w.sb, st.name)
    strings.write_string(w.sb, " {\n")
    offset: u32 = 0
    struct_align := max(st.alignment, 1)
    for member, i in st.members {
        natural_size, natural_align := natural_layout(w, member.ty)
        desired_align := max(natural_align, 1)
        place := round_up(offset, desired_align)
        emit_align: u32 = 0
        if place != member.offset {
            // Find the smallest power-of-two alignment that moves the member to
            // the recorded offset.
            a := desired_align
            for a <= (u32(1) << 30) {
                if round_up(offset, a) == member.offset {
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

        next_offset: u32
        if i + 1 < len(st.members) {
            next_offset = st.members[i + 1].offset
        } else {
            next_offset = st.size
        }
        footprint := next_offset - place
        is_runtime_array := false
        if arr, is_arr := ir.type_get(w.m, member.ty).inner.(ir.Array_Type); is_arr {
            if _, is_dyn := arr.size.(ir.Array_Dynamic); is_dyn {
                is_runtime_array = true
            }
        }
        if !is_runtime_array && footprint > natural_size {
            fmt.sbprintf(w.sb, "@size(%d) ", footprint)
        }
        if binding, has_binding := member.binding.?; has_binding {
            write_io_binding_attrs(w, binding)
            strings.write_byte(w.sb, ' ')
        }
        fmt.sbprintf(w.sb, "%s: ", member.name)
        write_type(w, member.ty)
        strings.write_string(w.sb, ",\n")
        offset = next_offset
    }
    strings.write_string(w.sb, "}\n")
}

@(private = "file")
write_scalar_literal :: proc(w: ^Writer, kind: ir.Scalar_Kind, value: ir.Scalar_Value) {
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
        write_float_literal(w, f64(v), 9, "f", .F32)
    case f16:
        write_float_literal(w, f64(v), 5, "h", .F16)
    case f64:
        write_float_literal(w, v, 17, "lf", .F64)
    case:
        _ = kind
        strings.write_string(w.sb, "0")
    }
}

@(private = "file")
write_float_literal :: proc(
    w: ^Writer,
    value: f64,
    precision: int,
    suffix: string,
    kind: ir.Scalar_Kind,
) {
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
        } else {
            strings.write_string(
                w.sb,
                negative ? "bitcast<f64>(0xfff0000000000000lu)" : "bitcast<f64>(0x7ff0000000000000lu)",
            )
        }
        return
    }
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

@(private = "file")
write_const_value :: proc(w: ^Writer, ty: ir.Type_Handle, value: ir.Const_Value) {
    #partial switch v in value {
    case ir.Const_Zero:
        write_zero_value(w, ty)
    case ir.Const_Scalar:
        kind, _ := scalar_kind_of_type(w, ty)
        write_scalar_literal(w, kind, v.value)
    case ir.Const_Composite:
        t := ir.type_get(w.m, ty)
        #partial switch inner in t.inner {
        case ir.Vector_Type:
            write_type(w, ty)
            strings.write_byte(w.sb, '(')
            for comp, i in v.components {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                write_const_scalar(w, inner.scalar, comp)
            }
            strings.write_byte(w.sb, ')')
        case ir.Matrix_Type:
            write_type(w, ty)
            strings.write_byte(w.sb, '(')
            for comp, i in v.components {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                write_const_scalar(w, inner.scalar, comp)
            }
            strings.write_byte(w.sb, ')')
        case ir.Array_Type:
            strings.write_string(w.sb, "array<")
            write_type(w, inner.base)
            fmt.sbprintf(w.sb, ", %d>(", len(v.components))
            for comp, i in v.components {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                write_const_value(w, inner.base, comp)
            }
            strings.write_byte(w.sb, ')')
        case ir.Struct_Type:
            fmt.sbprintf(w.sb, "%s(", inner.name)
            for comp, i in v.components {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                member_ty: ir.Type_Handle = ir.Type_Handle(0)
                if i < len(inner.members) {
                    member_ty = inner.members[i].ty
                }
                write_const_value(w, member_ty, comp)
            }
            strings.write_byte(w.sb, ')')
        case:
            strings.write_string(w.sb, "0")
        }
    }
}

@(private = "file")
write_const_scalar :: proc(w: ^Writer, kind: ir.Scalar_Kind, value: ir.Const_Value) {
    #partial switch v in value {
    case ir.Const_Scalar:
        write_scalar_literal(w, kind, v.value)
    case ir.Const_Zero:
        write_scalar_literal(w, kind, zero_scalar(kind))
    case:
        strings.write_string(w.sb, "0")
    }
}

@(private = "file")
zero_scalar :: proc(kind: ir.Scalar_Kind) -> ir.Scalar_Value {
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

@(private = "file")
write_zero_value :: proc(w: ^Writer, ty: ir.Type_Handle) {
    write_type(w, ty)
    strings.write_string(w.sb, "()")
}

@(private = "file")
scalar_kind_of_type :: proc(w: ^Writer, ty: ir.Type_Handle) -> (kind: ir.Scalar_Kind, ok: bool) {
    if ty == ir.Type_Handle(0xFFFF_FFFF) {
        return .Bool, false
    }
    t := ir.type_get(w.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return inner.kind, true
    case ir.Vector_Type:
        return inner.scalar, true
    case ir.Matrix_Type:
        return inner.scalar, true
    }
    return .Bool, false
}

// -----------------------------------------------------------------------------
// IO binding attributes
// -----------------------------------------------------------------------------

@(private = "file")
write_io_binding_attrs :: proc(w: ^Writer, binding: ir.Io_Binding) {
    #partial switch b in binding {
    case ir.Io_Builtin:
        fmt.sbprintf(w.sb, "@builtin(%s", ir.builtin_name(b.builtin))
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
    case ir.Io_Location:
        fmt.sbprintf(w.sb, "@location(%d)", b.location)
        if interpolation, has_interp := b.interpolation.?; has_interp {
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

@(private = "file")
writer_global_name :: proc(w: ^Writer, handle: Maybe(ir.Global_Handle)) -> string {
    if h, has := handle.?; has && int(h) < len(w.m.globals) {
        return w.m.globals[int(h)].name
    }
    return "?"
}

// -----------------------------------------------------------------------------
// Functions
// -----------------------------------------------------------------------------

@(private = "file")
find_entry_point :: proc(w: ^Writer, fn_handle: ir.Function_Handle) -> (^ir.Entry_Point, bool) {
    for i in 0 ..< len(w.m.entry_points) {
        if w.m.entry_points[i].function == fn_handle {
            return &w.m.entry_points[i], true
        }
    }
    return nil, false
}

@(private = "file")
write_function :: proc(w: ^Writer, fn: ^ir.Function, fn_handle: ir.Function_Handle) {
    // Entry point attributes.
    if ep, is_entry := find_entry_point(w, fn_handle); is_entry {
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
            strings.write_string(w.sb, writer_global_name(w, ep.mesh_output))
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
            strings.write_string(w.sb, writer_global_name(w, ep.task_payload))
            strings.write_string(w.sb, ") ")
        }
        if ep.incoming_payload != nil {
            strings.write_string(w.sb, "@incoming_payload(")
            strings.write_string(w.sb, writer_global_name(w, ep.incoming_payload))
            strings.write_string(w.sb, ") ")
        }
        if ep.stage == .Compute || ep.stage == .Task || ep.stage == .Mesh {
            strings.write_string(w.sb, "@workgroup_size(")
            #unroll for i in 0 ..< 3 {
                if i > 0 {
                    strings.write_string(w.sb, ", ")
                }
                if expr, has_expr := ep.workgroup_size_exprs[i].?; has_expr {
                    write_expr(w, expr)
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
            write_expr(w, sg_expr)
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
        if st, is_struct := t.inner.(ir.Struct_Type); is_struct {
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
            base = "v"
        }
        name := base
        suffix := 2
        for w.used_names[name] {
            name = writer_make_name(w, "%s_%d", base, suffix)
            suffix += 1
        }
        w.used_names[name] = true
        w.local_names[local_handle] = name
    }
    w.cur_fn = fn
    w.has_cur_fn = true
    w.indent = 0
    w.temp_counter = 0
    defer {
        w.cur_fn = nil
        w.has_cur_fn = false
    }

    strings.write_string(w.sb, "fn ")
    strings.write_string(w.sb, fn.name)
    strings.write_byte(w.sb, '(')
    for arg, i in fn.arguments {
        if i > 0 {
            strings.write_string(w.sb, ", ")
        }
        if binding, has_binding := arg.binding.?; has_binding {
            if fn_has_entry(w, fn_handle) {
                write_io_binding_attrs(w, binding)
                strings.write_byte(w.sb, ' ')
            }
        }
        strings.write_string(w.sb, arg.name)
        strings.write_string(w.sb, ": ")
        write_type(w, arg.ty)
    }
    strings.write_byte(w.sb, ')')
    if res, has_res := fn.result.?; has_res {
        strings.write_string(w.sb, " -> ")
        if binding, has_binding := res.binding.?; has_binding {
            if fn_has_entry(w, fn_handle) {
                write_io_binding_attrs(w, binding)
                strings.write_byte(w.sb, ' ')
            }
        }
        write_type(w, res.ty)
    }
    strings.write_string(w.sb, " {\n")

    // Local variable declarations at function top.
    for local_handle in fn.locals {
        local := w.m.locals[int(local_handle)]
        write_indent(w, 1)
        fmt.sbprintf(w.sb, "var %s: ", w.local_names[local_handle])
        write_type(w, local.ty)
        strings.write_string(w.sb, ";\n")
    }

    for stmt in fn.body {
        write_stmt(w, stmt)
    }
    strings.write_string(w.sb, "}\n")
}

@(private = "file")
fn_has_entry :: proc(w: ^Writer, fn_handle: ir.Function_Handle) -> bool {
    _, ok := find_entry_point(w, fn_handle)
    return ok
}

@(private = "file")
write_indent_to :: proc(sb: ^strings.Builder, depth: int) {
    for _ in 0 ..< depth {
        strings.write_string(sb, "    ")
    }
}

@(private = "file")
write_indent :: proc(w: ^Writer, depth: int) {
    write_indent_to(w.sb, depth)
}

// -----------------------------------------------------------------------------
// Statements
// -----------------------------------------------------------------------------

@(private = "file")
write_stmt_list :: proc(w: ^Writer, stmts: []ir.Stmt_Handle, depth: int) {
    old_indent := w.indent
    w.indent = depth
    for stmt in stmts {
        write_stmt(w, stmt)
    }
    w.indent = old_indent
}

// Writes a statement, hoisting any expression preludes (temporaries) that were
// produced while lowering its expressions before the statement text.
@(private = "file")
write_stmt :: proc(w: ^Writer, handle: ir.Stmt_Handle) {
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
    write_stmt_inner(w, handle)
    w.sb = parent_sb
    w.pre = parent_pre
    if strings.builder_len(pre) > 0 {
        strings.write_string(parent_sb, strings.to_string(pre))
    }
    strings.write_string(parent_sb, strings.to_string(buf))
}

@(private = "file")
write_stmt_inner :: proc(w: ^Writer, handle: ir.Stmt_Handle) {
    stmt := ir.statement_get(w.m, handle)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Store:
        write_indent(w, w.indent)
        write_pointer_target(w, kind.pointer)
        strings.write_string(w.sb, " = ")
        write_expr(w, kind.value)
        strings.write_string(w.sb, ";\n")

    case ir.Stmt_Block:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "{\n")
        write_stmt_list(w, kind.stmts, w.indent + 1)
        write_indent(w, w.indent)
        strings.write_string(w.sb, "}\n")

    case ir.Stmt_If:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "if ")
        write_expr(w, kind.condition)
        strings.write_string(w.sb, " {\n")
        write_stmt_list(w, kind.accept, w.indent + 1)
        write_indent(w, w.indent)
        strings.write_byte(w.sb, '}')
        if len(kind.reject) > 0 {
            strings.write_string(w.sb, " else {\n")
            write_stmt_list(w, kind.reject, w.indent + 1)
            write_indent(w, w.indent)
            strings.write_byte(w.sb, '}')
        }
        strings.write_byte(w.sb, '\n')

    case ir.Stmt_Switch:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "switch ")
        write_expr(w, kind.selector)
        strings.write_string(w.sb, " {\n")
        for case_ in kind.cases {
            write_indent(w, w.indent + 1)
            has_selectors := len(case_.selectors) > 0
            if has_selectors {
                strings.write_string(w.sb, "case ")
                for sel, i in case_.selectors {
                    if i > 0 {
                        strings.write_string(w.sb, ", ")
                    }
                    write_expr(w, sel.value)
                }
                if case_.is_default {
                    strings.write_string(w.sb, ", default")
                }
                strings.write_string(w.sb, ": {\n")
            } else {
                strings.write_string(w.sb, "default: {\n")
            }
            write_stmt_list(w, case_.body, w.indent + 2)
            write_indent(w, w.indent + 1)
            strings.write_string(w.sb, "}\n")
        }
        write_indent(w, w.indent)
        strings.write_string(w.sb, "}\n")

    case ir.Stmt_Loop:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "loop {\n")
        write_stmt_list(w, kind.body, w.indent + 1)
        break_if, has_break_if := kind.break_if.?
        if len(kind.continuing) > 0 || has_break_if {
            write_indent(w, w.indent + 1)
            strings.write_string(w.sb, "continuing {\n")
            write_stmt_list(w, kind.continuing, w.indent + 2)
            if has_break_if {
                write_indent(w, w.indent + 2)
                strings.write_string(w.sb, "break if ")
                write_expr(w, break_if)
                strings.write_string(w.sb, ";\n")
            }
            write_indent(w, w.indent + 1)
            strings.write_string(w.sb, "}\n")
        }
        write_indent(w, w.indent)
        strings.write_string(w.sb, "}\n")

    case ir.Stmt_Return:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "return")
        if value, has_value := kind.value.?; has_value {
            strings.write_byte(w.sb, ' ')
            write_expr(w, value)
        }
        strings.write_string(w.sb, ";\n")

    case ir.Stmt_Call:
        fn := w.m.functions[int(kind.function)]
        write_indent(w, w.indent)
        if result_handle, has_result := kind.result.?; has_result {
            name := writer_new_temp(w, "_tmp")
            w.call_result[result_handle] = name
            fmt.sbprintf(w.sb, "let %s = ", name)
        }
        strings.write_string(w.sb, fn.name)
        strings.write_byte(w.sb, '(')
        for arg, i in kind.args {
            if i > 0 {
                strings.write_string(w.sb, ", ")
            }
            write_expr(w, arg)
        }
        strings.write_string(w.sb, ");\n")

    case ir.Stmt_Image_Store:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "textureStore(")
        write_expr(w, kind.image)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(w.sb, ", ")
            write_expr(w, array_index)
        }
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.value)
        strings.write_string(w.sb, ");\n")

    case ir.Stmt_Image_Atomic:
        write_indent(w, w.indent)
        strings.write_string(w.sb, ir.texture_atomic_fun_name(kind.fun))
        strings.write_byte(w.sb, '(')
        write_expr(w, kind.image)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(w.sb, ", ")
            write_expr(w, array_index)
        }
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.value)
        strings.write_string(w.sb, ");\n")

    case ir.Stmt_Debug_Printf:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "debugPrintf(\"")
        strings.write_string(w.sb, kind.format)
        strings.write_byte(w.sb, '"')
        for arg in kind.args {
            strings.write_string(w.sb, ", ")
            write_expr(w, arg)
        }
        strings.write_string(w.sb, ");\n")

    case ir.Stmt_Cooperative_Store:
        write_indent(w, w.indent)
        strings.write_string(w.sb, kind.row_major ? "coopStoreT(" : "coopStore(")
        write_expr(w, kind.target)
        strings.write_string(w.sb, ", ")
        write_pointer_value(w, kind.pointer)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.stride)
        strings.write_string(w.sb, ");\n")

    case ir.Stmt_Ray_Query:
        write_indent(w, w.indent)
        switch kind.kind {
        case .Initialize:
            strings.write_string(w.sb, "rayQueryInitialize(")
            write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ", ")
            if acc, has := kind.acceleration_structure.?; has {
                write_expr(w, acc)
            }
            strings.write_string(w.sb, ", ")
            if desc, has := kind.descriptor.?; has {
                write_expr(w, desc)
            }
            strings.write_string(w.sb, ");\n")
        case .Proceed:
            if result_handle, has_result := kind.result.?; has_result {
                name := writer_new_temp(w, "_rq")
                w.ray_query_result[result_handle] = name
                fmt.sbprintf(w.sb, "let %s = ", name)
            }
            strings.write_string(w.sb, "rayQueryProceed(")
            write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ");\n")
        case .Generate_Intersection:
            strings.write_string(w.sb, "rayQueryGenerateIntersection(")
            write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ", ")
            if hit_t, has := kind.hit_t.?; has {
                write_expr(w, hit_t)
            }
            strings.write_string(w.sb, ");\n")
        case .Confirm_Intersection:
            strings.write_string(w.sb, "rayQueryConfirmIntersection(")
            write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ");\n")
        case .Terminate:
            strings.write_string(w.sb, "rayQueryTerminate(")
            write_pointer_value(w, kind.query)
            strings.write_string(w.sb, ");\n")
        }

    case ir.Stmt_Trace_Ray:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "traceRay(")
        write_expr(w, kind.acceleration_structure)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.descriptor)
        strings.write_string(w.sb, ", ")
        write_pointer_value(w, kind.payload)
        strings.write_string(w.sb, ");\n")

    case ir.Stmt_Hit_Object:
        write_indent(w, w.indent)
        switch kind.kind {
        case .Trace_Ray:
            strings.write_string(w.sb, "hitObjectTraceRay(")
            write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ", ")
            if acc, has := kind.acceleration_structure.?; has {
                write_expr(w, acc)
            }
            strings.write_string(w.sb, ", ")
            if desc, has := kind.descriptor.?; has {
                write_expr(w, desc)
            }
            strings.write_string(w.sb, ", ")
            if payload, has := kind.payload.?; has {
                write_pointer_value(w, payload)
            }
            strings.write_string(w.sb, ");\n")
        case .Record_Miss:
            strings.write_string(w.sb, "hitObjectRecordMiss(")
            write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ", ")
            if desc, has := kind.descriptor.?; has {
                write_expr(w, desc)
            }
            strings.write_string(w.sb, ");\n")
        case .Record_From_Query:
            strings.write_string(w.sb, "hitObjectRecordFromQuery(")
            write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ", ")
            if query, has := kind.query.?; has {
                write_pointer_value(w, query)
            }
            strings.write_string(w.sb, ");\n")
        case .Record_Empty:
            strings.write_string(w.sb, "hitObjectRecordEmpty(")
            write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ");\n")
        case .Execute_Shader:
            strings.write_string(w.sb, "hitObjectExecuteShader(")
            write_pointer_value(w, kind.hit_object)
            strings.write_string(w.sb, ", ")
            if payload, has := kind.payload.?; has {
                write_pointer_value(w, payload)
            }
            strings.write_string(w.sb, ");\n")
        case .Reorder:
            strings.write_string(w.sb, "reorderThread(")
            write_pointer_value(w, kind.hit_object)
            if hint, has := kind.hint.?; has {
                strings.write_string(w.sb, ", ")
                write_expr(w, hint)
                if bits, has_bits := kind.bits.?; has_bits {
                    strings.write_string(w.sb, ", ")
                    write_expr(w, bits)
                }
            }
            strings.write_string(w.sb, ");\n")
        }

    case ir.Stmt_Reorder_Thread:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "reorderThread(")
        write_expr(w, kind.hint)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.bits)
        strings.write_string(w.sb, ");\n")

    case ir.Stmt_Barrier:
        write_indent(w, w.indent)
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

    case ir.Stmt_Atomic:
        write_indent(w, w.indent)
        fn_name := ir.atomic_fun_name(kind.fun)
        if result_handle, has_result := kind.result.?; has_result {
            name := writer_new_temp(w, "_tmp")
            w.atomic_result[result_handle] = name
            fmt.sbprintf(w.sb, "let %s = ", name)
        }
        strings.write_string(w.sb, fn_name)
        strings.write_byte(w.sb, '(')
        write_pointer_value(w, kind.pointer)
        if compare, has_compare := kind.compare.?; has_compare {
            strings.write_string(w.sb, ", ")
            write_expr(w, compare)
        }
        if value, has_value := kind.value.?; has_value {
            strings.write_string(w.sb, ", ")
            write_expr(w, value)
        }
        strings.write_string(w.sb, ");\n")

    case ir.Stmt_Break:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "break;\n")
    case ir.Stmt_Continue:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "continue;\n")
    case ir.Stmt_Discard:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "discard;\n")
    case ir.Stmt_Eval:
        write_indent(w, w.indent)
        strings.write_string(w.sb, "_ = ")
        write_expr(w, kind.expr)
        strings.write_string(w.sb, ";\n")
    }
}

// -----------------------------------------------------------------------------
// Expressions
// -----------------------------------------------------------------------------

@(private = "file")
is_location_expr :: proc(w: ^Writer, handle: ir.Expr_Handle) -> bool {
    e := &w.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case ir.Expr_Local_Variable:
        return true
    case ir.Expr_Global_Reference:
        g := w.m.globals[int(kind.global)]
        return g.address_space != .Handle
    case ir.Expr_Access, ir.Expr_Access_Index:
        return true
    }
    return false
}

// Writes an addressable lvalue expression given a pointer expression.
@(private = "file")
write_lvalue :: proc(w: ^Writer, handle: ir.Expr_Handle) {
    e := &w.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case ir.Expr_Global_Reference:
        g := w.m.globals[int(kind.global)]
        strings.write_string(w.sb, g.name)
        return
    case ir.Expr_Local_Variable:
        strings.write_string(w.sb, w.local_names[kind.local])
        return
    case ir.Expr_Function_Argument:
        arg := w.cur_fn.arguments[int(kind.index)]
        strings.write_string(w.sb, arg.name)
        return
    case ir.Expr_Access:
        write_pointer_target(w, kind.base)
        strings.write_byte(w.sb, '.')
        write_struct_member_name(w, kind.base, kind.index)
        return
    case ir.Expr_Access_Index:
        write_pointer_target(w, kind.base)
        strings.write_byte(w.sb, '[')
        write_expr(w, kind.index)
        strings.write_byte(w.sb, ']')
        return
    }
    // Arbitrary pointer value: dereference it.
    strings.write_string(w.sb, "(*")
    write_expr(w, handle)
    strings.write_byte(w.sb, ')')
}

// Writes a pointer expression usable as an assignment target / load address.
@(private = "file")
write_pointer_target :: proc(w: ^Writer, handle: ir.Expr_Handle) {
    if is_location_expr(w, handle) {
        write_lvalue(w, handle)
        return
    }
    strings.write_string(w.sb, "(*")
    write_expr(w, handle)
    strings.write_byte(w.sb, ')')
}

// Writes a pointer expression as a value (for example an argument to
// arrayLength, atomic builtins or workgroupUniformLoad).
@(private = "file")
write_pointer_value :: proc(w: ^Writer, handle: ir.Expr_Handle) {
    if is_location_expr(w, handle) {
        strings.write_byte(w.sb, '&')
        write_lvalue(w, handle)
        return
    }
    write_expr(w, handle)
}

@(private = "file")
write_struct_member_name :: proc(w: ^Writer, base_handle: ir.Expr_Handle, index: u32) {
    base := &w.m.expressions[int(base_handle)]
    struct_ty := base.ty
    if ptr_info, is_ptr := type_pointer_for_writer(w, base.ty); is_ptr {
        struct_ty = ptr_info
    }
    t := ir.type_get(w.m, struct_ty)
    if st, is_struct := t.inner.(ir.Struct_Type); is_struct && int(index) < len(st.members) {
        strings.write_string(w.sb, st.members[int(index)].name)
        return
    }
    fmt.sbprintf(w.sb, "field%d", index)
}

@(private = "file")
type_pointer_for_writer :: proc(
    w: ^Writer,
    ty: ir.Type_Handle,
) -> (
    base: ir.Type_Handle,
    is_ptr: bool,
) {
    t := ir.type_get(w.m, ty)
    if p, ok := t.inner.(ir.Pointer_Type); ok {
        return p.base, true
    }
    return ty, false
}

@(private = "file")
write_type_prefix :: proc(w: ^Writer, ty: ir.Type_Handle) {
    write_type(w, ty)
    strings.write_byte(w.sb, '(')
}

@(private = "file")
write_value_access_base :: proc(w: ^Writer, base_handle: ir.Expr_Handle) {
    base := &w.m.expressions[int(base_handle)]
    if load, is_load := base.kind.(ir.Expr_Load);
       is_load && is_location_expr(w, load.pointer) && w.pre != nil {
        // Hoist the loaded value into a let binding so that the rewritten
        // source accesses it as a value rather than through an addressable
        // pointer chain.
        temp := writer_new_temp(w, "_val")
        write_indent_to(w.pre, w.indent)
        fmt.sbprintf(w.pre, "let %s = ", temp)
        target := w.sb
        w.sb = w.pre
        write_expr(w, base_handle)
        w.sb = target
        strings.write_string(w.pre, ";\n")
        strings.write_string(w.sb, temp)
        return
    }
    write_expr(w, base_handle)
}

@(private = "file")
write_expr :: proc(w: ^Writer, handle: ir.Expr_Handle) {
    e := &w.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case ir.Expr_Literal:
        kind_kind, _ := scalar_kind_of_type(w, e.ty)
        write_scalar_literal(w, kind_kind, kind.value)
    case ir.Expr_Zero_Value:
        write_zero_value(w, e.ty)
    case ir.Expr_Compose:
        write_type_prefix(w, e.ty)
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(w.sb, ", ")
            }
            write_expr(w, comp)
        }
        strings.write_byte(w.sb, ')')
    case ir.Expr_Constant:
        c := w.m.constants[int(kind.constant)]
        if len(c.name) > 0 {
            strings.write_string(w.sb, c.name)
        } else {
            write_const_value(w, c.ty, c.value)
        }
    case ir.Expr_Override:
        o := w.m.overrides[int(kind.handle)]
        strings.write_string(w.sb, o.name)
    case ir.Expr_Global_Reference:
        g := w.m.globals[int(kind.global)]
        if g.address_space == .Handle {
            strings.write_string(w.sb, g.name)
        } else {
            strings.write_byte(w.sb, '&')
            strings.write_string(w.sb, g.name)
        }
    case ir.Expr_Local_Variable:
        strings.write_byte(w.sb, '&')
        strings.write_string(w.sb, w.local_names[kind.local])
    case ir.Expr_Function_Argument:
        if w.has_cur_fn {
            arg := w.cur_fn.arguments[int(kind.index)]
            strings.write_string(w.sb, arg.name)
        } else {
            strings.write_string(w.sb, "_arg")
        }
    case ir.Expr_Load:
        write_pointer_target(w, kind.pointer)
    case ir.Expr_Access:
        strings.write_byte(w.sb, '&')
        write_lvalue(w, handle)
    case ir.Expr_Access_Index:
        strings.write_byte(w.sb, '&')
        write_lvalue(w, handle)
    case ir.Expr_Access_Value:
        write_value_access_base(w, kind.base)
        strings.write_byte(w.sb, '.')
        base := &w.m.expressions[int(kind.base)]
        t := ir.type_get(w.m, base.ty)
        if st, is_struct := t.inner.(ir.Struct_Type);
           is_struct && int(kind.index) < len(st.members) {
            strings.write_string(w.sb, st.members[int(kind.index)].name)
        } else {
            fmt.sbprintf(w.sb, "field%d", kind.index)
        }
    case ir.Expr_Access_Index_Value:
        write_value_access_base(w, kind.base)
        strings.write_byte(w.sb, '[')
        write_expr(w, kind.index)
        strings.write_byte(w.sb, ']')
    case ir.Expr_Swizzle:
        write_expr(w, kind.base)
        strings.write_byte(w.sb, '.')
        for i in 0 ..< int(kind.size) {
            c := kind.components[i]
            strings.write_byte(w.sb, c == 0 ? 'x' : c == 1 ? 'y' : c == 2 ? 'z' : 'w')
        }
    case ir.Expr_Splat:
        write_type_prefix(w, e.ty)
        write_expr(w, kind.value)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Unary:
        strings.write_byte(w.sb, '(')
        switch kind.op {
        case .Negate:
            strings.write_byte(w.sb, '-')
        case .Logical_Not:
            strings.write_byte(w.sb, '!')
        case .Bitwise_Not:
            strings.write_byte(w.sb, '~')
        }
        write_expr(w, kind.operand)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Binary:
        strings.write_byte(w.sb, '(')
        write_expr(w, kind.left)
        strings.write_byte(w.sb, ' ')
        strings.write_string(w.sb, binary_op_text(kind.op))
        strings.write_byte(w.sb, ' ')
        write_expr(w, kind.right)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Select:
        strings.write_string(w.sb, "select(")
        write_expr(w, kind.reject)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.accept)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.condition)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Call_Result:
        if name, ok := w.call_result[handle]; ok {
            strings.write_string(w.sb, name)
        } else {
            strings.write_string(w.sb, "_call_result")
        }
    case ir.Expr_Math:
        write_math_expr(w, kind)
    case ir.Expr_Relational:
        strings.write_string(w.sb, kind.fun == .All ? "all(" : "any(")
        write_expr(w, kind.argument)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Derivative:
        switch kind.axis {
        case .X:
            strings.write_string(
                w.sb,
                kind.control == .Coarse ? "dpdxCoarse(" : kind.control == .Fine ? "dpdxFine(" : "dpdx(",
            )
        case .Y:
            strings.write_string(
                w.sb,
                kind.control == .Coarse ? "dpdyCoarse(" : kind.control == .Fine ? "dpdyFine(" : "dpdy(",
            )
        case .Width:
            strings.write_string(
                w.sb,
                kind.control == .Coarse ? "fwidthCoarse(" : kind.control == .Fine ? "fwidthFine(" : "fwidth(",
            )
        }
        write_expr(w, kind.expr)
        strings.write_byte(w.sb, ')')
    case ir.Expr_As:
        write_type_prefix(w, e.ty)
        write_expr(w, kind.expr)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Bitcast:
        strings.write_string(w.sb, "bitcast<")
        write_type(w, e.ty)
        strings.write_string(w.sb, ">(")
        write_expr(w, kind.expr)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Array_Length:
        strings.write_string(w.sb, "arrayLength(")
        write_pointer_value(w, kind.array)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Image_Sample:
        write_image_sample(w, kind, e.ty)
    case ir.Expr_Image_Load:
        write_image_load(w, kind)
    case ir.Expr_Image_Query:
        write_image_query(w, kind)
    case ir.Expr_Image_Gather:
        write_image_gather(w, kind)
    case ir.Expr_Atomic_Result:
        if name, ok := w.atomic_result[handle]; ok {
            strings.write_string(w.sb, name)
        } else {
            strings.write_string(w.sb, "_atomic_result")
        }
    case ir.Expr_Workgroup_Uniform_Load:
        strings.write_string(w.sb, "workgroupUniformLoad(")
        write_pointer_value(w, kind.pointer)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Subgroup_Collective:
        strings.write_string(w.sb, ir.subgroup_collective_name(kind.op, kind.collective_op))
        strings.write_byte(w.sb, '(')
        write_expr(w, kind.argument)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Subgroup_Ballot:
        strings.write_string(w.sb, "subgroupBallot(")
        if predicate, has := kind.predicate.?; has {
            write_expr(w, predicate)
        }
        strings.write_byte(w.sb, ')')
    case ir.Expr_Subgroup_Elect:
        strings.write_string(w.sb, "subgroupElect()")
    case ir.Expr_Subgroup_Gather:
        strings.write_string(w.sb, ir.subgroup_gather_name(kind.mode))
        strings.write_byte(w.sb, '(')
        write_expr(w, kind.argument)
        if index, has := kind.index.?; has {
            strings.write_string(w.sb, ", ")
            write_expr(w, index)
        }
        strings.write_byte(w.sb, ')')
    case ir.Expr_Cooperative_Load:
        strings.write_string(w.sb, kind.row_major ? "coopLoadT<" : "coopLoad<")
        write_type(w, e.ty)
        strings.write_string(w.sb, ">(")
        write_pointer_value(w, kind.pointer)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.stride)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Cooperative_Multiply_Add:
        strings.write_string(w.sb, "coopMultiplyAdd(")
        write_expr(w, kind.a)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.b)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.c)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Ray_Query_Result:
        if name, ok := w.ray_query_result[handle]; ok {
            strings.write_string(w.sb, name)
        } else {
            strings.write_string(w.sb, "_ray_query_result")
        }
    case ir.Expr_Ray_Query_Get_Intersection:
        strings.write_string(
            w.sb,
            kind.committed ? "rayQueryGetCommittedIntersection(" : "rayQueryGetCandidateIntersection(",
        )
        write_pointer_value(w, kind.query)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Hit_Object_Query:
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
        write_pointer_value(w, kind.hit_object)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Buffer_View:
        strings.write_string(w.sb, "bufferView<")
        if ptr_base, has_ptr := type_pointer_for_writer(w, e.ty); has_ptr {
            write_type(w, ptr_base)
        }
        strings.write_string(w.sb, ">(")
        write_pointer_value(w, kind.buffer)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.offset)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Buffer_Array_View:
        strings.write_string(w.sb, "bufferArrayView<")
        if ptr_base, has_ptr := type_pointer_for_writer(w, e.ty); has_ptr {
            write_type(w, ptr_base)
        }
        strings.write_string(w.sb, ">(")
        write_pointer_value(w, kind.buffer)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.offset)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.size)
        strings.write_byte(w.sb, ')')
    case ir.Expr_Buffer_Length:
        strings.write_string(w.sb, "bufferLength(")
        write_pointer_value(w, kind.buffer)
        strings.write_byte(w.sb, ')')
    }
}

@(private = "file")
binary_op_text :: proc(op: ir.Binary_Op) -> string {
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

@(private = "file")
write_math_expr :: proc(w: ^Writer, kind: ir.Expr_Math) {
    strings.write_string(w.sb, ir.math_fun_name(kind.fun))
    strings.write_byte(w.sb, '(')
    for arg, i in kind.args {
        if i > 0 {
            strings.write_string(w.sb, ", ")
        }
        write_expr(w, arg)
    }
    strings.write_byte(w.sb, ')')
}

@(private = "file")
write_image_sample :: proc(w: ^Writer, kind: ir.Expr_Image_Sample, result_ty: ir.Type_Handle) {
    _ = result_ty
    image_expr := &w.m.expressions[int(kind.image)]
    image_tag, has_image := ir.type_get(w.m, image_expr.ty).inner.(ir.Image_Type)
    _ = has_image

    depth_ref, is_compare := kind.depth_ref.?
    name: string
    if is_compare {
        if _, is_zero := kind.level.(ir.Sample_Zero); is_zero {
            name = "textureSampleCompareLevel"
        } else {
            name = "textureSampleCompare"
        }
    } else {
        switch level in kind.level {
        case ir.Sample_Auto:
            name = "textureSample"
        case ir.Sample_Exact:
            name = "textureSampleLevel"
        case ir.Sample_Bias:
            name = "textureSampleBias"
        case ir.Sample_Gradient:
            name = "textureSampleGrad"
        case ir.Sample_Base_Clamp:
            name = "textureSampleBaseClampToEdge"
        case ir.Sample_Zero, ir.Sample_One:
            name = "textureSampleLevel"
        }
    }

    strings.write_string(w.sb, name)
    strings.write_byte(w.sb, '(')
    write_expr(w, kind.image)
    strings.write_string(w.sb, ", ")
    write_expr(w, kind.sampler)
    strings.write_string(w.sb, ", ")
    write_expr(w, kind.coordinate)
    if array_index, has_ai := kind.array_index.?; has_ai {
        strings.write_string(w.sb, ", ")
        write_expr(w, array_index)
    }
    if is_compare {
        strings.write_string(w.sb, ", ")
        write_expr(w, depth_ref)
    } else {
        switch level in kind.level {
        case ir.Sample_Auto:
        // no extra argument
        case ir.Sample_Exact:
            strings.write_string(w.sb, ", ")
            write_expr(w, level.expr)
        case ir.Sample_Bias:
            strings.write_string(w.sb, ", ")
            write_expr(w, level.expr)
        case ir.Sample_Gradient:
            strings.write_string(w.sb, ", ")
            write_expr(w, level.dx)
            strings.write_string(w.sb, ", ")
            write_expr(w, level.dy)
        case ir.Sample_Base_Clamp:
        // no extra argument
        case ir.Sample_Zero:
            strings.write_string(w.sb, image_tag.class == .Depth ? ", 0i" : ", 0.0")
        case ir.Sample_One:
            strings.write_string(w.sb, image_tag.class == .Depth ? ", 1i" : ", 1.0")
        }
    }
    if offset, has_offset := kind.offset.?; has_offset {
        strings.write_string(w.sb, ", ")
        write_expr(w, offset)
    }
    strings.write_byte(w.sb, ')')
}

@(private = "file")
write_image_load :: proc(w: ^Writer, kind: ir.Expr_Image_Load) {
    strings.write_string(w.sb, "textureLoad(")
    write_expr(w, kind.image)
    strings.write_string(w.sb, ", ")
    write_expr(w, kind.coordinate)
    if array_index, has_ai := kind.array_index.?; has_ai {
        strings.write_string(w.sb, ", ")
        write_expr(w, array_index)
    }
    if sample_index, has_sample := kind.sample_index.?; has_sample {
        strings.write_string(w.sb, ", ")
        write_expr(w, sample_index)
    } else if level, has_level := kind.level.?; has_level {
        strings.write_string(w.sb, ", ")
        write_expr(w, level)
    }
    strings.write_byte(w.sb, ')')
}

@(private = "file")
write_image_query :: proc(w: ^Writer, kind: ir.Expr_Image_Query) {
    switch kind.kind {
    case .Size:
        strings.write_string(w.sb, "textureDimensions(")
        write_expr(w, kind.image)
        if level, has_level := kind.level.?; has_level {
            strings.write_string(w.sb, ", ")
            write_expr(w, level)
        }
        strings.write_byte(w.sb, ')')
    case .Layers:
        strings.write_string(w.sb, "textureNumLayers(")
        write_expr(w, kind.image)
        strings.write_byte(w.sb, ')')
    case .Levels:
        strings.write_string(w.sb, "textureNumLevels(")
        write_expr(w, kind.image)
        strings.write_byte(w.sb, ')')
    case .Samples:
        strings.write_string(w.sb, "textureNumSamples(")
        write_expr(w, kind.image)
        strings.write_byte(w.sb, ')')
    }
}

@(private = "file")
write_image_gather :: proc(w: ^Writer, kind: ir.Expr_Image_Gather) {
    if depth_ref, is_compare := kind.depth_ref.?; is_compare {
        strings.write_string(w.sb, "textureGatherCompare(")
        write_expr(w, kind.image)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.sampler)
        strings.write_string(w.sb, ", ")
        write_expr(w, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(w.sb, ", ")
            write_expr(w, array_index)
        }
        strings.write_string(w.sb, ", ")
        write_expr(w, depth_ref)
        if offset, has_offset := kind.offset.?; has_offset {
            strings.write_string(w.sb, ", ")
            write_expr(w, offset)
        }
        strings.write_byte(w.sb, ')')
        return
    }
    // Depth textures gathered without comparison use the argument order
    // textureGather(t, s, coords, ...) without a component argument.
    is_depth_gather := false
    if image_expr := &w.m.expressions[int(kind.image)]; true {
        if image, ok := ir.type_get(w.m, image_expr.ty).inner.(ir.Image_Type);
           ok && image.class == .Depth {
            is_depth_gather = true
        }
    }
    strings.write_string(w.sb, "textureGather(")
    if !is_depth_gather {
        fmt.sbprintf(w.sb, "%d, ", kind.component)
    }
    write_expr(w, kind.image)
    strings.write_string(w.sb, ", ")
    write_expr(w, kind.sampler)
    strings.write_string(w.sb, ", ")
    write_expr(w, kind.coordinate)
    if array_index, has_ai := kind.array_index.?; has_ai {
        strings.write_string(w.sb, ", ")
        write_expr(w, array_index)
    }
    if offset, has_offset := kind.offset.?; has_offset {
        strings.write_string(w.sb, ", ")
        write_expr(w, offset)
    }
    strings.write_byte(w.sb, ')')
}
