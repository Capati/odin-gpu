#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"

/*
GLES/desktop-GL compute-pass recording and lifetime management.

A compute pass records pipelines, bind groups, dispatches, timestamps, debug
markers and debug groups into the shared command buffer. Usage conflicts are
checked per dispatch on GL, matching WebGPU's compute pass scope rules.
*/

/*
State for one GLES compute pass.
*/
GL_Compute_Pass_Impl :: struct {
    // Shared compute-pass fields: device, encoder and refcount.
    using base:           _Compute_Pass_Impl,
    // Key of this pass in the device compute-pass table.
    handle:               GL_Compute_Pass_Handle,
    // Owned debug label text.
    label:                string,
    // Whether the pass is open and accepting compute commands.
    is_computing:         bool,
    // Set when pass validation failed and further recording is rejected.
    is_invalid:           bool,
    // Current debug-group nesting depth.
    debug_group_depth:    u32,
    // Most recently bound compute pipeline.
    active_pipeline:      Compute_Pipeline,
    // Layout of the active pipeline, or `nil` for the empty layout.
    active_layout:        ^GL_Pipeline_Layout_Impl,
    // Currently bound bind groups indexed by group slot.
    bound_groups:         [MAX_BIND_GROUPS]Bind_Group,
    // Backing command buffer receiving recorded compute commands.
    cmdbuf:               ^GL_Command_Buffer_Impl,
    // Timestamp writes captured from the pass descriptor.
    timestamp_writes:     Render_Pass_Timestamp_Writes,
    // Whether `timestamp_writes` is present.
    has_timestamp_writes: bool,
}

/*
Resolves a compute-pass handle to its GLES implementation.
*/
@(require_results)
gl_compute_pass_get_impl :: #force_inline proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^GL_Compute_Pass_Impl {
    device_impl := gl_device_get_impl(compute_pass.device, loc)
    return get_handle_impl(&device_impl.compute_passes, compute_pass.handle, loc)
}

/*
Returns the shared `_Compute_Pass_Impl` portion of a compute pass.
*/
@(require_results)
gl_compute_pass_get_internal_impl :: proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^_Compute_Pass_Impl {
    return &gl_compute_pass_get_impl(compute_pass, loc).base
}

