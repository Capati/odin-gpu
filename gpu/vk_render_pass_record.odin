#+build !js
#+vet explicit-allocators
package gpu

// Core
import "core:slice"

// Vendor
import vk "vendor:vulkan"

/*
Direct render pass recording: every call issues its Vulkan command immediately
into the isolated pass buffer. The transit buffer (query resets, pre-pass
barriers, beginning timestamp) is assembled at end and submitted immediately
before the pass.
*/

/*
Binds any dirty bind group slots against the pass's active pipeline layout.
The flush waits until a draw needs the bindings so consecutive
`set_bind_group` calls collapse into a single `vkCmdBindDescriptorSets` call.
*/
vk_render_pass_flush_bind_groups :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(impl.device, loc)
    vk_flush_bind_groups(
        device_impl = device_impl,
        cmdbuf      = encoder_impl.cmdbuf,
        slots       = &impl.bind_group_slots,
        layout      = impl.active_layout,
        layout_impl = impl.active_layout_impl,
        bind_point  = .GRAPHICS,
        loc         = loc,
    )
}

/*
Emits the vertex bindings queued since the last draw, grouped into contiguous
slot runs so N `set_vertex_buffer` calls become one driver call when the slots
are adjacent (the common case).
*/
vk_render_pass_flush_vertex_buffers :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    loc := #caller_location,
) {
    mask := impl.vertex_dirty_mask
    if mask == 0 {
        return
    }

    device_impl := vk_device_get_impl(impl.device)

    buffers: [MAX_VERTEX_BUFFERS]vk.Buffer
    offsets: [MAX_VERTEX_BUFFERS]vk.DeviceSize

    slot: u32
    // Walk dirty slots in order; each contiguous run becomes one driver call.
    for slot < MAX_VERTEX_BUFFERS {
        if (mask & (u32(1) << slot)) == 0 {
            slot += 1
            continue
        }

        first := slot
        count: u32
        // Collect the run's handles, offsets and starting slot.
        for slot < MAX_VERTEX_BUFFERS && (mask & (u32(1) << slot)) != 0 {
            buffers[count] = impl.vertex_buffers[slot]
            offsets[count] = vk.DeviceSize(impl.vertex_offsets[slot])
            count += 1
            slot += 1
        }

        device_impl.fp.CmdBindVertexBuffers(
            encoder_impl.cmdbuf.current_cmdbuf,
            first,
            count,
            raw_data(buffers[:count]),
            raw_data(offsets[:count]),
        )
    }

    impl.vertex_dirty_mask = 0
}

/*
Flushes deferred pipeline state before a draw consumes it: bind groups first,
then the dirty vertex-buffer runs.
*/
vk_render_pass_flush_state :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    loc := #caller_location,
) {
    vk_render_pass_flush_bind_groups(impl, encoder_impl, loc)
    vk_render_pass_flush_vertex_buffers(impl, encoder_impl, loc)
}

/*
Checks that `query_index` of `query_set` has not been used yet in this pass and
that the fixed reset list still has room. Reports the validation error itself
so every query recorder enforces the same rules.

The pass keeps at most `VK_RENDER_PASS_MAX_QUERY_USES` distinct slots so its
transit buffer can reset them all; exceeding that cap is reported instead of
overflowing the list.
*/
@(private = "file")
@(require_results)
vk_render_pass_query_slot_available :: proc(
    impl: ^VK_Render_Pass_Impl,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) -> bool {
    // Empty or undefined slots need no tracking or reset.
    if query_set == {} || query_index == QUERY_SET_INDEX_UNDEFINED {
        return true
    }
    entry := Query_Set_Write {
        query_set = query_set,
        index     = query_index,
    }
    if slice.contains(impl.used_queries[:impl.used_query_count], entry) {
        gpu_report_validation_error(
            impl.device,
            "a query slot can only be used once per render pass",
            loc,
        )
        return false
    }
    // The transit reset list has a fixed cap; report overflow up front.
    if impl.used_query_count >= VK_RENDER_PASS_MAX_QUERY_USES {
        gpu_report_validation_error(
            impl.device,
            "too many query uses in one render pass",
            loc,
        )
        return false
    }
    return true
}

/*
Writes a timestamp inside an open pass. The write needs the
`Timestamp_Query_Inside_Passes` feature and a valid timestamp slot that has not
already been claimed by another timestamp or the pass descriptor. The slot is
reset in the pass's transit buffer, because `vkCmdResetQueryPool` is illegal
inside a render pass.
*/
vk_render_pass_write_timestamp :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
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
    if !vk_timestamp_write_validate(impl.device, device_impl, query_set, query_index, loc) {
        return
    }

    // A slot can only be written once per render pass, including a slot the
    // pass descriptor already claims for its beginning or ending timestamp.
    writes := impl.timestamp_writes
    claims_pass_timestamp :=
        writes.query_set == query_set &&
        (writes.beginning_of_pass_write_index == query_index ||
            writes.end_of_pass_write_index == query_index)
    if claims_pass_timestamp {
        gpu_report_validation_error(
            impl.device,
            "a query slot can only be used once per render pass",
            loc,
        )
        return
    }
    if !vk_render_pass_query_slot_available(impl, query_set, query_index, loc) {
        return
    }

    // `vkCmdResetQueryPool` is illegal inside a render pass, so the pass's
    // transit buffer resets this slot before the pass begins. Only record the
    // timestamp here.
    vk_record_write_timestamp_only(
        device_impl,
        encoder_impl.cmdbuf,
        query_set,
        query_index,
        loc = loc,
    )
    vk_render_pass_track_query_use(impl, query_set, query_index, loc)
}

/*
Starts an occlusion query at `query_index` using the pass's configured
`occlusion_query_set`. The set must be live and on this device, the slot must
be inside the set and unused in this pass, and no other query may be active.
The pass supports only one active query at a time, shared with pipeline
statistics queries.

WebGPU's render pass encoder has a single `occlusionQueryActive` flag, and the
CTS nested-begin tests reject a second active query even on a different slot;
sharing the active-query slot with pipeline statistics follows the same rule.
*/
vk_render_pass_begin_occlusion_query :: proc(
    render_pass: Render_Pass,
    query_index: u32,
    loc := #caller_location,
) {
    if render_pass == {} {
        return
    }
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    if impl.occlusion_query_set == {} {
        gpu_report_validation_error(impl.device, "render pass has no occlusion query set", loc)
        return
    }
    // Check the handle's device field before probing this device's table: the
    // handle-map key is not device-qualified, so a foreign handle might alias a
    // live local slot.
    if impl.occlusion_query_set.device != impl.device {
        gpu_report_validation_error(
            impl.device,
            "occlusion query set belongs to another device",
            loc,
        )
        return
    }

    // Probe once and reject a stale handle or a set from another device before
    // reading the pool or type.
    set_impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(VK_Query_Set_Handle, impl.occlusion_query_set.handle),
    )
    if set_impl == nil {
        gpu_report_validation_error(impl.device, "occlusion query set is not a live set", loc)
        return
    }

    valid := gpu_validate(
        impl.device,
        set_impl.device == impl.device,
        "occlusion query set belongs to another device",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        set_impl.type == .Occlusion,
        "occlusion queries require an OCCLUSION query set",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        query_index < set_impl.count,
        "occlusion query index is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        impl.active_query_set == {},
        "cannot begin an occlusion query inside another",
        loc,
    )
    if !valid {
        return
    }
    if !vk_render_pass_query_slot_available(impl, impl.occlusion_query_set, query_index, loc) {
        return
    }

    device_impl.fp.CmdBeginQuery(
        encoder_impl.cmdbuf.current_cmdbuf,
        set_impl.vk_query_pool,
        query_index,
        {},
    )

    impl.active_query_set = impl.occlusion_query_set
    impl.active_query_index = query_index
    vk_render_pass_track_query_use(impl, impl.occlusion_query_set, query_index, loc)
}

/*
Ends the open occlusion query and records its slot as written. Reports an error
when no query is open or the active query is not an occlusion query.
*/
vk_render_pass_end_occlusion_query :: proc(render_pass: Render_Pass, loc := #caller_location) {
    if render_pass == {} {
        return
    }
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    if impl.active_query_set == {} {
        gpu_report_validation_error(impl.device, "no occlusion query is open", loc)
        return
    }
    // Resolve the active set safely; clear stale state if it no longer exists.
    active_set := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(VK_Query_Set_Handle, impl.active_query_set.handle),
    )
    if active_set == nil {
        gpu_report_validation_error(impl.device, "occlusion query set is not a live set", loc)
        impl.active_query_set = {}
        impl.active_query_index = 0
        return
    }
    if active_set.type != .Occlusion {
        gpu_report_validation_error(impl.device, "no occlusion query is open", loc)
        return
    }

    vk_record_end_query(
        device_impl,
        encoder_impl.cmdbuf,
        impl.active_query_set,
        impl.active_query_index,
        loc,
    )
    impl.active_query_set = {}
    impl.active_query_index = 0
}

/*
Starts a pipeline statistics query at `query_index` of `query_set`. The set
must be a live pipeline-statistics set on this device with an in-range unused
slot, and no other query may be active. Pipeline-statistics queries share the
pass's single active-query slot with occlusion queries, matching WebGPU's
single-active occlusion query rule.
*/
vk_render_pass_begin_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    // Validate the set, slot and exclusivity before changing query state.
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

    if impl.active_query_set != {} {
        gpu_report_validation_error(
            impl.device,
            "cannot begin a pipeline statistics query inside another query",
            loc,
        )
        return
    }
    if !vk_render_pass_query_slot_available(impl, query_set, query_index, loc) {
        return
    }

    set_impl := vk_query_set_get_impl(query_set, loc)
    // Record the begin, then track the slot for the pass-end reset.
    device_impl.fp.CmdBeginQuery(
        encoder_impl.cmdbuf.current_cmdbuf,
        set_impl.vk_query_pool,
        query_index,
        {},
    )

    impl.active_query_set = query_set
    impl.active_query_index = query_index
    vk_render_pass_track_query_use(impl, query_set, query_index, loc)
}

/*
Ends the open pipeline statistics query and records its slot as written.
Reports an error when no query is open or the active query is not a pipeline
statistics query.
*/
vk_render_pass_end_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    if impl.active_query_set == {} {
        gpu_report_validation_error(impl.device, "no pipeline statistics query is open", loc)
        return
    }
    // Resolve the active set safely; clear stale state if it no longer exists.
    active_set := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(VK_Query_Set_Handle, impl.active_query_set.handle),
    )
    if active_set == nil {
        gpu_report_validation_error(
            impl.device,
            "pipeline statistics query set is not a live set",
            loc,
        )
        impl.active_query_set = {}
        impl.active_query_index = 0
        return
    }
    if active_set.type != .Pipeline_Statistics {
        gpu_report_validation_error(impl.device, "no pipeline statistics query is open", loc)
        return
    }
    vk_record_end_query(
        device_impl,
        encoder_impl.cmdbuf,
        impl.active_query_set,
        impl.active_query_index,
        loc,
    )
    impl.active_query_set = {}
    impl.active_query_index = 0
}

