#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

/*
D3D11 compute-pass recording and lifetime management.

A compute pass is opened from a command encoder, records pipelines, bind groups,
immediates, dispatches, timestamps, pipeline-statistics queries and debug
markers into the shared command buffer, and validates live resources and usage
conflicts before recording each operation.
*/

/*
Handle identifying a compute pass in the D3D11 device table.
*/
D3D11_Compute_Pass_Handle :: distinct hm.Handle64
/*
Handle-to-implementation table for D3D11 compute passes.
*/
D3D11_DHM_Compute_Passes  :: DHM_Resource(D3D11_Compute_Pass_Impl, D3D11_Compute_Pass_Handle)

/*
Recording state for one D3D11 compute pass.

Tracks the owning encoder, active pipeline/layout, bound groups, debug-group
depth, timestamp writes and the shared command buffer receiving recorded work.
*/
D3D11_Compute_Pass_Impl :: struct {
    // Shared pass fields: device and owning encoder handle.
    using base:           _Compute_Pass_Impl,
    // Key of this pass in the device compute-pass table.
    handle:               D3D11_Compute_Pass_Handle,
    // Owned debug label text.
    label:                string,
    // Whether the pass is open and accepting compute commands.
    is_computing:         bool,
    // Set when pass validation failed and further recording is rejected.
    is_invalid:           bool,
    // Current debug-group nesting depth.
    debug_group_depth:    u32,
    // Currently bound compute pipeline handle.
    active_pipeline:      Compute_Pipeline,
    // Layout of the active pipeline, or nil for the empty layout.
    active_layout:        ^D3D11_Pipeline_Layout_Impl,
    // Bound groups by bind-group index for usage and validation checks.
    bound_groups:         [MAX_BIND_GROUPS]Bind_Group,
    // Backing command buffer receiving recorded compute commands.
    cmdbuf:               ^D3D11_Command_Buffer_Impl,
    // Timestamp writes captured from the pass descriptor.
    timestamp_writes:     Render_Pass_Timestamp_Writes,
    // Whether timestamp writes were supplied for this pass.
    has_timestamp_writes: bool,
}

