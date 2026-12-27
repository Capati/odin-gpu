#+build windows
package d3d11_tests

import gpu "../../gpu"
import "core:testing"

@(test)
test_d3d11_compute_pipeline_retains_shader_module :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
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

    layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = {bgl},
    })
    testing.expect(t, layout != {})
    defer gpu.pipeline_layout_release(layout)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_COMPUTE_42},
    })
    testing.expect(t, module != {})

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline != {})
    defer gpu.compute_pipeline_release(pipeline)

    // The pipeline must retain the module's compiled shaders on its own.
    gpu.shader_module_release(module)

    storage := gpu.device_create_buffer(fixture.device, {
        usage = {.Storage, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, storage != {})
    defer gpu.buffer_destroy(storage)
    defer gpu.buffer_release(storage)

    readback := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    group := gpu.device_create_bind_group(fixture.device, {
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

    encoder := gpu.device_create_command_encoder(fixture.device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage, 0, readback, 0, 16)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := (^[4]u32)(ptr)
        testing.expect_value(t, values[0], u32(42))
        gpu.buffer_unmap(readback)
    }

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_texture_readback_is_zero_initialized :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        size   = {4, 4, 1},
        format = .RGBA8_Unorm,
        usage  = {.Copy_Src},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)

    readback := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 4 * 256,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(fixture.device)
    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        gpu.Texel_Copy_Texture_Info{texture = texture},
        gpu.Texel_Copy_Buffer_Info {
            buffer = readback,
            layout = {bytes_per_row = 256},
        },
        gpu.Extent_3D{width = 4, height = 4, depth_or_array_layers = 1},
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 4 * 256)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        bytes := ([^]u8)(ptr)[:4 * 256]
        all_zero := true
        for byte in bytes {
            if byte != 0 {
                all_zero = false
                break
            }
        }
        testing.expect(t, all_zero, "uninitialized texture readback should be zeroed")
        gpu.buffer_unmap(readback)
    }

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_render_bundle_draw :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    vs_module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, vs_module != {})
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, ps_module != {})
    defer gpu.shader_module_release(ps_module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        vertex = {module = vs_module, entry_point = "vs_main"},
        fragment = &fragment,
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
    view := gpu.texture_create_view(texture)
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    readback := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 256 * 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    formats := [1]gpu.Texture_Format{.RGBA8_Unorm}
    bundle_encoder := gpu.device_create_render_bundle_encoder(fixture.device, {
        color_formats = formats[:],
        sample_count  = 1,
    })
    testing.expect(t, bundle_encoder != {})
    gpu.render_bundle_encoder_set_pipeline(bundle_encoder, pipeline)
    gpu.render_bundle_encoder_draw(bundle_encoder, 3, 1, 0, 0)
    bundle := gpu.render_bundle_encoder_finish(bundle_encoder)
    testing.expect(t, bundle != {})
    gpu.render_bundle_encoder_release(bundle_encoder)
    defer gpu.render_bundle_release(bundle)

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_execute_bundles(pass, {bundle})
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        gpu.Texel_Copy_Texture_Info{texture = texture},
        gpu.Texel_Copy_Buffer_Info {
            buffer = readback,
            layout = {bytes_per_row = 256},
        },
        gpu.Extent_3D{width = 16, height = 16, depth_or_array_layers = 1},
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 256 * 16)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        pixels := ([^]u8)(ptr)
        testing.expect(t, abs(int(pixels[0]) - 64) <= 1, "red channel")
        testing.expect(t, abs(int(pixels[1]) - 128) <= 1, "green channel")
        testing.expect(t, abs(int(pixels[2]) - 191) <= 1, "blue channel")
        testing.expect_value(t, pixels[3], u8(255))
        gpu.buffer_unmap(readback)
    }

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_occlusion_query_gpu_resolve :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    vs_module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, vs_module != {})
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, ps_module != {})
    defer gpu.shader_module_release(ps_module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        vertex = {module = vs_module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)

    texture := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    queries := gpu.device_create_query_set(fixture.device, {
        type  = .Occlusion,
        count = 2,
    })
    testing.expect(t, queries != {})
    defer gpu.query_set_release(queries)

    resolve := gpu.device_create_buffer(fixture.device, {
        usage = {.Query_Resolve, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, resolve != {})
    defer gpu.buffer_destroy(resolve)
    defer gpu.buffer_release(resolve)
    readback := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments   = attachments[:],
        occlusion_query_set = queries,
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_begin_occlusion_query(pass, 0)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end_occlusion_query(pass)
    gpu.render_pass_begin_occlusion_query(pass, 1)
    gpu.render_pass_end_occlusion_query(pass)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

    gpu.command_encoder_resolve_query_set(encoder, queries, 0, 2, resolve, 0)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, resolve, 0, readback, 0, 16)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := (^[2]u64)(ptr)
        testing.expect(t, values[0] != 0, "occlusion query with a draw should resolve nonzero")
        testing.expect_value(t, values[1], u64(0))
        gpu.buffer_unmap(readback)
    }

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_queue_write_texture_rows_per_image_validation :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        size   = {4, 16, 2},
        format = .RGBA8_Unorm,
        usage  = {.Copy_Dst},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    data: [512]u8
    gpu.queue_write_texture(
        queue,
        {texture = texture},
        data[:],
        {bytes_per_row = 16, rows_per_image = 2},
        {width = 4, height = 16, depth_or_array_layers = 2},
    )
    testing.expect_value(t, g_d3d11_test_errors, 1)
}