/*
Validates a vertex-buffer binding: slot budget, live buffer on this device,
`Vertex` usage, 4-byte offset alignment, and a range inside the buffer. Returns
the effective bound size, where `WHOLE_SIZE` means the rest of the buffer.
*/
vk_vertex_binding_validate :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    slot: u32,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> (
    effective_size: u64,
    ok: bool,
) {
    if buffer == {} {
        gpu_report_validation_error(device, "vertex buffer is not a live buffer", loc)
        return 0, false
    }
    if buffer.device != device {
        gpu_report_validation_error(device, "vertex buffer belongs to another device", loc)
        return 0, false
    }
    if !_render_pass_vertex_slot_validate(device, slot, loc) {
        return 0, false
    }
    buffer_impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(VK_Buffer_Handle, buffer.handle),
    )
    if buffer_impl == nil {
        gpu_report_validation_error(device, "vertex buffer is not a live buffer", loc)
        return 0, false
    }
    if buffer_impl.destroyed {
        gpu_report_validation_error(device, "vertex buffer has been destroyed", loc)
        return 0, false
    }
    if buffer_impl.device != device {
        gpu_report_validation_error(device, "vertex buffer belongs to another device", loc)
        return 0, false
    }
    return _render_pass_vertex_binding_validate(
        device,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        offset,
        size,
        loc,
    )
}

/*
Refreshes the cached combined slot-limit verdict after a mask change.
*/
@(private = "file")
vk_render_pass_refresh_slot_limit :: #force_inline proc(impl: ^VK_Render_Pass_Impl) {
    impl.slot_limit_exceeded = _render_pass_bind_groups_plus_vertex_buffers_exceeded(
        impl.device,
        _render_pass_slot_mask_space_used(impl.bind_group_assigned_mask),
        _render_pass_slot_mask_space_used(impl.vertex_bound_mask),
    )
}

/*
Checks the state every non-mesh draw shares: the pipeline's bind groups are
valid, each vertex slot it declares is bound, and indexed draws have a
compatible strip index format. Direct indexed draws also require an index
buffer; indirect indexed draws only check the format when one is bound.
Bundle replay runs these checks too because the pass can change bindings
between replays.
*/
@(private = "file")
@(require_results)
vk_render_pass_draw_state_ready :: proc(
    impl: ^VK_Render_Pass_Impl,
    pipeline_impl: ^VK_Render_Pipeline_Impl,
    indexed: bool,
    require_index: bool,
    loc := #caller_location,
) -> bool {
    if impl.bind_groups_dirty {
        // The pipeline layout decides which groups must be present; validate
        // lazily so state changes between draws cost at most one check.
        if !vk_pipeline_bind_groups_validate(
            impl.device,
            pipeline_impl.layout,
            impl.active_layout_impl,
            impl.bind_group_slots[:],
            loc,
        ) {
            return false
        }
        impl.bind_groups_dirty = false
    }
    if !_render_pass_blend_constant_validate(
        impl.device,
        &pipeline_impl.base,
        impl.blend_constant_set,
        loc,
    ) {
        return false
    }
    return _render_pass_draw_slots_validate(
        impl.device,
        &pipeline_impl.base,
        impl.vertex_slots[:],
        impl.slot_limit_exceeded,
        impl.has_index_buffer,
        impl.index_format,
        indexed,
        require_index,
        loc,
    )
}

/*
Records a non-indexed `draw`: validates the bound pipeline, bind groups, vertex
slots, and ranges, flushes deferred state, and issues `CmdDraw`. A zero vertex
or instance count is validated and flushed but emits no Vulkan command.
*/
vk_render_pass_draw :: proc(
    render_pass: Render_Pass,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    vk_render_pass_draw_impl(
        impl,
        impl.cached_encoder,
        vertex_count,
        instance_count,
        first_vertex,
        first_instance,
        loc,
    )
}

/*
Shared by the public draw call and bundle replay. The replay loop resolves the
pass impl once for the whole walk, so the draw must not re-resolve the handle
per command; everything below the entry is identical for both callers.
*/
vk_render_pass_draw_impl :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if pipeline_impl.is_mesh {
        gpu_report_validation_error(impl.device, "draw requires a non-mesh render pipeline", loc)
        return
    }
    // These checks are not skipped during bundle replay: the bundle's recorded
    // commands are static, but the pass can disturb its slots between bundles,
    // so the state a replayed draw actually runs under is only known here. The
    // CTS mismatch/equivalence tests fail when this is skipped.
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, false, false, loc) {
        return
    }
    if !_render_pass_vertex_ranges_validate(
        impl.device,
        &pipeline_impl.base,
        impl.vertex_sizes[:],
        first_vertex,
        vertex_count,
        first_instance,
        instance_count,
        true,
        loc,
    ) {
        return
    }

    vk_render_pass_flush_state(impl, encoder_impl, loc)
    // A zero-sized draw is a no-op, but some drivers still dislike the command.
    if vertex_count == 0 || instance_count == 0 {
        return
    }
    device_impl.fp.CmdDraw(
        encoder_impl.cmdbuf.current_cmdbuf,
        vertex_count,
        instance_count,
        first_vertex,
        first_instance,
    )
}

/*
Records an indexed `draw`: requires a bound index buffer and a compatible strip
index format, checks instance-rate vertex ranges and the index range, flushes
deferred state, and issues `CmdDrawIndexed`. A zero index or instance count
emits no Vulkan command after validation.
*/
vk_render_pass_draw_indexed :: proc(
    render_pass: Render_Pass,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    vk_render_pass_draw_indexed_impl(
        impl,
        impl.cached_encoder,
        index_count,
        instance_count,
        first_index,
        base_vertex,
        first_instance,
        loc,
    )
}

/*
Shared implementation for the public indexed draw and bundle replay. The
caller's state is already resolved to `impl`, so replay does not pay another
handle lookup per command.
*/
vk_render_pass_draw_indexed_impl :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if pipeline_impl.is_mesh {
        gpu_report_validation_error(
            impl.device,
            "draw_indexed requires a non-mesh render pipeline",
            loc,
        )
        return
    }
    // Not skipped during a bundle replay; see `vk_render_pass_draw`.
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, true, true, loc) {
        return
    }
    if !_render_pass_vertex_ranges_validate(
        impl.device,
        &pipeline_impl.base,
        impl.vertex_sizes[:],
        0,
        0,
        first_instance,
        instance_count,
        false,
        loc,
    ) {
        return
    }
    if !_render_pass_index_range_validate(
        impl.device,
        impl.index_format,
        impl.index_buffer_size,
        index_count,
        first_index,
        loc,
    ) {
        return
    }

    vk_render_pass_flush_state(impl, encoder_impl, loc)
    // Zero-sized draws still validate state and ranges; skip the driver call.
    if index_count == 0 || instance_count == 0 {
        return
    }
    device_impl.fp.CmdDrawIndexed(
        encoder_impl.cmdbuf.current_cmdbuf,
        index_count,
        instance_count,
        first_index,
        base_vertex,
        first_instance,
    )
}

/*
Records a single non-indexed indirect draw. The arguments are a
`vk.DrawIndirectCommand` in `indirect_buffer`; the buffer must be live, on this
device, carry `Indirect` usage, and hold the aligned argument struct. The
argument buffer read is recorded in the pass scope and tracker.
*/
vk_render_pass_draw_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    vk_render_pass_draw_indirect_impl(
        impl,
        impl.cached_encoder,
        indirect_buffer,
        indirect_offset,
        loc,
    )
}

/*
Reports whether one indirect draw argument block fits the bound pass state.
*/
@(private = "file")
vk_render_pass_indirect_args_record_valid :: proc(
    impl: ^VK_Render_Pass_Impl,
    pipeline: ^_Render_Pipeline_Impl,
    args_bytes: []u8,
    indexed: bool,
) -> bool {
    word_count := 5 if indexed else 4
    args: [5]u32
    if !_indirect_decode_args(args_bytes, args[:word_count]) {
        return false
    }
    return _indirect_draw_args_valid(
        pipeline,
        impl.vertex_sizes[:],
        impl.has_index_buffer,
        impl.index_format,
        impl.index_buffer_size,
        indexed,
        device_has_feature(impl.device, .Indirect_First_Instance),
        args[:word_count],
    )
}

/*
Shared implementation for the public indirect draw and bundle replay. The
indirect argument buffer is validated and its usage recorded before the state
flush and command.
*/
vk_render_pass_draw_indirect_impl :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if pipeline_impl.is_mesh {
        gpu_report_validation_error(
            impl.device,
            "draw_indirect requires a non-mesh render pipeline",
            loc,
        )
        return
    }
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, false, false, loc) {
        return
    }

    // Validate the pipeline and indirect range before recording buffer usage.
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        indirect_buffer,
        indirect_offset,
        size_of(vk.DrawIndirectCommand),
        loc,
    ) {
        return
    }
    buffer_impl := vk_buffer_get_impl(indirect_buffer, loc)
    if !vk_render_pass_record_indirect_use(
        impl,
        encoder_impl,
        indirect_buffer,
        buffer_impl,
        indirect_offset,
        size_of(vk.DrawIndirectCommand),
        !impl.replaying_bundle,
        loc,
    ) {
        return
    }
    args_bytes, args_known := vk_buffer_indirect_shadow_read(
        buffer_impl,
        indirect_offset,
        u64(4) * size_of(u32),
    )
    if args_known &&
       !vk_render_pass_indirect_args_record_valid(impl, &pipeline_impl.base, args_bytes, false) {
        return
    }

    // Flush deferred state only after every validation step succeeds.
    vk_render_pass_flush_state(impl, encoder_impl, loc)
    device_impl.fp.CmdDrawIndirect(
        encoder_impl.cmdbuf.current_cmdbuf,
        buffer_impl.vk_buffer,
        vk.DeviceSize(indirect_offset),
        1,
        u32(size_of(vk.DrawIndirectCommand)),
    )
}

/*
Records a single indexed indirect draw. In addition to the indirect buffer
rules, a bound index buffer must match the pipeline's strip format when the
topology is a strip. Leaving the index buffer unset is not rejected here.
*/
vk_render_pass_draw_indexed_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    vk_render_pass_draw_indexed_indirect_impl(
        impl,
        impl.cached_encoder,
        indirect_buffer,
        indirect_offset,
        loc,
    )
}

