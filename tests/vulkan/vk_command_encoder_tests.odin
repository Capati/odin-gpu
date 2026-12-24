#+build !js
package vulkan_tests

// Core
import "core:math"
import "core:testing"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan command-encoder validation, lifecycle, labels and
transfer tracking.
*/

@(thread_local)
vk_ce_test_errors: int

@(private = "file")
vk_ce_test_error_callback :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    vk_ce_test_errors += 1
}

@(private = "file")
vk_ce_test_make_device :: proc(
    adapter: gpu.Adapter,
    required_features: []gpu.Feature_Name = {},
) -> gpu.Device {
    descriptor := gpu.Device_Descriptor {
        required_features = required_features,
        required_limits   = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_ce_test_error_callback,
    }
    return gpu.adapter_create_device(adapter, descriptor)
}

@(private = "file")
vk_ce_test_fixture :: proc() -> (
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
    ok: bool,
) {
    instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {
        return
    }
    adapter = gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        instance = nil
        return
    }
    device = vk_ce_test_make_device(adapter)
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        adapter = {}
        instance = nil
        return
    }
    ok = true
    return
}

@(private = "file")
vk_ce_test_color_texture :: proc(
    device: gpu.Device,
    usage: gpu.Texture_Usages = {.Render_Attachment},
) -> gpu.Texture {
    return gpu.device_create_texture(device, {
        usage           = usage,
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
}

@(private = "file")
vk_ce_test_color_attachment :: proc(
    view: gpu.Texture_View,
    load: gpu.Load_Op = .Clear,
    store: gpu.Store_Op = .Store,
) -> gpu.Render_Pass_Color_Attachment {
    return {
        view = view,
        ops  = {
            load  = load,
            store = store,
        },
    }
}

@(test)
test_vk_render_pass_validate_invalid_views_no_panic :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    device_impl := gpu.vk_device_get_impl(device)
    texture := vk_ce_test_color_texture(device)
    if texture == {} {
        testing.expect(t, false, "failed to create the attachment texture")
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    if view == {} {
        testing.expect(t, false, "failed to create the attachment view")
        return
    }
    defer gpu.texture_view_release(view)

    // A zero view used to reach the panicking lookup in the second validation
    // pass after the first pass already rejected it.
    empty_attachment := vk_ce_test_color_attachment({})
    empty_descriptor := gpu.Render_Pass_Descriptor {
        color_attachments = []gpu.Render_Pass_Color_Attachment{empty_attachment},
    }
    testing.expect(
        t,
        !gpu.vk_render_pass_descriptor_validate(device, device_impl, empty_descriptor),
        "a zero attachment view must be rejected without panicking",
    )

    empty_depth := gpu.Render_Pass_Depth_Stencil_Attachment {
        view        = {},
        depth_ops   = {load = .Clear, store = .Store},
        stencil_ops = {load = .Clear, store = .Store},
    }
    empty_depth_descriptor := gpu.Render_Pass_Descriptor {
        depth_stencil_attachment = &empty_depth,
    }
    testing.expect(
        t,
        !gpu.vk_render_pass_descriptor_validate(device, device_impl, empty_depth_descriptor),
        "a zero depth attachment view must be rejected without panicking",
    )

    // A stale view handle is invalidated when the view is released.
    stale_texture := vk_ce_test_color_texture(device)
    if stale_texture == {} {
        testing.expect(t, false, "failed to create the stale-view texture")
        return
    }
    defer gpu.texture_release(stale_texture)
    stale_view := gpu.texture_create_view(stale_texture)
    if stale_view == {} {
        testing.expect(t, false, "failed to create the stale view")
        return
    }
    gpu.texture_view_release(stale_view)
    stale_attachment := vk_ce_test_color_attachment(stale_view)
    stale_descriptor := gpu.Render_Pass_Descriptor {
        color_attachments = []gpu.Render_Pass_Color_Attachment{stale_attachment},
    }
    testing.expect(
        t,
        !gpu.vk_render_pass_descriptor_validate(device, device_impl, stale_descriptor),
        "a stale attachment view must be rejected without panicking",
    )

    // A live view over a destroyed texture is also rejected.
    destroyed_texture := vk_ce_test_color_texture(device)
    if destroyed_texture == {} {
        testing.expect(t, false, "failed to create the destroyed-view texture")
        return
    }
    defer gpu.texture_release(destroyed_texture)
    destroyed_view := gpu.texture_create_view(destroyed_texture)
    if destroyed_view == {} {
        testing.expect(t, false, "failed to create the destroyed view")
        return
    }
    defer gpu.texture_view_release(destroyed_view)
    gpu.texture_destroy(destroyed_texture)
    destroyed_attachment := vk_ce_test_color_attachment(destroyed_view)
    destroyed_descriptor := gpu.Render_Pass_Descriptor {
        color_attachments = []gpu.Render_Pass_Color_Attachment{destroyed_attachment},
    }
    testing.expect(
        t,
        !gpu.vk_render_pass_descriptor_validate(device, device_impl, destroyed_descriptor),
        "an attachment over a destroyed texture must be rejected",
    )

    // A view from another device must be rejected without probing that
    // device's stale table.
    other := vk_ce_test_make_device(adapter)
    if other != nil {
        defer gpu.device_release(other)
        other_texture := vk_ce_test_color_texture(other)
        if other_texture != {} {
            defer gpu.texture_release(other_texture)
            other_view := gpu.texture_create_view(other_texture)
            if other_view != {} {
                defer gpu.texture_view_release(other_view)
                other_attachment := vk_ce_test_color_attachment(other_view)
                other_descriptor := gpu.Render_Pass_Descriptor {
                    color_attachments = []gpu.Render_Pass_Color_Attachment{other_attachment},
                }
                testing.expect(
                    t,
                    !gpu.vk_render_pass_descriptor_validate(device, device_impl, other_descriptor),
                    "an attachment view from another device must be rejected",
                )
            }
        }
    }
}

@(test)
test_vk_render_pass_validate_empty_attachments_slice :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    device_impl := gpu.vk_device_get_impl(device)
    backing := make([]gpu.Render_Pass_Color_Attachment, 1)
    defer delete(backing)
    attachments := backing[:0]
    testing.expect(t, attachments != nil, "test slice should have a non-nil backing")

    descriptor := gpu.Render_Pass_Descriptor {
        color_attachments = attachments,
    }
    testing.expect(
        t,
        !gpu.vk_render_pass_descriptor_validate(device, device_impl, descriptor),
        "an empty non-nil color attachment slice must be rejected",
    )
}

@(test)
test_vk_render_pass_validate_undefined_color_ops :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    device_impl := gpu.vk_device_get_impl(device)
    texture := vk_ce_test_color_texture(device)
    if texture == {} {
        testing.expect(t, false, "failed to create the attachment texture")
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    if view == {} {
        testing.expect(t, false, "failed to create the attachment view")
        return
    }
    defer gpu.texture_view_release(view)

    attachments := [1]gpu.Render_Pass_Color_Attachment{{view = view}}
    descriptor := gpu.Render_Pass_Descriptor {
        color_attachments = attachments[:],
    }
    testing.expect(
        t,
        !gpu.vk_render_pass_descriptor_validate(device, device_impl, descriptor),
        "undefined color load/store ops must be rejected",
    )

    // The refused begin must return an invalid pass and poison finish instead
    // of asserting inside the Vulkan load-op converter.
    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)
    before := vk_ce_test_errors
    pass := gpu.command_encoder_begin_render_pass(encoder, descriptor)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    testing.expect(t, vk_ce_test_errors > before, "invalid color ops must report validation")
    command_buffer := gpu.command_encoder_finish(encoder)
    testing.expect(
        t,
        command_buffer == {},
        "an invalid render pass begin must poison finish",
    )
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
}

