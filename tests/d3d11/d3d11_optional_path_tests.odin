#+build windows
package d3d11_tests

import win32 "core:sys/windows"
import "core:testing"

import gpu "../../gpu"

d3d11_path_fixture :: proc(
    overrides: gpu.D3D11_Path_Overrides,
) -> (
    fixture: D3D11_Test_Fixture,
    ok: bool,
) {
    gpu.d3d11_set_path_overrides(overrides)
    defer gpu.d3d11_set_path_overrides({})
    return d3d11_test_fixture()
}

d3d11_path_feature_fixture :: proc(
    features: []gpu.Feature_Name,
    overrides: gpu.D3D11_Path_Overrides,
) -> (
    fixture: D3D11_Test_Fixture,
    ok: bool,
) {
    gpu.d3d11_set_path_overrides(overrides)
    defer gpu.d3d11_set_path_overrides({})
    return d3d11_feature_fixture(features)
}

d3d11_opt_make_fullscreen_pipeline :: proc(
    device: gpu.Device,
    sample_count: u32,
) -> gpu.Render_Pipeline {
    vs_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    if vs_module == {} {
        return {}
    }
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    if ps_module == {} {
        return {}
    }
    defer gpu.shader_module_release(ps_module)
    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    return gpu.device_create_render_pipeline(device, {
        vertex = {
            module      = vs_module,
            entry_point = "vs_main",
        },
        fragment = &fragment,
        primitive = {
            topology     = .Triangle_List,
            front_face   = .CCW,
            cull_mode    = .None,
            polygon_mode = .Fill,
        },
        multisample = {
            count = sample_count,
            mask  = max(u32),
        },
    })
}

d3d11_opt_make_depth_pipeline :: proc(device: gpu.Device) -> gpu.Render_Pipeline {
    vs_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    if vs_module == {} {
        return {}
    }
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    if ps_module == {} {
        return {}
    }
    defer gpu.shader_module_release(ps_module)
    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    depth_state := gpu.DEFAULT_DEPTH_STENCIL_STATE
    depth_state.format = .Depth32_Float
    depth_state.depth_write_enabled = true
    depth_state.depth_compare = .Less
    return gpu.device_create_render_pipeline(device, {
        vertex = {
            module      = vs_module,
            entry_point = "vs_main",
        },
        fragment = &fragment,
        primitive = {
            topology     = .Triangle_List,
            front_face   = .CCW,
            cull_mode    = .None,
            polygon_mode = .Fill,
        },
        depth_stencil = &depth_state,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
}

d3d11_readback_texture_rows :: proc(
    device: gpu.Device,
    texture: gpu.Texture,
    width, height: u32,
    out: []u8,
) -> bool {
    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = u64(len(out)),
    })
    if readback == {} {
        return false
    }
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        gpu.Texel_Copy_Texture_Info{texture = texture, aspect = .All},
        gpu.Texel_Copy_Buffer_Info {
            buffer = readback,
            layout = {bytes_per_row = 256, rows_per_image = height},
        },
        gpu.Extent_3D{width = width, height = height, depth_or_array_layers = 1},
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, uint(len(out)))
    if ptr == nil {
        return false
    }
    copy(out, ([^]u8)(ptr)[:len(out)])
    gpu.buffer_unmap(readback)
    return true
}

d3d11_opt_run_resolve_pass :: proc(
    device: gpu.Device,
    queue: gpu.Queue,
    pipeline: gpu.Render_Pipeline,
    msaa_view, resolved_view: gpu.Texture_View,
    store: gpu.Store_Op,
) {
    encoder := gpu.device_create_command_encoder(device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = msaa_view,
            resolve_target = resolved_view,
            ops = {load = .Clear, store = store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.device_poll(device, true, nil)
}

d3d11_opt_run_depth_pass :: proc(
    device: gpu.Device,
    queue: gpu.Queue,
    ds_view: gpu.Texture_View,
    depth_store, stencil_store: gpu.Store_Op,
) {
    encoder := gpu.device_create_command_encoder(device)
    ds := gpu.Render_Pass_Depth_Stencil_Attachment {
        view = ds_view,
        depth_ops = {load = .Clear, store = depth_store},
        stencil_ops = {load = .Clear, store = stencil_store},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        depth_stencil_attachment = &ds,
    })
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.device_poll(device, true, nil)
}

d3d11_opt_read_buffer :: proc(
    device: gpu.Device,
    queue: gpu.Queue,
    src, dst: gpu.Buffer,
    size: int,
    out: []u8,
) {
    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, src, 0, dst, 0, u64(size))
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    ptr := gpu.buffer_map_sync(dst, .Read, 0, uint(size))
    if ptr != nil {
        copy(out[:size], ([^]u8)(ptr)[:size])
        gpu.buffer_unmap(dst)
    }
}

d3d11_exercise_queue_sync :: proc(t: ^testing.T, instance: gpu.Instance, device: gpu.Device) {
    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    dst := gpu.device_create_buffer(device, {
        usage = {.Copy_Dst, .Copy_Src},
        size  = 64,
    })
    testing.expect(t, dst != {})
    defer gpu.buffer_destroy(dst)
    defer gpu.buffer_release(dst)

    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 64,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    data: [64]u8
    for i in 0 ..< len(data) {
        data[i] = u8(i * 5 + 3)
    }
    gpu.queue_write_buffer_bytes(queue, dst, 0, data[:])
    gpu.queue_submit(queue, nil)

    callback_count: int
    callback := proc "contextless" (
        status: gpu.Queue_Work_Done_Status,
        message: string,
        userdata1, userdata2: rawptr,
    ) {
        if status == .Success {
            (^int)(userdata1)^ += 1
        }
    }
    future := gpu.queue_on_submitted_work_done(queue, {
        callback  = callback,
        userdata1 = &callback_count,
    })
    // The work may already have completed on the fast fence path, in which
    // case the callback fires synchronously and no future is returned.
    if future.id != 0 {
        wait_info := gpu.Future_Wait_Info {
            future = future,
        }
        status := gpu.instance_wait_any(instance, {&wait_info}, max(u64))
        testing.expect_value(t, status, gpu.Wait_Status.Success)
        testing.expect(t, wait_info.completed)
    }
    testing.expect_value(t, callback_count, 1)

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, dst, 0, readback, 0, 64)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    submission := gpu.queue_submit_for_index(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    testing.expect(t, submission != 0)
    testing.expect(t, gpu.device_poll(device, true, &submission))

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 64)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        out := ([^]u8)(ptr)[:64]
        for i in 0 ..< len(data) {
            testing.expect_value(t, out[i], data[i])
        }
        gpu.buffer_unmap(readback)
    }
}

d3d11_verify_deferred_timestamp_resolve :: proc(t: ^testing.T, device: gpu.Device) {
    queries := gpu.device_create_query_set(device, {type = .Timestamp, count = 2})
    testing.expect(t, queries != {})
    defer gpu.query_set_release(queries)

    resolve := gpu.device_create_buffer(device, {
        usage = {.Query_Resolve, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, resolve != {})
    defer gpu.buffer_destroy(resolve)
    defer gpu.buffer_release(resolve)

    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_write_timestamp(encoder, queries, 0)
    gpu.command_encoder_write_timestamp(encoder, queries, 1)
    gpu.command_encoder_resolve_query_set(encoder, queries, 0, 2, resolve, 0)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.device_poll(device, true, nil)

    encoder = gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, resolve, 0, readback, 0, 16)
    command_buffer = gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := (^[2]u64)(ptr)
        testing.expect(t, values[0] != 0)
        testing.expect(t, values[1] != 0)
        testing.expect(t, values[1] >= values[0])
        gpu.buffer_unmap(readback)
    }
}