/*
Shared implementation for the public indexed indirect draw and bundle replay.
Draw state is checked before the indirect buffer so an invalid pipeline or
index binding reports its own error first.
*/
vk_render_pass_draw_indexed_indirect_impl :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if pipeline_impl.is_mesh {
        gpu_report_validation_error(
            impl.device,
            "draw_indexed_indirect requires a non-mesh render pipeline",
            loc,
        )
        return
    }
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, true, false, loc) {
        return
    }

    // Validate pipeline and index state before validating the indirect range.
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        indirect_buffer,
        indirect_offset,
        size_of(vk.DrawIndexedIndirectCommand),
        loc,
    ) {
        return
    }
    buffer_impl := vk_buffer_get_impl(indirect_buffer, loc)
    if !vk_render_pass_record_indirect_use(
        impl,
        encoder_impl,
        indirect_buffer,
        buffer_impl,
        indirect_offset,
        size_of(vk.DrawIndexedIndirectCommand),
        !impl.replaying_bundle,
        loc,
    ) {
        return
    }
    args_bytes, args_known := vk_buffer_indirect_shadow_read(
        buffer_impl,
        indirect_offset,
        u64(5) * size_of(u32),
    )
    if args_known &&
       !vk_render_pass_indirect_args_record_valid(impl, &pipeline_impl.base, args_bytes, true) {
        return
    }

    // Flush deferred state only after every validation step succeeds.
    vk_render_pass_flush_state(impl, encoder_impl, loc)
    device_impl.fp.CmdDrawIndexedIndirect(
        encoder_impl.cmdbuf.current_cmdbuf,
        buffer_impl.vk_buffer,
        vk.DeviceSize(indirect_offset),
        1,
        u32(size_of(vk.DrawIndexedIndirectCommand)),
    )
}

/*
Records a mesh-shader draw of `group_count_x` by `group_count_y` by
`group_count_z` workgroups. Requires a mesh render pipeline and the
`EXT_mesh_shader` entry point, and checks both the per-dimension and total
workgroup limits. The total uses 128-bit math so large counts cannot wrap. A
zero total flushes state but emits no command.
*/
vk_render_pass_draw_mesh_tasks :: proc(
    render_pass: Render_Pass,
    group_count_x: u32,
    group_count_y: u32,
    group_count_z: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if !pipeline_impl.is_mesh {
        gpu_report_validation_error(
            impl.device,
            "draw_mesh_tasks requires a mesh render pipeline",
            loc,
        )
        return
    }
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, false, false, loc) {
        return
    }
    limits := _device_get_internal_impl(impl.device, loc).limits
    per_dimension: u32
    total_limit: u32
    if pipeline_impl.has_task {
        per_dimension = limits.max_task_workgroups_per_dimension
        total_limit = limits.max_task_workgroup_total_count
    } else {
        per_dimension = limits.max_mesh_workgroups_per_dimension
        total_limit = limits.max_mesh_workgroup_total_count
    }
    if group_count_x > per_dimension ||
       group_count_y > per_dimension ||
       group_count_z > per_dimension {
        gpu_report_validation_error(
            impl.device,
            "draw_mesh_tasks group count exceeds the per-dimension limit",
            loc,
        )
        return
    }
    total := u128(group_count_x) * u128(group_count_y) * u128(group_count_z)
    if total > u128(total_limit) {
        gpu_report_validation_error(
            impl.device,
            "draw_mesh_tasks total group count exceeds the device limit",
            loc,
        )
        return
    }
    if device_impl.fp.CmdDrawMeshTasksEXT == nil {
        gpu_report_validation_error(impl.device, "Vulkan draw mesh tasks is unavailable", loc)
        return
    }

    vk_render_pass_flush_state(impl, encoder_impl, loc)
    // A zero total is valid but still skips the dispatch command.
    if total == 0 {
        return
    }
    device_impl.fp.CmdDrawMeshTasksEXT(
        encoder_impl.cmdbuf.current_cmdbuf,
        group_count_x,
        group_count_y,
        group_count_z,
    )
}

/*
Records one indirect mesh-shader draw. The argument is a
`vk.DrawMeshTasksIndirectCommandEXT` in `indirect_buffer`; requires a mesh
render pipeline and the indirect mesh-tasks entry point, and records the buffer
usage before issuing the command.
*/
vk_render_pass_draw_mesh_tasks_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if !pipeline_impl.is_mesh {
        gpu_report_validation_error(
            impl.device,
            "draw_mesh_tasks_indirect requires a mesh render pipeline",
            loc,
        )
        return
    }
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, false, false, loc) {
        return
    }
    // Require the indirect mesh-tasks entry point before touching the buffer.
    if device_impl.fp.CmdDrawMeshTasksIndirectEXT == nil {
        gpu_report_validation_error(
            impl.device,
            "Vulkan indirect draw mesh tasks is unavailable",
            loc,
        )
        return
    }
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        indirect_buffer,
        indirect_offset,
        size_of(vk.DrawMeshTasksIndirectCommandEXT),
        loc,
    ) {
        return
    }
    buffer_impl := vk_buffer_get_impl(indirect_buffer, loc)
    if !vk_render_pass_record_indirect_use(
        impl,
        encoder_impl,
        indirect_buffer,
        buffer_impl,
        indirect_offset,
        size_of(vk.DrawMeshTasksIndirectCommandEXT),
        !impl.replaying_bundle,
        loc,
    ) {
        return
    }

    // Flush deferred state only after the indirect range is validated.
    vk_render_pass_flush_state(impl, encoder_impl, loc)
    device_impl.fp.CmdDrawMeshTasksIndirectEXT(
        encoder_impl.cmdbuf.current_cmdbuf,
        buffer_impl.vk_buffer,
        vk.DeviceSize(indirect_offset),
        1,
        u32(size_of(vk.DrawMeshTasksIndirectCommandEXT)),
    )
}

/*
Records `count` non-indexed indirect draws from one argument buffer. Every
argument must fit in the buffer, so the checked size is `count` structures even
when `count` is zero; zero still validates the buffer and pipeline state, then
skips the Vulkan call.
*/
vk_render_pass_multi_draw_indirect :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if pipeline_impl.is_mesh {
        gpu_report_validation_error(
            impl.device,
            "multi-draw requires a non-mesh render pipeline",
            loc,
        )
        return
    }
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, false, false, loc) {
        return
    }
    argument_bytes := u64(count) * size_of(vk.DrawIndirectCommand)
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        buffer,
        offset,
        argument_bytes,
        loc,
    ) {
        return
    }
    buffer_impl := vk_buffer_get_impl(buffer, loc)
    if !vk_render_pass_record_indirect_use(
        impl,
        encoder_impl,
        buffer,
        buffer_impl,
        offset,
        argument_bytes,
        !impl.replaying_bundle,
        loc,
    ) {
        return
    }
    args_stride := u64(size_of(vk.DrawIndirectCommand))
    args_data: []u8
    args_known := false
    all_valid := true
    if count > 0 {
        data, known := vk_buffer_indirect_shadow_read(
            buffer_impl,
            offset,
            args_stride * u64(count),
        )
        if known {
            args_data = data
            args_known = true
            for i in 0 ..< count {
                start := int(u64(i) * args_stride)
                if !vk_render_pass_indirect_args_record_valid(
                    impl,
                    &pipeline_impl.base,
                    args_data[start:start + int(args_stride)],
                    false,
                ) {
                    all_valid = false
                    break
                }
            }
        }
    }

    vk_render_pass_flush_state(impl, encoder_impl, loc)
    // State and argument buffers were still validated for a zero count.
    if count == 0 {
        return
    }
    if args_known && !all_valid {
        // Issue only valid records as single draws so invalid ones become
        // no-ops.
        for i in 0 ..< count {
            start := int(u64(i) * args_stride)
            if vk_render_pass_indirect_args_record_valid(
                impl,
                &pipeline_impl.base,
                args_data[start:start + int(args_stride)],
                false,
            ) {
                device_impl.fp.CmdDrawIndirect(
                    encoder_impl.cmdbuf.current_cmdbuf,
                    buffer_impl.vk_buffer,
                    vk.DeviceSize(offset + u64(i) * args_stride),
                    1,
                    u32(args_stride),
                )
            }
        }
        return
    }
    device_impl.fp.CmdDrawIndirect(
        encoder_impl.cmdbuf.current_cmdbuf,
        buffer_impl.vk_buffer,
        vk.DeviceSize(offset),
        count,
        u32(size_of(vk.DrawIndirectCommand)),
    )
}

/*
Records `count` indexed indirect draws from one argument buffer. Like the
non-indexed variant it validates the full argument span even for zero draws.
When an index buffer is bound, a strip pipeline also requires its format to
match before issuing `CmdDrawIndexedIndirect`.
*/
vk_render_pass_multi_draw_indexed_indirect :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if pipeline_impl.is_mesh {
        gpu_report_validation_error(
            impl.device,
            "multi-draw requires a non-mesh render pipeline",
            loc,
        )
        return
    }
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, true, false, loc) {
        return
    }
    argument_bytes := u64(count) * size_of(vk.DrawIndexedIndirectCommand)
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        buffer,
        offset,
        argument_bytes,
        loc,
    ) {
        return
    }
    buffer_impl := vk_buffer_get_impl(buffer, loc)
    if !vk_render_pass_record_indirect_use(
        impl,
        encoder_impl,
        buffer,
        buffer_impl,
        offset,
        argument_bytes,
        !impl.replaying_bundle,
        loc,
    ) {
        return
    }
    args_stride := u64(size_of(vk.DrawIndexedIndirectCommand))
    args_data: []u8
    args_known := false
    all_valid := true
    if count > 0 {
        data, known := vk_buffer_indirect_shadow_read(
            buffer_impl,
            offset,
            args_stride * u64(count),
        )
        if known {
            args_data = data
            args_known = true
            for i in 0 ..< count {
                start := int(u64(i) * args_stride)
                if !vk_render_pass_indirect_args_record_valid(
                    impl,
                    &pipeline_impl.base,
                    args_data[start:start + int(args_stride)],
                    true,
                ) {
                    all_valid = false
                    break
                }
            }
        }
    }

    vk_render_pass_flush_state(impl, encoder_impl, loc)
    // State and argument buffers were still validated for a zero count.
    if count == 0 {
        return
    }
    if args_known && !all_valid {
        // Issue only valid records as single draws so invalid ones become
        // no-ops.
        for i in 0 ..< count {
            start := int(u64(i) * args_stride)
            if vk_render_pass_indirect_args_record_valid(
                impl,
                &pipeline_impl.base,
                args_data[start:start + int(args_stride)],
                true,
            ) {
                device_impl.fp.CmdDrawIndexedIndirect(
                    encoder_impl.cmdbuf.current_cmdbuf,
                    buffer_impl.vk_buffer,
                    vk.DeviceSize(offset + u64(i) * args_stride),
                    1,
                    u32(args_stride),
                )
            }
        }
        return
    }
    device_impl.fp.CmdDrawIndexedIndirect(
        encoder_impl.cmdbuf.current_cmdbuf,
        buffer_impl.vk_buffer,
        vk.DeviceSize(offset),
        count,
        u32(size_of(vk.DrawIndexedIndirectCommand)),
    )
}

