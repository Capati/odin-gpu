#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:slice"
import "core:strings"

D3D11_Bind_Group_Handle :: distinct hm.Handle64
D3D11_DHM_Bind_Groups   :: DHM_Resource(D3D11_Bind_Group_Impl, D3D11_Bind_Group_Handle)

D3D11_Bind_Group_Resource_Kind :: enum u8 {
    Buffer,
    Texture_View,
    Sampler,
    External_Texture,
}

D3D11_Bind_Group_Entry :: struct {
    binding:           u32,
    kind:              D3D11_Bind_Group_Resource_Kind,
    is_storage:        bool,
    is_dynamic:        bool,
    buffer:            Buffer,
    buffer_offset:     u64,
    buffer_size:       u64,
    texture_view:      Texture_View,
    sampler:           Sampler,
    external_texture:  External_Texture,
    buffer_impl:       ^D3D11_Buffer_Impl,
    texture_view_impl: ^D3D11_Texture_View_Impl,
    sampler_impl:      ^D3D11_Sampler_Impl,
    external_impl:     ^D3D11_External_Texture_Impl,
    storage_access:    Storage_Texture_Access,
}

D3D11_Dynamic_Binding :: struct {
    binding:       u32,
    is_uniform:    bool,
    buffer:        Buffer,
    buffer_offset: u64,
    buffer_size:   u64,
}

D3D11_Bind_Group_Impl :: struct {
    using base:       _Bind_Group_Impl,
    handle:           D3D11_Bind_Group_Handle,
    label:            string,
    layout_impl:      ^D3D11_Bind_Group_Layout_Impl,
    entries:          map[u32]D3D11_Bind_Group_Entry,
    dynamic_bindings: [dynamic]D3D11_Dynamic_Binding,
}

@(require_results)
d3d11_bind_group_get_impl :: #force_inline proc "contextless" (
    bind_group: Bind_Group,
    loc := #caller_location,
) -> ^D3D11_Bind_Group_Impl {
    device_impl := d3d11_device_get_impl(bind_group.device, loc)
    return get_handle_impl(&device_impl.bind_groups, bind_group.handle, loc)
}

@(require_results)
d3d11_bind_group_get_internal_impl :: proc "contextless" (
    bind_group: Bind_Group,
    loc := #caller_location,
) -> ^_Bind_Group_Impl {
    return &d3d11_bind_group_get_impl(bind_group, loc).base
}

@(private = "file")
d3d11_bind_group_array_count_ok :: proc(
    device: Device,
    layout_count: u32,
    provided: int,
    is_array_resource: bool,
    loc := #caller_location,
) -> bool {
    if layout_count == 0 {
        if is_array_resource {
            gpu_report_validation_error(
                device,
                "bind group entry kind does not match the layout",
                loc,
            )
            return false
        }
        return true
    }
    if provided == 0 {
        gpu_report_validation_error(
            device,
            "a binding array must provide at least one resource",
            loc,
        )
        return false
    }
    if provided > int(layout_count) {
        gpu_report_validation_error(
            device,
            "binding array has more resources than the layout declares",
            loc,
        )
        return false
    }
    if provided != int(layout_count) &&
       !device_has_feature(device, .Partially_Bound_Binding_Array) {
        gpu_report_validation_error(device, "binding array size does not match the layout", loc)
        return false
    }
    return true
}

