package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Immediate-data coverage: full and partial updates, render-bundle updates and
// validation. Tests skip when the adapter does not expose `Immediates` or an
// immediate block large enough for a vec4.

IMMEDIATES_WGSL :: `
enable immediates;

struct Params {
    color: vec4<f32>,
};

var<immediate> params: Params;

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32) -> @builtin(position) vec4<f32> {
    var position = vec2<f32>(-1.0, -1.0);
    if (vertex_index == 1u) {
        position = vec2<f32>(3.0, -1.0);
    }
    if (vertex_index == 2u) {
        position = vec2<f32>(-1.0, 3.0);
    }
    return vec4<f32>(position, 0.0, 1.0);
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return params.color;
}
`

cts_immediates_fixture :: proc() -> (f: CTS_Fixture, ok: bool) {
    instance_desc := gpu.Instance_Descriptor {
        backends = cts_backends(),
    }
    when ODIN_OS == .JS {
        instance_desc.display = gpu.HTML_Canvas_Handle {
            selector = "#canvas",
        }
    }
    instance := gpu.create_instance(context.allocator, instance_desc)
    if instance == nil {
        return
    }
    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        return
    }
    if !gpu.adapter_has_feature(adapter, .Immediates) {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    limits := gpu.adapter_get_limits(adapter)
    if limits.max_immediate_size < 16 {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    features := [1]gpu.Feature_Name{.Immediates}
    device := cts_make_device(adapter, {
        required_features = features[:],
        required_limits   = limits,
    })
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    g_cts_errors = 0
    f = {
        instance = instance,
        adapter  = adapter,
        device   = device,
    }
    ok = true
    return
}

cts_immediates_target :: proc(device: gpu.Device) -> (gpu.Texture, gpu.Texture_View) {
    texture := gpu.device_create_texture(device, {
        usage           = {.Render_Attachment, .Copy_Src},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    return texture, gpu.texture_create_view(texture, {})
}

cts_immediates_pipeline :: proc(device: gpu.Device) -> (gpu.Render_Pipeline, gpu.Pipeline_Layout) {
    layout := gpu.device_create_pipeline_layout(device, {immediate_size = 16})
    if layout == {} {
        return {}, {}
    }
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = IMMEDIATES_WGSL},
    })
    if module == {} {
        gpu.pipeline_layout_release(layout)
        return {}, {}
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
    pipeline := gpu.device_create_render_pipeline(device, {
        layout = layout,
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
    if pipeline == {} {
        gpu.pipeline_layout_release(layout)
        return {}, {}
    }
    return pipeline, layout
}

cts_immediates_render_and_read :: proc(
    t: ^testing.T,
    f: CTS_Fixture,
    target: gpu.Texture,
    view: gpu.Texture_View,
    pipeline: gpu.Render_Pipeline,
    color: [4]f32,
    split: bool,
    bundle: gpu.Render_Bundle,
) -> [4]u8 {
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
            view        = view,
            depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
            ops         = {.Clear, .Store, gpu.COLOR_BLACK},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    if bundle != {} {
        gpu.render_pass_execute_bundles(pass, []gpu.Render_Bundle{bundle})
    } else {
        gpu.render_pass_set_pipeline(pass, pipeline)
        values := color
        if split {
            gpu.render_pass_set_immediates(pass, 0, rawptr(&values[0]), 8)
            gpu.render_pass_set_immediates(pass, 8, rawptr(&values[2]), 8)
        } else {
            gpu.render_pass_set_immediates(pass, 0, rawptr(&values[0]), 16)
        }
        gpu.render_pass_draw(pass, 3, 1, 0, 0)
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
        testing.expect(t, false, "immediate readback mapping did not complete")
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
cts_render_immediates_render_pass :: proc(t: ^testing.T) {
    f, ok := cts_immediates_fixture()
    if !ok {
        return
    }
    defer cts_destroy_fixture(f)
    target, view := cts_immediates_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(view)
    pipeline, layout := cts_immediates_pipeline(f.device)
    defer gpu.render_pipeline_release(pipeline)
    defer gpu.pipeline_layout_release(layout)
    if target == {} || view == {} || pipeline == {} {
        testing.expect(t, false, "failed to create immediate resources")
        return
    }

    before := cts_errors()
    pixel := cts_immediates_render_and_read(
        t,
        f,
        target,
        view,
        pipeline,
        {1, 0, 0, 1},
        false,
        {},
    )
    testing.expect_value(t, cts_errors() - before, 0)
    testing.expect_value(t, pixel, [4]u8{255, 0, 0, 255})

    before = cts_errors()
    pixel = cts_immediates_render_and_read(
        t,
        f,
        target,
        view,
        pipeline,
        {0, 1, 0, 1},
        true,
        {},
    )
    testing.expect_value(t, cts_errors() - before, 0)
    testing.expect_value(t, pixel, [4]u8{0, 255, 0, 255})
}

@(test)
cts_render_immediates_bundle :: proc(t: ^testing.T) {
    f, ok := cts_immediates_fixture()
    if !ok {
        return
    }
    defer cts_destroy_fixture(f)
    target, view := cts_immediates_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(view)
    pipeline, layout := cts_immediates_pipeline(f.device)
    defer gpu.render_pipeline_release(pipeline)
    defer gpu.pipeline_layout_release(layout)
    if target == {} || view == {} || pipeline == {} {
        testing.expect(t, false, "failed to create immediate resources")
        return
    }

    formats := [1]gpu.Texture_Format{.RGBA8_Unorm}
    encoder := gpu.device_create_render_bundle_encoder(f.device, {
        color_formats = formats[:],
        sample_count  = 1,
    })
    if encoder == {} {
        testing.expect(t, false, "failed to create render bundle encoder")
        return
    }
    defer gpu.render_bundle_encoder_release(encoder)
    color := [4]f32{0, 0, 1, 1}
    before := cts_errors()
    gpu.render_bundle_encoder_set_pipeline(encoder, pipeline)
    gpu.render_bundle_encoder_set_immediates(encoder, 0, rawptr(&color[0]), 16)
    gpu.render_bundle_encoder_draw(encoder, 3, 1, 0, 0)
    bundle := gpu.render_bundle_encoder_finish(encoder)
    testing.expect_value(t, cts_errors() - before, 0)
    if bundle == {} {
        testing.expect(t, false, "failed to finish render bundle")
        return
    }
    defer gpu.render_bundle_release(bundle)

    pixel := cts_immediates_render_and_read(t, f, target, view, pipeline, color, false, bundle)
    testing.expect_value(t, pixel, [4]u8{0, 0, 255, 255})
}

@(test)
cts_render_immediates_validation :: proc(t: ^testing.T) {
    f, ok := cts_immediates_fixture()
    if !ok {
        return
    }
    defer cts_destroy_fixture(f)
    target, view := cts_immediates_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(view)
    pipeline, layout := cts_immediates_pipeline(f.device)
    defer gpu.render_pipeline_release(pipeline)
    defer gpu.pipeline_layout_release(layout)
    if target == {} || view == {} || pipeline == {} {
        testing.expect(t, false, "failed to create immediate resources")
        return
    }

    encoder := gpu.device_create_command_encoder(f.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view        = view,
            depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
            ops         = {.Clear, .Store, gpu.COLOR_BLACK},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    color := [4]f32{1, 0, 0, 1}
    before := cts_errors()
    gpu.render_pass_set_immediates(pass, 0, rawptr(&color[0]), 16)
    testing.expect_value(t, cts_errors() - before, 1)

    gpu.render_pass_set_pipeline(pass, pipeline)
    before = cts_errors()
    gpu.render_pass_set_immediates(pass, 2, rawptr(&color[0]), 8)
    testing.expect_value(t, cts_errors() - before, 1)

    before = cts_errors()
    gpu.render_pass_set_immediates(pass, 0, rawptr(&color[0]), 20)
    testing.expect_value(t, cts_errors() - before, 1)

    gpu.render_pass_end(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
    gpu.command_encoder_release(encoder)
}
