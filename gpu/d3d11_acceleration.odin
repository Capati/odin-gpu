#+build windows
#+vet explicit-allocators
package gpu

/*
Direct3D 11 acceleration-structure, ray-tracing and mesh-shader stubs.

Direct3D 11 does not implement acceleration structures, ray queries, ray
tracing pipelines/passes or mesh shaders. These entry points stay linkable so
applications can share cross-backend code and receive explicit validation
errors instead of silent no-ops where creation is requested.
*/

/*
Reports that bottom-level acceleration structures is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_create_blas :: proc(
    device: Device,
    descriptor: Blas_Descriptor,
    loc := #caller_location,
) -> Blas {
    // D3D11 cannot create acceleration structures.
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported by the Direct3D 11 backend",
        loc,
    )
    return {}
}

/*
Reports that bottom-level acceleration structure copies is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_create_blas_copy :: proc(
    device: Device,
    source: Blas,
    descriptor: Blas_Copy_Descriptor = {},
    loc := #caller_location,
) -> Blas {
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported by the Direct3D 11 backend",
        loc,
    )
    return {}
}

/*
Returns zero for BLAS storage size on the Direct3D 11 backend.

Returns:

- `0`; acceleration structures are unsupported.
*/
d3d11_blas_get_storage_size :: proc(blas: Blas, loc := #caller_location) -> u64 {
    return 0
}

/*
Returns an empty label for BLAS label on the Direct3D 11 backend.

Returns:

- `""`; acceleration structures are unsupported.
*/
d3d11_blas_get_label :: proc(blas: Blas, loc := #caller_location) -> string {
    return ""
}

/*
Reports that BLAS labels is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_blas_set_label :: proc(blas: Blas, label: string, loc := #caller_location) {
    gpu_report_validation_error(
        blas.device,
        "acceleration structures are not supported by the Direct3D 11 backend",
        loc,
    )
}

/*
No-op BLAS reference counting stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_blas_add_ref :: proc(blas: Blas, loc := #caller_location) {
}

/*
No-op BLAS release stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_blas_release :: proc(blas: Blas, loc := #caller_location) {
}

/*
Reports that top-level acceleration structures is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_create_tlas :: proc(
    device: Device,
    descriptor: Tlas_Descriptor,
    loc := #caller_location,
) -> Tlas {
    // D3D11 cannot create acceleration structures.
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported by the Direct3D 11 backend",
        loc,
    )
    return {}
}

/*
Reports that top-level acceleration structure copies is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_create_tlas_copy :: proc(
    device: Device,
    source: Tlas,
    descriptor: Tlas_Copy_Descriptor = {},
    loc := #caller_location,
) -> Tlas {
    gpu_report_validation_error(
        device,
        "acceleration structures are not supported by the Direct3D 11 backend",
        loc,
    )
    return {}
}

/*
Returns zero for TLAS storage size on the Direct3D 11 backend.

Returns:

- `0`; acceleration structures are unsupported.
*/
d3d11_tlas_get_storage_size :: proc(tlas: Tlas, loc := #caller_location) -> u64 {
    return 0
}

/*
Returns an empty label for TLAS label on the Direct3D 11 backend.

Returns:

- `""`; acceleration structures are unsupported.
*/
d3d11_tlas_get_label :: proc(tlas: Tlas, loc := #caller_location) -> string {
    return ""
}

/*
Reports that TLAS labels is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_tlas_set_label :: proc(tlas: Tlas, label: string, loc := #caller_location) {
    gpu_report_validation_error(
        tlas.device,
        "acceleration structures are not supported by the Direct3D 11 backend",
        loc,
    )
}

/*
No-op TLAS reference counting stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_tlas_add_ref :: proc(tlas: Tlas, loc := #caller_location) {
}

/*
No-op TLAS release stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_tlas_release :: proc(tlas: Tlas, loc := #caller_location) {
}

/*
Reports that acceleration structure builds is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_command_encoder_build_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_builds: []Blas_Build_Entry = {},
    tlas_builds: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure builds are not supported by the Direct3D 11 backend",
        loc,
    )
}

/*
Reports that acceleration structure updates is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_command_encoder_update_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_updates: []Blas_Build_Entry = {},
    tlas_updates: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure updates are not supported by the Direct3D 11 backend",
        loc,
    )
}

/*
Reports that acceleration structure copies is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_command_encoder_copy_acceleration_structure :: proc(
    command_encoder: Command_Encoder,
    source: Acceleration_Structure,
    destination: Acceleration_Structure,
    mode: Acceleration_Structure_Copy_Mode = .Clone,
    loc := #caller_location,
) {
    // Acceleration-structure copies have no D3D11 command.
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure copies are not supported by the Direct3D 11 backend",
        loc,
    )
}

/*
Reports that acceleration structure property queries is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_command_encoder_write_acceleration_structure_properties :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    structures: []Acceleration_Structure,
    loc := #caller_location,
) {
    // Property queries require ray-tracing support D3D11 lacks.
    gpu_report_validation_error(
        command_encoder.device,
        "acceleration structure property queries are not supported by the Direct3D 11 backend",
        loc,
    )
}


// Ray tracing pipelines and passes are not supported by Direct3D 11.

/*
Reports that ray tracing pipelines is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_create_ray_tracing_pipeline :: proc(
    device: Device,
    descriptor: Ray_Tracing_Pipeline_Descriptor,
    loc := #caller_location,
) -> Ray_Tracing_Pipeline {
    // D3D11 has no ray-tracing pipeline support.
    gpu_report_validation_error(
        device,
        "ray tracing pipelines are not supported by the Direct3D 11 backend",
        loc,
    )
    return {}
}

/*
Returns an empty handle for ray-tracing bind-group layout lookup on the Direct3D 11 backend.

Returns:

- `{}`; ray-tracing bind-group layout lookup is unsupported.
*/
d3d11_ray_tracing_pipeline_get_bind_group_layout :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    return {}
}

