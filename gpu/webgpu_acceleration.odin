#+build js
#+vet explicit-allocators
package gpu

/*
WebGPU acceleration-structure, ray-tracing and mesh-shader entry points.

WebGPU does not expose acceleration structures, ray queries, ray tracing
pipelines or mesh shader draws through this API. Every entry point still exists
so applications can share code across backends: creation, label-update and
recording calls report an explicit validation error, while getters, refcount
and pass-recording helpers stay linkable as no-ops on the always-empty handles
this backend hands out.
*/

/*
Creates a bottom-level acceleration structure (unsupported on WebGPU).

Inputs:

- `device`: Device that reports the validation error; `nil` logs instead.
- `descriptor`: Ignored BLAS descriptor.

Returns:

- An empty `Blas` handle; the call always reports a validation error.
*/
webgpu_device_create_blas :: proc(
    device: Device,
    descriptor: Blas_Descriptor,
    loc := #caller_location,
) -> Blas {
    // WebGPU has no ray-tracing objects; report the unsupported path.
    _ = descriptor
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
    return {}
}

/*
Clones an existing bottom-level acceleration structure (unsupported on WebGPU).

Inputs:

- `device`: Device that reports the validation error; `nil` logs instead.
- `source`: Ignored source BLAS handle.
- `descriptor`: Ignored copy descriptor.

Returns:

- An empty `Blas` handle; the call always reports a validation error.
*/
webgpu_device_create_blas_copy :: proc(
    device: Device,
    source: Blas,
    descriptor: Blas_Copy_Descriptor = {},
    loc := #caller_location,
) -> Blas {
    // WebGPU has no ray-tracing objects; report the unsupported path.
    _ = source
    _ = descriptor
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
    return {}
}

/*
Returns the storage size of a bottom-level acceleration structure.

Inputs:

- `blas`: Ignored BLAS handle.

Returns:

- Always `0`, because no acceleration structure can be created on WebGPU.
*/
webgpu_blas_get_storage_size :: proc(blas: Blas, loc := #caller_location) -> u64 {
    // No acceleration structure exists to measure.
    _ = blas
    _ = loc
    return 0
}

/*
Returns the debug label of a bottom-level acceleration structure.

Inputs:

- `blas`: Ignored BLAS handle.

Returns:

- Always the empty string, because BLAS handles are always empty on WebGPU.
*/
webgpu_blas_get_label :: proc(blas: Blas, loc := #caller_location) -> string {
    // BLAS handles are always empty, so there is no label to read.
    _ = blas
    _ = loc
    return ""
}

