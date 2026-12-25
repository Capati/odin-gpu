#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

import "vendor:directx/d3d11"

D3D11_MAX_CBV_SLOTS                   :: 14
D3D11_INTERNAL_CBV_SLOT               :: 13
D3D11_INTERNAL_CBV_SIZE               :: 96
D3D11_IMMEDIATE_FIRST_VERTEX_OFFSET   :: 64
D3D11_IMMEDIATE_FIRST_INSTANCE_OFFSET :: 68
D3D11_IMMEDIATE_NUM_WORKGROUPS_OFFSET :: 80
D3D11_MAX_SRV_SLOTS                   :: 128
D3D11_MAX_SAMPLER_SLOTS               :: 16

D3D11_Binding_Class :: enum u8 {
    Cbv,
    Srv,
    Sampler,
    Uav,
}

D3D11_Layout_Binding_Info :: struct {
    class:    D3D11_Binding_Class,
    visible:  Shader_Stages,
    external: bool,
}

D3D11_Pipeline_Layout_Handle :: distinct hm.Handle64
D3D11_DHM_Pipeline_Layouts   :: DHM_Resource(
    D3D11_Pipeline_Layout_Impl,
    D3D11_Pipeline_Layout_Handle,
)

D3D11_Pipeline_Layout_Impl :: struct {
    using base:              _Pipeline_Layout_Impl,
    bind_group_layouts:      [MAX_BIND_GROUPS]Bind_Group_Layout,
    bind_group_layout_count: u32,
    bindings:                [MAX_BIND_GROUPS]map[u32]D3D11_Layout_Binding_Info,
    immediate_size:          u32,
    handle:                  D3D11_Pipeline_Layout_Handle,
    label:                   string,
}

d3d11_binding_layout_class :: proc "contextless" (
    entry: Bind_Group_Layout_Entry,
) -> (
    D3D11_Binding_Class,
    bool,
) {
    #partial switch t in entry.type {
    case Buffer_Binding_Layout:
        switch t.type {
        case .Uniform:
            return .Cbv, true
        case .Storage:
            return .Uav, true
        case .Read_Only_Storage:
            return .Srv, true
        case .Binding_Not_Used, .Undefined:
        case:
        }
    case Sampler_Binding_Layout:
        return .Sampler, true
    case Texture_Binding_Layout:
        return .Srv, true
    case Storage_Texture_Binding_Layout:
        access := t.access
        if access == .Undefined {
            access = .Write_Only
        }
        if access == .Read_Only {
            return .Srv, true
        }
        return .Uav, true
    case External_Texture_Binding_Layout:
        // External textures bind three SRVs and a CBV; `.Srv` is the primary
        // class used for register-limit accounting.
        return .Srv, true
    case:
    }
    return {}, false
}

@(require_results)
d3d11_pipeline_layout_get_impl :: #force_inline proc "contextless" (
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^D3D11_Pipeline_Layout_Impl {
    device_impl := d3d11_device_get_impl(pipeline_layout.device, loc)
    return get_handle_impl(&device_impl.pipeline_layouts, pipeline_layout.handle, loc)
}

