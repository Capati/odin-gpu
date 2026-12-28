#+build !js
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan compute-pass implementation.

Owns the recording-time compute pass state, dispatch/indirect recording,
pipeline and bind-group flushes, query/timestamp tracking and the isolated pass
command buffer that is submitted with a precede-transitions buffer.
*/

/*
Handle-table identifier for a Vulkan compute pass implementation.
*/
VK_Compute_Pass_Handle :: distinct hm.Handle64

/*
Maximum number of distinct query slots one compute pass may track.
*/
VK_COMPUTE_PASS_MAX_QUERY_USES :: 16

/*
Vulkan compute-pass implementation state.

Caches the open encoder/command buffer, the active pipeline and layout, bound
bind groups, query/timestamp slots and debug group depth while the pass is open.
*/
VK_Compute_Pass_Impl :: struct {
    using base: _Compute_Pass_Impl,

    // Recording-time caches; valid only while this pass is open.
    cached_encoder: ^VK_Command_Encoder_Impl,
    cached_cmdbuf:  ^VK_Command_Buffer_Impl,

    // Active pipeline and its layout. The pass keeps one reference on the
    // pipeline while it is open so a reflected layout or explicit-layout
    // borrow stays alive even when the caller releases the pipeline.
    layout:             Pipeline_Layout,
    // Sticky bind-group assignments indexed by pipeline set index.
    bind_group_slots:   [MAX_BIND_GROUPS]VK_Bind_Group_Slot,
    // Revalidate bound groups only when the pipeline or a slot changed.
    bind_groups_dirty:  bool,
    // Pass timestamp write indices and their query-set handle.
    timestamp_writes:   Render_Pass_Timestamp_Writes,
    // Pipeline-statistics query currently open, if any.
    active_query_set:   Query_Set,
    // Slot of the active pipeline-statistics query.
    active_query_index: u32,
    // Distinct query slots used by this pass, reset before it starts.
    used_queries:       [VK_COMPUTE_PASS_MAX_QUERY_USES]Query_Set_Write,
    // Number of valid entries in `used_queries`.
    used_query_count:   u32,
    // Whether the pass is open and recording commands.
    is_computing:       bool,
    // Compute pipeline currently bound and retained by the pass.
    active_pipeline:    Compute_Pipeline,
    // Nested debug group depth used to validate balanced pop calls.
    debug_group_depth:  u32,
    // A tombstone for a refused `begin_compute_pass`; see the render pass.
    is_invalid:         bool,
    // Handle-table key for this pass implementation.
    handle:             VK_Compute_Pass_Handle,
}

/*
Drops the pass's pipeline reference and cached layout. Safe when no
pipeline was ever bound.

Inputs:

- `impl`: Compute pass implementation to clear.
*/
@(private = "file")
vk_compute_pass_clear_pipeline :: proc(
    impl: ^VK_Compute_Pass_Impl,
    loc := #caller_location,
) {
    // Clearing layout is enough when no pipeline was ever bound.
    if impl.active_pipeline == {} {
        impl.layout = {}
        return
    }
    // Release the pass's retained pipeline reference, then clear both handles.
    pipeline := impl.active_pipeline
    impl.active_pipeline = {}
    impl.layout = {}
    vk_compute_pipeline_release(pipeline, loc)
}

/*
Record a query slot this pass used, so its reset is encoded before the pass.

Inputs:

- `impl`: Compute pass accumulating query uses.
- `query_set`: Query set the slot belongs to; `{}` is ignored.
- `query_index`: Slot index within the query set.

Note:

- Each distinct slot is recorded once; exceeding the fixed table aborts.
*/
vk_compute_pass_track_query_use :: proc(
    impl: ^VK_Compute_Pass_Impl,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    // No query set means there is no slot to reset.
    if query_set == {} {
        return
    }
    // Deduplicate repeated uses of the same query set and slot.
    for i in 0 ..< impl.used_query_count {
        use := impl.used_queries[i]
        if use.query_set == query_set && use.index == query_index {
            return
        }
    }
    ensure(
        impl.used_query_count < VK_COMPUTE_PASS_MAX_QUERY_USES,
        "too many query uses in one compute pass",
        loc,
    )
    // Append the new slot and advance the used count.
    impl.used_queries[impl.used_query_count] = Query_Set_Write {
        query_set = query_set,
        index     = query_index,
    }
    impl.used_query_count += 1
}