/*
Returns an empty label for ray-tracing pipeline label on the Direct3D 11 backend.

Returns:

- `""`; acceleration structures are unsupported.
*/
d3d11_ray_tracing_pipeline_get_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> string {
    return ""
}

/*
No-op ray-tracing pipeline label updates stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pipeline_set_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    label: string,
    loc := #caller_location,
) {
}

/*
No-op ray-tracing pipeline reference counting stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pipeline_add_ref :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
}

/*
No-op ray-tracing pipeline release stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pipeline_release :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
}

/*
Reports that ray tracing passes is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_command_encoder_begin_ray_tracing_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Ray_Tracing_Pass_Descriptor = {},
    loc := #caller_location,
) -> Ray_Tracing_Pass {
    gpu_report_validation_error(
        command_encoder.device,
        "ray tracing passes are not supported by the Direct3D 11 backend",
        loc,
    )
    return {}
}

/*
No-op ray-tracing pass pipeline binding stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_set_pipeline :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
}

/*
No-op ray-tracing pass bind-group binding stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_set_bind_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
}

/*
No-op ray-tracing pass immediates stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_set_immediates :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    // Ray-tracing passes cannot be created on D3D11.
}

/*
No-op ray-tracing pass trace rays stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_trace_rays :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    count_x: u32,
    count_y: u32,
    count_z: u32,
    loc := #caller_location,
) {
    // Ray-tracing passes cannot be created on D3D11.
}

/*
No-op ray-tracing pass indirect trace rays stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_trace_rays_indirect :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
}

/*
No-op ray-tracing pass end stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_end :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
}

/*
No-op ray-tracing pass debug markers stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_insert_debug_marker :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    marker_label: string,
    loc := #caller_location,
) {
}

/*
No-op ray-tracing pass debug group pushes stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_push_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_label: string,
    loc := #caller_location,
) {
}

/*
No-op ray-tracing pass debug group pops stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_pop_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
}

/*
Returns an empty label for ray-tracing pass label on the Direct3D 11 backend.

Returns:

- `""`; acceleration structures are unsupported.
*/
d3d11_ray_tracing_pass_get_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> string {
    return ""
}

/*
No-op ray-tracing pass label updates stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_set_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    label: string,
    loc := #caller_location,
) {
}

/*
No-op ray-tracing pass reference counting stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_add_ref :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
}

/*
No-op ray-tracing pass release stub on the Direct3D 11 backend.

Note:

- The corresponding object cannot be created on D3D11, so nothing is retained.
*/
d3d11_ray_tracing_pass_release :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
}

/*
Reports that mesh shader pipelines is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_render_pass_draw_mesh_tasks :: proc(
    render_pass: Render_Pass,
    group_count_x: u32,
    group_count_y: u32,
    group_count_z: u32,
    loc := #caller_location,
) {
    // D3D11 has no mesh-shader pipeline support.
    gpu_report_validation_error(
        render_pass.device,
        "mesh shader pipelines are not supported by the Direct3D 11 backend",
        loc,
    )
}

/*
Reports that indirect mesh shader dispatch is unsupported by the Direct3D 11 backend.

Note:

- Reports a validation error on the owning device.
*/
d3d11_render_pass_draw_mesh_tasks_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // D3D11 has no mesh-shader pipeline support.
    gpu_report_validation_error(
        render_pass.device,
        "mesh shader pipelines are not supported by the Direct3D 11 backend",
        loc,
    )
}
