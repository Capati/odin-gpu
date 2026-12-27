#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

D3D11_Bind_Group_Layout_Handle :: distinct hm.Handle64
D3D11_DHM_Bind_Group_Layouts   :: DHM_Resource(
    D3D11_Bind_Group_Layout_Impl,
    D3D11_Bind_Group_Layout_Handle,
)

D3D11_Bind_Group_Layout_Impl :: struct {
    using base: _Bind_Group_Layout_Impl,
    handle:     D3D11_Bind_Group_Layout_Handle,
    ref:        Ref_Count_Type,
    label:      string,
}

d3d11_bind_group_layout_get_internal_impl :: #force_inline proc "contextless" (
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^_Bind_Group_Layout_Impl {
    return &d3d11_bind_group_layout_get_impl(bind_group_layout, loc).base
}

d3d11_stage_visible :: proc "contextless" (visibility: Shader_Stages, stage: int) -> bool {
    switch stage {
    case 0:
        return .Vertex in visibility
    case 1:
        return .Fragment in visibility
    case 2:
        return .Compute in visibility
    }
    return false
}

@(require_results)
d3d11_bind_group_layout_get_impl :: #force_inline proc "contextless" (
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^D3D11_Bind_Group_Layout_Impl {
    device_impl := d3d11_device_get_impl(bind_group_layout.device, loc)
    return get_handle_impl(&device_impl.bind_group_layouts, bind_group_layout.handle, loc)
}