/*
Records an indirect-count multi-draw: `max_count` is the capacity of the
argument array, while the actual draw count comes from `count_buffer`. Requires
the `Multi_Draw_Indirect_Count` device feature and a supported entry point.
Both buffers are validated and their `Indirect` usage recorded even when
`max_count` is zero; zero then skips the Vulkan command.
*/
vk_render_pass_multi_draw_indirect_count :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if !device_has_feature(impl.device, .Multi_Draw_Indirect_Count) {
        gpu_report_validation_error(
            impl.device,
            "multi-draw indirect count requires the [Multi_Draw_Indirect_Count] feature",
            loc,
        )
        return
    }
    if device_impl.fp.CmdDrawIndirectCount == nil &&
       device_impl.fp.CmdDrawIndirectCountKHR == nil {
        gpu_report_validation_error(
            impl.device,
            "Vulkan multi-draw indirect count is unavailable",
            loc,
        )
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if pipeline_impl.is_mesh {
        gpu_report_validation_error(
            impl.device,
            "multi-draw requires a non-mesh render pipeline",
            loc,
        )
        return
    }
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, false, false, loc) {
        return
    }
    argument_bytes := u64(max_count) * size_of(vk.DrawIndirectCommand)
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        buffer,
        offset,
        argument_bytes,
        loc,
    ) {
        return
    }
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        count_buffer,
        count_buffer_offset,
        4,
        loc,
    ) {
        return
    }
    buffer_impl := vk_buffer_get_impl(buffer, loc)
    count_impl := vk_buffer_get_impl(count_buffer, loc)
    if !vk_render_pass_record_indirect_use(
        impl,
        encoder_impl,
        buffer,
        buffer_impl,
        offset,
        argument_bytes,
        !impl.replaying_bundle,
        loc,
    ) {
        return
    }
    if !vk_render_pass_record_indirect_use(
        impl,
        encoder_impl,
        count_buffer,
        count_impl,
        count_buffer_offset,
        4,
        !impl.replaying_bundle,
        loc,
    ) {
        return
    }
    args_stride := u64(size_of(vk.DrawIndirectCommand))
    draw_count: u32
    args_data: []u8
    args_known := false
    all_valid := true
    if max_count > 0 {
        count_bytes, count_known := vk_buffer_indirect_shadow_read(
            count_impl,
            count_buffer_offset,
            4,
        )
        data, data_known := vk_buffer_indirect_shadow_read(
            buffer_impl,
            offset,
            args_stride * u64(max_count),
        )
        raw_count: [1]u32
        if count_known &&
           data_known &&
           _indirect_decode_args(count_bytes, raw_count[:]) {
            draw_count = min(raw_count[0], max_count)
            args_data = data
            args_known = true
            for i in 0 ..< draw_count {
                start := int(u64(i) * args_stride)
                if !vk_render_pass_indirect_args_record_valid(
                    impl,
                    &pipeline_impl.base,
                    args_data[start:start + int(args_stride)],
                    false,
                ) {
                    all_valid = false
                    break
                }
            }
        }
    }

    vk_render_pass_flush_state(impl, encoder_impl, loc)
    // Both buffers were validated even when the capacity is zero.
    if max_count == 0 {
        return
    }
    if args_known {
        if draw_count == 0 {
            return
        }
        if !all_valid {
            // Issue only valid records as single draws so invalid ones become
            // no-ops.
            for i in 0 ..< draw_count {
                start := int(u64(i) * args_stride)
                if vk_render_pass_indirect_args_record_valid(
                    impl,
                    &pipeline_impl.base,
                    args_data[start:start + int(args_stride)],
                    false,
                ) {
                    device_impl.fp.CmdDrawIndirect(
                        encoder_impl.cmdbuf.current_cmdbuf,
                        buffer_impl.vk_buffer,
                        vk.DeviceSize(offset + u64(i) * args_stride),
                        1,
                        u32(args_stride),
                    )
                }
            }
            return
        }
    }
    if device_impl.fp.CmdDrawIndirectCount != nil {
        device_impl.fp.CmdDrawIndirectCount(
            encoder_impl.cmdbuf.current_cmdbuf,
            buffer_impl.vk_buffer,
            vk.DeviceSize(offset),
            count_impl.vk_buffer,
            vk.DeviceSize(count_buffer_offset),
            max_count,
            u32(size_of(vk.DrawIndirectCommand)),
        )
    } else {
        device_impl.fp.CmdDrawIndirectCountKHR(
            encoder_impl.cmdbuf.current_cmdbuf,
            buffer_impl.vk_buffer,
            vk.DeviceSize(offset),
            count_impl.vk_buffer,
            vk.DeviceSize(count_buffer_offset),
            max_count,
            u32(size_of(vk.DrawIndirectCommand)),
        )
    }
}

/*
Indexed indirect-count multi-draw. Requires the
`Multi_Draw_Indirect_Count` feature and both the argument and count buffers; a
bound index buffer must match a strip pipeline's format. `max_count` may be
zero without skipping those validations. Uses the core or KHR count command
whichever the device provides.
*/
vk_render_pass_multi_draw_indexed_indirect_count :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if !device_has_feature(impl.device, .Multi_Draw_Indirect_Count) {
        gpu_report_validation_error(
            impl.device,
            "multi-draw indirect count requires the [Multi_Draw_Indirect_Count] feature",
            loc,
        )
        return
    }
    if device_impl.fp.CmdDrawIndexedIndirectCount == nil &&
       device_impl.fp.CmdDrawIndexedIndirectCountKHR == nil {
        gpu_report_validation_error(
            impl.device,
            "Vulkan multi-draw indexed indirect count is unavailable",
            loc,
        )
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "No render pipeline bound", loc)
        return
    }
    pipeline_impl := impl.active_pipeline_impl
    if pipeline_impl.is_mesh {
        gpu_report_validation_error(
            impl.device,
            "multi-draw requires a non-mesh render pipeline",
            loc,
        )
        return
    }
    if !vk_render_pass_draw_state_ready(impl, pipeline_impl, true, false, loc) {
        return
    }
    argument_bytes := u64(max_count) * size_of(vk.DrawIndexedIndirectCommand)
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        buffer,
        offset,
        argument_bytes,
        loc,
    ) {
        return
    }
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        count_buffer,
        count_buffer_offset,
        4,
        loc,
    ) {
        return
    }
    buffer_impl := vk_buffer_get_impl(buffer, loc)
    count_impl := vk_buffer_get_impl(count_buffer, loc)
    if !vk_render_pass_record_indirect_use(
        impl,
        encoder_impl,
        buffer,
        buffer_impl,
        offset,
        argument_bytes,
        !impl.replaying_bundle,
        loc,
    ) {
        return
    }
    if !vk_render_pass_record_indirect_use(
        impl,
        encoder_impl,
        count_buffer,
        count_impl,
        count_buffer_offset,
        4,
        !impl.replaying_bundle,
        loc,
    ) {
        return
    }
    args_stride := u64(size_of(vk.DrawIndexedIndirectCommand))
    draw_count: u32
    args_data: []u8
    args_known := false
    all_valid := true
    if max_count > 0 {
        count_bytes, count_known := vk_buffer_indirect_shadow_read(
            count_impl,
            count_buffer_offset,
            4,
        )
        data, data_known := vk_buffer_indirect_shadow_read(
            buffer_impl,
            offset,
            args_stride * u64(max_count),
        )
        raw_count: [1]u32
        if count_known &&
           data_known &&
           _indirect_decode_args(count_bytes, raw_count[:]) {
            draw_count = min(raw_count[0], max_count)
            args_data = data
            args_known = true
            for i in 0 ..< draw_count {
                start := int(u64(i) * args_stride)
                if !vk_render_pass_indirect_args_record_valid(
                    impl,
                    &pipeline_impl.base,
                    args_data[start:start + int(args_stride)],
                    true,
                ) {
                    all_valid = false
                    break
                }
            }
        }
    }

    vk_render_pass_flush_state(impl, encoder_impl, loc)
    // Both buffers were validated even when the capacity is zero.
    if max_count == 0 {
        return
    }
    if args_known {
        if draw_count == 0 {
            return
        }
        if !all_valid {
            // Issue only valid records as single draws so invalid ones become
            // no-ops.
            for i in 0 ..< draw_count {
                start := int(u64(i) * args_stride)
                if vk_render_pass_indirect_args_record_valid(
                    impl,
                    &pipeline_impl.base,
                    args_data[start:start + int(args_stride)],
                    true,
                ) {
                    device_impl.fp.CmdDrawIndexedIndirect(
                        encoder_impl.cmdbuf.current_cmdbuf,
                        buffer_impl.vk_buffer,
                        vk.DeviceSize(offset + u64(i) * args_stride),
                        1,
                        u32(args_stride),
                    )
                }
            }
            return
        }
    }
    if device_impl.fp.CmdDrawIndexedIndirectCount != nil {
        device_impl.fp.CmdDrawIndexedIndirectCount(
            encoder_impl.cmdbuf.current_cmdbuf,
            buffer_impl.vk_buffer,
            vk.DeviceSize(offset),
            count_impl.vk_buffer,
            vk.DeviceSize(count_buffer_offset),
            max_count,
            u32(size_of(vk.DrawIndexedIndirectCommand)),
        )
    } else {
        device_impl.fp.CmdDrawIndexedIndirectCountKHR(
            encoder_impl.cmdbuf.current_cmdbuf,
            buffer_impl.vk_buffer,
            vk.DeviceSize(offset),
            count_impl.vk_buffer,
            vk.DeviceSize(count_buffer_offset),
            max_count,
            u32(size_of(vk.DrawIndexedIndirectCommand)),
        )
    }
}

/*
Replay entry point for a bundle's `setBindGroup`. Usage, refs and pair
validation were settled at encode/finish; what remains is the slot assignment
and the flush caches. Takes the impl directly; the public setter would probe
the pass handle per command.
*/
vk_replay_bind_group :: #force_inline proc(
    impl: ^VK_Render_Pass_Impl,
    group_index: u32,
    group: Bind_Group,
    group_impl: ^VK_Bind_Group_Impl,
    dynamic_offsets: []u32,
) {
    if group_impl == nil {
        // WebGPU allows clearing a slot; a bundle that recorded a nil handle has
        // no impl to resolve, and the slot is cleared without touching caches.
        impl.bind_group_slots[group_index] = {}
        new_mask := impl.bind_group_assigned_mask &~ (u32(1) << group_index)
        if new_mask != impl.bind_group_assigned_mask {
            impl.bind_group_assigned_mask = new_mask
            vk_render_pass_refresh_slot_limit(impl)
        }
        impl.bind_groups_dirty = true
        return
    }

    slot := &impl.bind_group_slots[group_index]
    // Only invalidate the flush cache when the group changes: the cache is keyed
    // on the layout, so re-clearing it would force a redundant
    // `CmdBindDescriptorSets` for a group reused across draws.
    if slot.group_impl != group_impl {
        slot.bound_layout = {}
        // The descriptor set and impl come from the command: the encoder resolved
        // them when it merged this group's usage, so replay probes no handle map
        // and takes no shared lock.
        slot.descriptor_set = group_impl.descriptor_set.raw
        slot.group_impl = group_impl
        // A new group has not been validated against any layout yet.
        slot.validated_layout = {}
    }
    slot.group = group
    slot.dynamic_offsets = dynamic_offsets
    slot.assigned = true
    new_mask := impl.bind_group_assigned_mask | (u32(1) << group_index)
    if new_mask != impl.bind_group_assigned_mask {
        impl.bind_group_assigned_mask = new_mask
        vk_render_pass_refresh_slot_limit(impl)
    }
    impl.bind_groups_dirty = true
}

