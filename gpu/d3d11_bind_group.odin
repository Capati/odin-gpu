#+build windows
#+vet explicit-allocators
package gpu

// Core
import "core:slice"
import "core:strings"
import hm "core:container/handle_map"
import intr "base:intrinsics"

/*
D3D11 bind groups.

Validates public bind group descriptors against a live bind group layout,
records per-binding resources and dynamic-buffer state, tracks resource usage
for binding-time transitions, and owns the references retained by the group.
*/

/*
Handle identifying a bind group in the D3D11 device table.

The handle is distinct from other handle-map keys so it cannot be confused with
another resource.
*/
D3D11_Bind_Group_Handle :: distinct hm.Handle64

/*
Handle-to-implementation table for D3D11 bind groups.

Maps each public `Bind_Group` handle to its `D3D11_Bind_Group_Impl` for the
lifetime of the owning device.
*/
D3D11_DHM_Bind_Groups   :: DHM_Resource(D3D11_Bind_Group_Impl, D3D11_Bind_Group_Handle)

/*
Resource category stored by a D3D11 bind group entry.

The kind selects which handle/implementation pair is populated and which
retain/release path runs.
*/
D3D11_Bind_Group_Resource_Kind :: enum u8 {
    // Uniform or storage buffer binding.
    Buffer,
    // Sampled or storage texture view binding.
    Texture_View,
    // Filtering or comparison sampler binding.
    Sampler,
    // External texture binding.
    External_Texture,
}

/*
Validated binding record stored in a D3D11 bind group.

Carries the public resource handle, cached implementation pointer, buffer range
or storage access mode and dynamic-binding flags needed when binding the group.
*/
D3D11_Bind_Group_Entry :: struct {
    // Binding number inside the bind group.
    binding:           u32,
    // Resource category stored by this entry.
    kind:              D3D11_Bind_Group_Resource_Kind,
    // Whether a buffer is storage or a texture view is a storage texture.
    is_storage:        bool,
    // Whether a buffer uses dynamic offsets.
    is_dynamic:        bool,
    // Buffer handle for `.Buffer` entries.
    buffer:            Buffer,
    // Byte offset of the buffer binding range.
    buffer_offset:     u64,
    // Resolved byte size of the buffer binding range.
    buffer_size:       u64,
    // Texture view handle for `.Texture_View` entries.
    texture_view:      Texture_View,
    // Sampler handle for `.Sampler` entries.
    sampler:           Sampler,
    // External texture handle for `.External_Texture` entries.
    external_texture:  External_Texture,
    // Cached buffer implementation for `.Buffer` entries.
    buffer_impl:       ^D3D11_Buffer_Impl,
    // Cached texture view implementation for `.Texture_View` entries.
    texture_view_impl: ^D3D11_Texture_View_Impl,
    // Cached sampler implementation for `.Sampler` entries.
    sampler_impl:      ^D3D11_Sampler_Impl,
    // Cached external texture implementation for `.External_Texture` entries.
    external_impl:     ^D3D11_External_Texture_Impl,
    // Storage texture access mode for storage texture bindings.
    storage_access:    Storage_Texture_Access,
}

/*
Dynamic-offset buffer range recorded for a D3D11 bind group.

Dynamic bindings are sorted by binding number so draw-time offset updates can
walk them in the order the shader expects.
*/
D3D11_Dynamic_Binding :: struct {
    // Binding number whose dynamic offset updates this range.
    binding:       u32,
    // Whether the buffer is a uniform buffer rather than storage.
    is_uniform:    bool,
    // Buffer handle owning the dynamic range.
    buffer:        Buffer,
    // Byte offset of the bound buffer range.
    buffer_offset: u64,
    // Resolved byte size of the bound range.
    buffer_size:   u64,
}

/*
Recorded state for one D3D11 bind group.

Owns retained resource references, the validated entries map, sorted dynamic
bindings and a reference to the layout that validated the group.
*/
D3D11_Bind_Group_Impl :: struct {
    // Shared bind group fields: device, layout, usage state and refcount.
    using base:       _Bind_Group_Impl,
    // Key of this bind group in the device bind group table.
    handle:           D3D11_Bind_Group_Handle,
    // Owned debug label text.
    label:            string,
    // Cached implementation of the layout that validated this group.
    layout_impl:      ^D3D11_Bind_Group_Layout_Impl,
    // Validated entries keyed by binding number.
    entries:          map[u32]D3D11_Bind_Group_Entry,
    // Dynamic-offset buffer ranges sorted by binding number.
    dynamic_bindings: [dynamic]D3D11_Dynamic_Binding,
}

