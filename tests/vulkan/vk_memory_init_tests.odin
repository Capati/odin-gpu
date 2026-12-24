#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:testing"

@(private = "file")
vk_mem_test_make_device :: proc(
    required_features: []gpu.Feature_Name,
) -> (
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
        return
    }
    if !gpu.adapter_has_features(adapter, required_features) {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    device = gpu.adapter_create_device(adapter, {
        required_features = required_features,
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {callback = vk_test_swallow_error},
    })
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    ok = true
    return
}

@(private = "file")
vk_mem_test_wait_map :: proc(
    t: ^testing.T,
    instance: gpu.Instance,
    buffer: gpu.Buffer,
    size: uint,
) -> (
    []u8,
    bool,
) {
    future := gpu.buffer_map_async(buffer, .Read, 0, size, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    if status != .Success {
        testing.expect(t, false, "readback mapping did not resolve")
        return nil, false
    }
    ptr := gpu.buffer_get_const_mapped_range(buffer, 0, size)
    if ptr == nil {
        testing.expect(t, false, "readback mapping is empty")
        return nil, false
    }
    return ([^]u8)(ptr)[:size], true
}

@(test)
test_vk_uninitialized_copy_sources_read_zero :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    // A buffer copied from an uninitialized source must observe zeros, not
    // whatever the allocator happened to leave in memory.
    src := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Src},
    })
    readback := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Map_Read, .Copy_Dst},
    })
    testing.expect(t, src != {} && readback != {}, "buffer creation failed")
    if src == {} || readback == {} {
        return
    }
    defer gpu.buffer_release(src)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    gpu.command_encoder_copy_buffer_to_buffer(encoder, src, 0, readback, 0, 16)
    buffer_cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if buffer_cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(buffer_cmdbuf)
    gpu.queue_submit(queue, {buffer_cmdbuf})

    bytes, mapped := vk_mem_test_wait_map(t, fixture.instance, readback, 16)
    if !mapped {
        return
    }
    for value, index in bytes {
        testing.expectf(t, value == 0, "buffer copy source byte %d is %d, want 0", index, value)
    }
    gpu.buffer_unmap(readback)

    // Same for a texture copied to a buffer.
    texture := gpu.device_create_texture(fixture.device, {
        size = {width = 4, height = 1, depth_or_array_layers = 1},
        format = .R32_Uint,
        usage = {.Copy_Src},
    })
    tex_readback := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Map_Read, .Copy_Dst},
    })
    testing.expect(t, texture != {} && tex_readback != {}, "texture copy setup failed")
    if texture == {} || tex_readback == {} {
        return
    }
    defer gpu.texture_release(texture)
    defer gpu.buffer_release(tex_readback)

    encoder = gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    gpu.command_encoder_copy_texture_to_buffer(encoder, {texture = texture}, {
        buffer = tex_readback,
        layout = {offset = 0, bytes_per_row = 256, rows_per_image = 1},
    }, {width = 4, height = 1, depth_or_array_layers = 1})
    texture_cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if texture_cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(texture_cmdbuf)
    gpu.queue_submit(queue, {texture_cmdbuf})

    tex_bytes, tex_mapped := vk_mem_test_wait_map(t, fixture.instance, tex_readback, 16)
    if !tex_mapped {
        return
    }
    for value, index in tex_bytes {
        testing.expectf(t, value == 0, "texture copy source byte %d is %d, want 0", index, value)
    }
    gpu.buffer_unmap(tex_readback)
}

