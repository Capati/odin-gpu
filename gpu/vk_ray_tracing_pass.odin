#+build !js
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan ray tracing passes.

A pass owns an isolated command buffer for one ray dispatch, caches the active
ray tracing pipeline and bind group slots, and records the SBT barrier plus
usage transitions around each trace call. Ending the pass builds a transit
command buffer for pending resource transitions and appends it ahead of the
isolated pass buffer so barriers execute before traced work.
*/

/*
Handle identifying a ray tracing pass implementation in the device table.

The handle is distinct from other handle-map keys so a pass handle cannot be
mistaken for another resource type.
*/
VK_Ray_Tracing_Pass_Handle :: distinct hm.Handle64

/*
Recorded state for one open Vulkan ray tracing pass.

The pass keeps a reference on the active pipeline while open so its layout stays
alive across caller releases, caches the encoder and command buffer for the
current recording, and tracks bind group slots plus debug group depth.
*/
VK_Ray_Tracing_Pass_Impl :: struct {
    // Shared pass fields: device, allocator, encoder and reference count.
    using base: _Ray_Tracing_Pass_Impl,

    // Recording-time caches; valid only while this pass is open.
    // Encoder that owns the cached command buffer and pass scope.
    cached_encoder: ^VK_Command_Encoder_Impl,
    // Command-buffer implementation receiving pass commands.
    cached_cmdbuf:  ^VK_Command_Buffer_Impl,

    // Active pipeline and its layout. The pass holds one reference on the
    // pipeline while open so its layout stays alive across caller releases.
    // Layout of the active pipeline, cached for immediate and bind validation.
    layout:            Pipeline_Layout,
    // Bind group slots assigned to the pass.
    bind_group_slots:  [MAX_BIND_GROUPS]VK_Bind_Group_Slot,
    // Whether slots need validation against the active pipeline layout.
    bind_groups_dirty: bool,
    // Ray tracing pipeline currently bound to the pass.
    active_pipeline:   Ray_Tracing_Pipeline,
    // Whether the pass is open and accepting trace commands.
    is_ray_tracing:    bool,
    // Number of debug groups pushed and not yet popped.
    debug_group_depth: u32,
    // Set when validation failed; ending the pass reports the invalid state.
    is_invalid:        bool,
    // Key of this pass in the device's ray tracing pass table.
    handle:            VK_Ray_Tracing_Pass_Handle,
}

/*
Drops the pass's pipeline reference and cached layout.

Inputs:

- `impl`: Ray tracing pass implementation to reset.

Note:

- Safe when no pipeline was ever bound.
- Private file helper used by pass end and release.
*/
@(private = "file")
vk_ray_tracing_pass_clear_pipeline :: proc(
    impl: ^VK_Ray_Tracing_Pass_Impl,
    loc := #caller_location,
) {
    // Nothing to release when no pipeline was ever bound.
    if impl.active_pipeline == {} {
        impl.layout = {}
        return
    }
    // Drop both cached fields before releasing the retained pipeline.
    pipeline := impl.active_pipeline
    impl.active_pipeline = {}
    impl.layout = {}
    vk_ray_tracing_pipeline_release(pipeline, loc)
}

