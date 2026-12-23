#+build windows
package d3d11_tests

import gpu "../../gpu"
import "core:testing"


@(test)
test_d3d11_compute_pipeline_dispatch :: proc(t: ^testing.T) {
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
        label = "d3d11 compute wgsl",
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_COMPUTE_42},
    })
    testing.expect(t, module != {})
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        label       = "d3d11 compute pipeline",
        layout      = layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline != {})
    defer gpu.compute_pipeline_release(pipeline)

    storage := gpu.device_create_buffer(fixture.device, {
        label = "compute output",
        usage = {.Storage, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, storage != {})
    defer gpu.buffer_destroy(storage)

    readback := gpu.device_create_buffer(fixture.device, {
        label = "readback",
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry {
                binding = 0,
                resource = gpu.Buffer_Binding{buffer = storage, offset = 0, size = gpu.WHOLE_SIZE},
            },
        },
    })
    testing.expect(t, group != {})
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(fixture.device, {label = "compute encoder"})
    testing.expect(t, encoder != {})
    pass := gpu.command_encoder_begin_compute_pass(encoder, {label = "compute pass"})
    testing.expect(t, pass != {})
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)

    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage, 0, readback, 0, 16)
    command_buffer := gpu.command_encoder_finish(encoder)
    testing.expect(t, command_buffer != {})
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, ptr != nil, "readback map failed")
    if ptr != nil {
        values := (^[4]u32)(ptr)
        testing.expect_value(t, values[0], u32(42))
        gpu.buffer_unmap(readback)
    }

    gpu.buffer_destroy(storage)
    gpu.buffer_destroy(readback)
    gpu.buffer_release(storage)
    gpu.buffer_release(readback)
    gpu.queue_release(queue)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_wgsl_sparse_binding_dispatch :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding = 3,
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
        label = "d3d11 compute wgsl sparse binding",
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_COMPUTE_42_BINDING_3},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        label       = "d3d11 compute wgsl sparse binding pipeline",
        layout      = layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    defer gpu.compute_pipeline_release(pipeline)

    storage := gpu.device_create_buffer(fixture.device, {
        label = "wgsl map compute output",
        usage = {.Storage, .Copy_Src},
        size  = 16,
    })
    testing.expect(t, storage != {})
    defer gpu.buffer_destroy(storage)

    readback := gpu.device_create_buffer(fixture.device, {
        label = "wgsl map readback",
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry {
                binding = 3,
                resource = gpu.Buffer_Binding{buffer = storage, offset = 0, size = gpu.WHOLE_SIZE},
            },
        },
    })
    testing.expect(t, group != {})
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(fixture.device, {label = "wgsl map encoder"})
    testing.expect(t, encoder != {})
    pass := gpu.command_encoder_begin_compute_pass(encoder, {label = "wgsl map pass"})
    testing.expect(t, pass != {})
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)

    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage, 0, readback, 0, 16)
    command_buffer := gpu.command_encoder_finish(encoder)
    testing.expect(t, command_buffer != {})
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, ptr != nil, "wgsl map readback map failed")
    if ptr != nil {
        values := (^[4]u32)(ptr)
        testing.expect_value(t, values[0], u32(42))
        gpu.buffer_unmap(readback)
    }

    gpu.buffer_destroy(storage)
    gpu.buffer_destroy(readback)
    gpu.buffer_release(storage)
    gpu.buffer_release(readback)
    gpu.queue_release(queue)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_render_pipeline_draw :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    vs_module := gpu.device_create_shader_module(fixture.device, {
        label = "vs",
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, vs_module != {})
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(fixture.device, {
        label = "ps",
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, ps_module != {})
    defer gpu.shader_module_release(ps_module)

    targets := []gpu.Color_Target_State {
        gpu.Color_Target_State {
            format     = .RGBA8_Unorm,
            write_mask = gpu.COLOR_WRITES_ALL,
        },
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        label = "render pipeline",
        vertex = {module = vs_module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)

    texture := gpu.device_create_texture(fixture.device, {
        label  = "render target",
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    view := gpu.texture_create_view(texture, {
        format    = .RGBA8_Unorm,
        dimension = .D2,
    })
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    readback := gpu.device_create_buffer(fixture.device, {
        label = "pixel readback",
        usage = {.Map_Read, .Copy_Dst},
        size  = 256 * 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)

    encoder := gpu.device_create_command_encoder(fixture.device, {label = "render encoder"})
    attachments := []gpu.Render_Pass_Color_Attachment {
        gpu.Render_Pass_Color_Attachment {
            view = view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        label             = "render pass",
        color_attachments = attachments,
    })
    testing.expect(t, pass != {})
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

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
    testing.expect(t, command_buffer != {})
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 256 * 16)
    testing.expect(t, ptr != nil, "pixel readback map failed")
    if ptr != nil {
        pixels := ([^]u8)(ptr)
        testing.expect(t, abs(int(pixels[0]) - 64) <= 1, "red channel")
        testing.expect(t, abs(int(pixels[1]) - 128) <= 1, "green channel")
        testing.expect(t, abs(int(pixels[2]) - 191) <= 1, "blue channel")
        testing.expect_value(t, pixels[3], u8(255))
        gpu.buffer_unmap(readback)
    }

    gpu.device_destroy(fixture.device)
    gpu.texture_release(texture)
    gpu.buffer_release(readback)
    gpu.queue_release(queue)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_vertex_instance_id_offsets :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    vs_module := gpu.device_create_shader_module(fixture.device, {
        label = "vs offsets",
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_BUILTIN_OFFSETS},
    })
    testing.expect(t, vs_module != {})
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(fixture.device, {
        label = "ps offsets",
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, ps_module != {})
    defer gpu.shader_module_release(ps_module)

    targets := []gpu.Color_Target_State {
        gpu.Color_Target_State {
            format     = .RGBA8_Unorm,
            write_mask = gpu.COLOR_WRITES_ALL,
        },
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        label = "offset pipeline",
        vertex = {module = vs_module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)

    texture := gpu.device_create_texture(fixture.device, {
        label  = "render target",
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    view := gpu.texture_create_view(texture, {
        format    = .RGBA8_Unorm,
        dimension = .D2,
    })
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    readback := gpu.device_create_buffer(fixture.device, {
        label = "pixel readback",
        usage = {.Map_Read, .Copy_Dst},
        size  = 256 * 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)

    encoder := gpu.device_create_command_encoder(fixture.device, {label = "offset encoder"})
    attachments := []gpu.Render_Pass_Color_Attachment {
        gpu.Render_Pass_Color_Attachment {
            view = view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        label             = "offset pass",
        color_attachments = attachments,
    })
    testing.expect(t, pass != {})
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw(pass, 3, 1, 1, 5)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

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
    testing.expect(t, command_buffer != {})
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 256 * 16)
    testing.expect(t, ptr != nil, "pixel readback map failed")
    if ptr != nil {
        pixels := ([^]u8)(ptr)
        offset := 8 * 256 + 8 * 4
        testing.expect(t, pixels[offset] <= 1, "red channel should be zero")
        testing.expect(t, pixels[offset + 1] >= 250, "green channel should be full")
        testing.expect(t, pixels[offset + 2] <= 1, "blue channel should be zero")
        gpu.buffer_unmap(readback)
    }

    indirect := gpu.device_create_buffer(fixture.device, {
        label = "indirect args",
        usage = {.Indirect, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, indirect != {})
    defer gpu.buffer_destroy(indirect)
    indirect_args := [4]u32{3, 1, 1, 5}
    gpu.queue_write_buffer(
        queue,
        indirect,
        0,
        rawptr(raw_data(indirect_args[:])),
        uint(size_of(indirect_args)),
    )

    encoder2 := gpu.device_create_command_encoder(
        fixture.device,
        {label = "offset indirect encoder"},
    )
    attachments2 := []gpu.Render_Pass_Color_Attachment {
        gpu.Render_Pass_Color_Attachment {
            view = view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass2 := gpu.command_encoder_begin_render_pass(encoder2, {
            label             = "offset indirect pass",
            color_attachments = attachments2,
        })
    testing.expect(t, pass2 != {})
    gpu.render_pass_set_pipeline(pass2, pipeline)
    gpu.render_pass_draw_indirect(pass2, indirect, 0)
    gpu.render_pass_end(pass2)
    gpu.render_pass_release(pass2)
    gpu.command_encoder_copy_texture_to_buffer(encoder2, gpu.Texel_Copy_Texture_Info {
        texture   = texture,
        mip_level = 0,
        origin    = {0, 0, 0},
        aspect    = .All,
    }, gpu.Texel_Copy_Buffer_Info {
        buffer = readback,
        layout = {offset = 0, bytes_per_row = 256, rows_per_image = 0},
    }, gpu.Extent_3D{width = 16, height = 16, depth_or_array_layers = 1})
    command_buffer2 := gpu.command_encoder_finish(encoder2)
    testing.expect(t, command_buffer2 != {})
    gpu.command_encoder_release(encoder2)
    gpu.queue_submit(queue, {command_buffer2})
    gpu.command_buffer_release(command_buffer2)

    ptr2 := gpu.buffer_map_sync(readback, .Read, 0, 256 * 16)
    testing.expect(t, ptr2 != nil, "indirect pixel readback map failed")
    if ptr2 != nil {
        pixels := ([^]u8)(ptr2)
        offset := 8 * 256 + 8 * 4
        testing.expect(t, pixels[offset] <= 1, "indirect red channel should be zero")
        testing.expect(t, pixels[offset + 1] >= 250, "indirect green channel should be full")
        testing.expect(t, pixels[offset + 2] <= 1, "indirect blue channel should be zero")
        gpu.buffer_unmap(readback)
    }

    gpu.device_destroy(fixture.device)
    gpu.texture_release(texture)
    gpu.buffer_release(indirect)
    gpu.buffer_release(readback)
    gpu.queue_release(queue)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}


@(test)
test_d3d11_wgsl_pipeline_builtin_offsets :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    vs_module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl builtin offsets vs",
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_BUILTIN_OFFSETS},
    })
    testing.expect(
        t,
        vs_module != {},
        "WGSL vertex shader with builtin offsets should be accepted",
    )
    testing.expect_value(t, g_d3d11_test_errors, 0)
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl offsets ps",
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    testing.expect(t, ps_module != {})
    defer gpu.shader_module_release(ps_module)

    targets := []gpu.Color_Target_State {
        gpu.Color_Target_State {
            format     = .RGBA8_Unorm,
            write_mask = gpu.COLOR_WRITES_ALL,
        },
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        label = "wgsl offset pipeline",
        vertex = {module = vs_module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)

    texture := gpu.device_create_texture(fixture.device, {
        label  = "wgsl offset target",
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    view := gpu.texture_create_view(texture, {
        format    = .RGBA8_Unorm,
        dimension = .D2,
    })
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    readback := gpu.device_create_buffer(fixture.device, {
        label = "wgsl offset readback",
        usage = {.Map_Read, .Copy_Dst},
        size  = 256 * 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)

    encoder := gpu.device_create_command_encoder(fixture.device, {label = "wgsl offset encoder"})
    attachments := []gpu.Render_Pass_Color_Attachment {
        gpu.Render_Pass_Color_Attachment {
            view = view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        label             = "wgsl offset pass",
        color_attachments = attachments,
    })
    testing.expect(t, pass != {})
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw(pass, 3, 1, 1, 5)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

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
    testing.expect(t, command_buffer != {})
    gpu.command_encoder_release(encoder)

    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 256 * 16)
    testing.expect(t, ptr != nil, "wgsl offset pixel readback map failed")
    if ptr != nil {
        pixels := ([^]u8)(ptr)
        offset := 8 * 256 + 8 * 4
        testing.expect(t, pixels[offset] <= 1, "red channel should be zero")
        testing.expect(t, pixels[offset + 1] >= 250, "green channel should be full")
        testing.expect(t, pixels[offset + 2] <= 1, "blue channel should be zero")
        gpu.buffer_unmap(readback)
    }

    gpu.device_destroy(fixture.device)
    gpu.texture_release(texture)
    gpu.buffer_release(readback)
    gpu.queue_release(queue)

    testing.expect_value(t, g_d3d11_test_errors, 0)
}
