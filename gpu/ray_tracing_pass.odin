#+vet explicit-allocators
package gpu

/*
Handle to an in-progress ray tracing pass.

It can be created with `command_encoder_begin_ray_tracing_pass` and records
`trace_rays` calls into a command encoder.
*/
Ray_Tracing_Pass :: distinct Handle

/*
Describes a `Ray_Tracing_Pass`.

For use with `command_encoder_begin_ray_tracing_pass`.
*/
Ray_Tracing_Pass_Descriptor :: struct {
    // Debug label of the ray tracing pass.
    label: string,
}

/*
Begins a ray tracing pass on `command_encoder`.

Inputs:

- `command_encoder`: Encoder receiving the pass.
- `descriptor`: Optional descriptor supplying the pass label.

Returns:

- The new `Ray_Tracing_Pass`.
*/
command_encoder_begin_ray_tracing_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Ray_Tracing_Pass_Descriptor = {},
    loc := #caller_location,
) -> Ray_Tracing_Pass {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Backend begins native ray-tracing pass recording.
    return api.command_encoder_begin_ray_tracing_pass(command_encoder, descriptor, loc)
}

/*
Sets the active ray tracing pipeline.

Inputs:

- `ray_tracing_pass`: Pass receiving the pipeline.
- `pipeline`: Pipeline to use for later trace calls.
*/
ray_tracing_pass_set_pipeline :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Forward the pipeline change to the owning backend.
    api.ray_tracing_pass_set_pipeline(ray_tracing_pass, pipeline, loc)
}

/*
Binds `group` at `group_index`.

Inputs:

- `ray_tracing_pass`: Pass receiving the binding.
- `group_index`: Bind group slot to update.
- `group`: Bind group to bind.
- `dynamic_offsets`: One offset per dynamic binding in `group`.
*/
ray_tracing_pass_set_bind_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Save or validate the group binding in backend pass state.
    api.ray_tracing_pass_set_bind_group(ray_tracing_pass, group_index, group, dynamic_offsets, loc)
}

/*
Sets push-constant data at `offset`.

Inputs:

- `ray_tracing_pass`: Pass receiving the immediate data.
- `offset`: Byte offset within the immediate-data range.
- `data`: Pointer to the data bytes to write.
- `size`: Number of bytes to write.
*/
ray_tracing_pass_set_immediates :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Forward the immediate-data write to the owning backend.
    api.ray_tracing_pass_set_immediates(ray_tracing_pass, offset, data, size, loc)
}

/*
Dispatches `count_x * count_y * count_z` rays.

Inputs:

- `ray_tracing_pass`: Pass receiving the trace dispatch.
- `count_x`: Number of rays along X.
- `count_y`: Number of rays along Y.
- `count_z`: Number of rays along Z.
*/
ray_tracing_pass_trace_rays :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    count_x: u32,
    count_y: u32,
    count_z: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Forward the trace dispatch to the owning backend.
    api.ray_tracing_pass_trace_rays(ray_tracing_pass, count_x, count_y, count_z, loc)
}

/*
Dispatches rays whose counts are read from `indirect_buffer`.

Inputs:

- `ray_tracing_pass`: Pass receiving the trace dispatch.
- `indirect_buffer`: Buffer holding the indirect ray counts.
- `indirect_offset`: Byte offset of the argument struct.
*/
ray_tracing_pass_trace_rays_indirect :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Forward the indirect trace dispatch to the owning backend.
    api.ray_tracing_pass_trace_rays_indirect(
        ray_tracing_pass,
        indirect_buffer,
        indirect_offset,
        loc,
    )
}

/*
Ends the ray tracing pass and resumes recording on the command encoder.

Inputs:

- `ray_tracing_pass`: Pass to close.
*/
ray_tracing_pass_end :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Let the backend end native pass recording.
    api.ray_tracing_pass_end(ray_tracing_pass, loc)
}

/*
Inserts a debug marker at this point in the pass.

Inputs:

- `ray_tracing_pass`: Pass receiving the marker.
- `marker_label`: Label attached to the marker.
*/
ray_tracing_pass_insert_debug_marker :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Forward the debug marker to the owning backend.
    api.ray_tracing_pass_insert_debug_marker(ray_tracing_pass, marker_label, loc)
}

/*
Starts a debug group.

Inputs:

- `ray_tracing_pass`: Pass receiving the debug group.
- `group_label`: Label attached to the group.
*/
ray_tracing_pass_push_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Forward the debug-group push to the owning backend.
    api.ray_tracing_pass_push_debug_group(ray_tracing_pass, group_label, loc)
}

/*
Ends the most recent debug group.

Inputs:

- `ray_tracing_pass`: Pass whose debug group is closed.
*/
ray_tracing_pass_pop_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Forward the debug-group pop to the owning backend.
    api.ray_tracing_pass_pop_debug_group(ray_tracing_pass, loc)
}

/*
Returns the `Ray_Tracing_Pass`'s debug label.

Inputs:

- `ray_tracing_pass`: Pass whose label is queried.

Returns:

- The pass's current debug label.
*/
ray_tracing_pass_get_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> string {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // The backend owns the label storage for the pass.
    return api.ray_tracing_pass_get_label(ray_tracing_pass, loc)
}

/*
Sets the `Ray_Tracing_Pass`'s debug label.

Inputs:

- `ray_tracing_pass`: Pass whose label is updated.
- `label`: New debug label.
*/
ray_tracing_pass_set_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Let the backend copy the label into pass-owned storage.
    api.ray_tracing_pass_set_label(ray_tracing_pass, label, loc)
}

/*
Increments the ray tracing pass's reference count.

Inputs:

- `ray_tracing_pass`: Pass receiving another reference.
*/
ray_tracing_pass_add_ref :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.ray_tracing_pass_add_ref(ray_tracing_pass, loc)
}

/*
Decrements the ray tracing pass's reference count, destroying it at zero.

Inputs:

- `ray_tracing_pass`: Pass whose reference is released.
*/
ray_tracing_pass_release :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if ray_tracing_pass == {} {
        return
    }
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    // Let the backend drop its reference and free at zero.
    api.ray_tracing_pass_release(ray_tracing_pass, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared ray-tracing-pass state embedded at the start of every native implementation.
*/
_Ray_Tracing_Pass_Impl :: struct {
    // Backend device and encoder that own the pass.
    device:  Device,
    encoder: Command_Encoder,
    ref:     Ref_Count_Type,
}

/*
Returns the shared implementation header behind a ray tracing pass handle.

Inputs:

- `ray_tracing_pass`: Non-empty ray-tracing-pass handle.

Returns:

- The backend-specific implementation header.
*/
_ray_tracing_pass_get_internal_impl :: proc "contextless" (
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> ^_Ray_Tracing_Pass_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(ray_tracing_pass != {}, "invalid ray tracing pass", loc)
    api := _device_get_device_api_impl(ray_tracing_pass.device, loc)
    return api.ray_tracing_pass_get_internal_impl(ray_tracing_pass, loc)
}
