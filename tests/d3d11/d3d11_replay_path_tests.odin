#+build windows
package d3d11_tests

import "core:testing"

import gpu "../../gpu"


Strip_Draw_Mode :: enum {
    Direct,
    Indirect,
    Multi,
    Multi_Count,
}

d3d11_strip_restart_pass :: proc(
    device: gpu.Device,
    view: gpu.Texture_View,
    pipeline: gpu.Render_Pipeline,
    index_buffer: gpu.Buffer,
    indirect_buffer: gpu.Buffer,
    count_buffer: gpu.Buffer,
    mode: Strip_Draw_Mode,
) {
    encoder := gpu.device_create_command_encoder(device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 1, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_index_buffer(pass, index_buffer, .Uint16, 0, gpu.WHOLE_SIZE)
    switch mode {
    case .Direct:
        gpu.render_pass_draw_indexed(pass, 8, 1, 0, 0, 0)
    case .Indirect:
        gpu.render_pass_draw_indexed_indirect(pass, indirect_buffer, 0)
    case .Multi:
        gpu.render_pass_multi_draw_indexed_indirect(pass, indirect_buffer, 0, 2)
    case .Multi_Count:
        gpu.render_pass_multi_draw_indexed_indirect_count(
            pass,
            indirect_buffer,
            0,
            count_buffer,
            0,
            4,
        )
    }
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)
}

d3d11_read_pixel_rgba8 :: proc(device: gpu.Device, texture: gpu.Texture, x, y: u32) -> [4]u8 {
    out: [4]u8
    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16 * 256,
    })
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_texture_to_buffer(encoder, gpu.Texel_Copy_Texture_Info {
        texture   = texture,
        mip_level = 0,
        origin    = {0, 0, 0},
        aspect    = .All,
    }, gpu.Texel_Copy_Buffer_Info {
        buffer = readback,
        layout = {offset = 0, bytes_per_row = 256, rows_per_image = 0},
    }, gpu.Extent_3D{width = 16, height = 16, depth_or_array_layers = 1})
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    bytes := gpu.buffer_map_sync(readback, .Read, 0, 16 * 256)
    if bytes != nil {
        offset := int(y) * 256 + int(x) * 4
        row := ([^]u8)(bytes)
        out = {row[offset], row[offset + 1], row[offset + 2], row[offset + 3]}
        gpu.buffer_unmap(readback)
    }
    return out
}