/*
Binds `group` to slot `group_index` for subsequent draws. A non-null group must
be live on this device with dynamic offsets matching its dynamic bindings; its
usage is merged into the pass scope and its resources are referenced once. The
slot stores a command-buffer copy of `dynamic_offsets` so the caller's slice
does not need to outlive the call.
*/
vk_render_pass_set_bind_group :: proc(
    render_pass: Render_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    device_impl := vk_device_get_impl(impl.device, loc)

    // Replaying a bundle: its usage was tallied at encode time and merged into the
    // pass scope once before the replay began, and `execute_bundles` already took
    // the references and recorded the init actions for every group the bundle
    // names, so nothing is validated or recorded here - only the binding itself.
    if impl.replaying_bundle {
        group_impl: ^VK_Bind_Group_Impl
        if group != {} {
            group_impl = vk_bind_group_get_impl(group, loc)
        }
        vk_replay_bind_group(impl, group_index, group, group_impl, dynamic_offsets)
        return
    }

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
        new_mask := impl.bind_group_assigned_mask &~ (u32(1) << group_index)
        if new_mask != impl.bind_group_assigned_mask {
            impl.bind_group_assigned_mask = new_mask
            vk_render_pass_refresh_slot_limit(impl)
        }
        impl.bind_groups_dirty = true
        return
    }

    if impl.depth_texture != {} {
        for access in bind_group_impl.texture_views {
            view_impl := access.view_impl
            if view_impl == nil {
                view_impl = vk_texture_view_get_impl(access.texture_view, loc)
            }
            if view_impl.texture != impl.depth_texture ||
               !texture_selector_overlaps(view_impl.selector, impl.depth_selector) {
                continue
            }
            view_depth := view_impl.aspect == .All || view_impl.aspect == .Depth_Only
            view_stencil := view_impl.aspect == .All || view_impl.aspect == .Stencil_Only
            if (.Depth_Write in impl.depth_uses && view_depth) ||
               (.Stencil_Write in impl.depth_uses && view_stencil) {
                gpu_report_validation_error(
                    impl.device,
                    "a written depth/stencil aspect is bound in this render pass",
                    loc,
                )
                return
            }
        }
    }
    conflict: Usage_Conflict
    merged := usage_scope_merge_bind_group(
        &encoder_impl.cmdbuf.pass_scope,
        &bind_group_impl.used,
        &conflict,
    )
    if !merged {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer or texture usages in a render pass",
            loc,
        )
        return
    }

    // Rebinding the same group across draws must not take a second reference:
    // the tracker holds it once, so it releases it once.
    if _, inserted := stateless_tracker_insert_single(
        &encoder_impl.cmdbuf.tracker.bind_groups,
        group,
    ); inserted {
        vk_bind_group_add_ref(group, loc)
    }

    for action in bind_group_impl.buffer_init_actions {
        tracker_record_buffer_init(
            &encoder_impl.cmdbuf.tracker,
            action.buffer,
            action.range,
            action.kind,
        )
    }
    for action in bind_group_impl.texture_init_actions {
        vk_render_pass_record_texture_init(
            impl, encoder_impl.cmdbuf, action.texture, action.range, action.kind, action.aspect)
    }

    slot := &impl.bind_group_slots[group_index]
    slot.group = group
    // The caller owns `dynamic_offsets` only for this call; keep a copy in the
    // command buffer's arena so a deferred bind flush still reads live values.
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
    new_mask := impl.bind_group_assigned_mask | (u32(1) << group_index)
    if new_mask != impl.bind_group_assigned_mask {
        impl.bind_group_assigned_mask = new_mask
        vk_render_pass_refresh_slot_limit(impl)
    }
    slot.bound_layout = {}
    // Cache here too: `bind_group_impl` is already resolved above for the usage
    // merge, so this is free, and it keeps the flush from probing per draw.
    slot.descriptor_set = bind_group_impl.descriptor_set.raw
    // The draw-time validation reads the impl instead of re-probing, and a
    // newly assigned group has not been validated against any layout yet.
    slot.group_impl = bind_group_impl
    slot.validated_layout = {}
    impl.bind_groups_dirty = true
}

/*
Sets the blend constants used by the current pipeline's blend state. The color
is converted to the four `f32` channels Vulkan expects and applied through
dynamic state; an ended pass reports an error instead.
*/
vk_render_pass_set_blend_constant :: proc(
    render_pass: Render_Pass,
    color: Color,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    impl.blend_constant_set = true
    color := [4]f32{f32(color.r), f32(color.g), f32(color.b), f32(color.a)}
    device_impl.fp.CmdSetBlendConstants(encoder_impl.cmdbuf.current_cmdbuf, &color)
}

/*
Pushes immediate data (Vulkan push constants) for the current pipeline through
the pass's cached command encoder.
*/
vk_render_pass_set_immediates :: proc(
    render_pass: Render_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    vk_render_pass_set_immediates_impl(impl, impl.cached_encoder, offset, data, size, loc)
}

/*
Shared immediate-data implementation for direct recording and bundle replay.
Requires an active render pipeline and layout, a 4-byte-aligned offset and size,
a range inside the layout's `immediate_size`, and a non-null payload for a
non-empty write. The layout declares one range covering all stages, so the
command passes `vk.ShaderStageFlags_ALL`.
*/
vk_render_pass_set_immediates_impl :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} || impl.active_pipeline_impl == nil {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        return
    }
    if impl.active_layout_impl == nil {
        gpu_report_validation_error(impl.device, "render pipeline has no pipeline layout", loc)
        return
    }
    if offset % IMMEDIATE_DATA_ALIGNMENT != 0 || size % IMMEDIATE_DATA_ALIGNMENT != 0 {
        gpu_report_validation_error(impl.device, "immediate data must be 4-byte aligned", loc)
        return
    }
    if u64(offset) + u64(size) > u64(impl.active_layout_impl.immediate_size) {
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

    device_impl := vk_device_get_impl(impl.device, loc)
    // The layout declares one push-constant range covering every shader stage,
    // so the command has to name the same stage mask.
    device_impl.fp.CmdPushConstants(
        encoder_impl.cmdbuf.current_cmdbuf,
        impl.active_layout_impl.raw,
        vk.ShaderStageFlags_ALL,
        offset,
        u32(size),
        data,
    )
}

/*
Validates an indirect-argument buffer: live, on this device, carrying
`Indirect` usage, with a 4-byte-aligned offset and enough room for
`arguments_size` bytes. The handle's device field is checked before the table
probe because handle-map keys are not device-qualified.
*/
vk_indirect_binding_validate :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    buffer: Buffer,
    offset: u64,
    arguments_size: u64,
    loc := #caller_location,
) -> bool {
    if buffer == {} {
        gpu_report_validation_error(device, "indirect buffer is not a live buffer", loc)
        return false
    }
    if buffer.device != device {
        gpu_report_validation_error(device, "indirect buffer belongs to another device", loc)
        return false
    }
    buffer_impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(VK_Buffer_Handle, buffer.handle),
    )
    if buffer_impl == nil {
        gpu_report_validation_error(device, "indirect buffer is not a live buffer", loc)
        return false
    }
    if buffer_impl.destroyed {
        gpu_report_validation_error(device, "indirect buffer has been destroyed", loc)
        return false
    }
    if buffer_impl.device != device {
        gpu_report_validation_error(device, "indirect buffer belongs to another device", loc)
        return false
    }
    return _render_pass_indirect_binding_validate(
        device,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        offset,
        arguments_size,
        loc,
    )
}

/*
Records the `Indirect` usage and the memory-initialization read of an indirect
draw argument buffer, and of the count buffer for indirect-count draws. When
`merge_usage` is false (bundle replay), the usage was already folded into the
pass scope and only the tracker read range is added.
*/
@(require_results)
vk_render_pass_record_indirect_use :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    buffer: Buffer,
    buffer_impl: ^VK_Buffer_Impl,
    offset: u64,
    argument_bytes: u64,
    merge_usage: bool,
    loc := #caller_location,
) -> bool {
    if merge_usage {
        if !vk_render_pass_merge_buffer_usage(
            impl,
            encoder_impl,
            buffer,
            buffer_impl,
            {.Indirect},
            loc,
        ) {
            return false
        }
    }
    if argument_bytes > 0 {
        vk_tracker_record_buffer_needs(
            &encoder_impl.cmdbuf.tracker,
            buffer,
            offset,
            offset + argument_bytes,
        )
    }
    return true
}

/*
Validates an index-buffer binding: `format` must be `Uint16` or `Uint32`, the
buffer must be live on this device with `Index` usage, the offset aligned to the
index size, and the range inside the buffer (`WHOLE_SIZE` means the rest).
Returns the effective bound size.
*/
@(require_results)
vk_index_binding_validate :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> (
    effective_size: u64,
    ok: bool,
) {
    if buffer == {} {
        gpu_report_validation_error(device, "index buffer is not a live buffer", loc)
        return 0, false
    }
    if buffer.device != device {
        gpu_report_validation_error(device, "index buffer belongs to another device", loc)
        return 0, false
    }
    buffer_impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(VK_Buffer_Handle, buffer.handle),
    )
    if buffer_impl == nil {
        gpu_report_validation_error(device, "index buffer is not a live buffer", loc)
        return 0, false
    }
    if buffer_impl.destroyed {
        gpu_report_validation_error(device, "index buffer has been destroyed", loc)
        return 0, false
    }
    if buffer_impl.device != device {
        gpu_report_validation_error(device, "index buffer belongs to another device", loc)
        return 0, false
    }
    return _render_pass_index_binding_validate(
        device,
        format,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        offset,
        size,
        loc,
    )
}

/*
Adds `uses` for `buffer` to the open pass's single usage scope. Reports a
conflict when the pass already accesses the buffer in an incompatible way, and
returns whether the merge succeeded. Vertex and index bindings contribute to
the scope even when no draw follows.
*/
@(require_results)
vk_render_pass_merge_buffer_usage :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    buffer: Buffer,
    buffer_impl: ^VK_Buffer_Impl,
    uses: Buffer_Uses,
    loc := #caller_location,
) -> bool {
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(
        &encoder_impl.cmdbuf.pass_scope,
        buffer_impl.tracker_index,
        buffer,
        uses,
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer or texture usages in a render pass",
            loc,
        )
        return false
    }
    return true
}