@(test)
test_vk_buffer_init_after_recording_preserves_write :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    source := gpu.device_create_buffer(fixture.device, {
        size  = 8,
        usage = {.Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(fixture.device, {
        size  = 8,
        usage = {.Copy_Dst, .Map_Read},
    })
    testing.expect(t, source != {} && readback != {}, "buffer creation failed")
    if source == {} || readback == {} {
        if source != {} {gpu.buffer_release(source)}
        if readback != {} {gpu.buffer_release(readback)}
        return
    }
    defer gpu.buffer_release(source)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    gpu.command_encoder_copy_buffer_to_buffer(encoder, source, 0, readback, 0, 4)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, source, 4, readback, 4, 4)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cb == {} {
        return
    }
    defer gpu.command_buffer_release(cb)

    // The host write happens after recording the copies but before submit. It
    // initializes the first source range, so that copy must not emit a zero
    // fill, while the second range still needs its zero initialization.
    values := [4]u8{1, 2, 3, 4}
    gpu.queue_write_buffer_raw(queue, source, 0, rawptr(&values[0]), 4)
    gpu.queue_submit(queue, {cb})

    bytes, mapped := vk_mem_test_wait_map(t, fixture.instance, readback, 8)
    if !mapped {
        return
    }
    expected := [8]u8{1, 2, 3, 4, 0, 0, 0, 0}
    for value, index in bytes {
        testing.expectf(
            t,
            value == expected[index],
            "readback byte %d is %d, want %d",
            index,
            value,
            expected[index],
        )
    }
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_compute_pass_flushes_barrier_between_dispatches :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)
    device := fixture.device

    write_src := `
@group(0) @binding(0) var tex: texture_storage_2d<r32uint, read_write>;

@compute @workgroup_size(1)
fn main() {
    textureStore(tex, vec2<i32>(0, 0), vec4<u32>(42u, 0u, 0u, 0u));
}
`
    read_src := `
@group(0) @binding(0) var tex: texture_storage_2d<r32uint, read_write>;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main() {
    let value = textureLoad(tex, vec2<i32>(0, 0));
    out[0] = value.x;
    out[1] = value.y;
    out[2] = value.z;
    out[3] = value.w;
}
`
    write_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = write_src},
    })
    read_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = read_src},
    })
    if write_module == {} || read_module == {} {
        return
    }
    defer gpu.shader_module_release(write_module)
    defer gpu.shader_module_release(read_module)

    write_pipeline := gpu.device_create_compute_pipeline(device, {
        module      = write_module,
        entry_point = "main",
    })
    read_pipeline := gpu.device_create_compute_pipeline(device, {
        module      = read_module,
        entry_point = "main",
    })
    if write_pipeline == {} || read_pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(write_pipeline)
    defer gpu.compute_pipeline_release(read_pipeline)

    write_layout := gpu.compute_pipeline_get_bind_group_layout(write_pipeline, 0)
    read_layout := gpu.compute_pipeline_get_bind_group_layout(read_pipeline, 0)
    if write_layout == {} || read_layout == {} {
        return
    }

    texture := gpu.device_create_texture(device, {
        usage = {.Storage_Binding, .Copy_Src, .Copy_Dst},
        format = .R32_Uint,
        size = {width = 1, height = 1, depth_or_array_layers = 1},
    })
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    out_buffer := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Map_Read, .Copy_Dst},
    })
    if out_buffer == {} || readback == {} {
        return
    }
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)

    write_group := gpu.device_create_bind_group(device, {
        layout  = write_layout,
        entries = {
            {binding = 0, resource = gpu.Texture_View_Binding_Resource(view)},
        },
    })
    read_group := gpu.device_create_bind_group(device, {
        layout  = read_layout,
        entries = {
            {binding = 0, resource = gpu.Texture_View_Binding_Resource(view)},
            {
                binding = 1,
                resource = gpu.Buffer_Binding{buffer = out_buffer, size = gpu.WHOLE_SIZE},
            },
        },
    })
    if write_group == {} || read_group == {} {
        return
    }
    defer gpu.bind_group_release(write_group)
    defer gpu.bind_group_release(read_group)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)
    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, write_pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, write_group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_set_pipeline(pass, read_pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, read_group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out_buffer, 0, readback, 0, 16)
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, {cmdbuf})

    values, mapped := vk_mem_test_wait_map(t, fixture.instance, readback, 16)
    if !mapped {
        return
    }
    u32s := cast(^[4]u32)raw_data(values)
    testing.expectf(t, u32s[0] == 42, "second dispatch read %d, want 42", u32s[0])
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_render_pass_discard_then_load_reads_zero :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    texture := gpu.device_create_texture(fixture.device, {
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        format = .RGBA8_Unorm,
        usage = {.Render_Attachment, .Copy_Src, .Copy_Dst},
    })
    testing.expect(t, texture != {}, "attachment texture creation failed")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    if view == {} {
        testing.expect(t, false, "attachment view creation failed")
        return
    }
    defer gpu.texture_view_release(view)

    readback := gpu.device_create_buffer(fixture.device, {
        size  = 256 * 4,
        usage = {.Map_Read, .Copy_Dst},
    })
    if readback == {} {
        testing.expect(t, false, "readback buffer creation failed")
        return
    }
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    // Pass A clears red and discards the store, leaving the texture undefined.
    attachment := gpu.Render_Pass_Color_Attachment {
        view = view,
        ops = {load = .Clear, store = .Discard, clear_value = gpu.COLOR_RED},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
    })
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

    // Pass B loads the undefined texture. WebGPU requires the load to observe
    // zeroed memory, not pass A's discarded red pixels.
    attachment.ops = {
        load  = .Load,
        store = .Store,
    }
    pass = gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
    })
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

    gpu.command_encoder_copy_texture_to_buffer(encoder, {texture = texture}, {
        buffer = readback,
        layout = {offset = 0, bytes_per_row = 256, rows_per_image = 4},
    }, {width = 4, height = 4, depth_or_array_layers = 1})
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, {cmdbuf})

    bytes, mapped := vk_mem_test_wait_map(t, fixture.instance, readback, 256 * 4)
    if !mapped {
        return
    }
    for row in 0 ..< 4 {
        for x in 0 ..< 4 {
            base := row * 256 + x * 4
            for channel in 0 ..< 4 {
                testing.expectf(
                    t,
                    bytes[base + channel] == 0,
                    "discard->load pixel (%d,%d) channel %d is %d, want 0",
                    x,
                    row,
                    channel,
                    bytes[base + channel],
                )
            }
        }
    }
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_color_attachment_integer_clear_value :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    texture := gpu.device_create_texture(fixture.device, {
        size = {width = 1, height = 1, depth_or_array_layers = 1},
        format = .R32_Uint,
        usage = {.Render_Attachment, .Copy_Src, .Copy_Dst},
    })
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    readback := gpu.device_create_buffer(fixture.device, {
        size  = 4,
        usage = {.Map_Read, .Copy_Dst},
    })
    if readback == {} {
        return
    }
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = []gpu.Render_Pass_Color_Attachment {
            {
                view = view,
                ops = {
                    load        = .Clear,
                    store       = .Store,
                    clear_value = gpu.Color{7, 0, 0, 0},
                },
            },
        },
    })
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        {texture = texture},
        {buffer = readback, layout = {offset = 0, bytes_per_row = 256, rows_per_image = 1}},
        {width = 1, height = 1, depth_or_array_layers = 1},
    )
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, {cmdbuf})

    bytes, mapped := vk_mem_test_wait_map(t, fixture.instance, readback, 4)
    if !mapped {
        return
    }
    value := u32(bytes[0]) | (u32(bytes[1]) << 8) | (u32(bytes[2]) << 16) | (u32(bytes[3]) << 24)
    testing.expectf(t, value == 7, "integer clear value resolved to %d, want 7", value)
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_resolve_target_stores_even_when_color_discards :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    // Pre-fill the resolve target with blue so a dropped resolve is observable.
    resolve_texture := gpu.device_create_texture(fixture.device, {
        size = {width = 2, height = 2, depth_or_array_layers = 1},
        format = .RGBA8_Unorm,
        usage = {.Render_Attachment, .Copy_Src, .Copy_Dst},
    })
    msaa_texture := gpu.device_create_texture(fixture.device, {
        size = {width = 2, height = 2, depth_or_array_layers = 1},
        format = .RGBA8_Unorm,
        sample_count = 4,
        usage = {.Render_Attachment},
    })
    if resolve_texture == {} || msaa_texture == {} {
        return
    }
    defer gpu.texture_release(resolve_texture)
    defer gpu.texture_release(msaa_texture)
    resolve_view := gpu.texture_create_view(resolve_texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    msaa_view := gpu.texture_create_view(msaa_texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    if resolve_view == {} || msaa_view == {} {
        return
    }
    defer gpu.texture_view_release(resolve_view)
    defer gpu.texture_view_release(msaa_view)

    readback := gpu.device_create_buffer(fixture.device, {
        size  = 512,
        usage = {.Map_Read, .Copy_Dst},
    })
    if readback == {} {
        return
    }
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    fill := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = []gpu.Render_Pass_Color_Attachment {
            {
                view = resolve_view,
                ops = {load = .Clear, store = .Store, clear_value = gpu.COLOR_BLUE},
            },
        },
    })
    gpu.render_pass_end(fill)
    gpu.render_pass_release(fill)

    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = []gpu.Render_Pass_Color_Attachment {
            {
                view = msaa_view,
                resolve_target = resolve_view,
                ops = {load = .Clear, store = .Discard, clear_value = gpu.COLOR_RED},
            },
        },
    })
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        {texture = resolve_texture},
        {buffer = readback, layout = {offset = 0, bytes_per_row = 256, rows_per_image = 2}},
        {width = 2, height = 2, depth_or_array_layers = 1},
    )
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, {cmdbuf})

    bytes, mapped := vk_mem_test_wait_map(t, fixture.instance, readback, 512)
    if !mapped {
        return
    }
    testing.expectf(
        t,
        bytes[0] == 255 && bytes[1] == 0 && bytes[2] == 0 && bytes[3] == 255,
        "resolved pixel is (%d,%d,%d,%d), want red",
        bytes[0],
        bytes[1],
        bytes[2],
        bytes[3],
    )
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_clear_compressed_texture_uses_zero_buffer :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_mem_test_make_device(
        []gpu.Feature_Name{.Texture_Compression_BC},
    )
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    texture := gpu.device_create_texture(device, {
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        format = .BC1RGBA_Unorm,
        usage = {.Copy_Src, .Copy_Dst},
    })
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    fill: [8]u8
    for &byte in fill {
        byte = 0xAA
    }
    gpu.queue_write_texture(
        queue,
        {texture = texture},
        fill[:],
        {offset = 0, bytes_per_row = 0, rows_per_image = 0},
        {width = 4, height = 4, depth_or_array_layers = 1},
    )

    readback := gpu.device_create_buffer(device, {
            size  = 256,
            usage = {.Map_Read, .Copy_Dst},
        })
    if readback == {} {
        return
    }
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    gpu.command_encoder_clear_texture(encoder, texture, {aspect = .All})
    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        {texture = texture},
        {buffer = readback, layout = {offset = 0, bytes_per_row = 256, rows_per_image = 1}},
        {width = 4, height = 4, depth_or_array_layers = 1},
    )
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, {cmdbuf})

    bytes, mapped := vk_mem_test_wait_map(t, instance, readback, 256)
    if !mapped {
        return
    }
    for byte, index in bytes[:8] {
        testing.expectf(t, byte == 0, "cleared BC1 block byte %d is %d, want 0", index, byte)
    }
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_clear_wide_compressed_texture_uses_zero_buffer :: proc(t: ^testing.T) {
    instance, adapter, device, ok :=
        vk_mem_test_make_device([]gpu.Feature_Name{.Texture_Compression_BC})
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    // One 16-byte BC7 block row at the downlevel width limit is 32 KiB, so
    // only two block rows fit the 64 KiB shared zero buffer. This regression
    // covers the row budget that used to truncate to zero for wide blocks.
    texture := gpu.device_create_texture(
        device,
        {
            size = {
                width                 = 8192,
                height                = 4,
                depth_or_array_layers = 1,
            },
            format = .BC7RGBA_Unorm,
            usage  = {.Copy_Src, .Copy_Dst},
        },
    )
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    fill: [32768]u8
    for &byte in fill {
        byte = 0xAA
    }

    gpu.queue_write_texture(
        queue,
        {
            texture = texture,
        },
        fill[:],
        {
            offset         = 0,
            bytes_per_row  = 0,
            rows_per_image = 0,
        },
        {
            width                 = 8192,
            height                = 4,
            depth_or_array_layers = 1,
        },
    )

    readback := gpu.device_create_buffer(
        device,
        {
            size  = 256,
            usage = {.Map_Read, .Copy_Dst},
        },
    )
    if readback == {} {
        return
    }
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    gpu.command_encoder_clear_texture(
        encoder,
        texture,
        {
            aspect = .All,
        },
    )

    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        {
            texture = texture,
        },
        {
            buffer = readback,
            layout = {
                offset         = 0,
                bytes_per_row  = 256,
                rows_per_image = 1,
            },
        },
        {
            width                 = 4,
            height                = 4,
            depth_or_array_layers = 1,
        },
    )
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, {cmdbuf})

    bytes, mapped := vk_mem_test_wait_map(t, instance, readback, 256)
    if !mapped {
        return
    }
    for byte, index in bytes[:16] {
        testing.expectf(t, byte == 0, "cleared BC7 block byte %d is %d, want 0", index, byte)
    }
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_render_pass_write_timestamp_inside_pass :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_mem_test_make_device([]gpu.Feature_Name {
        .Timestamp_Query,
        .Timestamp_Query_Inside_Encoders,
        .Timestamp_Query_Inside_Passes,
    })
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    query_set := gpu.device_create_query_set(device, {type = .Timestamp, count = 1})
    if query_set == {} {
        return
    }
    defer gpu.query_set_release(query_set)

    texture := gpu.device_create_texture(device, {
        size = {width = 1, height = 1, depth_or_array_layers = 1},
        format = .RGBA8_Unorm,
        usage = {.Render_Attachment},
    })
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    query_buffer := gpu.device_create_buffer(device, {
        size  = 8,
        usage = {.Query_Resolve, .Copy_Src},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 8,
        usage = {.Map_Read, .Copy_Dst},
    })
    if query_buffer == {} || readback == {} {
        return
    }
    defer gpu.buffer_release(query_buffer)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = []gpu.Render_Pass_Color_Attachment {
            {
                view = view,
                ops = {load = .Clear, store = .Store, clear_value = gpu.COLOR_BLACK},
            },
        },
    })
    gpu.render_pass_write_timestamp(pass, query_set, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

    gpu.command_encoder_resolve_query_set(encoder, query_set, 0, 1, query_buffer, 0)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, query_buffer, 0, readback, 0, 8)
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, {cmdbuf})

    bytes, mapped := vk_mem_test_wait_map(t, instance, readback, 8)
    if !mapped {
        return
    }
    value :=
        u64(bytes[0]) |
        (u64(bytes[1]) << 8) |
        (u64(bytes[2]) << 16) |
        (u64(bytes[3]) << 24) |
        (u64(bytes[4]) << 32) |
        (u64(bytes[5]) << 40) |
        (u64(bytes[6]) << 48) |
        (u64(bytes[7]) << 56)
    testing.expectf(t, value != 0, "timestamp written inside the pass resolved to 0")
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_compute_pass_write_timestamp_inside_pass :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_mem_test_make_device([]gpu.Feature_Name {
        .Timestamp_Query,
        .Timestamp_Query_Inside_Encoders,
        .Timestamp_Query_Inside_Passes,
    })
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    query_set := gpu.device_create_query_set(device, {
        type  = .Timestamp,
        count = 1,
    })
    if query_set == {} {
        return
    }
    defer gpu.query_set_release(query_set)

    query_buffer := gpu.device_create_buffer(device, {
        size  = 8,
        usage = {.Query_Resolve, .Copy_Src},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 8,
        usage = {.Map_Read, .Copy_Dst},
    })
    if query_buffer == {} || readback == {} {
        return
    }
    defer gpu.buffer_release(query_buffer)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_write_timestamp(pass, query_set, 0)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)

    gpu.command_encoder_resolve_query_set(encoder, query_set, 0, 1, query_buffer, 0)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, query_buffer, 0, readback, 0, 8)
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, {cmdbuf})

    bytes, mapped := vk_mem_test_wait_map(t, instance, readback, 8)
    if !mapped {
        return
    }
    value :=
        u64(bytes[0]) |
        (u64(bytes[1]) << 8) |
        (u64(bytes[2]) << 16) |
        (u64(bytes[3]) << 24) |
        (u64(bytes[4]) << 32) |
        (u64(bytes[5]) << 40) |
        (u64(bytes[6]) << 48) |
        (u64(bytes[7]) << 56)
    testing.expectf(t, value != 0, "timestamp written inside the compute pass resolved to 0")
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_compute_pass_pipeline_statistics_queries :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_mem_test_make_device(
        []gpu.Feature_Name{.Pipeline_Statistics_Query},
    )
    if !ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    query_set := gpu.device_create_query_set(device, {
        type                = .Pipeline_Statistics,
        count               = 1,
        pipeline_statistics = []gpu.Pipeline_Statistics_Types{.Compute_Shader_Invocations},
    })
    if query_set == {} {
        return
    }
    defer gpu.query_set_release(query_set)

    query_buffer := gpu.device_create_buffer(device, {
        size  = 8,
        usage = {.Query_Resolve, .Copy_Src},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 8,
        usage = {.Map_Read, .Copy_Dst},
    })
    if query_buffer == {} || readback == {} {
        return
    }
    defer gpu.buffer_release(query_buffer)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_begin_pipeline_statistics_query(pass, query_set, 0)
    gpu.compute_pass_end_pipeline_statistics_query(pass)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)

    gpu.command_encoder_resolve_query_set(encoder, query_set, 0, 1, query_buffer, 0)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, query_buffer, 0, readback, 0, 8)
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, {cmdbuf})

    bytes, mapped := vk_mem_test_wait_map(t, instance, readback, 8)
    if !mapped {
        return
    }
    testing.expectf(t, len(bytes) == 8, "pipeline statistics result size is %d", len(bytes))
    gpu.buffer_unmap(readback)
}