/*
Merge the groups bound for this dispatch into a fresh usage scope.

Compute passes scope per dispatch, so state setters contribute nothing on their
own.

Inputs:

- `impl`: Compute pass whose bound groups are merged.
- `encoder_impl`: Command encoder that owns the current command buffer.
- `pipeline_layout`: Active pipeline layout, or `{}` when none is bound.
- `indirect_buffer`: Optional indirect-argument buffer to include.
- `indirect_offset`: Byte offset of the indirect arguments.
- `indirect_bytes`: Size of the indirect arguments in bytes.

Returns:

- `true` when the merged usage scope is valid and folded into the tracker.
*/
vk_compute_pass_merge_usage :: proc(
    impl: ^VK_Compute_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    pipeline_layout: Pipeline_Layout,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    indirect_bytes: u64,
    loc := #caller_location,
) -> bool {
    scope := &encoder_impl.cmdbuf.pass_scope
    usage_scope_clear(scope)
    // Determine how many sets the active pipeline layout declares.
    declared: u32
    if pipeline_layout != {} {
        declared = vk_pipeline_layout_get_impl(pipeline_layout, loc).bind_group_layout_count
    }
    // Merge each assigned bind group that belongs to the active layout.
    for &slot, index in impl.bind_group_slots {
        if !slot.assigned || u32(index) >= declared {
            continue
        }
        group_impl := slot.group_impl
        if group_impl == nil {
            group_impl = vk_bind_group_get_impl(slot.group, loc)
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
        // Record the group's init actions once per binding, before first dispatch.
        if !slot.init_actions_recorded {
            for action in group_impl.buffer_init_actions {
                tracker_record_buffer_init(
                    &encoder_impl.cmdbuf.tracker,
                    action.buffer,
                    action.range,
                    action.kind,
                )
            }
            for action in group_impl.texture_init_actions {
                vk_command_buffer_record_texture_init(
                    encoder_impl.cmdbuf,
                    action.texture,
                    action.range,
                    action.kind,
                    action.aspect,
                    loc,
                )
            }
            slot.init_actions_recorded = true
        }
    }
    if indirect_buffer != {} {
        buffer_impl := vk_buffer_get_impl(indirect_buffer, loc)
        conflict: Usage_Conflict
        if !usage_scope_add_buffer(
            scope,
            buffer_impl.tracker_index,
            indirect_buffer,
            {.Indirect},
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
    vk_command_buffer_fold_usage_scope(encoder_impl.cmdbuf, scope, loc)
    if indirect_buffer != {} && indirect_bytes > 0 {
        vk_tracker_record_buffer_needs(
            &encoder_impl.cmdbuf.tracker,
            indirect_buffer,
            indirect_offset,
            indirect_offset + indirect_bytes,
        )
    }
    return true
}

/*
Records a direct compute dispatch in the open compute pass.

Validates that the pass is open, a compute pipeline is bound, dirty bind groups
match the pipeline layout and the workgroup counts fit device limits, then
folds the dispatch's usage scope and flushes barriers/bind groups before
issuing `CmdDispatch`.

Inputs:

- `compute_pass`: Public compute pass handle being recorded.
- `workgroup_count_x`: Workgroup count in X.
- `workgroup_count_y`: Workgroup count in Y.
- `workgroup_count_z`: Workgroup count in Z.

Note:

- A dispatch with any zero dimension is a valid no-op and is not recorded.
*/
vk_compute_pass_dispatch_workgroups :: proc(
    compute_pass: Compute_Pass,
    workgroup_count_x: u32,
    workgroup_count_y: u32,
    workgroup_count_z: u32,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    // The pass must still be open.
    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // A compute pipeline must be active before dispatching.
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "dispatch requires a compute pipeline", loc)
        return
    }
    pipeline_impl := vk_compute_pipeline_get_impl(impl.active_pipeline, loc)
    pipeline_layout_impl :=
        pipeline_impl.layout != {} ? vk_pipeline_layout_get_impl(pipeline_impl.layout, loc) : nil
    // Re-validate bound groups only after a pipeline or slot change.
    if impl.bind_groups_dirty {
        if !vk_pipeline_bind_groups_validate(
            impl.device,
            pipeline_impl.layout,
            pipeline_layout_impl,
            impl.bind_group_slots[:],
            loc,
        ) {
            return
        }
        impl.bind_groups_dirty = false
    }
    limits := _device_get_internal_impl(impl.device, loc).limits
    max_workgroups := limits.max_compute_workgroups_per_dimension
    // Each dispatch dimension must fit the device's per-dimension limit.
    if workgroup_count_x > max_workgroups ||
       workgroup_count_y > max_workgroups ||
       workgroup_count_z > max_workgroups {
        gpu_report_validation_error(
            impl.device,
            "dispatch workgroup count exceeds the per-dimension limit",
            loc,
        )
        return
    }
    // Merge bind-group usage for this dispatch into a fresh scope.
    if !vk_compute_pass_merge_usage(impl, encoder_impl, pipeline_impl.layout, {}, 0, 0, loc) {
        return
    }
    // Compute usage scopes are per dispatch, unlike render passes. Flush the
    // transitions this dispatch's bindings introduced before recording it so a
    // conflicting use by an earlier dispatch is ordered in between.
    vk_flush_pending_transitions(device_impl, encoder_impl.cmdbuf, loc)
    vk_flush_bind_groups(
        device_impl,
        encoder_impl.cmdbuf,
        &impl.bind_group_slots,
        impl.layout,
        impl.layout != {} ? vk_pipeline_layout_get_impl(impl.layout, loc) : nil,
        .COMPUTE,
        loc,
    )

    // A zero-sized dispatch is a valid no-op, but some drivers stall or lose
    // the device when the command reaches them.
    if workgroup_count_x == 0 || workgroup_count_y == 0 || workgroup_count_z == 0 {
        return
    }
    device_impl.fp.CmdDispatch(
        encoder_impl.cmdbuf.current_cmdbuf,
        workgroup_count_x,
        workgroup_count_y,
        workgroup_count_z,
    )
}

/*
Records an indirect compute dispatch driven by a command buffer range.

Inputs:

- `compute_pass`: Public compute pass handle being recorded.
- `indirect_buffer`: Buffer holding a `DispatchIndirectCommand`.
- `indirect_offset`: Byte offset of the command within the buffer.

Note:

- The indirect buffer must carry usage allowing indirect execution and the
  command range must stay inside the buffer.
*/
vk_compute_pass_dispatch_workgroups_indirect :: proc(
    compute_pass: Compute_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    // The pass must still be open.
    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // A compute pipeline must be active before dispatching.
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "dispatch requires a compute pipeline", loc)
        return
    }
    pipeline_impl := vk_compute_pipeline_get_impl(impl.active_pipeline, loc)
    pipeline_layout_impl :=
        pipeline_impl.layout != {} ? vk_pipeline_layout_get_impl(pipeline_impl.layout, loc) : nil
    // Re-validate bound groups only after a pipeline or slot change.
    if impl.bind_groups_dirty {
        if !vk_pipeline_bind_groups_validate(
            impl.device,
            pipeline_impl.layout,
            pipeline_layout_impl,
            impl.bind_group_slots[:],
            loc,
        ) {
            return
        }
        impl.bind_groups_dirty = false
    }
    // Validate the indirect command range against the bound buffer.
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        indirect_buffer,
        indirect_offset,
        size_of(vk.DispatchIndirectCommand),
        loc,
    ) {
        return
    }
    if _device_validation_indirect_call_enabled(impl.device) {
        buffer_impl := vk_buffer_get_impl(indirect_buffer, loc)
        args_bytes, known := vk_buffer_indirect_shadow_read(
            buffer_impl,
            indirect_offset,
            size_of(vk.DispatchIndirectCommand),
        )
        if known {
            args: [3]u32
            if !_indirect_decode_args(args_bytes, args[:]) {
                return
            }
            limits := _device_get_internal_impl(impl.device, loc).limits
            if !_indirect_dispatch_args_valid(
                args[:],
                limits.max_compute_workgroups_per_dimension,
            ) {
                return
            }
        }
    }
    // Fold bind-group and dispatch usage, then flush before recording.
    if !vk_compute_pass_merge_usage(
        impl,
        encoder_impl,
        pipeline_impl.layout,
        indirect_buffer,
        indirect_offset,
        size_of(vk.DispatchIndirectCommand),
        loc,
    ) {
        return
    }
    vk_flush_pending_transitions(device_impl, encoder_impl.cmdbuf, loc)
    vk_flush_bind_groups(
        device_impl,
        encoder_impl.cmdbuf,
        &impl.bind_group_slots,
        impl.layout,
        impl.layout != {} ? vk_pipeline_layout_get_impl(impl.layout, loc) : nil,
        .COMPUTE,
        loc,
    )

    // Issue the native indirect dispatch.
    buffer_impl := vk_buffer_get_impl(indirect_buffer, loc)
    device_impl.fp.CmdDispatchIndirect(
        encoder_impl.cmdbuf.current_cmdbuf,
        buffer_impl.vk_buffer,
        vk.DeviceSize(indirect_offset),
    )
}