@(require_results)
d3d11_create_bind_group :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> Bind_Group {
    device_impl := d3d11_device_get_impl(device, loc)
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    limits := device_impl.limits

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

    valid := true
    if len(descriptor.entries) != len(layout_impl.entries) {
        gpu_report_validation_error(
            device,
            "bind group entry count does not match the layout",
            loc,
        )
        valid = false
    }

    bgl_ref := descriptor.layout
    device_impl = d3d11_device_get_impl(device, loc)
    features := device_get_features(device, loc)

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

    for entry in descriptor.entries {
        for previous in seen {
            if previous == entry.binding {
                gpu_report_validation_error(device, "bind group entry names a binding twice", loc)
                valid = false
            }
        }
        append(&seen, entry.binding)

        layout_entry, found := layout_impl.entries[entry.binding]
        if !found {
            gpu_report_validation_error(
                device,
                "bind group entry names a binding the layout does not declare",
                loc,
            )
            valid = false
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
            required_usage: Buffer_Usages
            switch layout.type {
            case .Uniform:
                required_usage = {.Uniform}
            case .Storage, .Read_Only_Storage:
                required_usage = {.Storage}
            case .Binding_Not_Used, .Undefined:
            }
            if required_usage != {} &&
               (buffer_impl.public_usage & required_usage) != required_usage {
                gpu_report_validation_error(device, "buffer is missing the required usage", loc)
                valid = false
            }
            if layout.type == .Uniform &&
               binding.offset % u64(limits.min_uniform_buffer_offset_alignment) != 0 {
                gpu_report_validation_error(device, "uniform buffer offset is not aligned", loc)
                valid = false
            }
            if layout.type != .Uniform &&
               limits.min_storage_buffer_offset_alignment > 0 &&
               binding.offset % u64(limits.min_storage_buffer_offset_alignment) != 0 {
                gpu_report_validation_error(device, "storage buffer offset is not aligned", loc)
                valid = false
            }
            if binding.size == 0 {
                gpu_report_validation_error(device, "buffer binding size is zero", loc)
                valid = false
                break
            }
            visible := buffer_impl.visible_size
            if binding.offset > visible {
                gpu_report_validation_error(
                    device,
                    "buffer binding offset is past the end of the buffer",
                    loc,
                )
                valid = false
                break
            }
            effective_size := visible - binding.offset
            if binding.size != WHOLE_SIZE {
                if binding.size > effective_size {
                    gpu_report_validation_error(
                        device,
                        "buffer binding range exceeds the buffer size",
                        loc,
                    )
                    valid = false
                    break
                }
                effective_size = binding.size
            }
            if layout.type == .Storage || layout.type == .Read_Only_Storage {
                if effective_size % u64(STORAGE_BINDING_SIZE_ALIGNMENT) != 0 {
                    gpu_report_validation_error(
                        device,
                        "storage buffer binding size must be a multiple of 4",
                        loc,
                    )
                    valid = false
                }
            }
            if layout.min_binding_size > 0 && effective_size < layout.min_binding_size {
                gpu_report_validation_error(
                    device,
                    "buffer binding is smaller than the minimum binding size",
                    loc,
                )
                valid = false
            }
            if layout.type == .Uniform {
                if effective_size > limits.max_uniform_buffer_binding_size {
                    gpu_report_validation_error(
                        device,
                        "uniform buffer binding exceeds max_uniform_buffer_binding_size",
                        loc,
                    )
                    valid = false
                }
                if binding.size != WHOLE_SIZE &&
                   binding.size % 16 != 0 &&
                   .Buffer_Bindings_Not_16_Byte_Aligned not_in device_impl.dl_features {
                    gpu_report_validation_error(
                        device,
                        "uniform buffer binding size must be a multiple of 16 bytes",
                        loc,
                    )
                    valid = false
                }
            } else if effective_size > limits.max_storage_buffer_binding_size {
                gpu_report_validation_error(
                    device,
                    "storage buffer binding exceeds max_storage_buffer_binding_size",
                    loc,
                )
                valid = false
            }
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
            comparison_ok := true
            #partial switch layout.type {
            case .Comparison:
                comparison_ok = sampler_impl.comparison
            case .Undefined, .Filtering:
                comparison_ok = !sampler_impl.comparison
            case .Non_Filtering:
                comparison_ok = !sampler_impl.comparison && !sampler_impl.filtering
            case .Binding_Not_Used:
                comparison_ok = false
            }
            if !comparison_ok {
                gpu_report_validation_error(device, "sampler type does not match the layout", loc)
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
            #partial switch layout in layout_entry.type {
            case Texture_Binding_Layout:
                if .Texture_Binding not_in view_impl.public_usage {
                    gpu_report_validation_error(
                        device,
                        "texture view is missing the [Texture_Binding] usage",
                        loc,
                    )
                    valid = false
                }
                if .Texture_Binding not_in tex_impl.desc.usage {
                    gpu_report_validation_error(
                        device,
                        "texture is missing the [Texture_Binding] usage",
                        loc,
                    )
                    valid = false
                }
                if layout.view_dimension != .Undefined &&
                   view_impl.dimension != layout.view_dimension {
                    gpu_report_validation_error(
                        device,
                        "texture view dimension does not match the layout",
                        loc,
                    )
                    valid = false
                }
                multisampled := tex_impl.desc.sample_count > 1
                if multisampled != layout.multisampled {
                    gpu_report_validation_error(
                        device,
                        "texture view sample count does not match the layout",
                        loc,
                    )
                    valid = false
                }
                actual := texture_format_sample_type(
                    view_impl.format,
                    view_impl.aspect,
                    features[:],
                    loc,
                )
                sample_ok := false
                #partial switch layout.sample_type {
                case .Float:
                    sample_ok = actual == .Float
                case .Unfilterable_Float:
                    sample_ok =
                        actual == .Float || actual == .Unfilterable_Float || actual == .Depth
                case .Sint, .Uint, .Depth:
                    sample_ok = actual == layout.sample_type
                case:
                    sample_ok = true
                }
                if !sample_ok {
                    gpu_report_validation_error(
                        device,
                        "texture sample type does not match the layout",
                        loc,
                    )
                    valid = false
                }
            case Storage_Texture_Binding_Layout:
                storage_access = layout.access
                is_storage_view = true
                if storage_access == .Undefined {
                    storage_access = .Write_Only
                }
                if .Storage_Binding not_in view_impl.public_usage {
                    gpu_report_validation_error(
                        device,
                        "texture view is missing the [Storage_Binding] usage",
                        loc,
                    )
                    valid = false
                }
                if .Storage_Binding not_in tex_impl.desc.usage {
                    gpu_report_validation_error(
                        device,
                        "texture is missing the [Storage_Binding] usage",
                        loc,
                    )
                    valid = false
                }
                format := layout.format
                if format == .Undefined {
                    format = .RGBA8_Unorm
                }
                if view_impl.format != format {
                    gpu_report_validation_error(
                        device,
                        "storage texture view format does not match the layout",
                        loc,
                    )
                    valid = false
                }
                if view_impl.selector.mip_count != 1 {
                    gpu_report_validation_error(
                        device,
                        "storage texture binding must cover one mip level",
                        loc,
                    )
                    valid = false
                }
                if view_impl.swizzle != {} {
                    gpu_report_validation_error(
                        device,
                        "storage texture binding cannot use a component swizzle",
                        loc,
                    )
                    valid = false
                }
                if layout.view_dimension != .Undefined &&
                   view_impl.dimension != layout.view_dimension {
                    gpu_report_validation_error(
                        device,
                        "storage texture dimension does not match the layout",
                        loc,
                    )
                    valid = false
                }
                if tex_impl.desc.sample_count > 1 {
                    gpu_report_validation_error(
                        device,
                        "storage textures cannot be multisampled",
                        loc,
                    )
                    valid = false
                }
                if view_impl.dimension == .Cube || view_impl.dimension == .Cube_Array {
                    gpu_report_validation_error(
                        device,
                        "a cube view cannot be a storage texture",
                        loc,
                    )
                    valid = false
                }
            case:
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