/*
Resolves a compute-pass handle to its D3D11 implementation.

Inputs:

- `compute_pass`: Compute-pass handle to look up.

Returns:

- Pointer to the live `D3D11_Compute_Pass_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
d3d11_compute_pass_get_impl :: #force_inline proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^D3D11_Compute_Pass_Impl {
    // Resolve through the owning device's compute-pass table.
    device_impl := d3d11_device_get_impl(compute_pass.device, loc)
    return get_handle_impl(&device_impl.compute_passes, compute_pass.handle, loc)
}

/*
Validates a bind-group binding and its dynamic offsets for compute use.

Inputs:

- `device`: Device used for validation and ownership checks.
- `device_impl`: Device implementation holding limits and bind-group tables.
- `group`: Bind group to bind, or `{}` to clear the slot.
- `group_index`: Bind-group slot index.
- `offsets`: Dynamic offsets supplied for the group.

Returns:

- `group_impl`: Live bind-group implementation, or `nil` for an empty slot.
- `ok`: `true` when the slot, group liveness, device ownership, resource
  liveness and dynamic offsets are valid.

Note:

- Destroyed buffers, destroyed texture views and destroyed external-texture
  planes are rejected.
- Dynamic bindings are checked against the device's uniform/storage offset
  alignment limits and buffer sizes.
*/
@(require_results)
d3d11_validate_bind_group_set :: proc(
    device: Device,
    device_impl: ^D3D11_Device_Impl,
    group: Bind_Group,
    group_index: u32,
    offsets: []u32,
    loc := #caller_location,
) -> (
    group_impl: ^D3D11_Bind_Group_Impl,
    ok: bool,
) {
    // Validate the slot index, then handle clearing the slot.
    limits := device_impl.limits
    if !_bind_group_index_validate(device, group_index, loc) {
        return nil, false
    }
    if group == {} {
        if !_bind_group_dynamic_offset_count_validate(device, 0, len(offsets), true, loc) {
            return nil, false
        }
        return nil, true
    }
    // Resolve the bind group and verify device ownership.
    group_device := d3d11_device_get_impl(group.device, loc)
    group_impl = dhm_get_if_valid(
        &group_device.bind_groups,
        unpack_handle(D3D11_Bind_Group_Handle, group.handle),
    )
    if group_impl == nil {
        gpu_report_validation_error(device, "bind group is not a live bind group", loc)
        return nil, false
    }
    if group_impl.device != device {
        gpu_report_validation_error(device, "bind group belongs to another device", loc)
        return nil, false
    }
    if !_bind_group_dynamic_offset_count_validate(
        device,
        len(group_impl.dynamic_bindings),
        len(offsets),
        false,
        loc,
    ) {
        return nil, false
    }
    // Reject resources referenced by the group that have been destroyed.
    for _, entry in group_impl.entries {
        if entry.kind == .Buffer && entry.buffer_impl.destroyed {
            gpu_report_validation_error(device, "bind group references a destroyed buffer", loc)
            return nil, false
        }
        if entry.kind == .Texture_View &&
           d3d11_texture_get_impl(entry.texture_view_impl.texture, loc).destroyed {
            gpu_report_validation_error(device, "bind group references a destroyed texture", loc)
            return nil, false
        }
        if entry.kind == .External_Texture && entry.external_impl != nil {
            for plane in 0 ..< int(entry.external_impl.num_planes) {
                view_impl := entry.external_impl.plane_impls[plane]
                if d3d11_texture_get_impl(view_impl.texture, loc).destroyed {
                    gpu_report_validation_error(
                        device,
                        "bind group references a destroyed texture",
                        loc,
                    )
                    return nil, false
                }
            }
        }
    }
    // Validate each dynamic binding's alignment, range and supplied offset.
    for binding, i in group_impl.dynamic_bindings {
        buffer_impl := d3d11_buffer_get_impl(binding.buffer, loc)
        alignment := u64(limits.min_uniform_buffer_offset_alignment)
        if !binding.is_uniform {
            alignment = u64(limits.min_storage_buffer_offset_alignment)
        }
        visible := buffer_impl.visible_size
        bound_size := visible - min(binding.buffer_offset, visible)
        if binding.buffer_size != WHOLE_SIZE {
            bound_size = binding.buffer_size
        }
        if !_bind_group_dynamic_offset_validate(
            device,
            alignment,
            binding.buffer_offset,
            bound_size,
            visible,
            offsets[i],
            loc,
        ) {
            return nil, false
        }
    }
    return group_impl, true
}

