#+vet explicit-allocators
package gpu

/*
Compute pipeline lifetime and creation.

A `Compute_Pipeline` pairs a compute shader entry point with a pipeline layout.
Core validates the shader module and optional layout before the backend encodes
or allocates the native pipeline.
*/

/*
Handle to a compute pipeline.

A `Compute_Pipeline` represents a compute pipeline and its single shader stage.
It can be created with `device_create_compute_pipeline`.

Corresponds to [WebGPU
`GPUComputePipeline`](https://gpuweb.github.io/gpuweb/#compute-pipeline).
*/
Compute_Pipeline :: distinct Handle

/*
Describes a compute pipeline.

For use with `device_create_compute_pipeline`.

Corresponds to [WebGPU `GPUComputePipelineDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpucomputepipelinedescriptor).
*/
Compute_Pipeline_Descriptor :: struct {
    // Debug label of the pipeline.
    label:               string,
    // The layout of bind groups for this pipeline.
    //
    // An empty handle requests a default layout inferred from the shader.
    layout:              Pipeline_Layout,
    // The compiled shader module for this stage.
    module:              Shader_Module,
    // The name of the entry point in the compiled shader to use.
    //
    // If given, there must be a compute shader entry point with this name in
    // `module`. Otherwise, expect exactly one compute shader entry point in
    // `module`, which will be selected.
    entry_point:         string,
    // Advanced options for when this pipeline is compiled.
    compilation_options: Pipeline_Compilation_Options,
    // The pipeline cache to use when creating this pipeline.
    cache:               Pipeline_Cache,
}

/*
Creates a compute pipeline.

An empty `layout` requests a default layout inferred from the shader.

Inputs:

- `device`: Device that will own the compute pipeline.
- `descriptor`: Shader module, entry point, optional layout and compile options.

Returns:

- The new `Compute_Pipeline`, or `{}` when validation or creation fails.

Note:

- The shader module and non-empty layout must be live and owned by `device`.
*/
device_create_compute_pipeline :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    loc := #caller_location,
) -> Compute_Pipeline {
    api := _device_get_device_api_impl(device, loc)

    // Resolve the shader module and explicit layout through the safe metadata
    // hooks so stale, destroyed and foreign handles are rejected in core.
    // The entry point name must not be empty.
    valid := gpu_validate(
        device,
        descriptor.entry_point != "",
        "compute shader entry point is empty",
        loc,
    )

    // The shader module must be live and owned by the target device.
    module_impl := _shader_module_get_internal_impl(descriptor.module, loc)
    valid &= gpu_validate(
        device,
        module_impl != nil,
        "compute pipeline shader module is not live",
        loc,
    )
    if module_impl != nil {
        valid &= gpu_validate(
            device,
            module_impl.device == device,
            "compute pipeline shader module belongs to another device",
            loc,
        )
    }

    // An explicit layout must also be live and owned by the device; an empty
    // layout requests shader-inferred layout creation.
    if descriptor.layout != {} {
        layout_impl := _pipeline_layout_get_internal_impl(descriptor.layout, loc)
        valid &= gpu_validate(
            device,
            layout_impl != nil,
            "compute pipeline layout is not live",
            loc,
        )
        if layout_impl != nil {
            valid &= gpu_validate(
                device,
                layout_impl.device == device,
                "compute pipeline layout belongs to another device",
                loc,
            )
        }
    }

    valid &= pipeline_constants_validate_unique(device, descriptor.compilation_options.constants, loc)

    // Core validation failures never dispatch to the backend.
    if !valid {
        return {}
    }
    return api.create_compute_pipeline(device, descriptor, loc)
}

