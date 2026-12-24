#+build !js
package vulkan_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Regression tests for Vulkan buffer creation, mapping and lifetime semantics.

@(test)
test_vk_buffer_get_usage_reports_public_usage :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    // Each row picks up implicit internal bits: Vertex adds Copy_Dst, Indirect
    // adds storage uses, and Map_Write adds Copy_Dst for zero initialization.
    usages := [3]gpu.Buffer_Usages{{.Vertex}, {.Indirect}, {.Map_Write}}
    for usage in usages {
        buffer := gpu.device_create_buffer(fixture.device, {
            size  = 16,
            usage = usage,
        })
        testing.expectf(t, buffer != {}, "failed to create buffer with usage %v", usage)
        if buffer == {} {
            continue
        }
        testing.expect_value(t, gpu.buffer_get_usage(buffer), usage)
        gpu.buffer_release(buffer)
    }
}

@(test)
test_vk_buffer_map_offset_points_at_requested_range :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    pattern := u32(0x1234_5678)

    // Sync mapping a partial range must return a pointer at that offset, not at
    // the allocation base.
    sync_buffer := gpu.device_create_buffer(fixture.device, {
        size  = 64,
        usage = {.Map_Write},
    })
    testing.expect(t, sync_buffer != {}, "failed to create sync offset buffer")
    if sync_buffer != {} {
        defer gpu.buffer_release(sync_buffer)
        ptr := gpu.buffer_map_sync(sync_buffer, .Write, 16, 16)
        testing.expect(t, ptr != nil, "partial sync mapping failed")
        if ptr != nil {
            (cast(^u32)ptr)^ = pattern
        }

        // The getter must agree with the mapping pointer at the same offset.
        range_ptr := gpu.buffer_get_const_mapped_range(sync_buffer, 16, 4)
        testing.expect(t, range_ptr != nil, "const range at mapping offset failed")
        if range_ptr != nil {
            testing.expect_value(t, (cast(^u32)range_ptr)^, pattern)
        }
        gpu.buffer_unmap(sync_buffer)

        base := gpu.buffer_map_sync(sync_buffer, .Write, 0, 64)
        testing.expect(t, base != nil, "full mapping after partial write failed")
        if base != nil {
            words := cast([^]u32)base
            testing.expect_value(t, words[0], u32(0))
            testing.expect_value(t, words[4], pattern)
        }
        gpu.buffer_unmap(sync_buffer)
    }

    // The async path resolves through the same range mapping code.
    async_buffer := gpu.device_create_buffer(fixture.device, {
        size  = 64,
        usage = {.Map_Write},
    })
    testing.expect(t, async_buffer != {}, "failed to create async offset buffer")
    if async_buffer != {} {
        defer gpu.buffer_release(async_buffer)
        future := gpu.buffer_map_async(async_buffer, .Write, 16, 16, {})
        info := gpu.Future_Wait_Info {
            future = future,
        }
        status := gpu.instance_wait_any(fixture.instance, []^gpu.Future_Wait_Info{&info})
        testing.expect_value(t, status, gpu.Wait_Status.Success)

        ptr := gpu.buffer_get_mapped_range(async_buffer, 16, 16)
        testing.expect(t, ptr != nil, "partial async mapping was not handed out")
        if ptr != nil {
            (cast(^u32)ptr)^ = pattern
        }
        gpu.buffer_unmap(async_buffer)

        base := gpu.buffer_map_sync(async_buffer, .Write, 0, 64)
        testing.expect(t, base != nil, "full mapping after async write failed")
        if base != nil {
            words := cast([^]u32)base
            testing.expect_value(t, words[0], u32(0))
            testing.expect_value(t, words[4], pattern)
        }
        gpu.buffer_unmap(async_buffer)
    }
}

@(test)
test_vk_buffer_map_sync_rejects_pending_mapping :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Map_Read},
    })
    testing.expect(t, buffer != {}, "failed to create pending mapping buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    future := gpu.buffer_map_async(buffer, .Read, 0, 16, {})
    testing.expect(t, future.id != 0, "map_async did not register a future")

    // A synchronous map must not overwrite the pending request.
    gpu.device_push_error_scope(fixture.device, .Validation)
    ptr := gpu.buffer_map_sync(buffer, .Read, 0, 16)
    popped := vk_test_pop_error_scope(fixture.device)
    testing.expect(t, ptr == nil, "map_sync while pending returned a pointer")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect_value(t, gpu.buffer_get_map_state(buffer), gpu.Buffer_Map_State.Pending)

    // Unmapping cancels the pending request and drops its future entry.
    gpu.buffer_unmap(buffer)
    testing.expect_value(t, gpu.buffer_get_map_state(buffer), gpu.Buffer_Map_State.Unmapped)
}

