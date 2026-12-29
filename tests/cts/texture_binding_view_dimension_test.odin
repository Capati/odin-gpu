package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// `Texture_Descriptor.texture_binding_view_dimension` coverage: the explicit
// view dimension validates against texture shape/layers, `.Undefined` infers
// the WebGPU default, and square six-layer textures honour `.D2_Array` versus
// `.Cube` on backends whose GL storage target is fixed at creation time.

TEXTURE_BINDING_VIEW_DIMENSION_ARRAY_WGSL :: `
@group(0) @binding(0) var tex: texture_2d_array<f32>;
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
    return textureSampleLevel(tex, samp, vec2<f32>(0.5, 0.5), 2, 0.0);
}
`

TEXTURE_BINDING_VIEW_DIMENSION_CUBE_WGSL :: `
@group(0) @binding(0) var tex: texture_cube<f32>;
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
    return textureSampleLevel(tex, samp, vec3<f32>(1.0, 0.0, 0.0), 0.0);
}
`

@(test)
cts_texture_binding_view_dimension_validation :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    // Default inference matches WebGPU: layered 2D textures default to
    // D2_Array, never cube storage.
    default_array := gpu.device_create_texture(f.device, {
        usage           = {.Texture_Binding},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 6},
        mip_level_count = 1,
        sample_count    = 1,
    })
    if default_array != {} {
        testing.expect_value(
            t,
            gpu.texture_get_texture_binding_view_dimension(default_array),
            gpu.Texture_View_Dimension.D2_Array,
        )
        gpu.texture_release(default_array)
    } else {
        testing.expect(t, false, "default six-layer texture failed to create")
    }

    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 6},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .Cube,
        },
        false,
        "explicit cube binding dimension on square six-layer texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 6},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .D2_Array,
        },
        false,
        "explicit 2d-array binding dimension on square six-layer texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 1},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .D2,
        },
        false,
        "explicit 2d binding dimension on single-layer texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 1},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .D2_Array,
        },
        false,
        "explicit 2d-array binding dimension on single-layer texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 12},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .Cube_Array,
        },
        gpu.instance_backend(f.instance) == .OpenGLES,
        "explicit cube-array binding dimension on square twelve-layer texture",
    )

    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 6},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .D2,
        },
        true,
        "2d binding dimension on six-layer texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 3},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .Cube,
        },
        true,
        "cube binding dimension on three-layer texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 8, depth_or_array_layers = 6},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .Cube,
        },
        true,
        "cube binding dimension on non-square texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 12},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .Cube,
        },
        true,
        "cube binding dimension on twelve-layer texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 12},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .D1,
        },
        true,
        "1d binding dimension on 2d texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 6},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .D3,
        },
        true,
        "3d binding dimension on 2d texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 8, depth_or_array_layers = 12},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .Cube_Array,
        },
        true,
        "cube-array binding dimension on non-square texture",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D2,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 9},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .Cube_Array,
        },
        true,
        "cube-array binding dimension on non-multiple-of-six layers",
    )
    cts_expect_texture(
        t,
        f,
        {
            usage = {.Texture_Binding},
            dimension = .D3,
            format = .RGBA8_Unorm,
            size = {width = 4, height = 4, depth_or_array_layers = 4},
            mip_level_count = 1,
            sample_count = 1,
            texture_binding_view_dimension = .D2_Array,
        },
        true,
        "2d-array binding dimension on 3d texture",
    )
}

cts_tbvd_layout :: proc(device: gpu.Device, view_dimension: gpu.Texture_View_Dimension) -> gpu.Bind_Group_Layout {
    entries := [2]gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Fragment},
            type       = gpu.Texture_Binding_Layout {
                sample_type    = .Float,
                view_dimension = view_dimension,
            },
        },
        {
            binding    = 1,
            visibility = {.Fragment},
            type       = gpu.Sampler_Binding_Layout{type = .Filtering},
        },
    }
    return gpu.device_create_bind_group_layout(device, {entries = entries[:]})
}

