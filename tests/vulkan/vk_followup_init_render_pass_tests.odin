#+build !js
package vulkan_tests

// Core
import "core:strings"
import "core:testing"

// Vendor
import vk "vendor:vulkan"

// Local
import gpu "../../gpu"
import vma "../../gpu/lib/vma"

/*
Regression tests for the Vulkan init-action and render-pass follow-ups: failed
clears must be observable, texture/buffer init actions must keep recording
order, query-use overflow must report validation instead of panicking, and
aspect-specific depth/stencil views must only touch the selected aspect.
*/

@(private = "file")
vk_followup_expect_validation :: proc(t: ^testing.T, device: gpu.Device, needle: string) {
    popped := vk_test_pop_error_scope(device)
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    if popped.type != .Validation {
        return
    }
    message := vk_test_pop_error_message(&popped)
    testing.expectf(
        t,
        strings.contains(message, needle),
        "expected validation error containing %s, got: %s",
        needle,
        message,
    )
}

@(private = "file")
vk_followup_expect_clean :: proc(t: ^testing.T, device: gpu.Device) {
    popped := vk_test_pop_error_scope(device)
    testing.expectf(
        t,
        popped.type == .No_Error,
        "unexpected %v error: %s",
        popped.type,
        vk_test_pop_error_message(&popped),
    )
}

@(private = "file")
vk_followup_make_device :: proc(
    required_features: []gpu.Feature_Name,
) -> (
    fixture: VK_Test_Fixture,
    ok: bool,
) {
    fixture.instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if fixture.instance == nil {
        return
    }
    fixture.adapter = gpu.instance_create_adapter(fixture.instance, {})
    if fixture.adapter == {} {
        gpu.instance_release(fixture.instance)
        fixture = {}
        return
    }
    if !gpu.adapter_has_features(fixture.adapter, required_features) {
        gpu.adapter_release(fixture.adapter)
        gpu.instance_release(fixture.instance)
        fixture = {}
        return
    }
    fixture.device = gpu.adapter_create_device(fixture.adapter, {
        required_features              = required_features,
        required_limits                = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {callback = vk_test_swallow_error},
    })
    if fixture.device == nil {
        gpu.adapter_release(fixture.adapter)
        gpu.instance_release(fixture.instance)
        fixture = {}
        return
    }
    ok = true
    return
}

@(private = "file")
vk_followup_fail_create_buffer :: proc "system" (
    device: vk.Device,
    create_info: ^vk.BufferCreateInfo,
    allocator: ^vk.AllocationCallbacks,
    buffer: ^vk.Buffer,
) -> vk.Result {
    return .ERROR_OUT_OF_DEVICE_MEMORY
}

@(private = "file")
VK_Followup_Zero_Failure :: struct {
    installed:           bool,
    device_impl:         ^gpu.VK_Device_Impl,
    saved_vma_allocator: vma.Allocator,
    failing_allocator:   vma.Allocator,
    saved_create_buffer: vk.ProcCreateBuffer,
}

@(private = "file")
vk_followup_zero_failure_install :: proc(
    t: ^testing.T,
    fixture: VK_Test_Fixture,
    device_impl: ^gpu.VK_Device_Impl,
) -> VK_Followup_Zero_Failure {
    guard := VK_Followup_Zero_Failure {
        device_impl = device_impl,
    }
    when gpu.USE_VMA {
        funcs := vma.create_device_vulkan_functions(device_impl.fp)
        funcs.CreateBuffer = vk_followup_fail_create_buffer
        instance_impl := gpu.vk_instance_get_impl(fixture.instance)
        adapter_impl := gpu.vk_adapter_get_impl(fixture.adapter)
        create_info := vma.AllocatorCreateInfo {
            instance         = instance_impl.vk_instance,
            physicalDevice   = adapter_impl.vk_physical_device,
            device           = device_impl.vk_device,
            pVulkanFunctions = &funcs,
            vulkanApiVersion = min(
                instance_impl.instance_version,
                adapter_impl.vk_properties.apiVersion,
            ),
        }
        res := vma.CreateAllocator(create_info, &guard.failing_allocator)
        if res != .SUCCESS {
            testing.expectf(t, false, "failed to create the failing VMA allocator: %v", res)
            return guard
        }
        guard.saved_vma_allocator = device_impl.vma_allocator
        device_impl.vma_allocator = guard.failing_allocator
    } else {
        guard.saved_create_buffer = device_impl.fp.CreateBuffer
        device_impl.fp.CreateBuffer = vk_followup_fail_create_buffer
    }
    guard.installed = true
    return guard
}