/*
Merges the resources used by one trace call into the command buffer's pass
scope.

Inputs:

- `impl`: Ray tracing pass whose assigned bind group slots and init actions are
  folded into the scope.
- `encoder_impl`: Command encoder receiving the merged usage and init records.
- `pipeline_layout`: Layout of the active pipeline; its group count limits which
  slots are merged.
- `indirect_buffer`: Optional indirect dispatch buffer to add to the scope.
- `indirect_offset`: Byte offset of the indirect command in `indirect_buffer`.
- `indirect_bytes`: Byte length of the indirect command.

Returns:

- `true` when every binding and the optional indirect buffer merged without
  conflicting usages.
- `false` when a usage conflict was reported and the scope was cleared.

Note:

- Only assigned slots inside the pipeline layout's declared group count are
  merged.
- Each slot's init actions are recorded once, when the slot is first used.
- Private file helper used by trace preparation.
*/
@(private = "file")
vk_ray_tracing_pass_merge_usage :: proc(
    impl: ^VK_Ray_Tracing_Pass_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    pipeline_layout: Pipeline_Layout,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    indirect_bytes: u64,
    loc := #caller_location,
) -> bool {
    scope := &encoder_impl.cmdbuf.pass_scope
    // Start each trace call with a clean per-call usage scope.
    usage_scope_clear(scope)
    declared: u32
    if pipeline_layout != {} {
        declared = vk_pipeline_layout_get_impl(pipeline_layout, loc).bind_group_layout_count
    }
    for &slot, index in impl.bind_group_slots {
        // Skip unassigned slots and groups outside the active layout.
        if !slot.assigned || u32(index) >= declared {
            continue
        }
        // Use the cached group impl when available; fall back to table lookup.
        group_impl := slot.group_impl
        if group_impl == nil {
            group_impl = vk_bind_group_get_impl(slot.group, loc)
        }
        conflict: Usage_Conflict
        if !usage_scope_merge_bind_group(scope, &group_impl.used, &conflict) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages in one trace rays call",
                loc,
            )
            usage_scope_clear(scope)
            return false
        }
        // Record a slot's init actions once, on its first use in this pass.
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
    // Indirect dispatch reads the command buffer as well as tracing rays.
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
                "conflicting buffer or texture usages in one trace rays call",
                loc,
            )
            usage_scope_clear(scope)
            return false
        }
    }
    // Fold this call's usage into the command-buffer transcript.
    vk_command_buffer_fold_usage_scope(encoder_impl.cmdbuf, scope, loc)
    // Record the indirect command byte range as a shader read need.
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
Validates and prepares the active pass for one trace call.

Inputs:

- `impl`: Ray tracing pass being prepared.
- `indirect_buffer`: Optional indirect dispatch buffer, or `{}` for direct
  tracing.
- `indirect_offset`: Byte offset of the indirect command in the buffer.
- `indirect_bytes`: Byte length of the indirect command.

Returns:

- `pipeline_impl`: Implementation of the active ray tracing pipeline, when
  `ok` is true.
- `encoder_impl`: Cached command encoder implementation, when `ok` is true.
- `device_impl`: Vulkan device implementation used for recording, when `ok` is
  true.
- `ok`: `true` when the pass is open and ready to record a trace call; `false`
  after reporting a validation error.

Note:

- Dirty bind group slots are validated against the active pipeline layout
  before use.
- Usage scopes are per trace call, so pending transitions and bind groups are
  flushed before the caller records the dispatch.
- Private file helper.
*/
@(private = "file")
vk_ray_tracing_pass_prepare_trace :: proc(
    impl: ^VK_Ray_Tracing_Pass_Impl,
    indirect_buffer: Buffer = {},
    indirect_offset: u64 = 0,
    indirect_bytes: u64 = 0,
    loc := #caller_location,
) -> (
    pipeline_impl: ^VK_Ray_Tracing_Pipeline_Impl,
    encoder_impl: ^VK_Command_Encoder_Impl,
    device_impl: ^VK_Device_Impl,
    ok: bool,
) {
    encoder_impl = impl.cached_encoder
    device_impl = vk_device_get_impl(impl.device, loc)

    // Tracing requires an open pass with a bound pipeline.
    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "trace rays requires a ray tracing pipeline", loc)
        return
    }
    pipeline_impl = vk_ray_tracing_pipeline_get_impl(impl.active_pipeline, loc)
    // Resolve the active layout once for bind-group validation and flushing.
    layout_impl: ^VK_Pipeline_Layout_Impl
    if pipeline_impl.layout != {} {
        layout_impl = vk_pipeline_layout_get_impl(pipeline_impl.layout, loc)
    }
    // Validate dirty bind group slots against the active pipeline before use.
    if impl.bind_groups_dirty {
        if !vk_pipeline_bind_groups_validate(
            impl.device,
            pipeline_impl.layout,
            layout_impl,
            impl.bind_group_slots[:],
            loc,
        ) {
            return
        }
        impl.bind_groups_dirty = false
    }
    // Merge this call's bindings and optional indirect read into the scope.
    if !vk_ray_tracing_pass_merge_usage(
        impl,
        encoder_impl,
        pipeline_impl.layout,
        indirect_buffer,
        indirect_offset,
        indirect_bytes,
        loc,
    ) {
        return
    }
    // Ray tracing usage scopes are per trace call, like compute dispatches.
    // Flush this call's transitions before recording it.
    vk_flush_pending_transitions(device_impl, encoder_impl.cmdbuf, loc)
    // Bind every slot not yet bound against the active pipeline layout.
    vk_flush_bind_groups(
        device_impl,
        encoder_impl.cmdbuf,
        &impl.bind_group_slots,
        pipeline_impl.layout,
        layout_impl,
        .RAY_TRACING_KHR,
        loc,
    )
    ok = true
    return
}