/*
Opens a D3D11 compute pass over an encoder's command buffer.

Inputs:

- `encoder_impl`: Encoder implementation that owns the pass.
- `command_encoder`: Public encoder handle stored on the pass base.
- `descriptor`: Compute-pass descriptor with label and timestamp writes.

Returns:

- A new `Compute_Pass` handle.

Note:

- Clones the label, records the beginning timestamp write when requested, marks
  the encoder as computing and opens the pass handle.
*/
d3d11_compute_pass_begin_impl :: proc(
    encoder_impl: ^D3D11_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    descriptor: Compute_Pass_Descriptor,
    loc := #caller_location,
) -> Compute_Pass {
    device_impl := d3d11_device_get_impl(encoder_impl.device, loc)
    // Publish the pass implementation over the encoder's command buffer.
    pass_impl, pass_handle := add_impl(&device_impl.compute_passes, D3D11_Compute_Pass_Impl {
            base = _Compute_Pass_Impl{device = encoder_impl.device, encoder = command_encoder},
            is_computing = true,
            cmdbuf = encoder_impl.cmdbuf,
        })
    // Clone the label and record the beginning timestamp write when requested.
    pass_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    if descriptor.timestamp_writes != nil {
        tw := descriptor.timestamp_writes^
        pass_impl.timestamp_writes = tw
        pass_impl.has_timestamp_writes = true
        if tw.beginning_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED {
            cmd := command_allocator_allocate(&pass_impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
            cmd.query_set = tw.query_set
            cmd.query_index = tw.beginning_of_pass_write_index
        }
    }
    // Mark the encoder as computing and return the public pass handle.
    encoder_impl.is_computing = true
    return new_handle(Compute_Pass, encoder_impl.device, pass_handle)
}

/*
Creates an invalid compute-pass tombstone for a failed begin.

Inputs:

- `impl`: Encoder implementation that failed to begin a pass.
- `command_encoder`: Public encoder handle stored on the tombstone.

Returns:

- A `Compute_Pass` handle marked invalid.

Note:

- Marks the encoder invalid and does not open an active compute pass.
*/
@(require_results)
d3d11_command_encoder_fail_compute_pass :: proc(
    impl: ^D3D11_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> Compute_Pass {
    // Invalidate the encoder and publish an invalid pass tombstone.
    impl.invalid = true
    device_impl := d3d11_device_get_impl(impl.device, loc)
    pass_impl, pass_handle := add_impl(&device_impl.compute_passes, D3D11_Compute_Pass_Impl {
        base = _Compute_Pass_Impl{device = impl.device, encoder = command_encoder},
        is_invalid = true,
        cmdbuf = impl.cmdbuf,
    })
    _ = pass_impl
    return new_handle(Compute_Pass, impl.device, pass_handle)
}

/*
Merges the pass's bound-group and extra-buffer usage into the command buffer.

Inputs:

- `impl`: Compute pass whose usage is merged.
- `extra_buffer`: Optional additional buffer used by the operation.
- `extra_uses`: Usage flags for `extra_buffer`.

Returns:

- `true` when usage merged successfully; `false` after reporting a usage
  conflict and clearing the pass scope.

Note:

- The pass usage scope is cleared, merged from each active bound group and then
  folded into the command-buffer tracker.
*/
@(require_results)
d3d11_compute_pass_merge_usage :: proc(
    impl: ^D3D11_Compute_Pass_Impl,
    extra_buffer: Buffer = {},
    extra_uses: Buffer_Uses = {},
    loc := #caller_location,
) -> bool {
    // Start from an empty pass scope and merge each bound group's usage.
    scope := &impl.cmdbuf.pass_scope
    usage_scope_clear(scope)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    if impl.active_layout != nil {
        for i in 0 ..< impl.active_layout.bind_group_layout_count {
            if i >= MAX_BIND_GROUPS {
                continue
            }
            group := impl.bound_groups[i]
            if group == {} {
                continue
            }
            group_impl := dhm_get_if_valid(
                &device_impl.bind_groups,
                unpack_handle(D3D11_Bind_Group_Handle, group.handle),
            )
            if group_impl == nil {
                continue
            }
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
    // Merge the optional extra buffer usage used by indirect dispatch.
    if extra_buffer != {} {
        buffer_impl, ok := d3d11_lookup_buffer(impl.device, extra_buffer, loc)
        if ok {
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
    }
    // Fold the merged pass scope into the command-buffer tracker.
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, scope, loc)
    return true
}

/*
Validates and records a direct compute dispatch.

Inputs:

- `compute_pass`: Active compute pass.
- `workgroup_count_x`: Workgroup count on X.
- `workgroup_count_y`: Workgroup count on Y.
- `workgroup_count_z`: Workgroup count on Z.

Note:

- Requires an active pipeline, satisfied bind groups, compatible usage and
  workgroup counts within the device limit.
*/
d3d11_compute_pass_dispatch_workgroups :: proc(
    compute_pass: Compute_Pass,
    workgroup_count_x: u32,
    workgroup_count_y: u32,
    workgroup_count_z: u32,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no compute pipeline is set", loc)
        return
    }
    // Validate bound groups, dispatch limits and usage before recording.
    if !d3d11_pipeline_bind_groups_validate(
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
    if !d3d11_compute_pass_merge_usage(impl, {}, {}, loc) {
        return
    }
    // Record the validated workgroup counts.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Dispatch_Workgroups_Cmd, loc)
    cmd.workgroup_count_x = workgroup_count_x
    cmd.workgroup_count_y = workgroup_count_y
    cmd.workgroup_count_z = workgroup_count_z
}

/*
Validates and records an indirect compute dispatch.

Inputs:

- `compute_pass`: Active compute pass.
- `indirect_buffer`: Buffer holding the 12-byte dispatch arguments.
- `indirect_offset`: Byte offset of the dispatch arguments.

Note:

- Requires an active pipeline, satisfied bind groups, a live indirect buffer
  with `Indirect` usage and a valid 12-byte range, then records the dispatch.
*/
d3d11_compute_pass_dispatch_workgroups_indirect :: proc(
    compute_pass: Compute_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no compute pipeline is set", loc)
        return
    }
    if !d3d11_pipeline_bind_groups_validate(
        impl.device,
        impl.active_layout,
        impl.bound_groups,
        loc,
    ) {
        return
    }
    // Resolve the indirect buffer and validate its usage and 12-byte range.
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, indirect_buffer, loc)
    if !ok {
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
    if !d3d11_compute_pass_merge_usage(impl, indirect_buffer, Buffer_Uses{.Indirect}, loc) {
        return
    }
    // Record the validated indirect dispatch and copy dynamic offsets to arena.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Dispatch_Workgroups_Indirect_Cmd, loc)
    cmd.indirect_buffer = indirect_buffer
    cmd.indirect_offset = indirect_offset
}

/*
Validates and records a bind-group binding for the compute pass.

Inputs:

- `compute_pass`: Active compute pass.
- `group_index`: Bind-group slot index.
- `group`: Bind group handle, or `{}` to clear the slot.
- `dynamic_offsets`: Dynamic offsets for the group.

Note:

- Validates group liveness, resource liveness and dynamic offsets before
  retaining the group and recording a `Set_Bind_Group_Cmd`.
*/
d3d11_compute_pass_set_bind_group :: proc(
    compute_pass: Compute_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Validate the group slot, liveness and dynamic offsets.
    if _, ok := d3d11_validate_bind_group_set(
        impl.device,
        device_impl,
        group,
        group_index,
        dynamic_offsets,
        loc,
    ); !ok {
        return
    }
    // The recorded command owns the bind-group reference until replay cleanup.
    if group != {} {
        d3d11_bind_group_add_ref(group, loc)
    }
    if group_index < MAX_BIND_GROUPS {
        impl.bound_groups[group_index] = group
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Bind_Group_Cmd, loc)
    cmd.index = group_index
    cmd.bind_group = group
    cmd.dynamic_offsets = d3d11_cmdbuf_dup_u32(impl.cmdbuf, dynamic_offsets)
}

/*
Validates and records immediate constant data for the compute pass.

Inputs:

- `compute_pass`: Active compute pass.
- `offset`: Destination offset in the immediate data.
- `data`: Source immediate bytes.
- `size`: Byte size of the immediate data.

Note:

- Requires an active pipeline/layout, 4-byte-aligned offset and size, and a range
  within the layout's immediate size.
- Data bytes are copied into command-buffer arena storage when provided.
*/
d3d11_compute_pass_set_immediates :: proc(
    compute_pass: Compute_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Immediates require an active layout and aligned in-range data.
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
    // Record the offset and copy provided immediate bytes into the arena.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Immediate_Cmd, loc)
    cmd.offset = offset
    if size > 0 && data != nil {
        src := cast([^]u8)data
        cmd.data = d3d11_cmdbuf_dup_bytes(impl.cmdbuf, src[:size])
    }
}

/*
Validates, retains and records the compute pipeline for the pass.

Inputs:

- `compute_pass`: Active compute pass.
- `pipeline`: Compute pipeline to bind.

Note:

- Rejects empty or stale pipelines and pipelines owned by another device.
- Retains the pipeline and caches its layout for later validation.
*/
d3d11_compute_pass_set_pipeline :: proc(
    compute_pass: Compute_Pass,
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Resolve the pipeline without panicking and verify its device.
    if pipeline == {} {
        gpu_report_validation_error(impl.device, "compute pipeline is not live", loc)
        return
    }
    pipeline_impl := dhm_get_if_valid(
        &d3d11_device_get_impl(pipeline.device, loc).compute_pipelines,
        unpack_handle(D3D11_Compute_Pipeline_Handle, pipeline.handle),
    )
    if pipeline_impl == nil {
        gpu_report_validation_error(impl.device, "compute pipeline is not live", loc)
        return
    }
    if pipeline_impl.device != impl.device {
        gpu_report_validation_error(impl.device, "compute pipeline belongs to another device", loc)
        return
    }
    // Retain the pipeline for the recorded command and cache its layout.
    d3d11_compute_pipeline_add_ref(pipeline, loc)
    impl.active_pipeline = pipeline
    impl.active_layout = pipeline_impl.layout_impl
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Compute_Pipeline_Cmd, loc)
    cmd.pipeline = pipeline
}

/*
Validates and records a timestamp write inside the compute pass.

Inputs:

- `compute_pass`: Active compute pass.
- `query_set`: Timestamp query set.
- `query_index`: Query index to write.

Note:

- Requires a live timestamp query set and a valid query index.
*/
d3d11_compute_pass_write_timestamp :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Validate the timestamp set and index before recording.
    set_impl, ok := d3d11_lookup_query_set(impl.device, query_set, .Timestamp, loc)
    if !ok {
        return
    }
    if !_query_set_index_validate(impl.device, query_index, set_impl.count, loc) {
        return
    }
    // Record the timestamp write for replay.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
    cmd.query_set = query_set
    cmd.query_index = query_index
}

/*
Validates and records the start of a pipeline-statistics query.

Inputs:

- `compute_pass`: Active compute pass.
- `query_set`: Pipeline-statistics query set.
- `query_index`: Query index to begin.

Note:

- Requires a live pipeline-statistics query set and a valid query index.
*/
d3d11_compute_pass_begin_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Validate the statistics set and index before recording the begin.
    set_impl, ok := d3d11_lookup_query_set(impl.device, query_set, .Pipeline_Statistics, loc)
    if !ok {
        return
    }
    if !_query_set_index_validate(impl.device, query_index, set_impl.count, loc) {
        return
    }
    // Record the pipeline-statistics query start.
    cmd := command_allocator_allocate(
        &impl.cmdbuf.commands,
        Begin_Pipeline_Statistics_Query_Cmd,
        loc,
    )
    cmd.query_set = query_set
    cmd.query_index = query_index
}

