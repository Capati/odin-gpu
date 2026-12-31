#+build windows
#+vet explicit-allocators
package gpu

import hm "core:container/handle_map"
import "core:strings"

import "vendor:directx/d3d11"

/*
D3D11 compute pipeline creation, metadata and lifetime management.

Pipelines resolve a compiled compute shader against an optional pipeline layout,
cache per-bind-group stage masks, retain the shader module and layout, and expose
bind-group-layout lookup plus label and reference-count APIs.
*/

/*
Handle identifying a compute pipeline in the D3D11 device table.
*/
D3D11_Compute_Pipeline_Handle :: distinct hm.Handle64
/*
Handle-to-implementation table for D3D11 compute pipelines.
*/
D3D11_DHM_Compute_Pipelines   :: DHM_Resource(
    D3D11_Compute_Pipeline_Impl,
    D3D11_Compute_Pipeline_Handle,
)

/*
State for one D3D11 compute pipeline.

Retains the shader module and optional pipeline layout, caches the compiled
compute shader object and tracks which bind groups are referenced by the shader.
*/
D3D11_Compute_Pipeline_Impl :: struct {
    // Shared pipeline fields: device, layout and empty-layout flag.
    using base:       _Compute_Pipeline_Impl,
    // Key of this pipeline in the device compute pipeline table.
    handle:           D3D11_Compute_Pipeline_Handle,
    // Owned debug label text.
    label:            string,
    // Native D3D11 compute shader used for dispatch.
    compute_shader:   ^d3d11.IComputeShader,
    // Retained shader module that owns the compiled shader variant.
    module:           Shader_Module,
    // Cached compiled shader metadata for this pipeline.
    compiled_shader:  ^D3D11_Compiled_Shader,
    // Resolved pipeline layout implementation, or nil for the empty layout.
    layout_impl:      ^D3D11_Pipeline_Layout_Impl,
    // Per bind group bitmask of shader stages using it (4=CS).
    group_stage_mask: [MAX_BIND_GROUPS]u8,
}

/*
Resolves a compute pipeline handle to its D3D11 implementation.

Inputs:

- `compute_pipeline`: Pipeline handle to look up.

Returns:

- Pointer to the live `D3D11_Compute_Pipeline_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
d3d11_compute_pipeline_get_impl :: #force_inline proc "contextless" (
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^D3D11_Compute_Pipeline_Impl {
    // Resolve through the owning device's compute pipeline table.
    device_impl := d3d11_device_get_impl(compute_pipeline.device, loc)
    return get_handle_impl(&device_impl.compute_pipelines, compute_pipeline.handle, loc)
}

/*
Returns the shared `_Compute_Pipeline_Impl` portion of a pipeline.

Inputs:

- `compute_pipeline`: Pipeline handle to resolve.

Returns:

- Pointer to the shared compute-pipeline header.

Note:

- Panics through `d3d11_compute_pipeline_get_impl` when invalid.
*/
@(require_results)
d3d11_compute_pipeline_get_internal_impl :: proc "contextless" (
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^_Compute_Pipeline_Impl {
    // The shared pipeline header is embedded in the D3D11 implementation.
    return &d3d11_compute_pipeline_get_impl(compute_pipeline, loc).base
}

/*
Creates a D3D11 compute pipeline from a compiled compute shader.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Pipeline descriptor with module, layout, entry point and label.

Returns:

- A new `Compute_Pipeline` handle, or `{}` when shader lookup or validation
  fails.

Note:

- An empty layout disables layout validation and layout retention.
- The pipeline retains both the shader module and non-empty layout after
  resolving the compiled shader.
*/
d3d11_create_compute_pipeline :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    loc := #caller_location,
) -> Compute_Pipeline {
    device_impl := d3d11_device_get_impl(device, loc)

    // Resolve the optional pipeline layout before compiling the shader variant.
    layout_handle := descriptor.layout
    is_empty_layout := descriptor.layout == {}
    layout_impl: ^D3D11_Pipeline_Layout_Impl
    if !is_empty_layout {
        layout_impl = d3d11_pipeline_layout_get_impl(descriptor.layout, loc)
    }

    // Infer a layout from reflected shader metadata when none was supplied.
    module := d3d11_shader_module_get_impl(descriptor.module, loc)
    owns_inferred_layout := false
    if is_empty_layout &&
       !(module.is_package && len(descriptor.compilation_options.constants) > 0) {
        inferred_stage, has_inferred := d3d11_shader_module_inferred_stage(
            module,
            .Compute,
            descriptor.entry_point,
            loc,
        )
        if has_inferred &&
           (len(inferred_stage.bindings) > 0 || inferred_stage.immediate_size > 0) {
            inferred := pipeline_layout_infer(
                device,
                []Pipeline_Layout_Inferred_Stage{inferred_stage},
                {
                    label           = descriptor.label,
                    keep_child_refs = false,
                },
                loc,
            )
            if inferred == {} {
                return {}
            }
            layout_handle = inferred
            is_empty_layout = false
            layout_impl = d3d11_pipeline_layout_get_impl(inferred, loc)
            owns_inferred_layout = true
        }
    }
    defer if owns_inferred_layout {
        d3d11_pipeline_layout_release(layout_handle, loc)
    }

    // Compile or validate the compute shader against the resolved layout.
    compiled, msg, ok := d3d11_shader_module_get_compiled_shader_with_constants(
        module,
        .Compute,
        layout_impl,
        descriptor.entry_point,
        descriptor.compilation_options.constants,
        loc,
    )
    if !ok {
        gpu_report_validation_error(device, msg, loc)
        return {}
    }

    // Build the per-bind-group stage mask; compute shaders use stage bit 4.
    group_stage_mask: [MAX_BIND_GROUPS]u8
    if compiled != nil {
        for binding in compiled.bindings {
            if binding.group < MAX_BIND_GROUPS {
                group_stage_mask[binding.group] |= 4
            }
        }
    }
    // Publish the pipeline implementation and its cached compiled shader.
    pipeline_impl, pipeline_handle := add_impl(
        &device_impl.compute_pipelines,
        D3D11_Compute_Pipeline_Impl {
            base = _Compute_Pipeline_Impl {
                device          = device,
                layout          = layout_handle,
                is_empty_layout = is_empty_layout,
            },
            compute_shader = compiled.compute_shader,
            module = descriptor.module,
            compiled_shader = compiled,
            layout_impl = layout_impl,
            group_stage_mask = group_stage_mask,
        },
    )
    // Clone the label and retain the layout (if any) and shader module.
    pipeline_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    if descriptor.layout != {} {
        d3d11_pipeline_layout_add_ref(descriptor.layout, loc)
    }
    d3d11_shader_module_add_ref(descriptor.module, loc)
    owns_inferred_layout = false
    return new_handle(Compute_Pipeline, device, pipeline_handle)
}

