#+build js
#+vet explicit-allocators
package gpu

@(require_results)
gles_bind_group_layout_equivalent_impls :: proc(a, b: ^Gles_Bind_Group_Layout_Impl) -> bool {
    if a == b {
        return true
    }
    if a == nil || b == nil || len(a.entries) != len(b.entries) {
        return false
    }
    for binding, a_entry in a.entries {
        b_entry, found := b.entries[binding]
        if !found {
            return false
        }
        if a_entry.visibility != b_entry.visibility || a_entry.count != b_entry.count {
            return false
        }
        switch ta in a_entry.type {
        case Buffer_Binding_Layout:
            tb, ok := b_entry.type.(Buffer_Binding_Layout)
            if !ok || ta != tb {
                return false
            }
        case Texture_Binding_Layout:
            tb, ok := b_entry.type.(Texture_Binding_Layout)
            if !ok || ta != tb {
                return false
            }
        case Sampler_Binding_Layout:
            tb, ok := b_entry.type.(Sampler_Binding_Layout)
            if !ok || ta != tb {
                return false
            }
        case Storage_Texture_Binding_Layout:
            tb, ok := b_entry.type.(Storage_Texture_Binding_Layout)
            if !ok || ta != tb {
                return false
            }
        case Acceleration_Structure_Binding_Layout:
            tb, ok := b_entry.type.(Acceleration_Structure_Binding_Layout)
            if !ok || ta != tb {
                return false
            }
        case External_Texture_Binding_Layout:
            tb, ok := b_entry.type.(External_Texture_Binding_Layout)
            if !ok || ta != tb {
                return false
            }
        case:
            return false
        }
    }
    return true
}

@(require_results)
gles_validate_bind_group_set :: proc(
    device: Device,
    device_impl: ^Gles_Device_Impl,
    group: Bind_Group,
    group_index: u32,
    offsets: []u32,
    loc := #caller_location,
) -> (
    group_impl: ^Gles_Bind_Group_Impl,
    ok: bool,
) {
    limits := device_impl.limits
    if group_index >= MAX_BIND_GROUPS || group_index >= limits.max_bind_groups {
        gpu_report_validation_error(device, "bind group index exceeds max_bind_groups", loc)
        return nil, false
    }
    if group == {} {
        if len(offsets) != 0 {
            gpu_report_validation_error(
                device,
                "a null bind group cannot have dynamic offsets",
                loc,
            )
            return nil, false
        }
        return nil, true
    }
    group_impl, ok = gles_lookup_bind_group(device, group, loc)
    if !ok {
        return nil, false
    }
    if len(offsets) != int(group_impl.dynamic_binding_count) {
        gpu_report_validation_error(
            device,
            "dynamic offset count does not match the bind group",
            loc,
        )
        return nil, false
    }
    for entry in group_impl.entries {
        switch raw in entry.raw {
        case Gles_Raw_Buffer_Binding:
            if raw.buffer == {} || raw.buffer_impl == nil || raw.buffer_impl.destroyed {
                gpu_report_validation_error(
                    device,
                    "bind group references a destroyed buffer",
                    loc,
                )
                return nil, false
            }
        case Gles_Raw_Texture_Binding:
            if raw.texture == {} || raw.texture_impl == nil || raw.texture_impl.destroyed {
                gpu_report_validation_error(
                    device,
                    "bind group references a destroyed texture",
                    loc,
                )
                return nil, false
            }
        case Gles_Raw_Sampler_Binding:
            if raw.sampler == {} || raw.sampler_impl == nil {
                gpu_report_validation_error(device, "bind group references a dead sampler", loc)
                return nil, false
            }
        }
    }
    // Walk dynamic buffer bindings in entry order and validate each offset.
    dyn_index := 0
    for entry in group_impl.entries {
        raw, is_buffer := entry.raw.(Gles_Raw_Buffer_Binding)
        if !is_buffer || !raw.is_dynamic {
            continue
        }
        // Defensive check: the count rule above should already guarantee this.
        if dyn_index >= len(offsets) {
            gpu_report_validation_error(
                device,
                "dynamic offset count does not match the bind group",
                loc,
            )
            return nil, false
        }
        offset := u64(offsets[dyn_index])
        dyn_index += 1
        alignment := raw.alignment
        if alignment == 0 {
            alignment = u64(limits.min_uniform_buffer_offset_alignment)
        }
        if alignment > 0 && offset % alignment != 0 {
            gpu_report_validation_error(device, "dynamic offset is not aligned", loc)
            return nil, false
        }
        visible := raw.buffer_impl.visible_size
        end := u128(raw.offset) + u128(offset) + u128(raw.size)
        if end > u128(visible) {
            gpu_report_validation_error(
                device,
                "dynamic offset pushes the binding past the buffer",
                loc,
            )
            return nil, false
        }
    }
    return group_impl, true
}

@(require_results)
gles_pipeline_bind_groups_validate :: proc(
    device: Device,
    layout: ^Gles_Pipeline_Layout_Impl,
    bound_groups: [MAX_BIND_GROUPS]Bind_Group,
    loc := #caller_location,
) -> bool {
    if layout == nil {
        return true
    }
    for index in 0 ..< layout.bind_group_layout_count {
        child := layout.bind_group_layouts[index]
        if child == {} {
            continue
        }
        child_impl := gles_bind_group_layout_get_impl(child, loc)
        if len(child_impl.entries) == 0 {
            continue
        }
        group := bound_groups[index]
        if group == {} {
            gpu_report_validation_error(
                device,
                "pipeline layout requires a bind group in this slot",
                loc,
            )
            return false
        }
        group_impl, ok := gles_lookup_bind_group(device, group, loc)
        if !ok {
            return false
        }
        if !gles_bind_group_layout_equivalent_impls(group_impl.layout_impl, child_impl) {
            gpu_report_validation_error(
                device,
                "bound bind group is incompatible with the pipeline layout",
                loc,
            )
            return false
        }
    }
    return true
}
