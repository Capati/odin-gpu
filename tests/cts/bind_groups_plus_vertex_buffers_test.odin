package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// `max_bind_groups_plus_vertex_buffers` validation: a render pipeline and a
// draw cannot occupy more bind group plus vertex buffer slots than the device
// limit allows, counting empty slots below the highest used index.

@(private = "file")
cts_bgpvb_pipeline :: proc(
    t: ^testing.T,
    device: gpu.Device,
    layout: gpu.Pipeline_Layout,
    buffers: []gpu.Vertex_Buffer_Layout,
) -> (
    pipeline: gpu.Render_Pipeline,
    failed:  bool,
) {
    targets := cts_plain_target(.RGBA8_Unorm)
    before := cts_errors()
    pipeline = cts_make_render_pipeline_full(
        device,
        targets[:],
        nil,
        1,
        .Triangle_List,
        .Undefined,
        buffers,
        layout,
    )
    failed = cts_errors() - before > 0
    if pipeline == {} && !failed {
        testing.expect(t, false, "slot-limit pipeline was refused without reporting an error")
    }
    return
}

@(private = "file")
cts_bgpvb_pipeline_layout :: proc(
    device: gpu.Device,
    group_count: int,
    empty_layout: gpu.Bind_Group_Layout,
) -> gpu.Pipeline_Layout {
    layouts := make([]gpu.Bind_Group_Layout, group_count, context.temp_allocator)
    for i in 0 ..< group_count {
        layouts[i] = empty_layout
    }
    return gpu.device_create_pipeline_layout(device, {bind_group_layouts = layouts})
}

@(test)
cts_limit_render_pipeline_bind_groups_plus_vertex_buffers :: proc(t: ^testing.T) {
    limits := cts_base_limits()
    limits.max_bind_groups_plus_vertex_buffers = 3
    f := cts_make_fixture({required_limits = limits})
    defer cts_destroy_fixture(f)

    empty := cts_layout_create(f.device, nil)
    defer gpu.bind_group_layout_release(empty)
    if empty == {} {
        testing.expect(t, false, "failed to create the empty bind group layout")
        return
    }

    one_buffer := [1]gpu.Vertex_Buffer_Layout{{array_stride = 0}}
    two_buffers := [2]gpu.Vertex_Buffer_Layout{{array_stride = 0}, {array_stride = 0}}

    layout2 := cts_bgpvb_pipeline_layout(f.device, 2, empty)
    defer gpu.pipeline_layout_release(layout2)
    layout3 := cts_bgpvb_pipeline_layout(f.device, 3, empty)
    defer gpu.pipeline_layout_release(layout3)
    layout4 := cts_bgpvb_pipeline_layout(f.device, 4, empty)
    defer gpu.pipeline_layout_release(layout4)

    rows := [5]struct {
        layout:      gpu.Pipeline_Layout,
        buffers:     []gpu.Vertex_Buffer_Layout,
        should_fail: bool,
        what:        string,
    } {
        {layout3, nil, false, "three bind groups at the limit"},
        {layout4, nil, true, "four bind groups over the limit"},
        {layout2, one_buffer[:], false, "two bind groups and one vertex buffer at the limit"},
        {layout3, one_buffer[:], true, "three bind groups and one vertex buffer over the limit"},
        {layout2, two_buffers[:], true, "two bind groups and two vertex buffers over the limit"},
    }
    for row in rows {
        pipeline, failed := cts_bgpvb_pipeline(t, f.device, row.layout, row.buffers)
        cts_expect_outcome(t, failed ? 1 : 0, row.should_fail, row.what)
        if pipeline != {} {
            gpu.render_pipeline_release(pipeline)
        }
    }

    // An inferred layout without bindings still counts its vertex buffers.
    buffers3 := [3]gpu.Vertex_Buffer_Layout {
        {array_stride = 0},
        {array_stride = 0},
        {array_stride = 0},
    }
    buffers4 := [4]gpu.Vertex_Buffer_Layout {
        {array_stride = 0},
        {array_stride = 0},
        {array_stride = 0},
        {array_stride = 0},
    }
    pipeline, failed := cts_bgpvb_pipeline(t, f.device, {}, buffers3[:])
    cts_expect_outcome(t, failed ? 1 : 0, false, "three vertex buffers with an inferred layout at the limit")
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
    pipeline, failed = cts_bgpvb_pipeline(t, f.device, {}, buffers4[:])
    cts_expect_outcome(t, failed ? 1 : 0, true, "four vertex buffers with an inferred layout over the limit")
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
}