@(test)
test_vk_render_pass_validate_duplicate_attachments :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    texture := vk_ce_test_color_texture(device)
    if texture == {} {
        testing.expect(t, false, "failed to create the attachment texture")
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    if view == {} {
        testing.expect(t, false, "failed to create the attachment view")
        return
    }
    defer gpu.texture_view_release(view)

    attachments := [2]gpu.Render_Pass_Color_Attachment {
        vk_ce_test_color_attachment(view),
        vk_ce_test_color_attachment(view),
    }
    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)
    before := vk_ce_test_errors
    pass := gpu.command_encoder_begin_render_pass(encoder, {color_attachments = attachments[:]})
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    testing.expect(t, vk_ce_test_errors > before, "attaching one view twice must report validation")
    command_buffer := gpu.command_encoder_finish(encoder)
    testing.expect(t, command_buffer == {}, "duplicate attachments must refuse the pass")
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
}

@(test)
test_vk_render_pass_validate_nan_depth_clear :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    device_impl := gpu.vk_device_get_impl(device)
    depth := gpu.device_create_texture(device, {
        usage           = {.Render_Attachment},
        dimension       = .D2,
        format          = .Depth24Plus_Stencil8,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    if depth == {} {
        testing.expect(t, false, "failed to create the depth texture")
        return
    }
    defer gpu.texture_release(depth)
    view := gpu.texture_create_view(depth)
    if view == {} {
        testing.expect(t, false, "failed to create the depth view")
        return
    }
    defer gpu.texture_view_release(view)

    attachment := gpu.Render_Pass_Depth_Stencil_Attachment {
        view        = view,
        depth_ops   = {load = .Clear, store = .Store, clear_value = math.nan_f32()},
        stencil_ops = {load = .Clear, store = .Store},
    }
    descriptor := gpu.Render_Pass_Descriptor {
        depth_stencil_attachment = &attachment,
    }
    testing.expect(
        t,
        !gpu.vk_render_pass_descriptor_validate(device, device_impl, descriptor),
        "a NaN depth clear value must be rejected",
    )
}

@(test)
test_vk_render_pass_validate_timestamp_requires_query_set :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    device_impl := gpu.vk_device_get_impl(device)
    texture := vk_ce_test_color_texture(device)
    if texture == {} {
        testing.expect(t, false, "failed to create the attachment texture")
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    if view == {} {
        testing.expect(t, false, "failed to create the attachment view")
        return
    }
    defer gpu.texture_view_release(view)

    writes := gpu.Render_Pass_Timestamp_Writes{}
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        vk_ce_test_color_attachment(view),
    }
    descriptor := gpu.Render_Pass_Descriptor {
        color_attachments = attachments[:],
        timestamp_writes  = &writes,
    }
    testing.expect(
        t,
        !gpu.vk_render_pass_descriptor_validate(device, device_impl, descriptor),
        "timestamp writes without a query set must be rejected",
    )
}