/*
Ends an open or invalid compute pass and submits its isolated command buffer.

Closes any active query, writes the end timestamp, folds pending usage and
transitions, then records a preceding transit buffer containing query resets,
barriers and the beginning timestamp before the pass buffer.

Inputs:

- `compute_pass`: Public compute pass to finish; `{}` is ignored.

Note:

- An invalid pass marks its encoder invalid and only clears pass state.
- Ending a pass that is not open reports an error and clears the binding.
*/
vk_compute_pass_end :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    if compute_pass == {} {
        return
    }
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if impl.is_invalid {
        gpu_report_validation_error(impl.device, "ending an invalid compute pass", loc)
        encoder_impl.invalid = true
        impl.is_computing = false
        encoder_impl.is_computing = false
        vk_compute_pass_clear_pipeline(impl, loc)
        return
    }

    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        vk_compute_pass_clear_pipeline(impl, loc)
        return
    }

    cmdbuf := encoder_impl.cmdbuf

    // Close a query the pass left open.
    if impl.active_query_set != {} {
        vk_record_end_query(
            device_impl,
            cmdbuf,
            impl.active_query_set,
            impl.active_query_index,
            loc,
        )
        impl.active_query_set = {}
    }

    // The descriptor's end timestamp lands after every dispatch it contains.
    if impl.timestamp_writes.query_set != {} {
        vk_record_write_timestamp(
            device_impl,
            cmdbuf,
            impl.timestamp_writes.query_set,
            impl.timestamp_writes.end_of_pass_write_index,
            loc = loc,
        )
    }

    vk_command_buffer_fold_usage_scope(cmdbuf, &cmdbuf.pass_scope, loc)

    clear(&cmdbuf.pass_buffer_transitions)
    append(&cmdbuf.pass_buffer_transitions, ..cmdbuf.tracker.buffers.temp[:])
    buffer_tracker_clear_pending(&cmdbuf.tracker.buffers)

    clear(&cmdbuf.pass_texture_transitions)
    append(&cmdbuf.pass_texture_transitions, ..cmdbuf.tracker.textures.temp[:])
    texture_tracker_clear_pending(&cmdbuf.tracker.textures)

    // Close the pass buffer; the transit buffer is submitted immediately before
    // it and carries everything that must happen before the first dispatch.
    ensure(cmdbuf.isolated_cmdbuf != {}, "compute pass buffer not isolated", loc)
    vk_check(device_impl.fp.EndCommandBuffer(cmdbuf.isolated_cmdbuf), loc = loc)
    cmdbuf.current_cmdbuf = {}

    transit := vk_command_buffer_allocate_recording(device_impl, cmdbuf, loc)
    cmdbuf.current_cmdbuf = transit

    vk_encode_query_resets(device_impl, transit, impl.used_queries[:impl.used_query_count], loc)
    vk_encode_barriers(
        device_impl,
        cmdbuf,
        cmdbuf.pass_texture_transitions[:],
        cmdbuf.pass_buffer_transitions[:],
        loc,
    )
    if impl.timestamp_writes.query_set != {} {
        vk_record_write_timestamp(
            device_impl,
            cmdbuf,
            impl.timestamp_writes.query_set,
            impl.timestamp_writes.beginning_of_pass_write_index,
            {.TOP_OF_PIPE},
            loc,
        )
    }

    vk_check(device_impl.fp.EndCommandBuffer(transit), loc = loc)
    append(&cmdbuf.command_buffers, transit)
    append(&cmdbuf.command_buffers, cmdbuf.isolated_cmdbuf)
    cmdbuf.isolated_cmdbuf = {}

    cmdbuf.current_cmdbuf = vk_command_buffer_allocate_recording(device_impl, cmdbuf, loc)

    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the pass ended",
            loc,
        )
        impl.debug_group_depth = 0
        encoder_impl.invalid = true
    }

    impl.is_computing = false
    encoder_impl.is_computing = false
    vk_compute_pass_clear_pipeline(impl, loc)
}