/*
Creates a compute pipeline and reports completion through an optional callback.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Pipeline descriptor.
- `callback_info`: Optional async callback and userdata.

Returns:

- An empty `Future` (creation completes immediately).

Note:

- When a callback is supplied it receives the status and pipeline handle; when
  no callback is supplied a successful pipeline is released immediately.
*/
d3d11_create_compute_pipeline_async :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    callback_info: Create_Compute_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    pipeline := d3d11_create_compute_pipeline(device, descriptor, loc)
    // Deliver immediate completion through the callback or release the handle.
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

/*
Returns the bind-group layout at `group_index` from a pipeline's layout.

Inputs:

- `compute_pipeline`: Pipeline whose layout is queried.
- `group_index`: Bind-group index to retrieve.

Returns:

- The bind-group layout handle, or `{}` when the index is out of device or
  layout bounds, or the pipeline has no explicit layout.

Note:

- Out-of-device-limit indices report a validation error.
*/
d3d11_compute_pipeline_get_bind_group_layout :: proc(
    compute_pipeline: Compute_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := d3d11_compute_pipeline_get_impl(compute_pipeline, loc)
    // Reject indices beyond the device limit, then handle the empty layout.
    limits := _device_get_internal_impl(impl.device, loc).limits
    if group_index >= limits.max_bind_groups {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
    if impl.layout == {} {
        return {}
    }
    // Resolve the explicit layout and bounds-check the group index.
    layout_impl := d3d11_pipeline_layout_get_impl(impl.layout, loc)
    if group_index >= layout_impl.bind_group_layout_count {
        return {}
    }
    return layout_impl.bind_group_layouts[group_index]
}

/*
Returns the compute pipeline's debug label.

Inputs:

- `compute_pipeline`: Pipeline whose label is queried.

Returns:

- The stored label string.
*/
d3d11_compute_pipeline_get_label :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the pipeline implementation.
    return d3d11_compute_pipeline_get_impl(compute_pipeline, loc).label
}

/*
Replaces the compute pipeline's debug label.

Inputs:

- `compute_pipeline`: Pipeline whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed.
*/
d3d11_compute_pipeline_set_label :: proc(
    compute_pipeline: Compute_Pipeline,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_compute_pipeline_get_impl(compute_pipeline, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the compute pipeline's reference count.

Inputs:

- `compute_pipeline`: Pipeline to retain.

Note:

- Balance with `d3d11_compute_pipeline_release`.
*/
d3d11_compute_pipeline_add_ref :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    impl := d3d11_compute_pipeline_get_impl(compute_pipeline, loc)
    // Retain the compute pipeline implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 compute pipeline.

Inputs:

- `compute_pipeline`: Pipeline handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference releases the retained shader module and layout, frees the
  label and retires the device table entry.
*/
d3d11_compute_pipeline_release :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    // Empty handles name no live pipeline.
    if compute_pipeline == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(compute_pipeline.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.compute_pipelines,
        unpack_handle(D3D11_Compute_Pipeline_Handle, compute_pipeline.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Release retained module/layout refs, label and table entry.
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