@(test)
test_vk_render_pass_validate_caps_color_attachments :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    texture := vk_ce_test_color_texture(device)
    if texture == {} {
        testing.expect(t, false, "failed to create the attachment texture")
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    if view == {} {
        testing.expect(t, false, "failed to create the attachment view")
        return
    }
    defer gpu.texture_view_release(view)

    device_impl := gpu.vk_device_get_impl(device)
    original_limit := device_impl.limits.max_color_attachments
    defer device_impl.limits.max_color_attachments = original_limit
    // Pretend the adapter advertised more slots than the fixed backend arrays
    // can hold, mirroring the raw adapter limit.
    device_impl.limits.max_color_attachments = gpu.MAX_COLOR_ATTACHMENTS + 1

    attachments: [gpu.MAX_COLOR_ATTACHMENTS + 1]gpu.Render_Pass_Color_Attachment
    for &attachment in attachments {
        attachment = vk_ce_test_color_attachment(view)
    }
    descriptor := gpu.Render_Pass_Descriptor {
        color_attachments = attachments[:],
    }
    testing.expect(
        t,
        !gpu.vk_render_pass_descriptor_validate(device, device_impl, descriptor),
        "attachment count must be capped by the backend array limit",
    )
}

@(test)
test_vk_command_encoder_labels :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    texture := vk_ce_test_color_texture(device)
    if texture == {} {
        testing.expect(t, false, "failed to create the attachment texture")
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    if view == {} {
        testing.expect(t, false, "failed to create the attachment view")
        return
    }
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(device, {label = "encoder"})
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)
    testing.expect_value(t, gpu.command_encoder_get_label(encoder), "encoder")

    attachments := [1]gpu.Render_Pass_Color_Attachment {
        vk_ce_test_color_attachment(view),
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        label             = "main pass",
        color_attachments = attachments[:],
    })
    testing.expect_value(t, gpu.render_pass_get_label(pass), "main pass")
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

    command_buffer := gpu.command_encoder_finish(encoder, {label = "commands"})
    if command_buffer == {} {
        testing.expect(t, false, "failed to finish the labeled command encoder")
        return
    }
    defer gpu.command_buffer_release(command_buffer)
    testing.expect_value(t, gpu.command_buffer_get_label(command_buffer), "commands")
}