@(private = "file")
vk_followup_zero_failure_restore :: proc(guard: ^VK_Followup_Zero_Failure) {
    if !guard.installed {
        return
    }
    when gpu.USE_VMA {
        guard.device_impl.vma_allocator = guard.saved_vma_allocator
        vma.DestroyAllocator(guard.failing_allocator)
    } else {
        guard.device_impl.fp.CreateBuffer = guard.saved_create_buffer
    }
    guard.installed = false
}

@(private = "file")
VK_FOLLOWUP_OP_FILL :: u8(1)

@(private = "file")
VK_FOLLOWUP_OP_CLEAR_COLOR :: u8(2)

@(private = "file")
vk_followup_order_log: [8]u8

@(private = "file")
vk_followup_order_count: int

@(private = "file")
vk_followup_original_fill_buffer: vk.ProcCmdFillBuffer

@(private = "file")
vk_followup_original_clear_color: vk.ProcCmdClearColorImage

@(private = "file")
vk_followup_log_fill_buffer :: proc "system" (
    command_buffer: vk.CommandBuffer,
    dst_buffer: vk.Buffer,
    dst_offset: vk.DeviceSize,
    size: vk.DeviceSize,
    data: u32,
) {
    if vk_followup_order_count < len(vk_followup_order_log) {
        vk_followup_order_log[vk_followup_order_count] = VK_FOLLOWUP_OP_FILL
    }
    vk_followup_order_count += 1
    vk_followup_original_fill_buffer(command_buffer, dst_buffer, dst_offset, size, data)
}

@(private = "file")
vk_followup_log_clear_color :: proc "system" (
    command_buffer: vk.CommandBuffer,
    image: vk.Image,
    image_layout: vk.ImageLayout,
    color: ^vk.ClearColorValue,
    range_count: u32,
    ranges: [^]vk.ImageSubresourceRange,
) {
    if vk_followup_order_count < len(vk_followup_order_log) {
        vk_followup_order_log[vk_followup_order_count] = VK_FOLLOWUP_OP_CLEAR_COLOR
    }
    vk_followup_order_count += 1
    vk_followup_original_clear_color(
        command_buffer,
        image,
        image_layout,
        color,
        range_count,
        ranges,
    )
}

@(private = "file")
vk_followup_install_order_wrappers :: proc(device_impl: ^gpu.VK_Device_Impl) {
    vk_followup_order_count = 0
    vk_followup_original_fill_buffer = device_impl.fp.CmdFillBuffer
    vk_followup_original_clear_color = device_impl.fp.CmdClearColorImage
    device_impl.fp.CmdFillBuffer = vk_followup_log_fill_buffer
    device_impl.fp.CmdClearColorImage = vk_followup_log_clear_color
}

@(private = "file")
vk_followup_remove_order_wrappers :: proc(device_impl: ^gpu.VK_Device_Impl) {
    device_impl.fp.CmdFillBuffer = vk_followup_original_fill_buffer
    device_impl.fp.CmdClearColorImage = vk_followup_original_clear_color
}

@(test)
test_vk_followup_failed_texture_clear_does_not_initialize :: proc(t: ^testing.T) {
    fixture, ok := vk_followup_make_device([]gpu.Feature_Name{.Texture_Compression_BC})
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        format = .BC1RGBA_Unorm,
        usage = {.Copy_Src, .Copy_Dst},
    })
    if texture == {} {
        testing.expect(t, false, "failed to create the compressed texture")
        return
    }
    defer gpu.texture_release(texture)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    encoder_impl := gpu.vk_command_encoder_get_impl(encoder)
    texture_impl := gpu.vk_texture_get_impl(texture)
    range := gpu.Texture_Init_Range {
        mip_start   = 0,
        mip_end     = 1,
        layer_start = 0,
        layer_end   = 1,
    }

    guard := vk_followup_zero_failure_install(t, fixture, device_impl)
    gpu.device_push_error_scope(fixture.device, .Out_Of_Memory)
    gpu.command_encoder_clear_texture(encoder, texture, {aspect = .All})
    popped := vk_test_pop_error_scope(fixture.device)
    vk_followup_zero_failure_restore(&guard)

    testing.expect_value(t, popped.type, gpu.Error_Type.Out_Of_Memory)
    testing.expect_value(t, len(encoder_impl.cmdbuf.tracker.init_actions), 0)
    testing.expect_value(t, len(encoder_impl.cmdbuf.tracker.init_action_order), 0)
    testing.expect(
        t,
        !gpu.texture_init_tracker_check_is_initialized(&texture_impl.init, range),
        "a failed clear must not mark the range initialized",
    )

    // Once the zero buffer can be allocated the same clear succeeds and marks
    // the range initialized through the recorded action.
    gpu.command_encoder_clear_texture(encoder, texture, {aspect = .All})
    clear_buffer := gpu.vk_apply_pending_init_actions_at_submit(
        device_impl,
        encoder_impl.cmdbuf,
    )
    testing.expect(t, clear_buffer == {})
    testing.expect(
        t,
        gpu.texture_init_tracker_check_is_initialized(&texture_impl.init, range),
        "a successful clear should mark the range initialized",
    )
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf != {} {
        gpu.command_buffer_release(cmdbuf)
    }
}

