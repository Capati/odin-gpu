#+build !js
package vulkan_tests

// Core
import "core:sync"
import "core:testing"

// Local
import gpu "../../gpu"

// Focused regression tests for Vulkan resource-release and work-done future
// lifetimes.

vk_followup_work_done_callback :: proc "contextless" (
    status:    gpu.Queue_Work_Done_Status,
    message:   string,
    userdata1: rawptr,
    userdata2: rawptr,
) {
    _ = status
    _ = message
    _ = userdata2
    if userdata1 != nil {
        (cast(^int)userdata1)^ += 1
    }
}

@(test)
test_vk_buffer_double_release_with_deferred_holds :: proc(t: ^testing.T) {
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

    // A mapped-at-creation unmap queues a deferred copy and takes one hold.
    mapped := gpu.device_create_buffer(fixture.device, {
        usage              = {.Map_Read, .Copy_Dst},
        size               = 16,
        mapped_at_creation = true,
    })
    testing.expect(t, mapped != {}, "failed to create a mapped-at-creation buffer")
    if mapped == {} {
        return
    }
    gpu.buffer_unmap(mapped)

    mapped_impl := gpu.vk_buffer_get_impl(mapped)
    mapped_holds := u32(mapped_impl.deferred_holds)
    testing.expect(t, mapped_holds > 0, "unmap did not take a deferred hold")
    destroyed_before := device_impl.destroyed_resources

    // The first public release drops the application owner and logically
    // destroys the buffer while the deferred hold keeps the handle alive.
    gpu.buffer_release(mapped)
    testing.expect(t, mapped_impl.public_released, "public release was not recorded")
    testing.expect(t, mapped_impl.destroyed, "buffer was not marked destroyed")
    testing.expect_value(t, u32(mapped_impl.deferred_holds), mapped_holds)
    testing.expect_value(t, u32(mapped_impl.ref), mapped_holds)
    testing.expect_value(t, device_impl.destroyed_resources, destroyed_before + 1)

    // Repeating the public release must not consume the hold's reference.
    gpu.buffer_release(mapped)
    testing.expect_value(t, u32(mapped_impl.deferred_holds), mapped_holds)
    testing.expect_value(t, u32(mapped_impl.ref), mapped_holds)
    testing.expect_value(t, device_impl.destroyed_resources, destroyed_before + 1)
    testing.expect(
        t,
        gpu.dhm_is_valid(
            &device_impl.buffers,
            gpu.unpack_handle(gpu.VK_Buffer_Handle, mapped.handle),
        ),
        "repeated release retired the buffer handle early",
    )

    // A staged queue write takes the same kind of deferred hold.
    staged := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Dst, .Copy_Src},
    })
    testing.expect(t, staged != {}, "failed to create a staged-write buffer")
    if staged == {} {
        return
    }
    values := [4]u32{1, 2, 3, 4}
    gpu.queue_write_buffer_raw(
        queue,
        staged,
        0,
        rawptr(&values[0]),
        uint(size_of(values)),
    )
    staged_impl := gpu.vk_buffer_get_impl(staged)
    staged_holds := u32(staged_impl.deferred_holds)
    testing.expect(t, staged_holds > 0, "queue write did not take a deferred hold")

    gpu.buffer_release(staged)
    testing.expect(t, staged_impl.public_released, "staged release was not recorded")
    testing.expect_value(t, u32(staged_impl.deferred_holds), staged_holds)
    testing.expect_value(t, u32(staged_impl.ref), staged_holds)
    gpu.buffer_release(staged)
    testing.expect_value(t, u32(staged_impl.deferred_holds), staged_holds)
    testing.expect_value(t, u32(staged_impl.ref), staged_holds)
    testing.expect(
        t,
        gpu.dhm_is_valid(
            &device_impl.buffers,
            gpu.unpack_handle(gpu.VK_Buffer_Handle, staged.handle),
        ),
        "repeated release retired the staged buffer handle early",
    )

    // Explicit destroy followed by the first release still drops the public
    // owner, and a repeated release remains a no-op.
    destroyed := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Dst, .Copy_Src},
    })
    testing.expect(t, destroyed != {}, "failed to create a destroy-test buffer")
    if destroyed == {} {
        return
    }
    gpu.queue_write_buffer_raw(
        queue,
        destroyed,
        0,
        rawptr(&values[0]),
        uint(size_of(values)),
    )
    destroyed_impl := gpu.vk_buffer_get_impl(destroyed)
    destroyed_holds := u32(destroyed_impl.deferred_holds)
    testing.expect(t, destroyed_holds > 0, "destroy-test write did not take a hold")
    gpu.buffer_destroy(destroyed)
    destroyed_counter := device_impl.destroyed_resources
    gpu.buffer_release(destroyed)
    testing.expect(t, destroyed_impl.public_released, "destroy/release did not drop owner")
    testing.expect_value(t, u32(destroyed_impl.ref), destroyed_holds)
    testing.expect_value(t, device_impl.destroyed_resources, destroyed_counter)
    gpu.buffer_release(destroyed)
    testing.expect_value(t, u32(destroyed_impl.ref), destroyed_holds)

    // Driving two submissions flushes the deferred copies and releases holds.
    for _ in 0 ..< 2 {
        gpu.queue_submit(queue, nil)
        _ = gpu.device_poll(fixture.device, true, nil)
    }
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.buffers,
            gpu.unpack_handle(gpu.VK_Buffer_Handle, mapped.handle),
        ),
        "mapped-at-creation buffer did not retire after its hold resolved",
    )
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.buffers,
            gpu.unpack_handle(gpu.VK_Buffer_Handle, staged.handle),
        ),
        "staged buffer did not retire after its hold resolved",
    )
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.buffers,
            gpu.unpack_handle(gpu.VK_Buffer_Handle, destroyed.handle),
        ),
        "destroyed buffer did not retire after its hold resolved",
    )
}