cts_tbvd_pipeline :: proc(
    device: gpu.Device,
    pipeline_layout: gpu.Pipeline_Layout,
    source: string,
) -> gpu.Render_Pipeline {
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    if module == {} {
        return {}
    }
    defer gpu.shader_module_release(module)
    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    return gpu.device_create_render_pipeline(device, {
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
}

cts_tbvd_sample_six_layers :: proc(
    t: ^testing.T,
    f: CTS_Fixture,
    view: gpu.Texture_View,
    sampler: gpu.Sampler,
    view_dimension: gpu.Texture_View_Dimension,
    source: string,
    expected: [4]u8,
) {
    layout := cts_tbvd_layout(f.device, view_dimension)
    defer gpu.bind_group_layout_release(layout)
    if layout == {} {
        testing.expect(t, false, "failed to create binding-view-dimension layout")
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
        testing.expect(t, false, "failed to create binding-view-dimension bind group")
        return
    }
    pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = {layout},
    })
    defer gpu.pipeline_layout_release(pipeline_layout)
    pipeline := cts_tbvd_pipeline(f.device, pipeline_layout, source)
    defer gpu.render_pipeline_release(pipeline)
    if pipeline == {} {
        testing.expect(t, false, "failed to create binding-view-dimension pipeline")
        return
    }
    target, target_view := cts_tvs_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(target_view)
    before := cts_errors()
    pixel := cts_tvs_render_and_read(t, f, target, target_view, pipeline, group)
    testing.expect_value(t, cts_errors() - before, 0)
    testing.expect_value(t, pixel, expected)
}

@(test)
cts_texture_binding_view_dimension_2d_array_sampling :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    queue := gpu.device_get_queue(f.device)
    defer gpu.queue_release(queue)

    width :: 4
    height :: 4
    layers :: 6
    texture := gpu.device_create_texture(f.device, {
        usage                           = {.Texture_Binding, .Copy_Dst},
        dimension                       = .D2,
        format                          = .RGBA8_Unorm,
        size                            = {width = width, height = height, depth_or_array_layers = layers},
        mip_level_count                 = 1,
        sample_count                    = 1,
        texture_binding_view_dimension = .D2_Array,
    })
    defer gpu.texture_release(texture)
    if texture == {} {
        testing.expect(t, false, "failed to create 2d-array binding-dimension texture")
        return
    }

    data := make([]u8, int(width * height * 4 * layers), context.temp_allocator)
    for layer in 0 ..< layers {
        color := [4]u8{0, 0, 255, 255}
        if layer == 2 {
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

    view := gpu.texture_create_view(texture, {dimension = .D2_Array})
    defer gpu.texture_view_release(view)
    if view == {} {
        testing.expect(t, false, "failed to create 2d-array view of six-layer texture")
        return
    }
    sampler := gpu.device_create_sampler(f.device)
    defer gpu.sampler_release(sampler)
    if sampler == {} {
        testing.expect(t, false, "failed to create sampler")
        return
    }
    cts_tbvd_sample_six_layers(
        t,
        f,
        view,
        sampler,
        .D2_Array,
        TEXTURE_BINDING_VIEW_DIMENSION_ARRAY_WGSL,
        {255, 0, 0, 255},
    )
}

@(test)
cts_texture_binding_view_dimension_cube_sampling :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    queue := gpu.device_get_queue(f.device)
    defer gpu.queue_release(queue)

    width :: 4
    height :: 4
    layers :: 6
    texture := gpu.device_create_texture(f.device, {
        usage                           = {.Texture_Binding, .Copy_Dst},
        dimension                       = .D2,
        format                          = .RGBA8_Unorm,
        size                            = {width = width, height = height, depth_or_array_layers = layers},
        mip_level_count                 = 1,
        sample_count                    = 1,
        texture_binding_view_dimension = .Cube,
    })
    defer gpu.texture_release(texture)
    if texture == {} {
        testing.expect(t, false, "failed to create cube binding-dimension texture")
        return
    }

    data := make([]u8, int(width * height * 4 * layers), context.temp_allocator)
    for layer in 0 ..< layers {
        color := [4]u8{0, 0, 255, 255}
        if layer == 0 {
            // +X face.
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

    view := gpu.texture_create_view(texture, {dimension = .Cube})
    defer gpu.texture_view_release(view)
    if view == {} {
        testing.expect(t, false, "failed to create cube view of six-layer texture")
        return
    }
    sampler := gpu.device_create_sampler(f.device)
    defer gpu.sampler_release(sampler)
    if sampler == {} {
        testing.expect(t, false, "failed to create sampler")
        return
    }
    cts_tbvd_sample_six_layers(
        t,
        f,
        view,
        sampler,
        .Cube,
        TEXTURE_BINDING_VIEW_DIMENSION_CUBE_WGSL,
        {255, 0, 0, 255},
    )
}