@(test)
test_d3d11_optional_path_resolution :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    adapter_impl := gpu.d3d11_adapter_get_impl(fixture.adapter)
    impl := gpu.d3d11_device_get_impl(fixture.device)
    caps := adapter_impl.caps
    has_fence_interfaces := impl.d3d_device5 != nil && impl.d3d_context4 != nil
    can_monitor := caps.supports_monitored_fence && has_fence_interfaces
    has_context3 := impl.d3d_context3 != nil

    testing.expect(t, impl.d3d_context1 != nil)
    testing.expect(t, impl.paths.use_update_subresource1_discard)
    testing.expect_value(t, impl.paths.use_discard_view, adapter_impl.desc.VendorId != 0x10DE)
    testing.expect_value(
        t,
        impl.paths.use_map_on_default_buffers,
        caps.supports_map_on_default_buffer,
    )
    testing.expect_value(t, impl.paths.use_clear_view, caps.supports_clear_view)
    testing.expect_value(
        t,
        impl.paths.use_rw_subresource,
        caps.supports_map_on_default_texture && impl.d3d_device3 != nil,
    )
    testing.expect_value(t, impl.paths.use_device_removed_event, impl.d3d_device4 != nil)
    if can_monitor {
        testing.expect_value(t, impl.paths.sync_mode, gpu.D3D11_Sync_Mode.Monitored_Fence)
        testing.expect(t, impl.queue_state.fence != nil)
    } else if has_context3 {
        testing.expect_value(t, impl.paths.sync_mode, gpu.D3D11_Sync_Mode.System_Event)
        testing.expect(t, impl.queue_state.fence == nil)
    } else {
        testing.expect_value(t, impl.paths.sync_mode, gpu.D3D11_Sync_Mode.Event_Query)
        testing.expect(t, impl.queue_state.fence == nil)
    }

    off, off_ok := d3d11_path_fixture({
        discard_view                = .Force_Off,
        update_subresource1_discard = .Force_Off,
        map_on_default_buffers      = .Force_Off,
        clear_view                  = .Force_Off,
        read_write_subresource      = .Force_Off,
        device_removed_event        = .Force_Off,
        sync_mode                   = .Event_Query,
    })
    if !off_ok {
        return
    }
    defer d3d11_test_fixture_destroy(off)
    off_impl := gpu.d3d11_device_get_impl(off.device)
    testing.expect(t, !off_impl.paths.use_discard_view)
    testing.expect(t, !off_impl.paths.use_update_subresource1_discard)
    testing.expect(t, !off_impl.paths.use_map_on_default_buffers)
    testing.expect(t, !off_impl.paths.use_clear_view)
    testing.expect(t, !off_impl.paths.use_rw_subresource)
    testing.expect(t, !off_impl.paths.use_device_removed_event)
    testing.expect(t, off_impl.device_removed_event == nil)
    testing.expect_value(t, off_impl.paths.sync_mode, gpu.D3D11_Sync_Mode.Event_Query)
    testing.expect(t, off_impl.queue_state.fence == nil)

    if can_monitor {
        on, on_ok := d3d11_path_fixture({
            discard_view                = .Force_On,
            update_subresource1_discard = .Force_On,
            map_on_default_buffers      = .Force_On,
            clear_view                  = .Force_On,
            read_write_subresource      = .Force_On,
            device_removed_event        = .Force_On,
            sync_mode                   = .Monitored_Fence,
        })
        if !on_ok {
            return
        }
        defer d3d11_test_fixture_destroy(on)
        on_impl := gpu.d3d11_device_get_impl(on.device)
        testing.expect(t, on_impl.paths.use_discard_view)
        testing.expect(t, on_impl.paths.use_update_subresource1_discard)
        testing.expect_value(
            t,
            on_impl.paths.use_map_on_default_buffers,
            caps.supports_map_on_default_buffer,
        )
        testing.expect_value(t, on_impl.paths.use_clear_view, caps.supports_clear_view)
        testing.expect_value(
            t,
            on_impl.paths.use_rw_subresource,
            caps.supports_map_on_default_texture && on_impl.d3d_device3 != nil,
        )
        testing.expect_value(t, on_impl.paths.use_device_removed_event, on_impl.d3d_device4 != nil)
        testing.expect_value(t, on_impl.paths.sync_mode, gpu.D3D11_Sync_Mode.Monitored_Fence)
        testing.expect(t, on_impl.queue_state.fence != nil)
    }
}

