#+build windows
package d3d11_tests

import "core:testing"

import gpu "../../gpu"

/*
Fullscreen triangle whose first clip distance keeps only the left half of the
viewport (`-ndc.x >= 0`) while the extra elements exercise the second
`SV_ClipDistance1` output chunk produced for arrays larger than four.
*/
D3D11_WGSL_CLIP_DISTANCES :: `
enable clip_distances;

struct VSOut {
    @builtin(position) pos: vec4<f32>,
    @builtin(clip_distances) clip: array<f32, 5>,
};

@vertex
fn vs_main(@builtin(vertex_index) vi: u32) -> VSOut {
    var corners = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    let p = corners[vi];
    var out: VSOut;
    out.pos = vec4<f32>(p, 0.0, 1.0);
    out.clip[0] = -p.x;
    out.clip[1] = 1.0;
    out.clip[2] = 1.0;
    out.clip[3] = 1.0;
    out.clip[4] = 1.0;
    return out;
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(1.0, 0.0, 0.0, 1.0);
}
`

@(test)
test_d3d11_wgsl_clip_distances_output :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    testing.expect(t, gpu.adapter_has_feature(fixture.adapter, .Clip_Distances))
    testing.expect(t, !gpu.device_has_feature(fixture.device, .Clip_Distances))

    featured, featured_ok := d3d11_feature_fixture(
        []gpu.Feature_Name{.Clip_Distances},
    )
    if !featured_ok {
        return
    }
    defer d3d11_test_fixture_destroy(featured)
    testing.expect(t, gpu.device_has_feature(featured.device, .Clip_Distances))

    module := gpu.device_create_shader_module(featured.device, {
        label = "wgsl clip distance module",
        source = gpu.Shader_Source_WGSL{code = D3D11_WGSL_CLIP_DISTANCES},
    })
    testing.expect(t, module != {})
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {
            format = .RGBA8_Unorm,
            write_mask = gpu.COLOR_WRITES_ALL,
        },
    }
    fragment := gpu.Fragment_State {
        module = module,
        entry_point = "fs_main",
        targets = targets,
    }
    pipeline := gpu.device_create_render_pipeline(featured.device, {
        label = "wgsl clip distance pipeline",
        vertex = {module = module, entry_point = "vs_main"},
        fragment = &fragment,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expect(t, pipeline != {})
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    texture := gpu.device_create_texture(featured.device, {
        label = "wgsl clip distance target",
        size = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(featured.device)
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
    queue := gpu.device_get_queue(featured.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    // Left half has positive clip distance (drawn red); right half is clipped
    // by the negative distance and keeps the blue clear color.
    testing.expect_value(
        t,
        d3d11_read_pixel_rgba8(featured.device, texture, 4, 8),
        [4]u8{255, 0, 0, 255},
    )
    testing.expect_value(
        t,
        d3d11_read_pixel_rgba8(featured.device, texture, 12, 8),
        [4]u8{0, 0, 255, 255},
    )
    testing.expect_value(t, g_d3d11_test_errors, 0)
}
