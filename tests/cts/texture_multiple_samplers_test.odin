package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// One texture sampled with two different samplers in the same entry point.
// GLSL collapses each texture/sampler pair into a combined sampler uniform, so
// this checks that both pairs bind to the same texture on separate units.

TEXTURE_MULTIPLE_SAMPLERS_WGSL :: `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var nearest_samp: sampler;
@group(0) @binding(2) var linear_samp: sampler;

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

fn sample_pair(
    t: texture_2d<f32>,
    nearest: sampler,
    linear: sampler,
    uv: vec2<f32>,
) -> vec4<f32> {
    let a = textureSampleLevel(t, nearest, uv, 0.0);
    let b = textureSampleLevel(t, linear, uv, 0.0);
    return vec4<f32>(a.r, b.g, 0.0, 1.0);
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return sample_pair(tex, nearest_samp, linear_samp, vec2<f32>(0.5, 0.5));
}
`

@(test)
cts_texture_multiple_samplers :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    queue := gpu.device_get_queue(f.device)
    defer gpu.queue_release(queue)

    texture := gpu.device_create_texture(f.device, {
        usage           = {.Texture_Binding, .Copy_Dst},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 2, height = 1, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    defer gpu.texture_release(texture)
    if texture == {} {
        testing.expect(t, false, "failed to create source texture")
        return
    }
    pixels := [8]u8{255, 0, 0, 255, 0, 255, 0, 255}
    gpu.queue_write_texture(
        queue,
        {texture = texture, mip_level = 0, aspect = .All},
        pixels[:],
        {bytes_per_row = 8, rows_per_image = 1},
        {width = 2, height = 1, depth_or_array_layers = 1},
    )

    target := gpu.device_create_texture(f.device, {
        usage           = {.Render_Attachment, .Copy_Src},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    defer gpu.texture_release(target)
    target_view := gpu.texture_create_view(target, {})
    defer gpu.texture_view_release(target_view)
    source_view := gpu.texture_create_view(texture, {})
    defer gpu.texture_view_release(source_view)
    if target == {} || target_view == {} || source_view == {} {
        testing.expect(t, false, "failed to create texture views")
        return
    }

    layout_entries := [3]gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Fragment},
            type       = gpu.Texture_Binding_Layout{sample_type = .Float},
        },
        {
            binding    = 1,
            visibility = {.Fragment},
            type       = gpu.Sampler_Binding_Layout{type = .Filtering},
        },
        {
            binding    = 2,
            visibility = {.Fragment},
            type       = gpu.Sampler_Binding_Layout{type = .Filtering},
        },
    }
    layout := gpu.device_create_bind_group_layout(f.device, {entries = layout_entries[:]})
    defer gpu.bind_group_layout_release(layout)
    nearest := gpu.device_create_sampler(f.device, {
        mag_filter = .Nearest,
        min_filter = .Nearest,
    })
    defer gpu.sampler_release(nearest)
    linear := gpu.device_create_sampler(f.device, {
        mag_filter = .Linear,
        min_filter = .Linear,
    })
    defer gpu.sampler_release(linear)
    pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = {layout},
    })
    defer gpu.pipeline_layout_release(pipeline_layout)
    if layout == {} || nearest == {} || linear == {} || pipeline_layout == {} {
        testing.expect(t, false, "failed to create bind resources")
        return
    }
    group := gpu.device_create_bind_group(f.device, {
        layout  = layout,
        entries = {
            {binding = 0, resource = source_view},
            {binding = 1, resource = nearest},
            {binding = 2, resource = linear},
        },
    })
    defer gpu.bind_group_release(group)
    if group == {} {
        testing.expect(t, false, "failed to create bind group")
        return
    }

    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = TEXTURE_MULTIPLE_SAMPLERS_WGSL},
    })
    defer gpu.shader_module_release(module)
    if module == {} {
        testing.expect(t, false, "failed to create shader module")
        return
    }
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
        testing.expect(t, false, "failed to create render pipeline")
        return
    }

    readback := gpu.device_create_buffer(f.device, {
        size  = 1024,
        usage = {.Copy_Dst, .Map_Read},
    })
    defer gpu.buffer_release(readback)
    if readback == {} {
        testing.expect(t, false, "failed to create readback buffer")
        return
    }
    encoder := gpu.device_create_command_encoder(f.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view        = target_view,
            depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
            ops         = {.Clear, .Store, gpu.COLOR_BLACK},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_bind_group(pass, 0, group)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        gpu.Texel_Copy_Texture_Info{texture = target},
        gpu.Texel_Copy_Buffer_Info {
            buffer = readback,
            layout = {
                bytes_per_row  = 256,
                rows_per_image = 4,
            },
        },
        {width = 4, height = 4, depth_or_array_layers = 1},
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.queue_submit(queue, {command_buffer})
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
    gpu.command_encoder_release(encoder)

    future := gpu.buffer_map_async(readback, .Read, 0, 4, {})
    info := gpu.Future_Wait_Info{future = future}
    status := gpu.instance_wait_any(f.instance, []^gpu.Future_Wait_Info{&info})
    pixel: [4]u8
    if status != .Success {
        testing.expect(t, false, "multiple-sampler readback did not complete")
        return
    }
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 4)
    if ptr != nil {
        copy(pixel[:], (cast([^]u8)ptr)[:4])
    }
    gpu.buffer_unmap(readback)

    testing.expect(t, pixel[0] == 0 || pixel[0] == 255)
    testing.expect(t, pixel[1] >= 120 && pixel[1] <= 135)
}