/*
Creates a compute pipeline asynchronously.

Core validates the descriptor before dispatching; validation failures report
`.Validation_Error` through `callback_info` and return an empty future.

Inputs:

- `device`: Device that will own the compute pipeline.
- `descriptor`: Shader module, entry point, optional layout and compile options.
- `callback_info`: Callback and userdata notified with the result.

Returns:

- A `Future` that resolves when compilation finishes, or `{}` when validation
  fails or the backend resolves synchronously.
*/
device_create_compute_pipeline_async :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    callback_info: Create_Compute_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    api := _device_get_device_api_impl(device, loc)

    // Report core validation failures through the callback, matching the
    // synchronous backend async helpers. The entry point name must not be empty.
    valid := gpu_validate(
        device,
        descriptor.entry_point != "",
        "compute shader entry point is empty",
        loc,
    )

    // The shader module must be live and owned by the target device.
    module_impl := _shader_module_get_internal_impl(descriptor.module, loc)
    valid &= gpu_validate(
        device,
        module_impl != nil,
        "compute pipeline shader module is not live",
        loc,
    )
    if module_impl != nil {
        valid &= gpu_validate(
            device,
            module_impl.device == device,
            "compute pipeline shader module belongs to another device",
            loc,
        )
    }

    // An explicit layout must also be live and owned by the device; an empty
    // layout requests shader-inferred layout creation.
    if descriptor.layout != {} {
        layout_impl := _pipeline_layout_get_internal_impl(descriptor.layout, loc)
        valid &= gpu_validate(
            device,
            layout_impl != nil,
            "compute pipeline layout is not live",
            loc,
        )
        if layout_impl != nil {
            valid &= gpu_validate(
                device,
                layout_impl.device == device,
                "compute pipeline layout belongs to another device",
                loc,
            )
        }
    }

    valid &= pipeline_constants_validate_unique(device, descriptor.compilation_options.constants, loc)

    // Notify the caller and skip dispatch when shared validation fails.
    if !valid {
        if callback_info.callback != nil {
            callback_info.callback(
                .Validation_Error,
                {},
                "",
                callback_info.userdata1,
                callback_info.userdata2,
            )
        }
        return {}
    }
    return api.create_compute_pipeline_async(device, descriptor, callback_info, loc)
}

/*
Returns the pipeline's bind group layout at `group_index`.

Inputs:

- `compute_pipeline`: Compute pipeline whose layout is queried.
- `group_index`: Bind group slot index.

Returns:

- The bind group layout for `group_index`, or `{}` on an out-of-range index.

Note:

- Groups created from this layout are only usable with this pipeline when it
  uses a default layout. An out-of-range index is reported as a validation error.
*/
compute_pipeline_get_bind_group_layout :: proc(
    compute_pipeline: Compute_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    api := _device_get_device_api_impl(compute_pipeline.device, loc)
    // The backend resolves the layout handle for the requested group slot.
    return api.compute_pipeline_get_bind_group_layout(compute_pipeline, group_index, loc)
}

/*
Returns the `Compute_Pipeline`'s debug label.

The string is owned by the pipeline and stays valid until the next
`compute_pipeline_set_label()` or until the pipeline is released.

Inputs:

- `compute_pipeline`: Compute pipeline whose label is queried.

Returns:

- The pipeline's current debug label.
*/
compute_pipeline_get_label :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> string {
    api := _device_get_device_api_impl(compute_pipeline.device, loc)
    // The backend owns the label storage for the pipeline.
    return api.compute_pipeline_get_label(compute_pipeline, loc)
}

/*
Sets the `Compute_Pipeline`'s debug label.

The pipeline keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `compute_pipeline`: Compute pipeline whose label is updated.
- `label`: New debug label.
*/
compute_pipeline_set_label :: proc(
    compute_pipeline: Compute_Pipeline,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pipeline.device, loc)
    // Let the backend copy the label into pipeline-owned storage.
    api.compute_pipeline_set_label(compute_pipeline, label, loc)
}

/*
Increments the compute pipeline's reference count.

Inputs:

- `compute_pipeline`: Pipeline receiving another reference.

Note:

- Every `compute_pipeline_add_ref()` call must be balanced by
  `compute_pipeline_release()`.
*/
compute_pipeline_add_ref :: proc(compute_pipeline: Compute_Pipeline, loc := #caller_location) {
    api := _device_get_device_api_impl(compute_pipeline.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.compute_pipeline_add_ref(compute_pipeline, loc)
}

/*
Decrements the compute pipeline's reference count, destroying it at zero.

Inputs:

- `compute_pipeline`: Pipeline whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
compute_pipeline_release :: proc(compute_pipeline: Compute_Pipeline, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if compute_pipeline == {} {
        return
    }
    api := _device_get_device_api_impl(compute_pipeline.device, loc)
    // Let the backend drop its reference and free at zero.
    api.compute_pipeline_release(compute_pipeline, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared compute-pipeline state embedded at the start of every native implementation.
*/
_Compute_Pipeline_Impl :: struct {
    // Backend device that owns the pipeline.
    device:          Device,
    // Bind group layout used by the pipeline.
    layout:          Pipeline_Layout,
    ref:             Ref_Count_Type,
    // True when `layout` was inferred from the shader instead of user-supplied.
    is_empty_layout: bool,
}

/*
Returns the shared implementation header behind a compute-pipeline handle.

Inputs:

- `compute_pipeline`: Non-empty compute-pipeline handle.

Returns:

- The backend-specific implementation header.
*/
_compute_pipeline_get_internal_impl :: #force_inline proc "contextless" (
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^_Compute_Pipeline_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(compute_pipeline != {}, "invalid compute pipeline", loc)
    api := _device_get_device_api_impl(compute_pipeline.device, loc)
    return api.compute_pipeline_get_internal_impl(compute_pipeline, loc)
}