@(require_results)
d3d11_create_bind_group_layout :: proc(
    device: Device,
    descriptor: Bind_Group_Layout_Descriptor,
    loc := #caller_location,
) -> Bind_Group_Layout {
    device_impl := d3d11_device_get_impl(device, loc)
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    entries := descriptor.entries
    allocated_entries := false
    for entry, index in descriptor.entries {
        normalized := entry
        #partial switch &t in normalized.type {
        case Texture_Binding_Layout:
            if t.view_dimension == .Undefined {
                t.view_dimension = .D2
                normalized.type = t
            }
        case Storage_Texture_Binding_Layout:
            if t.view_dimension == .Undefined {
                t.view_dimension = .D2
                normalized.type = t
            }
        }
        if normalized.type != entry.type {
            if !allocated_entries {
                copied := make([]Bind_Group_Layout_Entry, len(descriptor.entries), ta)
                copy(copied, descriptor.entries)
                entries = copied
                allocated_entries = true
            }
            entries[index] = normalized
        }
    }

    valid := true
    limits := _device_get_internal_impl(device, loc).limits
    valid &= gpu_validate(
        device,
        u64(len(entries)) <= u64(limits.max_bindings_per_bind_group),
        "bind group layout has more entries than max_bindings_per_bind_group",
        loc,
    )
    has_binding_array: bool
    for entry in entries {
        if entry.count != 0 {
            has_binding_array = true
            break
        }
    }

    seen := make([dynamic]u32, 0, len(entries), ta)
    uniform_counts: [3]u32
    storage_counts: [3]u32
    sampled_counts: [3]u32
    sampler_counts: [3]u32
    storage_texture_counts: [3]u32
    array_elements: [3]u32
    array_sampler_elements: [3]u32
    dynamic_uniform: u32
    dynamic_storage: u32

    for entry in entries {
        if entry.count == BINDING_ARRAY_UNBOUNDED {
            gpu_report_validation_error(
                device,
                "unbounded binding arrays are not supported by the Direct3D 11 backend",
                loc,
            )
            valid = false
            continue
        }
        array_count := entry.count == 0 ? 1 : entry.count
        for previous in seen {
            if previous == entry.binding {
                gpu_report_validation_error(
                    device,
                    "bind group layout declares a binding twice",
                    loc,
                )
                valid = false
            }
        }
        append(&seen, entry.binding)
        valid &= gpu_validate(
            device,
            entry.binding < limits.max_bindings_per_bind_group,
            "binding index exceeds max_bindings_per_bind_group",
            loc,
        )
        valid &= gpu_validate(
            device,
            entry.visibility != {},
            "bind group layout entry is not visible from any stage",
            loc,
        )

        #partial switch t in entry.type {
        case Storage_Texture_Binding_Layout:
            format := t.format
            if format == .Undefined {
                format = .RGBA8_Unorm
            }
            access := t.access
            if access == .Undefined {
                access = .Write_Only
            }
            features, ok := device_describe_format_features(device, format, loc)
            supported := ok && .Storage_Binding in features.allowed_usages
            #partial switch access {
            case .Read_Only:
                supported = supported && .Storage_Read_Only in features.flags
            case .Write_Only:
                supported = supported && .Storage_Write_Only in features.flags
            case .Read_Write:
                supported = supported && .Storage_Read_Write in features.flags
            case:
                supported = false
            }
            valid &= gpu_validate(
                device,
                supported,
                "storage texture format/access is not supported by this device",
                loc,
            )
            valid &= gpu_validate(
                device,
                t.view_dimension != .Cube && t.view_dimension != .Cube_Array,
                "a cube view cannot be a storage texture",
                loc,
            )
            if .Vertex in entry.visibility && access != .Read_Only {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Vertex_Writable_Storage),
                    "a writable storage texture visible from the vertex stage requires Vertex_Writable_Storage",
                    loc,
                )
            }
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Binding_Array),
                    "storage texture arrays require the Texture_Binding_Array feature",
                    loc,
                )
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Storage_Resource_Binding_Array),
                    "storage texture arrays require the Storage_Resource_Binding_Array feature",
                    loc,
                )
            }
            for stage in 0 ..< 3 {
                if d3d11_stage_visible(entry.visibility, stage) {
                    storage_texture_counts[stage] += array_count
                    if entry.count != 0 {
                        array_elements[stage] += array_count
                    }
                }
            }
        case Texture_Binding_Layout:
            if t.multisampled {
                valid &= gpu_validate(
                    device,
                    t.view_dimension == .D2,
                    "a multisampled texture binding must be 2D",
                    loc,
                )
                valid &= gpu_validate(
                    device,
                    t.sample_type != .Float,
                    "a multisampled texture binding cannot be filtered float",
                    loc,
                )
            }
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Binding_Array),
                    "texture binding arrays require the Texture_Binding_Array feature",
                    loc,
                )
            }
            for stage in 0 ..< 3 {
                if d3d11_stage_visible(entry.visibility, stage) {
                    sampled_counts[stage] += array_count
                    if entry.count != 0 {
                        array_elements[stage] += array_count
                    }
                }
            }
        case Sampler_Binding_Layout:
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Binding_Array),
                    "sampler binding arrays require the Texture_Binding_Array feature",
                    loc,
                )
            }
            for stage in 0 ..< 3 {
                if d3d11_stage_visible(entry.visibility, stage) {
                    sampler_counts[stage] += array_count
                    if entry.count != 0 {
                        array_sampler_elements[stage] += array_count
                    }
                }
            }
        case Buffer_Binding_Layout:
            valid &= gpu_validate(
                device,
                t.type != .Undefined && t.type != .Binding_Not_Used,
                "buffer binding layout must name a buffer type",
                loc,
            )
            if .Vertex in entry.visibility && t.type == .Storage {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Vertex_Writable_Storage),
                    "a writable storage buffer visible from the vertex stage requires Vertex_Writable_Storage",
                    loc,
                )
            }
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Buffer_Binding_Array),
                    "buffer binding arrays require the Buffer_Binding_Array feature",
                    loc,
                )
                if t.type == .Storage || t.type == .Read_Only_Storage {
                    valid &= gpu_validate(
                        device,
                        device_has_feature(device, .Storage_Resource_Binding_Array),
                        "storage buffer arrays require the Storage_Resource_Binding_Array feature",
                        loc,
                    )
                }
            }
            if has_binding_array {
                valid &= gpu_validate(
                    device,
                    !t.has_dynamic_offset,
                    "a layout with a binding array cannot use dynamic offsets",
                    loc,
                )
                if entry.count == 0 {
                    valid &= gpu_validate(
                        device,
                        t.type != .Uniform,
                        "a layout with a binding array cannot use uniform buffers",
                        loc,
                    )
                }
            }
            if t.has_dynamic_offset {
                if t.type == .Uniform {
                    dynamic_uniform += array_count
                } else {
                    dynamic_storage += array_count
                }
            }
            for stage in 0 ..< 3 {
                if d3d11_stage_visible(entry.visibility, stage) {
                    if t.type == .Uniform {
                        uniform_counts[stage] += array_count
                    } else {
                        storage_counts[stage] += array_count
                    }
                    if entry.count != 0 {
                        array_elements[stage] += array_count
                    }
                }
            }
        case External_Texture_Binding_Layout:
            valid &= gpu_validate(
                device,
                entry.count == 0,
                "external texture bindings cannot be arrays",
                loc,
            )
            valid &= gpu_validate(
                device,
                device_has_feature(device, .External_Texture),
                "external texture bindings require the External_Texture feature",
                loc,
            )
            // Each external texture expands to three sampled planes and one
            // parameters constant buffer.
            for stage in 0 ..< 3 {
                if d3d11_stage_visible(entry.visibility, stage) {
                    sampled_counts[stage] += 3
                    uniform_counts[stage] += 1
                }
            }
        case Acceleration_Structure_Binding_Layout:
            gpu_report_validation_error(
                device,
                "acceleration structure bindings are not supported by the Direct3D 11 backend",
                loc,
            )
            valid = false
        case:
            gpu_report_validation_error(device, "bind group layout entry has no binding type", loc)
            valid = false
        }
    }

    for stage in 0 ..< 3 {
        valid &= gpu_validate(
            device,
            array_elements[stage] <= limits.max_binding_array_elements_per_shader_stage,
            "too many binding array elements for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            array_sampler_elements[stage] <=
            limits.max_binding_array_sampler_elements_per_shader_stage,
            "too many sampler binding array elements for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            uniform_counts[stage] <= limits.max_uniform_buffers_per_shader_stage,
            "too many uniform buffers for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            storage_counts[stage] <= limits.max_storage_buffers_per_shader_stage,
            "too many storage buffers for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampled_counts[stage] <= limits.max_sampled_textures_per_shader_stage,
            "too many sampled textures for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampler_counts[stage] <= limits.max_samplers_per_shader_stage,
            "too many samplers for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            storage_texture_counts[stage] <= limits.max_storage_textures_per_shader_stage,
            "too many storage textures for a shader stage",
            loc,
        )
    }
    valid &= gpu_validate(
        device,
        dynamic_uniform <= limits.max_dynamic_uniform_buffers_per_pipeline_layout,
        "too many dynamic uniform buffers",
        loc,
    )
    valid &= gpu_validate(
        device,
        dynamic_storage <= limits.max_dynamic_storage_buffers_per_pipeline_layout,
        "too many dynamic storage buffers",
        loc,
    )
    if !valid {
        return {}
    }

    impl_ptr, layout_handle := add_impl(
        &device_impl.bind_group_layouts,
        D3D11_Bind_Group_Layout_Impl {
            base = _Bind_Group_Layout_Impl{device = device},
        },
    )
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    for entry in entries {
        impl_ptr.entries[entry.binding] = entry
    }
    return new_handle(Bind_Group_Layout, device, layout_handle)
}