/*
Replaces the debug label of a bottom-level acceleration structure.

Inputs:

- `blas`: BLAS handle whose device reports the validation error.
- `label`: Ignored label text.

Note:

- An empty handle reports through the logger instead of a device callback.
*/
webgpu_blas_set_label :: proc(blas: Blas, label: string, loc := #caller_location) {
    // WebGPU has no ray-tracing objects; report the unsupported path.
    _ = label
    gpu_report_validation_error(
        blas.device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
}

/*
Increments the reference count of a bottom-level acceleration structure.

Inputs:

- `blas`: Ignored BLAS handle.

Note:

- BLAS handles never own state on WebGPU, so nothing is retained.
*/
webgpu_blas_add_ref :: proc(blas: Blas, loc := #caller_location) {
    // Empty handles own nothing to retain.
    _ = blas
    _ = loc
}

/*
Releases one reference to a bottom-level acceleration structure.

Inputs:

- `blas`: Ignored BLAS handle.

Note:

- BLAS handles never own state on WebGPU, so nothing is freed.
*/
webgpu_blas_release :: proc(blas: Blas, loc := #caller_location) {
    // Empty handles own nothing to free.
    _ = blas
    _ = loc
}

/*
Creates a top-level acceleration structure (unsupported on WebGPU).

Inputs:

- `device`: Device that reports the validation error; `nil` logs instead.
- `descriptor`: Ignored TLAS descriptor.

Returns:

- An empty `Tlas` handle; the call always reports a validation error.
*/
webgpu_device_create_tlas :: proc(
    device: Device,
    descriptor: Tlas_Descriptor,
    loc := #caller_location,
) -> Tlas {
    // WebGPU has no ray-tracing objects; report the unsupported path.
    _ = descriptor
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
    return {}
}

/*
Clones an existing top-level acceleration structure (unsupported on WebGPU).

Inputs:

- `device`: Device that reports the validation error; `nil` logs instead.
- `source`: Ignored source TLAS handle.
- `descriptor`: Ignored copy descriptor.

Returns:

- An empty `Tlas` handle; the call always reports a validation error.
*/
webgpu_device_create_tlas_copy :: proc(
    device: Device,
    source: Tlas,
    descriptor: Tlas_Copy_Descriptor = {},
    loc := #caller_location,
) -> Tlas {
    // WebGPU has no ray-tracing objects; report the unsupported path.
    _ = source
    _ = descriptor
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
    return {}
}

/*
Returns the storage size of a top-level acceleration structure.

Inputs:

- `tlas`: Ignored TLAS handle.

Returns:

- Always `0`, because no acceleration structure can be created on WebGPU.
*/
webgpu_tlas_get_storage_size :: proc(tlas: Tlas, loc := #caller_location) -> u64 {
    // No acceleration structure exists to measure.
    _ = tlas
    _ = loc
    return 0
}

/*
Returns the debug label of a top-level acceleration structure.

Inputs:

- `tlas`: Ignored TLAS handle.

Returns:

- Always the empty string, because TLAS handles are always empty on WebGPU.
*/
webgpu_tlas_get_label :: proc(tlas: Tlas, loc := #caller_location) -> string {
    // TLAS handles are always empty, so there is no label to read.
    _ = tlas
    _ = loc
    return ""
}

/*
Replaces the debug label of a top-level acceleration structure.

Inputs:

- `tlas`: TLAS handle whose device reports the validation error.
- `label`: Ignored label text.

Note:

- An empty handle reports through the logger instead of a device callback.
*/
webgpu_tlas_set_label :: proc(tlas: Tlas, label: string, loc := #caller_location) {
    // WebGPU has no ray-tracing objects; report the unsupported path.
    _ = label
    gpu_report_validation_error(
        tlas.device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
}

/*
Increments the reference count of a top-level acceleration structure.

Inputs:

- `tlas`: Ignored TLAS handle.

Note:

- TLAS handles never own state on WebGPU, so nothing is retained.
*/
webgpu_tlas_add_ref :: proc(tlas: Tlas, loc := #caller_location) {
    // Empty handles own nothing to retain.
    _ = tlas
    _ = loc
}

/*
Releases one reference to a top-level acceleration structure.

Inputs:

- `tlas`: Ignored TLAS handle.

Note:

- TLAS handles never own state on WebGPU, so nothing is freed.
*/
webgpu_tlas_release :: proc(tlas: Tlas, loc := #caller_location) {
    // Empty handles own nothing to free.
    _ = tlas
    _ = loc
}

/*
Records acceleration structure builds (unsupported on WebGPU).

Inputs:

- `command_encoder`: Encoder whose device reports the validation error.
- `blas_builds`: Ignored BLAS build entries.
- `tlas_builds`: Ignored TLAS build entries.

Note:

- Reporting is unconditional, so empty build lists still raise the error.
*/
webgpu_command_encoder_build_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_builds: []Blas_Build_Entry = {},
    tlas_builds: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    // WebGPU has no acceleration structure builds; report the unsupported path.
    _ = blas_builds
    _ = tlas_builds
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure builds are not supported on the browser backend",
        loc,
    )
}

