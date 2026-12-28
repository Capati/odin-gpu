#+build windows
package d3d11_tests

import gpu "../../gpu"
import "core:testing"

// Fullscreen triangle that compares the shadow map at depth 0.5 against a
// reference of 0.5 and writes the comparison result to red.
TEST_WGSL_DEPTH_COMPARE :: `
@group(0) @binding(0) var shadow_map: texture_depth_2d;
@group(0) @binding(1) var shadow_sampler: sampler_comparison;

struct VSOut {
    @builtin(position) pos: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VSOut {
    var corners = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    var out: VSOut;
    out.pos = vec4<f32>(corners[vid], 0.0, 1.0);
    return out;
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    let lit = textureSampleCompareLevel(shadow_map, shadow_sampler, vec2<f32>(0.5, 0.5), 0.5);
    return vec4<f32>(lit, 0.0, 0.0, 1.0);
}
`

@(test)
test_d3d11_depth32_float_srv_comparison_sampling :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    // Depth target with texture binding: D3D11 creates the resource typeless,
    // so the SRV must use R32_FLOAT rather than the D32_FLOAT DSV format.
    depth := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .Depth32_Float,
        usage  = {.Render_Attachment, .Texture_Binding},
    })
    testing.expect(t, depth != {})
    defer gpu.texture_destroy(depth)
    defer gpu.texture_release(depth)
    depth_view := gpu.texture_create_view(depth, {
        format            = .Depth32_Float,
        dimension         = .D2,
        aspect            = .Depth_Only,
        mip_level_count   = 1,
        array_layer_count = 1,
    })
    testing.expect(t, depth_view != {})
    defer gpu.texture_view_release(depth_view)

    color := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, color != {})
    defer gpu.texture_destroy(color)
    defer gpu.texture_release(color)
    color_view := gpu.texture_create_view(color)
    testing.expect(t, color_view != {})
    defer gpu.texture_view_release(color_view)

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.compare = .Less_Equal
    sampler := gpu.device_create_sampler(fixture.device, sampler_desc)
    testing.expect(t, sampler != {})
    defer gpu.sampler_release(sampler)

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            {
                binding    = 0,
                visibility = {.Fragment},
                type = gpu.Texture_Binding_Layout {
                    sample_type    = .Depth,
                    view_dimension = .D2,
                },
            },
            {
                binding    = 1,
                visibility = {.Fragment},
                type       = gpu.Sampler_Binding_Layout{type = .Comparison},
            },
        },
    })
    testing.expect(t, bgl != {})
    defer gpu.bind_group_layout_release(bgl)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bgl,
        entries = {
            {binding = 0, resource = depth_view},
            {binding = 1, resource = sampler},
        },
    })
    testing.expect(t, group != {})
    defer gpu.bind_group_release(group)

    layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = {bgl},
    })
    testing.expect(t, layout != {})
    defer gpu.pipeline_layout_release(layout)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_DEPTH_COMPARE},
    })
    testing.expect(t, module != {})
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        layout      = layout,
        vertex      = {module = module, entry_point = "vs_main"},
        fragment    = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)

    readback := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 256 * 16,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(fixture.device)

    // Clear the depth-only target to 0.5 with no colour attachments.
    ds := gpu.Render_Pass_Depth_Stencil_Attachment {
        view      = depth_view,
        depth_ops = {load = .Clear, store = .Store, clear_value = 0.5},
    }
    depth_pass := gpu.command_encoder_begin_render_pass(encoder, {
        depth_stencil_attachment = &ds,
    })
    gpu.render_pass_end(depth_pass)
    gpu.render_pass_release(depth_pass)

    // Sample the depth target through the comparison sampler.
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = color_view,
            ops  = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_bind_group(pass, 0, group)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)

    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        gpu.Texel_Copy_Texture_Info{texture = color},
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
        testing.expect(t, pixels[0] >= 250, "equal depth reference should compare as lit")
        gpu.buffer_unmap(readback)
    }

    testing.expect_value(t, g_d3d11_test_errors, 0)
}
