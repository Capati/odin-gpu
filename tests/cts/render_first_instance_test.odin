package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Instance-index coverage: `@builtin(instance_index)` must include the draw's
// `first_instance`, including in render bundles. Backends whose native
// instance ID starts at zero (OpenGL) add it through a shader uniform.

INSTANCE_INDEX_WGSL :: `
struct Vertex_Output {
    @builtin(position) position: vec4<f32>,
    @location(0) @interpolate(flat) index: u32,
};

@vertex
fn vs_main(
    @builtin(vertex_index) vertex_index: u32,
    @builtin(instance_index) instance_index: u32,
) -> Vertex_Output {
    var position = vec2<f32>(-1.0, -1.0);
    if (vertex_index == 1u) {
        position = vec2<f32>(3.0, -1.0);
    }
    if (vertex_index == 2u) {
        position = vec2<f32>(-1.0, 3.0);
    }
    var output: Vertex_Output;
    output.position = vec4<f32>(position, 0.0, 1.0);
    output.index = instance_index;
    return output;
}

@fragment
fn fs_main(@location(0) @interpolate(flat) index: u32) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(index) / 255.0, 0.0, 0.0, 1.0);
}
`

cts_instance_pipeline :: proc(device: gpu.Device) -> gpu.Render_Pipeline {
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = INSTANCE_INDEX_WGSL},
    })
    if module == {} {
        return {}
    }
    defer gpu.shader_module_release(module)
    targets := cts_plain_target(.RGBA8_Unorm)
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    return gpu.device_create_render_pipeline(device, {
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

cts_instance_render_and_read :: proc(
    t: ^testing.T,
    f: CTS_Fixture,
    target: gpu.Texture,
    target_view: gpu.Texture_View,
    pipeline: gpu.Render_Pipeline,
    first_instance: u32,
    use_bundle: bool,
) -> [4]u8 {
    bundle := gpu.Render_Bundle{}
    defer if bundle != {} {
        gpu.render_bundle_release(bundle)
    }
    if use_bundle {
        formats := [1]gpu.Texture_Format{.RGBA8_Unorm}
        encoder := gpu.device_create_render_bundle_encoder(f.device, {
            color_formats = formats[:],
            sample_count  = 1,
        })
        if encoder == {} {
            testing.expect(t, false, "failed to create render bundle encoder")
            return {}
        }
        defer gpu.render_bundle_encoder_release(encoder)
        gpu.render_bundle_encoder_set_pipeline(encoder, pipeline)
        gpu.render_bundle_encoder_draw(encoder, 3, 1, 0, first_instance)
        bundle = gpu.render_bundle_encoder_finish(encoder)
        if bundle == {} {
            testing.expect(t, false, "failed to finish render bundle")
            return {}
        }
    }

    readback := gpu.device_create_buffer(f.device, {
        size  = 1024,
        usage = {.Copy_Dst, .Map_Read},
    })
    if readback == {} {
        testing.expect(t, false, "failed to create readback buffer")
        return {}
    }
    defer gpu.buffer_release(readback)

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
    if use_bundle {
        gpu.render_pass_execute_bundles(pass, []gpu.Render_Bundle{bundle})
    } else {
        gpu.render_pass_set_pipeline(pass, pipeline)
        gpu.render_pass_draw(pass, 3, 1, 0, first_instance)
    }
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
    queue := gpu.device_get_queue(f.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.queue_release(queue)
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
    gpu.command_encoder_release(encoder)

    future := gpu.buffer_map_async(readback, .Read, 0, 4, {})
    info := gpu.Future_Wait_Info{future = future}
    status := gpu.instance_wait_any(f.instance, []^gpu.Future_Wait_Info{&info})
    pixel: [4]u8
    if status != .Success {
        testing.expect(t, false, "instance-index readback did not complete")
        return pixel
    }
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 4)
    if ptr != nil {
        copy(pixel[:], (cast([^]u8)ptr)[:4])
    }
    gpu.buffer_unmap(readback)
    return pixel
}

@(test)
cts_render_instance_index_first_instance :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    target, view := cts_tvs_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(view)
    pipeline := cts_instance_pipeline(f.device)
    defer gpu.render_pipeline_release(pipeline)
    if target == {} || view == {} || pipeline == {} {
        testing.expect(t, false, "failed to create instance-index resources")
        return
    }

    before := cts_errors()
    pixel := cts_instance_render_and_read(t, f, target, view, pipeline, 0, false)
    testing.expect_value(t, cts_errors() - before, 0)
    testing.expect_value(t, pixel, [4]u8{0, 0, 0, 255})

    before = cts_errors()
    pixel = cts_instance_render_and_read(t, f, target, view, pipeline, 7, false)
    testing.expect_value(t, cts_errors() - before, 0)
    testing.expect_value(t, pixel, [4]u8{7, 0, 0, 255})

    before = cts_errors()
    pixel = cts_instance_render_and_read(t, f, target, view, pipeline, 7, true)
    testing.expect_value(t, cts_errors() - before, 0)
    testing.expect_value(t, pixel, [4]u8{7, 0, 0, 255})
}
