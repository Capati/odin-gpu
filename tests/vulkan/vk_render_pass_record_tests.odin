#+build !js
package vulkan_tests

// Core
import "core:strings"
import "core:testing"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan render pass recording: binding validators,
multi-draw draw-state checks, immediate data, query slot rules, and dynamic
offset lifetime.
*/

/*
Small render pass used by the recording tests so each test can focus on the
specific command under exercise.
*/
VK_RPR_Pass_Fixture :: struct {
    encoder: gpu.Command_Encoder,
    pass:    gpu.Render_Pass,
    texture: gpu.Texture,
    view:    gpu.Texture_View,
}

/*
Creates a Vulkan-only instance, adapter, and device with the requested features
enabled. Returns `ok == false` when no adapter or one of the features is
unavailable so callers can skip gracefully.
*/
@(private = "file")
vk_rpr_make_device :: proc(
    required_features: []gpu.Feature_Name = nil,
    use_adapter_limits := false,
) -> (
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
    ok: bool,
) {
    instance = gpu.create_instance(context.allocator, {
        backends = {.Vulkan},
    })
    if instance == nil {
        return
    }
    adapter = gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        return
    }
    if !gpu.adapter_has_features(adapter, required_features) {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }

    limits := gpu.DEFAULT_DOWNLEVEL_LIMITS
    if use_adapter_limits {
        limits = gpu.adapter_get_limits(adapter)
    }
    device = gpu.adapter_create_device(adapter, {
        required_features              = required_features,
        required_limits                = limits,
        uncaptured_error_callback_info = {
            callback = vk_test_swallow_error,
        },
    })
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    ok = true
    return
}

/*
Releases the resources created by `vk_rpr_make_device`.
*/
@(private = "file")
vk_rpr_destroy_device :: proc(
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
) {
    if device != nil {
        gpu.device_release(device)
    }
    if adapter != {} {
        gpu.adapter_release(adapter)
    }
    if instance != nil {
        gpu.instance_release(instance)
    }
}

/*
Pops a validation error scope and checks that it captured a validation error
whose text contains `needle`.
*/
@(private = "file")
vk_rpr_expect_validation :: proc(t: ^testing.T, device: gpu.Device, needle: string) {
    popped := vk_test_pop_error_scope(device)
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    if popped.type != .Validation {
        return
    }
    message := vk_test_pop_error_message(&popped)
    testing.expectf(
        t,
        strings.contains(message, needle),
        "expected validation error containing %s, got: %s",
        needle,
        message,
    )
}

/*
Pops a validation error scope and checks that it captured no error.
*/
@(private = "file")
vk_rpr_expect_clean :: proc(t: ^testing.T, device: gpu.Device) {
    popped := vk_test_pop_error_scope(device)
    testing.expectf(
        t,
        popped.type == .No_Error,
        "unexpected %v error: %s",
        popped.type,
        vk_test_pop_error_message(&popped),
    )
}

/*
Starts a small RGBA8 render pass on `device`. Optional timestamp writes and an
occlusion query set are forwarded to the pass descriptor.
*/
@(private = "file")
vk_rpr_begin_pass :: proc(
    device: gpu.Device,
    timestamp_writes: ^gpu.Render_Pass_Timestamp_Writes = nil,
    occlusion_query_set: gpu.Query_Set = {},
) -> (
    result: VK_RPR_Pass_Fixture,
    ok: bool,
) {
    result.texture = gpu.device_create_texture(device, {
        size   = {
            width                 = 4,
            height                = 4,
            depth_or_array_layers = 1,
        },
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment},
    })
    if result.texture == {} {
        return
    }
    result.view = gpu.texture_create_view(result.texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    if result.view == {} {
        gpu.texture_release(result.texture)
        result.texture = {}
        return
    }
    result.encoder = gpu.device_create_command_encoder(device)
    if result.encoder == {} {
        gpu.texture_view_release(result.view)
        gpu.texture_release(result.texture)
        result = {}
        return
    }

    attachment := [1]gpu.Render_Pass_Color_Attachment {
        {
            view        = result.view,
            depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
            ops         = {
                load        = .Clear,
                store       = .Store,
                clear_value = gpu.COLOR_BLACK,
            },
        },
    }
    result.pass = gpu.command_encoder_begin_render_pass(result.encoder, {
        color_attachments   = attachment[:],
        timestamp_writes    = timestamp_writes,
        occlusion_query_set = occlusion_query_set,
    })
    if result.pass == {} {
        gpu.command_encoder_release(result.encoder)
        gpu.texture_view_release(result.view)
        gpu.texture_release(result.texture)
        result = {}
        return
    }
    ok = true
    return
}

