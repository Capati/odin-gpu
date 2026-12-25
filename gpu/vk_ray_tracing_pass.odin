#+build !js
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"

// Vendor
import vk "vendor:vulkan"

VK_Ray_Tracing_Pass_Handle :: distinct hm.Handle64

VK_Ray_Tracing_Pass_Impl :: struct {
    using base: _Ray_Tracing_Pass_Impl,

    // Recording-time caches; valid only while this pass is open.
    cached_encoder: ^VK_Command_Encoder_Impl,
    cached_cmdbuf:  ^VK_Command_Buffer_Impl,

    // Active pipeline and its layout. The pass holds one reference on the
    // pipeline while open so its layout stays alive across caller releases.
    layout:            Pipeline_Layout,
    bind_group_slots:  [MAX_BIND_GROUPS]VK_Bind_Group_Slot,
    bind_groups_dirty: bool,
    active_pipeline:   Ray_Tracing_Pipeline,
    is_ray_tracing:    bool,
    debug_group_depth: u32,
    is_invalid:        bool,
    handle:            VK_Ray_Tracing_Pass_Handle,
}

// Drops the pass's pipeline reference and cached layout. Safe when no
// pipeline was ever bound.
@(private = "file")
vk_ray_tracing_pass_clear_pipeline :: proc(
    impl: ^VK_Ray_Tracing_Pass_Impl,
    loc := #caller_location,
) {
    if impl.active_pipeline == {} {
        impl.layout = {}
        return
    }
    pipeline := impl.active_pipeline
    impl.active_pipeline = {}
    impl.layout = {}
    vk_ray_tracing_pipeline_release(pipeline, loc)
}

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
    usage_scope_clear(scope)
    declared: u32
    if pipeline_layout != {} {
        declared = vk_pipeline_layout_get_impl(pipeline_layout, loc).bind_group_layout_count
    }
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
                "conflicting buffer or texture usages in one trace rays call",
                loc,
            )
            usage_scope_clear(scope)
            return false
        }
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
                "conflicting buffer or texture usages in one trace rays call",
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

    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
        return
    }
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "trace rays requires a ray tracing pipeline", loc)
        return
    }
    pipeline_impl = vk_ray_tracing_pipeline_get_impl(impl.active_pipeline, loc)
    if impl.bind_groups_dirty {
        if !vk_pipeline_bind_groups_validate(
            impl.device,
            pipeline_impl.layout,
            pipeline_impl.layout != {} ? vk_pipeline_layout_get_impl(pipeline_impl.layout, loc) : nil,
            impl.bind_group_slots[:],
            loc,
        ) {
            return
        }
        impl.bind_groups_dirty = false
    }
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
    vk_flush_bind_groups(
        device_impl,
        encoder_impl.cmdbuf,
        &impl.bind_group_slots,
        pipeline_impl.layout,
        pipeline_impl.layout != {} ? vk_pipeline_layout_get_impl(pipeline_impl.layout, loc) : nil,
        .RAY_TRACING_KHR,
        loc,
    )
    ok = true
    return
}

