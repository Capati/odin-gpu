#+build !js
package vulkan_tests

// Core
import "core:testing"

// Vendor
import vk "vendor:vulkan"

// Local
import gpu "../../gpu"

// Focused regression tests for Vulkan queue submission, staging cleanup,
// validation and handle lifetime behavior.

@(test)
test_vk_queue_semaphore_list_capacities_cover_submit :: proc(t: ^testing.T) {
    signal_list: gpu.VK_Semaphore_List
    signal_list.mode = .Signal
    semaphore: vk.Semaphore
    for _ in 0 ..< gpu.VK_MAX_SUBMIT_SIGNALS - 1 {
        gpu.vk_semaphore_list_push_signal(&signal_list, semaphore)
    }
    // A timeline value after binary entries pads the earlier slots with zeros
    // so the value array stays aligned with the semaphore array and still fits.
    gpu.vk_semaphore_list_push_signal(&signal_list, semaphore, 7)
    testing.expect_value(t, len(signal_list.semaphores), gpu.VK_MAX_SUBMIT_SIGNALS)
    testing.expect_value(t, len(signal_list.values), len(signal_list.semaphores))
    testing.expect_value(t, signal_list.values[0], u64(0))
    testing.expect_value(t, signal_list.values[len(signal_list.values) - 1], u64(7))

    wait_list: gpu.VK_Semaphore_List
    wait_list.mode = .Wait
    stage := vk.PipelineStageFlags{.ALL_COMMANDS}
    for _ in 0 ..< gpu.VK_MAX_SUBMIT_WAITS {
        gpu.vk_semaphore_list_push_wait(&wait_list, semaphore, stage)
    }
    testing.expect_value(t, len(wait_list.semaphores), gpu.VK_MAX_SUBMIT_WAITS)
    testing.expect_value(t, len(wait_list.stage_masks), gpu.VK_MAX_SUBMIT_WAITS)
}

@(test)
test_vk_queue_abandon_pending_writes_releases_staging_and_holds :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    queue := gpu.device_get_queue(fixture.device)
    if queue == {} {
        return
    }
    defer gpu.queue_release(queue)

    // A mapped-at-creation unmap queues a staging copy; the queue write then
    // has a pending hold on the buffer, forcing the staging-ring path.
    buffer := gpu.device_create_buffer(fixture.device, {
        usage              = {.Map_Read, .Copy_Dst},
        size               = 16,
        mapped_at_creation = true,
    })
    testing.expect(t, buffer != {}, "failed to create the test buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    gpu.buffer_unmap(buffer)
    buffer_impl := gpu.vk_buffer_get_impl(buffer)
    testing.expect(
        t,
        buffer_impl.deferred_holds > 0,
        "the pending write did not take a deferred hold",
    )

    values := [4]u32{11, 22, 33, 44}
    gpu.queue_write_buffer_raw(queue, buffer, 0, rawptr(&values[0]), uint(size_of(values)))
    testing.expect(t, len(device_impl.staging_rings) > 0, "the write did not use a staging ring")
    live_before := u32(0)
    for ring in device_impl.staging_rings {
        live_before += ring.live_count
    }
    testing.expect(t, live_before > 0, "the staging reservation was not live")

    gpu.vk_queue_abandon_pending_writes(&device_impl.queue)

    testing.expect_value(t, u32(buffer_impl.deferred_holds), u32(0))
    for ring in device_impl.staging_rings {
        testing.expect_value(t, ring.live_count, u32(0))
        testing.expect_value(t, ring.first_offset, u64(0))
        testing.expect_value(t, ring.last_offset, u64(0))
    }

    // The abandoned batch left the device usable for another write and submit.
    new_values := [4]u32{55, 66, 77, 88}
    gpu.queue_write_buffer_raw(queue, buffer, 0, rawptr(&new_values[0]), uint(size_of(new_values)))
    gpu.queue_submit(queue, nil)
    testing.expect(t, gpu.device_poll(fixture.device, true, nil), "submit after abandon failed")

    ptr := gpu.buffer_map_sync(buffer, .Read, 0, 16)
    testing.expect(t, ptr != nil, "failed to map the buffer after abandon")
    if ptr != nil {
        readback := cast(^[4]u32)ptr
        testing.expect_value(t, readback^, new_values)
    }
    gpu.buffer_unmap(buffer)
}