/*
Records acceleration structure updates (unsupported on WebGPU).

Inputs:

- `command_encoder`: Encoder whose device reports the validation error.
- `blas_updates`: Ignored BLAS update entries.
- `tlas_updates`: Ignored TLAS update entries.

Note:

- Reporting is unconditional, so empty update lists still raise the error.
*/
webgpu_command_encoder_update_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_updates: []Blas_Build_Entry = {},
    tlas_updates: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    // WebGPU has no acceleration structure updates; report the unsupported path.
    _ = blas_updates
    _ = tlas_updates
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure updates are not supported on the browser backend",
        loc,
    )
}

/*
Records an acceleration structure copy (unsupported on WebGPU).

Inputs:

- `command_encoder`: Encoder whose device reports the validation error.
- `source`/`destination`: Ignored copy endpoints.
- `mode`: Ignored copy mode.
*/
webgpu_command_encoder_copy_acceleration_structure :: proc(
    command_encoder: Command_Encoder,
    source: Acceleration_Structure,
    destination: Acceleration_Structure,
    mode: Acceleration_Structure_Copy_Mode = .Clone,
    loc := #caller_location,
) {
    // WebGPU has no acceleration structure copies; report the unsupported path.
    _ = source
    _ = destination
    _ = mode
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure copies are not supported on the browser backend",
        loc,
    )
}

/*
Records acceleration structure property queries (unsupported on WebGPU).

Inputs:

- `command_encoder`: Encoder whose device reports the validation error.
- `query_set`: Ignored destination query set.
- `first_query`: Ignored first query index.
- `structures`: Ignored acceleration structures to query.
*/
webgpu_command_encoder_write_acceleration_structure_properties :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    structures: []Acceleration_Structure,
    loc := #caller_location,
) {
    // WebGPU has no property queries; report the unsupported path.
    _ = query_set
    _ = first_query
    _ = structures
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure property queries are not supported on the browser backend",
        loc,
    )
}


// Ray tracing pipelines and passes are not supported by WebGPU.

/*
Creates a ray tracing pipeline (unsupported on WebGPU).

Inputs:

- `device`: Device that reports the validation error; `nil` logs instead.
- `descriptor`: Ignored pipeline descriptor.

Returns:

- An empty `Ray_Tracing_Pipeline` handle after reporting a validation error.
*/
webgpu_device_create_ray_tracing_pipeline :: proc(
    device: Device,
    descriptor: Ray_Tracing_Pipeline_Descriptor,
    loc := #caller_location,
) -> Ray_Tracing_Pipeline {
    // WebGPU has no ray tracing pipelines; report the unsupported path.
    _ = descriptor
    gpu_report_validation_error(
        device,
        "ray tracing pipelines are not supported on the browser backend",
        loc,
    )
    return {}
}

/*
Returns the bind group layout of a ray tracing pipeline at `group_index`.

Inputs:

- `ray_tracing_pipeline`: Ignored pipeline handle.
- `group_index`: Ignored group index.

Returns:

- Always `{}`, because ray tracing pipelines cannot be created on WebGPU.
*/
webgpu_ray_tracing_pipeline_get_bind_group_layout :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    // Pipeline handles are always empty, so there is no layout to return.
    _ = ray_tracing_pipeline
    _ = group_index
    _ = loc
    return {}
}

/*
Returns the debug label of a ray tracing pipeline.

Inputs:

- `ray_tracing_pipeline`: Ignored pipeline handle.

Returns:

- Always the empty string.
*/
webgpu_ray_tracing_pipeline_get_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> string {
    // Pipeline handles are always empty, so there is no label to read.
    _ = ray_tracing_pipeline
    _ = loc
    return ""
}

/*
Replaces the debug label of a ray tracing pipeline.

Inputs:

- `ray_tracing_pipeline`: Ignored pipeline handle.
- `label`: Ignored label text.

Note:

- Pipeline handles are always empty on WebGPU, so the call is a no-op that
  reports nothing, matching the WebGL2 and Direct3D 11 backends.
*/
webgpu_ray_tracing_pipeline_set_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    label: string,
    loc := #caller_location,
) {
    // Pipeline handles are always empty, so there is no label to replace.
    _ = ray_tracing_pipeline
    _ = label
    _ = loc
}

