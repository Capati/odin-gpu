package hlslgen

import "core:fmt"
import "core:strings"

import d "../../diag"
import ir "../../ir"

binding_class_for_global :: proc(e: ^Emitter, gh: ir.Global_Handle) -> (class: u8, ok: bool) {
    if int(gh) >= len(e.m.globals) {
        return 0, false
    }
    g := &e.m.globals[int(gh)]
    #partial switch g.address_space {
    case .Uniform:
        return 'b', true
    case .Storage:
        return g.access == .Read ? 't' : 'u', true
    case .Handle:
        #partial switch inner in ir.type_get(e.m, g.ty).inner {
        case ir.Sampler_Type:
            return 's', true
        case ir.Image_Type:
            if inner.class == .Storage && inner.access != .Read {
                return 'u', true
            }
            return 't', true
        }
    }
    return 0, false
}

binding_assignment_key :: proc(space: u32, class: u8, register: u32) -> u64 {
    return (u64(space) << 40) | (u64(class) << 32) | u64(register)
}

validate_explicit_binding_target :: proc(
    e: ^Emitter,
    g: ^ir.Global_Variable,
    class: u8,
    target: Binding_Target,
    used: ^map[u64]bool,
) -> (
    resolved: Binding_Target,
    ok: bool,
) {
    if !e.options.binding_spaces && target.space != 0 {
        emit_unsupported(
            e,
            g.span,
            "HLSL binding map assigns space %d to '%s', but flat D3D11 mode only supports space 0; enable binding_spaces",
            target.space,
            g.name,
        )
        return {}, false
    }
    space := e.options.binding_spaces ? target.space : u32(0)
    register := target.register
    if !e.options.binding_spaces {
        switch class {
        case 'b':
            if register >= 13 {
                emit_unsupported(
                    e,
                    g.span,
                    "HLSL binding map register b%d for '%s' exceeds the D3D11 constant buffer range",
                    register,
                    g.name,
                )
                return {}, false
            }
        case 't':
            if register >= 128 {
                emit_unsupported(
                    e,
                    g.span,
                    "HLSL binding map register t%d for '%s' exceeds the D3D11 SRV range",
                    register,
                    g.name,
                )
                return {}, false
            }
        case 's':
            if register >= 16 {
                emit_unsupported(
                    e,
                    g.span,
                    "HLSL binding map register s%d for '%s' exceeds the D3D11 sampler range",
                    register,
                    g.name,
                )
                return {}, false
            }
        case 'u':
            if register >= e.options.uav_slot_count {
                emit_unsupported(
                    e,
                    g.span,
                    "HLSL binding map register u%d for '%s' exceeds the D3D11 UAV range",
                    register,
                    g.name,
                )
                return {}, false
            }
        }
    }
    if class == 'b' && space == e.internal_space && register == e.internal_register {
        emit_unsupported(
            e,
            g.span,
            "HLSL binding map places '%s' on the internal constants register b%d",
            g.name,
            register,
        )
        return {}, false
    }
    key := binding_assignment_key(space, class, register)
    if used[key] {
        emit_unsupported(
            e,
            g.span,
            "HLSL binding map assigns %c%d (space %d) to multiple resources, including '%s'",
            class,
            register,
            space,
            g.name,
        )
        return {}, false
    }
    used[key] = true
    return Binding_Target {
            space             = space,
            register          = register,
            restrict_indexing = target.restrict_indexing,
        }, true
}

allocate_flat_binding :: proc(
    e: ^Emitter,
    g: ^ir.Global_Variable,
    class: u8,
    used: ^map[u64]bool,
) -> (
    target: Binding_Target,
    ok: bool,
) {
    register: u32
    switch class {
    case 'b':
        register = e.next_cbv
        for register < 13 &&
            (used[binding_assignment_key(0, 'b', register)] ||
                    (e.internal_space == 0 && register == e.internal_register)) {
            register += 1
        }
        if register >= 13 {
            emit_unsupported(e, g.span, "HLSL D3D11 constant buffer register limit exceeded")
            return {}, false
        }
        e.next_cbv = register + 1
    case 't':
        register = e.next_srv
        for register < 128 && used[binding_assignment_key(0, 't', register)] {
            register += 1
        }
        if register >= 128 {
            emit_unsupported(e, g.span, "HLSL D3D11 shader resource register limit exceeded")
            return {}, false
        }
        e.next_srv = register + 1
    case 's':
        register = e.next_sampler
        for register < 16 && used[binding_assignment_key(0, 's', register)] {
            register += 1
        }
        if register >= 16 {
            emit_unsupported(e, g.span, "HLSL D3D11 sampler register limit exceeded")
            return {}, false
        }
        e.next_sampler = register + 1
    case 'u':
        if e.next_uav == 0 {
            emit_unsupported(e, g.span, "HLSL D3D11 UAV register limit exceeded")
            return {}, false
        }
        e.next_uav -= 1
        register = e.next_uav
        for used[binding_assignment_key(0, 'u', register)] {
            if e.next_uav == 0 {
                emit_unsupported(e, g.span, "HLSL D3D11 UAV register limit exceeded")
                return {}, false
            }
            e.next_uav -= 1
            register = e.next_uav
        }
    }
    used[binding_assignment_key(0, class, register)] = true
    return Binding_Target{space = 0, register = register}, true
}

