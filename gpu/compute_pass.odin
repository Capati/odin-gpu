#+vet explicit-allocators
package gpu

/*
Compute pass recording and lifetime.

A `Compute_Pass` records dispatch, state and query commands between begin and
end. Core validates timestamp writes before the backend begins native recording.
*/

/*
In-progress recording of a compute pass.

It can be created with `command_encoder_begin_compute_pass`.

Corresponds to [WebGPU `GPUComputePassEncoder`](
https://gpuweb.github.io/gpuweb/#compute-pass-encoder).
*/
Compute_Pass :: distinct Handle

/*
Describes a `Compute_Pass`.

For use with `command_encoder_begin_compute_pass`.
*/
Compute_Pass_Descriptor :: struct {
    // Debug label of the compute pass.
    label:            string,
    // Timestamp writes for the beginning and end of the pass, if any.
    //
    // Requires timestamp queries.
    timestamp_writes: ^Render_Pass_Timestamp_Writes,
}

/*
Begins a pipeline-statistics query at `query_index`.

Inputs:

- `compute_pass`: Compute pass receiving the query.
- `query_set`: Pipeline-statistics query set to write.
- `query_index`: Slot within `query_set`.
*/
compute_pass_begin_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the query begin to the owning backend.
    api.compute_pass_begin_pipeline_statistics_query(compute_pass, query_set, query_index, loc)
}

/*
Ends the active pipeline-statistics query.

Inputs:

- `compute_pass`: Compute pass whose active statistics query is ended.
*/
compute_pass_end_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the query end to the owning backend.
    api.compute_pass_end_pipeline_statistics_query(compute_pass, loc)
}

/*
Writes a timestamp into `query_set` at `query_index`.

Inputs:

- `compute_pass`: Compute pass writing the timestamp.
- `query_set`: Timestamp query set to write.
- `query_index`: Slot within `query_set`.
*/
compute_pass_write_timestamp :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the timestamp write to the owning backend.
    api.compute_pass_write_timestamp(compute_pass, query_set, query_index, loc)
}

/*
Dispatches compute workgroups.

Inputs:

- `compute_pass`: Compute pass receiving the dispatch.
- `workgroup_count_x`: Number of workgroups along X.
- `workgroup_count_y`: Number of workgroups along Y.
- `workgroup_count_z`: Number of workgroups along Z.
*/
compute_pass_dispatch_workgroups :: proc(
    compute_pass: Compute_Pass,
    workgroup_count_x: u32,
    workgroup_count_y: u32,
    workgroup_count_z: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the dispatch to the owning backend.
    api.compute_pass_dispatch_workgroups(
        compute_pass,
        workgroup_count_x,
        workgroup_count_y,
        workgroup_count_z,
        loc,
    )
}

/*
Dispatches workgroups using arguments read from `indirect_buffer`.

Inputs:

- `compute_pass`: Compute pass receiving the dispatch.
- `indirect_buffer`: Buffer holding the indirect dispatch arguments.
- `indirect_offset`: Byte offset of the argument struct.
*/
compute_pass_dispatch_workgroups_indirect :: proc(
    compute_pass: Compute_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the indirect dispatch to the owning backend.
    api.compute_pass_dispatch_workgroups_indirect(
        compute_pass,
        indirect_buffer,
        indirect_offset,
        loc,
    )
}

/*
Ends the compute pass and resumes recording on the command encoder.

Inputs:

- `compute_pass`: Compute pass to close.

Note:

- The pass handle remains valid until released, but recording commands into it
  after this call is invalid.
*/
compute_pass_end :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Let the backend end native pass recording.
    api.compute_pass_end(compute_pass, loc)
}

/*
Inserts a debug marker at this point in the pass.

Inputs:

- `compute_pass`: Compute pass receiving the marker.
- `marker_label`: Label attached to the marker.
*/
compute_pass_insert_debug_marker :: proc(
    compute_pass: Compute_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the debug marker to the owning backend.
    api.compute_pass_insert_debug_marker(compute_pass, marker_label, loc)
}

/*
Ends the most recent debug group.

Inputs:

- `compute_pass`: Compute pass whose debug group is closed.

Note:

- The debug group stack must have a matching push.
*/
compute_pass_pop_debug_group :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the debug-group pop to the owning backend.
    api.compute_pass_pop_debug_group(compute_pass, loc)
}