@(test)
test_d3d11_discard_view_paths :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    device := fixture.device
    impl := gpu.d3d11_device_get_impl(device)

    original_discard_path := impl.paths.use_discard_view
    defer impl.paths.use_discard_view = original_discard_path

    pipeline := d3d11_opt_make_fullscreen_pipeline(device, 4)
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)

    msaa := gpu.device_create_texture(device, {
        size         = {4, 4, 1},
        format       = .RGBA8_Unorm,
        usage        = {.Render_Attachment},
        sample_count = 4,
    })
    testing.expect(t, msaa != {})
    defer gpu.texture_destroy(msaa)
    defer gpu.texture_release(msaa)
    msaa_view := gpu.texture_create_view(msaa)
    testing.expect(t, msaa_view != {})
    defer gpu.texture_view_release(msaa_view)

    resolved := gpu.device_create_texture(device, {
        size   = {4, 4, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, resolved != {})
    defer gpu.texture_destroy(resolved)
    defer gpu.texture_release(resolved)
    resolved_view := gpu.texture_create_view(resolved)
    testing.expect(t, resolved_view != {})
    defer gpu.texture_view_release(resolved_view)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    pixels: [4 * 256]u8

    // Store: no discard calls, resolved output correct.
    impl.paths.use_discard_view = true
    before := impl.discard_view_calls
    d3d11_opt_run_resolve_pass(device, queue, pipeline, msaa_view, resolved_view, .Store)
    testing.expect_value(t, impl.discard_view_calls, before)
    testing.expect(t, d3d11_readback_texture_rows(device, resolved, 4, 4, pixels[:]))
    testing.expect(t, abs(int(pixels[0]) - 64) <= 1)
    testing.expect(t, abs(int(pixels[1]) - 128) <= 1)
    testing.expect(t, abs(int(pixels[2]) - 191) <= 1)
    testing.expect_value(t, pixels[3], u8(255))

    // Discard: one DiscardView call, resolve still receives the rendered pixels.
    before = impl.discard_view_calls
    d3d11_opt_run_resolve_pass(device, queue, pipeline, msaa_view, resolved_view, .Discard)
    testing.expect_value(t, impl.discard_view_calls, before + 1)
    testing.expect(t, d3d11_readback_texture_rows(device, resolved, 4, 4, pixels[:]))
    testing.expect(t, abs(int(pixels[0]) - 64) <= 1)
    testing.expect(t, abs(int(pixels[1]) - 128) <= 1)
    testing.expect(t, abs(int(pixels[2]) - 191) <= 1)
    testing.expect_value(t, pixels[3], u8(255))

    // Disabled path: same behavior, no DiscardView calls.
    impl.paths.use_discard_view = false
    before = impl.discard_view_calls
    d3d11_opt_run_resolve_pass(device, queue, pipeline, msaa_view, resolved_view, .Discard)
    testing.expect_value(t, impl.discard_view_calls, before)
    testing.expect(t, d3d11_readback_texture_rows(device, resolved, 4, 4, pixels[:]))
    testing.expect(t, abs(int(pixels[0]) - 64) <= 1)
    testing.expect(t, abs(int(pixels[1]) - 128) <= 1)
    testing.expect(t, abs(int(pixels[2]) - 191) <= 1)
    testing.expect_value(t, pixels[3], u8(255))
    impl.paths.use_discard_view = true

    // Depth/stencil: only discard the DSV when every writable aspect discards.
    ds_tex := gpu.device_create_texture(device, {
        size   = {16, 16, 1},
        format = .Depth24Plus_Stencil8,
        usage  = {.Render_Attachment},
    })
    testing.expect(t, ds_tex != {})
    defer gpu.texture_destroy(ds_tex)
    defer gpu.texture_release(ds_tex)
    ds_view := gpu.texture_create_view(ds_tex)
    testing.expect(t, ds_view != {})
    defer gpu.texture_view_release(ds_view)

    before = impl.discard_view_calls
    d3d11_opt_run_depth_pass(device, queue, ds_view, .Store, .Discard)
    testing.expect_value(t, impl.discard_view_calls, before)
    d3d11_opt_run_depth_pass(device, queue, ds_view, .Discard, .Store)
    testing.expect_value(t, impl.discard_view_calls, before)
    d3d11_opt_run_depth_pass(device, queue, ds_view, .Discard, .Discard)
    testing.expect_value(t, impl.discard_view_calls, before + 1)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_update_subresource1_discard :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    device := fixture.device
    impl := gpu.d3d11_device_get_impl(device)
    original_update_path := impl.paths.use_update_subresource1_discard
    impl.paths.use_update_subresource1_discard = true
    defer impl.paths.use_update_subresource1_discard = original_update_path

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    // --- Buffers -------------------------------------------------------------
    dst := gpu.device_create_buffer(device, {
        usage = {.Copy_Dst, .Copy_Src},
        size  = 64,
    })
    testing.expect(t, dst != {})
    defer gpu.buffer_destroy(dst)
    defer gpu.buffer_release(dst)
    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 64,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    full: [64]u8
    for i in 0 ..< len(full) {
        full[i] = u8(i + 11)
    }
    before := impl.update_discard_calls
    gpu.queue_write_buffer_bytes(queue, dst, 0, full[:])
    gpu.queue_submit(queue, nil)
    gpu.device_poll(device, true, nil)
    testing.expect_value(t, impl.update_discard_calls, before + 1)

    out: [64]u8
    d3d11_opt_read_buffer(device, queue, dst, readback, 64, out[:])
    for i in 0 ..< len(full) {
        testing.expect_value(t, out[i], full[i])
    }

    partial: [16]u8
    for i in 0 ..< len(partial) {
        partial[i] = u8(0xa0 + i)
    }
    before = impl.update_discard_calls
    gpu.queue_write_buffer_bytes(queue, dst, 16, partial[:])
    gpu.queue_submit(queue, nil)
    gpu.device_poll(device, true, nil)
    testing.expect_value(t, impl.update_discard_calls, before)
    d3d11_opt_read_buffer(device, queue, dst, readback, 64, out[:])
    for i in 0 ..< len(full) {
        expected := full[i]
        if i >= 16 && i < 32 {
            expected = partial[i - 16]
        }
        testing.expect_value(t, out[i], expected)
    }

    // Forcing the path off keeps working without calling UpdateSubresource1.
    impl.paths.use_update_subresource1_discard = false
    before = impl.update_discard_calls
    gpu.queue_write_buffer_bytes(queue, dst, 0, full[:])
    gpu.queue_submit(queue, nil)
    gpu.device_poll(device, true, nil)
    testing.expect_value(t, impl.update_discard_calls, before)
    d3d11_opt_read_buffer(device, queue, dst, readback, 64, out[:])
    for i in 0 ..< len(full) {
        testing.expect_value(t, out[i], full[i])
    }
    impl.paths.use_update_subresource1_discard = true

    // --- Textures ------------------------------------------------------------
    tex := gpu.device_create_texture(device, {
        size   = {4, 4, 1},
        format = .RGBA8_Unorm,
        usage  = {.Copy_Dst, .Copy_Src, .Render_Attachment},
    })
    testing.expect(t, tex != {})
    defer gpu.texture_destroy(tex)
    defer gpu.texture_release(tex)

    tex_pixels: [4 * 4 * 4]u8
    for i in 0 ..< len(tex_pixels) {
        tex_pixels[i] = u8(i + 1)
    }
    before = impl.update_discard_calls
    gpu.queue_write_texture(
        queue,
        {texture = tex},
        tex_pixels[:],
        {bytes_per_row = 16, rows_per_image = 4},
        {width = 4, height = 4, depth_or_array_layers = 1},
    )
    gpu.queue_submit(queue, nil)
    gpu.device_poll(device, true, nil)
    testing.expect_value(t, impl.update_discard_calls, before + 1)

    tex_out: [4 * 256]u8
    testing.expect(t, d3d11_readback_texture_rows(device, tex, 4, 4, tex_out[:]))
    for row in 0 ..< 4 {
        for col in 0 ..< 4 * 4 {
            testing.expect_value(t, tex_out[row * 256 + col], tex_pixels[row * 16 + col])
        }
    }

    patch: [2 * 2 * 4]u8
    for i in 0 ..< len(patch) {
        patch[i] = u8(0xe0 + i)
    }
    before = impl.update_discard_calls
    gpu.queue_write_texture(
        queue,
        {texture = tex, origin = {1, 1, 0}},
        patch[:],
        {bytes_per_row = 8, rows_per_image = 2},
        {width = 2, height = 2, depth_or_array_layers = 1},
    )
    gpu.queue_submit(queue, nil)
    gpu.device_poll(device, true, nil)
    testing.expect_value(t, impl.update_discard_calls, before)
    testing.expect(t, d3d11_readback_texture_rows(device, tex, 4, 4, tex_out[:]))
    for row in 0 ..< 4 {
        for x in 0 ..< 4 {
            for comp in 0 ..< 4 {
                expected := tex_pixels[(row * 4 + x) * 4 + comp]
                if row >= 1 && row < 3 && x >= 1 && x < 3 {
                    expected = patch[((row - 1) * 2 + (x - 1)) * 4 + comp]
                }
                testing.expect_value(t, tex_out[row * 256 + x * 4 + comp], expected)
            }
        }
    }

    // Full-subresource copy from an upload buffer also uses the discard path.
    // The upload buffer is CPU-backed (`is_upload`), which routes the copy
    // through the UpdateSubresource path instead of the compute blit.
    src_buf := gpu.device_create_buffer(device, {
        usage = {.Copy_Src, .Map_Write},
        size  = 4 * 256,
    })
    testing.expect(t, src_buf != {})
    defer gpu.buffer_destroy(src_buf)
    defer gpu.buffer_release(src_buf)
    src_ptr := gpu.buffer_map_sync(src_buf, .Write, 0, 4 * 256)
    testing.expect(t, src_ptr != nil)
    if src_ptr != nil {
        src_bytes := ([^]u8)(src_ptr)[:4 * 256]
        for row in 0 ..< 4 {
            copy(src_bytes[row * 256:row * 256 + 16], tex_pixels[row * 16:row * 16 + 16])
        }
        gpu.buffer_unmap(src_buf)
    }

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_buffer_to_texture(encoder, gpu.Texel_Copy_Buffer_Info {
        buffer = src_buf,
        layout = {bytes_per_row = 256, rows_per_image = 4},
    }, gpu.Texel_Copy_Texture_Info {
        texture = tex,
    }, gpu.Extent_3D{width = 4, height = 4, depth_or_array_layers = 1})
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    before = impl.update_discard_calls
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    gpu.device_poll(device, true, nil)
    testing.expect_value(t, impl.update_discard_calls, before + 1)
    testing.expect(t, d3d11_readback_texture_rows(device, tex, 4, 4, tex_out[:]))
    for row in 0 ..< 4 {
        for col in 0 ..< 4 * 4 {
            testing.expect_value(t, tex_out[row * 256 + col], tex_pixels[row * 16 + col])
        }
    }

    // Drawing writes the fixed immediate constant buffer with the discard path.
    pipeline := d3d11_make_fullscreen_pipeline(device, false)
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)
    draw_tex := gpu.device_create_texture(device, {
        size   = {4, 4, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment},
    })
    testing.expect(t, draw_tex != {})
    defer gpu.texture_destroy(draw_tex)
    defer gpu.texture_release(draw_tex)
    draw_view := gpu.texture_create_view(draw_tex)
    testing.expect(t, draw_view != {})
    defer gpu.texture_view_release(draw_view)
    encoder = gpu.device_create_command_encoder(device)
    draw_attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = draw_view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = draw_attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cb = gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    before = impl.update_discard_calls
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    gpu.device_poll(device, true, nil)
    testing.expect_value(t, impl.update_discard_calls, before + 1)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

d3d11_test_map_read_alias :: proc(t: ^testing.T, fixture: D3D11_Test_Fixture, expect_alias: bool) {
    device := fixture.device
    src := gpu.device_create_buffer(device, {
        usage = {.Copy_Src, .Copy_Dst},
        size  = 64,
    })
    testing.expect(t, src != {})
    defer gpu.buffer_destroy(src)
    defer gpu.buffer_release(src)
    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 64,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    rb_impl := gpu.d3d11_buffer_get_impl(readback)
    testing.expect_value(
        t,
        rb_impl.storages[gpu.D3D11_Buffer_Storage_Type.GPU_Writable_Non_Constant_Buffer].mappable_default,
        expect_alias,
    )
    testing.expect(t, rb_impl.storages[gpu.D3D11_Buffer_Storage_Type.Staging].d3d_buffer == nil)

    data: [64]u8
    for i in 0 ..< len(data) {
        data[i] = u8(i * 3 + 7)
    }
    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)
    gpu.queue_write_buffer_bytes(queue, src, 0, data[:])

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, src, 0, readback, 0, 64)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 64)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        bytes := ([^]u8)(ptr)[:64]
        for i in 0 ..< len(data) {
            testing.expect_value(t, bytes[i], data[i])
        }
        gpu.buffer_unmap(readback)
    }
    if expect_alias {
        testing.expect(
            t,
            rb_impl.storages[gpu.D3D11_Buffer_Storage_Type.Staging].d3d_buffer == nil,
        )
        testing.expect(
            t,
            rb_impl.storages[gpu.D3D11_Buffer_Storage_Type.CPU_Writable_Non_Constant_Buffer].d3d_buffer ==
            nil,
        )
    } else {
        testing.expect(
            t,
            rb_impl.storages[gpu.D3D11_Buffer_Storage_Type.Staging].d3d_buffer != nil,
        )
    }

    // Direct host write into the mappable readback storage, then map read.
    patch: [64]u8
    for i in 0 ..< len(patch) {
        patch[i] = u8(0x80 + i)
    }
    gpu.queue_write_buffer_bytes(queue, readback, 0, patch[:])
    gpu.queue_submit(queue, nil)
    gpu.device_poll(device, true, nil)
    ptr = gpu.buffer_map_sync(readback, .Read, 0, 64)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        bytes := ([^]u8)(ptr)[:64]
        for i in 0 ..< len(patch) {
            testing.expect_value(t, bytes[i], patch[i])
        }
        gpu.buffer_unmap(readback)
    }
}