@(test)
test_vk_texture_double_release_with_deferred_holds :: proc(t: ^testing.T) {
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

    pixels: [64]u8
    extent := gpu.Extent_3D {
        width                 = 4,
        height                = 4,
        depth_or_array_layers = 1,
    }

    texture := gpu.device_create_texture(fixture.device, {
        usage  = {.Copy_Dst},
        format = .RGBA8_Unorm,
        size   = {width = 4, height = 4, depth_or_array_layers = 1},
    })
    testing.expect(t, texture != {}, "failed to create the texture")
    if texture == {} {
        return
    }
    gpu.queue_write_texture(
        queue,
        {
            texture = texture,
        },
        pixels[:],
        {
            bytes_per_row  = 16,
            rows_per_image = 4,
        },
        extent,
    )
    texture_impl := gpu.vk_texture_get_impl(texture)
    texture_holds := u32(texture_impl.deferred_holds)
    testing.expect(t, texture_holds > 0, "texture write did not take a deferred hold")
    destroyed_before := device_impl.destroyed_resources

    gpu.texture_release(texture)
    testing.expect(t, texture_impl.public_released, "texture release was not recorded")
    testing.expect(t, texture_impl.destroyed, "texture was not marked destroyed")
    testing.expect_value(t, u32(texture_impl.deferred_holds), texture_holds)
    testing.expect_value(t, u32(texture_impl.ref), texture_holds)
    testing.expect_value(t, device_impl.destroyed_resources, destroyed_before + 1)

    gpu.texture_release(texture)
    testing.expect_value(t, u32(texture_impl.deferred_holds), texture_holds)
    testing.expect_value(t, u32(texture_impl.ref), texture_holds)
    testing.expect_value(t, device_impl.destroyed_resources, destroyed_before + 1)
    testing.expect(
        t,
        gpu.dhm_is_valid(
            &device_impl.textures,
            gpu.unpack_handle(gpu.VK_Texture_Handle, texture.handle),
        ),
        "repeated texture release retired the handle early",
    )

    // Explicit destroy followed by the first release still drops the owner and
    // keeps the counter from being bumped twice.
    destroyed := gpu.device_create_texture(fixture.device, {
        usage  = {.Copy_Dst},
        format = .RGBA8_Unorm,
        size   = {width = 4, height = 4, depth_or_array_layers = 1},
    })
    testing.expect(t, destroyed != {}, "failed to create the destroy-test texture")
    if destroyed == {} {
        return
    }
    gpu.queue_write_texture(
        queue,
        {
            texture = destroyed,
        },
        pixels[:],
        {
            bytes_per_row  = 16,
            rows_per_image = 4,
        },
        extent,
    )
    destroyed_impl := gpu.vk_texture_get_impl(destroyed)
    destroyed_holds := u32(destroyed_impl.deferred_holds)
    testing.expect(t, destroyed_holds > 0, "destroy-test texture write took no hold")
    gpu.texture_destroy(destroyed)
    destroyed_counter := device_impl.destroyed_resources
    gpu.texture_release(destroyed)
    testing.expect(t, destroyed_impl.public_released, "destroy/release did not drop owner")
    testing.expect_value(t, u32(destroyed_impl.ref), destroyed_holds)
    testing.expect_value(t, device_impl.destroyed_resources, destroyed_counter)
    gpu.texture_release(destroyed)
    testing.expect_value(t, u32(destroyed_impl.ref), destroyed_holds)

    for _ in 0 ..< 2 {
        gpu.queue_submit(queue, nil)
        _ = gpu.device_poll(fixture.device, true, nil)
    }
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.textures,
            gpu.unpack_handle(gpu.VK_Texture_Handle, texture.handle),
        ),
        "texture did not retire after its deferred write resolved",
    )
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.textures,
            gpu.unpack_handle(gpu.VK_Texture_Handle, destroyed.handle),
        ),
        "destroyed texture did not retire after its deferred write resolved",
    )
}