/*
Returns the layout's debug label.

Inputs:

- `bind_group_layout`: Layout whose label is queried.

Returns:

- The stored label string.
*/
d3d11_bind_group_layout_get_label :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> string {
    // Return the owned label text stored on the implementation.
    return d3d11_bind_group_layout_get_impl(bind_group_layout, loc).label
}

/*
Replaces the layout's debug label.

Inputs:

- `bind_group_layout`: Layout whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed, so passing the
  current label back in is safe.
*/
d3d11_bind_group_layout_set_label :: proc(
    bind_group_layout: Bind_Group_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_bind_group_layout_get_impl(bind_group_layout, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the bind group layout's reference count.

Inputs:

- `bind_group_layout`: Layout to retain.

Note:

- Balance with `d3d11_bind_group_layout_release`.
*/
d3d11_bind_group_layout_add_ref :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    impl := d3d11_bind_group_layout_get_impl(bind_group_layout, loc)
    // Retain the bind group layout implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 bind group layout.

Inputs:

- `bind_group_layout`: Layout handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference deletes the entries map and label and retires the device
  table entry.
*/
d3d11_bind_group_layout_release :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    if bind_group_layout == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(bind_group_layout.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.bind_group_layouts,
        unpack_handle(D3D11_Bind_Group_Layout_Handle, bind_group_layout.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        delete(impl.entries)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.bind_group_layouts, impl.handle)
    }
}

@(require_results)
d3d11_bind_group_layout_equivalent_impls :: proc(a, b: ^D3D11_Bind_Group_Layout_Impl) -> bool {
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
        _, a_external := a_entry.type.(External_Texture_Binding_Layout)
        _, b_external := b_entry.type.(External_Texture_Binding_Layout)
        if a_external || b_external {
            if !a_external || !b_external {
                return false
            }
        } else if a_entry.type != b_entry.type {
            return false
        }
    }
    return true
}

@(require_results)
d3d11_pipeline_bind_groups_validate :: proc(
    device: Device,
    layout: ^D3D11_Pipeline_Layout_Impl,
    bound_groups: [MAX_BIND_GROUPS]Bind_Group,
    loc := #caller_location,
) -> bool {
    // No pipeline layout means no bind group requirements.
    if layout == nil {
        return true
    }
    for index in 0 ..< layout.bind_group_layout_count {
        child := layout.bind_group_layouts[index]
        if child == {} {
            continue
        }
        child_impl := d3d11_bind_group_layout_get_impl(child, loc)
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
        group_device := d3d11_device_get_impl(group.device, loc)
        group_impl := dhm_get_if_valid(
            &group_device.bind_groups,
            unpack_handle(D3D11_Bind_Group_Handle, group.handle),
        )
        if group_impl == nil {
            gpu_report_validation_error(device, "bind group is not a live bind group", loc)
            return false
        }
        if group_impl.device != device {
            gpu_report_validation_error(device, "bind group belongs to another device", loc)
            return false
        }
        if !d3d11_bind_group_layout_equivalent_impls(group_impl.layout_impl, child_impl) {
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
