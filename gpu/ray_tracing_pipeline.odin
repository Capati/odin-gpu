#+vet explicit-allocators
package gpu

// Handle to a ray tracing pipeline.
//
// A `Ray_Tracing_Pipeline` bundles a ray generation shader, a miss shader and
// zero or more triangle intersection groups. Create it with
// `device_create_ray_tracing_pipeline` and trace rays with a
// `Ray_Tracing_Pass`.
Ray_Tracing_Pipeline :: distinct Handle

// One shader stage of a ray tracing pipeline.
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

// Describes one triangle intersection group of a ray tracing pipeline.
Ray_Tracing_Intersection_Descriptor :: struct {
    // Stage invoked for the closest hit on a triangle.
    closest_hit: Ray_Tracing_Stage,
    // Optional stage invoked for every candidate hit on a triangle.
    any_hit:     Maybe(Ray_Tracing_Stage),
}

// Describes a ray tracing pipeline.
//
// For use with `device_create_ray_tracing_pipeline`.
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

// Creates a ray tracing pipeline.
//
// Requires the `Ray_Tracing_Pipelines` feature. Invalid descriptors are
// reported through the device's validation path and return `{}`.
device_create_ray_tracing_pipeline: proc(
    device: Device,
    descriptor: Ray_Tracing_Pipeline_Descriptor,
    loc := #caller_location,
) -> Ray_Tracing_Pipeline

// Returns the pipeline's bind group layout at `group_index`.
//
// Groups created from this layout are only usable with this pipeline when it
// uses a default layout. An out-of-range index is reported as a validation
// error and returns `{}`.
ray_tracing_pipeline_get_bind_group_layout: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout

// Returns the `Ray_Tracing_Pipeline`'s debug label.
ray_tracing_pipeline_get_label: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> string

// Sets the `Ray_Tracing_Pipeline`'s debug label.
ray_tracing_pipeline_set_label: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    label: string,
    loc := #caller_location,
)

// Increments the ray tracing pipeline's reference count.
ray_tracing_pipeline_add_ref: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
)

// Decrements the ray tracing pipeline's reference count, destroying it when it
// reaches zero.
ray_tracing_pipeline_release: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
)

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

_Ray_Tracing_Pipeline_Impl :: struct {
    device:          Device,
    layout:          Pipeline_Layout,
    ref:             Ref_Count_Type,
    is_empty_layout: bool,
}

_ray_tracing_pipeline_get_internal_impl: proc "contextless" (
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> ^_Ray_Tracing_Pipeline_Impl
