package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// End-to-end compute tests: these execute a real compute shader with storage
// buffers and storage textures, then read the GPU results back.

cts_compute_readback :: proc(
    t: ^testing.T,
    f: CTS_Fixture,
    buffer: gpu.Buffer,
    size: u64,
) -> []u32 {
    future := gpu.buffer_map_async(buffer, .Read, 0, uint(size), {})
    info := gpu.Future_Wait_Info{future = future}
    status := gpu.instance_wait_any(f.instance, []^gpu.Future_Wait_Info{&info})
    if status != .Success {
        testing.expect(t, false, "readback mapping did not complete")
        return nil
    }
    ptr := gpu.buffer_get_const_mapped_range(buffer, 0, uint(size))
    if ptr == nil {
        testing.expect(t, false, "readback mapping returned no range")
        return nil
    }
    values := (cast([^]u32)ptr)[:int(size / 4)]
    result := make([]u32, len(values))
    copy(result, values)
    gpu.buffer_unmap(buffer)
    return result
}

@(test)
cts_compute_storage_buffer_roundtrip :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    source := `
struct Item {
    a: u32,
    b: f32,
};

@group(0) @binding(0) var<storage, read_write> data: array<Item>;

@compute @workgroup_size(4)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    if (id.x < 8u) {
        data[id.x].a = id.x * 3u;
        data[id.x].b = f32(id.x) + 0.5;
    }
}
`
    before := cts_errors()
    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    testing.expect(t, module != {} && cts_errors() == before, "failed to compile storage buffer shader")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_bind_group_layout(f.device, {
        entries = {
            {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Storage},
            },
        },
    })
    testing.expect(t, layout != {}, "failed to create bind group layout")
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = {layout},
    })
    defer gpu.pipeline_layout_release(pipeline_layout)
    pipeline := gpu.device_create_compute_pipeline(f.device, {
        layout      = pipeline_layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, pipeline != {}, "failed to create compute pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    data := gpu.device_create_buffer(f.device, {
        size  = 64,
        usage = {.Storage, .Copy_Src},
    })
    defer gpu.buffer_release(data)
    readback := gpu.device_create_buffer(f.device, {
        size  = 64,
        usage = {.Copy_Dst, .Map_Read},
    })
    defer gpu.buffer_release(readback)
    group := gpu.device_create_bind_group(f.device, {
        layout  = layout,
        entries = {
            {
                binding = 0,
                resource = gpu.Buffer_Binding{buffer = data, offset = 0, size = 64},
            },
        },
    })
    testing.expect(t, group != {}, "failed to create bind group")
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(f.device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 2, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, data, 0, readback, 0, 64)
    command_buffer := gpu.command_encoder_finish(encoder)
    queue := gpu.device_get_queue(f.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.queue_release(queue)
    gpu.command_buffer_release(command_buffer)
    gpu.command_encoder_release(encoder)

    values := cts_compute_readback(t, f, readback, 64)
    defer delete(values)
    if len(values) != 16 {
        return
    }
    for i in 0 ..< 8 {
        testing.expect_value(t, values[i * 2], u32(i * 3))
    }
}

@(test)
cts_compute_storage_texture_roundtrip :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    source := `
@group(0) @binding(0) var dst: texture_storage_2d<r32uint, write>;

@compute @workgroup_size(2, 2)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    if (id.x < 2u && id.y < 2u) {
        textureStore(
            dst,
            vec2<i32>(i32(id.x), i32(id.y)),
            vec4<u32>(id.x + id.y * 4u, 0u, 0u, 1u),
        );
    }
}
`
    before := cts_errors()
    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    testing.expect(t, module != {} && cts_errors() == before, "failed to compile storage texture shader")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_bind_group_layout(f.device, {
        entries = {
            {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Storage_Texture_Binding_Layout {
                    access         = .Write_Only,
                    format         = .R32_Uint,
                    view_dimension = .D2,
                },
            },
        },
    })
    defer gpu.bind_group_layout_release(layout)
    pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = {layout},
    })
    defer gpu.pipeline_layout_release(pipeline_layout)
    pipeline := gpu.device_create_compute_pipeline(f.device, {
        layout      = pipeline_layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, pipeline != {}, "failed to create compute pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    texture := gpu.device_create_texture(f.device, {
        usage           = {.Storage_Binding, .Copy_Src},
        dimension       = .D2,
        format          = .R32_Uint,
        size            = {width = 2, height = 2, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, {})
    defer gpu.texture_view_release(view)
    group := gpu.device_create_bind_group(f.device, {
        layout  = layout,
        entries = {
            {
                binding = 0,
                resource = view,
            },
        },
    })
    testing.expect(t, group != {}, "failed to create bind group")
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    readback := gpu.device_create_buffer(f.device, {
        size  = 512,
        usage = {.Copy_Dst, .Map_Read},
    })
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(f.device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        gpu.Texel_Copy_Texture_Info{texture = texture},
        gpu.Texel_Copy_Buffer_Info {
            buffer = readback,
            layout = {
                bytes_per_row  = 256,
                rows_per_image = 2,
            },
        },
        {width = 2, height = 2, depth_or_array_layers = 1},
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    queue := gpu.device_get_queue(f.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.queue_release(queue)
    gpu.command_buffer_release(command_buffer)
    gpu.command_encoder_release(encoder)

    values := cts_compute_readback(t, f, readback, 512)
    defer delete(values)
    if len(values) != 128 {
        return
    }
    // bytes_per_row = 256: row 0 pixel 0 is at index 0, pixel 1 at index 1;
    // row 1 pixel 0 at index 64, pixel 1 at index 65.
    testing.expect_value(t, values[0], u32(0))
    testing.expect_value(t, values[1], u32(1))
    testing.expect_value(t, values[64], u32(4))
    testing.expect_value(t, values[65], u32(5))
}

@(test)
cts_compute_storage_example_shader :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    source := #load("../../examples/compute_shader/shaders/compute_shader.wgsl", string)
    before := cts_errors()
    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    testing.expect(t, module != {} && cts_errors() == before, "failed to compile compute example shader")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    compute_layout := gpu.device_create_bind_group_layout(f.device, {
        entries = {
            {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Uniform},
            },
            {
                binding = 1,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Storage},
            },
        },
    })
    defer gpu.bind_group_layout_release(compute_layout)
    render_layout := gpu.device_create_bind_group_layout(f.device, {
        entries = {
            {
                binding = 0,
                visibility = {.Vertex},
                type = gpu.Buffer_Binding_Layout{type = .Uniform},
            },
            {
                binding = 1,
                visibility = {.Vertex},
                type = gpu.Buffer_Binding_Layout{type = .Read_Only_Storage},
            },
        },
    })
    defer gpu.bind_group_layout_release(render_layout)
    compute_pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = {compute_layout},
    })
    defer gpu.pipeline_layout_release(compute_pipeline_layout)
    render_pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = {render_layout},
    })
    defer gpu.pipeline_layout_release(render_pipeline_layout)

    compute := gpu.device_create_compute_pipeline(f.device, {
        layout      = compute_pipeline_layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, compute != {}, "failed to create example compute pipeline")
    if compute != {} {
        gpu.compute_pipeline_release(compute)
    }
    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    render := gpu.device_create_render_pipeline(f.device, {
        layout = render_pipeline_layout,
        vertex = {
            module      = module,
            entry_point = "vs_main",
        },
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .None,
        },
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
        fragment    = &fragment,
    })
    testing.expect(t, render != {}, "failed to create example render pipeline")
    if render != {} {
        gpu.render_pipeline_release(render)
    }
}
