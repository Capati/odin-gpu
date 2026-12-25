#+build js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"

Gles_Compute_Pass_Impl :: struct {
    using base: _Compute_Pass_Impl,
    handle:     Gles_Compute_Pass_Handle,
    label:      string,
}

@(require_results)
gles_compute_pass_get_impl :: #force_inline proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^Gles_Compute_Pass_Impl {
    device_impl := gles_device_get_impl(compute_pass.device, loc)
    return get_handle_impl(&device_impl.compute_passes, compute_pass.handle, loc)
}

@(require_results)
gles_compute_pass_get_internal_impl :: proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^_Compute_Pass_Impl {
    return &gles_compute_pass_get_impl(compute_pass, loc).base
}

@(private = "file")
gles_compute_pass_unsupported :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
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

gles_compute_pass_begin_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    _ = query_set
    _ = query_index
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_end_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) {
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_write_timestamp :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    _ = query_set
    _ = query_index
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_dispatch_workgroups :: proc(
    compute_pass: Compute_Pass,
    workgroup_count_x: u32,
    workgroup_count_y: u32,
    workgroup_count_z: u32,
    loc := #caller_location,
) {
    _ = workgroup_count_x
    _ = workgroup_count_y
    _ = workgroup_count_z
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_dispatch_workgroups_indirect :: proc(
    compute_pass: Compute_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    _ = indirect_buffer
    _ = indirect_offset
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_end :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_insert_debug_marker :: proc(
    compute_pass: Compute_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    _ = marker_label
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_pop_debug_group :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_push_debug_group :: proc(
    compute_pass: Compute_Pass,
    group_label: string,
    loc := #caller_location,
) {
    _ = group_label
    gles_compute_pass_unsupported(compute_pass, loc)
}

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

gles_compute_pass_set_immediates :: proc(
    compute_pass: Compute_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    _ = offset
    _ = data
    _ = size
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_set_pipeline :: proc(
    compute_pass: Compute_Pass,
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    _ = pipeline
    gles_compute_pass_unsupported(compute_pass, loc)
}

gles_compute_pass_get_label :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> string {
    if compute_pass == {} {
        return ""
    }
    return gles_compute_pass_get_impl(compute_pass, loc).label
}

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
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_compute_pass_add_ref :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    if compute_pass == {} {
        return
    }
    impl := gles_compute_pass_get_impl(compute_pass, loc)
    add_ref(impl, loc)
}

gles_compute_pass_release :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    if compute_pass == {} {
        return
    }
    device_impl := gles_device_get_impl(compute_pass.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.compute_passes,
        unpack_handle(Gles_Compute_Pass_Handle, compute_pass.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.compute_passes, impl.handle)
    }
}