d3d11_test_map_write_storage_alias :: proc(t: ^testing.T, device: gpu.Device) {
    storage := gpu.device_create_buffer(device, {
        usage = {.Map_Write, .Storage, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, storage != {})
    defer gpu.buffer_destroy(storage)
    defer gpu.buffer_release(storage)
    impl := gpu.d3d11_buffer_get_impl(storage)
    testing.expect(
        t,
        impl.storages[gpu.D3D11_Buffer_Storage_Type.GPU_Writable_Non_Constant_Buffer].mappable_default,
    )
    testing.expect(
        t,
        impl.storages[gpu.D3D11_Buffer_Storage_Type.CPU_Writable_Non_Constant_Buffer].d3d_buffer ==
        nil,
    )

    ptr := gpu.buffer_map_sync(storage, .Write, 0, 16)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := (^[4]u32)(ptr)
        values[0] = 7
        values[1] = 9
        values[2] = 11
        values[3] = 13
        gpu.buffer_unmap(storage)
    }

    // Use the same storage as a compute UAV: the shader writes 42 to [0].
    bgl := gpu.device_create_bind_group_layout(device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Storage},
            },
        },
    })
    testing.expect(t, bgl != {})
    defer gpu.bind_group_layout_release(bgl)
    layout := gpu.device_create_pipeline_layout(device, {
        bind_group_layouts = {bgl},
    })
    testing.expect(t, layout != {})
    defer gpu.pipeline_layout_release(layout)
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_COMPUTE_42},
    })
    testing.expect(t, module != {})
    defer gpu.shader_module_release(module)
    pipeline := gpu.device_create_compute_pipeline(device, {
        layout      = layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline != {})
    defer gpu.compute_pipeline_release(pipeline)
    group := gpu.device_create_bind_group(device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry {
                binding = 0,
                resource = gpu.Buffer_Binding{buffer = storage, size = gpu.WHOLE_SIZE},
            },
        },
    })
    testing.expect(t, group != {})
    defer gpu.bind_group_release(group)

    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)
    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage, 0, readback, 0, 16)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)

    out := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, out != nil)
    if out != nil {
        values := (^[4]u32)(out)
        testing.expect_value(t, values[0], u32(42))
        testing.expect_value(t, values[1], u32(9))
        testing.expect_value(t, values[2], u32(11))
        testing.expect_value(t, values[3], u32(13))
        gpu.buffer_unmap(readback)
    }
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_map_on_default_buffers :: proc(t: ^testing.T) {
    caps_fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    caps := gpu.d3d11_adapter_get_impl(caps_fixture.adapter).caps
    d3d11_test_fixture_destroy(caps_fixture)
    if !caps.supports_map_on_default_buffer {
        return
    }

    // Auto path: MapRead buffers use the unified mappable DEFAULT storage.
    auto_fixture, auto_ok := d3d11_test_fixture()
    if !auto_ok {
        return
    }
    defer d3d11_test_fixture_destroy(auto_fixture)
    auto_impl := gpu.d3d11_device_get_impl(auto_fixture.device)
    testing.expect(t, auto_impl.paths.use_map_on_default_buffers)
    d3d11_test_map_read_alias(t, auto_fixture, true)

    // Auto on non-UMA keeps DYNAMIC for MapWrite.
    if gpu.adapter_has_feature(auto_fixture.adapter, .Mappable_Primary_Buffers) {
        write_auto, write_auto_ok := d3d11_path_feature_fixture(
            []gpu.Feature_Name{.Mappable_Primary_Buffers},
            {},
        )
        if write_auto_ok {
            defer d3d11_test_fixture_destroy(write_auto)
            if !caps.is_uma {
                dy := gpu.device_create_buffer(write_auto.device, {
                    usage = {.Map_Write, .Storage, .Copy_Src},
                    size  = 16,
                })
                testing.expect(t, dy != {})
                if dy != {} {
                    defer gpu.buffer_destroy(dy)
                    defer gpu.buffer_release(dy)
                    ptr := gpu.buffer_map_sync(dy, .Write, 0, 16)
                    testing.expect(t, ptr != nil)
                    if ptr != nil {
                        values := (^[4]u32)(ptr)
                        values[0] = 5
                        values[1] = 6
                        values[2] = 7
                        values[3] = 8
                        gpu.buffer_unmap(dy)
                    }
                    dy_impl := gpu.d3d11_buffer_get_impl(dy)
                    testing.expect(
                        t,
                        !dy_impl.storages[gpu.D3D11_Buffer_Storage_Type.GPU_Writable_Non_Constant_Buffer].mappable_default,
                    )
                    testing.expect(
                        t,
                        dy_impl.storages[gpu.D3D11_Buffer_Storage_Type.CPU_Writable_Non_Constant_Buffer].d3d_buffer !=
                        nil,
                    )
                    // The DYNAMIC fallback storage still must feed GPU storage.
                    readback := gpu.device_create_buffer(write_auto.device, {
                            usage = {.Map_Read, .Copy_Dst},
                            size  = 16,
                        })
                    testing.expect(t, readback != {})
                    if readback != {} {
                        defer gpu.buffer_destroy(readback)
                        defer gpu.buffer_release(readback)
                        queue := gpu.device_get_queue(write_auto.device)
                        defer gpu.queue_release(queue)
                        encoder := gpu.device_create_command_encoder(write_auto.device)
                        gpu.command_encoder_copy_buffer_to_buffer(encoder, dy, 0, readback, 0, 16)
                        cb := gpu.command_encoder_finish(encoder)
                        gpu.command_encoder_release(encoder)
                        gpu.queue_submit(queue, {cb})
                        gpu.command_buffer_release(cb)
                        out := gpu.buffer_map_sync(readback, .Read, 0, 16)
                        testing.expect(t, out != nil)
                        if out != nil {
                            values := (^[4]u32)(out)
                            testing.expect_value(t, values[0], u32(5))
                            testing.expect_value(t, values[1], u32(6))
                            testing.expect_value(t, values[2], u32(7))
                            testing.expect_value(t, values[3], u32(8))
                            gpu.buffer_unmap(readback)
                        }
                    }
                }
            } else {
                d3d11_test_map_write_storage_alias(t, write_auto.device)
            }
        }
    }

    // Forced off: classic DYNAMIC + staging mapping.
    off_fixture, off_ok := d3d11_path_fixture({map_on_default_buffers = .Force_Off})
    if off_ok {
        defer d3d11_test_fixture_destroy(off_fixture)
        off_impl := gpu.d3d11_device_get_impl(off_fixture.device)
        testing.expect(t, !off_impl.paths.use_map_on_default_buffers)
        d3d11_test_map_read_alias(t, off_fixture, false)
    }

    // Forced on on non-UMA: MapWrite+Storage shares a single DEFAULT storage.
    if gpu.adapter_has_feature(auto_fixture.adapter, .Mappable_Primary_Buffers) {
        on_fixture, on_ok := d3d11_path_feature_fixture(
            []gpu.Feature_Name{.Mappable_Primary_Buffers},
            {map_on_default_buffers = .Force_On},
        )
        if on_ok {
            defer d3d11_test_fixture_destroy(on_fixture)
            on_impl := gpu.d3d11_device_get_impl(on_fixture.device)
            testing.expect(t, on_impl.paths.use_map_on_default_buffers)
            d3d11_test_map_read_alias(t, on_fixture, true)
            d3d11_test_map_write_storage_alias(t, on_fixture.device)
        }
    }

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

d3d11_opt_run_clear_color_pass :: proc(
    device: gpu.Device,
    queue: gpu.Queue,
    view: gpu.Texture_View,
    clear: gpu.Color,
) {
    encoder := gpu.device_create_command_encoder(device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store, clear_value = clear}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    gpu.device_poll(device, true, nil)
}

d3d11_opt_run_clear_buffer :: proc(
    device: gpu.Device,
    queue: gpu.Queue,
    buffer: gpu.Buffer,
    offset, size: u64,
) {
    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_clear_buffer(encoder, buffer, offset, size)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    gpu.device_poll(device, true, nil)
}

d3d11_opt_read_buffer_after_copy :: proc(
    device: gpu.Device,
    queue: gpu.Queue,
    src, readback: gpu.Buffer,
    size: int,
    out: []u8,
) -> bool {
    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, src, 0, readback, 0, u64(size))
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    ptr := gpu.buffer_map_sync(readback, .Read, 0, uint(size))
    if ptr == nil {
        return false
    }
    copy(out[:size], ([^]u8)(ptr)[:size])
    gpu.buffer_unmap(readback)
    return true
}