@(require_results)
d3d11_pipeline_layout_get_internal_impl :: proc "contextless" (
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^_Pipeline_Layout_Impl {
    return &d3d11_pipeline_layout_get_impl(pipeline_layout, loc).base
}

@(require_results)
d3d11_pipeline_layout_build_table :: proc(
    device: Device,
    layout: ^D3D11_Pipeline_Layout_Impl,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> bool {
    device_impl := d3d11_device_get_impl(device, loc)
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
    max_uav_slots: u32 = D3D11_MAX_UAV_SLOTS
    if adapter_impl.caps.max_feature_level < ._11_1 {
        // Feature level 11.0 only exposes the PS/CS UAV register window.
        max_uav_slots = u32(d3d11.PS_CS_UAV_REGISTER_COUNT)
    }

    layout.bind_group_layout_count = u32(len(descriptor.bind_group_layouts))
    layout.immediate_size = descriptor.immediate_size
    stage_counts: [3][4]u32

    for bgl, group in descriptor.bind_group_layouts {
        if group >= MAX_BIND_GROUPS {
            break
        }
        layout.bind_group_layouts[group] = bgl
        if bgl == {} {
            continue
        }
        bgl_impl := d3d11_bind_group_layout_get_impl(bgl, loc)
        if layout.bindings[group] == nil {
            layout.bindings[group] = make(
                map[u32]D3D11_Layout_Binding_Info,
                len(bgl_impl.entries),
                device_impl.allocator,
            )
        }
        for key, entry in bgl_impl.entries {
            class, ok := d3d11_binding_layout_class(entry)
            if !ok {
                continue
            }
            _, is_external := entry.type.(External_Texture_Binding_Layout)
            layout.bindings[group][key] = D3D11_Layout_Binding_Info {
                class    = class,
                visible  = entry.visibility,
                external = is_external,
            }
            for stage in 0 ..< 3 {
                if d3d11_stage_visible(entry.visibility, stage) {
                    if is_external {
                        stage_counts[stage][int(D3D11_Binding_Class.Srv)] += 3
                        stage_counts[stage][int(D3D11_Binding_Class.Cbv)] += 1
                    } else {
                        stage_counts[stage][int(class)] += 1
                    }
                }
            }
        }
    }

    for stage in 0 ..< 3 {
        if stage_counts[stage][int(D3D11_Binding_Class.Cbv)] > D3D11_MAX_CBV_SLOTS - 1 ||
           stage_counts[stage][int(D3D11_Binding_Class.Srv)] > D3D11_MAX_SRV_SLOTS ||
           stage_counts[stage][int(D3D11_Binding_Class.Sampler)] > D3D11_MAX_SAMPLER_SLOTS ||
           stage_counts[stage][int(D3D11_Binding_Class.Uav)] > max_uav_slots {
            gpu_report_validation_error(
                device,
                "pipeline layout exceeds D3D11 register limits",
                loc,
            )
            return false
        }
    }

    return true
}

@(require_results)
d3d11_pipeline_layout_validate :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> bool {
    valid := true
    limits := _device_get_internal_impl(device, loc).limits
    valid &= gpu_validate(
        device,
        u32(len(descriptor.bind_group_layouts)) <= limits.max_bind_groups,
        "pipeline layout exceeds max_bind_groups",
        loc,
    )
    valid &= gpu_validate(
        device,
        descriptor.immediate_size % 4 == 0,
        "pipeline layout immediate size must be 4-byte aligned",
        loc,
    )
    valid &= gpu_validate(
        device,
        descriptor.immediate_size <= limits.max_immediate_size,
        "pipeline layout immediate size exceeds max_immediate_size",
        loc,
    )

    uniform_counts: [3]u32
    storage_counts: [3]u32
    sampled_counts: [3]u32
    sampler_counts: [3]u32
    storage_texture_counts: [3]u32
    dynamic_uniform: u32
    dynamic_storage: u32

    for bgl in descriptor.bind_group_layouts {
        if bgl == {} {
            continue
        }
        bgl_device := d3d11_device_get_impl(bgl.device, loc)
        layout_impl := dhm_get_if_valid(
            &bgl_device.bind_group_layouts,
            unpack_handle(D3D11_Bind_Group_Layout_Handle, bgl.handle),
        )
        if layout_impl == nil {
            gpu_report_validation_error(
                device,
                "pipeline layout names a non-live bind group layout",
                loc,
            )
            valid = false
            continue
        }
        if intr.atomic_load_explicit(&layout_impl.ref, .Relaxed) == 0 {
            gpu_report_validation_error(
                device,
                "pipeline layout names a released bind group layout",
                loc,
            )
            valid = false
            continue
        }
        if layout_impl.device != device {
            gpu_report_validation_error(device, "bind group layout belongs to another device", loc)
            valid = false
            continue
        }
        for _, entry in layout_impl.entries {
            array_count := entry.count == 0 ? 1 : entry.count
            #partial switch t in entry.type {
            case Buffer_Binding_Layout:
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
                    }
                }
            case Texture_Binding_Layout:
                for stage in 0 ..< 3 {
                    if d3d11_stage_visible(entry.visibility, stage) {
                        sampled_counts[stage] += array_count
                    }
                }
            case Sampler_Binding_Layout:
                for stage in 0 ..< 3 {
                    if d3d11_stage_visible(entry.visibility, stage) {
                        sampler_counts[stage] += array_count
                    }
                }
            case Storage_Texture_Binding_Layout:
                for stage in 0 ..< 3 {
                    if d3d11_stage_visible(entry.visibility, stage) {
                        storage_texture_counts[stage] += array_count
                    }
                }
            case External_Texture_Binding_Layout:
                for stage in 0 ..< 3 {
                    if d3d11_stage_visible(entry.visibility, stage) {
                        sampled_counts[stage] += 3
                        uniform_counts[stage] += 1
                    }
                }
            case:
            }
        }
    }

    for stage in 0 ..< 3 {
        valid &= gpu_validate(
            device,
            uniform_counts[stage] <= limits.max_uniform_buffers_per_shader_stage,
            "pipeline layout has too many uniform buffers for a stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            storage_counts[stage] <= limits.max_storage_buffers_per_shader_stage,
            "pipeline layout has too many storage buffers for a stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampled_counts[stage] <= limits.max_sampled_textures_per_shader_stage,
            "pipeline layout has too many sampled textures for a stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampler_counts[stage] <= limits.max_samplers_per_shader_stage,
            "pipeline layout has too many samplers for a stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            storage_texture_counts[stage] <= limits.max_storage_textures_per_shader_stage,
            "pipeline layout has too many storage textures for a stage",
            loc,
        )
    }
    valid &= gpu_validate(
        device,
        dynamic_uniform <= limits.max_dynamic_uniform_buffers_per_pipeline_layout,
        "pipeline layout has too many dynamic uniform buffers",
        loc,
    )
    valid &= gpu_validate(
        device,
        dynamic_storage <= limits.max_dynamic_storage_buffers_per_pipeline_layout,
        "pipeline layout has too many dynamic storage buffers",
        loc,
    )
    return valid
}