/*
Increments the reference count of a ray tracing pipeline.

Inputs:

- `ray_tracing_pipeline`: Ignored pipeline handle.

Note:

- Pipeline handles never own state on WebGPU, so nothing is retained.
*/
webgpu_ray_tracing_pipeline_add_ref :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    // Empty handles own nothing to retain.
    _ = ray_tracing_pipeline
    _ = loc
}

/*
Releases one reference to a ray tracing pipeline.

Inputs:

- `ray_tracing_pipeline`: Ignored pipeline handle.

Note:

- Pipeline handles never own state on WebGPU, so nothing is freed.
*/
webgpu_ray_tracing_pipeline_release :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    // Empty handles own nothing to free.
    _ = ray_tracing_pipeline
    _ = loc
}

/*
Begins a ray tracing pass (unsupported on WebGPU).

Inputs:

- `command_encoder`: Encoder whose device reports the validation error.
- `descriptor`: Ignored pass descriptor.

Returns:

- An empty `Ray_Tracing_Pass` handle after reporting a validation error.
*/
webgpu_command_encoder_begin_ray_tracing_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Ray_Tracing_Pass_Descriptor = {},
    loc := #caller_location,
) -> Ray_Tracing_Pass {
    // WebGPU has no ray tracing passes; report the unsupported path.
    _ = descriptor
    gpu_report_validation_error(
        command_encoder.device,
        "ray tracing passes are not supported on the browser backend",
        loc,
    )
    return {}
}

/*
Binds a pipeline inside a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.
- `pipeline`: Ignored pipeline handle.

Note:

- Ray tracing passes cannot be created on WebGPU, so the call is a no-op.
*/
webgpu_ray_tracing_pass_set_pipeline :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    // Pass handles are always empty, so there is no pass state to update.
    _ = ray_tracing_pass
    _ = pipeline
    _ = loc
}

/*
Binds a bind group inside a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.
- `group_index`: Ignored group index.
- `group`: Ignored bind group handle.
- `dynamic_offsets`: Ignored dynamic offsets.

Note:

- Ray tracing passes cannot be created on WebGPU, so the call is a no-op.
*/
webgpu_ray_tracing_pass_set_bind_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    // Pass handles are always empty, so there is no pass state to update.
    _ = ray_tracing_pass
    _ = group_index
    _ = group
    _ = dynamic_offsets
    _ = loc
}

/*
Writes immediate constants inside a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.
- `offset`: Ignored byte offset.
- `data`/`size`: Ignored immediate data payload.

Note:

- Ray tracing passes cannot be created on WebGPU, so the call is a no-op.
*/
webgpu_ray_tracing_pass_set_immediates :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    // Pass handles are always empty, so there is no pass state to update.
    _ = ray_tracing_pass
    _ = offset
    _ = data
    _ = size
    _ = loc
}

/*
Traces rays inside a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.
- `count_x`/`count_y`/`count_z`: Ignored dispatch dimensions.

Note:

- Ray tracing passes cannot be created on WebGPU, so the call is a no-op that
  reports nothing, matching the WebGL2 and Direct3D 11 backends.
*/
webgpu_ray_tracing_pass_trace_rays :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    count_x: u32,
    count_y: u32,
    count_z: u32,
    loc := #caller_location,
) {
    // Pass handles are always empty, so no rays can be traced.
    _ = ray_tracing_pass
    _ = count_x
    _ = count_y
    _ = count_z
    _ = loc
}

/*
Traces rays whose dispatch dimensions come from a buffer.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.
- `indirect_buffer`: Ignored argument buffer.
- `indirect_offset`: Ignored byte offset into the argument buffer.

Note:

- Ray tracing passes cannot be created on WebGPU, so the call is a no-op that
  reports nothing, matching the WebGL2 and Direct3D 11 backends.
*/
webgpu_ray_tracing_pass_trace_rays_indirect :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Pass handles are always empty, so no rays can be traced.
    _ = ray_tracing_pass
    _ = indirect_buffer
    _ = indirect_offset
    _ = loc
}

