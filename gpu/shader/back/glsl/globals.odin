package glslgen

import "core:fmt"
import "core:strings"

import d "../../diag"
import ir "../../ir"

round_up_glsl :: proc(n, alignment: u32) -> u32 {
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

Uniform_Type_Info :: struct {
    size:         u32,
    align:        u32,
    tight_matrix: bool,
}

std140_type_info :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    allow_tight: bool,
    nested: bool,
    span: d.Span,
) -> (
    info: Uniform_Type_Info,
    ok: bool,
) {
    if int(ty) >= len(e.m.types) {
        emit_error(e, span, "invalid type handle in uniform buffer")
        return {}, false
    }
    t := ir.type_get(e.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        if inner.kind == .Bool || !scalar_kind_supported_glsl(inner.kind) {
            emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 uniform buffers do not support scalar type '%s'",
                scalar_kind_name_text(inner.kind),
            )
            return {}, false
        }
        return Uniform_Type_Info{size = 4, align = 4}, true
    case ir.Vector_Type:
        if inner.scalar == .Bool || !scalar_kind_supported_glsl(inner.scalar) {
            emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 uniform buffers do not support vector element type '%s'",
                scalar_kind_name_text(inner.scalar),
            )
            return {}, false
        }
        align: u32 = inner.size == 2 ? 8 : 16
        size: u32 = u32(inner.size) * 4
        return Uniform_Type_Info{size = size, align = align}, true
    case ir.Matrix_Type:
        if inner.scalar != .F32 {
            emit_unsupported(e, span, "GLSL ES 3.00 uniform buffers only support f32 matrices")
            return {}, false
        }
        if inner.rows == 2 {
            if !allow_tight || nested {
                emit_unsupported(
                    e,
                    span,
                    "GLSL ES 3.00 uniform layout does not support matCx2 matrices in nested/array positions (std140 matrix stride mismatch)",
                )
                return {}, false
            }
            return Uniform_Type_Info {
                    size         = u32(inner.columns) * 8,
                    align        = 8,
                    tight_matrix = true,
                }, true
        }
        return Uniform_Type_Info{size = u32(inner.columns) * 16, align = 16}, true
    case ir.Array_Type:
        // Arrays are always validated as nested std140 values.
        if _, base_is_array := ir.type_get(e.m, inner.base).inner.(ir.Array_Type); base_is_array {
            emit_unsupported(e, span, "GLSL ES 3.00 does not support arrays of arrays")
            return {}, false
        }
        count, count_ok := array_count(e.m, ty)
        if !count_ok || count == 0 {
            emit_unsupported(e, span, "GLSL ES 3.00 cannot resolve array size in uniform buffer")
            return {}, false
        }
        base_info, base_ok := std140_type_info(e, inner.base, false, true, t.span)
        if !base_ok {
            return {}, false
        }
        if base_info.tight_matrix {
            emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 uniform layout does not support arrays of matCx2 matrices",
            )
            return {}, false
        }
        expected_stride := round_up_glsl(base_info.size, 16)
        if inner.stride != 0 && inner.stride != expected_stride {
            emit_unsupported(
                e,
                span,
                "GLSL ES uniform layout mismatch: array stride is %d bytes, but std140 requires %d bytes; packed standard-layout array strides are not representable",
                inner.stride,
                expected_stride,
            )
            return {}, false
        }
        if expected_stride % 16 != 0 {
            emit_unsupported(
                e,
                span,
                "GLSL ES uniform array stride must be a multiple of 16 bytes",
            )
            return {}, false
        }
        return Uniform_Type_Info {
                size  = count * expected_stride,
                align = 16,
            }, true
    case ir.Struct_Type:
        if allow_tight {
            // A struct used at the root of a block is handled by the block
            // layout function, which can pad and decompose direct members.
            emit_error(e, span, "internal error: invalid root struct uniform query")
            return {}, false
        }
        return validate_nested_uniform_struct(e, ty, span)
    }
    emit_unsupported(e, span, "unsupported type in GLSL ES 3.00 uniform buffer")
    return {}, false
}