/*
Opens a compute pass over an encoder's command buffer.
*/
gl_compute_pass_begin_impl :: proc(
    encoder_impl: ^GL_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    descriptor: Compute_Pass_Descriptor,
    loc := #caller_location,
) -> Compute_Pass {
    device_impl := gl_device_get_impl(encoder_impl.device, loc)
    pass_impl, pass_handle := add_impl(&device_impl.compute_passes, GL_Compute_Pass_Impl {
        base = _Compute_Pass_Impl {
            device  = encoder_impl.device,
            encoder = command_encoder,
        },
        handle       = {},
        is_computing = true,
        cmdbuf       = encoder_impl.cmdbuf,
    })
    if pass_impl == nil {
        encoder_impl.is_computing = true
        return {}
    }
    pass_impl.handle = pass_handle
    if descriptor.label != "" {
        pass_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    if descriptor.timestamp_writes != nil {
        pass_impl.timestamp_writes = descriptor.timestamp_writes^
        pass_impl.has_timestamp_writes = true
    }
    usage_scope_clear(&encoder_impl.cmdbuf.pass_scope)
    encoder_impl.is_computing = true
    return new_handle(Compute_Pass, encoder_impl.device, pass_handle)
}

/*
Creates an invalid compute-pass tombstone for a failed begin.
*/
@(require_results)
gl_command_encoder_fail_compute_pass :: proc(
    impl: ^GL_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> Compute_Pass {
    impl.invalid = true
    device_impl := gl_device_get_impl(impl.device, loc)
    pass_impl, pass_handle := add_impl(&device_impl.compute_passes, GL_Compute_Pass_Impl {
        base = _Compute_Pass_Impl{device = impl.device, encoder = command_encoder},
        handle = {},
        is_invalid = true,
        cmdbuf = impl.cmdbuf,
    })
    if pass_impl == nil {
        return {}
    }
    pass_impl.handle = pass_handle
    return new_handle(Compute_Pass, impl.device, pass_handle)
}

/*
Reports whether a compute pass is open and valid.
*/
@(require_results)
gl_compute_pass_check_open :: proc(
    impl: ^GL_Compute_Pass_Impl,
    loc := #caller_location,
) -> bool {
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return false
    }
    return true
}

/*
Merges the pass's bound-group and optional extra-buffer usage into the command
buffer's per-dispatch usage scope.

Returns `true` when usage merged without conflict; reports a conflict and
clears the scope otherwise.
*/
@(require_results)
gl_compute_pass_merge_usage :: proc(
    impl: ^GL_Compute_Pass_Impl,
    extra_buffer: Buffer = {},
    extra_uses: Buffer_Uses = {},
    loc := #caller_location,
) -> bool {
    scope := &impl.cmdbuf.pass_scope
    usage_scope_clear(scope)
    if impl.active_layout != nil {
        for i in 0 ..< impl.active_layout.bind_group_layout_count {
            if i >= MAX_BIND_GROUPS {
                continue
            }
            group := impl.bound_groups[i]
            if group == {} {
                continue
            }
            group_impl := gl_bind_group_get_impl(group, loc)
            conflict: Usage_Conflict
            if !usage_scope_merge_bind_group(scope, &group_impl.used, &conflict) {
                gpu_report_validation_error(
                    impl.device,
                    "conflicting buffer or texture usages in one dispatch",
                    loc,
                )
                usage_scope_clear(scope)
                return false
            }
        }
    }
    if extra_buffer != {} && extra_uses != {} {
        buffer_impl, buffer_ok := gl_lookup_buffer(impl.device, extra_buffer, loc)
        if !buffer_ok {
            usage_scope_clear(scope)
            return false
        }
        conflict: Usage_Conflict
        if !usage_scope_add_buffer(
            scope,
            buffer_impl.tracker_index,
            extra_buffer,
            extra_uses,
            &conflict,
        ) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages in one dispatch",
                loc,
            )
            usage_scope_clear(scope)
            return false
        }
    }
    return true
}

/*
Validates and records a direct compute dispatch.
*/
gl_compute_pass_dispatch_workgroups :: proc(
    compute_pass: Compute_Pass,
    workgroup_count_x: u32,
    workgroup_count_y: u32,
    workgroup_count_z: u32,
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no compute pipeline is set", loc)
        return
    }
    if !gl_pipeline_bind_groups_validate(
        impl.device,
        impl.active_layout,
        impl.bound_groups,
        loc,
    ) {
        return
    }
    if !gl_bound_groups_texture_selectors_valid(
        impl.device,
        impl.active_layout,
        impl.bound_groups,
        loc,
    ) {
        return
    }
    limits := _device_get_internal_impl(impl.device, loc).limits
    if workgroup_count_x > limits.max_compute_workgroups_per_dimension ||
       workgroup_count_y > limits.max_compute_workgroups_per_dimension ||
       workgroup_count_z > limits.max_compute_workgroups_per_dimension {
        gpu_report_validation_error(
            impl.device,
            "dispatch workgroup count exceeds the device limit",
            loc,
        )
        return
    }
    if !gl_compute_pass_merge_usage(impl, {}, {}, loc) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Dispatch_Workgroups_Cmd, loc)
    cmd.workgroup_count_x = workgroup_count_x
    cmd.workgroup_count_y = workgroup_count_y
    cmd.workgroup_count_z = workgroup_count_z
}

