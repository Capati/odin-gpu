#+vet explicit-allocators
package gpu

/*
Bind group creation and lifetime.

A `Bind_Group` binds concrete resources to the entries of a
`Bind_Group_Layout`. Core validates layout compatibility, resource kinds,
binding numbers, array shapes and resource metadata before the selected backend
resolves native handles and records tracker usage.
*/

// Handle to a binding group.
//
// A `Bind_Group` represents the set of resources bound to the bindings
// described by a `Bind_Group_Layout`. It can be created with
// `device_create_bind_group`, and its entries must match the layout's entries.
//
// A `Bind_Group` can be bound to a `Render_Pass` with
// `render_pass_set_bind_group`, to a `Compute_Pass` with
// `compute_pass_set_bind_group`, or recorded into a `Render_Bundle_Encoder`
// with `render_bundle_encoder_set_bind_group`.
//
// Corresponds to [WebGPU
// `GPUBindGroup`](https://gpuweb.github.io/gpuweb/#gpubindgroup).
Bind_Group :: distinct Handle

// Describes the segment of a buffer to bind.
//
// Corresponds to [WebGPU `GPUBufferBinding`](
// https://gpuweb.github.io/gpuweb/#dictdef-gpubufferbinding).
Buffer_Binding :: struct {
    // The buffer to bind.
    buffer: Buffer,
    // Base offset of the buffer, in bytes.
    //
    // If the `has_dynamic_offset` field of this buffer's layout entry is
    // `true`, the offset here will be added to the dynamic offset passed to
    // `render_pass_set_bind_group`, `compute_pass_set_bind_group` or
    // `render_bundle_encoder_set_bind_group`.
    //
    // If the buffer was created with `Uniform` usage, then this offset must be
    // a multiple of `min_uniform_buffer_offset_alignment` limit.
    //
    // If the buffer was created with `Storage` usage, then this offset must be
    // a multiple of `min_storage_buffer_offset_alignment` limit.
    offset: u64,
    // Size of the binding in bytes, or `WHOLE_SIZE` for using the rest of the
    // buffer. A size of `0` is rejected.
    size:   u64,
}

// A single buffer. The layout entry must not be an array.
Buffer_Binding_Resource :: Buffer_Binding

// An array of buffers. The layout entry must be an array and
// `Buffer_Binding_Array` must be enabled.
Buffer_Binding_Array_Resource :: []Buffer_Binding

// A single sampler. The layout entry must not be an array.
Sampler_Binding_Resource :: Sampler

// An array of samplers. The layout entry must be an array and
// `Texture_Binding_Array` must be enabled.
Sampler_Binding_Array_Resource :: []Sampler

// A single sampled or storage texture view. The layout entry must not be an
// array.
Texture_View_Binding_Resource :: Texture_View

// An array of texture views. The layout entry must be an array and
// `Texture_Binding_Array` must be enabled.
Texture_View_Binding_Array_Resource :: []Texture_View

// A single external texture. The layout entry must be an
// `External_Texture_Binding_Layout`.
External_Texture_Binding_Resource :: External_Texture

// A single acceleration structure. The layout entry must not be an array.
Acceleration_Structure_Binding_Resource :: Tlas

// An array of acceleration structures. The layout entry must be an array and
// `Acceleration_Structure_Binding_Array` must be enabled.
Acceleration_Structure_Binding_Array_Resource :: []Tlas

// Resource to be bound by a `Bind_Group` for use with a pipeline.
//
// The pipeline’s `Bind_Group_Layout` must contain a matching `Binding_Type`.
//
// Corresponds to [WebGPU `GPUBindingResource`](
// https://gpuweb.github.io/gpuweb/#typedefdef-gpubindingresource).
Binding_Resource :: union {
    Buffer_Binding_Resource,
    Buffer_Binding_Array_Resource,
    Sampler_Binding_Resource,
    Sampler_Binding_Array_Resource,
    Texture_View_Binding_Resource,
    Texture_View_Binding_Array_Resource,
    External_Texture_Binding_Resource,
    Acceleration_Structure_Binding_Resource,
    Acceleration_Structure_Binding_Array_Resource,
}

// An element of a `Bind_Group_Descriptor`, consisting of a bindable resource
// and the slot to bind it to.
//
// Corresponds to [WebGPU `GPUBindGroupEntry`](
// https://gpuweb.github.io/gpuweb/#dictdef-gpubindgroupentry).
Bind_Group_Entry :: struct {
    // Slot for which binding provides resource. Corresponds to an entry of the
    // same binding index in the `Bind_Group_Layout_Descriptor`.
    binding:  u32,
    // Resource to attach to the binding.
    resource: Binding_Resource,
}