/*
Records the host-write to ray-tracing-read barrier for the pipeline SBT buffer.

Inputs:

- `device_impl`: Device that owns the pipeline and records the barrier.
- `command_buffer`: Command buffer receiving the barrier.
- `pipeline_impl`: Pipeline whose shader binding table buffer is made visible.

Note:

- The barrier covers the whole SBT buffer and orders host writes before the
  ray tracing shader stage reads it.
- Private file helper; callers record it immediately before each trace command.
*/
@(private = "file")
vk_ray_tracing_pass_sbt_barrier :: proc(
    device_impl: ^VK_Device_Impl,
    command_buffer: vk.CommandBuffer,
    pipeline_impl: ^VK_Ray_Tracing_Pipeline_Impl,
) {
    // Make host-written SBT entries visible to the ray tracing shader stage.
    barrier := vk.BufferMemoryBarrier {
        sType               = .BUFFER_MEMORY_BARRIER,
        srcAccessMask       = {.HOST_WRITE},
        dstAccessMask       = {.SHADER_READ},
        srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
        buffer              = pipeline_impl.sbt.buffer,
        offset              = 0,
        size                = vk.DeviceSize(vk.WHOLE_SIZE),
    }
    device_impl.fp.CmdPipelineBarrier(
        command_buffer,
        {.HOST},
        {.RAY_TRACING_SHADER_KHR},
        {},
        0,
        nil,
        1,
        &barrier,
        0,
        nil,
    )
}

/*
Builds the four shader binding table address regions for a trace command.

Inputs:

- `pipeline_impl`: Pipeline whose SBT base address, offsets and stride are used.

Returns:

- `raygen`: Ray-generation region covering one entry.
- `miss`: Miss-shader region covering one entry.
- `hit`: Hit-group region covering `intersection_group_count` entries, or zeroed
  when the pipeline has no intersection groups.
- `callable`: Callable-shader region, currently left zeroed because WebGPU does
  not expose callable shaders.

Note:

- Erased regions are represented by zero addresses/sizes as Vulkan expects.
- Private file helper.
*/
@(private = "file")
vk_ray_tracing_pass_sbt_regions :: proc(
    pipeline_impl: ^VK_Ray_Tracing_Pipeline_Impl,
) -> (
    raygen: vk.StridedDeviceAddressRegionKHR,
    miss: vk.StridedDeviceAddressRegionKHR,
    hit: vk.StridedDeviceAddressRegionKHR,
    callable: vk.StridedDeviceAddressRegionKHR,
) {
    // Each region uses the pipeline's uniform SBT stride.
    stride := vk.DeviceSize(pipeline_impl.sbt_stride)
    // Ray-generation and miss regions each cover one shader entry.
    raygen = vk.StridedDeviceAddressRegionKHR {
        deviceAddress = pipeline_impl.sbt_address,
        stride        = stride,
        size          = stride,
    }
    miss = vk.StridedDeviceAddressRegionKHR {
        deviceAddress = pipeline_impl.sbt_address + vk.DeviceAddress(pipeline_impl.miss_offset),
        stride        = stride,
        size          = stride,
    }
    // Hit groups span every intersection group; callable stays zeroed.
    if pipeline_impl.intersection_group_count > 0 {
        hit_address :=
            pipeline_impl.sbt_address +
            vk.DeviceAddress(pipeline_impl.intersection_offset)
        hit = vk.StridedDeviceAddressRegionKHR {
            deviceAddress = hit_address,
            stride        = stride,
            size          = stride * vk.DeviceSize(pipeline_impl.intersection_group_count),
        }
    }
    return
}

