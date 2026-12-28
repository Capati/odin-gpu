#+build windows, linux, js
#+vet explicit-allocators
package gpu

/*
JS/GLES bind group validation helpers.

These adapters bridge GLES bind group and layout implementations into the
shared core validation rules for dynamic offsets, layout equivalence and
pipeline bind-group slots.
*/

/*
Reports whether two GLES bind group layout implementations are equivalent.

Inputs:

- `a`: First GLES layout implementation, or `nil`.
- `b`: Second GLES layout implementation, or `nil`.

Returns:

- `true` when both are the same object or their core layouts are equivalent.

Note:

- A `nil` implementation matches only another `nil` implementation, or itself.
*/
@(require_results)
gl_bind_group_layout_equivalent_impls :: proc(a, b: ^GL_Bind_Group_Layout_Impl) -> bool {
    // Missing layouts compare by identity only.
    if a == nil || b == nil {
        return a == b
    }
    // Both layouts exist: compare their shared core layout headers.
    return _bind_group_layout_equivalent(&a.base, &b.base)
}

/*
Validates a bind group and its dynamic offsets for a GLES pipeline set call.

Inputs:

- `device`: Device used to report validation errors.
- `device_impl`: Resolved GLES device implementation supplying limits.
- `group`: Public bind group handle to bind; `{}` is the null group.
- `group_index`: Pipeline slot the bind group will occupy.
- `offsets`: Dynamic offsets supplied for the bind call.

Returns:

- The resolved GLES bind group implementation, or `nil` for a null group, and
  whether validation passed.

Note:

- A live bind group's referenced buffers, textures and samplers must still be
  alive, and every dynamic offset must align and stay within its buffer.
*/
@(require_results)
gl_validate_bind_group_set :: proc(
    device: Device,
    device_impl: ^GL_Device_Impl,
    group: Bind_Group,
    group_index: u32,
    offsets: []u32,
    loc := #caller_location,
) -> (
    group_impl: ^GL_Bind_Group_Impl,
    ok: bool,
) {
    limits := device_impl.limits
    // The target slot must fit the device's bind group limit.
    if !_bind_group_index_validate(device, group_index, loc) {
        return nil, false
    }
    // A null group is valid only without dynamic offsets.
    if group == {} {
        if !_bind_group_dynamic_offset_count_validate(device, 0, len(offsets), true, loc) {
            return nil, false
        }
        return nil, true
    }
    // Resolve the live bind group implementation.
    group_impl, ok = gl_lookup_bind_group(device, group, loc)
    if !ok {
        return nil, false
    }
    // A live group needs exactly one offset per dynamic binding.
    if !_bind_group_dynamic_offset_count_validate(
        device,
        int(group_impl.dynamic_binding_count),
        len(offsets),
        false,
        loc,
    ) {
        return nil, false
    }
    // Every referenced native resource must still be alive.
    for entry in group_impl.entries {
        switch raw in entry.raw {
        case GL_Raw_Buffer_Binding:
            if raw.buffer == {} || raw.buffer_impl == nil || raw.buffer_impl.destroyed {
                gpu_report_validation_error(
                    device,
                    "bind group references a destroyed buffer",
                    loc,
                )
                return nil, false
            }
        case GL_Raw_Texture_Binding:
            if raw.texture == {} || raw.texture_impl == nil || raw.texture_impl.destroyed {
                gpu_report_validation_error(
                    device,
                    "bind group references a destroyed texture",
                    loc,
                )
                return nil, false
            }
        case GL_Raw_Sampler_Binding:
            if raw.sampler == {} || raw.sampler_impl == nil {
                gpu_report_validation_error(device, "bind group references a dead sampler", loc)
                return nil, false
            }
        }
    }
    // Walk dynamic buffer bindings in entry order and validate each offset.
    dyn_index := 0
    for entry in group_impl.entries {
        raw, is_buffer := entry.raw.(GL_Raw_Buffer_Binding)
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
        // Fall back to the device's uniform alignment when the entry has none.
        alignment := raw.alignment
        if alignment == 0 {
            alignment = u64(limits.min_uniform_buffer_offset_alignment)
        }
        // Validate alignment and that offset + bound size stays within the buffer.
        if !_bind_group_dynamic_offset_validate(
            device,
            alignment,
            raw.offset,
            raw.size,
            raw.buffer_impl.visible_size,
            offsets[dyn_index],
            loc,
        ) {
            return nil, false
        }
        dyn_index += 1
    }
    return group_impl, true
}