// Describes a group of bindings and the resources to be bound.
//
// For use with `device_create_bind_group`.
//
// Corresponds to [WebGPU `GPUBindGroupDescriptor`](
// https://gpuweb.github.io/gpuweb/#dictdef-gpubindgroupdescriptor).
Bind_Group_Descriptor :: struct {
    // Debug label of the bind group.
    label:   string,
    // The `Bind_Group_Layout` that corresponds to this bind group.
    layout:  Bind_Group_Layout,
    // The resources to bind to this bind group. Must contain one entry per
    // binding declared by `layout`, each with the declared binding index.
    entries: []Bind_Group_Entry,
}

/*
Creates a new `Bind_Group`.

The descriptor must provide exactly one entry for every binding declared by
`descriptor.layout`; entry kinds, binding arrays and resource properties are
validated against that layout before the backend builds native bindings.

Inputs:

- `device`: Device that will own the bind group.
- `descriptor`: Label, bind group layout and resource entries.

Returns:

- The new `Bind_Group`, or `{}` when validation or creation fails.

Note:

- Buffer, sampler and texture-view resources must be live and owned by `device`
  with properties compatible with their layout entries.
*/
device_create_bind_group :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> Bind_Group {
    api := _device_get_device_api_impl(device, loc)

    // Resolve the layout through the safe lookup so stale, released or foreign
    // handles fail validation before any resource entries are inspected.
    valid := gpu_validate(
        device,
        descriptor.layout != {} && descriptor.layout.device != nil,
        "bind group layout is not a live layout",
        loc,
    )
    if !valid {
        return {}
    }
    valid &= gpu_validate(
        device,
        descriptor.layout.device == device,
        "bind group layout belongs to another device",
        loc,
    )
    layout_impl := _bind_group_layout_get_impl(descriptor.layout, loc)
    if layout_impl == nil {
        gpu_report_validation_error(device, "bind group layout has been released", loc)
        return {}
    }
    valid &= gpu_validate(
        device,
        layout_impl.device == device,
        "bind group layout belongs to another device",
        loc,
    )
    valid &= _bind_group_entry_count_validate(
        device,
        len(descriptor.entries),
        len(layout_impl.entries),
        loc,
    )

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    // Track binding numbers on the temp allocator; descriptors are small and
    // this avoids a map allocation per create.
    seen_bindings := make([dynamic]u32, 0, len(descriptor.entries), ta)

    // Walk descriptor entries once, matching each to its layout entry and
    // validating the concrete resource metadata.
    for entry in descriptor.entries {
        layout_entry, found, binding_ok := _bind_group_entry_binding_validate(
            device,
            layout_impl.entries,
            entry.binding,
            &seen_bindings,
            loc,
        )
        if !binding_ok {
            valid = false
        }
        if !found {
            continue
        }

        #partial switch resource in entry.resource {
        case Buffer_Binding, []Buffer_Binding:
            layout, is_buffer := layout_entry.type.(Buffer_Binding_Layout)
            if !is_buffer {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            // Normalize single and array resource forms before enforcing the
            // layout's array shape.
            bindings: []Buffer_Binding
            is_array_resource: bool
            #partial switch v in resource {
            case Buffer_Binding:
                bindings = []Buffer_Binding{v}
            case []Buffer_Binding:
                bindings = v
                is_array_resource = true
            }
            if !_bind_group_entry_array_count_validate(
                device,
                layout_entry.count,
                len(bindings),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            // Resolve every buffer through shared metadata so stale, destroyed
            // and foreign handles report validation errors.
            for binding in bindings {
                buffer_impl := _buffer_lookup_internal_impl(binding.buffer, loc)
                if buffer_impl == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer is not a live buffer",
                        loc,
                    )
                    valid = false
                    continue
                }
                if buffer_impl.destroyed {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer has been destroyed",
                        loc,
                    )
                    valid = false
                    continue
                }
                if buffer_impl.device != device {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer belongs to another device",
                        loc,
                    )
                    valid = false
                    continue
                }
                if _, buffer_ok := _bind_group_buffer_binding_validate(
                    device,
                    layout,
                    binding,
                    buffer_impl.visible_size,
                    buffer_impl.public_usage,
                    loc,
                ); !buffer_ok {
                    valid = false
                }
            }

        case Sampler, []Sampler:
            layout, is_sampler := layout_entry.type.(Sampler_Binding_Layout)
            if !is_sampler {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            // Normalize single and array resource forms, then check the
            // sampler's comparison/filtering mode against the layout entry.
            samplers: []Sampler
            is_array_resource: bool
            #partial switch v in resource {
            case Sampler:
                samplers = []Sampler{v}
            case []Sampler:
                samplers = v
                is_array_resource = true
            }
            if !_bind_group_entry_array_count_validate(
                device,
                layout_entry.count,
                len(samplers),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            // Resolve every sampler through shared metadata; the handle body is
            // checked for device ownership before the metadata probe.
            for sampler in samplers {
                if sampler == {} || sampler.device == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group sampler is not a live sampler",
                        loc,
                    )
                    valid = false
                    continue
                }
                if sampler.device != device {
                    gpu_report_validation_error(
                        device,
                        "bind group sampler belongs to another device",
                        loc,
                    )
                    valid = false
                    continue
                }
                sampler_impl := _sampler_lookup_internal_impl(sampler, loc)
                if sampler_impl == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group sampler is not a live sampler",
                        loc,
                    )
                    valid = false
                    continue
                }
                if sampler_impl.destroyed {
                    gpu_report_validation_error(
                        device,
                        "bind group sampler has been destroyed",
                        loc,
                    )
                    valid = false
                    continue
                }
                if !_bind_group_sampler_entry_validate(
                    device,
                    layout,
                    sampler_impl.comparison,
                    sampler_impl.filtering,
                    loc,
                ) {
                    valid = false
                }
            }

        case Texture_View, []Texture_View:
            _, is_texture := layout_entry.type.(Texture_Binding_Layout)
            _, is_storage := layout_entry.type.(Storage_Texture_Binding_Layout)
            if !is_texture && !is_storage {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            // Normalize single and array resource forms; both sampled and
            // storage texture layouts accept texture views.
            views: []Texture_View
            is_array_resource: bool
            #partial switch v in resource {
            case Texture_View:
                views = []Texture_View{v}
            case []Texture_View:
                views = v
                is_array_resource = true
            }
            if !_bind_group_entry_array_count_validate(
                device,
                layout_entry.count,
                len(views),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            // Resolve each view and its parent texture through shared metadata
            // so stale, destroyed and foreign handles are rejected in core.
            for view in views {
                view_impl := _texture_view_lookup_internal_impl(view, loc)
                if view_impl == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group texture view is not a live texture view",
                        loc,
                    )
                    valid = false
                    continue
                }
                if view_impl.device != device {
                    gpu_report_validation_error(
                        device,
                        "bind group texture view belongs to another device",
                        loc,
                    )
                    valid = false
                    continue
                }
                tex_impl := _texture_lookup_internal_impl(view_impl.texture, loc)
                if tex_impl == nil || tex_impl.destroyed {
                    gpu_report_validation_error(
                        device,
                        "bind group texture view references a destroyed texture",
                        loc,
                    )
                    valid = false
                    continue
                }
                if tex_impl.device != device {
                    gpu_report_validation_error(
                        device,
                        "bind group texture view belongs to another device",
                        loc,
                    )
                    valid = false
                    continue
                }
                if !_bind_group_texture_binding_validate(
                    device,
                    layout_entry.type,
                    view_impl,
                    tex_impl.desc.usage,
                    tex_impl.sample_count,
                    loc,
                ) {
                    valid = false
                }
            }

        case External_Texture:
            _, is_external := layout_entry.type.(External_Texture_Binding_Layout)
            if !is_external {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            if layout_entry.count != 0 {
                valid = gpu_validate(
                    device,
                    false,
                    "external texture bindings cannot be arrays",
                    loc,
                )
            }
            if resource == {} || resource.device == nil {
                gpu_report_validation_error(device, "external texture binding is invalid", loc)
                valid = false
                continue
            }
            if resource.device != device {
                gpu_report_validation_error(
                    device,
                    "external texture belongs to another device",
                    loc,
                )
                valid = false
                continue
            }
            // Resolve shared external-texture metadata so released and
            // destroyed handles are rejected before dispatch.
            ext_impl := _external_texture_lookup_internal_impl(resource, loc)
            if ext_impl == nil {
                gpu_report_validation_error(
                    device,
                    "external texture binding is not a live external texture",
                    loc,
                )
                valid = false
                continue
            }
            if ext_impl.destroyed {
                gpu_report_validation_error(
                    device,
                    "external texture binding has been destroyed",
                    loc,
                )
                valid = false
            }

        case Tlas, []Tlas:
            _, is_acceleration := layout_entry.type.(Acceleration_Structure_Binding_Layout)
            if !is_acceleration {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            // Normalize single and array acceleration-structure resources
            // before checking the layout's array shape.
            tlases: []Tlas
            is_array_resource: bool
            #partial switch v in resource {
            case Tlas:
                tlases = []Tlas{v}
            case []Tlas:
                tlases = v
                is_array_resource = true
            }
            if !_bind_group_entry_array_count_validate(
                device,
                layout_entry.count,
                len(tlases),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            for tlas in tlases {
                if tlas == {} || tlas.device == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group TLAS is not a live acceleration structure",
                        loc,
                    )
                    valid = false
                    continue
                }
                if tlas.device != device {
                    gpu_report_validation_error(
                        device,
                        "bind group TLAS belongs to another device",
                        loc,
                    )
                    valid = false
                    continue
                }
                // Resolve shared TLAS metadata so released and destroyed
                // structures are rejected before dispatch.
                tlas_impl := _tlas_lookup_internal_impl(tlas, loc)
                if tlas_impl == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group TLAS is not a live acceleration structure",
                        loc,
                    )
                    valid = false
                    continue
                }
                if tlas_impl.destroyed {
                    gpu_report_validation_error(device, "bind group TLAS has been destroyed", loc)
                    valid = false
                }
            }

        case:
            gpu_report_validation_error(device, "bind group entry has no resource", loc)
            valid = false
        }
    }

    // Entry-count checks cannot catch a duplicate or undeclared binding that
    // left a layout slot unprovided; verify completeness before dispatch.
    if !_bind_group_entries_complete_validate(
        device,
        layout_impl.entries,
        seen_bindings[:],
        loc,
    ) {
        valid = false
    }
    if !valid {
        return {}
    }
    return api.create_bind_group(device, descriptor, loc)
}

