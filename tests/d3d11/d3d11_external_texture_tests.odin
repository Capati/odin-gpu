#+build windows
package d3d11_tests

import "core:testing"

import gpu "../../gpu"

EXTERNAL_TEXTURE_WGSL :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
};
@group(0) @binding(0) var ext: texture_external;
@group(0) @binding(1) var samp: sampler;
@vertex
fn vs_main(@builtin(vertex_index) vi: u32) -> VSOut {
    var corners = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    var out: VSOut;
    out.pos = vec4<f32>(corners[vi], 0.0, 1.0);
    return out;
}
@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let dims = textureDimensions(ext);
    if (dims.x != 2u || dims.y != 2u) {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    if (pos.x < 8.0) {
        let coord = vec2<i32>(i32(pos.x) % 2, i32(pos.y) % 2);
        return textureLoad(ext, coord);
    }
    return textureSampleBaseClampToEdge(ext, samp, vec2<f32>(0.25, 0.25));
}
`

EXTERNAL_TEXTURE_YUV_WGSL :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
};
@group(0) @binding(0) var ext: texture_external;
@vertex
fn vs_main(@builtin(vertex_index) vi: u32) -> VSOut {
    var corners = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    var out: VSOut;
    out.pos = vec4<f32>(corners[vi], 0.0, 1.0);
    return out;
}
@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let dims = textureDimensions(ext);
    if (dims.x != 4u || dims.y != 4u) {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let coord = vec2<i32>(i32(pos.x) % 4, i32(pos.y) % 4);
    return textureLoad(ext, coord);
}
`

@(test)
test_d3d11_external_texture_feature_gating :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    testing.expect(t, gpu.adapter_has_feature(fixture.adapter, .External_Texture))
    testing.expect(t, !gpu.device_has_feature(fixture.device, .External_Texture))

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding    = 0,
                visibility = {.Fragment},
                type       = gpu.External_Texture_Binding_Layout{},
            },
        },
    })
    testing.expect(t, bgl == {})
    testing.expect_value(t, g_d3d11_test_errors, 1)

    tex := gpu.device_create_texture(fixture.device, {
        size   = {2, 2, 1},
        format = .RGBA8_Unorm,
        usage  = {.Texture_Binding, .Copy_Dst},
    })
    testing.expect(t, tex != {})
    defer gpu.texture_destroy(tex)
    defer gpu.texture_release(tex)
    view := gpu.texture_create_view(tex)
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    plane_views := [1]gpu.Texture_View{view}
    descriptor := gpu.DEFAULT_EXTERNAL_TEXTURE_DESCRIPTOR
    descriptor.width = 2
    descriptor.height = 2
    descriptor.planes = plane_views[:]
    ext := gpu.device_create_external_texture(fixture.device, descriptor)
    testing.expect(t, ext == {})
    testing.expect_value(t, g_d3d11_test_errors, 2)

    testing.expect(t, gpu.device_create_external_texture(fixture.device, descriptor) == {})
    testing.expect_value(t, g_d3d11_test_errors, 3)
}

@(test)
test_d3d11_external_texture_validation :: proc(t: ^testing.T) {
    fixture, ok := d3d11_feature_fixture([]gpu.Feature_Name{.External_Texture})
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    testing.expect(t, gpu.device_has_feature(fixture.device, .External_Texture))

    tex := gpu.device_create_texture(fixture.device, {
        size   = {2, 2, 1},
        format = .RGBA8_Unorm,
        usage  = {.Texture_Binding, .Copy_Dst},
    })
    testing.expect(t, tex != {})
    defer gpu.texture_destroy(tex)
    defer gpu.texture_release(tex)
    view := gpu.texture_create_view(tex)
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    plane_views := [1]gpu.Texture_View{view}
    descriptor := gpu.DEFAULT_EXTERNAL_TEXTURE_DESCRIPTOR
    descriptor.format = .Nv12
    descriptor.width = 2
    descriptor.height = 2
    descriptor.planes = plane_views[:]
    ext := gpu.device_create_external_texture(fixture.device, descriptor)
    testing.expect(t, ext == {})
    testing.expect_value(t, g_d3d11_test_errors, 1)

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding    = 0,
                visibility = {.Fragment},
                type       = gpu.External_Texture_Binding_Layout{},
            },
        },
    })
    testing.expect(t, bgl != {})
    defer gpu.bind_group_layout_release(bgl)
    testing.expect_value(t, g_d3d11_test_errors, 1)
}

