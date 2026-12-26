package shader
import "core:fmt"
import "core:strings"

/*
Module-scope declarations of the HLSL backend.

This file turns the scanned module into the declarations a shader needs: the
register of every resource and uniform buffer, the internal constants buffer
that carries immediates and builtins, named and override constants, private
globals, struct types and the binding sidecar that travels next to the
generated source.

Two conventions run through it. Register assignment is decided once, in
`hlsl_prepare_bindings` and `hlsl_prepare_uniform_buffers`, and every writer
afterwards only reads the recorded assignment. Uniform block layout is checked
against the std140 rules HLSL cbuffers also follow, so a member keeps the WGSL
offset it was given; where HLSL would place a member differently the block is
rejected instead of being silently re-laid out.
*/

/*
Returns the HLSL register class letter a resource global is bound to.

Uniform buffers use `b`, storage buffers and sampled textures use `t`,
read-write storage resources use `u` and samplers use `s`. Globals that are not
resources report false, so callers can skip them.

Inputs:

- `e`: emitter holding the module.
- `gh`: global whose register class is requested.

Returns:

- The register class letter and true, or `0` and false for a global without a
  register class.
*/
hlsl_binding_class_for_global :: proc(
    e: ^Hlsl_Emitter,
    gh: Ir_Global_Handle,
) -> (
    class: u8,
    ok: bool,
) {
    if int(gh) >= len(e.m.globals) {
        return 0, false
    }
    g := &e.m.globals[int(gh)]
    // Only resource address spaces own a register class.
    #partial switch g.address_space {
    case .Uniform:
        return 'b', true
    case .Storage:
        // Writable storage buffers are unordered-access resources.
        return g.access == .Read ? 't' : 'u', true
    case .Handle:
        #partial switch inner in ir_type_get(e.m, g.ty).inner {
        case Ir_Sampler_Type:
            return 's', true
        case Ir_Image_Type:
            if inner.class == .Storage && inner.access != .Read {
                // A writable storage image is an unordered-access resource.
                return 'u', true
            }
            return 't', true
        }
    }
    return 0, false
}

/*
Packs a space, class and register triple into one map key.

Packing the triple keeps the collision checks and the allocation bookkeeping of
`hlsl_prepare_bindings` on a single `map[u64]bool` instead of nested maps.

Inputs:

- `space`: binding space of the assignment.
- `class`: register class letter.
- `register`: register index inside that class and space.

Returns:

- A key that is unique for the triple.
*/
hlsl_binding_assignment_key :: proc(space: u32, class: u8, register: u32) -> u64 {
    // The three fields never overlap, so one key covers the triple.
    return (u64(space) << 40) | (u64(class) << 32) | u64(register)
}

