#+build windows
package d3d11_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

@(thread_local)
g_d3d11_test_errors: int

d3d11_test_swallow_error :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    g_d3d11_test_errors += 1
}

D3D11_Test_Fixture :: struct {
    instance: gpu.Instance,
    adapter:  gpu.Adapter,
    device:   gpu.Device,
}

d3d11_test_fixture :: proc() -> (fixture: D3D11_Test_Fixture, ok: bool) {
    fixture.instance = gpu.create_instance(context.allocator, {backends = {.DX11}})
    if fixture.instance == nil {
        return fixture, false
    }

    fixture.adapter = gpu.instance_create_adapter(fixture.instance, {})
    if fixture.adapter == {} {
        gpu.instance_release(fixture.instance)
        fixture.instance = nil
        return fixture, false
    }

    descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = d3d11_test_swallow_error,
    }
    fixture.device = gpu.adapter_create_device(fixture.adapter, descriptor)
    if fixture.device == nil {
        gpu.adapter_release(fixture.adapter)
        gpu.instance_release(fixture.instance)
        fixture.adapter = {}
        fixture.instance = nil
        return fixture, false
    }
    g_d3d11_test_errors = 0
    return fixture, true
}

d3d11_test_fixture_destroy :: proc(fixture: D3D11_Test_Fixture) {
    if fixture.device != nil {
        gpu.device_release(fixture.device)
    }
    if fixture.adapter != {} {
        gpu.adapter_release(fixture.adapter)
    }
    if fixture.instance != nil {
        gpu.instance_release(fixture.instance)
    }
}

@(test)
test_d3d11_instance_adapter_device :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    testing.expect_value(t, gpu.instance_backend(fixture.instance), gpu.Backend_Type.D3D11)
    testing.expect_value(t, gpu.device_backend(fixture.device), gpu.Backend_Type.D3D11)
    testing.expect_value(t, gpu.device_get_adapter(fixture.device), fixture.adapter)
    testing.expect_value(t, gpu.device_get_instance(fixture.device), fixture.instance)

    info := gpu.adapter_get_info(fixture.adapter, context.allocator)
    defer gpu.adapter_info_free_members(info, context.allocator)
    testing.expect(t, len(info.name) > 0, "adapter name should not be empty")
    testing.expect_value(t, info.backend, gpu.Backend_Type.D3D11)

    limits := gpu.adapter_get_limits(fixture.adapter)
    testing.expect(t, limits.max_texture_dimension_2d >= 2048)
    testing.expect(t, limits.max_bind_groups >= 4)
    testing.expect_value(t, gpu.device_get_limits(fixture.device), gpu.DEFAULT_DOWNLEVEL_LIMITS)

    testing.expect(t, gpu.adapter_has_feature(fixture.adapter, .Depth_Clip_Control))
    testing.expect(t, gpu.device_has_feature(fixture.device, .Depth_Clip_Control) == false)

    testing.expect(t, gpu.adapter_has_feature(fixture.adapter, .Texture_Compression_BC))
}