/*
Records a direct `trace_rays` dispatch for the pass.

Inputs:

- `ray_tracing_pass`: Open ray tracing pass to record into.
- `count_x`: Ray dispatch width in workgroups.
- `count_y`: Ray dispatch height in workgroups.
- `count_z`: Ray dispatch depth in workgroups.

Note:

- The active pipeline must be bound; trace preparation validates pass state,
  bind groups and usage, then flushes pending transitions.
- Dimensions are checked against the device's compute workgroup limits, and the
  total ray count must fit `max_ray_dispatch_count`.
- The SBT buffer barrier is recorded before `CmdTraceRaysKHR`.
*/
vk_ray_tracing_pass_trace_rays :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    count_x: u32,
    count_y: u32,
    count_z: u32,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    pipeline_impl, encoder_impl, device_impl, ok := vk_ray_tracing_pass_prepare_trace(
        impl,
        {},
        0,
        0,
        loc,
    )
    if !ok {
        return
    }
    // Direct trace commands need the KHR entry point loaded.
    if device_impl.fp.CmdTraceRaysKHR == nil {
        gpu_report_validation_error(impl.device, "Vulkan trace rays is unavailable", loc)
        return
    }
    // Enforce WebGPU's per-dimension and total ray dispatch limits.
    limits := _device_get_internal_impl(impl.device, loc).limits
    per_dimension_x :=
        u64(limits.max_compute_workgroup_size_x) * u64(limits.max_compute_workgroups_per_dimension)
    per_dimension_y :=
        u64(limits.max_compute_workgroup_size_y) * u64(limits.max_compute_workgroups_per_dimension)
    per_dimension_z :=
        u64(limits.max_compute_workgroup_size_z) * u64(limits.max_compute_workgroups_per_dimension)
    if u64(count_x) > per_dimension_x ||
       u64(count_y) > per_dimension_y ||
       u64(count_z) > per_dimension_z {
        gpu_report_validation_error(
            impl.device,
            "trace rays dimensions exceed the per-dimension limit",
            loc,
        )
        return
    }
    max_dispatch := u64(limits.max_ray_dispatch_count)
    total_xy := u64(count_x) * u64(count_y)
    // Check the product with division first so the u64 multiply cannot wrap
    // past the dispatch limit.
    over_dispatch_limit :=
        count_z != 0 && total_xy > max_dispatch / u64(count_z)
    total := over_dispatch_limit ? max_dispatch + 1 : total_xy * u64(count_z)
    if over_dispatch_limit || total > max_dispatch {
        gpu_report_validation_error(
            impl.device,
            "trace rays count exceeds max_ray_dispatch_count",
            loc,
        )
        return
    }

    // Make the SBT visible, then record the direct trace dispatch.
    raygen, miss, hit, callable := vk_ray_tracing_pass_sbt_regions(pipeline_impl)
    command_buffer := encoder_impl.cmdbuf.current_cmdbuf
    vk_ray_tracing_pass_sbt_barrier(device_impl, command_buffer, pipeline_impl)
    device_impl.fp.CmdTraceRaysKHR(
        command_buffer,
        &raygen,
        &miss,
        &hit,
        &callable,
        count_x,
        count_y,
        count_z,
    )
}