/*
Debug markers and groups are accepted but not emitted; see the command encoder.

Inputs:

- `compute_pass`: Public compute pass handle.
- `marker_label`: Label of the marker being recorded.

Note:

- Reports an error when the pass has already ended.
*/
vk_compute_pass_insert_debug_marker :: proc(
    compute_pass: Compute_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    // Only an open pass can accept debug annotations.
    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
    }
}

/*
Pops one debug group from the compute pass's validation stack.

Inputs:

- `compute_pass`: Public compute pass handle.

Note:

- Underflowing the stack marks the pass invalid and ages out at end.
*/
vk_compute_pass_pop_debug_group :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.is_invalid = true
        return
    }
    impl.debug_group_depth -= 1
}

/*
Pushes one debug group onto the compute pass's validation stack.

Inputs:

- `compute_pass`: Public compute pass handle.
- `group_label`: Label of the debug group being pushed.
*/
vk_compute_pass_push_debug_group :: proc(
    compute_pass: Compute_Pass,
    group_label: string,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    impl.debug_group_depth += 1
}

/*
Assigns a bind group and dynamic offsets to a compute pass slot.

Inputs:

- `compute_pass`: Public compute pass handle.
- `group_index`: Pipeline set index being assigned.
- `group`: Bind group handle, or `{}` to clear the slot.
- `dynamic_offsets`: Offset list supplied for the group.

Note:

- The group stays unbound on Vulkan until the next dispatch flushes slots.
- Dynamic offsets are copied into the command-buffer arena.
*/
vk_compute_pass_set_bind_group :: proc(
    compute_pass: Compute_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    encoder_impl := impl.cached_encoder

    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    device_impl := vk_device_get_impl(impl.device, loc)
    bind_group_impl, offsets_ok := vk_bind_group_offsets_validate(
        impl.device,
        device_impl,
        group,
        group_index,
        dynamic_offsets,
        loc,
    )
    if !offsets_ok {
        return
    }

    if group == {} {
        impl.bind_group_slots[group_index] = {}
        impl.bind_groups_dirty = true
        return
    }

    // Rebinding the same group (once per dispatch) must not take a second
    // reference: the tracker holds it once, so it releases it once.
    if _, inserted := stateless_tracker_insert_single(
        &encoder_impl.cmdbuf.tracker.bind_groups,
        group,
    ); inserted {
        vk_bind_group_add_ref(group, loc)
    }

    slot := &impl.bind_group_slots[group_index]
    slot.group = group
    // The caller owns `dynamic_offsets` only for this call; keep a copy in the
    // command buffer's arena so the deferred bind flush reads live values.
    slot.dynamic_offsets = nil
    if len(dynamic_offsets) > 0 {
        offsets := make(
            []u32,
            len(dynamic_offsets),
            vk_command_buffer_arena_allocator(encoder_impl.command_buffer, loc),
        )
        copy(offsets, dynamic_offsets)
        slot.dynamic_offsets = offsets
    }
    slot.assigned = true
    slot.bound_layout = {}
    // See `VK_Bind_Group_Slot.descriptor_set`: the flush reads this instead of
    // probing the handle map per dispatch.
    slot.descriptor_set = bind_group_impl.descriptor_set.raw
    slot.group_impl = bind_group_impl
    slot.validated_layout = {}
    slot.init_actions_recorded = false
    impl.bind_groups_dirty = true
}