@(test)
test_d3d11_buffer_mapping_sync :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        label = "d3d11 mapping test",
        usage = {.Map_Write, .Copy_Src},
        size  = 64,
    })
    testing.expect(t, buffer != {}, "buffer creation failed")
    defer gpu.buffer_release(buffer)

    testing.expect_value(t, gpu.buffer_get_size(buffer), u64(64))
    testing.expect_value(t, gpu.buffer_get_map_state(buffer), gpu.Buffer_Map_State.Unmapped)

    ptr := gpu.buffer_map_sync(buffer, .Write, 0, 64)
    testing.expect(t, ptr != nil, "map_sync write returned nil")
    testing.expect_value(t, gpu.buffer_get_map_state(buffer), gpu.Buffer_Map_State.Mapped)

    bytes := ([^]u8)(ptr)[:64]
    for i in 0 ..< 64 {
        bytes[i] = u8(i * 3 + 1)
    }
    gpu.buffer_unmap(buffer)
    testing.expect_value(t, gpu.buffer_get_map_state(buffer), gpu.Buffer_Map_State.Unmapped)

    read_ptr := gpu.buffer_map_sync(buffer, .Read, 0, 64)
    testing.expect(t, read_ptr != nil, "map_sync read returned nil")
    read_bytes := ([^]u8)(read_ptr)[:64]
    for i in 0 ..< 64 {
        testing.expect_value(t, read_bytes[i], u8(i * 3 + 1))
    }
    gpu.buffer_unmap(buffer)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_buffer_mapping_async :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    callback_count: int
    callback := proc "contextless" (
        status: gpu.Map_Async_Status,
        message: string,
        userdata1, userdata2: rawptr,
    ) {
        if status == .Success {
            (^int)(userdata1)^ += 1
        }
    }

    buffer := gpu.device_create_buffer(fixture.device, {
        label = "d3d11 async map test",
        usage = {.Map_Write, .Copy_Src},
        size  = 32,
    })
    testing.expect(t, buffer != {}, "buffer creation failed")
    defer gpu.buffer_release(buffer)

    future := gpu.buffer_map_async(buffer, .Write, 0, 32, {
        callback  = callback,
        userdata1 = &callback_count,
    })
    testing.expect(t, future.id != 0, "map_async returned empty future")
    testing.expect_value(t, gpu.buffer_get_map_state(buffer), gpu.Buffer_Map_State.Pending)

    wait_info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(fixture.instance, {&wait_info}, 0)
    testing.expect(t, status == .Success || status == .Timed_Out)
    if !wait_info.completed {
        status = gpu.instance_wait_any(fixture.instance, {&wait_info}, max(u64))
    }
    testing.expect_value(t, status, gpu.Wait_Status.Success)
    testing.expect(t, wait_info.completed, "future not completed")
    testing.expect_value(t, callback_count, 1)
    testing.expect_value(t, gpu.buffer_get_map_state(buffer), gpu.Buffer_Map_State.Mapped)

    testing.expect(
        t,
        gpu.buffer_write_mapped_range(buffer, 0, raw_data([]u8{1, 2, 3, 4}), 4) == .Success,
    )
    gpu.buffer_unmap(buffer)
    testing.expect_value(t, gpu.buffer_get_map_state(buffer), gpu.Buffer_Map_State.Unmapped)
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_upload_buffer_emulation :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    upload := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Write, .Copy_Src},
        size  = 64,
    })
    testing.expect(t, upload != {})
    defer gpu.buffer_destroy(upload)
    defer gpu.buffer_release(upload)

    ptr := gpu.buffer_map_sync(upload, .Write, 0, 64)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        bytes := ([^]u8)(ptr)[:64]
        for i in 0 ..< 64 {
            bytes[i] = u8(i + 1)
        }
    }
    gpu.buffer_unmap(upload)

    sub_ptr := gpu.buffer_map_sync(upload, .Write, 16, 16)
    testing.expect(t, sub_ptr != nil)
    if sub_ptr != nil {
        sub := ([^]u8)(sub_ptr)[:16]
        for i in 0 ..< 16 {
            sub[i] = u8(0xa0 + i)
        }
    }
    gpu.buffer_unmap(upload)

    read_ptr := gpu.buffer_map_sync(upload, .Read, 0, 64)
    testing.expect(t, read_ptr != nil)
    if read_ptr != nil {
        bytes := ([^]u8)(read_ptr)[:64]
        for i in 0 ..< 64 {
            expected := u8(i + 1)
            if i >= 16 && i < 32 {
                expected = u8(0xa0 + (i - 16))
            }
            testing.expect_value(t, bytes[i], expected)
        }
    }
    gpu.buffer_unmap(upload)

    base := gpu.device_create_buffer(fixture.device, {
        usage              = {.Map_Write, .Copy_Src},
        size               = 64,
        mapped_at_creation = true,
    })
    testing.expect(t, base != {})
    defer gpu.buffer_destroy(base)
    defer gpu.buffer_release(base)
    testing.expect_value(t, gpu.buffer_get_map_state(base), gpu.Buffer_Map_State.Mapped)
    base_ptr := gpu.buffer_get_mapped_range(base, 0, 64)
    testing.expect(t, base_ptr != nil)
    if base_ptr != nil {
        bytes := ([^]u8)(base_ptr)[:64]
        for i in 0 ..< 64 {
            bytes[i] = u8(i * 2 + 3)
        }
    }
    gpu.buffer_unmap(base)

    patch := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Write, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, patch != {})
    defer gpu.buffer_destroy(patch)
    defer gpu.buffer_release(patch)
    patch_ptr := gpu.buffer_map_sync(patch, .Write, 0, 16)
    testing.expect(t, patch_ptr != nil)
    if patch_ptr != nil {
        bytes := ([^]u8)(patch_ptr)[:16]
        for i in 0 ..< 16 {
            bytes[i] = u8(0x50 + i)
        }
    }
    gpu.buffer_unmap(patch)

    dst := gpu.device_create_buffer(fixture.device, {
        usage = {.Copy_Dst, .Copy_Src},
        size  = 64,
    })
    testing.expect(t, dst != {})
    defer gpu.buffer_destroy(dst)
    defer gpu.buffer_release(dst)

    readback := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 64,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(fixture.device)
    testing.expect(t, encoder != {})
    gpu.command_encoder_copy_buffer_to_buffer(encoder, base, 0, dst, 0, 64)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, patch, 0, dst, 16, 16)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, dst, 0, readback, 0, 64)
    command_buffer := gpu.command_encoder_finish(encoder)
    testing.expect(t, command_buffer != {})
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    out_ptr := gpu.buffer_map_sync(readback, .Read, 0, 64)
    testing.expect(t, out_ptr != nil)
    if out_ptr != nil {
        bytes := ([^]u8)(out_ptr)[:64]
        for i in 0 ..< 64 {
            expected := u8(i * 2 + 3)
            if i >= 16 && i < 32 {
                expected = u8(0x50 + (i - 16))
            }
            testing.expect_value(t, bytes[i], expected)
        }
    }
    gpu.buffer_unmap(readback)

    big_size := u64(64 * 1024 + 16)
    big := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Write, .Copy_Src},
        size  = big_size,
    })
    testing.expect(t, big != {})
    defer gpu.buffer_destroy(big)
    defer gpu.buffer_release(big)
    big_ptr := gpu.buffer_map_sync(big, .Write, 0, uint(big_size))
    testing.expect(t, big_ptr != nil)
    if big_ptr != nil {
        bytes := ([^]u8)(big_ptr)[:int(big_size)]
        bytes[0] = 0x11
        bytes[int(big_size) - 1] = 0x22
    }
    gpu.buffer_unmap(big)
    big_read := gpu.buffer_map_sync(big, .Read, 0, uint(big_size))
    testing.expect(t, big_read != nil)
    if big_read != nil {
        bytes := ([^]u8)(big_read)[:int(big_size)]
        testing.expect_value(t, bytes[0], u8(0x11))
        testing.expect_value(t, bytes[int(big_size) - 1], u8(0x22))
    }
    gpu.buffer_unmap(big)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_texture_view_sampler :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        label  = "d3d11 texture test",
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src, .Copy_Dst, .Texture_Binding},
    })
    testing.expect(t, texture != {}, "texture creation failed")
    defer gpu.texture_release(texture)

    testing.expect_value(t, gpu.texture_get_width(texture), u32(16))
    testing.expect_value(t, gpu.texture_get_height(texture), u32(16))
    testing.expect_value(t, gpu.texture_get_format(texture), gpu.Texture_Format.RGBA8_Unorm)
    testing.expect_value(t, gpu.texture_get_sample_count(texture), u32(1))
    testing.expect_value(t, gpu.texture_get_mip_level_count(texture), u32(1))

    view := gpu.texture_create_view(texture, {
        label     = "d3d11 texture view test",
        format    = .RGBA8_Unorm,
        dimension = .D2,
    })
    testing.expect(t, view != {}, "texture view creation failed")
    defer gpu.texture_view_release(view)

    testing.expect_value(t, gpu.texture_view_get_texture(view), texture)

    sampler := gpu.device_create_sampler(fixture.device, {
        address_mode_u = .Repeat,
        address_mode_v = .Repeat,
        address_mode_w = .Repeat,
        mag_filter     = .Linear,
        min_filter     = .Linear,
        mipmap_filter  = .Linear,
        lod_min_clamp  = 0,
        lod_max_clamp  = 32,
    })
    testing.expect(t, sampler != {}, "sampler creation failed")
    defer gpu.sampler_release(sampler)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_error_scopes :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    popped_status: gpu.Pop_Error_Scope_Status
    popped_type: gpu.Error_Type
    popped_message: string
    callback := proc "contextless" (
        status: gpu.Pop_Error_Scope_Status,
        type: gpu.Error_Type,
        message: string,
        userdata1, userdata2: rawptr,
    ) {
        (^gpu.Pop_Error_Scope_Status)(userdata1)^ = status
        (^gpu.Error_Type)(userdata2)^ = type
    }

    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.gpu_report_validation_error(fixture.device, "test validation error")
    _ = gpu.device_pop_error_scope(fixture.device, {
        callback  = callback,
        userdata1 = &popped_status,
        userdata2 = &popped_type,
    })
    testing.expect_value(t, popped_status, gpu.Pop_Error_Scope_Status.Success)
    testing.expect_value(t, popped_type, gpu.Error_Type.Validation)
    _ = popped_message

    // The captured error never reached the uncaptured callback.
    testing.expect_value(t, g_d3d11_test_errors, 0)
}