/*
Records an indirect `trace_rays_indirect` dispatch for the pass.

Inputs:

- `ray_tracing_pass`: Open ray tracing pass to record into.
- `indirect_buffer`: Buffer containing a `vk.TraceRaysIndirectCommandKHR`.
- `indirect_offset`: Byte offset of the indirect command in the buffer.

Note:

- Requires the device's `rayTracingPipelineTraceRaysIndirect` feature and a
  non-zero buffer device address.
- The indirect buffer and offset are validated before the trace call is
  prepared, and the indirect read is merged into the pass usage scope.
- The SBT buffer barrier is recorded before the indirect trace command.
*/
vk_ray_tracing_pass_trace_rays_indirect :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Validate the indirect buffer before merging its usage: a bad handle must
    // not be resolved by the tracker. Ended/empty passes fall through to
    // `prepare_trace` so they report the pass-level error.
    if impl.is_ray_tracing && impl.active_pipeline != {} {
        if device_impl.fp.CmdTraceRaysIndirectKHR == nil {
            gpu_report_validation_error(
                impl.device,
                "Vulkan indirect trace rays is unavailable",
                loc,
            )
            return
        }
        adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
        probe, probe_ok := adapter_impl.vk_features.ray_tracing_pipeline.?
        if !probe_ok || !bool(probe.rayTracingPipelineTraceRaysIndirect) {
            gpu_report_validation_error(
                impl.device,
                "indirect trace rays requires rayTracingPipelineTraceRaysIndirect",
                loc,
            )
            return
        }
        // The indirect command must fit in a buffer with shader-device-address
        // access before its usage is merged.
        if !vk_indirect_binding_validate(
            impl.device,
            device_impl,
            indirect_buffer,
            indirect_offset,
            size_of(vk.TraceRaysIndirectCommandKHR),
            loc,
        ) {
            return
        }
    }

    pipeline_impl, encoder_impl, _, ok := vk_ray_tracing_pass_prepare_trace(
        impl,
        indirect_buffer,
        indirect_offset,
        size_of(vk.TraceRaysIndirectCommandKHR),
        loc,
    )
    if !ok {
        return
    }
    raygen, miss, hit, callable := vk_ray_tracing_pass_sbt_regions(pipeline_impl)
    // Resolve the indirect command's device address and add the byte offset.
    buffer_impl := vk_buffer_get_impl(indirect_buffer, loc)
    indirect_address := vk_accel_buffer_device_address(device_impl, buffer_impl.vk_buffer)
    if indirect_address == 0 {
        gpu_report_validation_error(
            impl.device,
            "indirect trace rays buffer has no device address",
            loc,
        )
        return
    }
    // Make the SBT visible, then record the indirect trace dispatch.
    command_buffer := encoder_impl.cmdbuf.current_cmdbuf
    vk_ray_tracing_pass_sbt_barrier(device_impl, command_buffer, pipeline_impl)
    device_impl.fp.CmdTraceRaysIndirectKHR(
        command_buffer,
        &raygen,
        &miss,
        &hit,
        &callable,
        indirect_address + vk.DeviceAddress(indirect_offset),
    )
}