/*
Pushes immediate (push-constant) data for the active compute pipeline.

Inputs:

- `compute_pass`: Public compute pass handle.
- `offset`: Byte offset within the pipeline layout's immediate range.
- `data`: Pointer to the immediate bytes.
- `size`: Number of bytes to push.

Note:

- Offset and size must be 4-byte aligned and fit the active layout's
  immediate size; a zero size is a no-op.
*/
vk_compute_pass_set_immediates :: proc(
    compute_pass: Compute_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    // Immediate data requires an open pass, active pipeline and layout.
    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no compute pipeline is set", loc)
        return
    }
    if impl.layout == {} {
        gpu_report_validation_error(
            impl.device,
            "compute pipeline has no pipeline layout",
            loc,
        )
        return
    }
    layout_impl := vk_pipeline_layout_get_impl(impl.layout, loc)
    // Vulkan push constants require alignment and range within the layout.
    if offset % IMMEDIATE_DATA_ALIGNMENT != 0 || size % IMMEDIATE_DATA_ALIGNMENT != 0 {
        gpu_report_validation_error(impl.device, "immediate data must be 4-byte aligned", loc)
        return
    }
    if u64(offset) + u64(size) > u64(layout_impl.immediate_size) {
        gpu_report_validation_error(
            impl.device,
            "immediate data exceeds the pipeline layout size",
            loc,
        )
        return
    }
    if size == 0 {
        return
    }
    if data == nil {
        gpu_report_validation_error(impl.device, "immediate data is null", loc)
        return
    }

    device_impl.fp.CmdPushConstants(
        encoder_impl.cmdbuf.current_cmdbuf,
        layout_impl.raw,
        vk.ShaderStageFlags_ALL,
        offset,
        u32(size),
        data,
    )
}