@(test)
test_d3d11_queue_write_buffer_deferred_apply :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    size :: 70000 // > 64 KiB upload fast-path threshold
    dst := gpu.device_create_buffer(fixture.device, {
        usage = {.Copy_Dst, .Copy_Src},
        size  = size,
    })
    testing.expect(t, dst != {})
    defer gpu.buffer_destroy(dst)
    defer gpu.buffer_release(dst)
    readback := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = size,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    data := make([]u8, size, context.allocator)
    defer delete(data)
    for i in 0 ..< size {
        data[i] = u8(i * 13 + 7)
    }
    gpu.queue_write_buffer_bytes(queue, dst, 0, data)
    patch := [64]u8{}
    for i in 0 ..< len(patch) {
        patch[i] = u8(0xa0 + i)
    }
    gpu.queue_write_buffer_bytes(queue, dst, 1024, patch[:])
    // Pending host writes are flushed by a submit, even with no command buffers.
    gpu.queue_submit(queue, nil)

    encoder := gpu.device_create_command_encoder(fixture.device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, dst, 0, readback, 0, size)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    out := gpu.buffer_map_sync(readback, .Read, 0, size)
    testing.expect(t, out != nil)
    if out != nil {
        bytes := ([^]u8)(out)[:size]
        expected := data[:]
        for i in 0 ..< len(patch) {
            expected[1024 + i] = patch[i]
        }
        matches := true
        for i in 0 ..< size {
            if bytes[i] != expected[i] {
                matches = false
                break
            }
        }
        testing.expect(t, matches, "deferred queue writes should apply in order")
        gpu.buffer_unmap(readback)
    }
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_strip_restart_split_paths :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    vs_module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_STRIP_RESTART},
    })
    testing.expect(t, vs_module != {})
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, ps_module != {})
    defer gpu.shader_module_release(ps_module)

    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        vertex = {
            module      = vs_module,
            entry_point = "vs_main",
        },
        fragment = &fragment,
        primitive = {
            topology           = .Triangle_Strip,
            strip_index_format = .Uint16,
            front_face         = .CCW,
            cull_mode          = .None,
            polygon_mode       = .Fill,
        },
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)

    texture := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, {
        format    = .RGBA8_Unorm,
        dimension = .D2,
    })
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    index_buffer := gpu.device_create_buffer(fixture.device, {
        usage = {.Index, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, index_buffer != {})
    indices := [8]u16{0, 1, 2, 0xffff, 3, 4, 5, 0xffff}
    gpu.queue_write_buffer(
        queue,
        index_buffer,
        0,
        rawptr(raw_data(indices[:])),
        uint(size_of(indices)),
    )

    indirect_buffer := gpu.device_create_buffer(fixture.device, {
            usage = {.Indirect, .Copy_Dst},
            size  = 40,
        })
    testing.expect(t, indirect_buffer != {})
    defer gpu.buffer_destroy(indirect_buffer)
    defer gpu.buffer_release(indirect_buffer)
    indirect_single := [5]u32{8, 1, 0, 0, 0}
    gpu.queue_write_buffer(
        queue,
        indirect_buffer,
        0,
        rawptr(raw_data(indirect_single[:])),
        uint(size_of(indirect_single)),
    )
    indirect_multi := [10]u32 {
        3,
        1,
        0,
        0,
        0,
        3,
        1,
        4,
        0,
        0,
    }
    gpu.queue_write_buffer(
        queue,
        indirect_buffer,
        0,
        rawptr(raw_data(indirect_multi[:])),
        uint(size_of(indirect_multi)),
    )

    count_buffer := gpu.device_create_buffer(fixture.device, {
            usage = {.Indirect, .Copy_Dst},
            size  = 4,
        })
    testing.expect(t, count_buffer != {})
    defer gpu.buffer_destroy(count_buffer)
    defer gpu.buffer_release(count_buffer)
    count_value := u32(2)
    gpu.queue_write_buffer(
        queue,
        count_buffer,
        0,
        rawptr(&count_value),
        uint(size_of(count_value)),
    )

    // The second multi-draw write overwrites the first at offset 0; write the
    // single-draw arguments back before the indirect checks that need them.
    check_pixels :: proc(t: ^testing.T, device: gpu.Device, texture: gpu.Texture, label: string) {
        center := d3d11_read_pixel_rgba8(device, texture, 8, 8)
        corner := d3d11_read_pixel_rgba8(device, texture, 1, 14)
        testing.expectf(
            t,
            center[1] > 200 && center[0] < 40 && center[2] < 40,
            "%s: center should be green, got %v",
            label,
            center,
        )
        testing.expectf(
            t,
            corner[0] > 200 && corner[1] < 40 && corner[2] < 40,
            "%s: lower-left should be red, got %v",
            label,
            corner,
        )
    }

    d3d11_strip_restart_pass(
        fixture.device,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
        count_buffer,
        .Multi,
    )
    check_pixels(t, fixture.device, texture, "multi draw strip restart")
    // CPU reads of indirect arguments seed the shared host shadow pool.
    indirect_impl := gpu.d3d11_buffer_get_impl(indirect_buffer)
    testing.expect(t, indirect_impl.host_shadow_slot != 0)
    testing.expect(t, indirect_impl.host_shadow_valid)

    if gpu.device_has_feature(fixture.device, .Multi_Draw_Indirect_Count) {
        d3d11_strip_restart_pass(
            fixture.device,
            view,
            pipeline,
            index_buffer,
            indirect_buffer,
            count_buffer,
            .Multi_Count,
        )
        check_pixels(t, fixture.device, texture, "multi draw count strip restart")
        count_impl := gpu.d3d11_buffer_get_impl(count_buffer)
        testing.expect(t, count_impl.host_shadow_slot >= gpu.D3D11_HOST_SHADOW_SMALL_TOKEN_BASE)
        testing.expect(t, count_impl.host_shadow_valid)
    }

    // Restore the single-draw indirect arguments for the indirect path.
    gpu.queue_write_buffer(
        queue,
        indirect_buffer,
        0,
        rawptr(raw_data(indirect_single[:])),
        uint(size_of(indirect_single)),
    )
    d3d11_strip_restart_pass(
        fixture.device,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
        count_buffer,
        .Indirect,
    )
    check_pixels(t, fixture.device, texture, "single indirect strip restart")

    d3d11_strip_restart_pass(
        fixture.device,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
        count_buffer,
        .Direct,
    )
    check_pixels(t, fixture.device, texture, "direct strip restart")

    // Updating the index buffer must invalidate the cached strip split: the
    // re-written indices contain no restart values, so the small red triangle
    // is gone and the lower-left corner is covered by the green strip.
    no_restart := [8]u16{0, 1, 2, 0, 1, 2, 0, 1}
    gpu.queue_write_buffer(
        queue,
        index_buffer,
        0,
        rawptr(raw_data(no_restart[:])),
        uint(size_of(no_restart)),
    )
    d3d11_strip_restart_pass(
        fixture.device,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
        count_buffer,
        .Direct,
    )
    center := d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    corner := d3d11_read_pixel_rgba8(fixture.device, texture, 1, 14)
    testing.expectf(t, center[1] > 200 && center[0] < 40, "cache update center green: %v", center)
    testing.expectf(t, corner[1] > 200 && corner[0] < 40, "cache update corner green: %v", corner)

    // Partial host rewrite while the CPU shadow is valid: indices[4..7] become
    // {3,4,5,restart}, adding the small red triangle back in the lower-left.
    partial := [4]u16{3, 4, 5, 0xffff}
    gpu.queue_write_buffer(
        queue,
        index_buffer,
        8,
        rawptr(raw_data(partial[:])),
        uint(size_of(partial)),
    )
    d3d11_strip_restart_pass(
        fixture.device,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
        count_buffer,
        .Direct,
    )
    center = d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    corner = d3d11_read_pixel_rgba8(fixture.device, texture, 1, 14)
    testing.expectf(
        t,
        center[1] > 200 && center[0] < 40,
        "partial update center green: %v",
        center,
    )
    testing.expectf(t, corner[0] > 200 && corner[1] < 40, "partial update corner red: %v", corner)

    // GPU copy into the index buffer must invalidate the host shadow and force
    // a fresh GPU readback; restore no_restart in the CPU/GPU buffer first.
    gpu.queue_write_buffer(
        queue,
        index_buffer,
        0,
        rawptr(raw_data(no_restart[:])),
        uint(size_of(no_restart)),
    )
    d3d11_strip_restart_pass(
        fixture.device,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
        count_buffer,
        .Direct,
    )
    corner = d3d11_read_pixel_rgba8(fixture.device, texture, 1, 14)
    testing.expectf(
        t,
        corner[1] > 200 && corner[0] < 40,
        "shadow green corner before copy: %v",
        corner,
    )

    copy_src := gpu.device_create_buffer(fixture.device, {
            usage = {.Copy_Dst, .Copy_Src},
            size  = 16,
        })
    testing.expect(t, copy_src != {})
    defer gpu.buffer_destroy(copy_src)
    defer gpu.buffer_release(copy_src)
    gpu.queue_write_buffer(
        queue,
        copy_src,
        0,
        rawptr(raw_data(indices[:])),
        uint(size_of(indices)),
    )
    gpu.queue_submit(queue, nil)
    gpu.device_poll(fixture.device, true, nil)
    copy_encoder := gpu.device_create_command_encoder(fixture.device, {label = "strip copy"})
    testing.expect(t, copy_encoder != {})
    gpu.command_encoder_copy_buffer_to_buffer(copy_encoder, copy_src, 0, index_buffer, 0, 16)
    copy_cb := gpu.command_encoder_finish(copy_encoder)
    gpu.command_encoder_release(copy_encoder)
    gpu.queue_submit(queue, {copy_cb})
    gpu.command_buffer_release(copy_cb)
    d3d11_strip_restart_pass(
        fixture.device,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
        count_buffer,
        .Direct,
    )
    check_pixels(t, fixture.device, texture, "after GPU copy invalidation")

    // GPU clear must also invalidate the shadow: all-zero indices draw nothing,
    // leaving the render-pass clear color (blue) in the target.
    gpu.queue_write_buffer(
        queue,
        index_buffer,
        0,
        rawptr(raw_data(no_restart[:])),
        uint(size_of(no_restart)),
    )
    d3d11_strip_restart_pass(
        fixture.device,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
        count_buffer,
        .Direct,
    )
    clear_encoder := gpu.device_create_command_encoder(fixture.device, {label = "strip clear"})
    testing.expect(t, clear_encoder != {})
    gpu.command_encoder_clear_buffer(clear_encoder, index_buffer, 0, 16)
    clear_cb := gpu.command_encoder_finish(clear_encoder)
    gpu.command_encoder_release(clear_encoder)
    gpu.queue_submit(queue, {clear_cb})
    gpu.command_buffer_release(clear_cb)
    d3d11_strip_restart_pass(
        fixture.device,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
        count_buffer,
        .Direct,
    )
    center = d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    corner = d3d11_read_pixel_rgba8(fixture.device, texture, 1, 14)
    testing.expectf(
        t,
        center[2] > 200 && center[0] < 40 && center[1] < 40,
        "cleared center should stay blue: %v",
        center,
    )
    testing.expectf(
        t,
        corner[2] > 200 && corner[0] < 40 && corner[1] < 40,
        "cleared corner should stay blue: %v",
        corner,
    )

    // The shadow uses a slot in the device's inline pool; releasing the
    // index buffer must return just its slot (other test buffers may still
    // hold their own slots until their deferred releases).
    device_impl := gpu.d3d11_device_get_impl(fixture.device)
    index_impl := gpu.d3d11_buffer_get_impl(index_buffer)
    slot := index_impl.host_shadow_slot
    testing.expect(t, slot != 0)
    slot_live := false
    if slot <= gpu.D3D11_HOST_SHADOW_SLOT_COUNT {
        slot_live = (device_impl.host_shadow_used & (u32(1) << (slot - 1))) != 0
    } else if slot >= gpu.D3D11_HOST_SHADOW_SMALL_TOKEN_BASE &&
       slot < gpu.D3D11_HOST_SHADOW_SMALL_TOKEN_BASE + gpu.D3D11_HOST_SHADOW_SMALL_SLOT_COUNT {
        slot_live =
            (device_impl.host_shadow_small_used &
                (u32(1) << (slot - gpu.D3D11_HOST_SHADOW_SMALL_TOKEN_BASE))) !=
            0
    }
    testing.expect(t, slot_live)
    gpu.buffer_destroy(index_buffer)
    gpu.buffer_release(index_buffer)
    slot_cleared := false
    if slot <= gpu.D3D11_HOST_SHADOW_SLOT_COUNT {
        slot_cleared = (device_impl.host_shadow_used & (u32(1) << (slot - 1))) == 0
    } else if slot >= gpu.D3D11_HOST_SHADOW_SMALL_TOKEN_BASE &&
       slot < gpu.D3D11_HOST_SHADOW_SMALL_TOKEN_BASE + gpu.D3D11_HOST_SHADOW_SMALL_SLOT_COUNT {
        slot_cleared =
            (device_impl.host_shadow_small_used &
                (u32(1) << (slot - gpu.D3D11_HOST_SHADOW_SMALL_TOKEN_BASE))) ==
            0
    }
    testing.expect(t, slot_cleared)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_host_shadow_pool :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    device_impl := gpu.d3d11_device_get_impl(fixture.device)
    testing.expect_value(t, device_impl.host_shadow_used, u32(0))
    testing.expect_value(t, device_impl.host_shadow_small_used, u32(0))

    data: [16]u8
    buffers: [48]gpu.Buffer
    defer for b in buffers {
        if b != {} {
            gpu.buffer_destroy(b)
            gpu.buffer_release(b)
        }
    }
    for i in 0 ..< len(buffers) {
        buffers[i] = gpu.device_create_buffer(fixture.device, {
            usage = {.Index, .Copy_Dst},
            size  = 16,
        })
        testing.expect(t, buffers[i] != {})
        if buffers[i] == {} {
            return
        }
        impl := gpu.d3d11_buffer_get_impl(buffers[i])
        seeded := gpu.d3d11_buffer_seed_host_shadow_full(impl, device_impl, data[:])
        testing.expect(t, seeded)
        if i < gpu.D3D11_HOST_SHADOW_SMALL_SLOT_COUNT {
            testing.expect(
                t,
                impl.host_shadow_slot >= gpu.D3D11_HOST_SHADOW_SMALL_TOKEN_BASE &&
                impl.host_shadow_slot <
                    gpu.D3D11_HOST_SHADOW_SMALL_TOKEN_BASE +
                        gpu.D3D11_HOST_SHADOW_SMALL_SLOT_COUNT,
            )
        } else {
            testing.expect(
                t,
                impl.host_shadow_slot >= 1 &&
                impl.host_shadow_slot <= gpu.D3D11_HOST_SHADOW_SLOT_COUNT,
            )
        }
    }

    // Pool exhausted: another small buffer must fall back without a slot.
    extra := gpu.device_create_buffer(fixture.device, {
            usage = {.Index, .Copy_Dst},
            size  = 16,
        })
    testing.expect(t, extra != {})
    defer if extra != {} {
        gpu.buffer_destroy(extra)
        gpu.buffer_release(extra)
    }
    if extra != {} {
        extra_impl := gpu.d3d11_buffer_get_impl(extra)
        testing.expect(
            t,
            !gpu.d3d11_buffer_seed_host_shadow_full(extra_impl, device_impl, data[:]),
        )
        testing.expect_value(t, extra_impl.host_shadow_slot, u32(0))
    }
    // Oversized buffers always fall back even if slots were available later.
    large := gpu.device_create_buffer(fixture.device, {
        usage = {.Index, .Copy_Dst},
        size  = gpu.D3D11_HOST_SHADOW_SLOT_SIZE + 1,
    })
    testing.expect(t, large != {})
    defer if large != {} {
        gpu.buffer_destroy(large)
        gpu.buffer_release(large)
    }
    if large != {} {
        large_impl := gpu.d3d11_buffer_get_impl(large)
        large_data: [gpu.D3D11_HOST_SHADOW_SLOT_SIZE + 1]u8
        testing.expect(
            t,
            !gpu.d3d11_buffer_seed_host_shadow_full(large_impl, device_impl, large_data[:]),
        )
        testing.expect_value(t, large_impl.host_shadow_slot, u32(0))
    }

    for &b in buffers {
        gpu.buffer_destroy(b)
        gpu.buffer_release(b)
        b = {}
    }
    testing.expect_value(t, device_impl.host_shadow_used, u32(0))
    testing.expect_value(t, device_impl.host_shadow_small_used, u32(0))
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_deferred_viewport_scissor :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    device := fixture.device

    pipeline := d3d11_opt_make_fullscreen_pipeline(device, 1)
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)

    texture := gpu.device_create_texture(device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, {format = .RGBA8_Unorm, dimension = .D2})
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)
    encoder := gpu.device_create_command_encoder(device, {label = "deferred viewport"})
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    // Viewport 8x8, scissor 4x4: deferred until the draw.
    gpu.render_pass_set_viewport(pass, 0, 0, 8, 8, 0, 1)
    gpu.render_pass_set_scissor_rect(pass, 0, 0, 4, 4)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    // Coalesce a second viewport/scissor change before another draw.
    gpu.render_pass_set_viewport(pass, 0, 0, 16, 16, 0, 1)
    gpu.render_pass_set_scissor_rect(pass, 8, 8, 8, 8)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cb := gpu.command_encoder_finish(encoder)
    testing.expect(t, cb != {})
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    _ = gpu.device_poll(device, true, nil)

    inside_first := d3d11_read_pixel_rgba8(device, texture, 1, 1)
    scissored := d3d11_read_pixel_rgba8(device, texture, 5, 1)
    outside_viewport := d3d11_read_pixel_rgba8(device, texture, 10, 1)
    inside_second := d3d11_read_pixel_rgba8(device, texture, 9, 9)
    testing.expectf(
        t,
        inside_first[2] > 180 && inside_first[0] > 40,
        "first draw pixel: %v",
        inside_first,
    )
    testing.expectf(t, scissored[0] < 8 && scissored[2] < 8, "scissored pixel: %v", scissored)
    testing.expectf(
        t,
        outside_viewport[0] < 8 && outside_viewport[2] < 8,
        "outside viewport pixel: %v",
        outside_viewport,
    )
    testing.expectf(
        t,
        inside_second[2] > 180 && inside_second[0] > 40,
        "second draw pixel: %v",
        inside_second,
    )
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_replay_state_cache :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    device := fixture.device
    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    // Render pass: repeated draws reuse cached bind/render state while the
    // built-in first_instance immediate still updates when it changes.
    vs_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_BUILTIN_OFFSETS},
    })
    testing.expect(t, vs_module != {})
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, ps_module != {})
    defer gpu.shader_module_release(ps_module)

    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    pipeline := gpu.device_create_render_pipeline(device, {
        vertex = {module = vs_module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)

    texture := gpu.device_create_texture(device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, {format = .RGBA8_Unorm, dimension = .D2})
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(device, {label = "state cache render"})
    testing.expect(t, encoder != {})
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    testing.expect(t, pass != {})
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw(pass, 3, 1, 1, 0)
    gpu.render_pass_draw(pass, 3, 1, 1, 5)
    gpu.render_pass_draw(pass, 3, 1, 1, 5)
    gpu.render_pass_draw(pass, 3, 1, 1, 0)
    gpu.render_pass_draw(pass, 3, 1, 1, 5)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cb := gpu.command_encoder_finish(encoder)
    testing.expect(t, cb != {})
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    _ = gpu.device_poll(device, true, nil)

    pixels := d3d11_read_pixel_rgba8(device, texture, 8, 8)
    testing.expectf(
        t,
        pixels[0] < 8 && pixels[1] > 240 && pixels[2] < 8,
        "last draw should use first_instance=5: %v",
        pixels,
    )

    // Compute pass: state caching must still switch storage bind groups and
    // keep repeated dispatches correct.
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
    compute_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_COMPUTE_42},
    })
    testing.expect(t, compute_module != {})
    defer gpu.shader_module_release(compute_module)
    compute_pipeline := gpu.device_create_compute_pipeline(device, {
        layout      = layout,
        module      = compute_module,
        entry_point = "cs_main",
    })
    testing.expect(t, compute_pipeline != {})
    defer gpu.compute_pipeline_release(compute_pipeline)

    storage_a := gpu.device_create_buffer(device, {
        usage = {.Storage, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, storage_a != {})
    defer gpu.buffer_destroy(storage_a)
    defer gpu.buffer_release(storage_a)
    storage_b := gpu.device_create_buffer(device, {
        usage = {.Storage, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, storage_b != {})
    defer gpu.buffer_destroy(storage_b)
    defer gpu.buffer_release(storage_b)
    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 32,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)
    group_a := gpu.device_create_bind_group(device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = storage_a,
                    offset = 0,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    testing.expect(t, group_a != {})
    defer gpu.bind_group_release(group_a)
    group_b := gpu.device_create_bind_group(device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = storage_b,
                    offset = 0,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    testing.expect(t, group_b != {})
    defer gpu.bind_group_release(group_b)

    encoder = gpu.device_create_command_encoder(device, {label = "state cache compute"})
    testing.expect(t, encoder != {})
    compute_pass := gpu.command_encoder_begin_compute_pass(encoder, {label = "compute pass"})
    testing.expect(t, compute_pass != {})
    gpu.compute_pass_set_pipeline(compute_pass, compute_pipeline)
    gpu.compute_pass_set_bind_group(compute_pass, 0, group_a)
    gpu.compute_pass_dispatch_workgroups(compute_pass, 1, 1, 1)
    gpu.compute_pass_dispatch_workgroups(compute_pass, 1, 1, 1)
    // Re-setting the identical bind group is a no-op; switching still applies.
    gpu.compute_pass_set_bind_group(compute_pass, 0, group_a)
    gpu.compute_pass_set_bind_group(compute_pass, 0, group_b)
    gpu.compute_pass_dispatch_workgroups(compute_pass, 1, 1, 1)
    gpu.compute_pass_end(compute_pass)
    gpu.compute_pass_release(compute_pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage_a, 0, readback, 0, 16)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage_b, 0, readback, 16, 16)
    cb = gpu.command_encoder_finish(encoder)
    testing.expect(t, cb != {})
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    _ = gpu.device_poll(device, true, nil)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 32)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := ([^]u32)(ptr)
        testing.expect_value(t, values[0], u32(42))
        testing.expect_value(t, values[4], u32(42))
        gpu.buffer_unmap(readback)
    }
    testing.expect_value(t, g_d3d11_test_errors, 0)
}