/*
Ends the ray tracing pass and wraps its isolated command buffer with barriers.

Inputs:

- `ray_tracing_pass`: Pass handle to end; an empty handle is ignored.

Note:

- Folds the pass usage scope into the command buffer, moves pending buffer and
  texture transitions into pass transition lists, and ends the isolated command
  buffer.
- Records a transit command buffer containing the pass transitions and appends
  it ahead of the isolated pass buffer so barriers execute before traced work.
- Unpopped debug groups report a validation error and mark the encoder invalid.
- Clears the active pipeline reference and resets the pass flags.
*/
vk_ray_tracing_pass_end :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    if ray_tracing_pass == {} {
        return
    }
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if impl.is_invalid {
        // An invalid pass poisons the encoder but still clears pass state.
        gpu_report_validation_error(impl.device, "ending an invalid ray tracing pass", loc)
        encoder_impl.invalid = true
        impl.is_ray_tracing = false
        encoder_impl.is_ray_tracing = false
        vk_ray_tracing_pass_clear_pipeline(impl, loc)
        return
    }
    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
        vk_ray_tracing_pass_clear_pipeline(impl, loc)
        return
    }

    // Fold the pass usage into the transcript before wrapping the isolated commands.
    cmdbuf := encoder_impl.cmdbuf
    vk_command_buffer_fold_usage_scope(cmdbuf, &cmdbuf.pass_scope, loc)

    // Move pending tracker transitions into pass transition lists and reset the
    // tracker's pending state.
    clear(&cmdbuf.pass_buffer_transitions)
    append(&cmdbuf.pass_buffer_transitions, ..cmdbuf.tracker.buffers.temp[:])
    buffer_tracker_clear_pending(&cmdbuf.tracker.buffers)

    clear(&cmdbuf.pass_texture_transitions)
    append(&cmdbuf.pass_texture_transitions, ..cmdbuf.tracker.textures.temp[:])
    texture_tracker_clear_pending(&cmdbuf.tracker.textures)

    // Close the isolated pass buffer, then build a transit buffer with barriers.
    ensure(cmdbuf.isolated_cmdbuf != {}, "ray tracing pass buffer not isolated", loc)
    vk_check(device_impl.fp.EndCommandBuffer(cmdbuf.isolated_cmdbuf), loc = loc)
    cmdbuf.current_cmdbuf = {}

    transit := vk_command_buffer_allocate_recording(device_impl, cmdbuf, loc)
    cmdbuf.current_cmdbuf = transit
    vk_encode_barriers(
        device_impl,
        cmdbuf,
        cmdbuf.pass_texture_transitions[:],
        cmdbuf.pass_buffer_transitions[:],
        loc,
    )
    vk_check(device_impl.fp.EndCommandBuffer(transit), loc = loc)
    // Transit runs before the isolated work; then open a fresh buffer for the
    // encoder's remaining commands.
    append(&cmdbuf.command_buffers, transit)
    append(&cmdbuf.command_buffers, cmdbuf.isolated_cmdbuf)
    cmdbuf.isolated_cmdbuf = {}

    cmdbuf.current_cmdbuf = vk_command_buffer_allocate_recording(device_impl, cmdbuf, loc)

    // Leaving debug groups open invalidates the encoder after reporting it.
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the pass ended",
            loc,
        )
        impl.debug_group_depth = 0
        encoder_impl.invalid = true
    }

    // Mark the pass closed and release its active pipeline reference.
    impl.is_ray_tracing = false
    encoder_impl.is_ray_tracing = false
    vk_ray_tracing_pass_clear_pipeline(impl, loc)
}

/*
Validates an insert-debug-marker call on an open pass.

Inputs:

- `ray_tracing_pass`: Pass receiving the marker.
- `marker_label`: Marker label requested by the caller.

Note:

- This backend does not emit a Vulkan debug marker from this hook; it only
  rejects calls after the pass has ended.
*/
vk_ray_tracing_pass_insert_debug_marker :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    // Only reject calls after the pass has ended; no marker is emitted here.
    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
    }
}

/*
Pushes one debug group on an open pass.

Inputs:

- `ray_tracing_pass`: Pass receiving the debug group.
- `group_label`: Label requested for the debug group.

Note:

- Only tracks nesting depth for end-of-pass validation; no Vulkan debug marker
  is emitted here.
- A closed pass reports a validation error and leaves the depth unchanged.
*/
vk_ray_tracing_pass_push_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_label: string,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
        return
    }
    // Track nesting so `end` can reject an unpopped stack.
    impl.debug_group_depth += 1
}

/*
Pops one debug group from an open pass.

Inputs:

- `ray_tracing_pass`: Pass whose debug group stack is popped.

Note:

- Popping an empty stack reports a validation error and marks the pass invalid.
- A closed pass reports a validation error and leaves the stack unchanged.
*/
vk_ray_tracing_pass_pop_debug_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
        return
    }
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.is_invalid = true
        return
    }
    // Pop one tracked debug group.
    impl.debug_group_depth -= 1
}