@(test)
test_vk_followup_failed_submit_clear_keeps_texture_uninitialized :: proc(t: ^testing.T) {
    fixture, ok := vk_followup_make_device([]gpu.Feature_Name{.Texture_Compression_BC})
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        format = .BC1RGBA_Unorm,
        usage = {.Copy_Src, .Copy_Dst},
    })
    if texture == {} {
        testing.expect(t, false, "failed to create the compressed texture")
        return
    }
    defer gpu.texture_release(texture)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    encoder_impl := gpu.vk_command_encoder_get_impl(encoder)
    cmdbuf := encoder_impl.cmdbuf
    texture_impl := gpu.vk_texture_get_impl(texture)
    range := gpu.Texture_Init_Range {
        mip_start   = 0,
        mip_end     = 1,
        layer_start = 0,
        layer_end   = 1,
    }
    gpu.tracker_record_init(&cmdbuf.tracker, texture, range, .Needs_Initialized_Memory)

    guard := vk_followup_zero_failure_install(t, fixture, device_impl)
    gpu.device_push_error_scope(fixture.device, .Out_Of_Memory)
    _ = gpu.vk_apply_pending_init_actions_at_submit(device_impl, cmdbuf)
    popped := vk_test_pop_error_scope(fixture.device)
    vk_followup_zero_failure_restore(&guard)

    testing.expect_value(t, popped.type, gpu.Error_Type.Out_Of_Memory)
    testing.expect(
        t,
        !gpu.texture_init_tracker_check_is_initialized(&texture_impl.init, range),
        "a failed submit-time clear must leave the texture uninitialized",
    )
    testing.expect_value(t, len(cmdbuf.tracker.init_actions), 0)
    testing.expect_value(t, len(cmdbuf.tracker.init_action_order), 0)
}

@(test)
test_vk_followup_init_action_order_matches_recording :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        size = {width = 1, height = 1, depth_or_array_layers = 1},
        format = .RGBA8_Unorm,
        usage = {.Texture_Binding},
    })
    buffer := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Src, .Copy_Dst},
    })
    if texture == {} || buffer == {} {
        testing.expect(t, false, "failed to create the init resources")
        if texture != {} {
            gpu.texture_release(texture)
        }
        if buffer != {} {
            gpu.buffer_release(buffer)
        }
        return
    }
    defer gpu.texture_release(texture)
    defer gpu.buffer_release(buffer)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    encoder_impl := gpu.vk_command_encoder_get_impl(encoder)
    cmdbuf := encoder_impl.cmdbuf
    range := gpu.Texture_Init_Range {
        mip_start   = 0,
        mip_end     = 1,
        layer_start = 0,
        layer_end   = 1,
    }

    // Record a buffer action before a texture action; old apply code always
    // processed every texture action first.
    gpu.tracker_record_buffer_init(
        &cmdbuf.tracker,
        buffer,
        {start = 0, end = 16},
        .Needs_Initialized_Memory,
    )
    gpu.tracker_record_init(&cmdbuf.tracker, texture, range, .Needs_Initialized_Memory)

    vk_followup_install_order_wrappers(device_impl)
    defer vk_followup_remove_order_wrappers(device_impl)
    clear_buffer := gpu.vk_apply_pending_init_actions_at_submit(device_impl, cmdbuf)
    testing.expect(t, clear_buffer != {}, "the pending actions should record clears")
    testing.expect_value(t, vk_followup_order_count, 2)
    if vk_followup_order_count >= 2 {
        testing.expect_value(t, vk_followup_order_log[0], VK_FOLLOWUP_OP_FILL)
        testing.expect_value(t, vk_followup_order_log[1], VK_FOLLOWUP_OP_CLEAR_COLOR)
    }
}