/*
Resolves a bind group handle to its D3D11 implementation.

Inputs:

- `bind_group`: Bind group handle to look up in its device table.

Returns:

- Pointer to the live `D3D11_Bind_Group_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
d3d11_bind_group_get_impl :: #force_inline proc "contextless" (
    bind_group: Bind_Group,
    loc := #caller_location,
) -> ^D3D11_Bind_Group_Impl {
    // Resolve through the owning device's bind group table.
    device_impl := d3d11_device_get_impl(bind_group.device, loc)
    return get_handle_impl(&device_impl.bind_groups, bind_group.handle, loc)
}

/*
Returns the generic `_Bind_Group_Impl` portion of a D3D11 bind group.

Inputs:

- `bind_group`: Bind group handle to resolve.

Returns:

- Pointer to the shared bind group header.

Note:

- Panics through `d3d11_bind_group_get_impl` when the handle is invalid.
*/
@(require_results)
d3d11_bind_group_get_internal_impl :: proc "contextless" (
    bind_group: Bind_Group,
    loc := #caller_location,
) -> ^_Bind_Group_Impl {
    // The shared bind group header is embedded in the D3D11 implementation.
    return &d3d11_bind_group_get_impl(bind_group, loc).base
}

/*
Checks a bind group entry's array count against its layout entry.

Inputs:

- `device`: Device used for validation errors and feature checks.
- `layout_count`: Array count declared by the layout entry.
- `provided`: Number of resources supplied by the bind group entry.
- `is_array_resource`: Whether the entry uses an array resource variant.

Returns:

- `true` when the supplied resource count matches the layout rules; `false`
  after reporting a validation error.

Note:

- Forwards to the shared `_bind_group_entry_array_count_validate` rules.
- Private file helper.
*/
@(private = "file")
d3d11_bind_group_array_count_ok :: proc(
    device: Device,
    layout_count: u32,
    provided: int,
    is_array_resource: bool,
    loc := #caller_location,
) -> bool {
    // Share the cross-backend binding-array count rules.
    return _bind_group_entry_array_count_validate(
        device,
        layout_count,
        provided,
        is_array_resource,
        loc,
    )
}