/*
Checks one explicit binding map target and claims the register it names.

Flat D3D11 mode is validated here too: everything has to land in space 0 and
inside the D3D11 register limit of its class. An accepted target is recorded in
`used`, so a later resource cannot claim the same register, and the internal
constants register is refused because the emitter reserves it.

Inputs:

- `e`: emitter holding the binding options and the internal constant register.
- `g`: global the target belongs to, used for diagnostics.
- `class`: register class letter the resource would use.
- `target`: target from `binding_map` or `external_texture_binding_map`.
- `used`: set of already claimed space, class and register keys.

Returns:

- The resolved target and true, or `{}` and false after a diagnostic.
*/
hlsl_validate_explicit_binding_target :: proc(
    e: ^Hlsl_Emitter,
    g: ^Ir_Global_Variable,
    class: u8,
    target: Hlsl_Binding_Target,
    used: ^map[u64]bool,
) -> (
    resolved: Hlsl_Binding_Target,
    ok: bool,
) {
    // Flat D3D11 mode has exactly one binding space.
    if !e.options.binding_spaces && target.space != 0 {
        hlsl_emit_unsupported(
            e,
            g.span,
            "HLSL binding map assigns space %d to '%s', but flat D3D11 mode only " +
            "supports space 0; enable binding_spaces",
            target.space,
            g.name,
        )
        return {}, false
    }
    space := e.options.binding_spaces ? target.space : u32(0)
    register := target.register
    // Only flat mode has per-class register limits.
    if !e.options.binding_spaces {
        switch class {
        case 'b':
            if register >= 13 {
                hlsl_emit_unsupported(
                    e,
                    g.span,
                    "HLSL binding map register b%d for '%s' exceeds the D3D11 " +
                    "constant buffer range",
                    register,
                    g.name,
                )
                return {}, false
            }
        case 't':
            if register >= 128 {
                hlsl_emit_unsupported(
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
                hlsl_emit_unsupported(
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
                hlsl_emit_unsupported(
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
    // The internal constants buffer owns its register.
    if class == 'b' && space == e.internal_space && register == e.internal_register {
        hlsl_emit_unsupported(
            e,
            g.span,
            "HLSL binding map places '%s' on the internal constants register b%d",
            g.name,
            register,
        )
        return {}, false
    }
    key := hlsl_binding_assignment_key(space, class, register)
    // Two resources may not share one register.
    if used[key] {
        hlsl_emit_unsupported(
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
    return Hlsl_Binding_Target {
            space             = space,
            register          = register,
            restrict_indexing = target.restrict_indexing,
        }, true
}

/*
Finds the next free D3D11 register for one resource class.

Registers are handed out from the emitter's running per-class counters, skipping
registers an explicit binding map entry already claimed and the internal
constants register when it lives in space 0. UAVs are allocated downwards from
`next_uav`, which starts at the D3D11 UAV limit.

Inputs:

- `e`: emitter holding the per-class allocation counters.
- `g`: global the register is allocated for, used for diagnostics.
- `class`: register class letter to allocate in.
- `used`: set of already claimed registers, updated with the new register.

Returns:

- The flat target and true, or `{}` and false when the class is exhausted.
*/
hlsl_allocate_flat_binding :: proc(
    e: ^Hlsl_Emitter,
    g: ^Ir_Global_Variable,
    class: u8,
    used: ^map[u64]bool,
) -> (
    target: Hlsl_Binding_Target,
    ok: bool,
) {
    register: u32
    switch class {
    case 'b':
        // Each class allocates from its own running counter.
        register = e.next_cbv
        for register < 13 &&
            (used[hlsl_binding_assignment_key(0, 'b', register)] ||
                    (e.internal_space == 0 && register == e.internal_register)) {
            register += 1
        }
        if register >= 13 {
            hlsl_emit_unsupported(e, g.span, "HLSL D3D11 constant buffer register limit exceeded")
            return {}, false
        }
        e.next_cbv = register + 1
    case 't':
        register = e.next_srv
        for register < 128 && used[hlsl_binding_assignment_key(0, 't', register)] {
            register += 1
        }
        if register >= 128 {
            hlsl_emit_unsupported(e, g.span, "HLSL D3D11 shader resource register limit exceeded")
            return {}, false
        }
        e.next_srv = register + 1
    case 's':
        register = e.next_sampler
        for register < 16 && used[hlsl_binding_assignment_key(0, 's', register)] {
            register += 1
        }
        if register >= 16 {
            hlsl_emit_unsupported(e, g.span, "HLSL D3D11 sampler register limit exceeded")
            return {}, false
        }
        e.next_sampler = register + 1
    case 'u':
        if e.next_uav == 0 {
            hlsl_emit_unsupported(e, g.span, "HLSL D3D11 UAV register limit exceeded")
            return {}, false
        }
        e.next_uav -= 1
        // UAVs are handed out downwards from the D3D11 limit.
        register = e.next_uav
        for used[hlsl_binding_assignment_key(0, 'u', register)] {
            if e.next_uav == 0 {
                hlsl_emit_unsupported(e, g.span, "HLSL D3D11 UAV register limit exceeded")
                return {}, false
            }
            e.next_uav -= 1
            register = e.next_uav
        }
    }
    // Claim the register for the resources allocated after this one.
    used[hlsl_binding_assignment_key(0, class, register)] = true
    return Hlsl_Binding_Target{space = 0, register = register}, true
}

/*
Finds the next free register for one class inside one binding space.

Spaced mode keeps a running counter per space and class pair, so resources of
one class in one bind group are numbered consecutively and only skip registers
an explicit binding map entry already claimed.

Inputs:

- `e`: emitter; unused, kept so the signature matches the flat allocator.
- `g`: global the register is allocated for; unused for the same reason.
- `class`: register class letter to allocate in.
- `space`: binding space, which is the bind group index.
- `space_counters`: running counters keyed by space and class.
- `used`: set of already claimed registers, updated with the new register.

Returns:

- The target and true; spaced allocation never runs out on its own.
*/
hlsl_allocate_spaced_binding :: proc(
    e: ^Hlsl_Emitter,
    g: ^Ir_Global_Variable,
    class: u8,
    space: u32,
    space_counters: ^map[u64]u32,
    used: ^map[u64]bool,
) -> (
    target: Hlsl_Binding_Target,
    ok: bool,
) {
    _ = e
    _ = g
    // One counter per space and class keeps bind group registers dense.
    counter_key := (u64(space) << 8) | u64(class)
    register := space_counters^[counter_key]
    // Skip registers an explicit binding map entry already claimed.
    for used[hlsl_binding_assignment_key(space, class, register)] {
        register += 1
    }
    space_counters^[counter_key] = register + 1
    used[hlsl_binding_assignment_key(space, class, register)] = true
    return Hlsl_Binding_Target{space = space, register = register}, true
}

/*
Assigns every used resource global its HLSL register.

Two passes meet here. The first resolves the explicit `binding_map` entries,
including `external_texture_binding_map` for external textures, and validates
them against the register limits and each other. The second allocates the
remaining resources from the next free register of their class, leaving the
explicit targets untouched. The result is stored in `e.bindings` and indexed by
`e.binding_by_global`, which the `register(...)` suffix writer reads.

Inputs:

- `e`: emitter holding the module, the options and the scanned usage sets.

Returns:

- True when every resource got a register, false after a diagnostic.
*/
hlsl_prepare_bindings :: proc(e: ^Hlsl_Emitter) -> bool {
    entries: [dynamic]Ir_Global_Handle
    entries.allocator = context.temp_allocator
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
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
            hlsl_emit_error(e, g.span, "resource global '%s' has no binding", g.name)
            return false
        }
        append(&entries, gh)
    }
    // Deterministic order by (group, binding).
    for i in 1 ..< len(entries) {
        key := entries[i]
        key_b := e.m.globals[int(key)].binding.? or_else Ir_Resource_Binding{}
        j := i
        for j > 0 {
            prev := entries[j - 1]
            prev_b := e.m.globals[int(prev)].binding.? or_else Ir_Resource_Binding{}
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
        return hlsl_binding_assignment_key(space, class, register)
    }

    assignments := make([]Hlsl_Binding_Assign, len(entries), context.temp_allocator)
    assigned := make([]bool, len(entries), context.temp_allocator)
    resolved_external := make([]Hlsl_External_Texture_Info, len(entries), context.temp_allocator)
    has_external := make([]bool, len(entries), context.temp_allocator)
    used := make(map[u64]bool, context.temp_allocator)

    // Pass 1: explicit binding map entries. Validate collisions and limits.
    for gh, i in entries {
        g := &e.m.globals[int(gh)]
        rb := g.binding.? or_else Ir_Resource_Binding{}
        class, class_ok := hlsl_binding_class_for_global(e, gh)
        if !class_ok {
            hlsl_emit_unsupported(e, g.span, "unsupported resource binding for '%s'", g.name)
            return false
        }
        assignments[i] = Hlsl_Binding_Assign {
            global  = gh,
            group   = rb.group,
            binding = rb.binding,
            class   = class,
        }
        if hlsl_external_global_is_image(e, gh) {
            ext_target, has_ext := e.options.external_texture_binding_map[rb]
            if !has_ext {
                if _, has_plain := e.options.binding_map[rb]; has_plain {
                    hlsl_emit_unsupported(
                        e,
                        g.span,
                        "HLSL external texture '%s' must use " +
                        "hlsl_Options.external_texture_binding_map, not binding_map",
                        g.name,
                    )
                    return false
                }
                continue
            }
            info := Hlsl_External_Texture_Info {
                global  = gh,
                group   = rb.group,
                binding = rb.binding,
            }
            for plane in 0 ..< 3 {
                target, target_ok := hlsl_validate_explicit_binding_target(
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
            params_target, params_ok := hlsl_validate_explicit_binding_target(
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
        target_resolved, target_ok := hlsl_validate_explicit_binding_target(
            e,
            g,
            class,
            target,
            &used,
        )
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
        rb := g.binding.? or_else Ir_Resource_Binding{}
        class := assignments[i].class
        if hlsl_external_global_is_image(e, gh) {
            info := Hlsl_External_Texture_Info {
                global  = gh,
                group   = rb.group,
                binding = rb.binding,
            }
            for plane in 0 ..< 3 {
                target: Hlsl_Binding_Target
                target_ok: bool
                if e.options.binding_spaces {
                    target, target_ok = hlsl_allocate_spaced_binding(
                        e,
                        g,
                        't',
                        rb.group,
                        &space_counters,
                        &used,
                    )
                } else {
                    target, target_ok = hlsl_allocate_flat_binding(e, g, 't', &used)
                }
                if !target_ok {
                    return false
                }
                info.planes[plane] = target
            }
            params_target: Hlsl_Binding_Target
            params_ok: bool
            if e.options.binding_spaces {
                params_target, params_ok = hlsl_allocate_spaced_binding(
                    e,
                    g,
                    'b',
                    rb.group,
                    &space_counters,
                    &used,
                )
            } else {
                params_target, params_ok = hlsl_allocate_flat_binding(e, g, 'b', &used)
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
                // The internal constants buffer keeps its own register out of
                // the automatic range, exactly like the flat allocator does.
                for register < 13 &&
                    (used[assignment_key(0, 'b', register)] ||
                            (e.internal_space == 0 && register == e.internal_register)) {
                    register += 1
                }
                if register >= 13 {
                    hlsl_emit_unsupported(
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
                    hlsl_emit_unsupported(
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
                    hlsl_emit_unsupported(e, g.span, "HLSL D3D11 sampler register limit exceeded")
                    return false
                }
                e.next_sampler = register + 1
            case 'u':
                if e.next_uav == 0 {
                    hlsl_emit_unsupported(e, g.span, "HLSL D3D11 UAV register limit exceeded")
                    return false
                }
                e.next_uav -= 1
                register = e.next_uav
                for used[assignment_key(0, 'u', register)] {
                    if e.next_uav == 0 {
                        hlsl_emit_unsupported(e, g.span, "HLSL D3D11 UAV register limit exceeded")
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

/*
Returns the register index assigned to a resource global.

Inputs:

- `e`: emitter holding the completed binding assignments.
- `gh`: global whose register is requested.

Returns:

- The assigned register, or 0 when the global has no assignment.
*/
hlsl_binding_register :: proc(e: ^Hlsl_Emitter, gh: Ir_Global_Handle) -> u32 {
    idx, ok := e.binding_by_global[gh]
    // A global without an assignment reports 0.
    if !ok || idx < 0 || idx >= len(e.bindings) {
        return 0
    }
    return e.bindings[idx].register
}

/*
Writes the ` : register(...)` suffix of a resource declaration.

The space part is only written for an assignment outside space 0, which keeps
flat D3D11 output free of it.

Inputs:

- `e`: emitter holding the completed binding assignments.
- `sb`: builder receiving the suffix.
- `gh`: global whose declaration is being written.
- `class`: register class letter to spell, such as `b`, `t`, `s` or `u`.

Returns:

- True when a suffix was written, false when the global has no assignment.
*/
hlsl_write_register_suffix :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    gh: Ir_Global_Handle,
    class: u8,
) -> bool {
    // A global without an assignment has no suffix to write.
    if _, ok := e.binding_by_global[gh]; !ok {
        return false
    }
    a := e.bindings[e.binding_by_global[gh]]
    fmt.sbprintf(sb, " : register(%c%d", class, a.register)
    // Flat mode never leaves space 0, so the space stays implicit.
    if a.space != 0 {
        fmt.sbprintf(sb, ", space%d", a.space)
    }
    strings.write_byte(sb, ')')
    return true
}

/*
Rounds a byte count up to the next multiple of an alignment.

Shared by the std140 layout checks and the union layout walk, so payload sizes
and the padding written for them agree on the same boundaries.

Inputs:

- `n`: value to round up.
- `alignment`: power-of-two alignment; values below 2 leave `n` unchanged.

Returns:

- `n` rounded up to `alignment`.
*/
hlsl_round_up_glsl :: proc(n, alignment: u32) -> u32 {
    // A zero or unit alignment leaves the value alone.
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

/*
Size and alignment of one value inside a uniform block.

Returned by `hlsl_std140_type_info` for every value a block emits, so the layout
walk and the validation walk place members at the same offsets.
*/
Hlsl_Uniform_Type_Info :: struct {
    // Payload size in bytes, without the padding after it.
    size:         u32,
    // Alignment in bytes the value has to start at.
    align:        u32,
    // True when the value is a matrix the block emits as column vectors.
    tight_matrix: bool,
}

/*
Returns the size and alignment a type takes inside a uniform block.

Scalars and vectors follow HLSL cbuffer packing, plain matrices use the std140
column stride, and the matrices HLSL cannot lay out on its own report
`tight_matrix`, so the block emitters decompose them into explicit column
vectors. Arrays are checked as nested values with a 16-byte stride, and structs
defer to `hlsl_validate_nested_uniform_struct`.

Inputs:

- `e`: emitter holding the module.
- `ty`: type to measure.
- `allow_tight`: accepted form of the root query; the root struct of a block is
  laid out by the block function instead, so it reports an internal error here.
- `nested`: whether the value sits inside another aggregate; accepted for the
  recursive call sites and otherwise unused.
- `span`: source span used for diagnostics.

Returns:

- The size and alignment pair and true, or `{}` and false after a diagnostic.

Note:

- A packed or explicit array stride the std140 layout cannot reproduce is
  rejected here instead of being silently re-laid out.
*/
hlsl_std140_type_info :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    allow_tight: bool,
    nested: bool,
    span: Diag_Span,
) -> (
    info: Hlsl_Uniform_Type_Info,
    ok: bool,
) {
    if int(ty) >= len(e.m.types) {
        hlsl_emit_error(e, span, "invalid type handle in uniform buffer")
        return {}, false
    }
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        if inner.kind == .Bool || !hlsl_scalar_kind_supported_hlsl(inner.kind) {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL uniform buffers do not support scalar type '%s'",
                hlsl_scalar_kind_name_text(inner.kind),
            )
            return {}, false
        }
        width := hlsl_scalar_kind_width(inner.kind)
        return Hlsl_Uniform_Type_Info {
                size  = width,
                align = hlsl_scalar_kind_align(inner.kind),
            }, true
    case Ir_Vector_Type:
        if inner.scalar == .Bool || !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL uniform buffers do not support vector element type '%s'",
                hlsl_scalar_kind_name_text(inner.scalar),
            )
            return {}, false
        }
        width := hlsl_scalar_kind_width(inner.scalar)
        vec_align: u32 = (inner.size == 2 ? 2 : 4) * width
        size: u32 = u32(inner.size) * width
        return Hlsl_Uniform_Type_Info{size = size, align = vec_align}, true
    case Ir_Matrix_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL uniform buffers do not support this matrix scalar type",
            )
            return {}, false
        }
        width := hlsl_scalar_kind_width(inner.scalar)
        if (inner.rows == 2 && inner.scalar == .F32) || inner.scalar == .F16 {
            stride := hlsl_tight_matrix_column_stride(inner)
            return Hlsl_Uniform_Type_Info {
                    size         = u32(inner.columns) * stride,
                    align        = stride,
                    tight_matrix = true,
                }, true
        }
        col_align: u32 = (inner.rows == 2 ? 2 : 4) * width
        col_size := u32(inner.rows) * width
        col_stride := hlsl_round_up_glsl(col_size, col_align)
        return Hlsl_Uniform_Type_Info {
                size  = u32(inner.columns) * col_stride,
                align = col_align,
            }, true
    case Ir_Array_Type:
        // Arrays are always validated as nested std140 values.
        count, count_ok := hlsl_array_count(e.m, ty)
        if !count_ok || count == 0 {
            hlsl_emit_unsupported(e, span, "HLSL cannot resolve array size in uniform buffer")
            return {}, false
        }
        base_info, base_ok := hlsl_std140_type_info(e, inner.base, false, true, t.span)
        if !base_ok {
            return {}, false
        }
        expected_stride := hlsl_round_up_glsl(base_info.size, 16)
        if inner.stride != 0 && inner.stride != expected_stride {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL uniform layout mismatch: array stride is %d bytes, but " +
                "std140/HLSL requires %d bytes; packed standard-layout array " +
                "strides are not representable",
                inner.stride,
                expected_stride,
            )
            return {}, false
        }
        if expected_stride % 16 != 0 {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL uniform array stride must be a multiple of 16 bytes",
            )
            return {}, false
        }
        return Hlsl_Uniform_Type_Info {
                size  = count * expected_stride,
                align = 16,
            }, true
    case Ir_Struct_Type:
        if allow_tight {
            // A struct used at the root of a block is handled by the block
            // layout function, which can pad and decompose direct members.
            hlsl_emit_error(e, span, "internal error: invalid root struct uniform query")
            return {}, false
        }
        return hlsl_validate_nested_uniform_struct(e, ty, span)
    }
    hlsl_emit_unsupported(e, span, "unsupported type in HLSL uniform buffer")
    return {}, false
}

/*
Checks that a struct nested in a uniform block keeps its WGSL offsets.

Every member has to land exactly where the std140 walk would place it, and the
rounded size has to match the WGSL structure size, because the block emitters
write members at `member.offset` without any extra padding.

Inputs:

- `e`: emitter holding the module.
- `ty`: struct type to validate.
- `span`: source span used for diagnostics.

Returns:

- The struct size and alignment pair and true, or `{}` and false after a
  diagnostic.
*/
hlsl_validate_nested_uniform_struct :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    info: Hlsl_Uniform_Type_Info,
    ok: bool,
) {
    t := ir_type_get(e.m, ty)
    st, is_struct := t.inner.(Ir_Struct_Type)
    if !is_struct {
        hlsl_emit_error(e, span, "internal error: expected struct type")
        return {}, false
    }
    cursor: u32 = 0
    for member in st.members {
        mi, member_ok := hlsl_std140_type_info(e, member.ty, false, true, member.span)
        if !member_ok {
            return {}, false
        }
        aligned := hlsl_round_up_glsl(cursor, mi.align)
        // A nested member has to sit exactly where the std140 walk places it.
        if member.offset != aligned {
            hlsl_emit_unsupported(
                e,
                member.span,
                "HLSL uniform layout of struct '%s' cannot preserve WGSL member " +
                "'%s' offset %d (std140 places it at %d)",
                st.name,
                member.name,
                member.offset,
                aligned,
            )
            return {}, false
        }
        cursor = member.offset + mi.size
    }
    // The rounded natural size has to match the WGSL structure size.
    natural_size := hlsl_round_up_glsl(cursor, 16)
    struct_size := hlsl_round_up_glsl(st.size, 16)
    if natural_size != struct_size {
        hlsl_emit_unsupported(
            e,
            span,
            "HLSL uniform layout of struct '%s' does not match std140 size (%d vs %d)",
            st.name,
            natural_size,
            struct_size,
        )
        return {}, false
    }
    return Hlsl_Uniform_Type_Info{size = natural_size, align = 16}, true
}

/*
Validates the root struct of a uniform buffer against HLSL cbuffer packing.

Unlike a nested struct, the root may carry padding between its members, as long
as every member starts at an aligned offset at or after the end of the previous
member and the gap is a multiple of two bytes, which is the granularity
`hlsl_write_padding_fields` can express.

Inputs:

- `e`: emitter holding the module.
- `ty`: root struct type to validate.
- `span`: source span used for diagnostics.

Returns:

- True when the struct can be emitted member by member, false after a
  diagnostic.
*/
hlsl_validate_top_uniform_struct :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> bool {
    t := ir_type_get(e.m, ty)
    st, is_struct := t.inner.(Ir_Struct_Type)
    if !is_struct {
        hlsl_emit_error(e, span, "internal error: expected root uniform struct")
        return false
    }
    cursor: u32 = 0
    for member in st.members {
        mi, ok := hlsl_std140_type_info(e, member.ty, false, true, member.span)
        if !ok {
            return false
        }
        aligned := hlsl_round_up_glsl(cursor, mi.align)
        // The root may pad, but a member still has to start aligned and in order.
        if member.offset % mi.align != 0 || member.offset < aligned {
            hlsl_emit_unsupported(
                e,
                member.span,
                "HLSL uniform layout cannot place member '%s' at WGSL offset " +
                "%d (std140 requires at least %d and alignment %d)",
                member.name,
                member.offset,
                aligned,
                mi.align,
            )
            return false
        }
        // Only two-byte padding granularity can be expressed in the block.
        if (member.offset - cursor) % 2 != 0 {
            hlsl_emit_unsupported(
                e,
                member.span,
                "HLSL uniform layout cannot represent the padding before member '%s'",
                member.name,
            )
            return false
        }
        cursor = member.offset + mi.size
    }
    end := hlsl_round_up_glsl(st.size, 16)
    // The members may not run past the end of the WGSL structure.
    if cursor > end {
        hlsl_emit_unsupported(
            e,
            span,
            "HLSL uniform layout of struct '%s' exceeds the WGSL structure size",
            st.name,
        )
        return false
    }
    return true
}

/*
Prepares one block description per used uniform buffer and orders them.

Each record carries the cbuffer name, the instance name, whether the buffer has
to go through the decomposed block representation and, for a buffer whose whole
value is a matrix, whether that matrix is a tight one with inline columns. The
records are sorted by group and binding, which keeps both the generated source
and the sidecar deterministic.

Inputs:

- `e`: emitter holding the module, the names and the scanned usage sets.

Returns:

- True when every uniform buffer was prepared, false after a diagnostic.
*/
hlsl_prepare_uniform_buffers :: proc(e: ^Hlsl_Emitter) -> bool {
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Uniform {
            continue
        }
        rb, rb_ok := hlsl_binding_for_global(g^)
        if !rb_ok {
            hlsl_emit_error(e, g.span, "uniform buffer '%s' has no binding", g.name)
            return false
        }

        info := Hlsl_Ubo_Info {
            global = gh,
        }
        info.block_name = fmt.aprintf(
            "oda_ubo_%d_%d",
            rb.group,
            rb.binding,
            allocator = context.temp_allocator,
        )

        info.uses_block_repr = hlsl_ubo_needs_block_repr(e, g.ty)
        if info.uses_block_repr {
            hlsl_mark_block_type_required(e, g.ty)
        }
        #partial switch inner in ir_type_get(e.m, g.ty).inner {
        case Ir_Struct_Type:
            info.is_struct = true
            info.has_instance = true
            info.instance_name = hlsl_ensure_global_name(e, gh)
            if !hlsl_validate_top_uniform_struct(e, g.ty, g.span) {
                return false
            }
        case Ir_Matrix_Type:
            if _, tight := hlsl_type_is_tight_matrix(e.m, g.ty); tight {
                info.is_tight_matrix = true
                info.has_instance = false
            } else {
                info.instance_name = hlsl_ensure_global_name(e, gh)
                if _, layout_ok := hlsl_std140_type_info(e, g.ty, false, true, g.span); !layout_ok {
                    return false
                }
            }
        case:
            info.instance_name = hlsl_ensure_global_name(e, gh)
            if _, ok := hlsl_std140_type_info(e, g.ty, false, true, g.span); !ok {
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
        key_binding := key_g.binding.? or_else Ir_Resource_Binding{}
        j := i
        for j > 0 {
            prev := e.ubos[j - 1]
            prev_g := e.m.globals[int(prev.global)]
            prev_binding := prev_g.binding.? or_else Ir_Resource_Binding{}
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

/*
Computes the size and alignment of a type in the WGSL layout.

Used for workgroup memory and immediate blocks, where the generated code has to
address the value at the offsets the WGSL layout gives it. A struct whose layout
the front end recorded is taken as is; the rest is walked member by member.

Inputs:

- `e`: emitter holding the module.
- `ty`: type to measure.

Returns:

- The size and alignment pair and true, or `0`, `1` and false when the type
  cannot be laid out.
*/
hlsl_wgsl_layout_size_align :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
) -> (
    size, align: u32,
    ok: bool,
) {
    if int(ty) >= len(e.m.types) {
        return 0, 1, false
    }
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.kind) || inner.kind == .Bool {
            return 0, 1, false
        }
        width := hlsl_scalar_kind_width(inner.kind)
        return width, hlsl_scalar_kind_align(inner.kind), true
    case Ir_Atomic_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            return 0, 1, false
        }
        width := hlsl_scalar_kind_width(inner.scalar)
        return width, hlsl_scalar_kind_align(inner.scalar), true
    case Ir_Vector_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) || inner.scalar == .Bool {
            return 0, 1, false
        }
        width := hlsl_scalar_kind_width(inner.scalar)
        vec_align: u32 = (inner.size == 2 ? 2 : 4) * width
        return u32(inner.size) * width, vec_align, true
    case Ir_Matrix_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            return 0, 1, false
        }
        width := hlsl_scalar_kind_width(inner.scalar)
        col_align: u32 = (inner.rows == 2 ? 2 : 4) * width
        col_size := u32(inner.rows) * width
        col_stride := hlsl_round_up_glsl(col_size, col_align)
        return u32(inner.columns) * col_stride, col_align, true
    case Ir_Array_Type:
        // A runtime-sized array has no static layout.
        if _, is_dynamic := inner.size.(Ir_Array_Dynamic); is_dynamic {
            return 0, 1, false
        }
        count, count_ok := hlsl_array_count(e.m, ty)
        if !count_ok {
            return 0, 1, false
        }
        base_size, base_align, base_ok := hlsl_wgsl_layout_size_align(e, inner.base)
        if !base_ok {
            return 0, 1, false
        }
        stride := inner.stride
        if stride == 0 {
            stride = hlsl_round_up_glsl(base_size, base_align)
        }
        return count * stride, base_align, true
    case Ir_Struct_Type:
        // The layout the front end recorded is preferred over walking members.
        if inner.size != 0 || inner.alignment != 0 {
            return inner.size, max(inner.alignment, u32(1)), true
        }
        max_end: u32
        max_align: u32 = 1
        for member in inner.members {
            mem_size, mem_align, mem_ok := hlsl_wgsl_layout_size_align(e, member.ty)
            if !mem_ok {
                return 0, 1, false
            }
            member_offset := hlsl_round_up_glsl(member.offset, mem_align)
            // Walk the members and keep the end offset and the alignment maxima.
            max_end = max(max_end, member_offset + mem_size)
            max_align = max(max_align, mem_align)
        }
        return hlsl_round_up_glsl(max_end, max_align), max_align, true
    }
    return 0, 1, false
}

/*
Resolves the immediate variable of the shader.

HLSL has no push constants, so immediates are read out of the internal constants
buffer. At most one immediate may be used per entry point and it has to fit the
64-byte budget that buffer reserves for it.

Inputs:

- `e`: emitter holding the module and the scanned usage sets.

Returns:

- True when the immediates were resolved, false after a diagnostic.
*/
hlsl_prepare_immediates :: proc(e: ^Hlsl_Emitter) -> bool {
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Immediate {
            continue
        }
        // HLSL has one internal block, so one immediate is the limit.
        if e.has_immediate {
            hlsl_emit_unsupported(
                e,
                g.span,
                "HLSL supports at most one immediate variable per entry point",
            )
            return false
        }
        // The block is filled from words, so every scalar has to be spellable.
        if kind, has := hlsl_type_contains_unsupported_scalar(e.m, g.ty); has {
            hlsl_emit_unsupported(
                e,
                g.span,
                "HLSL immediates do not support scalar type '%s'",
                hlsl_scalar_kind_name_text(kind),
            )
            return false
        }
        size, _, size_ok := hlsl_wgsl_layout_size_align(e, g.ty)
        if !size_ok {
            hlsl_emit_unsupported(
                e,
                g.span,
                "HLSL cannot compute the layout of immediate variable '%s'",
                g.name,
            )
            return false
        }
        // The internal buffer reserves 64 bytes for the immediate block.
        if size > 64 {
            hlsl_emit_unsupported(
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

/*
Writes filler fields covering one padding gap of a uniform block.

Four-byte aligned gaps use `uint` fields and the remaining two-byte slots use
`half`, the granularity DXC's native 16-bit packing needs. A gap that is not a
multiple of two bytes cannot be expressed and reports false.

Inputs:

- `sb`: builder receiving the padding declarations.
- `start_offset`: offset the gap starts at.
- `end_offset`: offset the next member or the end of the block needs.

Returns:

- True when the gap was written, false when it cannot be represented.
*/
hlsl_write_padding_fields :: proc(sb: ^strings.Builder, start_offset, end_offset: u32) -> bool {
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

/*
Declares a value, adding `row_major` when it is or contains a matrix.

HLSL `row_major` is what keeps a matrix in the column-major layout WGSL
expects, so the qualifier belongs on every declaration whose type is a matrix
or an array of matrices.

Inputs:

- `e`: emitter holding the module.
- `sb`: builder receiving the declaration.
- `ty`: declared type.
- `name`: declared name.

Returns:

- True when the declaration was written.
*/
hlsl_write_matrix_aware_decl :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
    name: string,
) -> bool {
    // Arrays of matrices need the qualifier as well, so arrays are unwrapped.
    matrix_member := hlsl_type_is_matrix(e.m, ty)
    if !matrix_member {
        base, base_ok := hlsl_array_base_type(e, ty)
        if base_ok && base != ty && hlsl_type_is_matrix(e.m, base) {
            matrix_member = true
        }
    }
    // `row_major` is what keeps the columns contiguous in memory.
    if matrix_member {
        strings.write_string(sb, "row_major ")
    }
    return hlsl_write_type_decl(e, sb, ty, name)
}

/*
Writes the fields of one cbuffer block.

A buffer whose whole value is a tight matrix becomes a single `row_major` field
and any other non-struct value is declared directly. A struct is written member
by member at its WGSL offsets: padding becomes explicit filler fields, so HLSL
never re-aligns a member on its own, and tight matrices are decomposed into one
column vector per WGSL column.

Inputs:

- `e`: emitter holding the module.
- `sb`: builder receiving the block fields.
- `ubo`: uniform buffer being emitted.

Returns:

- True when the block contents were written, false after a diagnostic.
*/
hlsl_write_uniform_block_contents :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ubo: ^Hlsl_Ubo_Info,
) -> bool {
    g := &e.m.globals[int(ubo.global)]
    if !ubo.is_struct && !ubo.is_tight_matrix {
        if !hlsl_write_matrix_aware_decl(e, sb, g.ty, ubo.instance_name) {
            return false
        }
        strings.write_string(sb, ";\n")
        return true
    }
    if ubo.is_tight_matrix {
        mat := ir_type_get(e.m, g.ty).inner.(Ir_Matrix_Type)
        stride := hlsl_tight_matrix_column_stride(mat)
        col_size := u32(mat.rows) * hlsl_scalar_kind_width(mat.scalar)
        cursor: u32 = 0
        for c in 0 ..< int(mat.columns) {
            strings.write_string(sb, "    ")
            if !hlsl_write_vector_type_name(sb, mat.scalar, mat.rows) {
                return false
            }
            fmt.sbprintf(sb, " oda_col_0_%d;\n", c)
            cursor += col_size
            // HLSL native 16-bit vector fields pack tightly; pad to the WGSL
            // column stride before the next column.
            if stride > col_size {
                if !hlsl_write_padding_fields(sb, cursor, cursor + (stride - col_size)) {
                    return false
                }
            }
            cursor += stride - col_size
        }
        return true
    }

    st := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type)
    cursor: u32 = 0
    for member, idx in st.members {
        mi: Hlsl_Uniform_Type_Info
        ok: bool
        if _, tight := hlsl_type_is_tight_matrix(e.m, member.ty); tight {
            mat := ir_type_get(e.m, member.ty).inner.(Ir_Matrix_Type)
            mi = Hlsl_Uniform_Type_Info {
                size         = u32(mat.columns) * hlsl_tight_matrix_column_stride(mat),
                align        = hlsl_tight_matrix_column_stride(mat),
                tight_matrix = true,
            }
            ok = true
            if member.offset % mi.align != 0 ||
               member.offset < hlsl_round_up_glsl(cursor, mi.align) {
                hlsl_emit_unsupported(
                    e,
                    member.span,
                    "HLSL uniform layout cannot place member '%s' at offset %d",
                    member.name,
                    member.offset,
                )
                return false
            }
            if !hlsl_write_padding_fields(sb, cursor, member.offset) {
                hlsl_emit_unsupported(
                    e,
                    member.span,
                    "HLSL uniform layout cannot represent padding before member '%s'",
                    member.name,
                )
                return false
            }
            cursor = member.offset
            stride := hlsl_tight_matrix_column_stride(mat)
            col_size := u32(mat.rows) * hlsl_scalar_kind_width(mat.scalar)
            for c in 0 ..< int(mat.columns) {
                strings.write_string(sb, "    ")
                if !hlsl_write_vector_type_name(sb, mat.scalar, mat.rows) {
                    return false
                }
                fmt.sbprintf(sb, " oda_col_%d_%d;\n", idx, c)
                cursor += col_size
                if stride > col_size {
                    if !hlsl_write_padding_fields(sb, cursor, cursor + (stride - col_size)) {
                        hlsl_emit_unsupported(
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
        mi, ok = hlsl_std140_type_info(e, member.ty, false, true, member.span)
        if !ok {
            return false
        }
        if member.offset % mi.align != 0 || member.offset < hlsl_round_up_glsl(cursor, mi.align) {
            hlsl_emit_unsupported(
                e,
                member.span,
                "HLSL uniform layout cannot place member '%s' at offset %d",
                member.name,
                member.offset,
            )
            return false
        }
        if !hlsl_write_padding_fields(sb, cursor, member.offset) {
            hlsl_emit_unsupported(
                e,
                member.span,
                "HLSL uniform layout cannot represent padding before member '%s'",
                member.name,
            )
            return false
        }
        cursor = member.offset
        strings.write_string(sb, "    ")
        field_name := hlsl_struct_field_name(e, g.ty, idx)
        if !hlsl_write_matrix_aware_decl(e, sb, member.ty, field_name) {
            return false
        }
        strings.write_string(sb, ";\n")
        cursor += mi.size
    }
    end := hlsl_round_up_glsl(st.size, 16)
    if cursor < end {
        if !hlsl_write_padding_fields(sb, cursor, end) {
            hlsl_emit_unsupported(e, g.span, "HLSL uniform layout cannot pad trailing block bytes")
            return false
        }
    }
    return true
}

/*
Emits every uniform buffer declaration.

Three shapes are possible: a buffer that uses the decomposed block
representation gets one cbuffer holding the block type, a plain struct buffer
gets a struct plus a cbuffer wrapping one instance of it, and everything else
becomes a cbuffer with a single field.

Inputs:

- `e`: emitter holding the prepared uniform buffers and their names.
*/
hlsl_emit_uniform_blocks :: proc(e: ^Hlsl_Emitter) {
    sb := e.sb
    // The block types come first, because the buffers embed them.
    hlsl_emit_block_declarations(e)
    if e.failed {
        return
    }
    for &ubo in e.ubos {
        if e.failed {
            return
        }
        // A buffer that needs the block layout holds one block field.
        if ubo.uses_block_repr {
            g := &e.m.globals[int(ubo.global)]
            fmt.sbprintf(sb, "cbuffer %s", ubo.block_name)
            if !hlsl_write_register_suffix(e, sb, ubo.global, 'b') {
                return
            }
            strings.write_string(sb, " {\n")
            fmt.sbprintf(sb, "    %s %s;\n", hlsl_block_type_name(e, g.ty), ubo.instance_name)
            strings.write_string(sb, "};\n\n")
            continue
        }
        // A plain struct buffer is wrapped in a named struct type.
        if ubo.is_struct {
            fmt.sbprintf(sb, "struct %s_type {{\n", ubo.block_name)
            if !hlsl_write_uniform_block_contents(e, sb, &ubo) {
                return
            }
            strings.write_string(sb, "};\n")
            fmt.sbprintf(sb, "cbuffer %s", ubo.block_name)
            if !hlsl_write_register_suffix(e, sb, ubo.global, 'b') {
                return
            }
            strings.write_string(sb, " {\n")
            fmt.sbprintf(sb, "    %s_type %s;\n", ubo.block_name, ubo.instance_name)
            strings.write_string(sb, "};\n\n")
        } else {
            fmt.sbprintf(sb, "cbuffer %s", ubo.block_name)
            if !hlsl_write_register_suffix(e, sb, ubo.global, 'b') {
                return
            }
            strings.write_string(sb, " {\n")
            if !hlsl_write_uniform_block_contents(e, sb, &ubo) {
                return
            }
            strings.write_string(sb, "};\n\n")
        }
    }
}

/*
Writes the ` : register(...)` suffix of the internal constants buffer.

The space part is only written when the internal buffer lives outside space 0,
which keeps flat D3D11 output short.

Inputs:

- `e`: emitter holding the internal buffer placement.
- `sb`: builder receiving the suffix.
*/
hlsl_write_internal_cbuffer_suffix :: proc(e: ^Hlsl_Emitter, sb: ^strings.Builder) {
    // The internal block is always a cbuffer at a known register.
    fmt.sbprintf(sb, " : register(b%d", e.internal_register)
    if e.internal_space != 0 {
        fmt.sbprintf(sb, ", space%d", e.internal_space)
    }
    strings.write_byte(sb, ')')
}

/*
Emits the internal constants buffer every shader carries.

The block holds the immediate words plus the vertex, instance and workgroup
builtins the wrapper reads instead of a push constant, laid out at the offsets
`oda_imm_word` and the entry wrapper expect.

Inputs:

- `e`: emitter holding the internal buffer placement.
*/
hlsl_emit_internal_immediates :: proc(e: ^Hlsl_Emitter) {
    sb := e.sb
    // The layout matches `oda_imm_word` and the builtin readers.
    strings.write_string(sb, "cbuffer oda_internal")
    hlsl_write_internal_cbuffer_suffix(e, sb)
    strings.write_string(sb, " {\n")
    // The immediate words occupy the first 64 bytes of the block.
    strings.write_string(sb, "    uint4 oda_immediate_data[4];\n")
    strings.write_string(sb, "    uint oda_first_vertex;\n")
    strings.write_string(sb, "    uint oda_first_instance;\n")
    strings.write_string(sb, "    uint2 oda_internal_pad0;\n")
    strings.write_string(sb, "    uint3 oda_num_workgroups;\n")
    strings.write_string(sb, "    uint oda_internal_pad1;\n")
    strings.write_string(sb, "};\n\n")
}

/*
Emits the module-scope declarations of the used resource globals.

Storage buffers become `ByteAddressBuffer` or `RWByteAddressBuffer`, images and
samplers become their HLSL resource type, and workgroup memory becomes a single
`groupshared uint` array when it is addressed by offset. Uniform buffers,
immediates and private globals are declared elsewhere.

Inputs:

- `e`: emitter holding the module, the scanned usage sets and the names.
*/
hlsl_emit_resource_globals :: proc(e: ^Hlsl_Emitter) {
    sb := e.sb
    for _, i in e.m.globals {
        gh := Ir_Global_Handle(i)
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
            if !hlsl_write_register_suffix(e, sb, gh, writable ? 'u' : 't') {
                return
            }
            strings.write_string(sb, ";\n")
        case .Handle:
            #partial switch inner in ir_type_get(e.m, g.ty).inner {
            case Ir_Image_Type:
                if inner.class == .External {
                    if !hlsl_emit_external_texture_global(e, gh) {
                        return
                    }
                    break
                }
                if !hlsl_write_image_type(e, sb, inner, g.span) {
                    return
                }
                strings.write_byte(sb, ' ')
                strings.write_string(sb, name)
                class: u8 = 't'
                if inner.class == .Storage && inner.access != .Read {
                    class = 'u'
                }
                if !hlsl_write_register_suffix(e, sb, gh, class) {
                    return
                }
                strings.write_string(sb, ";\n")
            case Ir_Sampler_Type:
                strings.write_string(sb, hlsl_write_sampler_state_type(inner.comparison))
                strings.write_byte(sb, ' ')
                strings.write_string(sb, name)
                if !hlsl_write_register_suffix(e, sb, gh, 's') {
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
            if !hlsl_write_type_decl(e, sb, g.ty, name) {
                return
            }
            strings.write_string(sb, ";\n")
        case .Ir_Function:
        }
    }
    if e.workgroup_flat && len(e.workgroup_offsets) > 0 {
        fmt.sbprintf(sb, "groupshared uint oda_wg_mem[%d];\n", e.workgroup_total_size / 4)
    }
    strings.write_byte(sb, '\n')
}

/*
Emits one `static const` per used module-scope constant.

Constants are declared at module scope so every function of the entry point can
read them.

Inputs:

- `e`: emitter holding the module and the used constants.
*/
hlsl_emit_named_constants :: proc(e: ^Hlsl_Emitter) {
    sb := e.sb
    for c, i in e.m.constants {
        ch := Ir_Const_Handle(i)
        if !e.used_constants[ch] {
            continue
        }
        name := e.constant_names[ch]
        strings.write_string(sb, "static const ")
        if !hlsl_write_type_decl(e, sb, c.ty, name) {
            return
        }
        strings.write_string(sb, " = ")
        // An unspellable value is reported by the constant writer.
        if !hlsl_write_const_value(e, sb, c.ty, c.value) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    // Keep what follows apart from the constants.
    if len(e.used_constants) > 0 {
        strings.write_byte(sb, '\n')
    }
}

/*
Emits one `static const` per used override with its default value.

An override default is either a constant or an expression. A scalar expression
that folds is written as a literal, which keeps non-finite values from reaching
the generated source; anything else is emitted as an expression, which HLSL
accepts in a module-scope initializer.

Inputs:

- `e`: emitter holding the module and the used overrides.
*/
hlsl_emit_override_constants :: proc(e: ^Hlsl_Emitter) {
    sb := e.sb
    has_any := false
    for o, i in e.m.overrides {
        oh := Ir_Override_Handle(i)
        if !e.used_overrides[oh] || e.failed {
            continue
        }
        has_any = true
        name := e.override_names[oh]
        strings.write_string(sb, "static const ")
        if !hlsl_write_type_decl(e, sb, o.ty, name) {
            return
        }
        strings.write_string(sb, " = ")
        // A constant default is written verbatim.
        if init_const, has := o.init_const.?; has {
            if !hlsl_write_const_value(e, sb, o.ty, init_const) {
                return
            }
        } else if init_expr, has_expr := o.init_expr.?; has_expr {
            shape, shape_ok := hlsl_get_type_shape(e.m, o.ty)
            // A scalar expression is folded so the emitted default is exact.
            if shape_ok && shape.kind == .Scalar {
                if value, eval_ok := hlsl_eval_const_scalar_expr(e.m, init_expr); eval_ok {
                    if shape.scalar == .F32 && !hlsl_scalar_value_is_finite(value) {
                        hlsl_emit_unsupported(
                            e,
                            o.span,
                            "HLSL cannot represent non-finite constants (NaN or infinity)",
                        )
                        return
                    }
                    hlsl_write_scalar_literal(sb, shape.scalar, value)
                } else {
                    save_sb := e.sb
                    e.sb = sb
                    old_fn := e.cur_fn
                    e.cur_fn = nil
                    hlsl_write_expr(e, init_expr)
                    e.cur_fn = old_fn
                    e.sb = save_sb
                    if e.failed {
                        return
                    }
                }
            } else {
                old_fn := e.cur_fn
                e.cur_fn = nil
                hlsl_write_expr(e, init_expr)
                e.cur_fn = old_fn
                if e.failed {
                    return
                }
            }
        } else {
            hlsl_emit_unsupported(
                e,
                o.span,
                // Without a default there is nothing HLSL could declare.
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

/*
Emits one `static` declaration per used private global.

A private global with a constant initializer is initialized at its declaration;
the remaining initializers run at the top of the generated entry wrapper through
`hlsl_emit_private_global_inits`.

Inputs:

- `e`: emitter holding the module, the private globals and the names.
*/
hlsl_emit_private_globals :: proc(e: ^Hlsl_Emitter) {
    sb := e.sb
    for g, i in e.m.globals {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] || g.address_space != .Private {
            continue
        }
        name := e.global_names[gh]
        // Private globals are file scope, so `static` keeps them internal.
        strings.write_string(sb, "static ")
        if !hlsl_write_type_decl(e, sb, g.ty, name) {
            return
        }
        if init_const, has := g.init.?; has {
            strings.write_string(sb, " = ")
            if !hlsl_write_const_value(e, sb, g.ty, init_const) {
                return
            }
        }
        strings.write_string(sb, ";\n")
    }
}

/*
Emits the runtime initializers of private globals at the entry point.

Only the globals whose initializer is an expression need this pass, because the
constant initializers already ran at their declaration.

Inputs:

- `e`: emitter holding the module, the private globals and the names.
*/
hlsl_emit_private_global_inits :: proc(e: ^Hlsl_Emitter) {
    sb := e.sb
    for g, i in e.m.globals {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] || g.address_space != .Private {
            continue
        }
        if _, has_const := g.init.?; has_const {
            continue
        }
        // Only expression initializers need the entry point pass.
        init_expr, has_expr := g.init_expr.?
        if !has_expr {
            continue
        }
        hlsl_write_indent_n(sb, 1)
        // The assignment reuses the name the declaration was given.
        strings.write_string(sb, e.global_names[gh])
        strings.write_string(sb, " = ")
        old_fn := e.cur_fn
        e.cur_fn = nil
        hlsl_write_expr(e, init_expr)
        e.cur_fn = old_fn
        strings.write_string(sb, ";\n")
        if e.failed {
            return
        }
    }
}

/*
Emits every struct type the shader uses.

The walk covers the required types the scan collected; a type that is not a
struct is written by the declaration writer of its own type kind.

Inputs:

- `e`: emitter holding the module and the required types.
*/
hlsl_emit_struct_declarations :: proc(e: ^Hlsl_Emitter) {
    // One walk state for the whole pass keeps emitted structs from repeating.
    state := make([]u8, len(e.m.types), context.temp_allocator)
    for ty in e.required_types {
        if int(ty) < len(e.m.types) {
            if _, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); is_struct {
                hlsl_emit_struct_type_rec(e, ty, state)
                if e.failed {
                    return
                }
            }
        }
    }
}

/*
Emits one struct declaration after the structs it embeds.

The state array guards both directions of the walk: a type already emitted is
skipped, and a type that is still open in the recursion is a cycle HLSL cannot
declare.

Inputs:

- `e`: emitter holding the module and the struct names.
- `ty`: struct type to declare.
- `state`: per-type walk state (0 unvisited, 1 in progress, 2 emitted).
*/
hlsl_emit_struct_type_rec :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle, state: []u8) {
    if e.failed || int(ty) >= len(e.m.types) {
        return
    }
    // Already declared.
    if state[int(ty)] == 2 {
        return
    }
    // Still open, so the struct embeds itself.
    if state[int(ty)] == 1 {
        hlsl_emit_error(
            e,
            ir_type_get(e.m, ty).span,
            "recursive struct types are not supported in HLSL",
        )
        return
    }
    t := ir_type_get(e.m, ty)
    st, is_struct := t.inner.(Ir_Struct_Type)
    if !is_struct {
        return
    }
    state[int(ty)] = 1
    for member in st.members {
        hlsl_emit_struct_dependency(e, member.ty, state)
        if e.failed {
            return
        }
    }
    state[int(ty)] = 2
    // Members are declared first, so they can be named here.
    hlsl_ensure_struct_names(e, ty)
    sb := e.sb
    fmt.sbprintf(sb, "struct %s {{\n", e.struct_names[ty])
    for member, i in st.members {
        strings.write_string(sb, "    ")
        field_name := hlsl_struct_field_name(e, ty, i)
        if !hlsl_write_matrix_aware_decl(e, sb, member.ty, field_name) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    strings.write_string(sb, "};\n\n")
}

/*
Declares the struct types that one member type depends on.

Arrays and pointers are unwrapped, so a member whose type is a struct, or an
aggregate of structs, is declared before the struct that embeds it.

Inputs:

- `e`: emitter holding the module.
- `ty`: member type whose dependencies are declared.
- `state`: per-type walk state shared with the struct emitter.
*/
hlsl_emit_struct_dependency :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle, state: []u8) {
    if int(ty) >= len(e.m.types) {
        return
    }
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Struct_Type:
        hlsl_emit_struct_type_rec(e, ty, state)
    case Ir_Array_Type:
        hlsl_emit_struct_dependency(e, inner.base, state)
    // Arrays and pointers are unwrapped until a struct is reached.
    case Ir_Pointer_Type:
        hlsl_emit_struct_dependency(e, inner.base, state)
    }
}

/*
Emits every module-scope declaration of the shader in a fixed order.

Structs come first, then the external texture helpers, the internal constants
buffer, the named constants and overrides, the uniform buffers, the resource
globals, the private globals and finally the entry point IO structs. Emission
stops as soon as a diagnostic was recorded.

Inputs:

- `e`: emitter holding the prepared declarations.
*/
hlsl_emit_preamble_declarations :: proc(e: ^Hlsl_Emitter) {
    sb := e.sb
    // Structs come first, because every later declaration may name them.
    hlsl_emit_struct_declarations(e)
    if e.failed {
        return
    }
    // External texture helpers and the internal block they read.
    hlsl_emit_external_texture_declarations(e)
    if e.failed {
        return
    }
    hlsl_emit_internal_immediates(e)
    if e.failed {
        return
    }
    hlsl_emit_named_constants(e)
    if e.failed {
        return
    }
    hlsl_emit_override_constants(e)
    if e.failed {
        return
    }
    hlsl_emit_uniform_blocks(e)
    if e.failed {
        return
    }
    hlsl_emit_resource_globals(e)
    if e.failed {
        return
    }
    hlsl_emit_private_globals(e)
    if e.failed {
        return
    }
    // The entry point IO structs come last; nothing else names them.
    hlsl_emit_entry_io_structs(e)
    if e.failed {
        return
    }
    strings.write_byte(sb, '\n')
}

/*
Returns the sidecar spelling of a shader stage.

Inputs:

- `stage`: stage to name.

Returns:

- The lowercase stage name the sidecar parser expects, or `unknown` for a stage
  without one.
*/
hlsl_stage_sidecar_name :: proc(stage: Ir_Shader_Stage) -> string {
    switch stage {
    case .Vertex:
        // The names match what the sidecar parser expects.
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

/*
Returns the sidecar suffix of a shader model.

Inputs:

- `model`: shader model to name.

Returns:

- The `major_minor` spelling, for example `6_2`.
*/
hlsl_shader_model_suffix :: proc(model: Hlsl_Shader_Model) -> string {
    // One entry per model the backend can select.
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

/*
Builds the Shader Model profile of the entry point.

Inputs:

- `stage`: entry point stage, which decides the profile prefix.
- `model`: shader model the shader is compiled for.

Returns:

- The profile name, for example `ps_6_2`, or `lib_<model>` for task, mesh and
  ray tracing stages.
*/
hlsl_profile_name :: proc(stage: Ir_Shader_Stage, model: Hlsl_Shader_Model) -> string {
    // The prefix selects the stage the compiler builds.
    prefix := "vs"
    switch stage {
    case .Vertex:
        prefix = "vs"
    case .Fragment:
        prefix = "ps"
    case .Compute:
        prefix = "cs"
    // Task, mesh and ray tracing shaders compile as a library.
    case .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        prefix = "lib"
    }
    return fmt.aprintf(
        "%s_%s",
        prefix,
        hlsl_shader_model_suffix(model),
        allocator = context.temp_allocator,
    )
}

/*
Collects the input sidecar entries of one entry point input.

A value bound through `@location` becomes one entry; a struct input is walked
member by member. Matrices and aggregates have no single component mask and
contribute nothing, and a builtin has no input layout at all.

Inputs:

- `sb`: builder of the sidecar; unused, kept for the symmetric signature.
- `e`: emitter holding the module.
- `ty`: type of the input value or struct.
- `binding`: binding of the input, if it has one.
- `entries`: list the collected entries are appended to.
*/
hlsl_append_input_sidecar :: proc(
    sb: ^strings.Builder,
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    entries: ^[dynamic]Hlsl_Input_Sidecar_Entry,
) {
    // A bound value contributes one entry; a struct is walked instead.
    if b, has := binding.?; has {
        if loc, is_loc := b.(Ir_Io_Location); is_loc {
            shape, shape_ok := hlsl_get_type_shape(e.m, ty)
            // Matrices and aggregates have no single component mask.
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
            // A scalar reads one component, a vector reads its whole width.
            mask := 1
            if shape.kind == .Vector {
                mask = (1 << uint(shape.size)) - 1
            }
            append(entries, Hlsl_Input_Sidecar_Entry {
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
    if st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); is_struct {
        for member in st.members {
            hlsl_append_input_sidecar(sb, e, member.ty, member.binding, entries)
        }
    }
}

/*
One input sidecar entry of a vertex shader.

Entries describe the input layout the consumer needs: the shader location, the
component type letter and the mask of components the input reads.
*/
Hlsl_Input_Sidecar_Entry :: struct {
    // Shader location the entry was bound to.
    location:  u32,
    // Component type letter: `f`, `s` or `u`.
    component: string,
    // Bit mask of the components the input reads.
    mask:      int,
}

/*
Returns the sidecar spelling of an HLSL compiler selection.

Inputs:

- `compiler`: compiler to name.

Returns:

- The compiler name the sidecar parser expects.
*/
hlsl_compiler_sidecar_name :: proc(compiler: Hlsl_Compiler) -> string {
    // The names match what the sidecar parser expects.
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

/*
Builds the binding sidecar text of one shader variant.

The sidecar lists the stage, entry point, profile and compiler, the internal
constants placement, the immediate block, the workgroup size, the builtin flags,
the external texture placement, the unique resource registers, the vertex input
layout and one line of binding metadata per assigned resource.

Inputs:

- `e`: emitter holding the prepared bindings, options and entry point.

Returns:

- The complete sidecar text, allocated with the temporary allocator.
*/
hlsl_build_binding_sidecar :: proc(e: ^Hlsl_Emitter) -> string {
    sb := strings.builder_make(context.temp_allocator)
    if e.options.binding_spaces {
        strings.write_string(&sb, HLSL_SIDECAR_HEADER)
    } else {
        strings.write_string(&sb, "# oda dxbc bindings v2")
    }
    strings.write_byte(&sb, '\n')
    fmt.sbprintf(&sb, "stage %s\n", hlsl_stage_sidecar_name(e.ep.stage))
    fmt.sbprintf(&sb, "entry %s\n", e.ep.name)
    fmt.sbprintf(&sb, "hlsl_entry oda_main\n")
    fmt.sbprintf(&sb, "profile %s\n", hlsl_profile_name(e.ep.stage, e.options.shader_model))
    fmt.sbprintf(&sb, "compiler %s\n", hlsl_compiler_sidecar_name(e.options.compiler))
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
        entries: [dynamic]Hlsl_Input_Sidecar_Entry
        entries.allocator = context.temp_allocator
        for arg in e.entry_fn.arguments {
            hlsl_append_input_sidecar(&sb, e, arg.ty, arg.binding, &entries)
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