/*
Binds an index buffer with its format, offset, and byte size for subsequent
indexed draws. The buffer must carry `Index` usage; `WHOLE_SIZE` binds the rest
of the buffer. The format must be `Uint16` or `Uint32`.
*/
vk_render_pass_set_index_buffer :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    vk_render_pass_set_index_buffer_impl(
        impl,
        impl.cached_encoder,
        buffer,
        format,
        offset,
        size,
        !impl.replaying_bundle,
        loc,
    )
}

/*
Validates the index binding and, when `merge_usage` is true, merges its `Index`
usage into the pass scope before applying it. `merge_usage` is false during
bundle replay because the bundle's tally was merged into the pass scope once,
before the walk.
*/
vk_render_pass_set_index_buffer_impl :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    merge_usage: bool,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    // Validated on the public path. A bundle replay does not re-run this: the
    // encoder validated the same buffer with the same arguments, the bundle holds
    // a reference so it cannot have been destroyed, and usage/device are
    // immutable - the replay uses the validated result stored in its command.
    effective_size, valid := vk_index_binding_validate(
        impl.device,
        device_impl,
        buffer,
        format,
        offset,
        size,
        loc,
    )
    if !valid {
        return
    }
    buffer_impl := vk_buffer_get_impl(buffer, loc)

    if merge_usage {
        if !vk_render_pass_merge_buffer_usage(
            impl,
            encoder_impl,
            buffer,
            buffer_impl,
            {.Index},
            loc,
        ) {
            return
        }
    }

    vk_render_pass_apply_index_buffer(
        impl,
        encoder_impl,
        buffer,
        format,
        offset,
        effective_size,
        buffer_impl,
    )
}

/*
Applies an index-buffer binding once validation is behind it: records the read
range in the tracker, skips the Vulkan call when the binding is unchanged, and
otherwise issues `CmdBindIndexBuffer`. Shared by direct recording and bundle
replay, which passes the encoder's validated values.
*/
vk_render_pass_apply_index_buffer :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    effective_size: u64,
    buffer_impl: ^VK_Buffer_Impl,
) {
    device_impl := vk_device_get_impl(impl.device)
    vk_offset := vk.DeviceSize(offset)
    if effective_size > 0 {
        vk_tracker_record_buffer_needs(
            &encoder_impl.cmdbuf.tracker,
            buffer,
            offset,
            offset + effective_size,
        )
    }

    // Vulkan's index binding is sticky, so re-issuing identical values only costs
    // the driver a validation walk.
    unchanged :=
        impl.has_index_buffer &&
        impl.index_buffer == buffer &&
        impl.index_format == format &&
        impl.index_buffer_offset == offset &&
        impl.index_buffer_size == effective_size

    impl.index_buffer = buffer
    impl.index_format = format
    impl.index_buffer_offset = offset
    impl.index_buffer_size = effective_size
    impl.has_index_buffer = true

    if !unchanged {
        device_impl.fp.CmdBindIndexBuffer(
            encoder_impl.cmdbuf.current_cmdbuf,
            buffer_impl.vk_buffer,
            vk_offset,
            vk_conv_to_index_type(format),
        )
    }
}

/*
Binds `pipeline` as the active render pipeline for subsequent draws. The
pipeline must be live on this device and, for direct recording, match the
pass's sample count, attachment formats, multiview mask, and read-only depth or
stencil aspects.
*/
vk_render_pass_set_pipeline :: proc(
    render_pass: Render_Pass,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    vk_render_pass_set_pipeline_impl(
        impl,
        impl.cached_encoder,
        pipeline,
        !impl.replaying_bundle,
        loc,
    )
}

/*
Resolves and validates a pipeline bind before applying it. `check_attachments`
is false during bundle replay: the bundle's pipelines were checked at encode
time and the bundle/pass pair was checked before the walk.
*/
vk_render_pass_set_pipeline_impl :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    pipeline: Render_Pipeline,
    check_attachments: bool,
    loc := #caller_location,
) {
    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    pipeline_impl: ^VK_Render_Pipeline_Impl
    if pipeline != {} {
        pipeline_device := vk_device_get_impl(pipeline.device, loc)
        pipeline_impl = dhm_get_if_valid(
            &pipeline_device.render_pipelines,
            unpack_handle(VK_Render_Pipeline_Handle, pipeline.handle),
        )
    }
    if pipeline_impl == nil {
        gpu_report_validation_error(impl.device, "set pipeline is not a live render pipeline", loc)
        return
    }
    if pipeline_impl.device != impl.device {
        gpu_report_validation_error(impl.device, "set pipeline belongs to another device", loc)
        return
    }

    // Skipped during bundle replay: attachment compatibility was checked when the
    // bundle was encoded and again for the bundle as a whole against this pass, so
    // the per-pipeline comparison cannot change the verdict.
    if check_attachments {
        if pipeline_impl.multiview_mask != impl.multiview_mask {
            gpu_report_validation_error(
                impl.device,
                "pipeline multiview mask does not match the render pass",
                loc,
            )
            return
        }
        if !_render_pass_pipeline_targets_validate(
            impl.device,
            &impl.base,
            &pipeline_impl.base,
            loc,
        ) {
            return
        }
    }

    vk_render_pass_apply_pipeline(
        impl,
        encoder_impl,
        pipeline,
        pipeline_impl,
        pipeline_impl.layout != {} ? vk_pipeline_layout_get_impl(pipeline_impl.layout, loc) : nil,
    )
}

/*
Updates the pass's pipeline caches and binds the pipeline. Holds one tracker
reference per pipeline per pass and marks bind groups dirty so the next draw
revalidates them against the new layout.
*/
vk_render_pass_apply_pipeline :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    pipeline: Render_Pipeline,
    pipeline_impl: ^VK_Render_Pipeline_Impl,
    layout_impl: ^VK_Pipeline_Layout_Impl,
) {
    device_impl := vk_device_get_impl(impl.device)

    // Same pipeline bound twice in one pass: hold one reference.
    if _, inserted := stateless_tracker_insert_single(
        &encoder_impl.cmdbuf.tracker.render_pipelines,
        pipeline,
    ); inserted {
        vk_render_pipeline_add_ref(pipeline)
    }

    device_impl.fp.CmdBindPipeline(
        encoder_impl.cmdbuf.current_cmdbuf,
        .GRAPHICS,
        pipeline_impl.vk_pipeline,
    )
    impl.active_pipeline = pipeline
    impl.active_pipeline_impl = pipeline_impl
    impl.active_layout = pipeline_impl.layout
    // An auto-layout pipeline carries no layout handle; the draw-time
    // validation and the flush check `active_layout == {}` before they read
    // this pointer, so nil here is never dereferenced.
    impl.active_layout_impl = layout_impl
    impl.bind_groups_dirty = true
}

/*
Sets the scissor rectangle for the pass. The rectangle must fit inside the
pass's attachment dimensions; the check uses 64-bit addition so large offsets
cannot wrap.
*/
vk_render_pass_set_scissor_rect :: proc(
    render_pass: Render_Pass,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    if u64(x) + u64(width) > u64(impl.width) || u64(y) + u64(height) > u64(impl.height) {
        gpu_report_validation_error(
            impl.device,
            "scissor rectangle is outside the attachment",
            loc,
        )
        return
    }

    device_impl.fp.CmdSetScissor(
        encoder_impl.cmdbuf.current_cmdbuf,
        0,
        1,
        &vk.Rect2D{offset = {i32(x), i32(y)}, extent = {width, height}},
    )
}

/*
Sets the stencil reference for both front and back faces using Vulkan's
front-and-back face mask.
*/
vk_render_pass_set_stencil_reference :: proc(
    render_pass: Render_Pass,
    reference: u32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    device_impl.fp.CmdSetStencilReference(
        encoder_impl.cmdbuf.current_cmdbuf,
        {.FRONT, .BACK},
        reference,
    )
}

/*
Binds a vertex buffer to `slot` for subsequent draws. The buffer must carry
`Vertex` usage and satisfy the slot, alignment, and range rules; `WHOLE_SIZE`
binds the rest of the buffer from `offset`.
*/
vk_render_pass_set_vertex_buffer :: proc(
    render_pass: Render_Pass,
    slot: u32,
    buffer: Buffer,
    offset: u64 = 0,
    size: u64 = WHOLE_SIZE,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    vk_render_pass_set_vertex_buffer_impl(
        impl,
        impl.cached_encoder,
        slot,
        buffer,
        offset,
        size,
        !impl.replaying_bundle,
        loc,
    )
}

/*
Validates the vertex-buffer binding and, when `merge_usage` is true, merges its
`Vertex` usage into the pass scope before applying it. `merge_usage` is false
during bundle replay because the bundle's tally was already merged.
*/
vk_render_pass_set_vertex_buffer_impl :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    slot: u32,
    buffer: Buffer,
    offset: u64,
    size: u64,
    merge_usage: bool,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    // See `vk_render_pass_set_index_buffer_impl`: the public path validates,
    // replay uses the encoder's result.
    effective_size, valid := vk_vertex_binding_validate(
        impl.device,
        device_impl,
        slot,
        buffer,
        offset,
        size,
        loc,
    )
    if !valid {
        return
    }
    buffer_impl := vk_buffer_get_impl(buffer, loc)

    if merge_usage {
        if !vk_render_pass_merge_buffer_usage(
            impl,
            encoder_impl,
            buffer,
            buffer_impl,
            {.Vertex},
            loc,
        ) {
            return
        }
    }

    vk_render_pass_apply_vertex_buffer(
        impl,
        encoder_impl,
        slot,
        buffer,
        offset,
        effective_size,
        buffer_impl,
    )
}

/*
Updates the vertex-buffer slot state, records the buffer read range, and marks
the slot dirty for the next flush. Shared with bundle replay; the driver call is
deferred to `vk_render_pass_flush_vertex_buffers`. Unchanged bindings are not
marked dirty so repeated calls do not cost a driver call.
*/
vk_render_pass_apply_vertex_buffer :: proc(
    impl: ^VK_Render_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    slot: u32,
    buffer: Buffer,
    offset: u64,
    effective_size: u64,
    buffer_impl: ^VK_Buffer_Impl,
) {
    if effective_size > 0 {
        vk_tracker_record_buffer_needs(
            &encoder_impl.cmdbuf.tracker,
            buffer,
            offset,
            offset + effective_size,
        )
    }
    if slot < u32(MAX_VERTEX_BUFFERS) {
        // Skip the rebind when nothing changed. Vulkan keeps vertex bindings sticky
        // for the lifetime of the command buffer, so re-binding identical values is
        // a no-op the driver still has to walk. Bundle encoders prune the same way
        // at finish ("drop redundant SetVertexBuffer commands").
        unchanged :=
            impl.vertex_slots[slot] &&
            impl.vertex_buffers[slot] == buffer_impl.vk_buffer &&
            impl.vertex_offsets[slot] == offset &&
            impl.vertex_sizes[slot] == effective_size

        impl.vertex_slots[slot] = true
        new_mask := impl.vertex_bound_mask | (u32(1) << slot)
        if new_mask != impl.vertex_bound_mask {
            impl.vertex_bound_mask = new_mask
            vk_render_pass_refresh_slot_limit(impl)
        }
        impl.vertex_offsets[slot] = offset
        impl.vertex_sizes[slot] = effective_size
        impl.vertex_buffers[slot] = buffer_impl.vk_buffer
        if !unchanged {
            impl.vertex_dirty_mask |= u32(1) << slot
        }
    }
}

