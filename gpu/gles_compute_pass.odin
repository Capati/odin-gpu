#+build js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"

/*
WebGL2 compute-pass handle and unsupported-feature entry points.

WebGL2 has no compute shader support, so compute-pass recording calls report a
validation error; handles, labels and refcount lifetime remain linkable.
*/

/*
State for one WebGL2 compute-pass handle.

Wraps the shared pass header with the table handle and owned label.
*/
Gles_Compute_Pass_Impl :: struct {
    // Shared compute-pass fields: device, encoder, flags and refcount.
    using base: _Compute_Pass_Impl,
    // Key of this pass in the device compute-pass table.
    handle:     Gles_Compute_Pass_Handle,
    // Owned debug label text.
    label:      string,
}

/*
Resolves a compute-pass handle to its WebGL2 implementation.

Inputs:

- `compute_pass`: Compute-pass handle to look up.

Returns:

- Pointer to the live `Gles_Compute_Pass_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gles_compute_pass_get_impl :: #force_inline proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^Gles_Compute_Pass_Impl {
    // Resolve through the owning device's compute-pass table.
    device_impl := gles_device_get_impl(compute_pass.device, loc)
    return get_handle_impl(&device_impl.compute_passes, compute_pass.handle, loc)
}

/*
Returns the shared `_Compute_Pass_Impl` portion of a compute pass.

Inputs:

- `compute_pass`: Compute-pass handle to resolve.

Returns:

- Pointer to the shared compute-pass header.
*/
@(require_results)
gles_compute_pass_get_internal_impl :: proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^_Compute_Pass_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gles_compute_pass_get_impl(compute_pass, loc).base
}

/*
Reports that compute passes are unsupported by WebGL2.

Inputs:

- `compute_pass`: Pass handle used to report the error.
- `loc`: Caller location.

Note:

- Empty or device-less handles are ignored.
*/
@(private = "file")
gles_compute_pass_unsupported :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    // Ignore empty/device-less handles and report unsupported compute work.
    if compute_pass == {} {
        return
    }
    device := compute_pass.device
    if device != nil {
        gpu_report_validation_error(
            device,
            "compute passes are not supported by the WebGL2 backend",
            loc,
        )
    }
}

/*
Reports unsupported pipeline-statistics query begin on compute passes.

Inputs:

- `compute_pass`: Pass handle.
- `query_set`/`query_index`: Query target (ignored).

Note:

- Reports a validation error on a live handle.
*/
gles_compute_pass_begin_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    // Pipeline statistics are unavailable on WebGL2.
    _ = query_set
    _ = query_index
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported pipeline-statistics query end on compute passes.

Inputs:

- `compute_pass`: Pass handle.
*/
gles_compute_pass_end_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) {
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported timestamp writes on compute passes.

Inputs:

- `compute_pass`: Pass handle.
- `query_set`/`query_index`: Query target (ignored).
*/
gles_compute_pass_write_timestamp :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    // WebGL2 cannot write compute timestamps.
    _ = query_set
    _ = query_index
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported direct compute dispatch on WebGL2.

Inputs:

- `compute_pass`: Pass handle.
- `workgroup_count_x/y/z`: Requested dispatch dimensions.
*/
gles_compute_pass_dispatch_workgroups :: proc(
    compute_pass: Compute_Pass,
    workgroup_count_x: u32,
    workgroup_count_y: u32,
    workgroup_count_z: u32,
    loc := #caller_location,
) {
    // WebGL2 cannot dispatch compute workgroups.
    _ = workgroup_count_x
    _ = workgroup_count_y
    _ = workgroup_count_z
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported indirect compute dispatch on WebGL2.

Inputs:

- `compute_pass`: Pass handle.
- `indirect_buffer`/`indirect_offset`: Indirect args (ignored).
*/
gles_compute_pass_dispatch_workgroups_indirect :: proc(
    compute_pass: Compute_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // WebGL2 has no indirect compute dispatch.
    _ = indirect_buffer
    _ = indirect_offset
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported compute-pass end on WebGL2.

Inputs:

- `compute_pass`: Pass handle.
*/
gles_compute_pass_end :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported compute debug markers on WebGL2.

Inputs:

- `compute_pass`: Pass handle.
- `marker_label`: Marker label (ignored).
*/
gles_compute_pass_insert_debug_marker :: proc(
    compute_pass: Compute_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    // WebGL2 has no compute debug markers.
    _ = marker_label
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported compute debug-group pops on WebGL2.

Inputs:

- `compute_pass`: Pass handle.
*/
gles_compute_pass_pop_debug_group :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported compute debug-group pushes on WebGL2.

Inputs:

- `compute_pass`: Pass handle.
- `group_label`: Group label (ignored).
*/
gles_compute_pass_push_debug_group :: proc(
    compute_pass: Compute_Pass,
    group_label: string,
    loc := #caller_location,
) {
    // WebGL2 has no compute debug groups.
    _ = group_label
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported compute bind-group binding on WebGL2.

Inputs:

- `compute_pass`: Pass handle.
- `group_index`/`group`/`dynamic_offsets`: Binding state (ignored).
*/
gles_compute_pass_set_bind_group :: proc(
    compute_pass: Compute_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    _ = group_index
    _ = group
    _ = dynamic_offsets
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported compute immediates on WebGL2.

Inputs:

- `compute_pass`: Pass handle.
- `offset`/`data`/`size`: Immediate payload (ignored).
*/
gles_compute_pass_set_immediates :: proc(
    compute_pass: Compute_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    // WebGL2 has no compute immediates.
    _ = offset
    _ = data
    _ = size
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Reports unsupported compute pipeline binding on WebGL2.

Inputs:

- `compute_pass`: Pass handle.
- `pipeline`: Requested pipeline (ignored).
*/
gles_compute_pass_set_pipeline :: proc(
    compute_pass: Compute_Pass,
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    // WebGL2 has no compute pipelines.
    _ = pipeline
    gles_compute_pass_unsupported(compute_pass, loc)
}

/*
Returns the compute-pass debug label.

Inputs:

- `compute_pass`: Pass handle.

Returns:

- Stored label, or `""` for an empty handle.
*/
gles_compute_pass_get_label :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> string {
    // Empty handles have no label.
    if compute_pass == {} {
        return ""
    }
    return gles_compute_pass_get_impl(compute_pass, loc).label
}

/*
Replaces the compute-pass debug label.

Inputs:

- `compute_pass`: Pass handle.
- `label`: New label text.

Note:

- Empty handles are ignored.
*/
gles_compute_pass_set_label :: proc(
    compute_pass: Compute_Pass,
    label: string,
    loc := #caller_location,
) {
    if compute_pass == {} {
        return
    }
    impl := gles_compute_pass_get_impl(compute_pass, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the compute-pass handle's reference count.

Inputs:

- `compute_pass`: Pass handle to retain.

Note:

- Empty handles are ignored.
*/
gles_compute_pass_add_ref :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    if compute_pass == {} {
        return
    }
    impl := gles_compute_pass_get_impl(compute_pass, loc)
    // Retain the compute-pass handle.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 compute pass.

Inputs:

- `compute_pass`: Pass handle whose reference is dropped.

Note:

- Empty/stale handles are ignored; the last reference frees the label and retires
  the table entry.
*/
gles_compute_pass_release :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    if compute_pass == {} {
        return
    }
    device_impl := gles_device_get_impl(compute_pass.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.compute_passes,
        unpack_handle(Gles_Compute_Pass_Handle, compute_pass.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Free label and retire the device table entry.
        context.allocator = device_impl.allocator
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.compute_passes, impl.handle)
    }
}