@(test)
test_vk_command_encoder_rejects_transfer_while_pass_active :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    source := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Copy_Src, .Copy_Dst},
    })
    destination := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Copy_Src, .Copy_Dst},
    })
    if source == {} || destination == {} {
        testing.expect(t, false, "failed to create the test buffers")
        return
    }
    defer gpu.buffer_release(source)
    defer gpu.buffer_release(destination)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    before := vk_ce_test_errors
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.command_encoder_clear_buffer(encoder, source, 0, 16)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, source, 0, destination, 0, 16)
    testing.expect(
        t,
        vk_ce_test_errors - before >= 2,
        "transfer commands must be rejected while a pass is active",
    )
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)

    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer == {} {
        testing.expect(t, false, "an encoder with rejected commands should still finish")
        return
    }
    gpu.command_buffer_release(command_buffer)
}

@(test)
test_vk_command_encoder_clear_texture_transitions_all_mips :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    queue := gpu.device_get_queue(device)
    if queue == {} {
        testing.expect(t, false, "failed to get the device queue")
        return
    }
    defer gpu.queue_release(queue)

    texture := gpu.device_create_texture(device, {
        usage           = {.Copy_Src, .Copy_Dst},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 2,
        sample_count    = 1,
    })
    if texture == {} {
        testing.expect(t, false, "failed to create the multi-mip texture")
        return
    }
    defer gpu.texture_release(texture)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    gpu.command_encoder_clear_texture(encoder, texture, {aspect = .All})
    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer == {} {
        testing.expect(t, false, "failed to finish the clear-texture encoder")
        return
    }
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    if !gpu.device_poll(device, true, nil) {
        testing.expect(t, false, "the clear-texture submission did not complete")
        return
    }

    // Clearing all mips must leave every mip tracked as copy-destination, not
    // only the base level.
    device_impl := gpu.vk_device_get_impl(device)
    texture_impl := gpu.vk_texture_get_impl(texture)
    for mip in 0 ..< 2 {
        state := gpu.device_texture_tracker_subresource_state(
            &device_impl.trackers.textures,
            texture_impl.tracker_index,
            texture,
            u32(mip),
            0,
        )
        testing.expect_value(
            t,
            state,
            gpu.TEXTURE_USES_COPY_DST,
        )
    }
}