@(test)
test_vk_followup_query_use_cap_reports_validation :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    impl := new(gpu.VK_Render_Pass_Impl, context.allocator)
    defer free(impl, context.allocator)
    impl.device = fixture.device
    for i in 0 ..< gpu.VK_RENDER_PASS_MAX_QUERY_USES {
        set := gpu.new_handle_packed(
            gpu.Query_Set,
            fixture.device,
            gpu.Handle_Packed(u64(i + 1)),
        )
        impl.used_queries[i] = gpu.Query_Set_Write {
            query_set = set,
            index     = u32(i),
        }
        impl.used_query_count += 1
    }
    extra := gpu.new_handle_packed(
        gpu.Query_Set,
        fixture.device,
        gpu.Handle_Packed(u64(100)),
    )

    gpu.device_push_error_scope(fixture.device, .Validation)
    added := gpu.vk_render_pass_track_query_use(impl, extra, 0)
    vk_followup_expect_validation(t, fixture.device, "too many query uses")
    testing.expect(t, !added, "the overflowing query use must be rejected")
    testing.expect_value(t, impl.used_query_count, u32(gpu.VK_RENDER_PASS_MAX_QUERY_USES))

    // A duplicate slot is still idempotent and reports no error.
    gpu.device_push_error_scope(fixture.device, .Validation)
    duplicate := gpu.vk_render_pass_track_query_use(
        impl,
        impl.used_queries[0].query_set,
        impl.used_queries[0].index,
    )
    vk_followup_expect_clean(t, fixture.device)
    testing.expect(t, duplicate)
    testing.expect_value(t, impl.used_query_count, u32(gpu.VK_RENDER_PASS_MAX_QUERY_USES))
}

@(test)
test_vk_followup_depth_only_view_uses_depth_aspect :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    texture := gpu.device_create_texture(fixture.device, {
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        format = .Depth24Plus_Stencil8,
        usage = {.Render_Attachment},
    })
    if texture == {} {
        testing.expect(t, false, "failed to create the combined depth texture")
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, {aspect = .Depth_Only})
    if view == {} {
        testing.expect(t, false, "failed to create the depth-only view")
        return
    }
    defer gpu.texture_view_release(view)

    attachment := gpu.Render_Pass_Depth_Stencil_Attachment {
        view      = view,
        depth_ops = {load = .Load, store = .Store},
    }
    descriptor := gpu.Render_Pass_Descriptor {
        depth_stencil_attachment = &attachment,
    }

    gpu.device_push_error_scope(fixture.device, .Validation)
    valid := gpu.vk_render_pass_descriptor_validate(fixture.device, device_impl, descriptor)
    vk_followup_expect_clean(t, fixture.device)
    testing.expect(t, valid, "a depth-only view with depth ops must be valid")

    // Ops for the unselected stencil aspect are ignored.
    ignored_ops := attachment
    ignored_ops.stencil_ops = {load = .Load, store = .Store}
    ignored_descriptor := gpu.Render_Pass_Descriptor {
        depth_stencil_attachment = &ignored_ops,
    }
    gpu.device_push_error_scope(fixture.device, .Validation)
    ignored_valid := gpu.vk_render_pass_descriptor_validate(
        fixture.device,
        device_impl,
        ignored_descriptor,
    )
    vk_followup_expect_clean(t, fixture.device)
    testing.expect(t, ignored_valid, "stencil ops on a depth-only view are ignored")

    // A read-only depth-only view needs no ops, and carrying them is rejected.
    read_only := attachment
    read_only.depth_read_only = true
    read_only.depth_ops = {}
    read_only_descriptor := gpu.Render_Pass_Descriptor {
        depth_stencil_attachment = &read_only,
    }
    gpu.device_push_error_scope(fixture.device, .Validation)
    read_only_valid := gpu.vk_render_pass_descriptor_validate(
        fixture.device,
        device_impl,
        read_only_descriptor,
    )
    vk_followup_expect_clean(t, fixture.device)
    testing.expect(t, read_only_valid, "a read-only depth-only view needs no ops")

    read_only_with_ops := read_only
    read_only_with_ops.depth_ops = attachment.depth_ops
    read_only_ops_descriptor := gpu.Render_Pass_Descriptor {
        depth_stencil_attachment = &read_only_with_ops,
    }
    gpu.device_push_error_scope(fixture.device, .Validation)
    read_only_ops_valid := gpu.vk_render_pass_descriptor_validate(
        fixture.device,
        device_impl,
        read_only_ops_descriptor,
    )
    vk_followup_expect_validation(t, fixture.device, "read-only depth aspect")
    testing.expect(t, !read_only_ops_valid, "read-only depth ops must be rejected")

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)
    pass := gpu.command_encoder_begin_render_pass(encoder, descriptor)
    if pass == {} {
        testing.expect(t, false, "the depth-only render pass was refused")
        return
    }
    pass_impl := gpu.vk_render_pass_get_impl(pass)
    testing.expect_value(t, pass_impl.depth_uses, gpu.TEXTURE_USES_DEPTH_WRITE)
    testing.expect_value(t, pass_impl.depth_load_op, gpu.Load_Op.Load)
    testing.expect_value(t, pass_impl.stencil_load_op, gpu.Load_Op.Undefined)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

    cmdbuf := gpu.vk_command_encoder_get_impl(encoder).cmdbuf
    gpu.vk_apply_pending_init_actions_at_submit(device_impl, cmdbuf)
    texture_impl := gpu.vk_texture_get_impl(texture)
    range := gpu.Texture_Init_Range {
        mip_start   = 0,
        mip_end     = 1,
        layer_start = 0,
        layer_end   = 1,
    }
    testing.expect(
        t,
        gpu.texture_init_tracker_check_is_initialized(
            &texture_impl.init,
            range,
            gpu.INIT_ASPECT_PRIMARY,
        ),
        "the depth aspect should be initialized",
    )
    testing.expect(
        t,
        !gpu.texture_init_tracker_check_is_initialized(
            &texture_impl.init,
            range,
            gpu.INIT_ASPECT_STENCIL,
        ),
        "the unselected stencil aspect must stay uninitialized",
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
}