/*
Returns the debug label of a compute pass.

Inputs:

- `compute_pass`: Public compute pass handle.

Returns:

- The pass's debug label, or an empty string when unlabeled.
*/
vk_compute_pass_get_label :: proc(compute_pass: Compute_Pass, loc := #caller_location) -> string {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    return vk_label_get(&device_impl.labels, .Compute_Pass, pack_handle(impl.handle))
}

/*
Sets the debug label of a compute pass.

Inputs:

- `compute_pass`: Public compute pass handle.
- `label`: New debug label.
*/
vk_compute_pass_set_label :: proc(
    compute_pass: Compute_Pass,
    label: string,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // A pass only produces commands; it has no Vulkan object to name.
    vk_label_set(&device_impl.labels, .Compute_Pass, pack_handle(impl.handle), label)
}

/*
Binds a compute pipeline and retains its layout for the open pass.

Inputs:

- `compute_pass`: Public compute pass handle.
- `pipeline`: Live compute pipeline handle; must belong to the same device.

Note:

- Swapping pipelines releases the previous pipeline reference.
- The pass keeps one reference while open so its layout stays alive.
*/
vk_compute_pass_set_pipeline :: proc(
    compute_pass: Compute_Pass,
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }

    // Resolve the pipeline from its owning device's handle table.
    pipeline_impl: ^VK_Compute_Pipeline_Impl
    if pipeline != {} {
        pipeline_device := vk_device_get_impl(pipeline.device, loc)
        pipeline_impl = dhm_get_if_valid(
            &pipeline_device.compute_pipelines,
            unpack_handle(VK_Compute_Pipeline_Handle, pipeline.handle),
        )
    }
    if pipeline_impl == nil {
        gpu_report_validation_error(
            impl.device,
            "set pipeline is not a live compute pipeline",
            loc,
        )
        return
    }
    if pipeline_impl.device != impl.device {
        gpu_report_validation_error(impl.device, "set pipeline belongs to another device", loc)
        return
    }
    device_impl.fp.CmdBindPipeline(
        encoder_impl.cmdbuf.current_cmdbuf,
        .COMPUTE,
        pipeline_impl.vk_pipeline,
    )
    // The pass keeps the pipeline alive so its layout survives temporary
    // caller releases while commands are still being recorded.
    if impl.active_pipeline != pipeline {
        vk_compute_pipeline_add_ref(pipeline, loc)
        if impl.active_pipeline != {} {
            vk_compute_pipeline_release(impl.active_pipeline, loc)
        }
        impl.active_pipeline = pipeline
    }
    impl.layout = pipeline_impl.layout
    impl.bind_groups_dirty = true
}

/*
Writes a timestamp into a query slot inside the compute pass.

Inputs:

- `compute_pass`: Public compute pass handle.
- `query_set`: Timestamp query set owning the slot.
- `query_index`: Slot index within the query set.

Note:

- Requires the `Timestamp_Query_Inside_Passes` device feature.
- The slot is tracked so its reset can run before the pass starts.
*/
vk_compute_pass_write_timestamp :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }
    // Timestamps inside passes are feature-gated.
    if !device_has_feature(impl.device, .Timestamp_Query_Inside_Passes) {
        gpu_report_validation_error(
            impl.device,
            "timestamp writes inside passes require the [Timestamp_Query_Inside_Passes] feature",
            loc,
        )
        return
    }
    if !vk_timestamp_write_validate(impl.device, device_impl, query_set, query_index, loc) {
        return
    }

    vk_record_write_timestamp(device_impl, encoder_impl.cmdbuf, query_set, query_index, loc = loc)
    vk_compute_pass_track_query_use(impl, query_set, query_index, loc)
}