@(test)
test_d3d11_clear_view_paths :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    adapter_impl := gpu.d3d11_adapter_get_impl(fixture.adapter)
    if !adapter_impl.caps.supports_clear_view {
        return
    }
    device := fixture.device
    impl := gpu.d3d11_device_get_impl(device)
    original_clear := impl.paths.use_clear_view
    original_depth := impl.paths.use_clear_view_depth_only
    defer {
        impl.paths.use_clear_view = original_clear
        impl.paths.use_clear_view_depth_only = original_depth
    }
    impl.paths.use_clear_view = true
    impl.paths.use_clear_view_depth_only = adapter_impl.caps.supports_clear_view_depth_only

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    // --- RTV clear ----------------------------------------------------------
    tex := gpu.device_create_texture(device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, tex != {})
    defer gpu.texture_destroy(tex)
    defer gpu.texture_release(tex)
    view := gpu.texture_create_view(tex)
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)
    pixels: [16 * 256]u8

    before := impl.clear_view_calls
    d3d11_opt_run_clear_color_pass(device, queue, view, {0.25, 0.5, 0.75, 1})
    testing.expect_value(t, impl.clear_view_calls, before + 1)
    testing.expect(t, d3d11_readback_texture_rows(device, tex, 16, 16, pixels[:]))
    testing.expect(t, abs(int(pixels[0]) - 64) <= 1)
    testing.expect(t, abs(int(pixels[1]) - 128) <= 1)
    testing.expect(t, abs(int(pixels[2]) - 191) <= 1)
    testing.expect_value(t, pixels[3], u8(255))

    impl.paths.use_clear_view = false
    before = impl.clear_view_calls
    d3d11_opt_run_clear_color_pass(device, queue, view, {0.25, 0.5, 0.75, 1})
    testing.expect_value(t, impl.clear_view_calls, before)
    testing.expect(t, d3d11_readback_texture_rows(device, tex, 16, 16, pixels[:]))
    testing.expect(t, abs(int(pixels[0]) - 64) <= 1)
    testing.expect(t, abs(int(pixels[1]) - 128) <= 1)
    testing.expect(t, abs(int(pixels[2]) - 191) <= 1)
    testing.expect_value(t, pixels[3], u8(255))
    impl.paths.use_clear_view = true

    // --- Buffer range clear via raw UAV ClearView ---------------------------
    buffer := gpu.device_create_buffer(device, {
        usage = {.Copy_Dst, .Copy_Src},
        size  = 256,
    })
    testing.expect(t, buffer != {})
    defer gpu.buffer_destroy(buffer)
    defer gpu.buffer_release(buffer)
    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 256,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    pattern: [256]u8
    for i in 0 ..< len(pattern) {
        pattern[i] = u8(i * 7 + 3)
    }
    out: [256]u8

    for pass in 0 ..< 2 {
        gpu.queue_write_buffer_bytes(queue, buffer, 0, pattern[:])
        gpu.queue_submit(queue, nil)
        gpu.device_poll(device, true, nil)
        before = impl.clear_view_calls
        d3d11_opt_run_clear_buffer(device, queue, buffer, 64, 64)
        if pass == 0 {
            testing.expect_value(t, impl.clear_view_calls, before + 1)
        } else {
            testing.expect_value(t, impl.clear_view_calls, before)
        }
        testing.expect(
            t,
            d3d11_opt_read_buffer_after_copy(device, queue, buffer, readback, 256, out[:]),
        )
        for i in 0 ..< 256 {
            expected := pattern[i]
            if i >= 64 && i < 128 {
                expected = 0
            }
            testing.expect_value(t, out[i], expected)
        }
        impl.paths.use_clear_view = false
    }
    impl.paths.use_clear_view = true

    // --- Depth-only DSV clear ----------------------------------------------
    if adapter_impl.caps.supports_clear_view_depth_only {
        color_tex := gpu.device_create_texture(device, {
            size   = {4, 4, 1},
            format = .RGBA8_Unorm,
            usage  = {.Render_Attachment, .Copy_Src},
        })
        depth_tex := gpu.device_create_texture(device, {
            size   = {4, 4, 1},
            format = .Depth32_Float,
            usage  = {.Render_Attachment},
        })
        pipeline := d3d11_opt_make_depth_pipeline(device)
        testing.expect(t, color_tex != {} && depth_tex != {} && pipeline != {})
        if color_tex != {} && depth_tex != {} && pipeline != {} {
            defer gpu.texture_destroy(color_tex)
            defer gpu.texture_release(color_tex)
            defer gpu.texture_destroy(depth_tex)
            defer gpu.texture_release(depth_tex)
            defer gpu.render_pipeline_release(pipeline)
            color_view := gpu.texture_create_view(color_tex)
            depth_view := gpu.texture_create_view(depth_tex)
            testing.expect(t, color_view != {} && depth_view != {})
            defer gpu.texture_view_release(color_view)
            defer gpu.texture_view_release(depth_view)

            depth_pass :: proc(
                device: gpu.Device,
                queue: gpu.Queue,
                color_view, depth_view: gpu.Texture_View,
                pipeline: gpu.Render_Pipeline,
            ) {
                encoder := gpu.device_create_command_encoder(device)
                attachments := [1]gpu.Render_Pass_Color_Attachment {
                    {
                        view = color_view,
                        ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
                    },
                }
                ds := gpu.Render_Pass_Depth_Stencil_Attachment {
                    view = depth_view,
                    depth_ops = {load = .Clear, store = .Store, clear_value = 0.5},
                }
                pass := gpu.command_encoder_begin_render_pass(encoder, {
                    color_attachments        = attachments[:],
                    depth_stencil_attachment = &ds,
                })
                gpu.render_pass_set_pipeline(pass, pipeline)
                gpu.render_pass_draw(pass, 3, 1, 0, 0)
                gpu.render_pass_end(pass)
                gpu.render_pass_release(pass)
                cb := gpu.command_encoder_finish(encoder)
                gpu.command_encoder_release(encoder)
                gpu.queue_submit(queue, {cb})
                gpu.command_buffer_release(cb)
                gpu.device_poll(device, true, nil)
            }

            color_pixels: [4 * 256]u8

            // ClearView color + ClearView depth-only DSV: +2 calls.
            before = impl.clear_view_calls
            depth_pass(device, queue, color_view, depth_view, pipeline)
            testing.expect_value(t, impl.clear_view_calls, before + 2)
            testing.expect(
                t,
                d3d11_readback_texture_rows(device, color_tex, 4, 4, color_pixels[:]),
            )
            testing.expect(t, int(color_pixels[0]) > 32, "depth test should pass with clear 0.5")

            // Color ClearView + ClearDepthStencilView fallback for DSV: +1 call.
            impl.paths.use_clear_view_depth_only = false
            before = impl.clear_view_calls
            depth_pass(device, queue, color_view, depth_view, pipeline)
            testing.expect_value(t, impl.clear_view_calls, before + 1)
            testing.expect(
                t,
                d3d11_readback_texture_rows(device, color_tex, 4, 4, color_pixels[:]),
            )
            testing.expect(
                t,
                int(color_pixels[0]) > 32,
                "clear depth fallback should pass depth test",
            )
            impl.paths.use_clear_view_depth_only = true
        }
    }

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_read_write_subresource_path :: proc(t: ^testing.T) {
    caps_fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    adapter_impl := gpu.d3d11_adapter_get_impl(caps_fixture.adapter)
    caps := adapter_impl.caps
    has_device3 := gpu.d3d11_device_get_impl(caps_fixture.device).d3d_device3 != nil
    d3d11_test_fixture_destroy(caps_fixture)
    if !caps.supports_map_on_default_texture || !has_device3 {
        return
    }

    fixture, fixture_ok := d3d11_test_fixture()
    if !fixture_ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    device := fixture.device
    impl := gpu.d3d11_device_get_impl(device)
    testing.expect(t, impl.paths.use_rw_subresource)
    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    // Only copy-only textures become CPU-accessible.
    tex := gpu.device_create_texture(device, {
        size   = {4, 4, 1},
        format = .RGBA8_Unorm,
        usage  = {.Copy_Dst, .Copy_Src},
    })
    testing.expect(t, tex != {})
    defer gpu.texture_destroy(tex)
    defer gpu.texture_release(tex)
    tex_impl := gpu.d3d11_texture_get_impl(tex)
    testing.expect(t, tex_impl.cpu_mappable)

    rt_tex := gpu.device_create_texture(device, {
        size   = {4, 4, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, rt_tex != {})
    if rt_tex != {} {
        defer gpu.texture_destroy(rt_tex)
        defer gpu.texture_release(rt_tex)
        testing.expect(t, !gpu.d3d11_texture_get_impl(rt_tex).cpu_mappable)
    }

    pixels: [4 * 4 * 4]u8
    for i in 0 ..< len(pixels) {
        pixels[i] = u8(i + 1)
    }
    before := impl.rw_subresource_calls
    gpu.queue_write_texture(
        queue,
        {texture = tex},
        pixels[:],
        {bytes_per_row = 16, rows_per_image = 4},
        {width = 4, height = 4, depth_or_array_layers = 1},
    )
    gpu.queue_submit(queue, nil)
    gpu.device_poll(device, true, nil)
    // First use zero-initializes the copy-only texture and then writes it.
    testing.expect(t, impl.rw_subresource_calls >= before + 2)

    tex_out: [4 * 256]u8
    before = impl.rw_subresource_calls
    testing.expect(t, d3d11_readback_texture_rows(device, tex, 4, 4, tex_out[:]))
    testing.expect(t, impl.rw_subresource_calls >= before + 1)
    for row in 0 ..< 4 {
        for col in 0 ..< 4 * 4 {
            testing.expect_value(t, tex_out[row * 256 + col], pixels[row * 16 + col])
        }
    }

    // Partial upload preserves bytes outside the box.
    patch: [2 * 2 * 4]u8
    for i in 0 ..< len(patch) {
        patch[i] = u8(0xe0 + i)
    }
    before = impl.rw_subresource_calls
    gpu.queue_write_texture(
        queue,
        {texture = tex, origin = {1, 1, 0}},
        patch[:],
        {bytes_per_row = 8, rows_per_image = 2},
        {width = 2, height = 2, depth_or_array_layers = 1},
    )
    gpu.queue_submit(queue, nil)
    gpu.device_poll(device, true, nil)
    testing.expect_value(t, impl.rw_subresource_calls, before + 1)
    testing.expect(t, d3d11_readback_texture_rows(device, tex, 4, 4, tex_out[:]))
    for row in 0 ..< 4 {
        for x in 0 ..< 4 {
            for comp in 0 ..< 4 {
                expected := pixels[(row * 4 + x) * 4 + comp]
                if row >= 1 && row < 3 && x >= 1 && x < 3 {
                    expected = patch[((row - 1) * 2 + (x - 1)) * 4 + comp]
                }
                testing.expect_value(t, tex_out[row * 256 + x * 4 + comp], expected)
            }
        }
    }

    // Command copy buffer -> texture uses WriteToSubresource for copy-only dst.
    src_buf := gpu.device_create_buffer(device, {
        usage = {.Copy_Dst, .Copy_Src},
        size  = 4 * 256,
    })
    testing.expect(t, src_buf != {})
    defer gpu.buffer_destroy(src_buf)
    defer gpu.buffer_release(src_buf)
    src_data: [4 * 256]u8
    for row in 0 ..< 4 {
        for col in 0 ..< 16 {
            src_data[row * 256 + col] = u8(0x40 + row * 16 + col)
        }
    }
    gpu.queue_write_buffer_bytes(queue, src_buf, 0, src_data[:])
    gpu.queue_submit(queue, nil)
    gpu.device_poll(device, true, nil)
    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_buffer_to_texture(encoder, gpu.Texel_Copy_Buffer_Info {
        buffer = src_buf,
        layout = {bytes_per_row = 256, rows_per_image = 4},
    }, gpu.Texel_Copy_Texture_Info {
        texture = tex,
    }, gpu.Extent_3D{width = 4, height = 4, depth_or_array_layers = 1})
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    before = impl.rw_subresource_calls
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    gpu.device_poll(device, true, nil)
    testing.expect_value(t, impl.rw_subresource_calls, before + 1)
    testing.expect(t, d3d11_readback_texture_rows(device, tex, 4, 4, tex_out[:]))
    for row in 0 ..< 4 {
        for col in 0 ..< 16 {
            testing.expect_value(t, tex_out[row * 256 + col], src_data[row * 256 + col])
        }
    }

    // 3D copy-only texture exercises the depth box path.
    tex3d := gpu.device_create_texture(device, {
        dimension = .D3,
        size      = {2, 2, 2},
        format    = .RGBA8_Unorm,
        usage     = {.Copy_Dst, .Copy_Src},
    })
    testing.expect(t, tex3d != {})
    if tex3d != {} {
        defer gpu.texture_destroy(tex3d)
        defer gpu.texture_release(tex3d)
        testing.expect(t, gpu.d3d11_texture_get_impl(tex3d).cpu_mappable)
        data3d: [2 * 2 * 2 * 4]u8
        for i in 0 ..< len(data3d) {
            data3d[i] = u8(0x20 + i)
        }
        before = impl.rw_subresource_calls
        gpu.queue_write_texture(
            queue,
            {texture = tex3d},
            data3d[:],
            {bytes_per_row = 8, rows_per_image = 2},
            {width = 2, height = 2, depth_or_array_layers = 2},
        )
        gpu.queue_submit(queue, nil)
        gpu.device_poll(device, true, nil)
        testing.expect(t, impl.rw_subresource_calls >= before + 2)

        readback3d := gpu.device_create_buffer(device, {
            usage = {.Map_Read, .Copy_Dst},
            size  = 2 * 2 * 256,
        })
        testing.expect(t, readback3d != {})
        if readback3d != {} {
            defer gpu.buffer_destroy(readback3d)
            defer gpu.buffer_release(readback3d)
            encoder = gpu.device_create_command_encoder(device)
            gpu.command_encoder_copy_texture_to_buffer(
                encoder,
                gpu.Texel_Copy_Texture_Info{texture = tex3d, aspect = .All},
                gpu.Texel_Copy_Buffer_Info {
                    buffer = readback3d,
                    layout = {bytes_per_row = 256, rows_per_image = 2},
                },
                gpu.Extent_3D{width = 2, height = 2, depth_or_array_layers = 2},
            )
            cb = gpu.command_encoder_finish(encoder)
            gpu.command_encoder_release(encoder)
            before = impl.rw_subresource_calls
            gpu.queue_submit(queue, {cb})
            gpu.command_buffer_release(cb)
            gpu.device_poll(device, true, nil)
            testing.expect(t, impl.rw_subresource_calls >= before + 1)
            ptr := gpu.buffer_map_sync(readback3d, .Read, 0, 2 * 2 * 256)
            testing.expect(t, ptr != nil)
            if ptr != nil {
                bytes := ([^]u8)(ptr)
                for layer in 0 ..< 2 {
                    for row in 0 ..< 2 {
                        for col in 0 ..< 2 * 4 {
                            expected := data3d[((layer * 2 + row) * 2) * 4 + col]
                            actual := bytes[(layer * 2 + row) * 256 + col]
                            testing.expect_value(t, actual, expected)
                        }
                    }
                }
                gpu.buffer_unmap(readback3d)
            }
        }
    }

    // Forced off: classic UpdateSubresource + blit/staging path, no CPU access.
    off_fixture, off_ok := d3d11_path_fixture({read_write_subresource = .Force_Off})
    if off_ok {
        defer d3d11_test_fixture_destroy(off_fixture)
        off_device := off_fixture.device
        off_impl := gpu.d3d11_device_get_impl(off_device)
        testing.expect(t, !off_impl.paths.use_rw_subresource)
        off_tex := gpu.device_create_texture(off_device, {
            size   = {4, 4, 1},
            format = .RGBA8_Unorm,
            usage  = {.Copy_Dst, .Copy_Src},
        })
        testing.expect(t, off_tex != {})
        if off_tex != {} {
            defer gpu.texture_destroy(off_tex)
            defer gpu.texture_release(off_tex)
            testing.expect(t, !gpu.d3d11_texture_get_impl(off_tex).cpu_mappable)
            off_queue := gpu.device_get_queue(off_device)
            gpu.queue_write_texture(
                off_queue,
                {texture = off_tex},
                pixels[:],
                {bytes_per_row = 16, rows_per_image = 4},
                {width = 4, height = 4, depth_or_array_layers = 1},
            )
            gpu.queue_submit(off_queue, nil)
            gpu.device_poll(off_device, true, nil)
            testing.expect(t, d3d11_readback_texture_rows(off_device, off_tex, 4, 4, tex_out[:]))
            for row in 0 ..< 4 {
                for col in 0 ..< 16 {
                    testing.expect_value(t, tex_out[row * 256 + col], pixels[row * 16 + col])
                }
            }
            testing.expect_value(t, off_impl.rw_subresource_calls, 0)
            gpu.queue_release(off_queue)
        }
    }

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_device_removed_event :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    device := fixture.device
    impl := gpu.d3d11_device_get_impl(device)
    if !impl.paths.use_device_removed_event || impl.d3d_device4 == nil {
        return
    }
    testing.expect(t, impl.device_removed_registered)
    testing.expect(t, impl.device_removed_event != nil)
    testing.expect(t, !impl.lost)

    future := gpu.device_get_lost_future(device)
    testing.expect(t, future.id != 0)

    // Simulate the asynchronous device-removed notification.
    testing.expect(t, bool(win32.SetEvent(impl.device_removed_event)))
    gpu.device_poll(device, false, nil)
    testing.expect(t, impl.lost)

    wait_info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(fixture.instance, {&wait_info}, u64(0))
    testing.expect_value(t, status, gpu.Wait_Status.Success)
    testing.expect(t, wait_info.completed)
}

@(test)
test_d3d11_queue_sync_modes :: proc(t: ^testing.T) {
    caps_fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    adapter_impl := gpu.d3d11_adapter_get_impl(caps_fixture.adapter)
    base_impl := gpu.d3d11_device_get_impl(caps_fixture.device)
    caps := adapter_impl.caps
    has_fence_interfaces := base_impl.d3d_device5 != nil && base_impl.d3d_context4 != nil
    can_monitor := caps.supports_monitored_fence && has_fence_interfaces
    has_context3 := base_impl.d3d_context3 != nil
    d3d11_test_fixture_destroy(caps_fixture)

    // Event query fallback path, forced on even on fence-capable machines.
    event_fixture, event_ok := d3d11_path_fixture({
        sync_mode = .Event_Query,
    })
    if !event_ok {
        return
    }
    defer d3d11_test_fixture_destroy(event_fixture)
    event_impl := gpu.d3d11_device_get_impl(event_fixture.device)
    testing.expect_value(t, event_impl.paths.sync_mode, gpu.D3D11_Sync_Mode.Event_Query)
    testing.expect_value(t, event_impl.queue_state.sync_mode, gpu.D3D11_Sync_Mode.Event_Query)
    testing.expect(t, event_impl.queue_state.fence == nil)
    d3d11_exercise_queue_sync(t, event_fixture.instance, event_fixture.device)

    // Monitored fence path when the adapter and interfaces support it.
    if can_monitor {
        fence_fixture, fence_ok := d3d11_path_fixture({
            sync_mode = .Monitored_Fence,
        })
        if !fence_ok {
            return
        }
        defer d3d11_test_fixture_destroy(fence_fixture)
        fence_impl := gpu.d3d11_device_get_impl(fence_fixture.device)
        testing.expect_value(t, fence_impl.paths.sync_mode, gpu.D3D11_Sync_Mode.Monitored_Fence)
        testing.expect_value(
            t,
            fence_impl.queue_state.sync_mode,
            gpu.D3D11_Sync_Mode.Monitored_Fence,
        )
        testing.expect(t, fence_impl.queue_state.fence != nil)
        d3d11_exercise_queue_sync(t, fence_fixture.instance, fence_fixture.device)
    }

    // Flush1 + Win32 event path when ID3D11DeviceContext3 is available.
    if has_context3 {
        system_fixture, system_ok := d3d11_path_fixture({
            sync_mode = .System_Event,
        })
        if system_ok {
            defer d3d11_test_fixture_destroy(system_fixture)
            system_impl := gpu.d3d11_device_get_impl(system_fixture.device)
            testing.expect_value(t, system_impl.paths.sync_mode, gpu.D3D11_Sync_Mode.System_Event)
            testing.expect_value(
                t,
                system_impl.queue_state.sync_mode,
                gpu.D3D11_Sync_Mode.System_Event,
            )
            testing.expect(t, system_impl.queue_state.fence == nil)
            d3d11_exercise_queue_sync(t, system_fixture.instance, system_fixture.device)
        }
    }

    // Deferred timestamp resolves work with every queue sync path.
    if gpu.adapter_has_feature(event_fixture.adapter, .Timestamp_Query) {
        ts_event, ts_event_ok := d3d11_path_feature_fixture(
            []gpu.Feature_Name{.Timestamp_Query},
            {sync_mode = .Event_Query},
        )
        if ts_event_ok {
            defer d3d11_test_fixture_destroy(ts_event)
            d3d11_verify_deferred_timestamp_resolve(t, ts_event.device)
        }
        if has_context3 {
            ts_system, ts_system_ok := d3d11_path_feature_fixture(
                []gpu.Feature_Name{.Timestamp_Query},
                {sync_mode = .System_Event},
            )
            if ts_system_ok {
                defer d3d11_test_fixture_destroy(ts_system)
                d3d11_verify_deferred_timestamp_resolve(t, ts_system.device)
            }
        }
        if can_monitor {
            ts_fence, ts_fence_ok := d3d11_path_feature_fixture(
                []gpu.Feature_Name{.Timestamp_Query},
                {sync_mode = .Monitored_Fence},
            )
            if ts_fence_ok {
                defer d3d11_test_fixture_destroy(ts_fence)
                d3d11_verify_deferred_timestamp_resolve(t, ts_fence.device)
            }
        }
    }

    testing.expect_value(t, g_d3d11_test_errors, 0)
}