validate_nested_uniform_struct :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    span: d.Span,
) -> (
    info: Uniform_Type_Info,
    ok: bool,
) {
    t := ir.type_get(e.m, ty)
    st, is_struct := t.inner.(ir.Struct_Type)
    if !is_struct {
        emit_error(e, span, "internal error: expected struct type")
        return {}, false
    }
    cursor: u32 = 0
    for member in st.members {
        mi, member_ok := std140_type_info(e, member.ty, false, true, member.span)
        if !member_ok {
            return {}, false
        }
        if mi.tight_matrix {
            emit_unsupported(
                e,
                member.span,
                "GLSL ES 3.00 uniform layout does not support matCx2 members of nested structures",
            )
            return {}, false
        }
        aligned := round_up_glsl(cursor, mi.align)
        if member.offset != aligned {
            emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout of struct '%s' cannot preserve WGSL member '%s' offset %d (std140 places it at %d)",
                st.name,
                member.name,
                member.offset,
                aligned,
            )
            return {}, false
        }
        cursor = member.offset + mi.size
    }
    natural_size := round_up_glsl(cursor, 16)
    struct_size := round_up_glsl(st.size, 16)
    if natural_size != struct_size {
        emit_unsupported(
            e,
            span,
            "GLSL ES uniform layout of struct '%s' does not match std140 size (%d vs %d)",
            st.name,
            natural_size,
            struct_size,
        )
        return {}, false
    }
    return Uniform_Type_Info{size = natural_size, align = 16}, true
}

validate_top_uniform_struct :: proc(e: ^Emitter, ty: ir.Type_Handle, span: d.Span) -> bool {
    t := ir.type_get(e.m, ty)
    st, is_struct := t.inner.(ir.Struct_Type)
    if !is_struct {
        emit_error(e, span, "internal error: expected root uniform struct")
        return false
    }
    cursor: u32 = 0
    for member in st.members {
        mi: Uniform_Type_Info
        ok: bool
        if _, tight := type_is_tight_matrix(e.m, member.ty); tight {
            mat := ir.type_get(e.m, member.ty).inner.(ir.Matrix_Type)
            mi = Uniform_Type_Info {
                size         = u32(mat.columns) * 8,
                align        = 8,
                tight_matrix = true,
            }
            ok = true
        } else {
            mi, ok = std140_type_info(e, member.ty, false, true, member.span)
        }
        if !ok {
            return false
        }
        aligned := round_up_glsl(cursor, mi.align)
        if member.offset % mi.align != 0 || member.offset < aligned {
            emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout cannot place member '%s' at WGSL offset %d (std140 requires at least %d and alignment %d)",
                member.name,
                member.offset,
                aligned,
                mi.align,
            )
            return false
        }
        if (member.offset - cursor) % 4 != 0 {
            emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout cannot represent the padding before member '%s'",
                member.name,
            )
            return false
        }
        cursor = member.offset + mi.size
    }
    end := round_up_glsl(st.size, 16)
    if cursor > end {
        emit_unsupported(
            e,
            span,
            "GLSL ES uniform layout of struct '%s' exceeds the WGSL structure size",
            st.name,
        )
        return false
    }
    return true
}

prepare_uniform_buffers :: proc(e: ^Emitter) -> bool {
    for i in 0 ..< len(e.m.globals) {
        gh := ir.Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Uniform {
            continue
        }
        rb, rb_ok := binding_for_global(g^)
        if !rb_ok {
            emit_error(e, g.span, "uniform buffer '%s' has no binding", g.name)
            return false
        }

        info := Ubo_Info {
            global = gh,
        }
        block_name := fmt.aprintf(
            "oda_ubo_%d_%d",
            rb.group,
            rb.binding,
            allocator = context.temp_allocator,
        )
        info.block_name = block_name

        #partial switch inner in ir.type_get(e.m, g.ty).inner {
        case ir.Struct_Type:
            info.is_struct = true
            info.has_instance = true
            info.instance_name = ensure_global_name(e, gh)
            if !validate_top_uniform_struct(e, g.ty, g.span) {
                return false
            }
        case ir.Matrix_Type:
            if inner.rows == 2 {
                info.is_tight_matrix = true
                info.has_instance = false
            } else {
                info.instance_name = ensure_global_name(e, gh)
                if _, ok := std140_type_info(e, g.ty, false, true, g.span); !ok {
                    return false
                }
            }
        case:
            info.instance_name = ensure_global_name(e, gh)
            if _, ok := std140_type_info(e, g.ty, false, true, g.span); !ok {
                return false
            }
        }

        info.has_instance = info.has_instance && !info.is_tight_matrix && info.is_struct
        e.ubo_by_global[gh] = len(e.ubos)
        append(&e.ubos, info)
    }

    // Sort UBOs by (group, binding) for deterministic output and sidecars.
    for i in 1 ..< len(e.ubos) {
        key := e.ubos[i]
        key_g := e.m.globals[int(key.global)]
        key_binding := key_g.binding.? or_else ir.Resource_Binding{}
        j := i
        for j > 0 {
            prev := e.ubos[j - 1]
            prev_g := e.m.globals[int(prev.global)]
            prev_binding := prev_g.binding.? or_else ir.Resource_Binding{}
            if prev_binding.group < key_binding.group ||
               (prev_binding.group == key_binding.group &&
                       prev_binding.binding <= key_binding.binding) {
                break
            }
            e.ubos[j] = prev
            j -= 1
        }
        e.ubos[j] = key
    }
    for ubo, i in e.ubos {
        e.ubo_by_global[ubo.global] = i
    }
    return true
}