/*
Sets the pass viewport and depth range. Width and height must be non-negative,
depths must lie in `0..1` with `min_depth <= max_depth`, and the rectangle must
stay within the device's allowed bounds. Vulkan's negative-height convention
flips Y so the viewport origin matches WebGPU's top-left convention.
*/
vk_render_pass_set_viewport :: proc(
    render_pass: Render_Pass,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    if width < 0 || height < 0 {
        gpu_report_validation_error(
            impl.device,
            "viewport width and height must be non-negative",
            loc,
        )
        return
    }
    if min_depth < 0 || min_depth > 1 || max_depth < 0 || max_depth > 1 || max_depth < min_depth {
        gpu_report_validation_error(impl.device, "invalid viewport depth range", loc)
        return
    }
    limits := _device_get_internal_impl(impl.device, loc).limits
    bound := f32(limits.max_texture_dimension_2d)
    if x < -2 * bound ||
       y < -2 * bound ||
       width > bound ||
       height > bound ||
       x + width > 2 * bound - 1 ||
       y + height > 2 * bound - 1 {
        gpu_report_validation_error(
            impl.device,
            "viewport rectangle is outside the allowed bounds",
            loc,
        )
        return
    }

    // Negative height flips Y; shift the origin to match WebGPU's top-left convention.
    device_impl.fp.CmdSetViewport(encoder_impl.cmdbuf.current_cmdbuf, 0, 1, &vk.Viewport {
            x        = x,
            y        = y + height,
            width    = width,
            height   = -height,
            minDepth = min_depth,
            maxDepth = max_depth,
        })
}

/*
WebGPU clears pipeline, bind group, vertex-buffer and index-buffer state after
executing bundles, including an empty bundle list.
*/
@(private = "file")
vk_render_pass_reset_bundle_state :: proc(impl: ^VK_Render_Pass_Impl) {
    impl.active_pipeline = {}
    impl.active_pipeline_impl = nil
    impl.active_layout = {}
    impl.active_layout_impl = nil
    impl.bind_groups_dirty = true
    impl.bind_group_slots = {}
    impl.bind_group_assigned_mask = 0
    impl.vertex_bound_mask = 0
    impl.slot_limit_exceeded = false
    impl.has_index_buffer = false
    impl.index_buffer = {}
    impl.index_format = .Undefined
    impl.index_buffer_offset = 0
    impl.index_buffer_size = 0
    impl.vertex_slots = {}
    impl.vertex_offsets = {}
    impl.vertex_sizes = {}
    impl.vertex_buffers = {}
    impl.vertex_dirty_mask = 0
}

/*
Executes `bundles` in order inside the pass. Each bundle is checked for
liveness, device, cached bind-group validity, and attachment compatibility, then
its usage tally is merged once and its commands replayed with replay flags set
so per-command usage and offset validation is skipped. After each bundle WebGPU
clears pipeline, bind group, vertex-buffer, and index-buffer state, including
for an empty `bundles` slice.
*/
vk_render_pass_execute_bundles :: proc(
    render_pass: Render_Pass,
    bundles: []Render_Bundle,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    encoder_impl := impl.cached_encoder

    if len(bundles) == 0 {
        vk_render_pass_reset_bundle_state(impl)
        return
    }

    for bundle in bundles {
        bundle_impl: ^VK_Render_Bundle_Impl
        if bundle != {} {
            bundle_device := vk_device_get_impl(bundle.device, loc)
            bundle_impl = dhm_get_if_valid(
                &bundle_device.render_bundles,
                unpack_handle(VK_Render_Bundle_Handle, bundle.handle),
            )
        }
        if bundle_impl == nil {
            gpu_report_validation_error(impl.device, "render bundle is not a live bundle", loc)
            continue
        }
        if bundle_impl.device != impl.device {
            gpu_report_validation_error(
                impl.device,
                "render bundle belongs to another device",
                loc,
            )
            continue
        }
        // Not re-walked here: a finished bundle is immutable and keeps every
        // pipeline and bind group it names alive, so whether its commands satisfy
        // their layouts was decided once, at `render_bundle_encoder_finish`. Walking
        // the whole command list on every frame was pure repeated work.
        if !bundle_impl.bind_groups_valid {
            continue
        }

        // The iterator is exhausted by whoever walked it last - the encoder's
        // validation pass during `finish`, or the previous frame's replay - so
        // rewind it before iterating. Validation used to do this as a side effect
        // of running here; now that it does not, it has to be explicit.
        bundle_command_allocator_iterator_reset(&bundle_impl.commands)

        if !_render_bundle_compatible_with_pass(
            impl.device,
            &impl.base,
            &bundle_impl.base,
            impl.multiview_mask,
            bundle_impl.multiview_mask,
            loc,
        ) {
            continue
        }

        // No reference on the bundle itself: replay consumes its commands now,
        // so only the resources those commands name must outlive the command
        // buffer, and the replayed setters take those refs.

        // Fold the bundle's whole resource tally into the pass in one step. The
        // bundle computed it while it was encoded, so this single merge replaces
        // the per-`set_bind_group` merges the replay would otherwise repeat.
        conflict: Usage_Conflict
        if !usage_scope_merge_render_bundle(
            &encoder_impl.cmdbuf.pass_scope,
            &bundle_impl.scope,
            &conflict,
        ) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages between a render bundle and the pass",
                loc,
            )
            continue
        }

        // The commands below were validated when the bundle was recorded, so the
        // replay skips re-validating them. This is the difference between a bundle
        // saving CPU time and costing extra; see the field's comment in
        // `VK_Render_Pass_Impl`.
        impl.replaying_bundle = true
        defer impl.replaying_bundle = false

        // One reference stands for everything the bundle names: execution
        // inserts the bundle, and its groups, pipelines and buffers were
        // referenced at encode. Its usage was merged above, so submit-time
        // validation does not need per-group tracker entries.
        tracker := &encoder_impl.cmdbuf.tracker
        if _, inserted := stateless_tracker_insert_single(&tracker.bundles, bundle); inserted {
            vk_render_bundle_add_ref(bundle, loc)
        }

        // Init actions stay per execute: they describe state this command buffer
        // must establish before the GPU reads those ranges.
        for group in bundle_impl.bind_groups {
            if group == {} {
                continue
            }
            group_impl := vk_bind_group_get_impl(group, loc)
            for action in group_impl.buffer_init_actions {
                tracker_record_buffer_init(tracker, action.buffer, action.range, action.kind)
            }
            for action in group_impl.texture_init_actions {
                vk_render_pass_record_texture_init(
                    impl    = impl,
                    cmdbuf  = encoder_impl.cmdbuf,
                    texture = action.texture,
                    range   = action.range,
                    kind    = action.kind,
                    aspect  = action.aspect,
                )
            }
        }

        for curr in array_iterate_by_ptr(&bundle_impl.commands.iterator) {
            #partial switch &src in curr {
            case Bundle_Set_Bind_Group_Cmd:
                vk_replay_bind_group(
                    impl,
                    src.index,
                    src.bind_group,
                    src.group_impl,
                    src.dynamic_offsets,
                )

            case Bundle_Set_Pipeline_Cmd:
                vk_render_pass_apply_pipeline(
                    impl,
                    encoder_impl,
                    src.pipeline,
                    src.pipeline_impl,
                    src.layout_impl,
                )

            case Bundle_Set_Index_Buffer_Cmd:
                vk_render_pass_apply_index_buffer(
                    impl,
                    encoder_impl,
                    src.buffer,
                    src.index_format,
                    src.offset,
                    src.size,
                    src.buffer_impl,
                )

            case Bundle_Set_Vertex_Buffer_Cmd:
                vk_render_pass_apply_vertex_buffer(
                    impl,
                    encoder_impl,
                    src.slot,
                    src.buffer,
                    src.offset,
                    src.size,
                    src.buffer_impl,
                )

            case Bundle_Set_Immediates_Cmd:
                vk_render_pass_set_immediates_impl(
                    impl,
                    encoder_impl,
                    src.offset,
                    raw_data(src.data) if len(src.data) > 0 else nil,
                    len(src.data),
                    bundle_command_location(&bundle_impl.commands, src.loc),
                )

            case Bundle_Draw_Cmd:
                vk_render_pass_draw_impl(
                    impl,
                    encoder_impl,
                    src.vertex_count,
                    src.instance_count,
                    src.first_vertex,
                    src.first_instance,
                    bundle_command_location(&bundle_impl.commands, src.loc),
                )

            case Bundle_Draw_Indexed_Cmd:
                vk_render_pass_draw_indexed_impl(
                    impl,
                    encoder_impl,
                    src.index_count,
                    src.instance_count,
                    src.first_index,
                    src.base_vertex,
                    src.first_instance,
                    bundle_command_location(&bundle_impl.commands, src.loc),
                )

            case Bundle_Draw_Indirect_Cmd:
                if src.family == .Draw_Indexed {
                    vk_render_pass_draw_indexed_indirect_impl(
                        impl,
                        encoder_impl,
                        src.buffer,
                        src.offset,
                        bundle_command_location(&bundle_impl.commands, src.loc),
                    )
                } else if src.family == .Draw {
                    vk_render_pass_draw_indirect_impl(
                        impl,
                        encoder_impl,
                        src.buffer,
                        src.offset,
                        bundle_command_location(&bundle_impl.commands, src.loc),
                    )
                }
            }
        }
        vk_render_pass_reset_bundle_state(impl)
    }
}

/*
Records the memory-initialisation actions one attachment implies:

- `Load` reads existing contents, so an undefined range must be initialized
  even if the store discards afterwards;
- `Clear` plus `Store` writes the range outright;
- `Discard` leaves the range undefined afterwards, regardless of how the pass
  started.
*/
@(private = "file")
vk_record_attachment_init :: proc(
    impl: ^VK_Render_Pass_Impl,
    tracker: ^Tracker,
    cmdbuf: ^VK_Command_Buffer_Impl,
    texture: Texture,
    range: Texture_Init_Range,
    aspect: Texture_Aspect,
    load: Load_Op,
    store: Store_Op,
    loc := #caller_location,
) {
    // Load needs initialized memory; Clear plus Store writes the range outright.
    if load == .Load {
        vk_render_pass_record_texture_init(
            impl, cmdbuf, texture, range, .Needs_Initialized_Memory, aspect)
    } else if store == .Store {
        vk_render_pass_record_texture_init(
            impl, cmdbuf, texture, range, .Implicitly_Initialized, aspect)
    }
    // Discard always leaves the range undefined, regardless of how the pass began.
    if store == .Discard {
        tracker_record_init(tracker, texture, range, .Discarded, aspect)
    }
}