@(test)
test_vk_followup_stencil_only_view_uses_stencil_aspect :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    texture := gpu.device_create_texture(fixture.device, {
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        format = .Depth24Plus_Stencil8,
        usage = {.Render_Attachment},
    })
    if texture == {} {
        testing.expect(t, false, "failed to create the combined depth texture")
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, {aspect = .Stencil_Only})
    if view == {} {
        testing.expect(t, false, "failed to create the stencil-only view")
        return
    }
    defer gpu.texture_view_release(view)

    attachment := gpu.Render_Pass_Depth_Stencil_Attachment {
        view        = view,
        stencil_ops = {load = .Load, store = .Store},
    }
    descriptor := gpu.Render_Pass_Descriptor {
        depth_stencil_attachment = &attachment,
    }

    gpu.device_push_error_scope(fixture.device, .Validation)
    valid := gpu.vk_render_pass_descriptor_validate(fixture.device, device_impl, descriptor)
    vk_followup_expect_clean(t, fixture.device)
    testing.expect(t, valid, "a stencil-only view with stencil ops must be valid")

    ignored_ops := attachment
    ignored_ops.depth_ops = {load = .Load, store = .Store}
    ignored_descriptor := gpu.Render_Pass_Descriptor {
        depth_stencil_attachment = &ignored_ops,
    }
    gpu.device_push_error_scope(fixture.device, .Validation)
    ignored_valid := gpu.vk_render_pass_descriptor_validate(
        fixture.device,
        device_impl,
        ignored_descriptor,
    )
    vk_followup_expect_clean(t, fixture.device)
    testing.expect(t, ignored_valid, "depth ops on a stencil-only view are ignored")

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)
    pass := gpu.command_encoder_begin_render_pass(encoder, descriptor)
    if pass == {} {
        testing.expect(t, false, "the stencil-only render pass was refused")
        return
    }
    pass_impl := gpu.vk_render_pass_get_impl(pass)
    testing.expect_value(t, pass_impl.depth_uses, gpu.TEXTURE_USES_STENCIL_WRITE)
    testing.expect_value(t, pass_impl.depth_load_op, gpu.Load_Op.Undefined)
    testing.expect_value(t, pass_impl.stencil_load_op, gpu.Load_Op.Load)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

    cmdbuf := gpu.vk_command_encoder_get_impl(encoder).cmdbuf
    gpu.vk_apply_pending_init_actions_at_submit(device_impl, cmdbuf)
    texture_impl := gpu.vk_texture_get_impl(texture)
    range := gpu.Texture_Init_Range {
        mip_start   = 0,
        mip_end     = 1,
        layer_start = 0,
        layer_end   = 1,
    }
    testing.expect(
        t,
        !gpu.texture_init_tracker_check_is_initialized(
            &texture_impl.init,
            range,
            gpu.INIT_ASPECT_PRIMARY,
        ),
        "the unselected depth aspect must stay uninitialized",
    )
    testing.expect(
        t,
        gpu.texture_init_tracker_check_is_initialized(
            &texture_impl.init,
            range,
            gpu.INIT_ASPECT_STENCIL,
        ),
        "the stencil aspect should be initialized",
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
}