@(test)
test_vk_queue_cancel_active_restores_free_slot_stack :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    submitter := &device_impl.submitter
    free_before := submitter.free_slots_count
    available_before := submitter.available_command_buffers

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        testing.expect(t, false, "failed to create a command encoder")
        return
    }
    testing.expect_value(t, submitter.free_slots_count, free_before - 1)
    testing.expect_value(t, submitter.available_command_buffers, available_before - 1)

    // Releasing an unfinished encoder cancels its active recording.
    gpu.command_encoder_release(encoder)
    testing.expect_value(t, submitter.free_slots_count, free_before)
    testing.expect_value(t, submitter.available_command_buffers, available_before)
}

@(test)
test_vk_queue_resubmit_preserves_inflight_resource_refs :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    if queue == {} {
        return
    }
    defer gpu.queue_release(queue)

    texture := gpu.device_create_texture(fixture.device, {
        usage  = {.Render_Attachment},
        size   = {width = 4, height = 4, depth_or_array_layers = 1},
        format = .RGBA8_Unorm,
    })
    testing.expect(t, texture != {}, "failed to create the render attachment")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    testing.expect(t, view != {}, "failed to create the render attachment view")
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    view_impl := gpu.vk_texture_view_get_impl(view)
    ref_before := u32(view_impl.ref)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = view,
            ops  = {
                load        = .Clear,
                store       = .Store,
                clear_value = gpu.COLOR_BLACK,
            },
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if command_buffer == {} {
        return
    }
    defer gpu.command_buffer_release(command_buffer)

    ref_in_flight := u32(view_impl.ref)
    testing.expect_value(t, ref_in_flight, ref_before + 1)

    gpu.queue_submit(queue, {command_buffer})
    testing.expect_value(t, u32(view_impl.ref), ref_in_flight)

    // A second submit of the same command buffer must be refused without
    // taking the tracker references owned by the accepted in-flight submit.
    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.queue_submit(queue, {command_buffer})
    result := vk_test_pop_error_scope(fixture.device)
    testing.expect_value(t, result.type, gpu.Error_Type.Validation)
    testing.expect_value(t, u32(view_impl.ref), ref_in_flight)

    testing.expect(t, gpu.device_poll(fixture.device, true, nil), "submission wait failed")
    testing.expect_value(t, u32(view_impl.ref), ref_before)
}

@(test)
test_vk_queue_submit_foreign_command_buffer_stays_unconsumed :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    device2 := gpu.adapter_create_device(fixture.adapter, descriptor)
    if device2 == nil {
        return
    }
    defer gpu.device_release(device2)

    queue1 := gpu.device_get_queue(fixture.device)
    if queue1 == {} {
        return
    }
    defer gpu.queue_release(queue1)
    queue2 := gpu.device_get_queue(device2)
    if queue2 == {} {
        return
    }
    defer gpu.queue_release(queue2)

    // Give both devices a live command buffer so their per-device handle maps
    // reuse the same index/generation and a naive lookup could collide.
    encoder1 := gpu.device_create_command_encoder(fixture.device)
    if encoder1 == {} {
        return
    }
    command_buffer1 := gpu.command_encoder_finish(encoder1)
    gpu.command_encoder_release(encoder1)
    if command_buffer1 != {} {
        defer gpu.command_buffer_release(command_buffer1)
    }

    encoder2 := gpu.device_create_command_encoder(device2)
    if encoder2 == {} {
        return
    }
    command_buffer2 := gpu.command_encoder_finish(encoder2)
    gpu.command_encoder_release(encoder2)
    if command_buffer2 == {} {
        return
    }
    defer gpu.command_buffer_release(command_buffer2)

    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.queue_submit(queue1, {command_buffer2})
    result := vk_test_pop_error_scope(fixture.device)
    testing.expect_value(t, result.type, gpu.Error_Type.Validation)

    // The foreign command buffer was refused, not consumed on its own device.
    index := gpu.queue_submit_for_index(queue2, {command_buffer2})
    testing.expect(t, index != 0, "the foreign submit consumed the command buffer")
    if index != 0 {
        testing.expect(t, gpu.device_poll(device2, true, &index), "second device wait failed")
    }
}