/*
Computes the init-tracking ranges an attachment covers in this pass. Without
multiview that is the view's full selector; with a multiview mask it splits the
selected layers into contiguous runs so each run can be tracked separately. At
most 16 runs are produced for a 32-layer mask, which fits the fixed result
array.
*/
@(private = "file")
vk_attachment_init_ranges :: proc(
    selector: Texture_Selector,
    multiview_mask: u32,
) -> (
    ranges: [16]Texture_Init_Range,
    count: int,
) {
    full_range := texture_init_range_from_selector(selector)
    if multiview_mask == 0 {
        ranges[0] = full_range
        return ranges, 1
    }

    // A multiview pass only touches the layers selected by its view mask, so
    // each contiguous run of selected layers is a separate init range.
    limit := min(selector.layer_count, 32)
    run_start: u32
    in_run := false
    for i in 0 ..< limit {
        selected := (multiview_mask & (u32(1) << i)) != 0
        if selected && !in_run {
            run_start = i
            in_run = true
        } else if !selected && in_run {
            assert(count < len(ranges))
            ranges[count] = {
                mip_start   = full_range.mip_start,
                mip_end     = full_range.mip_end,
                layer_start = selector.layer_start + run_start,
                layer_end   = selector.layer_start + i,
            }
            count += 1
            in_run = false
        }
    }
    if in_run {
        assert(count < len(ranges))
        ranges[count] = {
            mip_start   = full_range.mip_start,
            mip_end     = full_range.mip_end,
            layer_start = selector.layer_start + run_start,
            layer_end   = selector.layer_start + limit,
        }
        count += 1
    }
    return
}

/*
Records the memory-initialisation actions the pass implies for its color,
resolve, and depth/stencil attachments. Depth/stencil attachments are walked per
selected aspect, so a combined format view that only selects depth or stencil
records just that aspect. Swapchain images are skipped because the presentation
engine owns their contents, matching every other init path. The actions live on
the command-buffer tracker and are applied at submit, so a discarded encoder
leaves no mark.
*/
@(private)
vk_render_pass_record_init_actions :: proc(
    impl: ^VK_Render_Pass_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) {
    tracker := &cmdbuf.tracker

    for i in 0 ..< impl.color_count {
        color := &impl.color_attachments[i]
        if color.view == {} {
            continue
        }
        color_view_impl := vk_texture_view_get_impl(color.view, loc)
        color_texture_impl := vk_texture_get_impl(color_view_impl.texture, loc)
        if color_texture_impl.is_swapchain {
            continue
        }

        color_ranges, color_range_count := vk_attachment_init_ranges(
            color_view_impl.selector,
            impl.multiview_mask,
        )
        for range in color_ranges[:color_range_count] {
            vk_record_attachment_init(
                impl,
                tracker,
                cmdbuf,
                color_view_impl.texture,
                range,
                color_view_impl.aspect,
                color.ops.load,
                color.ops.store,
                loc,
            )
        }

        // A resolve target is always written, whatever the attachment's ops say.
        if color.resolve_target != {} {
            resolve_view_impl := vk_texture_view_get_impl(color.resolve_target, loc)
            resolve_texture_impl := vk_texture_get_impl(resolve_view_impl.texture, loc)
            if !resolve_texture_impl.is_swapchain {
                resolve_ranges, resolve_range_count := vk_attachment_init_ranges(
                    resolve_view_impl.selector,
                    impl.multiview_mask,
                )
                for range in resolve_ranges[:resolve_range_count] {
                    vk_render_pass_record_texture_init(
                        impl    = impl,
                        cmdbuf  = cmdbuf,
                        texture = resolve_view_impl.texture,
                        range   = range,
                        kind    = .Implicitly_Initialized,
                        aspect  = resolve_view_impl.aspect,
                    )
                }
            }
        }
    }

    if impl.depth_texture == {} {
        return
    }
    depth_texture_impl := vk_texture_get_impl(impl.depth_texture, loc)
    if depth_texture_impl.is_swapchain {
        return
    }
    depth_ranges, depth_range_count := vk_attachment_init_ranges(
        impl.depth_selector,
        impl.multiview_mask,
    )
    // The view may select only one aspect of a combined depth/stencil texture;
    // begin time leaves the unselected aspect's load op undefined so it gets no
    // init action here.
    if impl.depth_load_op != .Undefined {
        for range in depth_ranges[:depth_range_count] {
            vk_record_attachment_init(
                impl,
                tracker,
                cmdbuf,
                impl.depth_texture,
                range,
                .Depth_Only,
                impl.depth_load_op,
                impl.depth_store_op,
                loc,
            )
        }
    }
    if impl.stencil_load_op != .Undefined {
        for range in depth_ranges[:depth_range_count] {
            vk_record_attachment_init(
                impl,
                tracker,
                cmdbuf,
                impl.depth_texture,
                range,
                .Stencil_Only,
                impl.stencil_load_op,
                impl.stencil_store_op,
                loc,
            )
        }
    }
}

/*
Ends the open render pass. Reports an unclosed query or debug group, closes the
Vulkan pass, records attachment init actions and swapchain PRESENT transitions,
finishes the isolated pass buffer, and assembles the transit buffer that runs
immediately before it with query resets, pre-pass barriers, the beginning
timestamp, and discard repair clears.
*/
vk_render_pass_end :: proc(render_pass: Render_Pass, loc := #caller_location) {
    if render_pass == {} {
        return
    }
    impl := vk_render_pass_get_impl(render_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if impl.is_invalid {
        gpu_report_validation_error(impl.device, "ending an invalid render pass", loc)
        encoder_impl.invalid = true
        impl.is_rendering = false
        encoder_impl.is_rendering = false
        return
    }

    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }

    cmdbuf := encoder_impl.cmdbuf

    // Close a query the pass left open, and report the imbalance.
    if impl.active_query_set != {} {
        active_set := dhm_get_if_valid(
            &device_impl.query_sets,
            unpack_handle(VK_Query_Set_Handle, impl.active_query_set.handle),
        )
        message := "a query was not ended before the pass ended"
        if active_set != nil {
            if active_set.type == .Pipeline_Statistics {
                message = "pipeline statistics query was not ended before the pass ended"
            } else if active_set.type == .Occlusion {
                message = "occlusion query was not ended before the pass ended"
            }
        }
        gpu_report_validation_error(impl.device, message, loc)
        // Only end the Vulkan query while its set is still live; a released
        // handle has no query command left to close.
        if active_set != nil {
            vk_record_end_query(
                device_impl,
                cmdbuf,
                impl.active_query_set,
                impl.active_query_index,
                loc,
            )
        }
        impl.active_query_set = {}
        impl.active_query_index = 0
    }

    device_impl.fp.CmdEndRenderPass(cmdbuf.current_cmdbuf)

    // Record what the pass did to its attachments' contents, for submit to apply.
    // A store (or a clear on load) leaves defined bytes; a discard makes the range
    // undefined again. Without this the init tracker never learns a render target
    // holds anything, so the next read of it gets cleared first.
    vk_render_pass_record_init_actions(impl, cmdbuf, loc)

    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the pass ended",
            loc,
        )
        impl.debug_group_depth = 0
        encoder_impl.invalid = true
    }

    // The descriptor's end timestamp is written after the pass.
    if impl.timestamp_writes.query_set != {} {
        vk_record_write_timestamp(
            device_impl,
            cmdbuf,
            impl.timestamp_writes.query_set,
            impl.timestamp_writes.end_of_pass_write_index,
            loc = loc,
        )
    }

    // Swapchain images leave the pass in the attachment layout; transition them
    // to PRESENT in a buffer that executes after it.
    for i in 0 ..< impl.present_count {
        vk_record_transition_texture(
            device_impl,
            cmdbuf.current_cmdbuf,
            impl.present_textures[i],
            nil,
            {.Color_Target},
            TEXTURE_USES_PRESENT,
            true,
            loc,
        )
    }

    // Close the pass buffer; the transit buffer runs immediately before it.
    ensure(cmdbuf.isolated_cmdbuf != {}, "render pass buffer not isolated", loc)
    vk_check(device_impl.fp.EndCommandBuffer(cmdbuf.isolated_cmdbuf), loc = loc)
    cmdbuf.current_cmdbuf = {}

    transit := vk_command_buffer_allocate_recording(device_impl, cmdbuf, loc)
    cmdbuf.current_cmdbuf = transit

    // Surfaces discarded earlier in this recording and read by this pass need a
    // repair clear before the pass starts. Emitting it into the transit buffer
    // updates the transcript state, so the folded pass transitions start from
    // COPY_DST and follow the clear.
    vk_render_pass_flush_discard_fixups(impl, device_impl, cmdbuf, loc)

    vk_command_buffer_fold_usage_scope(cmdbuf, &cmdbuf.pass_scope, loc)

    clear(&cmdbuf.pass_buffer_transitions)
    append(&cmdbuf.pass_buffer_transitions, ..cmdbuf.tracker.buffers.temp[:])
    buffer_tracker_clear_pending(&cmdbuf.tracker.buffers)

    clear(&cmdbuf.pass_texture_transitions)
    append(&cmdbuf.pass_texture_transitions, ..cmdbuf.tracker.textures.temp[:])
    texture_tracker_clear_pending(&cmdbuf.tracker.textures)

    // The pass itself moves swapchain images to PRESENT, so record that
    // silently for later commands in this buffer. The device tracker is advanced
    // at submit, in submission order, from the buffer's end state.
    for i in 0 ..< impl.present_count {
        texture := impl.present_textures[i]
        texture_impl := vk_texture_get_impl(texture, loc)
        index := texture_impl.tracker_index

        texture_update(
            nil,
            &cmdbuf.tracker.textures.end,
            index,
            vk_tracked_texture(texture, texture_impl),
            texture_state_provider_single(TEXTURE_USES_PRESENT),
        )
    }

    vk_encode_query_resets(device_impl, transit, impl.used_queries[:impl.used_query_count], loc)
    vk_encode_barriers(
        device_impl,
        cmdbuf,
        cmdbuf.pass_texture_transitions[:],
        cmdbuf.pass_buffer_transitions[:],
        loc,
    )

    // Swapchain images are re-acquired each frame with undefined contents; the
    // only valid starting layout is UNDEFINED, so re-enter the attachment layout
    // explicitly regardless of what the tracker believes.
    for i in 0 ..< impl.present_count {
        vk_record_transition_texture(
            device_impl,
            transit,
            impl.present_textures[i],
            nil,
            TEXTURE_USES_UNINITIALIZED,
            {.Color_Target},
            false,
            loc,
        )
    }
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

    impl.is_rendering = false
    encoder_impl.is_rendering = false
}