/*
Assigns a bind group slot on an open ray tracing pass.

Inputs:

- `ray_tracing_pass`: Pass receiving the binding.
- `group_index`: Bind group slot index.
- `group`: Bind group to assign, or `{}` to clear the slot.
- `dynamic_offsets`: Caller dynamic offsets, copied into command-buffer storage.

Note:

- Dynamic offsets are validated against the group and copied into the command
  buffer arena so later deferred binds read live values.
- Assigning a non-empty group retains it in the encoder's bind-group tracker;
  an empty group clears the slot and marks bindings dirty.
- Cached layout and validation state is reset when a slot changes.
*/
vk_ray_tracing_pass_set_bind_group :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    encoder_impl := impl.cached_encoder

    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
        return
    }
    device_impl := vk_device_get_impl(impl.device, loc)
    // Validate the group handle, slot range and dynamic offset count.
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
    // Clearing a slot drops any assignment and forces revalidation.
    if group == {} {
        impl.bind_group_slots[group_index] = {}
        impl.bind_groups_dirty = true
        return
    }
    // Retain the group once in the encoder's tracker so it stays alive.
    if _, inserted := stateless_tracker_insert_single(
        &encoder_impl.cmdbuf.tracker.bind_groups,
        group,
    ); inserted {
        vk_bind_group_add_ref(group, loc)
    }
    slot := &impl.bind_group_slots[group_index]
    slot.group = group
    // Copy caller-owned offsets into command-buffer storage so the deferred
    // bind flush reads live values even after the caller drops its slice.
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
    // Reset layout validation and init tracking for the newly assigned group.
    slot.assigned = true
    slot.bound_layout = {}
    slot.descriptor_set = bind_group_impl.descriptor_set.raw
    slot.group_impl = bind_group_impl
    slot.validated_layout = {}
    slot.init_actions_recorded = false
    impl.bind_groups_dirty = true
}

/*
Pushes immediate data for the active ray tracing pipeline.

Inputs:

- `ray_tracing_pass`: Pass receiving the immediate data.
- `offset`: Byte offset inside the pipeline layout's immediate range.
- `data`: Pointer to the source bytes.
- `size`: Number of bytes to push.

Note:

- Requires an active pipeline with a non-empty pipeline layout.
- Offset and size must be multiples of `IMMEDIATE_DATA_ALIGNMENT`, the range
  must fit the layout's immediate size, and `data` must be non-null when
  `size > 0`.
- A zero-size push is a no-op.
*/
vk_ray_tracing_pass_set_immediates :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)
    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
        return
    }
    // Immediates require an active pipeline and a non-empty layout.
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no ray tracing pipeline is set", loc)
        return
    }
    if impl.layout == {} {
        gpu_report_validation_error(
            impl.device,
            "ray tracing pipeline has no pipeline layout",
            loc,
        )
        return
    }
    layout_impl := vk_pipeline_layout_get_impl(impl.layout, loc)
    // Vulkan requires immediate pushes to be aligned and inside the layout.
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
    // A zero-length push updates nothing; a non-empty push needs storage.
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
Binds a ray tracing pipeline to the open pass.

Inputs:

- `ray_tracing_pass`: Pass receiving the pipeline.
- `pipeline`: Live ray tracing pipeline belonging to the same device.

Note:

- The handle must resolve to a live pipeline on this device; otherwise a
  validation error is reported.
- Retains a reference on the active pipeline while the pass is open so its
  layout stays alive across caller releases, releasing the previous pipeline
  when the binding changes.
- Marks bind group slots dirty so the next trace validates them against the
  new layout.
*/
vk_ray_tracing_pass_set_pipeline :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)
    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
        return
    }
    pipeline_impl: ^VK_Ray_Tracing_Pipeline_Impl
    // Resolve the pipeline through its device table without panicking on stale
    // handles; empty pipelines are rejected below.
    if pipeline != {} {
        pipeline_device := vk_device_get_impl(pipeline.device, loc)
        pipeline_impl = dhm_get_if_valid(
            &pipeline_device.ray_tracing_pipelines,
            unpack_handle(VK_Ray_Tracing_Pipeline_Handle, pipeline.handle),
        )
    }
    if pipeline_impl == nil {
        gpu_report_validation_error(
            impl.device,
            "set pipeline is not a live ray tracing pipeline",
            loc,
        )
        return
    }
    if pipeline_impl.device != impl.device {
        gpu_report_validation_error(impl.device, "set pipeline belongs to another device", loc)
        return
    }
    // Bind the Vulkan pipeline for subsequent trace commands.
    device_impl.fp.CmdBindPipeline(
        encoder_impl.cmdbuf.current_cmdbuf,
        .RAY_TRACING_KHR,
        pipeline_impl.vk_pipeline,
    )
    // Keep a reference on the active pipeline for the pass so its layout
    // survives caller releases until recording finishes.
    if impl.active_pipeline != pipeline {
        vk_ray_tracing_pipeline_add_ref(pipeline, loc)
        if impl.active_pipeline != {} {
            vk_ray_tracing_pipeline_release(impl.active_pipeline, loc)
        }
        impl.active_pipeline = pipeline
    }
    impl.layout = pipeline_impl.layout
    impl.bind_groups_dirty = true
}

