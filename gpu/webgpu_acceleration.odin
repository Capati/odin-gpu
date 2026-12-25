#+build js
#+vet explicit-allocators
package gpu

// WebGPU does not expose acceleration structures or ray queries through this
// API. The entry points exist so applications can share code across backends
// and receive an explicit validation error instead of a silent no-op.

webgpu_device_create_blas :: proc(
    device: Device,
    descriptor: Blas_Descriptor,
    loc := #caller_location,
) -> Blas {
    _ = descriptor
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
    return {}
}

webgpu_device_create_blas_copy :: proc(
    device: Device,
    source: Blas,
    descriptor: Blas_Copy_Descriptor = {},
    loc := #caller_location,
) -> Blas {
    _ = source
    _ = descriptor
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
    return {}
}

webgpu_blas_get_storage_size :: proc(blas: Blas, loc := #caller_location) -> u64 {
    _ = blas
    _ = loc
    return 0
}

webgpu_blas_get_label :: proc(blas: Blas, loc := #caller_location) -> string {
    _ = blas
    _ = loc
    return ""
}

webgpu_blas_set_label :: proc(blas: Blas, label: string, loc := #caller_location) {
    _ = label
    gpu_report_validation_error(
        blas.device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
}

webgpu_blas_add_ref :: proc(blas: Blas, loc := #caller_location) {
    _ = blas
    _ = loc
}

webgpu_blas_release :: proc(blas: Blas, loc := #caller_location) {
    _ = blas
    _ = loc
}

webgpu_device_create_tlas :: proc(
    device: Device,
    descriptor: Tlas_Descriptor,
    loc := #caller_location,
) -> Tlas {
    _ = descriptor
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
    return {}
}

webgpu_device_create_tlas_copy :: proc(
    device: Device,
    source: Tlas,
    descriptor: Tlas_Copy_Descriptor = {},
    loc := #caller_location,
) -> Tlas {
    _ = source
    _ = descriptor
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
    return {}
}

webgpu_tlas_get_storage_size :: proc(tlas: Tlas, loc := #caller_location) -> u64 {
    _ = tlas
    _ = loc
    return 0
}

webgpu_tlas_get_label :: proc(tlas: Tlas, loc := #caller_location) -> string {
    _ = tlas
    _ = loc
    return ""
}

webgpu_tlas_set_label :: proc(tlas: Tlas, label: string, loc := #caller_location) {
    _ = label
    gpu_report_validation_error(
        tlas.device,
        "acceleration structures are not supported on the browser backend",
        loc,
    )
}

webgpu_tlas_add_ref :: proc(tlas: Tlas, loc := #caller_location) {
    _ = tlas
    _ = loc
}

webgpu_tlas_release :: proc(tlas: Tlas, loc := #caller_location) {
    _ = tlas
    _ = loc
}

webgpu_command_encoder_build_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_builds: []Blas_Build_Entry = {},
    tlas_builds: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    _ = blas_builds
    _ = tlas_builds
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure builds are not supported on the browser backend",
        loc,
    )
}

webgpu_command_encoder_update_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_updates: []Blas_Build_Entry = {},
    tlas_updates: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    _ = blas_updates
    _ = tlas_updates
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure updates are not supported on the browser backend",
        loc,
    )
}

webgpu_command_encoder_copy_acceleration_structure :: proc(
    command_encoder: Command_Encoder,
    source: Acceleration_Structure,
    destination: Acceleration_Structure,
    mode: Acceleration_Structure_Copy_Mode = .Clone,
    loc := #caller_location,
) {
    _ = source
    _ = destination
    _ = mode
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure copies are not supported on the browser backend",
        loc,
    )
}

webgpu_command_encoder_write_acceleration_structure_properties :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    structures: []Acceleration_Structure,
    loc := #caller_location,
) {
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

webgpu_device_create_ray_tracing_pipeline :: proc(
    device: Device,
    descriptor: Ray_Tracing_Pipeline_Descriptor,
    loc := #caller_location,
) -> Ray_Tracing_Pipeline {
    _ = descriptor
    gpu_report_validation_error(
        device,
        "ray tracing pipelines are not supported on the browser backend",
        loc,
    )
    return {}
}

webgpu_ray_tracing_pipeline_get_bind_group_layout :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    _ = ray_tracing_pipeline
    _ = group_index
    _ = loc
    return {}
}

webgpu_ray_tracing_pipeline_get_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> string {
    _ = ray_tracing_pipeline
    _ = loc
    return ""
}

webgpu_ray_tracing_pipeline_set_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    label: string,
    loc := #caller_location,
) {
    _ = ray_tracing_pipeline
    _ = label
    _ = loc
}

webgpu_ray_tracing_pipeline_add_ref :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    _ = ray_tracing_pipeline
    _ = loc
}

webgpu_ray_tracing_pipeline_release :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    _ = ray_tracing_pipeline
    _ = loc
}

webgpu_command_encoder_begin_ray_tracing_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Ray_Tracing_Pass_Descriptor = {},
    loc := #caller_location,
) -> Ray_Tracing_Pass {
    _ = descriptor
    gpu_report_validation_error(
        command_encoder.device,
        "ray tracing passes are not supported on the browser backend",
        loc,
    )
    return {}
}

webgpu_ray_tracing_pass_set_pipeline :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = pipeline
    _ = loc
}

webgpu_ray_tracing_pass_set_bind_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = group_index
    _ = group
    _ = dynamic_offsets
    _ = loc
}

webgpu_ray_tracing_pass_set_immediates :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = offset
    _ = data
    _ = size
    _ = loc
}

webgpu_ray_tracing_pass_trace_rays :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    count_x: u32,
    count_y: u32,
    count_z: u32,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = count_x
    _ = count_y
    _ = count_z
    _ = loc
}

webgpu_ray_tracing_pass_trace_rays_indirect :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = indirect_buffer
    _ = indirect_offset
    _ = loc
}

webgpu_ray_tracing_pass_end :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    _ = ray_tracing_pass
    _ = loc
}

webgpu_ray_tracing_pass_insert_debug_marker :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = marker_label
    _ = loc
}

webgpu_ray_tracing_pass_push_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_label: string,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = group_label
    _ = loc
}

webgpu_ray_tracing_pass_pop_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = loc
}

webgpu_ray_tracing_pass_get_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> string {
    _ = ray_tracing_pass
    _ = loc
    return ""
}

webgpu_ray_tracing_pass_set_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    label: string,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = label
    _ = loc
}

webgpu_ray_tracing_pass_add_ref :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = loc
}

webgpu_ray_tracing_pass_release :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
    _ = ray_tracing_pass
    _ = loc
}

webgpu_render_pass_draw_mesh_tasks :: proc(
    render_pass: Render_Pass,
    group_count_x: u32,
    group_count_y: u32,
    group_count_z: u32,
    loc := #caller_location,
) {
    _ = group_count_x
    _ = group_count_y
    _ = group_count_z
    gpu_report_validation_error(
        render_pass.device,
        "mesh shader pipelines are not supported on the browser backend",
        loc,
    )
}

webgpu_render_pass_draw_mesh_tasks_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    _ = indirect_buffer
    _ = indirect_offset
    gpu_report_validation_error(
        render_pass.device,
        "mesh shader pipelines are not supported on the browser backend",
        loc,
    )
}
