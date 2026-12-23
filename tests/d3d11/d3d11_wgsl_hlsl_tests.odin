#+build windows
package d3d11_tests

import "core:testing"

import gpu "../../gpu"

HLSL_WGSL_RENDER :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
};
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
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(1.0, 0.0, 0.0, 1.0);
}
`

HLSL_WGSL_UNIFORM :: `
struct Uniforms {
    color: vec4<f32>,
    m: mat4x4<f32>,
};
@group(0) @binding(0) var<uniform> u: Uniforms;
struct VSOut {
    @builtin(position) pos: vec4<f32>,
    @location(0) color: vec4<f32>,
};
@vertex
fn vs_main(@builtin(vertex_index) vi: u32) -> VSOut {
    var corners = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    var out: VSOut;
    out.pos = vec4<f32>(corners[vi], 0.0, 1.0);
    out.color = u.color + vec4<f32>(u.m[0].y, u.m[1].x, 0.0, 0.0);
    return out;
}
@fragment
fn fs_main(@location(0) color: vec4<f32>) -> @location(0) vec4<f32> {
    return color;
}
`

HLSL_WGSL_TEXTURE :: `
@group(0) @binding(0) var samp: sampler;
@group(0) @binding(1) var tex: texture_2d<f32>;
struct VSOut { @builtin(position) pos: vec4<f32> };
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
fn fs_main() -> @location(0) vec4<f32> {
    return textureSample(tex, samp, vec2<f32>(0.5, 0.5));
}
`

HLSL_WGSL_COMPUTE :: `
@group(0) @binding(0) var<storage, read_write> data: array<u32>;
@compute @workgroup_size(1)
fn cs_main() {
    data[0] = 42u;
}
`

@(test)
test_d3d11_wgsl_render_pipeline :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl render module",
        source = gpu.Shader_Source_WGSL{code = HLSL_WGSL_RENDER},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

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
        label = "wgsl render pipeline",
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

    texture := gpu.device_create_texture(fixture.device, {
        label  = "wgsl render target",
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

    encoder := gpu.device_create_command_encoder(fixture.device, {label = "wgsl render encoder"})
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
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    pixel := d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect_value(t, pixel, [4]u8{255, 0, 0, 255})
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_wgsl_compute_pipeline :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl compute module",
        source = gpu.Shader_Source_WGSL{code = HLSL_WGSL_COMPUTE},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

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
    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        label       = "wgsl compute pipeline",
        layout      = layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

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
                resource = gpu.Buffer_Binding{buffer = storage, offset = 0, size = gpu.WHOLE_SIZE},
            },
        },
    })
    testing.expect(t, group != {})
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(fixture.device, {label = "wgsl compute encoder"})
    pass := gpu.command_encoder_begin_compute_pass(encoder, {label = "wgsl compute pass"})
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage, 0, readback, 0, 16)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := (^[4]u32)(ptr)
        testing.expect_value(t, values[0], u32(42))
        gpu.buffer_unmap(readback)
    }
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

HLSL_WGSL_VERTEX_INPUT :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
    @location(0) color: vec4<f32>,
};
@vertex
fn vs_main(@location(0) pos: vec3<f32>, @location(2) color: vec4<f32>) -> VSOut {
    var out: VSOut;
    out.pos = vec4<f32>(pos, 1.0);
    out.color = color;
    return out;
}
@fragment
fn fs_main(@location(0) color: vec4<f32>) -> @location(0) vec4<f32> {
    return color;
}
`

HLSL_WGSL_IMMEDIATE :: `
enable immediates;
var<immediate> params: vec4<f32>;
@vertex
fn vs_main(@builtin(vertex_index) vi: u32) -> @builtin(position) vec4<f32> {
    var corners = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    return vec4<f32>(corners[vi], 0.0, 1.0);
}
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return params;
}
`