@(test)
cts_limit_inferred_bind_groups_plus_vertex_buffers :: proc(t: ^testing.T) {
    // Inferring a render pipeline layout from shader reflection is only
    // validated by the Vulkan backend.
    when ODIN_OS == .JS || CTS_USE_D3D11 || CTS_USE_GL {
        return
    }
    limits := cts_base_limits()
    limits.max_bind_groups_plus_vertex_buffers = 3
    f := cts_make_fixture({required_limits = limits})
    defer cts_destroy_fixture(f)

    source := `
@group(2) @binding(0) var<uniform> u: vec4<f32>;

@vertex
fn vs_main(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(u.x * f32(i), 0.0, 0.0, 1.0);
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(1.0, 0.0, 0.0, 1.0);
}
`
    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    defer if module != {} {
        gpu.shader_module_release(module)
    }
    if module == {} {
        testing.expect(t, false, "failed to create the inferred-layout shader module")
        return
    }

    targets := cts_plain_target(.RGBA8_Unorm)
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    descriptor := gpu.Render_Pipeline_Descriptor {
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
    }

    before := cts_errors()
    pipeline := gpu.device_create_render_pipeline(f.device, descriptor)
    cts_expect_outcome(t, cts_errors() - before, false, "three inferred bind groups at the limit")
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }

    one_buffer := [1]gpu.Vertex_Buffer_Layout{{array_stride = 0}}
    descriptor.vertex.buffers = one_buffer[:]
    before = cts_errors()
    pipeline = gpu.device_create_render_pipeline(f.device, descriptor)
    cts_expect_outcome(
        t,
        cts_errors() - before,
        true,
        "three inferred bind groups plus one vertex buffer over the limit",
    )
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
}