/*
Creates a D3D11 bind group from a validated descriptor.

Inputs:

- `device`: Device that will own the bind group.
- `descriptor`: Bind group descriptor with its layout, entries and label.

Returns:

- A new `Bind_Group` handle, or `{}` when validation or allocation fails.

Note:

- The layout must be live, owned by this device and not publicly released.
- Validates entry count, duplicate bindings, resource liveness and per-kind
  constraints for buffers, samplers, texture views and external textures.
- Rejects acceleration structures; D3D11 advertises zero binding-array capacity,
  so one validated resource is stored per binding.
- Retains each referenced resource, sorts dynamic bindings, retains the layout
  and marks the group's usage state for binding transitions.
*/
@(require_results)
d3d11_create_bind_group :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> Bind_Group {
    device_impl := d3d11_device_get_impl(device, loc)
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Resolve the layout and reject stale, released or cross-device handles.
    layout_impl := d3d11_bind_group_layout_impl_lookup(device, descriptor.layout, loc)
    if layout_impl == nil {
        gpu_report_validation_error(device, "bind group layout is not a live layout", loc)
        return {}
    }
    if intr.atomic_load_explicit(&layout_impl.ref, .Relaxed) == 0 {
        gpu_report_validation_error(device, "bind group layout has been released", loc)
        return {}
    }
    if layout_impl.device != device {
        gpu_report_validation_error(device, "bind group layout belongs to another device", loc)
        return {}
    }

    // Validate the descriptor entry count before building any state.
    valid := true
    if !_bind_group_entry_count_validate(
        device,
        len(descriptor.entries),
        len(layout_impl.entries),
        loc,
    ) {
        valid = false
    }

    bgl_ref := descriptor.layout
    device_impl = d3d11_device_get_impl(device, loc)

    // Usage state is transferred to the published bind group on success.
    used: Bind_Group_States
    bind_group_states_init(&used, device_impl.allocator)
    used_transferred := false
    defer if !used_transferred {
        bind_group_states_free(&used)
    }

    // Temporary storage for validated entries while validating.
    seen := make([dynamic]u32, 0, len(descriptor.entries), ta)
    keys := make([dynamic]u32, 0, len(descriptor.entries), ta)
    entries := make([dynamic]D3D11_Bind_Group_Entry, 0, len(descriptor.entries), ta)
    dynamic_bindings := make([dynamic]D3D11_Dynamic_Binding, 0, len(descriptor.entries), ta)

    // Validate and normalize each entry against its layout entry.
    for entry in descriptor.entries {
        layout_entry, found, binding_ok := _bind_group_entry_binding_validate(
            device,
            layout_impl.entries,
            entry.binding,
            &seen,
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
            // Buffer entries must match a buffer layout and resolve to a live
            // buffer on this device.
            layout, is_buffer := layout_entry.type.(Buffer_Binding_Layout)
            if !is_buffer {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                break
            }
            bindings: []Buffer_Binding
            is_array_resource: bool
            #partial switch v in resource {
            case Buffer_Binding:
                bindings = []Buffer_Binding{v}
            case []Buffer_Binding:
                bindings = v
                is_array_resource = true
            }
            if !d3d11_bind_group_array_count_ok(
                device,
                layout_entry.count,
                len(bindings),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            if len(bindings) == 0 {
                break
            }
            binding := bindings[0]
            buffer_impl := dhm_get_if_valid(
                &d3d11_device_get_impl(binding.buffer.device, loc).buffers,
                unpack_handle(D3D11_Buffer_Handle, binding.buffer.handle),
            )
            if buffer_impl == nil {
                gpu_report_validation_error(device, "buffer binding is not a live buffer", loc)
                valid = false
                break
            }
            if buffer_impl.device != device {
                gpu_report_validation_error(device, "buffer belongs to another device", loc)
                valid = false
                break
            }
            if buffer_impl.destroyed {
                gpu_report_validation_error(device, "buffer has been destroyed", loc)
                valid = false
                break
            }
            effective_size, buffer_ok := _bind_group_buffer_binding_validate(
                device,
                layout,
                binding,
                buffer_impl.visible_size,
                buffer_impl.public_usage,
                loc,
            )
            if !buffer_ok {
                valid = false
            }
            // Dynamic buffers keep their range for draw-time offset updates.
            if layout.has_dynamic_offset {
                append(&dynamic_bindings, D3D11_Dynamic_Binding {
                    binding       = entry.binding,
                    is_uniform    = layout.type == .Uniform,
                    buffer        = binding.buffer,
                    buffer_offset = binding.offset,
                    buffer_size   = effective_size,
                })
            }
            append(&keys, entry.binding)
            append(&entries, D3D11_Bind_Group_Entry {
                binding       = entry.binding,
                kind          = .Buffer,
                is_storage    = layout.type != .Uniform,
                is_dynamic    = layout.has_dynamic_offset,
                buffer        = binding.buffer,
                buffer_offset = binding.offset,
                buffer_size   = effective_size,
                buffer_impl   = buffer_impl,
            })
            buffer_uses, _ := bind_group_buffer_internal_use(layout_entry, loc)
            buffer_bind_group_state_insert_single(
                &used.buffers,
                buffer_impl.tracker_index,
                binding.buffer,
                buffer_uses,
            )

        case Sampler, []Sampler:
            // Sampler entries must match a sampler layout and be live.
            layout, is_sampler := layout_entry.type.(Sampler_Binding_Layout)
            if !is_sampler {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                break
            }
            samplers: []Sampler
            is_array_resource: bool
            #partial switch v in resource {
            case Sampler:
                samplers = []Sampler{v}
            case []Sampler:
                samplers = v
                is_array_resource = true
            }
            if !d3d11_bind_group_array_count_ok(
                device,
                layout_entry.count,
                len(samplers),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            if len(samplers) == 0 {
                break
            }
            sampler := samplers[0]
            sampler_impl := dhm_get_if_valid(
                &d3d11_device_get_impl(sampler.device, loc).samplers,
                unpack_handle(D3D11_Sampler_Handle, sampler.handle),
            )
            if sampler_impl == nil {
                gpu_report_validation_error(device, "sampler binding is not a live sampler", loc)
                valid = false
                break
            }
            if sampler_impl.device != device {
                gpu_report_validation_error(device, "sampler belongs to another device", loc)
                valid = false
                break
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
            append(&keys, entry.binding)
            append(&entries, D3D11_Bind_Group_Entry {
                binding      = entry.binding,
                kind         = .Sampler,
                sampler      = sampler,
                sampler_impl = sampler_impl,
            })

        case Texture_View_Binding_Resource, Texture_View_Binding_Array_Resource:
            // Texture entries accept sampled or storage texture layouts.
            views: []Texture_View
            is_array_resource: bool
            #partial switch v in resource {
            case Texture_View_Binding_Resource:
                views = []Texture_View{v}
            case Texture_View_Binding_Array_Resource:
                views = v
                is_array_resource = true
            }
            #partial switch _ in layout_entry.type {
            case Texture_Binding_Layout, Storage_Texture_Binding_Layout:
            case:
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            if !d3d11_bind_group_array_count_ok(
                device,
                layout_entry.count,
                len(views),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            if len(views) == 0 {
                break
            }
            view := views[0]
            view_impl := dhm_get_if_valid(
                &d3d11_device_get_impl(view.device, loc).texture_views,
                unpack_handle(D3D11_Texture_View_Handle, view.handle),
            )
            if view_impl == nil {
                gpu_report_validation_error(device, "texture view binding is not a live view", loc)
                valid = false
                break
            }
            if view_impl.device != device {
                gpu_report_validation_error(device, "texture view belongs to another device", loc)
                valid = false
                break
            }
            tex_impl := d3d11_texture_get_impl(view_impl.texture, loc)
            if tex_impl.device != device {
                gpu_report_validation_error(
                    device,
                    "texture view's texture belongs to another device",
                    loc,
                )
                valid = false
                break
            }
            if tex_impl.destroyed {
                gpu_report_validation_error(
                    device,
                    "texture view's texture has been destroyed",
                    loc,
                )
                valid = false
                break
            }
            format_aspects := texture_format_aspects_from(view_impl.format)
            if view_impl.aspect == .All && .Depth in format_aspects && .Stencil in format_aspects {
                gpu_report_validation_error(
                    device,
                    "a combined depth-stencil aspect cannot be bound",
                    loc,
                )
                valid = false
            }
            storage_access: Storage_Texture_Access
            is_storage_view: bool
            // Storage textures default an unspecified access mode to write-only.
            if layout, ok := layout_entry.type.(Storage_Texture_Binding_Layout); ok {
                is_storage_view = true
                storage_access = layout.access
                if storage_access == .Undefined {
                    storage_access = .Write_Only
                }
            }
            if !_bind_group_texture_binding_validate(
                device,
                layout_entry.type,
                &view_impl.base,
                tex_impl.desc.usage,
                tex_impl.desc.sample_count,
                loc,
            ) {
                valid = false
            }
            append(&keys, entry.binding)
            append(&entries, D3D11_Bind_Group_Entry {
                binding           = entry.binding,
                kind              = .Texture_View,
                is_storage        = is_storage_view,
                texture_view      = view,
                texture_view_impl = view_impl,
                storage_access    = storage_access,
            })
            view_uses, _ := bind_group_view_internal_use(layout_entry, loc)
            texture_view_bind_group_state_insert_single(
                &used.views,
                view,
                d3d11_texture_tracked(view_impl.texture, tex_impl),
                view_impl.selector,
                view_uses,
            )
        case Tlas, []Tlas:
            // D3D11 has no acceleration-structure binding support.
            gpu_report_validation_error(
                device,
                "acceleration structures are not supported by the Direct3D 11 backend",
                loc,
            )
            valid = false
            continue
        case External_Texture_Binding_Resource:
            // External textures must be single bindings on a matching layout.
            ext := resource
            #partial switch _ in layout_entry.type {
            case External_Texture_Binding_Layout:
            case:
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            if layout_entry.count != 0 {
                gpu_report_validation_error(
                    device,
                    "external texture bindings cannot be arrays",
                    loc,
                )
                valid = false
                continue
            }
            if ext == {} {
                gpu_report_validation_error(device, "external texture binding is invalid", loc)
                valid = false
                continue
            }
            ext_device_impl := d3d11_device_get_impl(ext.device, loc)
            ext_impl := dhm_get_if_valid(
                &ext_device_impl.external_textures,
                unpack_handle(D3D11_External_Texture_Handle, ext.handle),
            )
            if ext_impl == nil {
                gpu_report_validation_error(
                    device,
                    "external texture binding is not a live external texture",
                    loc,
                )
                valid = false
                continue
            }
            if ext_impl.device != device {
                gpu_report_validation_error(
                    device,
                    "external texture belongs to another device",
                    loc,
                )
                valid = false
                continue
            }
            // Verify every plane references a live texture before caching.
            external_ok := true
            for plane in 0 ..< int(ext_impl.num_planes) {
                plane_view_impl := ext_impl.plane_impls[plane]
                plane_tex_impl := dhm_get_if_valid(
                    &device_impl.textures,
                    unpack_handle(D3D11_Texture_Handle, plane_view_impl.texture.handle),
                )
                if plane_tex_impl == nil || plane_tex_impl.destroyed {
                    gpu_report_validation_error(
                        device,
                        "external texture references a destroyed texture",
                        loc,
                    )
                    external_ok = false
                    break
                }
                texture_view_bind_group_state_insert_single(
                    &used.views,
                    ext_impl.planes[plane],
                    d3d11_texture_tracked(plane_view_impl.texture, plane_tex_impl),
                    plane_view_impl.selector,
                    {.Resource},
                )
            }
            if !external_ok {
                valid = false
                continue
            }
            append(&keys, entry.binding)
            append(&entries, D3D11_Bind_Group_Entry {
                binding          = entry.binding,
                kind             = .External_Texture,
                external_texture = ext,
                external_impl    = ext_impl,
            })
        case:
            gpu_report_validation_error(device, "bind group entry resource is invalid", loc)
            valid = false
        }
    }

    // Abandon temporary state if any entry failed validation.
    if !valid {
        return {}
    }

    // Sort dynamic ranges by binding number for draw-time updates.
    slice.sort_by(dynamic_bindings[:], proc(i, j: D3D11_Dynamic_Binding) -> bool {
        return i.binding < j.binding
    })
    bind_group_states_optimize(&used)

    // Publish the implementation and transfer ownership of `used`.
    impl_ptr, bg_handle := add_impl(&device_impl.bind_groups, D3D11_Bind_Group_Impl {
        base = _Bind_Group_Impl {
            device = device,
            layout = bgl_ref,
            used   = used,
        },
        layout_impl = layout_impl,
    })
    used_transferred = true
    for entry in entries {
        switch entry.kind {
        case .Buffer:
            d3d11_buffer_add_ref(entry.buffer, loc)
        case .Texture_View:
            d3d11_texture_view_add_ref(entry.texture_view, loc)
        case .Sampler:
            d3d11_sampler_add_ref(entry.sampler, loc)
        case .External_Texture:
            d3d11_external_texture_add_ref(entry.external_texture, loc)
        }
    }
    if len(entries) > 0 {
        impl_ptr.entries = make(
            map[u32]D3D11_Bind_Group_Entry,
            len(entries),
            device_impl.allocator,
        )
        for entry in entries {
            impl_ptr.entries[entry.binding] = entry
        }
    }
    if len(dynamic_bindings) > 0 {
        impl_ptr.dynamic_bindings = make(
            [dynamic]D3D11_Dynamic_Binding,
            0,
            len(dynamic_bindings),
            device_impl.allocator,
        )
        for binding in dynamic_bindings {
            append(&impl_ptr.dynamic_bindings, binding)
        }
    }
    // Own the label and keep the validating layout alive with the group.
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    d3d11_bind_group_layout_add_ref(bgl_ref, loc)
    return new_handle(Bind_Group, device, bg_handle)
}

/*
Returns the bind group's debug label.

Inputs:

- `bind_group`: Bind group whose label is queried.

Returns:

- The stored label string.
*/
d3d11_bind_group_get_label :: proc(bind_group: Bind_Group, loc := #caller_location) -> string {
    // Return the owned label text stored on the implementation.
    return d3d11_bind_group_get_impl(bind_group, loc).label
}

/*
Replaces the bind group's debug label.

Inputs:

- `bind_group`: Bind group whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed, so passing the
  current label back in is safe.
*/
d3d11_bind_group_set_label :: proc(
    bind_group: Bind_Group,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_bind_group_get_impl(bind_group, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the bind group's reference count.

Inputs:

- `bind_group`: Bind group to retain.

Note:

- Balance with `d3d11_bind_group_release`.
*/
d3d11_bind_group_add_ref :: proc(bind_group: Bind_Group, loc := #caller_location) {
    impl := d3d11_bind_group_get_impl(bind_group, loc)
    // Retain the bind group implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 bind group.

Inputs:

- `bind_group`: Bind group handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference releases every retained resource, frees the usage state,
  entries map, dynamic-binding array and label, releases the layout and retires
  the device table entry.
*/
d3d11_bind_group_release :: proc(bind_group: Bind_Group, loc := #caller_location) {
    if bind_group == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(bind_group.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.bind_groups,
        unpack_handle(D3D11_Bind_Group_Handle, bind_group.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Release every resource retained by the bind group.
        for _, entry in impl.entries {
            switch entry.kind {
            case .Buffer:
                d3d11_buffer_release(entry.buffer, loc)
            case .Texture_View:
                d3d11_texture_view_release(entry.texture_view, loc)
            case .Sampler:
                d3d11_sampler_release(entry.sampler, loc)
            case .External_Texture:
                d3d11_external_texture_release(entry.external_texture, loc)
            }
        }
        // Free usage state and storage, release the layout, then retire the handle.
        bind_group_states_free(&impl.used)
        d3d11_bind_group_layout_release(impl.layout, loc)
        delete(impl.entries)
        delete(impl.dynamic_bindings)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.bind_groups, impl.handle)
    }
}