HLSL_WGSL_BUILTIN_OFFSETS :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
    @location(0) color: vec4<f32>,
};
@vertex
fn vs_main(
    @builtin(vertex_index) vi: u32,
    @builtin(instance_index) ii: u32,
) -> VSOut {
    var corners = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    var out: VSOut;
    out.pos = vec4<f32>(corners[vi], 0.0, 1.0);
    out.color = vec4<f32>(f32(ii), 0.0, 0.0, 1.0);
    return out;
}
@fragment
fn fs_main(@location(0) color: vec4<f32>) -> @location(0) vec4<f32> {
    return color;
}
`

HLSL_WGSL_ATOMICS :: `
@group(0) @binding(0) var<storage, read_write> counter: atomic<u32>;
@group(0) @binding(1) var<storage, read_write> out: array<u32>;
var<workgroup> local_count: atomic<u32>;
var<workgroup> shared_value: u32;
@compute @workgroup_size(4)
fn cs_main(@builtin(local_invocation_index) lid: u32) {
    let old = atomicAdd(&local_count, 1u);
    if (lid == 0u) {
        shared_value = 7u;
    }
    workgroupBarrier();
    let loaded = workgroupUniformLoad(&shared_value);
    let total = atomicAdd(&counter, 1u);
    out[total] = old + loaded;
}
`

@(test)
test_d3d11_wgsl_uniform_matrix :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding = 0,
                visibility = {.Vertex},
                type = gpu.Buffer_Binding_Layout{type = .Uniform},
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
        label = "wgsl uniform module",
        source = gpu.Shader_Source_WGSL{code = HLSL_WGSL_UNIFORM},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    uniform_data := [20]f32 {
        0.0,
        0.0,
        1.0,
        1.0,
        0.5,
        1.0,
        0.0,
        0.0,
        0.0,
        0.5,
        0.0,
        0.0,
        0.0,
        0.0,
        1.0,
        0.0,
        0.0,
        0.0,
        0.0,
        1.0,
    }
    ubo := gpu.device_create_buffer(fixture.device, {
        usage = {.Uniform, .Copy_Dst},
        size  = u64(size_of(uniform_data)),
    })
    testing.expect(t, ubo != {})
    defer gpu.buffer_destroy(ubo)
    defer gpu.buffer_release(ubo)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_write_buffer_bytes(
        queue,
        ubo,
        0,
        ([^]u8)(raw_data(uniform_data[:]))[:size_of(uniform_data)],
    )
    gpu.queue_submit(queue, nil)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry {
                binding = 0,
                resource = gpu.Buffer_Binding{buffer = ubo, offset = 0, size = gpu.WHOLE_SIZE},
            },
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
        label = "wgsl uniform pipeline",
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

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}}},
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
    pixel := d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect_value(t, pixel, [4]u8{255, 0, 255, 255})
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_wgsl_texture_sample :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding = 0,
                visibility = {.Fragment},
                type = gpu.Sampler_Binding_Layout{type = .Undefined},
            },
            gpu.Bind_Group_Layout_Entry {
                binding = 1,
                visibility = {.Fragment},
                type = gpu.Texture_Binding_Layout {
                    sample_type    = .Float,
                    view_dimension = .D2,
                },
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
        label = "wgsl texture module",
        source = gpu.Shader_Source_WGSL{code = HLSL_WGSL_TEXTURE},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    queue := gpu.device_get_queue(fixture.device)
    tex := gpu.device_create_texture(fixture.device, {
        size   = {1, 1, 1},
        format = .RGBA8_Unorm,
        usage  = {.Texture_Binding, .Copy_Dst},
    })
    testing.expect(t, tex != {})
    defer gpu.texture_destroy(tex)
    defer gpu.texture_release(tex)
    pixels := [4]u8{0, 255, 0, 255}
    gpu.queue_write_texture(
        queue,
        {texture = tex},
        pixels[:],
        {bytes_per_row = 4, rows_per_image = 1},
        {width = 1, height = 1, depth_or_array_layers = 1},
    )
    gpu.queue_submit(queue, nil)
    tex_view := gpu.texture_create_view(tex)
    testing.expect(t, tex_view != {})
    defer gpu.texture_view_release(tex_view)
    sampler := gpu.device_create_sampler(fixture.device, gpu.DEFAULT_SAMPLER_DESCRIPTOR)
    testing.expect(t, sampler != {})
    defer gpu.sampler_release(sampler)
    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry{binding = 0, resource = sampler},
            gpu.Bind_Group_Entry{binding = 1, resource = tex_view},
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
        label = "wgsl texture pipeline",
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

    pixel := d3d11_read_pixel_rgba8(fixture.device, out_tex, 8, 8)
    testing.expect_value(t, pixel, [4]u8{0, 255, 0, 255})
    testing.expect_value(t, g_d3d11_test_errors, 0)
}


@(test)
test_d3d11_wgsl_vertex_inputs :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl vertex input module",
        source = gpu.Shader_Source_WGSL{code = HLSL_WGSL_VERTEX_INPUT},
    })
    testing.expect(t, module != {})
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    vertices := [3 * 7]f32 {
        -1.0,
        -1.0,
        0.0,
        0.0,
        1.0,
        0.0,
        1.0,
        3.0,
        -1.0,
        0.0,
        0.0,
        1.0,
        0.0,
        1.0,
        -1.0,
        3.0,
        0.0,
        0.0,
        1.0,
        0.0,
        1.0,
    }
    vertex_buffer := gpu.device_create_buffer_with_data(fixture.device, {
            usage = {.Vertex, .Copy_Dst},
        }, vertices[:])
    testing.expect(t, vertex_buffer != {})
    defer gpu.buffer_destroy(vertex_buffer)
    defer gpu.buffer_release(vertex_buffer)

    targets := []gpu.Color_Target_State {
        gpu.Color_Target_State{format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        label = "wgsl vertex input pipeline",
        vertex = {
            module      = module,
            entry_point = "vs_main",
            buffers     = {
                {
                    array_stride = 7 * size_of(f32),
                    step_mode    = .Vertex,
                    attributes   = {
                        {format = .Float32x3, offset = 0, shader_location = 0},
                        {format = .Float32x4, offset = 3 * size_of(f32), shader_location = 2},
                    },
                },
            },
        },
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    if pipeline == {} {
        return
    }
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

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {color_attachments = attachments[:]})
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_vertex_buffer(pass, 0, vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {cmdbuf})
    gpu.command_buffer_release(cmdbuf)
    gpu.queue_release(queue)

    pixel := d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect_value(t, pixel, [4]u8{0, 255, 0, 255})
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_wgsl_immediates :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    gpu.device_release(fixture.device)
    limits := gpu.DEFAULT_DOWNLEVEL_LIMITS
    limits.max_immediate_size = gpu.MAX_IMMEDIATE_DATA_BYTES
    fixture.device = gpu.adapter_create_device(fixture.adapter, {
        required_features = {.Immediates},
        required_limits = limits,
        uncaptured_error_callback_info = {
            callback = d3d11_test_swallow_error,
        },
    })
    testing.expect(t, fixture.device != nil)
    if fixture.device == nil {
        return
    }
    g_d3d11_test_errors = 0

    layout := gpu.device_create_pipeline_layout(fixture.device, {
        immediate_size = 16,
    })
    testing.expect(t, layout != {})
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)

    module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl immediate module",
        source = gpu.Shader_Source_WGSL{code = HLSL_WGSL_IMMEDIATE},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        gpu.Color_Target_State{format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        label = "wgsl immediate pipeline",
        layout = layout,
        vertex = {module = module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    if pipeline == {} {
        return
    }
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

    immediate_data := [4]f32{0.25, 0.5, 0.75, 1.0}
    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {color_attachments = attachments[:]})
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_immediates(
        pass,
        0,
        raw_data(immediate_data[:]),
        uint(size_of(immediate_data)),
    )
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {cmdbuf})
    gpu.command_buffer_release(cmdbuf)
    gpu.queue_release(queue)

    pixel := d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect(t, abs(int(pixel[0]) - 64) <= 1)
    testing.expect(t, abs(int(pixel[1]) - 128) <= 1)
    testing.expect(t, abs(int(pixel[2]) - 191) <= 1)
    testing.expect_value(t, pixel[3], u8(255))
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_wgsl_builtin_offsets :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl builtin offset module",
        source = gpu.Shader_Source_WGSL{code = HLSL_WGSL_BUILTIN_OFFSETS},
    })
    testing.expect(t, module != {})
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        gpu.Color_Target_State{format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        label = "wgsl builtin offset pipeline",
        vertex = {module = module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    if pipeline == {} {
        return
    }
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

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {color_attachments = attachments[:]})
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw(pass, 3, 1, 0, 1)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {cmdbuf})
    gpu.command_buffer_release(cmdbuf)
    gpu.queue_release(queue)

    pixel := d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect_value(t, pixel, [4]u8{255, 0, 0, 255})
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_wgsl_atomics_and_workgroup_uniform :: proc(t: ^testing.T) {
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
            gpu.Bind_Group_Layout_Entry {
                binding = 1,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Storage},
            },
        },
    })
    testing.expect(t, bgl != {})
    if bgl == {} {
        return
    }
    defer gpu.bind_group_layout_release(bgl)
    layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = {bgl},
    })
    testing.expect(t, layout != {})
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)

    module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl atomics module",
        source = gpu.Shader_Source_WGSL{code = HLSL_WGSL_ATOMICS},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        label       = "wgsl atomics pipeline",
        layout      = layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline != {})
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    counter := gpu.device_create_buffer(fixture.device, {
        usage = {.Storage, .Copy_Src, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, counter != {})
    defer gpu.buffer_destroy(counter)
    defer gpu.buffer_release(counter)
    out_buffer := gpu.device_create_buffer(fixture.device, {
        usage = {.Storage, .Copy_Src, .Copy_Dst},
        size  = 16,
    })
    testing.expect(t, out_buffer != {})
    defer gpu.buffer_destroy(out_buffer)
    defer gpu.buffer_release(out_buffer)
    readback := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 32,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    initial := [4]u32{0, 0, 0, 0}
    sentinel := [4]u32{0xffff_ffff, 0xffff_ffff, 0xffff_ffff, 0xffff_ffff}
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_write_buffer_bytes(
        queue,
        counter,
        0,
        ([^]u8)(raw_data(initial[:]))[:size_of(initial)],
    )
    gpu.queue_write_buffer_bytes(
        queue,
        out_buffer,
        0,
        ([^]u8)(raw_data(sentinel[:]))[:size_of(sentinel)],
    )
    gpu.queue_submit(queue, nil)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry {
                binding = 0,
                resource = gpu.Buffer_Binding{buffer = counter, offset = 0, size = gpu.WHOLE_SIZE},
            },
            gpu.Bind_Group_Entry {
                binding = 1,
                resource = gpu.Buffer_Binding {
                    buffer = out_buffer,
                    offset = 0,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    testing.expect(t, group != {})
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(fixture.device)
    pass := gpu.command_encoder_begin_compute_pass(encoder, {})
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, counter, 0, readback, 0, 4)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out_buffer, 0, readback, 16, 16)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cmdbuf})
    gpu.command_buffer_release(cmdbuf)
    gpu.queue_release(queue)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 32)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := ([^]u32)(ptr)
        testing.expect_value(t, values[0], u32(4))
        sum: u32
        for i in 4 ..< 8 {
            sum += values[i]
            testing.expect(t, values[i] >= 7 && values[i] <= 10)
        }
        testing.expect_value(t, sum, u32(34))
        gpu.buffer_unmap(readback)
    }
    testing.expect_value(t, g_d3d11_test_errors, 0)
}