/*
Records the end of the current pipeline-statistics query.

Inputs:

- `compute_pass`: Active compute pass.

Note:

- Reports an error when the pass has already ended or is invalid.
*/
d3d11_compute_pass_end_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Record the matching query end.
    _ = command_allocator_allocate(&impl.cmdbuf.commands, End_Pipeline_Statistics_Query_Cmd, loc)
}

/*
Ends the compute pass, emits closing commands and restores encoder state.

Inputs:

- `compute_pass`: Compute pass to end.

Note:

- An unclosed debug group reports an error and marks the pass invalid.
- Records the end-of-pass timestamp when requested, records `End_Compute_Pass_Cmd`,
  clears computing state on the pass and encoder, and folds pass usage.
*/
d3d11_compute_pass_end :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Unclosed debug groups invalidate the pass and reset the depth.
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the pass ended",
            loc,
        )
        impl.debug_group_depth = 0
        impl.is_invalid = true
    }
    // Record the end-of-pass timestamp, pass end and restore encoder state.
    if impl.has_timestamp_writes &&
       impl.timestamp_writes.end_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED {
        cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
        cmd.query_set = impl.timestamp_writes.query_set
        cmd.query_index = impl.timestamp_writes.end_of_pass_write_index
    }
    _ = command_allocator_allocate(&impl.cmdbuf.commands, End_Compute_Pass_Cmd, loc)
    encoder_impl := d3d11_command_encoder_get_impl(impl.encoder, loc)
    // Clear computing state and fold pass usage into the command buffer.
    impl.is_computing = false
    encoder_impl.is_computing = false
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.pass_scope, loc)
}