@(test)
test_d3d11_external_texture_render :: proc(t: ^testing.T) {
    fixture, ok := d3d11_feature_fixture([]gpu.Feature_Name{.External_Texture})
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding    = 0,
                visibility = {.Fragment},
                type       = gpu.External_Texture_Binding_Layout{},
            },
            gpu.Bind_Group_Layout_Entry {
                binding = 1,
                visibility = {.Fragment},
                type = gpu.Sampler_Binding_Layout{type = .Filtering},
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
        label = "wgsl external texture module",
        source = gpu.Shader_Source_WGSL{code = EXTERNAL_TEXTURE_WGSL},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    queue := gpu.device_get_queue(fixture.device)
    tex := gpu.device_create_texture(fixture.device, {
        size   = {2, 2, 1},
        format = .RGBA8_Unorm,
        usage  = {.Texture_Binding, .Copy_Dst},
    })
    testing.expect(t, tex != {})
    defer gpu.texture_destroy(tex)
    defer gpu.texture_release(tex)
    pixels := [16]u8 {
        255,
        0,
        0,
        255,
        0,
        255,
        0,
        255,
        0,
        0,
        255,
        255,
        255,
        255,
        0,
        255,
    }
    gpu.queue_write_texture(
        queue,
        {texture = tex},
        pixels[:],
        {bytes_per_row = 8, rows_per_image = 2},
        {width = 2, height = 2, depth_or_array_layers = 1},
    )
    gpu.queue_submit(queue, nil)
    tex_view := gpu.texture_create_view(tex)
    testing.expect(t, tex_view != {})
    defer gpu.texture_view_release(tex_view)

    plane_views := [1]gpu.Texture_View{tex_view}
    ext_descriptor := gpu.DEFAULT_EXTERNAL_TEXTURE_DESCRIPTOR
    ext_descriptor.label = "external"
    ext_descriptor.width = 2
    ext_descriptor.height = 2
    ext_descriptor.planes = plane_views[:]
    ext := gpu.device_create_external_texture(fixture.device, ext_descriptor)
    testing.expect(t, ext != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if ext == {} {
        return
    }
    defer gpu.external_texture_release(ext)

    sampler := gpu.device_create_sampler(fixture.device, gpu.DEFAULT_SAMPLER_DESCRIPTOR)
    testing.expect(t, sampler != {})
    defer gpu.sampler_release(sampler)
    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry{binding = 0, resource = ext},
            gpu.Bind_Group_Entry{binding = 1, resource = sampler},
        },
    })
    testing.expect(t, group != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    targets := []gpu.Color_Target_State {
        gpu.Color_Target_State {
            format     = .RGBA8_Unorm,
            write_mask = gpu.COLOR_WRITES_ALL,
        },
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        label = "wgsl external texture pipeline",
        layout = layout,
        vertex = {module = module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    out_tex := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, out_tex != {})
    defer gpu.texture_destroy(out_tex)
    defer gpu.texture_release(out_tex)
    out_view := gpu.texture_create_view(out_tex)
    testing.expect(t, out_view != {})
    defer gpu.texture_view_release(out_view)

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = out_view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {color_attachments = attachments[:]})
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_bind_group(pass, 0, group)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cmdbuf})
    gpu.command_buffer_release(cmdbuf)
    gpu.queue_release(queue)

    testing.expect_value(t, g_d3d11_test_errors, 0)
    testing.expect_value(
        t,
        d3d11_read_pixel_rgba8(fixture.device, out_tex, 0, 0),
        [4]u8{255, 0, 0, 255},
    )
    testing.expect_value(
        t,
        d3d11_read_pixel_rgba8(fixture.device, out_tex, 1, 0),
        [4]u8{0, 255, 0, 255},
    )
    testing.expect_value(
        t,
        d3d11_read_pixel_rgba8(fixture.device, out_tex, 0, 1),
        [4]u8{0, 0, 255, 255},
    )
    testing.expect_value(
        t,
        d3d11_read_pixel_rgba8(fixture.device, out_tex, 1, 1),
        [4]u8{255, 255, 0, 255},
    )
    testing.expect_value(
        t,
        d3d11_read_pixel_rgba8(fixture.device, out_tex, 8, 8),
        [4]u8{255, 0, 0, 255},
    )
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_external_texture_yuv_render :: proc(t: ^testing.T) {
    fixture, ok := d3d11_feature_fixture([]gpu.Feature_Name{.External_Texture})
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding    = 0,
                visibility = {.Fragment},
                type       = gpu.External_Texture_Binding_Layout{},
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
        label = "wgsl external texture yuv module",
        source = gpu.Shader_Source_WGSL{code = EXTERNAL_TEXTURE_YUV_WGSL},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    queue := gpu.device_get_queue(fixture.device)
    y_tex := gpu.device_create_texture(fixture.device, {
        size   = {4, 4, 1},
        format = .R8_Unorm,
        usage  = {.Texture_Binding, .Copy_Dst},
    })
    testing.expect(t, y_tex != {})
    defer gpu.texture_destroy(y_tex)
    defer gpu.texture_release(y_tex)
    u_tex := gpu.device_create_texture(fixture.device, {
        size   = {2, 2, 1},
        format = .R8_Unorm,
        usage  = {.Texture_Binding, .Copy_Dst},
    })
    testing.expect(t, u_tex != {})
    defer gpu.texture_destroy(u_tex)
    defer gpu.texture_release(u_tex)
    v_tex := gpu.device_create_texture(fixture.device, {
        size   = {2, 2, 1},
        format = .R8_Unorm,
        usage  = {.Texture_Binding, .Copy_Dst},
    })
    testing.expect(t, v_tex != {})
    defer gpu.texture_destroy(v_tex)
    defer gpu.texture_release(v_tex)

    y_pixels: [16]u8
    for i in 0 ..< len(y_pixels) {
        y_pixels[i] = 64
    }
    u_pixels := [4]u8{128, 128, 128, 128}
    v_pixels := [4]u8{192, 192, 192, 192}
    gpu.queue_write_texture(
        queue,
        {texture = y_tex},
        y_pixels[:],
        {bytes_per_row = 4, rows_per_image = 4},
        {width = 4, height = 4, depth_or_array_layers = 1},
    )
    gpu.queue_write_texture(
        queue,
        {texture = u_tex},
        u_pixels[:],
        {bytes_per_row = 2, rows_per_image = 2},
        {width = 2, height = 2, depth_or_array_layers = 1},
    )
    gpu.queue_write_texture(
        queue,
        {texture = v_tex},
        v_pixels[:],
        {bytes_per_row = 2, rows_per_image = 2},
        {width = 2, height = 2, depth_or_array_layers = 1},
    )
    gpu.queue_submit(queue, nil)

    y_view := gpu.texture_create_view(y_tex)
    testing.expect(t, y_view != {})
    defer gpu.texture_view_release(y_view)
    u_view := gpu.texture_create_view(u_tex)
    testing.expect(t, u_view != {})
    defer gpu.texture_view_release(u_view)
    v_view := gpu.texture_create_view(v_tex)
    testing.expect(t, v_view != {})
    defer gpu.texture_view_release(v_view)

    plane_views := [3]gpu.Texture_View{y_view, u_view, v_view}
    ext_descriptor := gpu.DEFAULT_EXTERNAL_TEXTURE_DESCRIPTOR
    ext_descriptor.label = "external yuv"
    ext_descriptor.format = .Yu12
    ext_descriptor.width = 4
    ext_descriptor.height = 4
    ext_descriptor.planes = plane_views[:]
    ext := gpu.device_create_external_texture(fixture.device, ext_descriptor)
    testing.expect(t, ext != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if ext == {} {
        return
    }
    defer gpu.external_texture_release(ext)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry{binding = 0, resource = ext},
        },
    })
    testing.expect(t, group != {})
    defer gpu.bind_group_release(group)

    targets := []gpu.Color_Target_State {
        gpu.Color_Target_State {
            format     = .RGBA8_Unorm,
            write_mask = gpu.COLOR_WRITES_ALL,
        },
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        label = "wgsl external texture yuv pipeline",
        layout = layout,
        vertex = {module = module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    out_tex := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, out_tex != {})
    defer gpu.texture_destroy(out_tex)
    defer gpu.texture_release(out_tex)
    out_view := gpu.texture_create_view(out_tex)
    testing.expect(t, out_view != {})
    defer gpu.texture_view_release(out_view)

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = out_view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {color_attachments = attachments[:]})
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_bind_group(pass, 0, group)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cmdbuf})
    gpu.command_buffer_release(cmdbuf)
    gpu.queue_release(queue)

    testing.expect_value(t, g_d3d11_test_errors, 0)
    expected := [4]u8{64, 128, 192, 255}
    testing.expect_value(t, d3d11_read_pixel_rgba8(fixture.device, out_tex, 0, 0), expected)
    testing.expect_value(t, d3d11_read_pixel_rgba8(fixture.device, out_tex, 8, 8), expected)
    testing.expect_value(t, g_d3d11_test_errors, 0)
}