allocate_spaced_binding :: proc(
    e: ^Emitter,
    g: ^ir.Global_Variable,
    class: u8,
    space: u32,
    space_counters: ^map[u64]u32,
    used: ^map[u64]bool,
) -> (
    target: Binding_Target,
    ok: bool,
) {
    _ = e
    _ = g
    counter_key := (u64(space) << 8) | u64(class)
    register := space_counters^[counter_key]
    for used[binding_assignment_key(space, class, register)] {
        register += 1
    }
    space_counters^[counter_key] = register + 1
    used[binding_assignment_key(space, class, register)] = true
    return Binding_Target{space = space, register = register}, true
}

prepare_bindings :: proc(e: ^Emitter) -> bool {
    entries: [dynamic]ir.Global_Handle
    entries.allocator = context.temp_allocator
    for i in 0 ..< len(e.m.globals) {
        gh := ir.Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Uniform &&
           g.address_space != .Storage &&
           g.address_space != .Handle {
            continue
        }
        if g.binding == nil {
            emit_error(e, g.span, "resource global '%s' has no binding", g.name)
            return false
        }
        append(&entries, gh)
    }
    // Deterministic order by (group, binding).
    for i in 1 ..< len(entries) {
        key := entries[i]
        key_b := e.m.globals[int(key)].binding.? or_else ir.Resource_Binding{}
        j := i
        for j > 0 {
            prev := entries[j - 1]
            prev_b := e.m.globals[int(prev)].binding.? or_else ir.Resource_Binding{}
            if prev_b.group < key_b.group ||
               (prev_b.group == key_b.group && prev_b.binding <= key_b.binding) {
                break
            }
            entries[j] = prev
            j -= 1
        }
        entries[j] = key
    }

    assignment_key :: proc(space: u32, class: u8, register: u32) -> u64 {
        return binding_assignment_key(space, class, register)
    }

    assignments := make([]Binding_Assign, len(entries), context.temp_allocator)
    assigned := make([]bool, len(entries), context.temp_allocator)
    resolved_external := make([]External_Texture_Info, len(entries), context.temp_allocator)
    has_external := make([]bool, len(entries), context.temp_allocator)
    used := make(map[u64]bool, context.temp_allocator)

    // Pass 1: explicit binding map entries. Validate collisions and limits.
    for gh, i in entries {
        g := &e.m.globals[int(gh)]
        rb := g.binding.? or_else ir.Resource_Binding{}
        class, class_ok := binding_class_for_global(e, gh)
        if !class_ok {
            emit_unsupported(e, g.span, "unsupported resource binding for '%s'", g.name)
            return false
        }
        assignments[i] = Binding_Assign {
            global  = gh,
            group   = rb.group,
            binding = rb.binding,
            class   = class,
        }
        if external_global_is_image(e, gh) {
            ext_target, has_ext := e.options.external_texture_binding_map[rb]
            if !has_ext {
                if _, has_plain := e.options.binding_map[rb]; has_plain {
                    emit_unsupported(
                        e,
                        g.span,
                        "HLSL external texture '%s' must use Options.external_texture_binding_map, not binding_map",
                        g.name,
                    )
                    return false
                }
                continue
            }
            info := External_Texture_Info {
                global  = gh,
                group   = rb.group,
                binding = rb.binding,
            }
            for plane in 0 ..< 3 {
                target, target_ok := validate_explicit_binding_target(
                    e,
                    g,
                    't',
                    ext_target.planes[plane],
                    &used,
                )
                if !target_ok {
                    return false
                }
                info.planes[plane] = target
            }
            params_target, params_ok := validate_explicit_binding_target(
                e,
                g,
                'b',
                ext_target.params,
                &used,
            )
            if !params_ok {
                return false
            }
            info.params = params_target
            resolved_external[i] = info
            has_external[i] = true
            assignments[i].space = info.planes[0].space
            assignments[i].register = info.planes[0].register
            assigned[i] = true
            continue
        }
        target, has_target := e.options.binding_map[rb]
        if !has_target {
            continue
        }
        target_resolved, target_ok := validate_explicit_binding_target(e, g, class, target, &used)
        if !target_ok {
            return false
        }
        assignments[i].space = target_resolved.space
        assignments[i].register = target_resolved.register
        assigned[i] = true
    }

    // Pass 2: automatic allocation for resources without an explicit target,
    // skipping registers reserved by the binding map.
    space_counters := make(map[u64]u32, context.temp_allocator)
    for gh, i in entries {
        if assigned[i] {
            continue
        }
        g := &e.m.globals[int(gh)]
        rb := g.binding.? or_else ir.Resource_Binding{}
        class := assignments[i].class
        if external_global_is_image(e, gh) {
            info := External_Texture_Info {
                global  = gh,
                group   = rb.group,
                binding = rb.binding,
            }
            for plane in 0 ..< 3 {
                target: Binding_Target
                target_ok: bool
                if e.options.binding_spaces {
                    target, target_ok = allocate_spaced_binding(
                        e,
                        g,
                        't',
                        rb.group,
                        &space_counters,
                        &used,
                    )
                } else {
                    target, target_ok = allocate_flat_binding(e, g, 't', &used)
                }
                if !target_ok {
                    return false
                }
                info.planes[plane] = target
            }
            params_target: Binding_Target
            params_ok: bool
            if e.options.binding_spaces {
                params_target, params_ok = allocate_spaced_binding(
                    e,
                    g,
                    'b',
                    rb.group,
                    &space_counters,
                    &used,
                )
            } else {
                params_target, params_ok = allocate_flat_binding(e, g, 'b', &used)
            }
            if !params_ok {
                return false
            }
            info.params = params_target
            resolved_external[i] = info
            has_external[i] = true
            assignments[i].space = info.planes[0].space
            assignments[i].register = info.planes[0].register
            assigned[i] = true
            continue
        }
        space: u32 = 0
        register: u32
        if e.options.binding_spaces {
            space = rb.group
            counter_key := (u64(space) << 8) | u64(class)
            register = space_counters[counter_key]
            for used[assignment_key(space, class, register)] {
                register += 1
            }
            space_counters[counter_key] = register + 1
        } else {
            switch class {
            case 'b':
                register = e.next_cbv
                for register < 13 && used[assignment_key(0, 'b', register)] {
                    register += 1
                }
                if register >= 13 {
                    emit_unsupported(
                        e,
                        g.span,
                        "HLSL D3D11 constant buffer register limit exceeded",
                    )
                    return false
                }
                e.next_cbv = register + 1
            case 't':
                register = e.next_srv
                for register < 128 && used[assignment_key(0, 't', register)] {
                    register += 1
                }
                if register >= 128 {
                    emit_unsupported(
                        e,
                        g.span,
                        "HLSL D3D11 shader resource register limit exceeded",
                    )
                    return false
                }
                e.next_srv = register + 1
            case 's':
                register = e.next_sampler
                for register < 16 && used[assignment_key(0, 's', register)] {
                    register += 1
                }
                if register >= 16 {
                    emit_unsupported(e, g.span, "HLSL D3D11 sampler register limit exceeded")
                    return false
                }
                e.next_sampler = register + 1
            case 'u':
                if e.next_uav == 0 {
                    emit_unsupported(e, g.span, "HLSL D3D11 UAV register limit exceeded")
                    return false
                }
                e.next_uav -= 1
                register = e.next_uav
                for used[assignment_key(0, 'u', register)] {
                    if e.next_uav == 0 {
                        emit_unsupported(e, g.span, "HLSL D3D11 UAV register limit exceeded")
                        return false
                    }
                    e.next_uav -= 1
                    register = e.next_uav
                }
            }
        }
        used[assignment_key(space, class, register)] = true
        assignments[i].space = space
        assignments[i].register = register
        assigned[i] = true
    }

    for a, i in assignments {
        e.binding_by_global[a.global] = i
    }
    for a in assignments {
        append(&e.bindings, a)
    }
    for i in 0 ..< len(entries) {
        if !has_external[i] {
            continue
        }
        info := resolved_external[i]
        idx := len(e.external_textures)
        append(&e.external_textures, info)
        e.external_by_global[info.global] = idx
    }
    return true
}