@(private = "file")
cts_bgpvb_draw_errors :: proc(
    t: ^testing.T,
    f: CTS_Fixture,
    view: gpu.Texture_View,
    pipeline: gpu.Render_Pipeline,
    group: gpu.Bind_Group,
    vertex_buffer: gpu.Buffer,
    group_slot: Maybe(u32),
    clear_group: bool,
    vertex_slot: Maybe(u32),
) -> int {
    before := cts_errors()
    encoder := gpu.device_create_command_encoder(f.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {.Clear, .Store, gpu.COLOR_BLACK}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    if slot, bind := group_slot.?; bind {
        gpu.render_pass_set_bind_group(pass, slot, group)
        if clear_group {
            gpu.render_pass_set_bind_group(pass, slot, {})
        }
    }
    if slot, bind := vertex_slot.?; bind {
        gpu.render_pass_set_vertex_buffer(pass, slot, vertex_buffer)
    }
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
    return cts_errors() - before
}

@(test)
cts_render_draw_bind_groups_plus_vertex_buffers :: proc(t: ^testing.T) {
    limits := cts_base_limits()
    limits.max_bind_groups_plus_vertex_buffers = 3
    f := cts_make_fixture({required_limits = limits})
    defer cts_destroy_fixture(f)

    target, view := cts_multi_draw_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(view)

    empty := cts_layout_create(f.device, nil)
    defer gpu.bind_group_layout_release(empty)
    layout := cts_bgpvb_pipeline_layout(f.device, 1, empty)
    defer gpu.pipeline_layout_release(layout)
    group := gpu.device_create_bind_group(f.device, {layout = empty})
    defer gpu.bind_group_release(group)
    vertex_buffer := gpu.device_create_buffer(f.device, {
        size  = 64,
        usage = {.Vertex},
    })
    defer gpu.buffer_release(vertex_buffer)
    pipeline, pipeline_failed := cts_bgpvb_pipeline(t, f.device, layout, nil)
    if pipeline_failed || pipeline == {} || group == {} || vertex_buffer == {} {
        testing.expect(t, false, "failed to create the draw-limit resources")
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    rows := [7]struct {
        group_slot:  Maybe(u32),
        clear_group: bool,
        vertex_slot: Maybe(u32),
        should_fail: bool,
        what:        string,
    } {
        {0, false, 0, false, "one bind group and one vertex buffer"},
        {2, false, nil, false, "a bind group at the highest slot without vertex buffers"},
        {2, false, 0, true, "a bind group and a vertex buffer over the limit"},
        {0, false, 2, true, "a bind group and a vertex buffer at the highest slot over the limit"},
        {nil, false, 5, true, "vertex buffer slot gaps counted toward the limit"},
        {2, true, 0, false, "a cleared bind group slot no longer counts"},
        {nil, false, 0, false, "one vertex buffer without bind groups"},
    }
    for row in rows {
        errors := cts_bgpvb_draw_errors(
            t,
            f,
            view,
            pipeline,
            group,
            vertex_buffer,
            row.group_slot,
            row.clear_group,
            row.vertex_slot,
        )
        cts_expect_outcome(t, errors, row.should_fail, row.what)
    }
}

@(private = "file")
cts_bgpvb_bundle_errors :: proc(
    t: ^testing.T,
    f: CTS_Fixture,
    pipeline: gpu.Render_Pipeline,
    group: gpu.Bind_Group,
    vertex_buffer: gpu.Buffer,
    group_slot: u32,
    vertex_slot: u32,
) -> int {
    before := cts_errors()
    color_formats := [1]gpu.Texture_Format{.RGBA8_Unorm}
    encoder := gpu.device_create_render_bundle_encoder(f.device, {
        color_formats = color_formats[:],
        sample_count  = 1,
    })
    if encoder == {} {
        testing.expect(t, false, "failed to create the render bundle encoder")
        return 0
    }
    gpu.render_bundle_encoder_set_pipeline(encoder, pipeline)
    gpu.render_bundle_encoder_set_bind_group(encoder, group_slot, group)
    gpu.render_bundle_encoder_set_vertex_buffer(
        encoder,
        vertex_slot,
        vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_bundle_encoder_draw(encoder, 3, 1, 0, 0)
    bundle := gpu.render_bundle_encoder_finish(encoder)
    gpu.render_bundle_encoder_release(encoder)
    if bundle != {} {
        gpu.render_bundle_release(bundle)
    }
    return cts_errors() - before
}

@(test)
cts_render_bundle_bind_groups_plus_vertex_buffers :: proc(t: ^testing.T) {
    limits := cts_base_limits()
    limits.max_bind_groups_plus_vertex_buffers = 3
    f := cts_make_fixture({required_limits = limits})
    defer cts_destroy_fixture(f)

    empty := cts_layout_create(f.device, nil)
    defer gpu.bind_group_layout_release(empty)
    layout := cts_bgpvb_pipeline_layout(f.device, 1, empty)
    defer gpu.pipeline_layout_release(layout)
    group := gpu.device_create_bind_group(f.device, {layout = empty})
    defer gpu.bind_group_release(group)
    vertex_buffer := gpu.device_create_buffer(f.device, {
        size  = 64,
        usage = {.Vertex},
    })
    defer gpu.buffer_release(vertex_buffer)
    pipeline, pipeline_failed := cts_bgpvb_pipeline(t, f.device, layout, nil)
    if pipeline_failed || pipeline == {} || group == {} || vertex_buffer == {} {
        testing.expect(t, false, "failed to create the bundle-limit resources")
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    errors := cts_bgpvb_bundle_errors(t, f, pipeline, group, vertex_buffer, 0, 0)
    cts_expect_outcome(t, errors, false, "bundle draw within the limit")

    errors = cts_bgpvb_bundle_errors(t, f, pipeline, group, vertex_buffer, 2, 0)
    cts_expect_outcome(t, errors, true, "bundle draw over the limit")
}