/*
Returns the pass's debug label.

Inputs:

- `ray_tracing_pass`: Pass whose label is queried.

Returns:

- The stored label string from the device label store.
*/
vk_ray_tracing_pass_get_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> string {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Labels live in the device label store keyed by the pass handle.
    return vk_label_get(&device_impl.labels, .Ray_Tracing_Pass, pack_handle(impl.handle))
}

/*
Replaces the pass's debug label.

Inputs:

- `ray_tracing_pass`: Pass whose label is updated.
- `label`: New debug label text.
*/
vk_ray_tracing_pass_set_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    label: string,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Store the label under the pass handle in the device label store.
    vk_label_set(&device_impl.labels, .Ray_Tracing_Pass, pack_handle(impl.handle), label)
}

/*
Returns the generic `_Ray_Tracing_Pass_Impl` portion of a pass.

Inputs:

- `ray_tracing_pass`: Pass handle to resolve.

Returns:

- Pointer to the shared base implementation.

Note:

- Panics when the handle is empty or stale through
  `vk_ray_tracing_pass_get_impl`.
*/
@(require_results)
vk_ray_tracing_pass_get_internal_impl :: #force_inline proc "contextless" (
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> ^_Ray_Tracing_Pass_Impl {
    return &vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc).base
}

/*
Resolves a pass handle to its Vulkan implementation.

Inputs:

- `ray_tracing_pass`: Pass handle to look up in its device table.

Returns:

- Pointer to the live `VK_Ray_Tracing_Pass_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
vk_ray_tracing_pass_get_impl :: #force_inline proc "contextless" (
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> ^VK_Ray_Tracing_Pass_Impl {
    // Resolve through the owning device's ray tracing pass table.
    device_impl := vk_device_get_impl(ray_tracing_pass.device, loc)
    return get_handle_impl(&device_impl.ray_tracing_passes, ray_tracing_pass.handle, loc)
}

/*
Increments the pass's reference count.

Inputs:

- `ray_tracing_pass`: Pass to retain.

Note:

- Balance with `vk_ray_tracing_pass_release`.
*/
vk_ray_tracing_pass_add_ref :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    // Retain the pass implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a ray tracing pass.

Inputs:

- `ray_tracing_pass`: Pass handle whose reference is dropped.

Note:

- The last reference tears down active recording state, clears the pipeline
  reference, releases the owned command encoder, removes the label and retires
  the device table entry.
- If the pass was still open, encoder pass flags are cleared so the encoder can
  be released cleanly.
*/
vk_ray_tracing_pass_release :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    if release_ref(impl, loc) {
        // If the pass is still open, clear encoder flags so it can be released.
        if impl.is_ray_tracing {
            encoder_impl := impl.cached_encoder
            impl.is_ray_tracing = false
            encoder_impl.is_ray_tracing = false
            encoder_impl.is_encoding = false
        }
        // Drop the active pipeline reference and the owned command encoder.
        vk_ray_tracing_pass_clear_pipeline(impl, loc)
        vk_command_encoder_release(impl.encoder, loc)
        device_impl := vk_device_get_impl(impl.device, loc)
        // Retire the label and table entry after releasing the encoder.
        vk_label_remove(&device_impl.labels, .Ray_Tracing_Pass, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.ray_tracing_passes, impl.handle)
    }
}