@(test)
test_vk_texture_buffer_copy_check_rows_per_image_zero :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    device_impl := gpu.vk_device_get_impl(device)
    texture := gpu.device_create_texture(device, {
        usage           = {.Copy_Src, .Copy_Dst},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 2},
        mip_level_count = 1,
        sample_count    = 1,
    })
    buffer := gpu.device_create_buffer(device, {
        size  = 2048,
        usage = {.Copy_Src, .Copy_Dst},
    })
    if texture == {} || buffer == {} {
        testing.expect(t, false, "failed to create the copy resources")
        return
    }
    defer gpu.texture_release(texture)
    defer gpu.buffer_release(buffer)

    texture_impl := gpu.vk_texture_get_impl(texture)
    buffer_impl := gpu.vk_buffer_get_impl(buffer)
    texture_info := gpu.Texel_Copy_Texture_Info {
        texture = texture,
        aspect  = .All,
    }
    buffer_info := gpu.Texel_Copy_Buffer_Info {
        buffer = buffer,
        layout = {
            bytes_per_row  = 256,
            rows_per_image = 0,
        },
    }

    // Zero rowsPerImage is "unspecified" for a single image and defaults to
    // the copy height.
    single_size := gpu.Extent_3D {
        width                 = 4,
        height                = 4,
        depth_or_array_layers = 1,
    }
    testing.expect(
        t,
        gpu.vk_texture_buffer_copy_check(
            device_impl,
            texture,
            texture_impl,
            buffer,
            buffer_impl,
            texture_info,
            buffer_info,
            single_size,
            false,
        ),
        "zero rowsPerImage should be treated as unspecified for a single image",
    )

    // Multiple images still require rowsPerImage to be provided.
    layered_size := gpu.Extent_3D {
        width                 = 4,
        height                = 4,
        depth_or_array_layers = 2,
    }
    testing.expect(
        t,
        !gpu.vk_texture_buffer_copy_check(
            device_impl,
            texture,
            texture_impl,
            buffer,
            buffer_impl,
            texture_info,
            buffer_info,
            layered_size,
            false,
        ),
        "zero rowsPerImage should be rejected for multiple images",
    )

    // A color format only accepts the All aspect in a buffer copy.
    plane_info := texture_info
    plane_info.aspect = .Plane0
    testing.expect(
        t,
        !gpu.vk_texture_buffer_copy_check(
            device_impl,
            texture,
            texture_impl,
            buffer,
            buffer_impl,
            plane_info,
            buffer_info,
            single_size,
            false,
        ),
        "a plane aspect on a color texture must be rejected",
    )
}

@(test)
test_vk_copy_texture_to_texture_aspect_validation :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    source := vk_ce_test_color_texture(device, {.Copy_Src})
    destination := vk_ce_test_color_texture(device, {.Copy_Dst})
    if source == {} || destination == {} {
        testing.expect(t, false, "failed to create the color copy textures")
        return
    }
    defer gpu.texture_release(source)
    defer gpu.texture_release(destination)

    size := gpu.Extent_3D {
        width                 = 4,
        height                = 4,
        depth_or_array_layers = 1,
    }
    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the color copy encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    before := vk_ce_test_errors
    gpu.command_encoder_copy_texture_to_texture(
        encoder,
        {texture = source, aspect = .Depth_Only},
        {texture = destination, aspect = .Depth_Only},
        size,
    )
    testing.expect(
        t,
        vk_ce_test_errors > before,
        "a depth-only aspect on color textures must be rejected",
    )
    if cb := gpu.command_encoder_finish(encoder); cb != {} {
        gpu.command_buffer_release(cb)
    }
}