@(test)
test_vk_work_done_future_survives_device_release :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    queue := gpu.device_get_queue(fixture.device)
    if queue == {} {
        gpu.device_release(fixture.device)
        gpu.adapter_release(fixture.adapter)
        gpu.instance_release(fixture.instance)
        return
    }

    queue_released := false
    device_released := false
    defer {
        if !queue_released {
            gpu.queue_release(queue)
        }
        if !device_released {
            gpu.device_release(fixture.device)
        }
        gpu.adapter_release(fixture.adapter)
        gpu.instance_release(fixture.instance)
    }

    size := u64(64 << 20)
    source := gpu.device_create_buffer(fixture.device, {
        size  = size,
        usage = {.Copy_Src},
    })
    if source == {} {
        return
    }
    dest := gpu.device_create_buffer(fixture.device, {
        size  = size,
        usage = {.Copy_Dst},
    })
    if dest == {} {
        gpu.buffer_release(source)
        return
    }

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        gpu.buffer_release(source)
        gpu.buffer_release(dest)
        return
    }
    for _ in 0 ..< 4 {
        gpu.command_encoder_copy_buffer_to_buffer(encoder, source, 0, dest, 0, size)
    }
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if command_buffer == {} {
        gpu.buffer_release(source)
        gpu.buffer_release(dest)
        return
    }
    gpu.queue_submit(queue, []gpu.Command_Buffer{command_buffer})
    gpu.command_buffer_release(command_buffer)

    calls: int
    future := gpu.queue_on_submitted_work_done(queue, {
        callback  = vk_followup_work_done_callback,
        userdata1 = &calls,
    })
    gpu.buffer_release(source)
    gpu.buffer_release(dest)
    testing.expect(t, future.id != 0, "expected a pending work-done future")
    if future.id == 0 {
        return
    }

    gpu.queue_release(queue)
    queue_released = true

    // Releasing the last application device reference must cancel the pending
    // future before freeing the device state it would otherwise dereference.
    gpu.device_release(fixture.device)
    device_released = true

    instance_impl := gpu._instance_get_internal_impl(fixture.instance)
    {
        sync.guard(&instance_impl.future_mtx)
        pending, found := instance_impl.pending_futures[future.id]
        testing.expect(t, found, "device release unregistered the work-done future")
        if found {
            data := pending.userdata.(gpu.Future_Data_For_Work_Done)
            testing.expect(t, pending.ready, "device release did not mark the future ready")
            testing.expect(
                t,
                !data.owns_device_ref,
                "canceled work-done future kept its device reference",
            )
            testing.expect(
                t,
                data.device == nil,
                "canceled work-done future kept a raw device handle",
            )
        }
    }

    wait_info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(
        fixture.instance,
        []^gpu.Future_Wait_Info{&wait_info},
    )
    testing.expect_value(t, status, gpu.Wait_Status.Success)
    testing.expect(t, wait_info.completed, "the work-done future did not complete")
    testing.expect_value(t, calls, 1)
    testing.expect_value(t, len(instance_impl.pending_futures), 0)
}