/*
Validates and records an indirect compute dispatch.
*/
gl_compute_pass_dispatch_workgroups_indirect :: proc(
    compute_pass: Compute_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no compute pipeline is set", loc)
        return
    }
    if !gl_pipeline_bind_groups_validate(
        impl.device,
        impl.active_layout,
        impl.bound_groups,
        loc,
    ) {
        return
    }
    if !gl_bound_groups_texture_selectors_valid(
        impl.device,
        impl.active_layout,
        impl.bound_groups,
        loc,
    ) {
        return
    }
    buffer_impl, buffer_ok := gl_lookup_buffer(impl.device, indirect_buffer, loc)
    if !buffer_ok {
        return
    }
    if !_render_pass_indirect_binding_validate(
        impl.device,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        indirect_offset,
        12,
        loc,
    ) {
        return
    }
    if !gl_compute_pass_merge_usage(impl, indirect_buffer, Buffer_Uses{.Indirect}, loc) {
        return
    }
    gl_buffer_add_ref(indirect_buffer, loc)
    cmd := command_allocator_allocate(
        &impl.cmdbuf.commands,
        Dispatch_Workgroups_Indirect_Cmd,
        loc,
    )
    cmd.indirect_buffer = indirect_buffer
    cmd.indirect_offset = indirect_offset
}

/*
Validates and records a bind-group binding for the compute pass.
*/
gl_compute_pass_set_bind_group :: proc(
    compute_pass: Compute_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    device_impl := gl_device_get_impl(impl.device, loc)
    if _, ok := gl_validate_bind_group_set(
        impl.device,
        device_impl,
        group,
        group_index,
        dynamic_offsets,
        loc,
    ); !ok {
        return
    }
    if group != {} {
        gl_bind_group_add_ref(group, loc)
    }
    if group_index < MAX_BIND_GROUPS {
        impl.bound_groups[group_index] = group
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Bind_Group_Cmd, loc)
    cmd.index = group_index
    cmd.bind_group = group
    cmd.dynamic_offsets = gl_cmdbuf_dup_u32(impl.cmdbuf, dynamic_offsets)
}

/*
Validates and records immediate data for the compute pass.

Inputs:

- `compute_pass`: Open compute pass.
- `offset`: Destination offset in immediate data.
- `data`: Source immediate bytes.
- `size`: Byte size.

Note:

- Requires an active pipeline and pipeline layout, a 4-byte aligned offset and
  size, and a range within the layout's immediate size. Bytes are copied into
  command-buffer arena storage.
*/
gl_compute_pass_set_immediates :: proc(
    compute_pass: Compute_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    if impl.active_pipeline == {} || impl.active_layout == nil {
        gpu_report_validation_error(impl.device, "no compute pipeline is set", loc)
        return
    }
    if offset % 4 != 0 || size % 4 != 0 {
        gpu_report_validation_error(impl.device, "immediate data must be 4-byte aligned", loc)
        return
    }
    if u64(offset) + u64(size) > u64(impl.active_layout.immediate_size) {
        gpu_report_validation_error(
            impl.device,
            "immediate data exceeds the pipeline layout size",
            loc,
        )
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Immediate_Cmd, loc)
    cmd.offset = offset
    if size > 0 && data != nil {
        src := cast([^]u8)data
        cmd.data = gl_cmdbuf_dup_bytes(impl.cmdbuf, src[:int(size)])
    }
}

/*
Validates, retains and records the compute pipeline for the pass.
*/
gl_compute_pass_set_pipeline :: proc(
    compute_pass: Compute_Pass,
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    pipeline_impl, ok := gl_lookup_compute_pipeline(impl.device, pipeline, loc)
    if !ok {
        return
    }
    gl_compute_pipeline_add_ref(pipeline, loc)
    impl.active_pipeline = pipeline
    impl.active_layout = pipeline_impl.layout_impl
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Compute_Pipeline_Cmd, loc)
    cmd.pipeline = pipeline
}

/*
Validates and records a timestamp write inside the compute pass.
*/
gl_compute_pass_write_timestamp :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    if !device_has_feature(impl.device, .Timestamp_Query_Inside_Passes) {
        gpu_report_validation_error(
            impl.device,
            "timestamp writes inside passes require the [Timestamp_Query_Inside_Passes] feature",
            loc,
        )
        return
    }
    set_impl, set_ok := gl_lookup_query_set(impl.device, query_set, loc)
    if !set_ok {
        return
    }
    if set_impl.type != .Timestamp {
        gpu_report_validation_error(
            impl.device,
            "timestamp writes require a timestamp query set",
            loc,
        )
        return
    }
    if !_query_set_index_validate(impl.device, query_index, set_impl.count, loc) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
    cmd.query_set = query_set
    cmd.query_index = query_index
    gl_query_set_add_ref(query_set, loc)
}