write_padding_fields :: proc(sb: ^strings.Builder, start_offset, end_offset: u32) -> bool {
    if end_offset < start_offset || (end_offset - start_offset) % 4 != 0 {
        return false
    }
    offset := start_offset
    for offset < end_offset {
        fmt.sbprintf(sb, "    uint oda_pad_%d;\n", offset)
        offset += 4
    }
    return true
}

write_uniform_block_contents :: proc(e: ^Emitter, sb: ^strings.Builder, ubo: ^Ubo_Info) -> bool {
    g := &e.m.globals[int(ubo.global)]
    if !ubo.is_struct && !ubo.is_tight_matrix {
        if !write_type_decl(e, sb, g.ty, ubo.instance_name) {
            return false
        }
        strings.write_string(sb, ";\n")
        return true
    }
    if ubo.is_tight_matrix {
        mat := ir.type_get(e.m, g.ty).inner.(ir.Matrix_Type)
        for c in 0 ..< int(mat.columns) {
            fmt.sbprintf(sb, "    vec2 oda_col_0_%d;\n", c)
        }
        return true
    }

    st := ir.type_get(e.m, g.ty).inner.(ir.Struct_Type)
    cursor: u32 = 0
    for member, idx in st.members {
        mi: Uniform_Type_Info
        ok: bool
        if _, tight := type_is_tight_matrix(e.m, member.ty); tight {
            mat := ir.type_get(e.m, member.ty).inner.(ir.Matrix_Type)
            mi = Uniform_Type_Info {
                size         = u32(mat.columns) * 8,
                align        = 8,
                tight_matrix = true,
            }
            ok = true
            if member.offset % mi.align != 0 || member.offset < round_up_glsl(cursor, mi.align) {
                emit_unsupported(
                    e,
                    member.span,
                    "GLSL ES uniform layout cannot place member '%s' at offset %d",
                    member.name,
                    member.offset,
                )
                return false
            }
            if !write_padding_fields(sb, cursor, member.offset) {
                emit_unsupported(
                    e,
                    member.span,
                    "GLSL ES uniform layout cannot represent padding before member '%s'",
                    member.name,
                )
                return false
            }
            cursor = member.offset
            for c in 0 ..< int(mat.columns) {
                fmt.sbprintf(sb, "    vec2 oda_col_%d_%d;\n", idx, c)
                cursor += 8
            }
            continue
        }
        mi, ok = std140_type_info(e, member.ty, false, true, member.span)
        if !ok {
            return false
        }
        if member.offset % mi.align != 0 || member.offset < round_up_glsl(cursor, mi.align) {
            emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout cannot place member '%s' at offset %d",
                member.name,
                member.offset,
            )
            return false
        }
        if !write_padding_fields(sb, cursor, member.offset) {
            emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout cannot represent padding before member '%s'",
                member.name,
            )
            return false
        }
        cursor = member.offset
        strings.write_string(sb, "    ")
        field_name := struct_field_name(e, g.ty, idx)
        if !write_type_decl(e, sb, member.ty, field_name) {
            return false
        }
        strings.write_string(sb, ";\n")
        cursor += mi.size
    }
    end := round_up_glsl(st.size, 16)
    if cursor < end {
        if !write_padding_fields(sb, cursor, end) {
            emit_unsupported(e, g.span, "GLSL ES uniform layout cannot pad trailing block bytes")
            return false
        }
    }
    return true
}