/*
Ends and releases a pass fixture, optionally checking that ending the pass
reports the given validation error first.
*/
@(private = "file")
vk_rpr_finish_pass :: proc(
    t: ^testing.T,
    device: gpu.Device,
    fixture: ^VK_RPR_Pass_Fixture,
    end_error := "",
) {
    if fixture.pass != {} {
        if end_error != "" {
            gpu.device_push_error_scope(device, .Validation)
        }
        gpu.render_pass_end(fixture.pass)
        if end_error != "" {
            vk_rpr_expect_validation(t, device, end_error)
        }
        gpu.render_pass_release(fixture.pass)
        fixture.pass = {}
    }
    if fixture.encoder != {} {
        cmdbuf := gpu.command_encoder_finish(fixture.encoder)
        gpu.command_encoder_release(fixture.encoder)
        fixture.encoder = {}
        testing.expect(t, cmdbuf != {}, "command encoder finish failed")
        if cmdbuf != {} {
            gpu.command_buffer_release(cmdbuf)
        }
    }
    if fixture.view != {} {
        gpu.texture_view_release(fixture.view)
        fixture.view = {}
    }
    if fixture.texture != {} {
        gpu.texture_release(fixture.texture)
        fixture.texture = {}
    }
}

/*
Creates a simple render pipeline matching an RGBA8 target. `vertex_buffers`
adds a single `Float32x2` vertex slot, `uniform_binding` adds a uniform at
group 0 binding 0 used by the vertex stage, and `layout` selects an explicit
layout when non-empty.
*/
@(private = "file")
vk_rpr_create_pipeline :: proc(
    device: gpu.Device,
    vertex_buffers := false,
    uniform_binding := false,
    topology: gpu.Primitive_Topology = .Triangle_List,
    strip_index_format: gpu.Index_Format = .Undefined,
    layout: gpu.Pipeline_Layout = {},
) -> gpu.Render_Pipeline {
    src := `
@group(0) @binding(0) var<uniform> bound_uniform: vec4<f32>;

struct VsIn {
    @location(0) pos: vec2<f32>,
}

@vertex
fn vs_buffered(in: VsIn) -> @builtin(position) vec4<f32> {
    return vec4<f32>(in.pos, 0.0, 1.0);
}

@vertex
fn vs_empty(@builtin(vertex_index) vi: u32) -> @builtin(position) vec4<f32> {
    let f = f32(vi);
    return vec4<f32>(f, 0.0, 0.0, 1.0);
}

@vertex
fn vs_bound(@builtin(vertex_index) vi: u32) -> @builtin(position) vec4<f32> {
    let f = f32(vi);
    return vec4<f32>(f, 0.0, bound_uniform.x, 1.0);
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(1.0, 0.0, 0.0, 1.0);
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL {
            code = src,
        },
    })
    if module == {} {
        return {}
    }
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {
            format     = .RGBA8_Unorm,
            write_mask = gpu.COLOR_WRITES_ALL,
        },
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    descriptor := gpu.Render_Pipeline_Descriptor {
        layout      = layout,
        primitive   = {
            topology           = topology,
            strip_index_format = strip_index_format,
        },
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
        fragment    = &fragment,
    }
    if uniform_binding {
        descriptor.vertex = gpu.Vertex_State {
            module      = module,
            entry_point = "vs_bound",
        }
    } else if vertex_buffers {
        buffers := []gpu.Vertex_Buffer_Layout {
            {
                array_stride = 8,
                step_mode    = .Vertex,
                attributes   = []gpu.Vertex_Attribute {
                    {
                        format          = .Float32x2,
                        offset          = 0,
                        shader_location = 0,
                    },
                },
            },
        }
        descriptor.vertex = gpu.Vertex_State {
            module      = module,
            entry_point = "vs_buffered",
            buffers     = buffers,
        }
    } else {
        descriptor.vertex = gpu.Vertex_State {
            module      = module,
            entry_point = "vs_empty",
        }
    }
    return gpu.device_create_render_pipeline(device, descriptor)
}

/*
Cross-device buffer handles can share the same index and generation because
handle maps are not device-qualified, so the index, indirect, and vertex
validators must reject a handle whose device field does not match.
*/
@(test)
test_vk_render_pass_buffer_validators_reject_other_device :: proc(t: ^testing.T) {
    fixture, fixture_ok := vk_test_fixture()
    if !fixture_ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    second_descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    second_descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    second_device := gpu.adapter_create_device(fixture.adapter, second_descriptor)
    testing.expect(t, second_device != nil, "failed to create the second device")
    if second_device == nil {
        return
    }
    defer gpu.device_release(second_device)

    foreign_buffer := gpu.device_create_buffer(fixture.device, {
        size  = 512,
        usage = {.Index, .Indirect},
    })
    local := gpu.device_create_buffer(second_device, {
        size  = 512,
        usage = {.Index, .Indirect},
    })
    testing.expect(t, foreign_buffer != {} && local != {}, "failed to create alias buffers")
    if foreign_buffer == {} || local == {} {
        if foreign_buffer != {} {
            gpu.buffer_release(foreign_buffer)
        }
        if local != {} {
            gpu.buffer_release(local)
        }
        return
    }
    defer gpu.buffer_release(foreign_buffer)
    defer gpu.buffer_release(local)
    testing.expect_value(t, foreign_buffer.handle, local.handle)
    if foreign_buffer.handle != local.handle {
        return
    }

    device_impl := gpu.vk_device_get_impl(second_device)

    // The matching local buffer must pass both validators to prove the alias.
    gpu.device_push_error_scope(second_device, .Validation)
    _, index_ok := gpu.vk_index_binding_validate(
        second_device,
        device_impl,
        local,
        .Uint16,
        0,
        gpu.WHOLE_SIZE,
    )
    vk_rpr_expect_clean(t, second_device)
    testing.expect(t, index_ok, "the local index buffer should be accepted")

    gpu.device_push_error_scope(second_device, .Validation)
    indirect_ok := gpu.vk_indirect_binding_validate(
        second_device,
        device_impl,
        local,
        0,
        16,
    )
    vk_rpr_expect_clean(t, second_device)
    testing.expect(t, indirect_ok, "the local indirect buffer should be accepted")

    gpu.device_push_error_scope(second_device, .Validation)
    _, foreign_buffer_index_ok := gpu.vk_index_binding_validate(
        second_device,
        device_impl,
        foreign_buffer,
        .Uint16,
        0,
        gpu.WHOLE_SIZE,
    )
    vk_rpr_expect_validation(t, second_device, "another device")
    testing.expect(t, !foreign_buffer_index_ok, "a foreign index buffer must be rejected")

    gpu.device_push_error_scope(second_device, .Validation)
    foreign_buffer_indirect_ok := gpu.vk_indirect_binding_validate(
        second_device,
        device_impl,
        foreign_buffer,
        0,
        16,
    )
    vk_rpr_expect_validation(t, second_device, "another device")
    testing.expect(
        t,
        !foreign_buffer_indirect_ok,
        "a foreign indirect buffer must be rejected",
    )
}

/*
The public index-buffer setter must reject an undefined format instead of
letting a later converter panic on it.
*/
@(test)
test_vk_render_pass_undefined_index_format_rejected :: proc(t: ^testing.T) {
    fixture, fixture_ok := vk_test_fixture()
    if !fixture_ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    pass_fixture, pass_ok := vk_rpr_begin_pass(fixture.device)
    testing.expect(t, pass_ok, "failed to begin the render pass")
    if !pass_ok {
        return
    }
    defer vk_rpr_finish_pass(t, fixture.device, &pass_fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        size  = 64,
        usage = {.Index},
    })
    testing.expect(t, buffer != {}, "failed to create the index buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.render_pass_set_index_buffer(pass_fixture.pass, buffer, .Undefined, 0, gpu.WHOLE_SIZE)
    vk_rpr_expect_validation(t, fixture.device, "index format must be Uint16 or Uint32")
    testing.expect(
        t,
        !gpu.vk_render_pass_get_impl(pass_fixture.pass).has_index_buffer,
        "an undefined index format must not bind the index buffer",
    )
}

/*
Multi-draw calls have no pipeline bound should report a validation error
instead of tripping an assertion. The count variants need the
`Multi_Draw_Indirect_Count` feature enabled on the device.
*/
@(test)
test_vk_render_pass_multi_draw_requires_pipeline :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_rpr_make_device(
        []gpu.Feature_Name{.Multi_Draw_Indirect_Count},
    )
    if !ok {
        return
    }
    defer vk_rpr_destroy_device(instance, adapter, device)

    pass_fixture, pass_ok := vk_rpr_begin_pass(device)
    testing.expect(t, pass_ok, "failed to begin the render pass")
    if !pass_ok {
        return
    }
    defer vk_rpr_finish_pass(t, device, &pass_fixture)

    indirect := gpu.device_create_buffer(device, {
        size  = 256,
        usage = {.Indirect},
    })
    testing.expect(t, indirect != {}, "failed to create the indirect buffer")
    if indirect == {} {
        return
    }
    defer gpu.buffer_release(indirect)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_multi_draw_indirect(pass_fixture.pass, indirect, 0, 1)
    vk_rpr_expect_validation(t, device, "No render pipeline bound")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_multi_draw_indexed_indirect(pass_fixture.pass, indirect, 0, 1)
    vk_rpr_expect_validation(t, device, "No render pipeline bound")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_multi_draw_indirect_count(pass_fixture.pass, indirect, 0, indirect, 128, 1)
    vk_rpr_expect_validation(t, device, "No render pipeline bound")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_multi_draw_indexed_indirect_count(
        pass_fixture.pass,
        indirect,
        0,
        indirect,
        128,
        1,
    )
    vk_rpr_expect_validation(t, device, "No render pipeline bound")
}

/*
Multi-draw must run the same draw-state checks as a host draw: bind groups are
complete, declared vertex slots are bound, and indexed draws honor a bound
index buffer and strip format.
*/
@(test)
test_vk_render_pass_multi_draw_validates_draw_state :: proc(t: ^testing.T) {
    fixture, fixture_ok := vk_test_fixture()
    if !fixture_ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    pass_fixture, pass_ok := vk_rpr_begin_pass(fixture.device)
    testing.expect(t, pass_ok, "failed to begin the render pass")
    if !pass_ok {
        return
    }
    defer vk_rpr_finish_pass(t, fixture.device, &pass_fixture)

    indirect := gpu.device_create_buffer(fixture.device, {
        size  = 256,
        usage = {.Indirect},
    })
    vertex_buffer := gpu.device_create_buffer(fixture.device, {
        size  = 128,
        usage = {.Vertex},
    })
    index_buffer := gpu.device_create_buffer(fixture.device, {
        size  = 128,
        usage = {.Index},
    })
    testing.expect(
        t,
        indirect != {} && vertex_buffer != {} && index_buffer != {},
        "failed to create the multi-draw buffers",
    )
    if indirect == {} || vertex_buffer == {} || index_buffer == {} {
        if indirect != {} {
            gpu.buffer_release(indirect)
        }
        if vertex_buffer != {} {
            gpu.buffer_release(vertex_buffer)
        }
        if index_buffer != {} {
            gpu.buffer_release(index_buffer)
        }
        return
    }
    defer gpu.buffer_release(indirect)
    defer gpu.buffer_release(vertex_buffer)
    defer gpu.buffer_release(index_buffer)

    // A pipeline with a uniform needs group 0 bound before any draw.
    bound_pipeline := vk_rpr_create_pipeline(fixture.device, uniform_binding = true)
    testing.expect(t, bound_pipeline != {}, "failed to create uniform pipeline")
    if bound_pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(bound_pipeline)
    gpu.render_pass_set_pipeline(pass_fixture.pass, bound_pipeline)

    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.render_pass_multi_draw_indirect(pass_fixture.pass, indirect, 0, 1)
    vk_rpr_expect_validation(t, fixture.device, "requires a bind group")

    // A pipeline declaring a vertex slot needs that slot bound.
    vertex_pipeline := vk_rpr_create_pipeline(fixture.device, vertex_buffers = true)
    testing.expect(t, vertex_pipeline != {}, "failed to create vertex pipeline")
    if vertex_pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(vertex_pipeline)
    gpu.render_pass_set_pipeline(pass_fixture.pass, vertex_pipeline)

    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.render_pass_multi_draw_indirect(pass_fixture.pass, indirect, 0, 1)
    vk_rpr_expect_validation(t, fixture.device, "vertex buffer slot")

    // With the vertex slot bound, a direct indexed draw still needs an index
    // buffer. Indirect indexed draws only compare the format when a buffer is
    // bound.
    gpu.render_pass_set_vertex_buffer(pass_fixture.pass, 0, vertex_buffer)
    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.render_pass_draw_indexed(pass_fixture.pass, 3, 1, 0, 0, 0)
    vk_rpr_expect_validation(t, fixture.device, "drawIndexed requires an index buffer")

    // A strip pipeline also requires the bound index format to match.
    strip_pipeline := vk_rpr_create_pipeline(
        fixture.device,
        vertex_buffers     = true,
        topology           = .Triangle_Strip,
        strip_index_format = .Uint16,
    )
    testing.expect(t, strip_pipeline != {}, "failed to create strip pipeline")
    if strip_pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(strip_pipeline)
    gpu.render_pass_set_pipeline(pass_fixture.pass, strip_pipeline)
    gpu.render_pass_set_index_buffer(pass_fixture.pass, index_buffer, .Uint32, 0, gpu.WHOLE_SIZE)

    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.render_pass_multi_draw_indexed_indirect(pass_fixture.pass, indirect, 0, 1)
    vk_rpr_expect_validation(t, fixture.device, "index format does not match")

    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.render_pass_draw_indexed_indirect(pass_fixture.pass, indirect, 0)
    vk_rpr_expect_validation(t, fixture.device, "index format does not match")
}

/*
Immediate writes need a bound pipeline layout, 4-byte alignment, a range inside
the layout's immediate size, and a non-null payload for a non-zero size.
*/
@(test)
test_vk_render_pass_immediates_validation :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_rpr_make_device(
        []gpu.Feature_Name{.Immediates},
        use_adapter_limits = true,
    )
    if !ok {
        return
    }
    defer vk_rpr_destroy_device(instance, adapter, device)

    limits := gpu.device_get_limits(device)
    if limits.max_immediate_size < 8 {
        return
    }

    layout := gpu.device_create_pipeline_layout(device, {
        immediate_size = 8,
    })
    testing.expect(t, layout != {}, "failed to create the immediate pipeline layout")
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)

    pipeline := vk_rpr_create_pipeline(device, layout = layout)
    testing.expect(t, pipeline != {}, "failed to create the immediate pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    pass_fixture, pass_ok := vk_rpr_begin_pass(device)
    testing.expect(t, pass_ok, "failed to begin the render pass")
    if !pass_ok {
        return
    }
    defer vk_rpr_finish_pass(t, device, &pass_fixture)

    payload := [2]u32{1, 2}

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_set_immediates(
        pass_fixture.pass,
        0,
        rawptr(&payload[0]),
        4,
    )
    vk_rpr_expect_validation(t, device, "no render pipeline is set")

    gpu.render_pass_set_pipeline(pass_fixture.pass, pipeline)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_set_immediates(
        pass_fixture.pass,
        2,
        rawptr(&payload[0]),
        4,
    )
    vk_rpr_expect_validation(t, device, "4-byte aligned")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_set_immediates(
        pass_fixture.pass,
        8,
        rawptr(&payload[0]),
        4,
    )
    vk_rpr_expect_validation(t, device, "exceeds the pipeline layout size")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_set_immediates(pass_fixture.pass, 0, nil, 4)
    vk_rpr_expect_validation(t, device, "immediate data is null")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_set_immediates(
        pass_fixture.pass,
        0,
        rawptr(&payload[0]),
        8,
    )
    vk_rpr_expect_clean(t, device)
}

/*
Occlusion and pipeline-statistics queries share one active-query slot. Ending
the wrong kind or beginning a query inside another must report an error rather
than silently closing the wrong query, and a slot may only be used once per
pass.
*/
@(test)
test_vk_render_pass_query_state_validation :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_rpr_make_device(
        []gpu.Feature_Name{.Pipeline_Statistics_Query},
    )
    if !ok {
        return
    }
    defer vk_rpr_destroy_device(instance, adapter, device)

    stats := gpu.device_create_query_set(device, {
        type                = .Pipeline_Statistics,
        count               = 2,
        pipeline_statistics = []gpu.Pipeline_Statistics_Types{.Vertex_Shader_Invocations},
    })
    occlusion := gpu.device_create_query_set(device, {
        type  = .Occlusion,
        count = 2,
    })
    testing.expect(t, stats != {} && occlusion != {}, "failed to create query sets")
    if stats == {} || occlusion == {} {
        if stats != {} {
            gpu.query_set_release(stats)
        }
        if occlusion != {} {
            gpu.query_set_release(occlusion)
        }
        return
    }
    defer gpu.query_set_release(stats)
    defer gpu.query_set_release(occlusion)

    pass_fixture, pass_ok := vk_rpr_begin_pass(device, occlusion_query_set = occlusion)
    testing.expect(t, pass_ok, "failed to begin the render pass")
    if !pass_ok {
        return
    }
    defer vk_rpr_finish_pass(t, device, &pass_fixture, "pipeline statistics query was not ended")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_end_occlusion_query(pass_fixture.pass)
    vk_rpr_expect_validation(t, device, "no occlusion query is open")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_end_pipeline_statistics_query(pass_fixture.pass)
    vk_rpr_expect_validation(t, device, "no pipeline statistics query is open")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_begin_occlusion_query(pass_fixture.pass, 0)
    vk_rpr_expect_clean(t, device)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_begin_pipeline_statistics_query(pass_fixture.pass, stats, 0)
    vk_rpr_expect_validation(
        t,
        device,
        "cannot begin a pipeline statistics query inside another query",
    )

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_end_pipeline_statistics_query(pass_fixture.pass)
    vk_rpr_expect_validation(t, device, "no pipeline statistics query is open")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_end_occlusion_query(pass_fixture.pass)
    vk_rpr_expect_clean(t, device)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_begin_pipeline_statistics_query(pass_fixture.pass, stats, 0)
    vk_rpr_expect_clean(t, device)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_end_pipeline_statistics_query(pass_fixture.pass)
    vk_rpr_expect_clean(t, device)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_begin_pipeline_statistics_query(pass_fixture.pass, stats, 0)
    vk_rpr_expect_validation(t, device, "can only be used once per render pass")

    // Leave another query open so pass end reports the actual query kind.
    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_begin_pipeline_statistics_query(pass_fixture.pass, stats, 1)
    vk_rpr_expect_clean(t, device)
}

/*
A timestamp slot may be claimed once per pass, whether by the pass descriptor's
begin/end timestamps or by a dynamic timestamp write.
*/
@(test)
test_vk_render_pass_timestamp_slot_duplicates :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_rpr_make_device([]gpu.Feature_Name {
        .Timestamp_Query,
        .Timestamp_Query_Inside_Encoders,
        .Timestamp_Query_Inside_Passes,
    })
    if !ok {
        return
    }
    defer vk_rpr_destroy_device(instance, adapter, device)

    timestamps := gpu.device_create_query_set(device, {
        type  = .Timestamp,
        count = 3,
    })
    testing.expect(t, timestamps != {}, "failed to create the timestamp query set")
    if timestamps == {} {
        return
    }
    defer gpu.query_set_release(timestamps)

    writes := gpu.Render_Pass_Timestamp_Writes {
        query_set                     = timestamps,
        beginning_of_pass_write_index = 0,
        end_of_pass_write_index       = 1,
    }
    pass_fixture, pass_ok := vk_rpr_begin_pass(device, timestamp_writes = &writes)
    testing.expect(t, pass_ok, "failed to begin the timestamp render pass")
    if !pass_ok {
        return
    }
    defer vk_rpr_finish_pass(t, device, &pass_fixture)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_write_timestamp(pass_fixture.pass, timestamps, 0)
    vk_rpr_expect_validation(t, device, "can only be used once per render pass")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_write_timestamp(pass_fixture.pass, timestamps, 1)
    vk_rpr_expect_validation(t, device, "can only be used once per render pass")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_write_timestamp(pass_fixture.pass, timestamps, 2)
    vk_rpr_expect_clean(t, device)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_pass_write_timestamp(pass_fixture.pass, timestamps, 2)
    vk_rpr_expect_validation(t, device, "can only be used once per render pass")
}

/*
A bind group's dynamic offsets are copied into command-buffer storage so the
caller's slice may be changed or released right after `set_bind_group`.
*/
@(test)
test_vk_render_pass_dynamic_offsets_are_copied :: proc(t: ^testing.T) {
    fixture, fixture_ok := vk_test_fixture()
    if !fixture_ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    alignment := gpu.device_get_limits(fixture.device).min_uniform_buffer_offset_alignment
    dynamic_offset := u64(256)
    if alignment > 0 && dynamic_offset % u64(alignment) != 0 {
        dynamic_offset = u64(alignment)
    }
    buffer_size := dynamic_offset + 128

    buffer := gpu.device_create_buffer(fixture.device, {
        size  = buffer_size,
        usage = {.Uniform},
    })
    testing.expect(t, buffer != {}, "failed to create the uniform buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = []gpu.Bind_Group_Layout_Entry {
            {
                binding    = 0,
                visibility = {.Vertex},
                type       = gpu.Buffer_Binding_Layout {
                    type               = .Uniform,
                    has_dynamic_offset = true,
                },
            },
        },
    })
    testing.expect(t, layout != {}, "failed to create the dynamic bind group layout")
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding  = 0,
                resource = gpu.Buffer_Binding {
                    buffer = buffer,
                    offset = 0,
                    size   = 64,
                },
            },
        },
    })
    testing.expect(t, group != {}, "failed to create the dynamic bind group")
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    pass_fixture, pass_ok := vk_rpr_begin_pass(fixture.device)
    testing.expect(t, pass_ok, "failed to begin the render pass")
    if !pass_ok {
        return
    }
    defer vk_rpr_finish_pass(t, fixture.device, &pass_fixture)

    offsets := [1]u32{u32(dynamic_offset)}
    gpu.render_pass_set_bind_group(pass_fixture.pass, 0, group, offsets[:])

    // Mutating the caller-owned array must not change the stored binding.
    offsets[0] = 0
    impl := gpu.vk_render_pass_get_impl(pass_fixture.pass)
    stored := impl.bind_group_slots[0].dynamic_offsets
    testing.expect_value(t, len(stored), 1)
    if len(stored) == 1 {
        testing.expect_value(t, stored[0], u32(dynamic_offset))
        testing.expectf(
            t,
            raw_data(stored) != raw_data(offsets[:]),
            "the stored dynamic offsets must live in command-buffer storage",
        )
    }
}