/*
Validates the bind groups bound for a GLES pipeline layout.

Inputs:

- `device`: Device used to report validation errors.
- `layout`: Resolved GLES pipeline layout, or `nil`.
- `bound_groups`: Bind group handles bound for each pipeline slot.

Returns:

- `true` when every required slot has an equivalent live bind group.

Note:

- Empty required layouts skip their slot; null groups are rejected when the
  required layout has entries.
*/
@(require_results)
gl_pipeline_bind_groups_validate :: proc(
    device: Device,
    layout: ^GL_Pipeline_Layout_Impl,
    bound_groups: [MAX_BIND_GROUPS]Bind_Group,
    loc := #caller_location,
) -> bool {
    // No layout means no bind group requirements.
    if layout == nil {
        return true
    }
    // Check each pipeline slot whose child layout was declared.
    for index in 0 ..< layout.bind_group_layout_count {
        child := layout.bind_group_layouts[index]
        if child == {} {
            continue
        }
        child_impl := gl_bind_group_layout_get_impl(child, loc)
        // An empty child layout leaves its slot optional.
        if len(child_impl.entries) == 0 {
            continue
        }
        group := bound_groups[index]
        // A required slot with no bound group is reported by the shared helper.
        if group == {} {
            return _pipeline_bind_group_slot_validate(
                device,
                &child_impl.base,
                group,
                nil,
                loc,
            )
        }
        // Resolve the bound group and compare its layout against the requirement.
        group_impl, ok := gl_lookup_bind_group(device, group, loc)
        if !ok {
            return false
        }
        if !_pipeline_bind_group_slot_validate(
            device,
            &child_impl.base,
            group,
            &group_impl.layout_impl.base,
            loc,
        ) {
            return false
        }
    }
    return true
}

/*
Validates that bound texture views can be sampled or written by the GL context.

Inputs:

- `device`: Device used to report validation errors.
- `layout`: Resolved GLES pipeline layout.
- `bound_groups`: Bind group handles bound for each pipeline slot.

Returns:

- `true` when every bound sampled or storage texture view can be expressed.

Note:

- Bind groups stay creatable for WebGPU usage-tracking parity; a view whose
  selector cannot be represented fails when a draw or dispatch would sample it.
*/
@(require_results)
gl_bound_groups_texture_selectors_valid :: proc(
    device: Device,
    layout: ^GL_Pipeline_Layout_Impl,
    bound_groups: [MAX_BIND_GROUPS]Bind_Group,
    loc := #caller_location,
) -> bool {
    if layout == nil {
        return true
    }
    limit := min(u32(layout.bind_group_layout_count), u32(MAX_BIND_GROUPS))
    for group_index in 0 ..< limit {
        group := bound_groups[group_index]
        if group == {} {
            continue
        }
        group_impl, ok := gl_lookup_bind_group(device, group, loc)
        if !ok {
            return false
        }
        for entry in group_impl.entries {
            raw, is_texture := entry.raw.(GL_Raw_Texture_Binding)
            if !is_texture || raw.view_impl == nil || raw.texture_impl == nil {
                continue
            }
            switch entry.kind {
            case .Texture:
                if raw.view_impl.selector.layer_start != 0 {
                    gpu_report_validation_error(
                        device,
                        "sampled texture views with a non-zero base array layer are not supported by the GL backend",
                        loc,
                    )
                    return false
                }
                if !gl_sampled_texture_view_supported(raw.texture_impl, raw.view_impl) {
                    gpu_report_validation_error(
                        device,
                        "sampled texture view subresource range is not supported by the GL backend",
                        loc,
                    )
                    return false
                }
            case .Storage_Texture:
                if !gl_storage_texture_view_supported(raw.texture_impl, raw.view_impl) {
                    gpu_report_validation_error(
                        device,
                        "storage texture view subresource range is not supported by the GL backend",
                        loc,
                    )
                    return false
                }
            case .Uniform_Buffer, .Storage_Buffer, .Sampler:
            }
        }
    }
    return true
}