emit_uniform_blocks :: proc(e: ^Emitter) {
    sb := e.sb
    for &ubo in e.ubos {
        if e.failed {
            return
        }
        fmt.sbprintf(sb, "layout(std140) uniform %s {{\n", ubo.block_name)
        if !write_uniform_block_contents(e, sb, &ubo) {
            return
        }
        if ubo.has_instance {
            fmt.sbprintf(sb, "} %s;\n\n", ubo.instance_name)
        } else {
            strings.write_string(sb, "};\n\n")
        }
    }
}

emit_sampler_uniforms :: proc(e: ^Emitter) {
    sb := e.sb
    for su in e.sampler_uniforms {
        fmt.sbprintf(sb, "uniform highp %s %s;\n", su.glsl_type, su.name)
    }
    if len(e.sampler_uniforms) > 0 {
        strings.write_byte(sb, '\n')
    }
}

emit_named_constants :: proc(e: ^Emitter) {
    sb := e.sb
    for c, i in e.m.constants {
        ch := ir.Const_Handle(i)
        if !e.used_constants[ch] {
            continue
        }
        name := e.constant_names[ch]
        strings.write_string(sb, "const ")
        if !write_type_decl(e, sb, c.ty, name) {
            return
        }
        strings.write_string(sb, " = ")
        if !write_const_value(e, sb, c.ty, c.value) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    if len(e.used_constants) > 0 {
        strings.write_byte(sb, '\n')
    }
}

emit_override_constants :: proc(e: ^Emitter) {
    sb := e.sb
    for o, i in e.m.overrides {
        oh := ir.Override_Handle(i)
        if !e.used_overrides[oh] || e.failed {
            continue
        }
        name := e.override_names[oh]
        strings.write_string(sb, "const ")
        if !write_type_decl(e, sb, o.ty, name) {
            return
        }
        strings.write_string(sb, " = ")
        if init_const, has := o.init_const.?; has {
            if !write_const_value(e, sb, o.ty, init_const) {
                return
            }
        } else if init_expr, has_expr := o.init_expr.?; has_expr {
            shape, shape_ok := get_type_shape(e.m, o.ty)
            if shape_ok && shape.kind == .Scalar {
                if value, eval_ok := eval_const_scalar_expr(e.m, init_expr); eval_ok {
                    if shape.scalar == .F32 && !scalar_value_is_finite(value) {
                        emit_unsupported(
                            e,
                            o.span,
                            "GLSL ES 3.00 cannot represent non-finite constants (NaN or infinity)",
                        )
                        return
                    }
                    write_scalar_literal(sb, shape.scalar, value)
                } else {
                    save_sb := e.sb
                    e.sb = sb
                    old_fn := e.cur_fn
                    e.cur_fn = nil
                    write_expr(e, init_expr)
                    e.cur_fn = old_fn
                    e.sb = save_sb
                    if e.failed {
                        return
                    }
                }
            } else {
                old_fn := e.cur_fn
                e.cur_fn = nil
                write_expr(e, init_expr)
                e.cur_fn = old_fn
                if e.failed {
                    return
                }
            }
        } else {
            emit_unsupported(
                e,
                o.span,
                "override '%s' has no default value to emit in GLSL ES 3.00",
                o.name,
            )
            return
        }
        strings.write_string(sb, ";\n")
    }
    if len(e.used_overrides) > 0 {
        strings.write_byte(sb, '\n')
    }
}

emit_private_globals :: proc(e: ^Emitter) {
    sb := e.sb
    for g, i in e.m.globals {
        gh := ir.Global_Handle(i)
        if !e.used_globals[gh] || g.address_space != .Private {
            continue
        }
        name := e.global_names[gh]
        if !write_type_decl(e, sb, g.ty, name) {
            return
        }
        strings.write_string(sb, " = ")
        if init_const, has := g.init.?; has {
            if !write_const_value(e, sb, g.ty, init_const) {
                return
            }
        } else if !write_zero_value(e, sb, g.ty) {
            return
        }
        strings.write_string(sb, ";\n")
    }
}

emit_private_global_inits :: proc(e: ^Emitter) {
    sb := e.sb
    for g, i in e.m.globals {
        gh := ir.Global_Handle(i)
        if !e.used_globals[gh] || g.address_space != .Private {
            continue
        }
        if _, has_const := g.init.?; has_const {
            continue
        }
        init_expr, has_expr := g.init_expr.?
        if !has_expr {
            continue
        }
        write_indent_n(sb, 1)
        strings.write_string(sb, e.global_names[gh])
        strings.write_string(sb, " = ")
        old_fn := e.cur_fn
        e.cur_fn = nil
        write_expr(e, init_expr)
        e.cur_fn = old_fn
        strings.write_string(sb, ";\n")
        if e.failed {
            return
        }
    }
}

emit_struct_declarations :: proc(e: ^Emitter) {
    state := make([]u8, len(e.m.types), context.temp_allocator)
    for ty in e.required_types {
        if int(ty) < len(e.m.types) {
            if _, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type); is_struct {
                emit_struct_type_rec(e, ty, state)
                if e.failed {
                    return
                }
            }
        }
    }
}