/*
Reports that pipeline-statistics queries are unsupported inside compute passes.
*/
gl_compute_pass_begin_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    _ = query_set
    _ = query_index
    gpu_report_validation_error(
        impl.device,
        "pipeline statistics queries are not supported by the GL backend",
        loc,
    )
}

/*
Reports that pipeline-statistics query ends are unsupported on this backend.
*/
gl_compute_pass_end_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    gpu_report_validation_error(
        impl.device,
        "pipeline statistics queries are not supported by the GL backend",
        loc,
    )
}

/*
Ends the compute pass and closes its recorded state.
*/
gl_compute_pass_end :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the pass ended",
            loc,
        )
        impl.debug_group_depth = 0
        impl.is_invalid = true
    }
    _ = command_allocator_allocate(&impl.cmdbuf.commands, End_Compute_Pass_Cmd, loc)
    if impl.has_timestamp_writes &&
       impl.timestamp_writes.end_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED {
        ts := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
        ts.query_set = impl.timestamp_writes.query_set
        ts.query_index = impl.timestamp_writes.end_of_pass_write_index
        gl_query_set_add_ref(ts.query_set, loc)
    }
    impl.is_computing = false
    encoder_impl := gl_command_encoder_get_impl(impl.encoder, loc)
    encoder_impl.is_computing = false
    usage_scope_clear(&impl.cmdbuf.pass_scope)
}

/*
Records a debug marker inside the compute pass.
*/
gl_compute_pass_insert_debug_marker :: proc(
    compute_pass: Compute_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = gl_cmdbuf_dup_string(impl.cmdbuf, marker_label)
}

/*
Records a debug-group pop inside the compute pass.
*/
gl_compute_pass_pop_debug_group :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.is_invalid = true
        return
    }
    impl.debug_group_depth -= 1
    _ = command_allocator_allocate(&impl.cmdbuf.commands, Pop_Debug_Group_Cmd, loc)
}

/*
Records a debug-group push inside the compute pass.
*/
gl_compute_pass_push_debug_group :: proc(
    compute_pass: Compute_Pass,
    group_label: string,
    loc := #caller_location,
) {
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    if !gl_compute_pass_check_open(impl, loc) {
        return
    }
    impl.debug_group_depth += 1
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = gl_cmdbuf_dup_string(impl.cmdbuf, group_label)
}

/*
Returns the compute-pass debug label.
*/
gl_compute_pass_get_label :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> string {
    if compute_pass == {} {
        return ""
    }
    return gl_compute_pass_get_impl(compute_pass, loc).label
}

/*
Replaces the compute-pass debug label.
*/
gl_compute_pass_set_label :: proc(
    compute_pass: Compute_Pass,
    label: string,
    loc := #caller_location,
) {
    if compute_pass == {} {
        return
    }
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the compute-pass handle's reference count.
*/
gl_compute_pass_add_ref :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    if compute_pass == {} {
        return
    }
    impl := gl_compute_pass_get_impl(compute_pass, loc)
    add_ref(impl, loc)
}

/*
Releases one reference to a GLES compute pass.
*/
gl_compute_pass_release :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    if compute_pass == {} {
        return
    }
    device_impl := gl_device_get_impl(compute_pass.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.compute_passes,
        unpack_handle(GL_Compute_Pass_Handle, compute_pass.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        if impl.is_computing {
            encoder_impl := gl_command_encoder_get_impl(impl.encoder, loc)
            impl.is_computing = false
            encoder_impl.is_computing = false
            encoder_impl.is_encoding = false
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.compute_passes, impl.handle)
    }
}