@(private = "file")
vk_ray_tracing_pass_sbt_barrier :: proc(
    device_impl: ^VK_Device_Impl,
    command_buffer: vk.CommandBuffer,
    pipeline_impl: ^VK_Ray_Tracing_Pipeline_Impl,
) {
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

@(private = "file")
vk_ray_tracing_pass_sbt_regions :: proc(
    pipeline_impl: ^VK_Ray_Tracing_Pipeline_Impl,
) -> (
    raygen: vk.StridedDeviceAddressRegionKHR,
    miss: vk.StridedDeviceAddressRegionKHR,
    hit: vk.StridedDeviceAddressRegionKHR,
    callable: vk.StridedDeviceAddressRegionKHR,
) {
    stride := vk.DeviceSize(pipeline_impl.sbt_stride)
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
    if pipeline_impl.intersection_group_count > 0 {
        hit = vk.StridedDeviceAddressRegionKHR {
            deviceAddress = pipeline_impl.sbt_address + vk.DeviceAddress(pipeline_impl.intersection_offset),
            stride        = stride,
            size          = stride * vk.DeviceSize(pipeline_impl.intersection_group_count),
        }
    }
    return
}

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
    if device_impl.fp.CmdTraceRaysKHR == nil {
        gpu_report_validation_error(impl.device, "Vulkan trace rays is unavailable", loc)
        return
    }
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
    total := u64(count_x) * u64(count_y) * u64(count_z)
    if total > u64(limits.max_ray_dispatch_count) {
        gpu_report_validation_error(
            impl.device,
            "trace rays count exceeds max_ray_dispatch_count",
            loc,
        )
        return
    }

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

vk_ray_tracing_pass_end :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    if ray_tracing_pass == {} {
        return
    }
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    encoder_impl := impl.cached_encoder
    device_impl := vk_device_get_impl(impl.device, loc)

    if impl.is_invalid {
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

    cmdbuf := encoder_impl.cmdbuf
    vk_command_buffer_fold_usage_scope(cmdbuf, &cmdbuf.pass_scope, loc)

    clear(&cmdbuf.pass_buffer_transitions)
    append(&cmdbuf.pass_buffer_transitions, ..cmdbuf.tracker.buffers.temp[:])
    buffer_tracker_clear_pending(&cmdbuf.tracker.buffers)

    clear(&cmdbuf.pass_texture_transitions)
    append(&cmdbuf.pass_texture_transitions, ..cmdbuf.tracker.textures.temp[:])
    texture_tracker_clear_pending(&cmdbuf.tracker.textures)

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

    impl.is_ray_tracing = false
    encoder_impl.is_ray_tracing = false
    vk_ray_tracing_pass_clear_pipeline(impl, loc)
}

vk_ray_tracing_pass_insert_debug_marker :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    if !impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "ray tracing pass has ended", loc)
    }
}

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
    impl.debug_group_depth += 1
}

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
    impl.debug_group_depth -= 1
}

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
    slot.assigned = true
    slot.bound_layout = {}
    slot.descriptor_set = bind_group_impl.descriptor_set.raw
    slot.group_impl = bind_group_impl
    slot.validated_layout = {}
    slot.init_actions_recorded = false
    impl.bind_groups_dirty = true
}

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

vk_ray_tracing_pass_get_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> string {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    return vk_label_get(&device_impl.labels, .Ray_Tracing_Pass, pack_handle(impl.handle))
}

vk_ray_tracing_pass_set_label :: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    label: string,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    vk_label_set(&device_impl.labels, .Ray_Tracing_Pass, pack_handle(impl.handle), label)
}

@(require_results)
vk_ray_tracing_pass_get_internal_impl :: #force_inline proc "contextless" (
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> ^_Ray_Tracing_Pass_Impl {
    return &vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc).base
}

@(require_results)
vk_ray_tracing_pass_get_impl :: #force_inline proc "contextless" (
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> ^VK_Ray_Tracing_Pass_Impl {
    device_impl := vk_device_get_impl(ray_tracing_pass.device, loc)
    return get_handle_impl(&device_impl.ray_tracing_passes, ray_tracing_pass.handle, loc)
}

vk_ray_tracing_pass_add_ref :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    add_ref(impl, loc)
}

vk_ray_tracing_pass_release :: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location) {
    impl := vk_ray_tracing_pass_get_impl(ray_tracing_pass, loc)
    if release_ref(impl, loc) {
        if impl.is_ray_tracing {
            encoder_impl := impl.cached_encoder
            impl.is_ray_tracing = false
            encoder_impl.is_ray_tracing = false
            encoder_impl.is_encoding = false
        }
        vk_ray_tracing_pass_clear_pipeline(impl, loc)
        vk_command_encoder_release(impl.encoder, loc)
        device_impl := vk_device_get_impl(impl.device, loc)
        vk_label_remove(&device_impl.labels, .Ray_Tracing_Pass, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.ray_tracing_passes, impl.handle)
    }
}