emit_struct_type_rec :: proc(e: ^Emitter, ty: ir.Type_Handle, state: []u8) {
    if e.failed || int(ty) >= len(e.m.types) {
        return
    }
    if state[int(ty)] == 2 {
        return
    }
    if state[int(ty)] == 1 {
        emit_error(
            e,
            ir.type_get(e.m, ty).span,
            "recursive struct types are not supported in GLSL",
        )
        return
    }
    t := ir.type_get(e.m, ty)
    st, is_struct := t.inner.(ir.Struct_Type)
    if !is_struct {
        return
    }
    state[int(ty)] = 1
    for member in st.members {
        emit_struct_dependency(e, member.ty, state)
        if e.failed {
            return
        }
    }
    state[int(ty)] = 2
    ensure_struct_names(e, ty)
    sb := e.sb
    fmt.sbprintf(sb, "struct %s {{\n", e.struct_names[ty])
    for member, i in st.members {
        strings.write_string(sb, "    ")
        field_name := struct_field_name(e, ty, i)
        if !write_type_decl(e, sb, member.ty, field_name) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    strings.write_string(sb, "};\n\n")
}

emit_struct_dependency :: proc(e: ^Emitter, ty: ir.Type_Handle, state: []u8) {
    if int(ty) >= len(e.m.types) {
        return
    }
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Struct_Type:
        emit_struct_type_rec(e, ty, state)
    case ir.Array_Type:
        emit_struct_dependency(e, inner.base, state)
    case ir.Pointer_Type:
        emit_struct_dependency(e, inner.base, state)
    }
}

is_flat_io_type :: proc(e: ^Emitter, ty: ir.Type_Handle) -> bool {
    shape, ok := get_type_shape(e.m, ty)
    if !ok {
        return false
    }
    return shape.scalar == .I32 || shape.scalar == .U32 || shape.scalar == .Bool
}

location_varying_name :: proc(location: u32) -> string {
    return fmt.aprintf("oda_varying_%d", location, allocator = context.temp_allocator)
}

location_io_name :: proc(stage: ir.Shader_Stage, is_output: bool, location: u32) -> string {
    if stage == .Vertex && !is_output {
        return fmt.aprintf("oda_input_%d", location, allocator = context.temp_allocator)
    }
    if stage == .Fragment && is_output {
        return fmt.aprintf("oda_output_%d", location, allocator = context.temp_allocator)
    }
    return location_varying_name(location)
}

emit_io_declarations :: proc(e: ^Emitter) {
    fn := e.entry_fn
    declared_locations := make(map[u64]bool, context.temp_allocator)
    for arg in fn.arguments {
        if !emit_io_value_decls(e, arg.ty, arg.binding, false, &declared_locations) {
            return
        }
    }
    if result, has := fn.result.?; has {
        if !emit_io_value_decls(e, result.ty, result.binding, true, &declared_locations) {
            return
        }
    }
}