/*
Records a debug marker inside the compute pass.

Inputs:

- `compute_pass`: Active compute pass.
- `marker_label`: Marker label copied into command-buffer arena storage.

Note:

- Reports an error when the pass has ended or is invalid.
*/
d3d11_compute_pass_insert_debug_marker :: proc(
    compute_pass: Compute_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Copy the marker label into arena storage and record it.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = d3d11_cmdbuf_dup_string(impl.cmdbuf, marker_label)
}

/*
Records a debug-group push inside the compute pass.

Inputs:

- `compute_pass`: Active compute pass.
- `group_label`: Group label copied into command-buffer arena storage.

Note:

- Increments the pass debug-group depth for end-time validation.
*/
d3d11_compute_pass_push_debug_group :: proc(
    compute_pass: Compute_Pass,
    group_label: string,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Track nesting and record the group label in arena storage.
    impl.debug_group_depth += 1
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = d3d11_cmdbuf_dup_string(impl.cmdbuf, group_label)
}

/*
Records a debug-group pop inside the compute pass.

Inputs:

- `compute_pass`: Active compute pass.

Note:

- Popping an empty stack reports an error and marks the pass invalid.
*/
d3d11_compute_pass_pop_debug_group :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing || impl.is_invalid {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Popping an empty debug group invalidates the pass.
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.is_invalid = true
        return
    }
    impl.debug_group_depth -= 1
    _ = command_allocator_allocate(&impl.cmdbuf.commands, Pop_Debug_Group_Cmd, loc)
}