/*
Ends a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.

Note:

- Ray tracing passes cannot be created on WebGPU, so the call is a no-op.
*/
webgpu_ray_tracing_pass_end :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    // Pass handles are always empty, so there is no open pass to close.
    _ = ray_tracing_pass
    _ = loc
}

/*
Inserts a debug marker inside a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.
- `marker_label`: Ignored marker text.

Note:

- WebGPU has no debug markers and no ray tracing passes, so the call is a no-op.
*/
webgpu_ray_tracing_pass_insert_debug_marker :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    // No debug markers here, and pass handles are always empty.
    _ = ray_tracing_pass
    _ = marker_label
    _ = loc
}

/*
Opens a debug group inside a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.
- `group_label`: Ignored group text.

Note:

- WebGPU has no debug markers and no ray tracing passes, so the call is a no-op.
*/
webgpu_ray_tracing_pass_push_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_label: string,
    loc := #caller_location,
) {
    // No debug groups here, and pass handles are always empty.
    _ = ray_tracing_pass
    _ = group_label
    _ = loc
}

/*
Closes the innermost debug group inside a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.

Note:

- WebGPU has no debug markers and no ray tracing passes, so the call is a no-op.
*/
webgpu_ray_tracing_pass_pop_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
    // No debug groups here, and pass handles are always empty.
    _ = ray_tracing_pass
    _ = loc
}

/*
Returns the debug label of a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.

Returns:

- Always the empty string.
*/
webgpu_ray_tracing_pass_get_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> string {
    // Pass handles are always empty, so there is no label to read.
    _ = ray_tracing_pass
    _ = loc
    return ""
}

/*
Replaces the debug label of a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.
- `label`: Ignored label text.

Note:

- Pass handles are always empty on WebGPU, so the call is a no-op.
*/
webgpu_ray_tracing_pass_set_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    label: string,
    loc := #caller_location,
) {
    // Pass handles are always empty, so there is no label to replace.
    _ = ray_tracing_pass
    _ = label
    _ = loc
}

/*
Increments the reference count of a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.

Note:

- Pass handles never own state on WebGPU, so nothing is retained.
*/
webgpu_ray_tracing_pass_add_ref :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
    // Empty handles own nothing to retain.
    _ = ray_tracing_pass
    _ = loc
}

/*
Releases one reference to a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Ignored pass handle.

Note:

- Pass handles never own state on WebGPU, so nothing is freed.
*/
webgpu_ray_tracing_pass_release :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
    // Empty handles own nothing to free.
    _ = ray_tracing_pass
    _ = loc
}

/*
Records a mesh shader draw (unsupported on WebGPU).

Inputs:

- `render_pass`: Pass whose device reports the validation error.
- `group_count_x`/`group_count_y`/`group_count_z`: Ignored workgroup counts.
*/
webgpu_render_pass_draw_mesh_tasks :: proc(
    render_pass: Render_Pass,
    group_count_x: u32,
    group_count_y: u32,
    group_count_z: u32,
    loc := #caller_location,
) {
    // WebGPU has no mesh shaders; report the unsupported path.
    _ = group_count_x
    _ = group_count_y
    _ = group_count_z
    gpu_report_validation_error(
        render_pass.device,
        "mesh shader pipelines are not supported on the browser backend",
        loc,
    )
}

/*
Records an indirect mesh shader draw (unsupported on WebGPU).

Inputs:

- `render_pass`: Pass whose device reports the validation error.
- `indirect_buffer`: Ignored argument buffer.
- `indirect_offset`: Ignored byte offset into the argument buffer.
*/
webgpu_render_pass_draw_mesh_tasks_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // WebGPU has no mesh shaders; report the unsupported path.
    _ = indirect_buffer
    _ = indirect_offset
    gpu_report_validation_error(
        render_pass.device,
        "mesh shader pipelines are not supported on the browser backend",
        loc,
    )
}