/*
Returns the `Bind_Group`'s debug label.

The string is owned by the bind group and stays valid until the next
`bind_group_set_label()` or until the bind group is released.

Inputs:

- `bind_group`: Bind group whose label is queried.

Returns:

- The bind group's current debug label.
*/
bind_group_get_label :: proc(bind_group: Bind_Group, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(bind_group.device, loc)
    // The backend owns the label storage for the bind group.
    return api.bind_group_get_label(bind_group, loc)
}

/*
Sets the `Bind_Group`'s debug label.

The bind group keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `bind_group`: Bind group whose label is updated.
- `label`: New debug label.
*/
bind_group_set_label :: proc(bind_group: Bind_Group, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(bind_group.device, loc)
    // Let the backend copy the label into group-owned storage.
    api.bind_group_set_label(bind_group, label, loc)
}

/*
Increments the reference count of `bind_group`.

Inputs:

- `bind_group`: Bind group receiving another reference.

Note:

- Every `bind_group_add_ref()` call must be balanced by `bind_group_release()`.
*/
bind_group_add_ref :: proc(bind_group: Bind_Group, loc := #caller_location) {
    api := _device_get_device_api_impl(bind_group.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.bind_group_add_ref(bind_group, loc)
}

/*
Decrements the reference count of `bind_group`, destroying it at zero.

Inputs:

- `bind_group`: Bind group whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
bind_group_release :: proc(bind_group: Bind_Group, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if bind_group == {} {
        return
    }
    api := _device_get_device_api_impl(bind_group.device, loc)
    // Let the backend drop its reference and free at zero.
    api.bind_group_release(bind_group, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared bind-group state embedded at the start of every native implementation.
*/
_Bind_Group_Impl :: struct {
    // Backend device that owns the bind group.
    device: Device,
    // Layout describing the bind group's entries.
    layout: Bind_Group_Layout,
    // Tracked resource states used by pipeline-slot validation.
    used:   Bind_Group_States,
    ref:    Ref_Count_Type,
}

/*
Returns the concrete implementation behind a `Bind_Group` handle.

Inputs:

- `bind_group`: Non-empty bind-group handle.

Returns:

- The backend-specific implementation header.
*/
_bind_group_get_internal_impl :: proc "contextless" (
    bind_group: Bind_Group,
    loc := #caller_location,
) -> ^_Bind_Group_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(bind_group != {}, "invalid bind group", loc)
    api := _device_get_device_api_impl(bind_group.device, loc)
    return api.bind_group_get_internal_impl(bind_group, loc)
}