@(test)
test_vk_queue_write_texture_validation_rejects_bad_aspect_and_overflow :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        usage  = {.Copy_Dst},
        size   = {width = 4, height = 4, depth_or_array_layers = 1},
        format = .RGBA8_Unorm,
    })
    testing.expect(t, texture != {}, "failed to create the destination texture")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    texture_impl := gpu.vk_texture_get_impl(texture)
    valid_size := gpu.Extent_3D {
        width                 = 4,
        height                = 4,
        depth_or_array_layers = 1,
    }
    valid_layout := gpu.Texel_Copy_Buffer_Layout {
        offset         = 0,
        bytes_per_row  = 16,
        rows_per_image = 4,
    }
    testing.expect(
        t,
        gpu.vk_queue_write_texture_validate(
            device_impl,
            texture_impl,
            gpu.Texel_Copy_Texture_Info {
                texture   = texture,
                mip_level = 0,
                aspect    = .All,
            },
            valid_layout,
            valid_size,
            64,
        ),
        "valid host texture write was rejected",
    )

    // Planes exist only on multi-planar formats; color textures cannot use
    // depth/stencil aspects either.
    bad_aspects := [?]gpu.Texture_Aspect{gpu.Texture_Aspect.Plane0, gpu.Texture_Aspect.Depth_Only}
    for aspect in bad_aspects {
        testing.expect(
            t,
            !gpu.vk_queue_write_texture_validate(
                device_impl,
                texture_impl,
                gpu.Texel_Copy_Texture_Info {
                    texture   = texture,
                    mip_level = 0,
                    aspect    = aspect,
                },
                gpu.Texel_Copy_Buffer_Layout{},
                gpu.Extent_3D {
                    width                 = 1,
                    height                = 1,
                    depth_or_array_layers = 1,
                },
                4,
            ),
            "invalid texture aspect was accepted",
        )
    }

    // A huge origin must not wrap u32 addition past the mip bounds check.
    testing.expect(
        t,
        !gpu.vk_queue_write_texture_validate(
            device_impl,
            texture_impl,
            gpu.Texel_Copy_Texture_Info {
                texture   = texture,
                mip_level = 0,
                origin    = {max(u32), 0, 0},
                aspect    = .All,
            },
            gpu.Texel_Copy_Buffer_Layout{},
            gpu.Extent_3D {
                width                 = 1,
                height                = 1,
                depth_or_array_layers = 1,
            },
            4,
        ),
        "overflowing texture origin was accepted",
    )

    // Zero-sized writes are no-ops and must not demand row/image strides.
    testing.expect(
        t,
        gpu.vk_queue_write_texture_validate(
            device_impl,
            texture_impl,
            gpu.Texel_Copy_Texture_Info {
                texture   = texture,
                mip_level = 0,
                aspect    = .All,
            },
            gpu.Texel_Copy_Buffer_Layout{},
            gpu.Extent_3D {
                width                 = 0,
                height                = 4,
                depth_or_array_layers = 1,
            },
            0,
        ),
        "zero-sized host texture write was rejected",
    )
}

@(test)
test_vk_queue_write_buffer_rejects_nil_data :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    if queue == {} {
        return
    }
    defer gpu.queue_release(queue)

    buffer := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, buffer != {}, "failed to create the write buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.queue_write_buffer_raw(queue, buffer, 0, nil, 4)
    result := vk_test_pop_error_scope(fixture.device)
    testing.expect_value(t, result.type, gpu.Error_Type.Validation)
}

@(test)
test_vk_queue_release_is_idempotent :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    testing.expect(t, queue != {}, "failed to get the default queue")
    if queue == {} {
        return
    }

    gpu.queue_add_ref(queue)
    gpu.queue_release(queue)
    gpu.queue_release(queue)
    // Empty and already-retired handles are ignored.
    gpu.queue_release({})
    gpu.queue_release(queue)
}

@(test)
test_vk_queue_timestamp_period_unsupported_returns_zero :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    if queue == {} {
        return
    }
    defer gpu.queue_release(queue)

    adapter_impl := gpu.vk_adapter_get_impl(fixture.adapter)
    if !gpu.adapter_has_feature(fixture.adapter, .Timestamp_Query) {
        testing.expect_value(t, gpu.queue_get_timestamp_period(queue), f32(0))
        return
    }

    saved := make([]gpu.Feature_Name, len(adapter_impl.features), context.allocator)
    copy(saved, adapter_impl.features[:])
    defer {
        clear(&adapter_impl.features)
        for feature in saved {
            append(&adapter_impl.features, feature)
        }
        delete(saved)
    }

    // Simulate an adapter without timestamp support by hiding the feature from
    // the capability list consulted by the queue getter.
    clear(&adapter_impl.features)
    testing.expect_value(t, gpu.queue_get_timestamp_period(queue), f32(0))

    for feature in saved {
        append(&adapter_impl.features, feature)
    }
    testing.expect(
        t,
        gpu.queue_get_timestamp_period(queue) > 0,
        "timestamp period did not return after restoring the feature",
    )
}
