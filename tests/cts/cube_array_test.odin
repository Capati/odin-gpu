package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Cube-array texture coverage: a cube-compatible 2D texture with multiple
// cubes must create, view and sample as a cube array.

CUBE_ARRAY_WGSL :: `
@group(0) @binding(0) var cube_tex: texture_cube_array<f32>;
@group(0) @binding(1) var samp: sampler;

struct Vertex_Output {
    @builtin(position) position: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32) -> Vertex_Output {
    var position = vec2<f32>(-1.0, -1.0);
    if (vertex_index == 1u) {
        position = vec2<f32>(3.0, -1.0);
    }
    if (vertex_index == 2u) {
        position = vec2<f32>(-1.0, 3.0);
    }
    var output: Vertex_Output;
    output.position = vec4<f32>(position, 0.0, 1.0);
    return output;
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return textureSampleLevel(cube_tex, samp, vec3<f32>(1.0, 0.0, 0.0), 0, 0.0);
}
`

@(test)
cts_cube_array_sampling :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        // WebGL2 targets GLSL ES 3.00, which cannot declare cube-array samplers.
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    if gpu.instance_backend(f.instance) == .OpenGLES {
        // GLES 3.0 contexts lack cube-array samplers.
        return
    }
    queue := gpu.device_get_queue(f.device)
    defer gpu.queue_release(queue)

    width :: 4
    height :: 4
    layers :: 12
    texture := gpu.device_create_texture(f.device, {
        usage                           = {.Texture_Binding, .Copy_Dst},
        dimension                       = .D2,
        format                          = .RGBA8_Unorm,
        size                            = {width = width, height = height, depth_or_array_layers = layers},
        mip_level_count                 = 1,
        sample_count                    = 1,
        texture_binding_view_dimension = .Cube_Array,
    })
    defer gpu.texture_release(texture)
    if texture == {} {
        testing.expect(t, false, "failed to create cube-array texture")
        return
    }

    data := make([]u8, int(width * height * 4 * layers), context.temp_allocator)
    for layer in 0 ..< layers {
        color := [4]u8{0, 0, 255, 255}
        if layer == 0 {
            // Layer 0 is the +X face of cube 0.
            color = {255, 0, 0, 255}
        }
        for pixel in 0 ..< int(width * height) {
            offset := (layer * int(width * height) + pixel) * 4
            copy(data[offset:offset + 4], color[:])
        }
    }
    gpu.queue_write_texture(
        queue,
        {texture = texture, mip_level = 0, aspect = .All},
        data,
        {bytes_per_row = width * 4, rows_per_image = height},
        {width = width, height = height, depth_or_array_layers = layers},
    )

    view := gpu.texture_create_view(texture, {dimension = .Cube_Array})
    defer if view != {} {
        gpu.texture_view_release(view)
    }
    if view == {} {
        testing.expect(t, false, "failed to create cube-array view")
        return
    }
    sampler := gpu.device_create_sampler(f.device)
    defer gpu.sampler_release(sampler)
    if sampler == {} {
        testing.expect(t, false, "failed to create cube-array sampler")
        return
    }

    layout := gpu.device_create_bind_group_layout(f.device, {
        entries = {
            {
                binding    = 0,
                visibility = {.Fragment},
                type       = gpu.Texture_Binding_Layout {
                    sample_type    = .Float,
                    view_dimension = .Cube_Array,
                },
            },
            {
                binding    = 1,
                visibility = {.Fragment},
                type       = gpu.Sampler_Binding_Layout{type = .Filtering},
            },
        },
    })
    defer gpu.bind_group_layout_release(layout)
    if layout == {} {
        testing.expect(t, false, "failed to create cube-array bind group layout")
        return
    }
    group := gpu.device_create_bind_group(f.device, {
        layout = layout,
        entries = {
            {binding = 0, resource = view},
            {binding = 1, resource = sampler},
        },
    })
    defer gpu.bind_group_release(group)
    if group == {} {
        testing.expect(t, false, "failed to create cube-array bind group")
        return
    }

    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = CUBE_ARRAY_WGSL},
    })
    defer if module != {} {
        gpu.shader_module_release(module)
    }
    if module == {} {
        testing.expect(t, false, "failed to compile cube-array shader")
        return
    }
    pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = {layout},
    })
    defer gpu.pipeline_layout_release(pipeline_layout)
    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    pipeline := gpu.device_create_render_pipeline(f.device, {
        layout = pipeline_layout,
        vertex = {
            module      = module,
            entry_point = "vs_main",
        },
        fragment = &fragment,
        primitive = {
            topology     = .Triangle_List,
            cull_mode    = .None,
            polygon_mode = .Fill,
        },
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    defer gpu.render_pipeline_release(pipeline)
    if pipeline == {} {
        testing.expect(t, false, "failed to create cube-array pipeline")
        return
    }

    target, target_view := cts_tvs_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(target_view)
    before := cts_errors()
    pixel := cts_tvs_render_and_read(t, f, target, target_view, pipeline, group)
    testing.expect_value(t, cts_errors() - before, 0)
    testing.expect_value(t, pixel, [4]u8{255, 0, 0, 255})
}