emit_io_value_decls :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    is_output: bool,
    declared_locations: ^map[u64]bool,
) -> bool {
    if b, has := binding.?; has {
        #partial switch bi in b {
        case ir.Io_Location:
            key := (u64(is_output ? 1 : 0) << 32) | u64(bi.location)
            if declared_locations^[key] {
                return true
            }
            declared_locations^[key] = true
            sb := e.sb
            name := location_io_name(e.ep.stage, is_output, bi.location)
            is_varying :=
                (e.ep.stage == .Vertex && is_output) || (e.ep.stage == .Fragment && !is_output)
            if !is_varying {
                fmt.sbprintf(sb, "layout(location = %d) ", bi.location)
            }
            if is_varying {
                if is_output && bi.invariant && e.ep.stage == .Vertex {
                    strings.write_string(sb, "invariant ")
                }
                flat := is_flat_io_type(e, ty)
                if interp, has_interp := bi.interpolation.?; has_interp {
                    if interp.type == .Flat {
                        flat = true
                    }
                }
                if flat {
                    strings.write_string(sb, "flat ")
                } else if interp, has_interp := bi.interpolation.?; has_interp {
                    if interp.type == .Linear {
                        strings.write_string(sb, "noperspective ")
                    }
                }
                if interp, has_interp := bi.interpolation.?; has_interp {
                    if interp.sampling == .Centroid {
                        strings.write_string(sb, "centroid ")
                    } else if interp.sampling == .Sample {
                        strings.write_string(sb, "sample ")
                    }
                }
            }
            strings.write_string(sb, is_output ? "out " : "in ")
            if !write_type_decl(e, sb, ty, name) {
                return false
            }
            strings.write_string(sb, ";\n")
            return true
        case ir.Io_Builtin:
            if bi.builtin == .Position && is_output && e.ep.stage == .Vertex && bi.invariant {
                strings.write_string(e.sb, "invariant gl_Position;\n")
            }
            return true
        }
        return true
    }
    t := ir.type_get(e.m, ty)
    if st, is_struct := t.inner.(ir.Struct_Type); is_struct {
        for member in st.members {
            if !emit_io_value_decls(e, member.ty, member.binding, is_output, declared_locations) {
                return false
            }
        }
        return true
    }
    return true
}

emit_preamble_declarations :: proc(e: ^Emitter) {
    sb := e.sb
    strings.write_string(sb, "#version 300 es\n")
    if e.need_sample_variables {
        strings.write_string(sb, "#extension GL_OES_sample_variables : require\n")
    }
    if e.need_sample_interpolation {
        strings.write_string(sb, "#extension GL_OES_shader_multisample_interpolation : require\n")
    }
    if e.need_noperspective_interpolation {
        strings.write_string(sb, "#extension GL_NV_shader_noperspective_interpolation : require\n")
    }
    if e.need_multiview {
        strings.write_string(sb, "#extension GL_OVR_multiview2 : require\n")
        strings.write_string(sb, "#ifndef ODA_MULTIVIEW_VIEW_COUNT\n")
        strings.write_string(sb, "#define ODA_MULTIVIEW_VIEW_COUNT 2\n")
        strings.write_string(sb, "#endif\n")
        if e.ep.stage == .Vertex {
            strings.write_string(sb, "layout(num_views = ODA_MULTIVIEW_VIEW_COUNT) in;\n")
        }
    }
    strings.write_string(sb, "precision highp float;\n")
    strings.write_string(sb, "precision highp int;\n\n")

    emit_struct_declarations(e)
    if e.failed {
        return
    }
    emit_named_constants(e)
    if e.failed {
        return
    }
    emit_override_constants(e)
    if e.failed {
        return
    }
    emit_uniform_blocks(e)
    if e.failed {
        return
    }
    emit_sampler_uniforms(e)
    emit_private_globals(e)
    if e.failed {
        return
    }
    emit_io_declarations(e)
    if e.failed {
        return
    }
    if len(e.m.globals) > 0 || len(e.sampler_uniforms) > 0 || len(e.ubos) > 0 {
        strings.write_byte(sb, '\n')
    }
}

build_binding_sidecar :: proc(e: ^Emitter) -> string {
    sb := strings.builder_make(context.temp_allocator)
    strings.write_string(&sb, GLSL_ES_SIDECAR_HEADER)
    strings.write_byte(&sb, '\n')
    stage_name := e.ep.stage == .Vertex ? "vertex" : "fragment"
    fmt.sbprintf(&sb, "stage %s\n", stage_name)
    fmt.sbprintf(&sb, "entry %s\n", e.ep.name)

    for ubo in e.ubos {
        g := e.m.globals[int(ubo.global)]
        rb := g.binding.? or_else ir.Resource_Binding{}
        fmt.sbprintf(&sb, "block %d %d %s\n", rb.group, rb.binding, ubo.block_name)
    }
    for su in e.sampler_uniforms {
        if su.has_sampler {
            fmt.sbprintf(
                &sb,
                "sampler %d %d %d %d %s\n",
                su.texture_group,
                su.texture_binding,
                su.sampler_group,
                su.sampler_binding,
                su.name,
            )
        } else {
            fmt.sbprintf(
                &sb,
                "sampler %d %d - - %s\n",
                su.texture_group,
                su.texture_binding,
                su.name,
            )
        }
    }
    return strings.to_string(sb)
}
