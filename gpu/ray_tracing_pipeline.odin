#+vet explicit-allocators
package gpu

/*
Handle to a ray tracing pipeline.

A `Ray_Tracing_Pipeline` bundles a ray generation shader, a miss shader and
zero or more triangle intersection groups. Create it with
`device_create_ray_tracing_pipeline` and trace rays with a
`Ray_Tracing_Pass`.
*/
Ray_Tracing_Pipeline :: distinct Handle

/*
One shader stage of a ray tracing pipeline.
*/
Ray_Tracing_Stage :: struct {
    // The compiled shader module for this stage.
    module:              Shader_Module,
    // The name of the entry point in the compiled shader to use.
    //
    // There must be an entry point with this name and the stage required by
    // the slot (ray generation, miss, closest-hit or any-hit) in `module`.
    entry_point:         string,
    // Advanced options for when this pipeline is compiled.
    compilation_options: Pipeline_Compilation_Options,
}

/*
Describes one triangle intersection group of a ray tracing pipeline.
*/
Ray_Tracing_Intersection_Descriptor :: struct {
    // Stage invoked for the closest hit on a triangle.
    closest_hit: Ray_Tracing_Stage,
    // Optional stage invoked for every candidate hit on a triangle.
    any_hit:     Maybe(Ray_Tracing_Stage),
}

/*
Describes a ray tracing pipeline.

For use with `device_create_ray_tracing_pipeline`.
*/
Ray_Tracing_Pipeline_Descriptor :: struct {
    // Debug label of the pipeline.
    label:               string,
    // The layout of bind groups for this pipeline.
    //
    // An empty handle requests a default layout inferred from the shaders.
    layout:              Pipeline_Layout,
    // The ray generation stage, invoked by `ray_tracing_pass_trace_rays`.
    ray_generation:      Ray_Tracing_Stage,
    // The miss stage, invoked when a ray does not hit any instance.
    miss:                Ray_Tracing_Stage,
    // The triangle intersection groups. The first group is addressed by
    // `Tlas_Instance.intersection_index == 0`, the second by `1`, and so on.
    intersections:       []Ray_Tracing_Intersection_Descriptor,
    // Maximum number of nested `traceRay` calls. Ray generation runs at depth
    // zero, so a shader that calls `traceRay` needs at least `1`.
    max_recursion_depth: u32,
    // The pipeline cache to use when creating this pipeline.
    cache:               Pipeline_Cache,
}

/*
Creates a ray tracing pipeline.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Shader stages, intersection groups, layout and recursion depth.

Returns:

- The new `Ray_Tracing_Pipeline`, or `{}` when validation or creation fails.

Note:

- Requires the `Ray_Tracing_Pipelines` feature. Invalid descriptors are reported
  through the device's validation path.
*/
device_create_ray_tracing_pipeline :: proc(
    device: Device,
    descriptor: Ray_Tracing_Pipeline_Descriptor,
    loc := #caller_location,
) -> Ray_Tracing_Pipeline {
    api := _device_get_device_api_impl(device, loc)
    // Backend compiles native ray-tracing pipeline state.
    return api.create_ray_tracing_pipeline(device, descriptor, loc)
}

/*
Returns the pipeline's bind group layout at `group_index`.

Inputs:

- `ray_tracing_pipeline`: Pipeline whose layout is queried.
- `group_index`: Bind group slot index.

Returns:

- The bind group layout for `group_index`, or `{}` on an out-of-range index.

Note:

- Groups created from this layout are only usable with this pipeline when it
  uses a default layout.
*/
ray_tracing_pipeline_get_bind_group_layout :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    api := _device_get_device_api_impl(ray_tracing_pipeline.device, loc)
    // The backend resolves the layout handle for the requested group slot.
    return api.ray_tracing_pipeline_get_bind_group_layout(ray_tracing_pipeline, group_index, loc)
}

/*
Returns the `Ray_Tracing_Pipeline`'s debug label.

Inputs:

- `ray_tracing_pipeline`: Pipeline whose label is queried.

Returns:

- The pipeline's current debug label.
*/
ray_tracing_pipeline_get_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> string {
    api := _device_get_device_api_impl(ray_tracing_pipeline.device, loc)
    // The backend owns the label storage for the pipeline.
    return api.ray_tracing_pipeline_get_label(ray_tracing_pipeline, loc)
}

/*
Sets the `Ray_Tracing_Pipeline`'s debug label.

Inputs:

- `ray_tracing_pipeline`: Pipeline whose label is updated.
- `label`: New debug label.
*/
ray_tracing_pipeline_set_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pipeline.device, loc)
    // Let the backend copy the label into pipeline-owned storage.
    api.ray_tracing_pipeline_set_label(ray_tracing_pipeline, label, loc)
}

/*
Increments the ray tracing pipeline's reference count.

Inputs:

- `ray_tracing_pipeline`: Pipeline receiving another reference.
*/
ray_tracing_pipeline_add_ref :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pipeline.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.ray_tracing_pipeline_add_ref(ray_tracing_pipeline, loc)
}

/*
Decrements the ray tracing pipeline's reference count, destroying it at zero.

Inputs:

- `ray_tracing_pipeline`: Pipeline whose reference is released.
*/
ray_tracing_pipeline_release :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    // Empty handles carry no backend state to release.
    if ray_tracing_pipeline == {} {
        return
    }
    api := _device_get_device_api_impl(ray_tracing_pipeline.device, loc)
    // Let the backend drop its reference and free at zero.
    api.ray_tracing_pipeline_release(ray_tracing_pipeline, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared ray-tracing-pipeline state embedded at the start of every native implementation.
*/
_Ray_Tracing_Pipeline_Impl :: struct {
    // Backend device that owns the pipeline.
    device:          Device,
    // Bind group layout used by the pipeline.
    layout:          Pipeline_Layout,
    ref:             Ref_Count_Type,
    // True when `layout` was inferred from the shaders.
    is_empty_layout: bool,
}

/*
Returns the shared implementation header behind a ray-tracing-pipeline handle.

Inputs:

- `ray_tracing_pipeline`: Non-empty ray-tracing-pipeline handle.

Returns:

- The backend-specific implementation header.
*/
_ray_tracing_pipeline_get_internal_impl :: #force_inline proc "contextless" (
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> ^_Ray_Tracing_Pipeline_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(ray_tracing_pipeline != {}, "invalid ray tracing pipeline", loc)
    api := _device_get_device_api_impl(ray_tracing_pipeline.device, loc)
    return api.ray_tracing_pipeline_get_internal_impl(ray_tracing_pipeline, loc)
}