@(test)
test_vk_buffer_map_sync_write_completes_pending_writes :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Map_Write},
    })
    testing.expect(t, buffer != {}, "failed to create pending write buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    // Record a pending clear of this buffer, the same kind of queued write a
    // staged queue_write leaves in the deferred-write batch.
    device_impl := gpu.vk_device_get_impl(fixture.device)
    gpu.vk_deferred_writes_clear_buffer(&device_impl.queue.deferred_writes, buffer, 0, 16)

    values := [4]u32{7, 8, 9, 10}
    ptr := gpu.buffer_map_sync(buffer, .Write, 0, 16)
    testing.expect(t, ptr != nil, "write mapping failed")
    if ptr != nil {
        words := cast([^]u32)ptr
        for value, index in values {
            words[index] = value
        }
    }
    gpu.buffer_unmap(buffer)

    // If the queued clear had not completed before the host write, the flush
    // would run here and overwrite the host values with zeros.
    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, nil)
    _ = gpu.device_poll(fixture.device, true, nil)

    read_ptr := gpu.buffer_map_sync(buffer, .Read, 0, 16)
    testing.expect(t, read_ptr != nil, "readback mapping failed")
    if read_ptr != nil {
        readback := cast([^]u32)read_ptr
        for value, index in values {
            testing.expect_value(t, readback[index], value)
        }
    }
    gpu.buffer_unmap(buffer)
}

@(test)
test_vk_buffer_release_keeps_destroyed_resources_clear :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)

    // A plain release is teardown, not an explicit destroy: it must not trip
    // the destroyed-resource slow path used by bind-group and submit checks.
    released := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Dst},
    })
    testing.expect(t, released != {}, "failed to create release test buffer")
    if released != {} {
        gpu.buffer_release(released)
    }
    testing.expect_value(t, device_impl.destroyed_resources, u64(0))

    destroyed := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Dst},
    })
    testing.expect(t, destroyed != {}, "failed to create destroy test buffer")
    if destroyed != {} {
        gpu.buffer_destroy(destroyed)
        testing.expect_value(t, device_impl.destroyed_resources, u64(1))
        gpu.buffer_release(destroyed)
        testing.expect_value(t, device_impl.destroyed_resources, u64(1))
    }
}

@(test)
test_vk_buffer_unmap_write_emits_host_write_barrier :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    source := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Map_Write, .Copy_Src},
    })
    dest_one := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Dst},
    })
    dest_two := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Dst},
    })
    testing.expect(
        t,
        source != {} && dest_one != {} && dest_two != {},
        "failed to create host write barrier buffers",
    )
    if source == {} || dest_one == {} || dest_two == {} {
        if source != {} {gpu.buffer_release(source)}
        if dest_one != {} {gpu.buffer_release(dest_one)}
        if dest_two != {} {gpu.buffer_release(dest_two)}
        return
    }
    defer gpu.buffer_release(source)
    defer gpu.buffer_release(dest_one)
    defer gpu.buffer_release(dest_two)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    // First GPU use moves the source tracker state from Map_Write to Copy_Src.
    first := [4]u32{1, 2, 3, 4}
    ptr := gpu.buffer_map_sync(source, .Write, 0, 16)
    testing.expect(t, ptr != nil, "first source mapping failed")
    if ptr != nil {
        words := cast([^]u32)ptr
        for value, index in first {
            words[index] = value
        }
    }
    gpu.buffer_unmap(source)

    encoder := gpu.device_create_command_encoder(fixture.device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, source, 0, dest_one, 0, 16)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cb != {} {
        gpu.queue_submit(queue, []gpu.Command_Buffer{cb})
        gpu.command_buffer_release(cb)
        _ = gpu.device_poll(fixture.device, true, nil)
    }

    // Write through the mapping again, then use the buffer as a copy source.
    // Unmapping for write must restore the Map_Write tracker state so this
    // submission emits a HOST_WRITE -> TRANSFER_READ barrier.
    second := [4]u32{5, 6, 7, 8}
    ptr = gpu.buffer_map_sync(source, .Write, 0, 16)
    testing.expect(t, ptr != nil, "second source mapping failed")
    if ptr != nil {
        words := cast([^]u32)ptr
        for value, index in second {
            words[index] = value
        }
    }
    gpu.buffer_unmap(source)

    encoder = gpu.device_create_command_encoder(fixture.device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, source, 0, dest_two, 0, 16)
    cb = gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cb == {} {
        return
    }
    defer gpu.command_buffer_release(cb)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    before := device_impl.barrier_calls
    gpu.queue_submit(queue, []gpu.Command_Buffer{cb})
    after := device_impl.barrier_calls
    testing.expect(
        t,
        after > before,
        "submission after a write mapping did not emit a host-write barrier",
    )
}