d3d11_pipeline_layout_drop_children :: proc(
    layout: ^D3D11_Pipeline_Layout_Impl,
    loc := #caller_location,
) {
    for i in 0 ..< layout.bind_group_layout_count {
        bgl := layout.bind_group_layouts[i]
        if bgl != {} {
            d3d11_bind_group_layout_release(bgl, loc)
        }
    }
    for i in 0 ..< MAX_BIND_GROUPS {
        if layout.bindings[i] != nil {
            delete(layout.bindings[i])
        }
    }
}

d3d11_create_pipeline_layout :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> Pipeline_Layout {
    device_impl := d3d11_device_get_impl(device, loc)
    if !d3d11_pipeline_layout_validate(device, descriptor, loc) {
        return {}
    }

    layout_impl, layout_handle := add_impl(
        &device_impl.pipeline_layouts,
        D3D11_Pipeline_Layout_Impl {
            base = _Pipeline_Layout_Impl{device = device},
        },
    )
    layout_impl.label = strings.clone(descriptor.label, device_impl.allocator)

    if !d3d11_pipeline_layout_build_table(device, layout_impl, descriptor, loc) {
        d3d11_pipeline_layout_drop_children(layout_impl, loc)
        delete(layout_impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.pipeline_layouts, layout_handle)
        return {}
    }

    for i in 0 ..< layout_impl.bind_group_layout_count {
        bgl := layout_impl.bind_group_layouts[i]
        if bgl != {} {
            d3d11_bind_group_layout_add_ref(bgl, loc)
        }
    }

    return new_handle(Pipeline_Layout, device, layout_handle)
}

d3d11_pipeline_layout_get_label :: proc(
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> string {
    return d3d11_pipeline_layout_get_impl(pipeline_layout, loc).label
}

d3d11_pipeline_layout_set_label :: proc(
    pipeline_layout: Pipeline_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_pipeline_layout_get_impl(pipeline_layout, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

d3d11_pipeline_layout_add_ref :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    impl := d3d11_pipeline_layout_get_impl(pipeline_layout, loc)
    add_ref(impl, loc)
}

d3d11_pipeline_layout_release :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    if pipeline_layout == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(pipeline_layout.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.pipeline_layouts,
        unpack_handle(D3D11_Pipeline_Layout_Handle, pipeline_layout.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        d3d11_pipeline_layout_drop_children(impl, loc)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.pipeline_layouts, impl.handle)
    }
}

d3d11_bind_group_layout_impl_lookup :: proc(
    device: Device,
    bgl: Bind_Group_Layout,
    loc := #caller_location,
) -> ^D3D11_Bind_Group_Layout_Impl {
    if bgl == {} {
        return nil
    }
    if bgl.device != device {
        bgl_device := d3d11_device_get_impl(bgl.device, loc)
        return dhm_get_if_valid(
            &bgl_device.bind_group_layouts,
            unpack_handle(D3D11_Bind_Group_Layout_Handle, bgl.handle),
        )
    }
    device_impl := d3d11_device_get_impl(device, loc)
    return dhm_get_if_valid(
        &device_impl.bind_group_layouts,
        unpack_handle(D3D11_Bind_Group_Layout_Handle, bgl.handle),
    )
}