binding_register :: proc(e: ^Emitter, gh: ir.Global_Handle) -> u32 {
    idx, ok := e.binding_by_global[gh]
    if !ok || idx < 0 || idx >= len(e.bindings) {
        return 0
    }
    return e.bindings[idx].register
}

write_register_suffix :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    gh: ir.Global_Handle,
    class: u8,
) -> bool {
    if _, ok := e.binding_by_global[gh]; !ok {
        return false
    }
    a := e.bindings[e.binding_by_global[gh]]
    fmt.sbprintf(sb, " : register(%c%d", class, a.register)
    if a.space != 0 {
        fmt.sbprintf(sb, ", space%d", a.space)
    }
    strings.write_byte(sb, ')')
    return true
}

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
        if inner.kind == .Bool || !scalar_kind_supported_hlsl(inner.kind) {
            emit_unsupported(
                e,
                span,
                "HLSL uniform buffers do not support scalar type '%s'",
                scalar_kind_name_text(inner.kind),
            )
            return {}, false
        }
        width := scalar_kind_width(inner.kind)
        return Uniform_Type_Info{size = width, align = scalar_kind_align(inner.kind)}, true
    case ir.Vector_Type:
        if inner.scalar == .Bool || !scalar_kind_supported_hlsl(inner.scalar) {
            emit_unsupported(
                e,
                span,
                "HLSL uniform buffers do not support vector element type '%s'",
                scalar_kind_name_text(inner.scalar),
            )
            return {}, false
        }
        width := scalar_kind_width(inner.scalar)
        vec_align: u32 = (inner.size == 2 ? 2 : 4) * width
        size: u32 = u32(inner.size) * width
        return Uniform_Type_Info{size = size, align = vec_align}, true
    case ir.Matrix_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) {
            emit_unsupported(
                e,
                span,
                "HLSL uniform buffers do not support this matrix scalar type",
            )
            return {}, false
        }
        width := scalar_kind_width(inner.scalar)
        if (inner.rows == 2 && inner.scalar == .F32) || inner.scalar == .F16 {
            stride := tight_matrix_column_stride(inner)
            return Uniform_Type_Info {
                    size         = u32(inner.columns) * stride,
                    align        = stride,
                    tight_matrix = true,
                }, true
        }
        col_align: u32 = (inner.rows == 2 ? 2 : 4) * width
        col_size := u32(inner.rows) * width
        col_stride := round_up_glsl(col_size, col_align)
        return Uniform_Type_Info {
                size  = u32(inner.columns) * col_stride,
                align = col_align,
            }, true
    case ir.Array_Type:
        // Arrays are always validated as nested std140 values.
        count, count_ok := array_count(e.m, ty)
        if !count_ok || count == 0 {
            emit_unsupported(e, span, "HLSL cannot resolve array size in uniform buffer")
            return {}, false
        }
        base_info, base_ok := std140_type_info(e, inner.base, false, true, t.span)
        if !base_ok {
            return {}, false
        }
        expected_stride := round_up_glsl(base_info.size, 16)
        if inner.stride != 0 && inner.stride != expected_stride {
            emit_unsupported(
                e,
                span,
                "HLSL uniform layout mismatch: array stride is %d bytes, but std140/HLSL requires %d bytes; packed standard-layout array strides are not representable",
                inner.stride,
                expected_stride,
            )
            return {}, false
        }
        if expected_stride % 16 != 0 {
            emit_unsupported(e, span, "HLSL uniform array stride must be a multiple of 16 bytes")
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
    emit_unsupported(e, span, "unsupported type in HLSL uniform buffer")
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
        aligned := round_up_glsl(cursor, mi.align)
        if member.offset != aligned {
            emit_unsupported(
                e,
                member.span,
                "HLSL uniform layout of struct '%s' cannot preserve WGSL member '%s' offset %d (std140 places it at %d)",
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
            "HLSL uniform layout of struct '%s' does not match std140 size (%d vs %d)",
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
        mi, ok := std140_type_info(e, member.ty, false, true, member.span)
        if !ok {
            return false
        }
        aligned := round_up_glsl(cursor, mi.align)
        if member.offset % mi.align != 0 || member.offset < aligned {
            emit_unsupported(
                e,
                member.span,
                "HLSL uniform layout cannot place member '%s' at WGSL offset %d (std140 requires at least %d and alignment %d)",
                member.name,
                member.offset,
                aligned,
                mi.align,
            )
            return false
        }
        if (member.offset - cursor) % 2 != 0 {
            emit_unsupported(
                e,
                member.span,
                "HLSL uniform layout cannot represent the padding before member '%s'",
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
            "HLSL uniform layout of struct '%s' exceeds the WGSL structure size",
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
        info.block_name = fmt.aprintf(
            "oda_ubo_%d_%d",
            rb.group,
            rb.binding,
            allocator = context.temp_allocator,
        )

        info.uses_block_repr = ubo_needs_block_repr(e, g.ty)
        if info.uses_block_repr {
            mark_block_type_required(e, g.ty)
        }
        #partial switch inner in ir.type_get(e.m, g.ty).inner {
        case ir.Struct_Type:
            info.is_struct = true
            info.has_instance = true
            info.instance_name = ensure_global_name(e, gh)
            if !validate_top_uniform_struct(e, g.ty, g.span) {
                return false
            }
        case ir.Matrix_Type:
            if _, tight := type_is_tight_matrix(e.m, g.ty); tight {
                info.is_tight_matrix = true
                info.has_instance = false
            } else {
                info.instance_name = ensure_global_name(e, gh)
                if _, layout_ok := std140_type_info(e, g.ty, false, true, g.span); !layout_ok {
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

wgsl_layout_size_align :: proc(e: ^Emitter, ty: ir.Type_Handle) -> (size, align: u32, ok: bool) {
    if int(ty) >= len(e.m.types) {
        return 0, 1, false
    }
    t := ir.type_get(e.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        if !scalar_kind_supported_hlsl(inner.kind) || inner.kind == .Bool {
            return 0, 1, false
        }
        width := scalar_kind_width(inner.kind)
        return width, scalar_kind_align(inner.kind), true
    case ir.Atomic_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) {
            return 0, 1, false
        }
        width := scalar_kind_width(inner.scalar)
        return width, scalar_kind_align(inner.scalar), true
    case ir.Vector_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) || inner.scalar == .Bool {
            return 0, 1, false
        }
        width := scalar_kind_width(inner.scalar)
        vec_align: u32 = (inner.size == 2 ? 2 : 4) * width
        return u32(inner.size) * width, vec_align, true
    case ir.Matrix_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) {
            return 0, 1, false
        }
        width := scalar_kind_width(inner.scalar)
        col_align: u32 = (inner.rows == 2 ? 2 : 4) * width
        col_size := u32(inner.rows) * width
        col_stride := round_up_glsl(col_size, col_align)
        return u32(inner.columns) * col_stride, col_align, true
    case ir.Array_Type:
        if _, is_dynamic := inner.size.(ir.Array_Dynamic); is_dynamic {
            return 0, 1, false
        }
        count, count_ok := array_count(e.m, ty)
        if !count_ok {
            return 0, 1, false
        }
        base_size, base_align, base_ok := wgsl_layout_size_align(e, inner.base)
        if !base_ok {
            return 0, 1, false
        }
        stride := inner.stride
        if stride == 0 {
            stride = round_up_glsl(base_size, base_align)
        }
        return count * stride, base_align, true
    case ir.Struct_Type:
        if inner.size != 0 || inner.alignment != 0 {
            return inner.size, max(inner.alignment, u32(1)), true
        }
        max_end: u32
        max_align: u32 = 1
        for member in inner.members {
            mem_size, mem_align, mem_ok := wgsl_layout_size_align(e, member.ty)
            if !mem_ok {
                return 0, 1, false
            }
            member_offset := round_up_glsl(member.offset, mem_align)
            max_end = max(max_end, member_offset + mem_size)
            max_align = max(max_align, mem_align)
        }
        return round_up_glsl(max_end, max_align), max_align, true
    }
    return 0, 1, false
}

prepare_immediates :: proc(e: ^Emitter) -> bool {
    for i in 0 ..< len(e.m.globals) {
        gh := ir.Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Immediate {
            continue
        }
        if e.has_immediate {
            emit_unsupported(
                e,
                g.span,
                "HLSL supports at most one immediate variable per entry point",
            )
            return false
        }
        if kind, has := type_contains_unsupported_scalar(e.m, g.ty); has {
            emit_unsupported(
                e,
                g.span,
                "HLSL immediates do not support scalar type '%s'",
                scalar_kind_name_text(kind),
            )
            return false
        }
        size, _, size_ok := wgsl_layout_size_align(e, g.ty)
        if !size_ok {
            emit_unsupported(
                e,
                g.span,
                "HLSL cannot compute the layout of immediate variable '%s'",
                g.name,
            )
            return false
        }
        if size > 64 {
            emit_unsupported(
                e,
                g.span,
                "HLSL immediate block exceeds the 64-byte D3D11 internal constant buffer budget",
            )
            return false
        }
        e.has_immediate = true
        e.immediate_global = gh
        e.immediate_size = (size + 3) & ~u32(3)
    }
    return true
}

write_padding_fields :: proc(sb: ^strings.Builder, start_offset, end_offset: u32) -> bool {
    if end_offset < start_offset || (end_offset - start_offset) % 2 != 0 {
        return false
    }
    offset := start_offset
    for offset < end_offset {
        remaining := end_offset - offset
        if offset % 4 == 0 && remaining >= 4 {
            fmt.sbprintf(sb, "    uint oda_pad_%d;\n", offset)
            offset += 4
        } else {
            // f16 uniform layouts can require 2-byte padding. DXC native
            // 16-bit cbuffer packing places `half` at the next 2-byte slot.
            fmt.sbprintf(sb, "    half oda_pad_%d;\n", offset)
            offset += 2
        }
    }
    return true
}

write_matrix_aware_decl :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    ty: ir.Type_Handle,
    name: string,
) -> bool {
    matrix_member := type_is_matrix(e.m, ty)
    if !matrix_member {
        base, base_ok := array_base_type(e, ty)
        if base_ok && base != ty && type_is_matrix(e.m, base) {
            matrix_member = true
        }
    }
    if matrix_member {
        strings.write_string(sb, "row_major ")
    }
    return write_type_decl(e, sb, ty, name)
}

write_uniform_block_contents :: proc(e: ^Emitter, sb: ^strings.Builder, ubo: ^Ubo_Info) -> bool {
    g := &e.m.globals[int(ubo.global)]
    if !ubo.is_struct && !ubo.is_tight_matrix {
        if !write_matrix_aware_decl(e, sb, g.ty, ubo.instance_name) {
            return false
        }
        strings.write_string(sb, ";\n")
        return true
    }
    if ubo.is_tight_matrix {
        mat := ir.type_get(e.m, g.ty).inner.(ir.Matrix_Type)
        stride := tight_matrix_column_stride(mat)
        col_size := u32(mat.rows) * scalar_kind_width(mat.scalar)
        cursor: u32 = 0
        for c in 0 ..< int(mat.columns) {
            strings.write_string(sb, "    ")
            if !write_vector_type_name(sb, mat.scalar, mat.rows) {
                return false
            }
            fmt.sbprintf(sb, " oda_col_0_%d;\n", c)
            cursor += col_size
            // HLSL native 16-bit vector fields pack tightly; pad to the WGSL
            // column stride before the next column.
            if stride > col_size {
                if !write_padding_fields(sb, cursor, cursor + (stride - col_size)) {
                    return false
                }
            }
            cursor += stride - col_size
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
                size         = u32(mat.columns) * tight_matrix_column_stride(mat),
                align        = tight_matrix_column_stride(mat),
                tight_matrix = true,
            }
            ok = true
            if member.offset % mi.align != 0 || member.offset < round_up_glsl(cursor, mi.align) {
                emit_unsupported(
                    e,
                    member.span,
                    "HLSL uniform layout cannot place member '%s' at offset %d",
                    member.name,
                    member.offset,
                )
                return false
            }
            if !write_padding_fields(sb, cursor, member.offset) {
                emit_unsupported(
                    e,
                    member.span,
                    "HLSL uniform layout cannot represent padding before member '%s'",
                    member.name,
                )
                return false
            }
            cursor = member.offset
            stride := tight_matrix_column_stride(mat)
            col_size := u32(mat.rows) * scalar_kind_width(mat.scalar)
            for c in 0 ..< int(mat.columns) {
                strings.write_string(sb, "    ")
                if !write_vector_type_name(sb, mat.scalar, mat.rows) {
                    return false
                }
                fmt.sbprintf(sb, " oda_col_%d_%d;\n", idx, c)
                cursor += col_size
                if stride > col_size {
                    if !write_padding_fields(sb, cursor, cursor + (stride - col_size)) {
                        emit_unsupported(
                            e,
                            member.span,
                            "HLSL uniform layout cannot pad matrix member '%s'",
                            member.name,
                        )
                        return false
                    }
                }
                cursor += stride - col_size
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
                "HLSL uniform layout cannot place member '%s' at offset %d",
                member.name,
                member.offset,
            )
            return false
        }
        if !write_padding_fields(sb, cursor, member.offset) {
            emit_unsupported(
                e,
                member.span,
                "HLSL uniform layout cannot represent padding before member '%s'",
                member.name,
            )
            return false
        }
        cursor = member.offset
        strings.write_string(sb, "    ")
        field_name := struct_field_name(e, g.ty, idx)
        if !write_matrix_aware_decl(e, sb, member.ty, field_name) {
            return false
        }
        strings.write_string(sb, ";\n")
        cursor += mi.size
    }
    end := round_up_glsl(st.size, 16)
    if cursor < end {
        if !write_padding_fields(sb, cursor, end) {
            emit_unsupported(e, g.span, "HLSL uniform layout cannot pad trailing block bytes")
            return false
        }
    }
    return true
}

emit_uniform_blocks :: proc(e: ^Emitter) {
    sb := e.sb
    emit_block_declarations(e)
    if e.failed {
        return
    }
    for &ubo in e.ubos {
        if e.failed {
            return
        }
        if ubo.uses_block_repr {
            g := &e.m.globals[int(ubo.global)]
            fmt.sbprintf(sb, "cbuffer %s", ubo.block_name)
            if !write_register_suffix(e, sb, ubo.global, 'b') {
                return
            }
            strings.write_string(sb, " {\n")
            fmt.sbprintf(sb, "    %s %s;\n", block_type_name(e, g.ty), ubo.instance_name)
            strings.write_string(sb, "};\n\n")
            continue
        }
        if ubo.is_struct {
            fmt.sbprintf(sb, "struct %s_type {{\n", ubo.block_name)
            if !write_uniform_block_contents(e, sb, &ubo) {
                return
            }
            strings.write_string(sb, "};\n")
            fmt.sbprintf(sb, "cbuffer %s", ubo.block_name)
            if !write_register_suffix(e, sb, ubo.global, 'b') {
                return
            }
            strings.write_string(sb, " {\n")
            fmt.sbprintf(sb, "    %s_type %s;\n", ubo.block_name, ubo.instance_name)
            strings.write_string(sb, "};\n\n")
        } else {
            fmt.sbprintf(sb, "cbuffer %s", ubo.block_name)
            if !write_register_suffix(e, sb, ubo.global, 'b') {
                return
            }
            strings.write_string(sb, " {\n")
            if !write_uniform_block_contents(e, sb, &ubo) {
                return
            }
            strings.write_string(sb, "};\n\n")
        }
    }
}

write_internal_cbuffer_suffix :: proc(e: ^Emitter, sb: ^strings.Builder) {
    fmt.sbprintf(sb, " : register(b%d", e.internal_register)
    if e.internal_space != 0 {
        fmt.sbprintf(sb, ", space%d", e.internal_space)
    }
    strings.write_byte(sb, ')')
}

emit_internal_immediates :: proc(e: ^Emitter) {
    sb := e.sb
    strings.write_string(sb, "cbuffer oda_internal")
    write_internal_cbuffer_suffix(e, sb)
    strings.write_string(sb, " {\n")
    strings.write_string(sb, "    uint4 oda_immediate_data[4];\n")
    strings.write_string(sb, "    uint oda_first_vertex;\n")
    strings.write_string(sb, "    uint oda_first_instance;\n")
    strings.write_string(sb, "    uint2 oda_internal_pad0;\n")
    strings.write_string(sb, "    uint3 oda_num_workgroups;\n")
    strings.write_string(sb, "    uint oda_internal_pad1;\n")
    strings.write_string(sb, "};\n\n")
}

emit_resource_globals :: proc(e: ^Emitter) {
    sb := e.sb
    for _, i in e.m.globals {
        gh := ir.Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        name := e.global_names[gh]
        switch g.address_space {
        case .Uniform, .Private, .Immediate:
        case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
        case .Storage:
            writable := g.access != .Read
            strings.write_string(sb, writable ? "RWByteAddressBuffer " : "ByteAddressBuffer ")
            strings.write_string(sb, name)
            if !write_register_suffix(e, sb, gh, writable ? 'u' : 't') {
                return
            }
            strings.write_string(sb, ";\n")
        case .Handle:
            #partial switch inner in ir.type_get(e.m, g.ty).inner {
            case ir.Image_Type:
                if inner.class == .External {
                    if !emit_external_texture_global(e, gh) {
                        return
                    }
                    break
                }
                if !write_image_type(e, sb, inner, g.span) {
                    return
                }
                strings.write_byte(sb, ' ')
                strings.write_string(sb, name)
                class: u8 = 't'
                if inner.class == .Storage && inner.access != .Read {
                    class = 'u'
                }
                if !write_register_suffix(e, sb, gh, class) {
                    return
                }
                strings.write_string(sb, ";\n")
            case ir.Sampler_Type:
                strings.write_string(sb, write_sampler_state_type(inner.comparison))
                strings.write_byte(sb, ' ')
                strings.write_string(sb, name)
                if !write_register_suffix(e, sb, gh, 's') {
                    return
                }
                strings.write_string(sb, ";\n")
            }
        case .Work_Group:
            if e.workgroup_flat {
                // Emitted as one flat groupshared word array below.
                continue
            }
            strings.write_string(sb, "groupshared ")
            if !write_type_decl(e, sb, g.ty, name) {
                return
            }
            strings.write_string(sb, ";\n")
        case .Function:
        }
    }
    if e.workgroup_flat && len(e.workgroup_offsets) > 0 {
        fmt.sbprintf(sb, "groupshared uint oda_wg_mem[%d];\n", e.workgroup_total_size / 4)
    }
    strings.write_byte(sb, '\n')
}

emit_named_constants :: proc(e: ^Emitter) {
    sb := e.sb
    for c, i in e.m.constants {
        ch := ir.Const_Handle(i)
        if !e.used_constants[ch] {
            continue
        }
        name := e.constant_names[ch]
        strings.write_string(sb, "static const ")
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
    has_any := false
    for o, i in e.m.overrides {
        oh := ir.Override_Handle(i)
        if !e.used_overrides[oh] || e.failed {
            continue
        }
        has_any = true
        name := e.override_names[oh]
        strings.write_string(sb, "static const ")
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
                            "HLSL cannot represent non-finite constants (NaN or infinity)",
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
                "override '%s' has no default value to emit in HLSL",
                o.name,
            )
            return
        }
        strings.write_string(sb, ";\n")
    }
    if has_any {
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
        strings.write_string(sb, "static ")
        if !write_type_decl(e, sb, g.ty, name) {
            return
        }
        if init_const, has := g.init.?; has {
            strings.write_string(sb, " = ")
            if !write_const_value(e, sb, g.ty, init_const) {
                return
            }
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
            "recursive struct types are not supported in HLSL",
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
        if !write_matrix_aware_decl(e, sb, member.ty, field_name) {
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

emit_preamble_declarations :: proc(e: ^Emitter) {
    sb := e.sb
    emit_struct_declarations(e)
    if e.failed {
        return
    }
    emit_external_texture_declarations(e)
    if e.failed {
        return
    }
    emit_internal_immediates(e)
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
    emit_resource_globals(e)
    if e.failed {
        return
    }
    emit_private_globals(e)
    if e.failed {
        return
    }
    emit_entry_io_structs(e)
    if e.failed {
        return
    }
    strings.write_byte(sb, '\n')
}

stage_sidecar_name :: proc(stage: ir.Shader_Stage) -> string {
    switch stage {
    case .Vertex:
        return "vertex"
    case .Fragment:
        return "fragment"
    case .Compute:
        return "compute"
    case .Task:
        return "task"
    case .Mesh:
        return "mesh"
    case .Ray_Generation:
        return "ray_generation"
    case .Miss:
        return "miss"
    case .Any_Hit:
        return "any_hit"
    case .Closest_Hit:
        return "closest_hit"
    }
    return "unknown"
}

shader_model_suffix :: proc(model: Shader_Model) -> string {
    switch model {
    case .V5_0:
        return "5_0"
    case .V5_1:
        return "5_1"
    case .V6_0:
        return "6_0"
    case .V6_1:
        return "6_1"
    case .V6_2:
        return "6_2"
    case .V6_3:
        return "6_3"
    case .V6_4:
        return "6_4"
    case .V6_5:
        return "6_5"
    case .V6_6:
        return "6_6"
    case .V6_7:
        return "6_7"
    case .V6_8:
        return "6_8"
    case .V6_9:
        return "6_9"
    }
    return "5_0"
}

hlsl_profile_name :: proc(stage: ir.Shader_Stage, model: Shader_Model) -> string {
    prefix := "vs"
    switch stage {
    case .Vertex:
        prefix = "vs"
    case .Fragment:
        prefix = "ps"
    case .Compute:
        prefix = "cs"
    case .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        prefix = "lib"
    }
    return fmt.aprintf(
        "%s_%s",
        prefix,
        shader_model_suffix(model),
        allocator = context.temp_allocator,
    )
}

append_input_sidecar :: proc(
    sb: ^strings.Builder,
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    entries: ^[dynamic]Input_Sidecar_Entry,
) {
    if b, has := binding.?; has {
        if loc, is_loc := b.(ir.Io_Location); is_loc {
            shape, shape_ok := get_type_shape(e.m, ty)
            if !shape_ok || shape.kind == .Matrix || shape.kind == .Other {
                return
            }
            component := "f"
            #partial switch shape.scalar {
            case .I32:
                component = "s"
            case .U32:
                component = "u"
            case .Bool:
                component = "u"
            }
            mask := 1
            if shape.kind == .Vector {
                mask = (1 << uint(shape.size)) - 1
            }
            append(entries, Input_Sidecar_Entry {
                location  = loc.location,
                component = component,
                mask      = mask,
            })
        }
        return
    }
    if int(ty) >= len(e.m.types) {
        return
    }
    if st, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type); is_struct {
        for member in st.members {
            append_input_sidecar(sb, e, member.ty, member.binding, entries)
        }
    }
}

Input_Sidecar_Entry :: struct {
    location:  u32,
    component: string,
    mask:      int,
}

compiler_sidecar_name :: proc(compiler: Compiler) -> string {
    switch compiler {
    case .Fxc:
        return "fxc"
    case .Dxc_2018:
        return "dxc_2018"
    case .Dxc_2021:
        return "dxc_2021"
    }
    return "fxc"
}

build_binding_sidecar :: proc(e: ^Emitter) -> string {
    sb := strings.builder_make(context.temp_allocator)
    if e.options.binding_spaces {
        strings.write_string(&sb, HLSL_SIDECAR_HEADER)
    } else {
        strings.write_string(&sb, "# oda dxbc bindings v2")
    }
    strings.write_byte(&sb, '\n')
    fmt.sbprintf(&sb, "stage %s\n", stage_sidecar_name(e.ep.stage))
    fmt.sbprintf(&sb, "entry %s\n", e.ep.name)
    fmt.sbprintf(&sb, "hlsl_entry oda_main\n")
    fmt.sbprintf(&sb, "profile %s\n", hlsl_profile_name(e.ep.stage, e.options.shader_model))
    fmt.sbprintf(&sb, "compiler %s\n", compiler_sidecar_name(e.options.compiler))
    fmt.sbprintf(&sb, "special %d %d\n", e.internal_space, e.internal_register)
    if e.has_immediate {
        fmt.sbprintf(
            &sb,
            "immediate %d %d %d\n",
            e.internal_space,
            e.internal_register,
            e.immediate_size,
        )
    }
    if e.ep.stage == .Compute {
        fmt.sbprintf(
            &sb,
            "workgroup %d %d %d\n",
            e.ep.workgroup_size[0],
            e.ep.workgroup_size[1],
            e.ep.workgroup_size[2],
        )
    }
    fmt.sbprintf(
        &sb,
        "builtins %d %d %d\n",
        e.uses_vertex_id ? 1 : 0,
        e.uses_instance_id ? 1 : 0,
        e.has_offset_contract ? 1 : 0,
    )
    // External texture expansion metadata. Comment lines are accepted by the
    // D3D11 sidecar parser and carry the complete 3-plane + params placement
    // for D3D12-ready consumers.
    for info in e.external_textures {
        fmt.sbprintf(
            &sb,
            "# oda external %d %d %d %d %d %d %d %d %d %d\n",
            info.group,
            info.binding,
            info.planes[0].space,
            info.planes[0].register,
            info.planes[1].space,
            info.planes[1].register,
            info.planes[2].space,
            info.planes[2].register,
            info.params.space,
            info.params.register,
        )
    }
    // Resource list (unique class + register pairs).
    for a in e.bindings {
        resource_class := a.class
        switch resource_class {
        case 'b', 't', 's', 'u':
        case:
            continue
        }
        if e.options.binding_spaces {
            fmt.sbprintf(&sb, "resource %c %d %d\n", resource_class, a.space, a.register)
        } else {
            fmt.sbprintf(&sb, "resource %c %d\n", resource_class, a.register)
        }
    }
    if e.ep.stage == .Vertex {
        entries: [dynamic]Input_Sidecar_Entry
        entries.allocator = context.temp_allocator
        for arg in e.entry_fn.arguments {
            append_input_sidecar(&sb, e, arg.ty, arg.binding, &entries)
        }
        // Match D3D11 input metadata order with shader_location.
        for i in 1 ..< len(entries) {
            key := entries[i]
            j := i
            for j > 0 && entries[j - 1].location > key.location {
                entries[j] = entries[j - 1]
                j -= 1
            }
            entries[j] = key
        }
        for entry in entries {
            fmt.sbprintf(
                &sb,
                "input TEXCOORD %d %s %d %d\n",
                entry.location,
                entry.component,
                entry.mask,
                entry.location,
            )
        }
    }
    if e.options.binding_spaces {
        for a in e.bindings {
            fmt.sbprintf(&sb, "%d %d %c %d %d\n", a.group, a.binding, a.class, a.space, a.register)
        }
    } else {
        for a in e.bindings {
            fmt.sbprintf(&sb, "%d %d %c %d\n", a.group, a.binding, a.class, a.register)
        }
    }
    return strings.to_string(sb)
}