/*
Starts a debug group.

Inputs:

- `compute_pass`: Compute pass receiving the debug group.
- `group_label`: Label attached to the group.
*/
compute_pass_push_debug_group :: proc(
    compute_pass: Compute_Pass,
    group_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the debug-group push to the owning backend.
    api.compute_pass_push_debug_group(compute_pass, group_label, loc)
}

/*
Binds `group` at `group_index`.

Inputs:

- `compute_pass`: Compute pass receiving the binding.
- `group_index`: Bind group slot to update.
- `group`: Bind group to bind.
- `dynamic_offsets`: One offset per dynamic binding in `group`.

Note:

- `dynamic_offsets` may be empty when the group has no dynamic bindings.
*/
compute_pass_set_bind_group :: proc(
    compute_pass: Compute_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Save or validate the group binding in backend pass state.
    api.compute_pass_set_bind_group(compute_pass, group_index, group, dynamic_offsets, loc)
}

/*
Sets push-constant data at `offset`.

Inputs:

- `compute_pass`: Compute pass receiving the immediate data.
- `offset`: Byte offset within the immediate-data range.
- `data`: Pointer to the data bytes to write.
- `size`: Number of bytes to write.
*/
compute_pass_set_immediates :: proc(
    compute_pass: Compute_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the immediate-data write to the owning backend.
    api.compute_pass_set_immediates(compute_pass, offset, data, size, loc)
}

/*
Sets the active compute pipeline.

Inputs:

- `compute_pass`: Compute pass receiving the pipeline.
- `pipeline`: Pipeline to use for later dispatches.
*/
compute_pass_set_pipeline :: proc(
    compute_pass: Compute_Pass,
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Forward the pipeline change to the owning backend.
    api.compute_pass_set_pipeline(compute_pass, pipeline, loc)
}

/*
Returns the `Compute_Pass`'s debug label.

The string is owned by the compute pass and stays valid until the next
`compute_pass_set_label()` or until the pass is released.

Inputs:

- `compute_pass`: Compute pass whose label is queried.

Returns:

- The pass's current debug label.
*/
compute_pass_get_label :: proc(compute_pass: Compute_Pass, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // The backend owns the label storage for the pass.
    return api.compute_pass_get_label(compute_pass, loc)
}

/*
Sets the `Compute_Pass`'s debug label.

The compute pass keeps its own copy of `label`, so the caller may release its
copy immediately after this call.

Inputs:

- `compute_pass`: Compute pass whose label is updated.
- `label`: New debug label.
*/
compute_pass_set_label :: proc(
    compute_pass: Compute_Pass,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Let the backend copy the label into pass-owned storage.
    api.compute_pass_set_label(compute_pass, label, loc)
}

/*
Increments the compute pass's reference count.

Inputs:

- `compute_pass`: Compute pass receiving another reference.

Note:

- Every `compute_pass_add_ref()` call must be balanced by
  `compute_pass_release()`.
*/
compute_pass_add_ref :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.compute_pass_add_ref(compute_pass, loc)
}

/*
Decrements the compute pass's reference count, destroying it at zero.

Inputs:

- `compute_pass`: Compute pass whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
compute_pass_release :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if compute_pass == {} {
        return
    }
    api := _device_get_device_api_impl(compute_pass.device, loc)
    // Let the backend drop its reference and free at zero.
    api.compute_pass_release(compute_pass, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Resolved compute-pass descriptor passed from core to backends.

`valid` carries the core validation result so native backends can create a
failed tombstone pass without re-running timestamp validation.
*/
_Compute_Pass_Descriptor_Impl :: struct {
    // Shared validation result for the pass descriptor.
    valid: bool,
}

/*
Shared compute-pass state embedded at the start of every native implementation.
*/
_Compute_Pass_Impl :: struct {
    // Backend device that owns the pass.
    device:  Device,
    // Encoder that opened the pass.
    encoder: Command_Encoder,
    ref:     Ref_Count_Type,
}

/*
Returns the shared implementation header behind a compute pass handle.

Inputs:

- `compute_pass`: Non-empty compute-pass handle.

Returns:

- The backend-specific implementation header.
*/
_compute_pass_get_internal_impl :: proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^_Compute_Pass_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(compute_pass != {}, "invalid compute pass", loc)
    api := _device_get_device_api_impl(compute_pass.device, loc)
    return api.compute_pass_get_internal_impl(compute_pass, loc)
}