/*
Returns the compute pass's debug label.

Inputs:

- `compute_pass`: Pass whose label is queried.

Returns:

- The stored label string.
*/
d3d11_compute_pass_get_label :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the pass implementation.
    return d3d11_compute_pass_get_impl(compute_pass, loc).label
}

/*
Replaces the compute pass's debug label.

Inputs:

- `compute_pass`: Pass whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed.
*/
d3d11_compute_pass_set_label :: proc(
    compute_pass: Compute_Pass,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the compute pass's reference count.

Inputs:

- `compute_pass`: Pass to retain.

Note:

- Balance with `d3d11_compute_pass_release`.
*/
d3d11_compute_pass_add_ref :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    impl := d3d11_compute_pass_get_impl(compute_pass, loc)
    // Retain the compute-pass implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 compute pass.

Inputs:

- `compute_pass`: Compute-pass handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference clears active computing state, frees the label and retires
  the device table entry.
*/
d3d11_compute_pass_release :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    // Empty handles name no live pass.
    if compute_pass == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(compute_pass.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.compute_passes,
        unpack_handle(D3D11_Compute_Pass_Handle, compute_pass.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Close active computing state before freeing the label and table entry.
        if impl.is_computing {
            encoder_impl := d3d11_command_encoder_get_impl(impl.encoder, loc)
            impl.is_computing = false
            encoder_impl.is_computing = false
        }
        device_impl := d3d11_device_get_impl(impl.device, loc)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.compute_passes, impl.handle)
    }
}

/*
Returns the shared `_Compute_Pass_Impl` portion of a compute pass.

Inputs:

- `compute_pass`: Compute-pass handle to resolve.

Returns:

- Pointer to the shared compute-pass header.

Note:

- Panics through `d3d11_compute_pass_get_impl` when invalid.
*/
@(require_results)
d3d11_compute_pass_get_internal_impl :: proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^_Compute_Pass_Impl {
    // The shared pass header is embedded in the D3D11 implementation.
    return &d3d11_compute_pass_get_impl(compute_pass, loc).base
}
