#+build windows
#+vet explicit-allocators
package gpu

import hm "core:container/handle_map"
import "core:strings"

import "vendor:directx/d3d11"

D3D11_Compute_Pipeline_Handle :: distinct hm.Handle64
D3D11_DHM_Compute_Pipelines   :: DHM_Resource(
    D3D11_Compute_Pipeline_Impl,
    D3D11_Compute_Pipeline_Handle,
)

D3D11_Compute_Pipeline_Impl :: struct {
    using base:       _Compute_Pipeline_Impl,
    handle:           D3D11_Compute_Pipeline_Handle,
    label:            string,
    compute_shader:   ^d3d11.IComputeShader,
    module:           Shader_Module,
    compiled_shader:  ^D3D11_Compiled_Shader,
    layout_impl:      ^D3D11_Pipeline_Layout_Impl,
    // Per bind group bitmask of shader stages using it (4=CS).
    group_stage_mask: [MAX_BIND_GROUPS]u8,
}

@(require_results)
d3d11_compute_pipeline_get_impl :: #force_inline proc "contextless" (
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^D3D11_Compute_Pipeline_Impl {
    device_impl := d3d11_device_get_impl(compute_pipeline.device, loc)
    return get_handle_impl(&device_impl.compute_pipelines, compute_pipeline.handle, loc)
}

@(require_results)
d3d11_compute_pipeline_get_internal_impl :: proc "contextless" (
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^_Compute_Pipeline_Impl {
    return &d3d11_compute_pipeline_get_impl(compute_pipeline, loc).base
}

d3d11_create_compute_pipeline :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    loc := #caller_location,
) -> Compute_Pipeline {
    device_impl := d3d11_device_get_impl(device, loc)

    module_state := _shader_module_get_internal_impl(descriptor.module, loc)
    if module_state == nil {
        gpu_report_validation_error(device, "compute pipeline shader module is not live", loc)
        return {}
    }
    if module_state.device != device {
        gpu_report_validation_error(
            device,
            "compute pipeline shader module belongs to another device",
            loc,
        )
        return {}
    }
    if descriptor.entry_point == "" {
        gpu_report_validation_error(device, "compute pipeline entry point is empty", loc)
        return {}
    }

    is_empty_layout := descriptor.layout == {}
    layout_impl: ^D3D11_Pipeline_Layout_Impl
    if !is_empty_layout {
        layout_state := _pipeline_layout_get_internal_impl(descriptor.layout, loc)
        if layout_state == nil {
            gpu_report_validation_error(device, "compute pipeline layout is not live", loc)
            return {}
        }
        if layout_state.device != device {
            gpu_report_validation_error(
                device,
                "compute pipeline layout belongs to another device",
                loc,
            )
            return {}
        }
        layout_impl = d3d11_pipeline_layout_get_impl(descriptor.layout, loc)
    }

    module := d3d11_shader_module_get_impl(descriptor.module, loc)
    compiled, msg, ok := d3d11_shader_module_get_compiled_shader(
        module,
        .Compute,
        layout_impl,
        descriptor.entry_point,
        loc,
    )
    if !ok {
        gpu_report_validation_error(device, msg, loc)
        return {}
    }

    group_stage_mask: [MAX_BIND_GROUPS]u8
    if compiled != nil {
        for binding in compiled.bindings {
            if binding.group < MAX_BIND_GROUPS {
                group_stage_mask[binding.group] |= 4
            }
        }
    }
    pipeline_impl, pipeline_handle := add_impl(
        &device_impl.compute_pipelines,
        D3D11_Compute_Pipeline_Impl {
            base = _Compute_Pipeline_Impl {
                device          = device,
                layout          = descriptor.layout,
                is_empty_layout = is_empty_layout,
            },
            compute_shader = compiled.compute_shader,
            module = descriptor.module,
            compiled_shader = compiled,
            layout_impl = layout_impl,
            group_stage_mask = group_stage_mask,
        },
    )
    pipeline_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    if !is_empty_layout {
        d3d11_pipeline_layout_add_ref(descriptor.layout, loc)
    }
    d3d11_shader_module_add_ref(descriptor.module, loc)
    return new_handle(Compute_Pipeline, device, pipeline_handle)
}

d3d11_create_compute_pipeline_async :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    callback_info: Create_Compute_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    pipeline := d3d11_create_compute_pipeline(device, descriptor, loc)
    if callback_info.callback != nil {
        status := pipeline == {} ? Create_Pipeline_Async_Status.Validation_Error : .Success
        callback_info.callback(
            status,
            pipeline,
            "",
            callback_info.userdata1,
            callback_info.userdata2,
        )
    } else if pipeline != {} {
        d3d11_compute_pipeline_release(pipeline, loc)
    }
    return {}
}

d3d11_compute_pipeline_get_bind_group_layout :: proc(
    compute_pipeline: Compute_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := d3d11_compute_pipeline_get_impl(compute_pipeline, loc)
    limits := _device_get_internal_impl(impl.device, loc).limits
    if group_index >= limits.max_bind_groups {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
    if impl.layout == {} {
        return {}
    }
    layout_impl := d3d11_pipeline_layout_get_impl(impl.layout, loc)
    if group_index >= layout_impl.bind_group_layout_count {
        return {}
    }
    return layout_impl.bind_group_layouts[group_index]
}

d3d11_compute_pipeline_get_label :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> string {
    return d3d11_compute_pipeline_get_impl(compute_pipeline, loc).label
}

d3d11_compute_pipeline_set_label :: proc(
    compute_pipeline: Compute_Pipeline,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_compute_pipeline_get_impl(compute_pipeline, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

d3d11_compute_pipeline_add_ref :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    impl := d3d11_compute_pipeline_get_impl(compute_pipeline, loc)
    add_ref(impl, loc)
}

d3d11_compute_pipeline_release :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    if compute_pipeline == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(compute_pipeline.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.compute_pipelines,
        unpack_handle(D3D11_Compute_Pipeline_Handle, compute_pipeline.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        if impl.module != {} {
            d3d11_shader_module_release(impl.module, loc)
        }
        if impl.layout != {} {
            d3d11_pipeline_layout_release(impl.layout, loc)
        }
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.compute_pipelines, impl.handle)
    }
}
