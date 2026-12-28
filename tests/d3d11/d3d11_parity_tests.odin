#+build windows
package d3d11_tests

import "core:mem"
import win32 "core:sys/windows"
import "core:testing"

import gpu "../../gpu"

d3d11_feature_fixture :: proc(
    features: []gpu.Feature_Name,
) -> (
    fixture: D3D11_Test_Fixture,
    ok: bool,
) {
    fixture.instance = gpu.create_instance(context.allocator, {backends = {.DX11}})
    if fixture.instance == nil {
        return fixture, false
    }
    fixture.adapter = gpu.instance_create_adapter(fixture.instance, {})
    if fixture.adapter == {} {
        gpu.instance_release(fixture.instance)
        return fixture, false
    }
    descriptor := gpu.Device_Descriptor {
        required_limits   = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        required_features = features,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = d3d11_test_swallow_error,
    }
    fixture.device = gpu.adapter_create_device(fixture.adapter, descriptor)
    if fixture.device == nil {
        gpu.adapter_release(fixture.adapter)
        gpu.instance_release(fixture.instance)
        fixture = {}
        return fixture, false
    }
    g_d3d11_test_errors = 0
    return fixture, true
}

@(test)
test_d3d11_deferred_timestamp_resolve :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    if !gpu.adapter_has_feature(fixture.adapter, .Timestamp_Query) {
        return
    }
    gpu.device_release(fixture.device)
    fixture.device = {}
    featured, featured_ok := d3d11_feature_fixture([]gpu.Feature_Name{.Timestamp_Query})
    if !featured_ok {
        return
    }
    defer d3d11_test_fixture_destroy(featured)

    queries := gpu.device_create_query_set(featured.device, {
        type  = .Timestamp,
        count = 2,
    })
    testing.expect(t, queries != {}, "timestamp query set creation failed")
    defer gpu.query_set_release(queries)

    resolve := gpu.device_create_buffer(featured.device, {
        usage = {.Query_Resolve, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, resolve != {})
    defer gpu.buffer_destroy(resolve)
    defer gpu.buffer_release(resolve)

    readback := gpu.device_create_buffer(featured.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(featured.device)
    gpu.command_encoder_write_timestamp(encoder, queries, 0)
    gpu.command_encoder_write_timestamp(encoder, queries, 1)
    gpu.command_encoder_resolve_query_set(encoder, queries, 0, 2, resolve, 0)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(featured.device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    gpu.device_poll(featured.device, true, nil)

    encoder = gpu.device_create_command_encoder(featured.device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, resolve, 0, readback, 0, 16)
    command_buffer = gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := (^[2]u64)(ptr)
        testing.expect(t, values[0] != 0, "first timestamp should resolve nonzero")
        testing.expect(t, values[1] != 0, "second timestamp should resolve nonzero")
        testing.expect(t, values[1] >= values[0], "timestamps should be monotonic")
        gpu.buffer_unmap(readback)
    }
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_big_integer_clear :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    Case :: struct {
        format: gpu.Texture_Format,
        clear:  gpu.Color,
        expect: [4]u32,
        texels: [4]u32,
    }
    cases := [2]Case {
        {
            format = .R32_Uint,
            clear  = {3735928559.0, 0, 0, 0},
            expect = {0xdeadbeef, 0, 0, 0},
            texels = {1, 0, 0, 0},
        },
        {
            format = .RGBA32_Sint,
            clear  = {-2147483648.0, 2147483647.0, 123456789.0, -42.0},
            expect = {0x80000000, 0x7fffffff, 0x075bcd15, 0xffffffd6},
            texels = {4, 0, 0, 0},
        },
    }

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    for c in cases {
        texture := gpu.device_create_texture(fixture.device, {
            size   = {4, 4, 1},
            format = c.format,
            usage  = {.Render_Attachment, .Copy_Src},
        })
        testing.expect(t, texture != {})
        defer gpu.texture_destroy(texture)
        defer gpu.texture_release(texture)
        view := gpu.texture_create_view(texture)
        testing.expect(t, view != {})
        defer gpu.texture_view_release(view)

        readback := gpu.device_create_buffer(fixture.device, {
            usage = {.Map_Read, .Copy_Dst},
            size  = 1024,
        })
        testing.expect(t, readback != {})
        defer gpu.buffer_destroy(readback)
        defer gpu.buffer_release(readback)

        encoder := gpu.device_create_command_encoder(fixture.device)
        attachments := [1]gpu.Render_Pass_Color_Attachment {
            {
                view = view,
                ops = {load = .Clear, store = .Store, clear_value = c.clear},
            },
        }
        pass := gpu.command_encoder_begin_render_pass(encoder, {
            color_attachments = attachments[:],
        })
        gpu.render_pass_end(pass)
        gpu.render_pass_release(pass)
        gpu.command_encoder_copy_texture_to_buffer(
            encoder,
            gpu.Texel_Copy_Texture_Info{texture = texture},
            gpu.Texel_Copy_Buffer_Info {
                buffer = readback,
                layout = {bytes_per_row = 256, rows_per_image = 4},
            },
            gpu.Extent_3D{width = 4, height = 4, depth_or_array_layers = 1},
        )
        command_buffer := gpu.command_encoder_finish(encoder)
        gpu.command_encoder_release(encoder)
        gpu.queue_submit(queue, {command_buffer})
        gpu.command_buffer_release(command_buffer)

        ptr := gpu.buffer_map_sync(readback, .Read, 0, 1024)
        testing.expect(t, ptr != nil)
        if ptr != nil {
            bytes := ([^]u8)(ptr)[:1024]
            texels := int(c.texels[0])
            stride := 4 * texels
            for row in 0 ..< 4 {
                for x in 0 ..< 4 {
                    addr := row * 256 + x * stride
                    for comp in 0 ..< texels {
                        actual := (^u32)(&bytes[addr + comp * 4])^
                        testing.expectf(
                            t,
                            actual == c.expect[comp],
                            "big integer clear mismatch row %d x %d comp %d: got %08x want %08x",
                            row,
                            x,
                            comp,
                            actual,
                            c.expect[comp],
                        )
                    }
                }
            }
            gpu.buffer_unmap(readback)
        }
        testing.expect_value(t, g_d3d11_test_errors, 0)
    }
}

Blit_Pattern :: enum {
    Bytes,
    Half,
    Float,
}

Blit_Case :: struct {
    format:      gpu.Texture_Format,
    texel_bytes: u32,
    pattern:     Blit_Pattern,
}

@(test)
test_d3d11_compute_blit_roundtrip :: proc(t: ^testing.T) {
    fixture, ok := d3d11_feature_fixture([]gpu.Feature_Name{.Texture_Format_16Bit_Norm})
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    cases := [17]Blit_Case {
        {.R8_Unorm, 1, .Bytes},
        {.RG8_Unorm, 2, .Bytes},
        {.RGBA8_Unorm, 4, .Bytes},
        {.BGRA8_Unorm, 4, .Bytes},
        {.RGBA8_Unorm_Srgb, 4, .Bytes},
        {.BGRA8_Unorm_Srgb, 4, .Bytes},
        {.R8_Snorm, 1, .Bytes},
        {.R8_Uint, 1, .Bytes},
        {.R8_Sint, 1, .Bytes},
        {.R16_Float, 2, .Half},
        {.RGBA16_Float, 8, .Half},
        {.RGBA16_Unorm, 8, .Bytes},
        {.RGBA16_Snorm, 8, .Bytes},
        {.R32_Float, 4, .Float},
        {.RGBA32_Float, 16, .Float},
        {.R32_Uint, 4, .Bytes},
        {.RGBA32_Sint, 16, .Bytes},
    }

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    width := u32(4)
    height := u32(3)
    pitch := u32(256)
    buffer_size := u64(pitch * height)

    half_patterns := [?]u16{0x3c00, 0x3800, 0xc000, 0x4200, 0x0000, 0xbc00}
    float_patterns := [?]f32{1.0, -2.5, 0.125, 123.5}
    expected := make([]u8, int(buffer_size), context.allocator)
    defer delete(expected)
    source_bytes := make([]u8, int(buffer_size), context.allocator)
    defer delete(source_bytes)

    for c in cases {
        mem.zero(raw_data(expected), len(expected))
        mem.zero(raw_data(source_bytes), len(source_bytes))
        pattern_index := 0
        for y in 0 ..< height {
            base := int(y * pitch)
            for x in 0 ..< width {
                texel_base := base + int(x * c.texel_bytes)
                switch c.pattern {
                case .Bytes:
                    for i in 0 ..< int(c.texel_bytes) {
                        source_bytes[texel_base + i] = u8((pattern_index * 37 + i * 11 + 7) & 0xff)
                    }
                    pattern_index += 1
                case .Half:
                    for i in 0 ..< int(c.texel_bytes / 2) {
                        bits := half_patterns[pattern_index % len(half_patterns)]
                        pattern_index += 1
                        source_bytes[texel_base + i * 2] = u8(bits & 0xff)
                        source_bytes[texel_base + i * 2 + 1] = u8(bits >> 8)
                    }
                case .Float:
                    for i in 0 ..< int(c.texel_bytes / 4) {
                        bits := transmute(u32)float_patterns[pattern_index % len(float_patterns)]
                        pattern_index += 1
                        source_bytes[texel_base + i * 4] = u8(bits & 0xff)
                        source_bytes[texel_base + i * 4 + 1] = u8((bits >> 8) & 0xff)
                        source_bytes[texel_base + i * 4 + 2] = u8((bits >> 16) & 0xff)
                        source_bytes[texel_base + i * 4 + 3] = u8((bits >> 24) & 0xff)
                    }
                }
            }
        }
        copy(expected[int(0):int(height * pitch)], source_bytes[int(0):int(height * pitch)])

        texture := gpu.device_create_texture(fixture.device, {
            size   = {width, height, 1},
            format = c.format,
            usage  = {.Copy_Src, .Copy_Dst},
        })
        testing.expectf(t, texture != {}, "texture creation failed for %v", c.format)
        if texture == {} {
            continue
        }
        defer gpu.texture_destroy(texture)
        defer gpu.texture_release(texture)

        source := gpu.device_create_buffer(fixture.device, {
            usage = {.Map_Write, .Copy_Src},
            size  = buffer_size,
        })
        testing.expect(t, source != {})
        defer gpu.buffer_destroy(source)
        defer gpu.buffer_release(source)

        readback := gpu.device_create_buffer(fixture.device, {
            usage = {.Map_Read, .Copy_Dst},
            size  = buffer_size,
        })
        testing.expect(t, readback != {})
        defer gpu.buffer_destroy(readback)
        defer gpu.buffer_release(readback)

        src_ptr := gpu.buffer_map_sync(source, .Write, 0, uint(buffer_size))
        testing.expect(t, src_ptr != nil)
        if src_ptr == nil {
            continue
        }
        mem.copy(src_ptr, raw_data(source_bytes), int(buffer_size))
        gpu.buffer_unmap(source)

        layout := gpu.Texel_Copy_Buffer_Layout {
            offset         = 0,
            bytes_per_row  = pitch,
            rows_per_image = height,
        }
        encoder := gpu.device_create_command_encoder(fixture.device)
        gpu.command_encoder_copy_buffer_to_texture(
            encoder,
            gpu.Texel_Copy_Buffer_Info{buffer = source, layout = layout},
            gpu.Texel_Copy_Texture_Info{texture = texture},
            gpu.Extent_3D{width = width, height = height, depth_or_array_layers = 1},
        )
        gpu.command_encoder_copy_texture_to_buffer(
            encoder,
            gpu.Texel_Copy_Texture_Info{texture = texture},
            gpu.Texel_Copy_Buffer_Info{buffer = readback, layout = layout},
            gpu.Extent_3D{width = width, height = height, depth_or_array_layers = 1},
        )
        command_buffer := gpu.command_encoder_finish(encoder)
        gpu.command_encoder_release(encoder)
        gpu.queue_submit(queue, {command_buffer})
        gpu.command_buffer_release(command_buffer)

        ptr := gpu.buffer_map_sync(readback, .Read, 0, uint(buffer_size))
        testing.expect(t, ptr != nil)
        if ptr != nil {
            actual := ([^]u8)(ptr)[:int(buffer_size)]
            for i in 0 ..< int(buffer_size) {
                if actual[i] != expected[i] {
                    testing.expectf(
                        t,
                        false,
                        "blit mismatch for %v at byte %d: got %02x want %02x",
                        c.format,
                        i,
                        actual[i],
                        expected[i],
                    )
                    break
                }
            }
            gpu.buffer_unmap(readback)
        }
        testing.expect_value(t, g_d3d11_test_errors, 0)
    }
}

@(test)
test_d3d11_compute_blit_layered_textures :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    width := u32(4)
    height := u32(4)
    layers := u32(2)
    pitch := u32(256)
    buffer_size := u64(pitch) * u64(height) * u64(layers)
    expected := make([]u8, int(buffer_size), context.allocator)
    defer delete(expected)
    source_bytes := make([]u8, int(buffer_size), context.allocator)
    defer delete(source_bytes)

    for dimension in ([2]gpu.Texture_Dimension{.D2, .D3}) {
        mem.zero(raw_data(expected), len(expected))
        mem.zero(raw_data(source_bytes), len(source_bytes))
        for z in 0 ..< layers {
            for y in 0 ..< height {
                base := int(z * pitch * height + y * pitch)
                for x in 0 ..< width {
                    for c in 0 ..< 4 {
                        value := u8((z * 71 + y * 29 + x * 13 + u32(c) * 3 + 5) & 0xff)
                        expected[base + int(x * 4) + c] = value
                        source_bytes[base + int(x * 4) + c] = value
                    }
                }
            }
        }
        texture := gpu.device_create_texture(fixture.device, {
            size            = {width, height, layers},
            dimension       = dimension,
            format          = .RGBA8_Unorm,
            usage           = {.Copy_Src, .Copy_Dst},
            mip_level_count = 1,
            sample_count    = 1,
        })
        testing.expectf(t, texture != {}, "texture creation failed for %v", dimension)
        if texture == {} {
            continue
        }
        defer gpu.texture_destroy(texture)
        defer gpu.texture_release(texture)

        source := gpu.device_create_buffer(fixture.device, {
            usage = {.Map_Write, .Copy_Src},
            size  = buffer_size,
        })
        testing.expect(t, source != {})
        defer gpu.buffer_destroy(source)
        defer gpu.buffer_release(source)

        readback := gpu.device_create_buffer(fixture.device, {
            usage = {.Map_Read, .Copy_Dst},
            size  = buffer_size,
        })
        testing.expect(t, readback != {})
        defer gpu.buffer_destroy(readback)
        defer gpu.buffer_release(readback)

        src_ptr := gpu.buffer_map_sync(source, .Write, 0, uint(buffer_size))
        testing.expect(t, src_ptr != nil)
        if src_ptr == nil {
            continue
        }
        mem.copy(src_ptr, raw_data(source_bytes), int(buffer_size))
        gpu.buffer_unmap(source)

        layout := gpu.Texel_Copy_Buffer_Layout {
            bytes_per_row  = pitch,
            rows_per_image = height,
        }
        encoder := gpu.device_create_command_encoder(fixture.device)
        gpu.command_encoder_copy_buffer_to_texture(
            encoder,
            gpu.Texel_Copy_Buffer_Info{buffer = source, layout = layout},
            gpu.Texel_Copy_Texture_Info{texture = texture},
            gpu.Extent_3D{width = width, height = height, depth_or_array_layers = layers},
        )
        gpu.command_encoder_copy_texture_to_buffer(
            encoder,
            gpu.Texel_Copy_Texture_Info{texture = texture},
            gpu.Texel_Copy_Buffer_Info{buffer = readback, layout = layout},
            gpu.Extent_3D{width = width, height = height, depth_or_array_layers = layers},
        )
        command_buffer := gpu.command_encoder_finish(encoder)
        gpu.command_encoder_release(encoder)
        gpu.queue_submit(queue, {command_buffer})
        gpu.command_buffer_release(command_buffer)

        ptr := gpu.buffer_map_sync(readback, .Read, 0, uint(buffer_size))
        testing.expect(t, ptr != nil)
        if ptr != nil {
            actual := ([^]u8)(ptr)[:int(buffer_size)]
            for i in 0 ..< int(buffer_size) {
                if actual[i] != expected[i] {
                    testing.expectf(
                        t,
                        false,
                        "layered blit mismatch for %v at byte %d: got %02x want %02x",
                        dimension,
                        i,
                        actual[i],
                        expected[i],
                    )
                    break
                }
            }
            gpu.buffer_unmap(readback)
        }
        testing.expect_value(t, g_d3d11_test_errors, 0)
    }
}

@(test)
test_d3d11_surface_texture_binding :: proc(t: ^testing.T) {
    g_d3d11_test_errors = 0
    instance := gpu.create_instance(context.allocator, {backends = {.DX11}})
    testing.expect(t, instance != nil)
    if instance == nil {
        return
    }
    defer gpu.instance_release(instance)

    class_buf: [16]u16
    class_name := win32.utf8_to_utf16_buf(class_buf[:], "STATIC")
    hinstance := win32.GetModuleHandleW(nil)
    hwnd := win32.CreateWindowExW(
        0,
        cast(win32.LPCWSTR)raw_data(class_name),
        nil,
        win32.DWORD(win32.WS_POPUP),
        0,
        0,
        8,
        8,
        nil,
        nil,
        win32.HINSTANCE(hinstance),
        nil,
    )
    testing.expect(t, hwnd != nil)
    if hwnd == nil {
        return
    }
    defer win32.DestroyWindow(hwnd)

    surface := gpu.instance_create_surface(instance, {
        label = "surface parity",
        source = gpu.Surface_Source_Windows_HWND {
            hinstance = rawptr(hinstance),
            hwnd      = rawptr(hwnd),
        },
    })
    testing.expect(t, surface != {})
    if surface == {} {
        return
    }
    defer gpu.surface_release(surface)

    adapter := gpu.instance_create_adapter(instance, {compatible_surface = surface})
    testing.expect(t, adapter != {})
    if adapter == {} {
        return
    }
    defer gpu.adapter_release(adapter)

    caps := gpu.surface_get_capabilities(surface, adapter, context.allocator)
    defer gpu.surface_capabilities_free_members(caps, context.allocator)
    testing.expect_value(t, len(caps.formats), 4)
    if len(caps.formats) == 4 {
        testing.expect_value(t, caps.formats[0], gpu.Texture_Format.BGRA8_Unorm)
        testing.expect_value(t, caps.formats[1], gpu.Texture_Format.RGBA8_Unorm)
        testing.expect_value(t, caps.formats[2], gpu.Texture_Format.RGBA16_Float)
        testing.expect_value(t, caps.formats[3], gpu.Texture_Format.RGB10A2_Unorm)
    }
    testing.expect(t, .Texture_Binding in caps.usages, "surface Texture_Binding usage")
    testing.expect(t, .Copy_Src in caps.usages, "surface Copy_Src usage")
    testing.expect(t, .Copy_Dst in caps.usages, "surface Copy_Dst usage")

    alpha_mode := gpu.Composite_Alpha_Mode.Opaque
    for mode in caps.alpha_modes {
        if mode == .Premultiplied {
            alpha_mode = .Premultiplied
            break
        }
    }

    descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = d3d11_test_swallow_error,
    }
    device := gpu.adapter_create_device(adapter, descriptor)
    testing.expect(t, device != {})
    if device == {} {
        return
    }
    defer gpu.device_release(device)

    gpu.surface_configure(surface, {
        device                        = device,
        usage                         = {
            .Render_Attachment,
            .Texture_Binding,
            .Copy_Src,
            .Copy_Dst,
        },
        format                        = .BGRA8_Unorm,
        color_space                   = .Srgb,
        width                         = 8,
        height                        = 8,
        present_mode                  = .Fifo,
        alpha_mode                    = alpha_mode,
        desired_maximum_frame_latency = 2,
    })
    testing.expect_value(t, g_d3d11_test_errors, 0)

    surface_texture := gpu.surface_get_current_texture(surface)
    testing.expect(t, surface_texture.texture != {}, "no swapchain texture")
    if surface_texture.texture == {} {
        gpu.surface_unconfigure(surface)
        return
    }
    repeated_texture := gpu.surface_get_current_texture(surface)
    testing.expect_value(
        t,
        repeated_texture.status,
        gpu.Surface_Get_Current_Texture_Status.Success,
    )
    testing.expect_value(t, repeated_texture.texture, surface_texture.texture)
    view := gpu.texture_create_view(surface_texture.texture)
    testing.expect(t, view != {}, "swapchain texture view creation failed")
    if view == {} {
        _ = gpu.surface_texture_present(surface_texture)
        gpu.surface_unconfigure(surface)
        return
    }

    bgl := gpu.device_create_bind_group_layout(device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Texture_Binding_Layout {
                    sample_type    = .Float,
                    view_dimension = .D2,
                },
            },
        },
    })
    testing.expect(t, bgl != {})
    layout := gpu.device_create_pipeline_layout(device, {bind_group_layouts = {bgl}})
    testing.expect(t, layout != {})
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_TEXTURE_ARRAY_COMP},
    })
    testing.expect(t, module != {})
    pipeline := gpu.device_create_compute_pipeline(device, {
        layout      = layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline != {})
    group := gpu.device_create_bind_group(device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry{binding = 0, resource = view},
        },
    })
    testing.expect(t, group != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    _ = gpu.device_poll(device, true, nil)
    testing.expect_value(t, g_d3d11_test_errors, 0)

    if group != {} {
        gpu.bind_group_release(group)
    }
    if pipeline != {} {
        gpu.compute_pipeline_release(pipeline)
    }
    if module != {} {
        gpu.shader_module_release(module)
    }
    if layout != {} {
        gpu.pipeline_layout_release(layout)
    }
    if bgl != {} {
        gpu.bind_group_layout_release(bgl)
    }
    gpu.texture_view_release(view)
    testing.expect_value(t, gpu.surface_texture_present(surface_texture), gpu.Status.Success)
    testing.expect_value(t, gpu.surface_texture_present(surface_texture), gpu.Status.Error)

    discarded_texture := gpu.surface_get_current_texture(surface)
    testing.expect_value(
        t,
        discarded_texture.status,
        gpu.Surface_Get_Current_Texture_Status.Success,
    )
    testing.expect_value(t, gpu.surface_texture_discard(discarded_texture), gpu.Status.Success)
    testing.expect_value(t, gpu.surface_texture_present(discarded_texture), gpu.Status.Error)
    testing.expect_value(t, gpu.surface_texture_discard(discarded_texture), gpu.Status.Error)

    gpu.queue_release(queue)
    gpu.surface_unconfigure(surface)
    testing.expect_value(t, g_d3d11_test_errors, 0)
}