/*
Begins a pipeline-statistics query inside the compute pass.

Inputs:

- `compute_pass`: Public compute pass handle.
- `query_set`: Pipeline-statistics query set.
- `query_index`: Slot index within the query set.

Note:

- Any previously open statistics query is ended first.
- The slot is tracked so its reset can run before the pass starts.
*/
vk_compute_pass_begin_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)
    cmdbuf := encoder_impl.cmdbuf

    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }

    // Validate the query set type, liveness and slot range.
    if !vk_query_set_validate_for_pass(
        device        = impl.device,
        device_impl   = device_impl,
        query_set     = query_set,
        expected_type = .Pipeline_Statistics,
        query_index   = query_index,
        loc           = loc,
    ) {
        return
    }

    // Close an earlier open query before opening this one.
    if impl.active_query_set != {} {
        vk_record_end_query(
            device_impl,
            cmdbuf,
            impl.active_query_set,
            impl.active_query_index,
            loc,
        )
    }

    vk_compute_pass_track_query_use(impl, query_set, query_index, loc)
    set_impl := vk_query_set_get_impl(query_set, loc)
    device_impl.fp.CmdBeginQuery(cmdbuf.current_cmdbuf, set_impl.vk_query_pool, query_index, {})

    impl.active_query_set = query_set
    impl.active_query_index = query_index
}

/*
Ends the currently open pipeline-statistics query, if any.

Inputs:

- `compute_pass`: Public compute pass handle.
*/
vk_compute_pass_end_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_computing {
        gpu_report_validation_error(impl.device, "compute pass has ended", loc)
        return
    }

    // Ending with no open query is a no-op.
    if impl.active_query_set != {} {
        vk_record_end_query(
            device_impl,
            encoder_impl.cmdbuf,
            impl.active_query_set,
            impl.active_query_index,
            loc,
        )
        impl.active_query_set = {}
    }
}

/*
Returns the shared compute-pass implementation header.

Inputs:

- `compute_pass`: Public compute pass handle.

Returns:

- Pointer to the embedded core `_Compute_Pass_Impl` header.
*/
@(require_results)
vk_compute_pass_get_internal_impl :: #force_inline proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^_Compute_Pass_Impl {
    return &vk_compute_pass_get_impl(compute_pass, loc).base
}

/*
Resolves a compute pass handle to its Vulkan implementation.

Inputs:

- `compute_pass`: Public compute pass handle.

Returns:

- Pointer to the Vulkan compute pass implementation.
*/
@(require_results)
vk_compute_pass_get_impl :: #force_inline proc "contextless" (
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> ^VK_Compute_Pass_Impl {
    device_impl := vk_device_get_impl(compute_pass.device, loc)
    return get_handle_impl(&device_impl.compute_passes, compute_pass.handle, loc)
}

/*
Increments a compute pass's reference count.

Inputs:

- `compute_pass`: Public compute pass handle.
*/
vk_compute_pass_add_ref :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    add_ref(impl, loc)
}

/*
Drops one reference from a compute pass and destroys it on the last one.

Inputs:

- `compute_pass`: Public compute pass handle.

Note:

- Releasing an open pass detaches its encoder so no live encoder points at a
  removed pass; the retained pipeline is released and the label removed.
*/
vk_compute_pass_release :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    impl := vk_compute_pass_get_impl(compute_pass, loc)
    if release_ref(impl, loc) {
        // Abandon an open pass safely by clearing the encoder's pass flags.
        if impl.is_computing {
            // Releasing an open pass abandons its encoder; never leave a live
            // encoder pointing at a pass that has been removed.
            encoder_impl := impl.cached_encoder
            impl.is_computing = false
            encoder_impl.is_computing = false
            encoder_impl.is_encoding = false
        }
        vk_compute_pass_clear_pipeline(impl, loc)
        vk_command_encoder_release(impl.encoder, loc)
        device_impl := vk_device_get_impl(impl.device, loc)
        vk_label_remove(&device_impl.labels, .Compute_Pass, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.compute_passes, impl.handle)
    }
}