@(test)
test_vk_copy_texture_to_texture_depth_stencil_aspects :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    create :: proc(device: gpu.Device, usage: gpu.Texture_Usages) -> gpu.Texture {
        return gpu.device_create_texture(device, {
            usage           = usage,
            dimension       = .D2,
            format          = .Depth24Plus_Stencil8,
            size            = {width = 4, height = 4, depth_or_array_layers = 1},
            mip_level_count = 1,
            sample_count    = 1,
        })
    }
    source := create(device, {.Copy_Src})
    destination := create(device, {.Copy_Dst})
    if source == {} || destination == {} {
        testing.expect(t, false, "failed to create the depth-stencil copy textures")
        return
    }
    defer gpu.texture_release(source)
    defer gpu.texture_release(destination)

    size := gpu.Extent_3D {
        width                 = 4,
        height                = 4,
        depth_or_array_layers = 1,
    }
    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the depth-stencil copy encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    before := vk_ce_test_errors
    gpu.command_encoder_copy_texture_to_texture(
        encoder,
        {texture = source, aspect = .Depth_Only},
        {texture = destination, aspect = .Depth_Only},
        size,
    )
    testing.expect(
        t,
        vk_ce_test_errors > before,
        "a combined depth/stencil copy must include every aspect",
    )
    if cb := gpu.command_encoder_finish(encoder); cb != {} {
        gpu.command_buffer_release(cb)
    }
}

@(test)
test_vk_copy_texture_to_texture_multisample_destination_exact :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    source := gpu.device_create_texture(device, {
        usage           = {.Copy_Src, .Render_Attachment},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 8, height = 8, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 4,
    })
    destination := gpu.device_create_texture(device, {
        usage           = {.Copy_Dst, .Render_Attachment},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 16, height = 16, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 4,
    })
    if source == {} || destination == {} {
        testing.expect(t, false, "failed to create the multisampled copy textures")
        return
    }
    defer gpu.texture_release(source)
    defer gpu.texture_release(destination)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the multisampled copy encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    before := vk_ce_test_errors
    gpu.command_encoder_copy_texture_to_texture(
        encoder,
        {texture = source},
        {texture = destination},
        {width = 8, height = 8, depth_or_array_layers = 1},
    )
    testing.expect(
        t,
        vk_ce_test_errors > before,
        "a multisampled destination copy must cover the destination subresource",
    )
    if cb := gpu.command_encoder_finish(encoder); cb != {} {
        gpu.command_buffer_release(cb)
    }
}

@(test)
test_vk_command_encoder_debug_group_underflow_poisons :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    before := vk_ce_test_errors
    gpu.command_encoder_pop_debug_group(encoder)
    testing.expect(t, vk_ce_test_errors > before, "debug group underflow must report validation")
    command_buffer := gpu.command_encoder_finish(encoder)
    testing.expect(
        t,
        command_buffer == {},
        "an encoder poisoned by debug group underflow must not finish",
    )
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
}

@(test)
test_vk_resolve_query_set_cross_device_stale_set_no_panic :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_ce_test_fixture()
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    other := vk_ce_test_make_device(adapter)
    if other == nil {
        return
    }
    defer gpu.device_release(other)

    other_set := gpu.device_create_query_set(other, {
        type  = .Occlusion,
        count = 1,
    })
    if other_set == {} {
        testing.expect(t, false, "failed to create the other-device query set")
        return
    }
    other_handle := other_set
    gpu.query_set_release(other_set)

    // Keep a live set at the same numeric handle on this device so the old
    // liveness check accepted the stale other-device handle.
    local_set := gpu.device_create_query_set(device, {
        type  = .Occlusion,
        count = 1,
    })
    if local_set == {} {
        testing.expect(t, false, "failed to create the local query set")
        return
    }
    defer gpu.query_set_release(local_set)

    buffer := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Query_Resolve},
    })
    if buffer == {} {
        testing.expect(t, false, "failed to create the resolve buffer")
        return
    }
    defer gpu.buffer_release(buffer)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the resolve encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    before := vk_ce_test_errors
    gpu.command_encoder_resolve_query_set(encoder, other_handle, 0, 1, buffer, 0)
    testing.expect(
        t,
        vk_ce_test_errors > before,
        "a released query set from another device must be rejected",
    )
    if cb := gpu.command_encoder_finish(encoder); cb != {} {
        gpu.command_buffer_release(cb)
    }
}
