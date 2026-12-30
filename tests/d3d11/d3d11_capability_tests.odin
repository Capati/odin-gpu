#+build windows
package d3d11_tests

import "core:testing"

import gpu "../../gpu"

d3d11_make_fullscreen_pipeline :: proc(
    device: gpu.Device,
    conservative: bool,
) -> gpu.Render_Pipeline {
    vs_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    if vs_module == {} {
        return {}
    }
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_FULLSCREEN_COLOR},
    })
    if ps_module == {} {
        return {}
    }
    defer gpu.shader_module_release(ps_module)
    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    return gpu.device_create_render_pipeline(device, {
        vertex = {
            module      = vs_module,
            entry_point = "vs_main",
        },
        fragment = &fragment,
        primitive = {
            topology     = .Triangle_List,
            front_face   = .CCW,
            cull_mode    = .None,
            polygon_mode = .Fill,
            conservative = conservative,
        },
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
}

@(test)
test_d3d11_item4_capability_probes :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    caps := gpu.d3d11_adapter_get_impl(fixture.adapter).caps
    testing.expect(
        t,
        caps.supports_constant_buffer_offsetting,
        "ConstantBufferOffsetting required",
    )
    testing.expect(t, caps.supports_device3, "ID3D11Device3 should be available")
    testing.expect(
        t,
        gpu.adapter_has_feature(fixture.adapter, .Pipeline_Statistics_Query),
        "pipeline statistics should be advertised",
    )
    testing.expect_value(
        t,
        gpu.adapter_has_feature(fixture.adapter, .Conservative_Rasterization),
        caps.supports_conservative_raster,
    )
    // Features are opt-in per device descriptor.
    testing.expect(t, !gpu.device_has_feature(fixture.device, .Pipeline_Statistics_Query))
    testing.expect(t, !gpu.device_has_feature(fixture.device, .Conservative_Rasterization))
}

@(test)
test_d3d11_device_format_support_query :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    features, format_ok := gpu.device_get_texture_format_features(
        fixture.device,
        .RGBA8_Unorm,
    )
    testing.expect(t, format_ok, "RGBA8_Unorm should require no optional feature")
    testing.expect(t, .Render_Attachment in features.allowed_usages)
    testing.expect(t, .Texture_Binding in features.allowed_usages)
    testing.expect(
        t,
        gpu.device_format_supports(
            fixture.device,
            .RGBA8_Unorm,
            {.Render_Attachment, .Texture_Binding},
        ),
    )
    testing.expect(
        t,
        !gpu.device_format_supports(
            fixture.device,
            .RGBA8_Unorm,
            {.Storage_Atomic},
        ),
    )
    // A format whose required device feature is disabled must report false.
    testing.expect(
        t,
        !gpu.device_format_supports(
            fixture.device,
            .R16_Unorm,
            {.Texture_Binding},
        ),
    )

    // HDR bloom picks its float targets through this query; D3D11 supports
    // RGBA16_Float render targets natively.
    float_features, float_ok := gpu.device_get_texture_format_features(
        fixture.device,
        .RGBA16_Float,
    )
    testing.expect(t, float_ok)
    testing.expect(t, .Render_Attachment in float_features.allowed_usages)
    testing.expect(
        t,
        gpu.device_format_supports(
            fixture.device,
            .RGBA16_Float,
            {.Render_Attachment, .Texture_Binding},
        ),
    )
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_conservative_rasterization_pipeline :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    // A device that did not request the feature must refuse the pipeline, even
    // if the adapter offers it.
    denied := d3d11_make_fullscreen_pipeline(fixture.device, true)
    testing.expect(t, denied == {}, "conservative pipeline without the feature should fail")
    if denied != {} {
        gpu.render_pipeline_release(denied)
    }
    testing.expect_value(t, g_d3d11_test_errors, 1)

    if !gpu.adapter_has_feature(fixture.adapter, .Conservative_Rasterization) {
        return
    }
    featured, featured_ok := d3d11_feature_fixture([]gpu.Feature_Name{.Conservative_Rasterization})
    if !featured_ok {
        return
    }
    defer d3d11_test_fixture_destroy(featured)
    testing.expect(t, gpu.device_has_feature(featured.device, .Conservative_Rasterization))

    pipeline := d3d11_make_fullscreen_pipeline(featured.device, true)
    testing.expect(t, pipeline != {}, "conservative pipeline should be created")
    if pipeline != {} {
        defer gpu.render_pipeline_release(pipeline)
        // Exercise replay of the conservative rasterizer state.
        texture := gpu.device_create_texture(featured.device, {
            size   = {16, 16, 1},
            format = .RGBA8_Unorm,
            usage  = {.Render_Attachment},
        })
        testing.expect(t, texture != {})
        defer gpu.texture_destroy(texture)
        defer gpu.texture_release(texture)
        view := gpu.texture_create_view(texture)
        testing.expect(t, view != {})
        defer gpu.texture_view_release(view)

        encoder := gpu.device_create_command_encoder(featured.device)
        attachments := [1]gpu.Render_Pass_Color_Attachment {
            {view = view, ops = {load = .Clear, store = .Store}},
        }
        pass := gpu.command_encoder_begin_render_pass(encoder, {
            color_attachments = attachments[:],
        })
        gpu.render_pass_set_pipeline(pass, pipeline)
        gpu.render_pass_draw(pass, 3, 1, 0, 0)
        gpu.render_pass_end(pass)
        gpu.render_pass_release(pass)
        cb := gpu.command_encoder_finish(encoder)
        testing.expect(t, cb != {})
        gpu.command_encoder_release(encoder)
        queue := gpu.device_get_queue(featured.device)
        defer gpu.queue_release(queue)
        gpu.queue_submit(queue, {cb})
        gpu.command_buffer_release(cb)
        gpu.device_poll(featured.device, true, nil)
    }
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_pipeline_statistics_queries :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    if !gpu.adapter_has_feature(fixture.adapter, .Pipeline_Statistics_Query) {
        return
    }
    featured, featured_ok := d3d11_feature_fixture([]gpu.Feature_Name{.Pipeline_Statistics_Query})
    if !featured_ok {
        return
    }
    defer d3d11_test_fixture_destroy(featured)

    queue := gpu.device_get_queue(featured.device)
    defer gpu.queue_release(queue)

    // Render pass statistics: VS, PS, CS slots; CS must stay zero.
    stats := []gpu.Pipeline_Statistics_Types {
        .Vertex_Shader_Invocations,
        .Fragment_Shader_Invocations,
        .Compute_Shader_Invocations,
    }
    queries := gpu.device_create_query_set(featured.device, {
        type                = .Pipeline_Statistics,
        count               = 1,
        pipeline_statistics = stats,
    })
    testing.expect(t, queries != {})
    defer gpu.query_set_release(queries)
    resolve := gpu.device_create_buffer(featured.device, {
        usage = {.Query_Resolve, .Copy_Src},
        size  = 256,
    })
    testing.expect(t, resolve != {})
    defer gpu.buffer_destroy(resolve)
    defer gpu.buffer_release(resolve)
    readback := gpu.device_create_buffer(featured.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 256,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    pipeline := d3d11_make_fullscreen_pipeline(featured.device, false)
    testing.expect(t, pipeline != {})
    defer gpu.render_pipeline_release(pipeline)
    texture := gpu.device_create_texture(featured.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(featured.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_begin_pipeline_statistics_query(pass, queries, 0)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end_pipeline_statistics_query(pass)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    gpu.command_encoder_resolve_query_set(encoder, queries, 0, 1, resolve, 0)
    cb := gpu.command_encoder_finish(encoder)
    testing.expect(t, cb != {})
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    gpu.device_poll(featured.device, true, nil)

    encoder = gpu.device_create_command_encoder(featured.device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, resolve, 0, readback, 0, 24)
    cb = gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 24)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := (^[3]u64)(ptr)
        testing.expect(t, values[0] > 0, "vertex shader invocations should be nonzero")
        testing.expect(t, values[1] > 0, "fragment shader invocations should be nonzero")
        testing.expect_value(t, values[2], u64(0))
        gpu.buffer_unmap(readback)
    }

    // Compute pass statistics: VS stays zero, CS is nonzero.
    compute_stats := []gpu.Pipeline_Statistics_Types {
        .Vertex_Shader_Invocations,
        .Compute_Shader_Invocations,
    }
    compute_queries := gpu.device_create_query_set(featured.device, {
        type                = .Pipeline_Statistics,
        count               = 1,
        pipeline_statistics = compute_stats,
    })
    testing.expect(t, compute_queries != {})
    defer gpu.query_set_release(compute_queries)

    bgl := gpu.device_create_bind_group_layout(featured.device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Storage},
            },
        },
    })
    testing.expect(t, bgl != {})
    defer gpu.bind_group_layout_release(bgl)
    layout := gpu.device_create_pipeline_layout(featured.device, {
        bind_group_layouts = {bgl},
    })
    testing.expect(t, layout != {})
    defer gpu.pipeline_layout_release(layout)
    module := gpu.device_create_shader_module(featured.device, {
        source = gpu.Shader_Source_WGSL{code = TEST_WGSL_COMPUTE_42},
    })
    testing.expect(t, module != {})
    defer gpu.shader_module_release(module)
    compute_pipeline := gpu.device_create_compute_pipeline(featured.device, {
        layout      = layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, compute_pipeline != {})
    defer gpu.compute_pipeline_release(compute_pipeline)
    storage := gpu.device_create_buffer(featured.device, {
        usage = {.Storage},
        size  = 16,
    })
    testing.expect(t, storage != {})
    defer gpu.buffer_destroy(storage)
    defer gpu.buffer_release(storage)
    group := gpu.device_create_bind_group(featured.device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry {
                binding = 0,
                resource = gpu.Buffer_Binding{buffer = storage, size = gpu.WHOLE_SIZE},
            },
        },
    })
    testing.expect(t, group != {})
    defer gpu.bind_group_release(group)

    encoder = gpu.device_create_command_encoder(featured.device)
    compute_pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(compute_pass, compute_pipeline)
    gpu.compute_pass_set_bind_group(compute_pass, 0, group)
    gpu.compute_pass_begin_pipeline_statistics_query(compute_pass, compute_queries, 0)
    gpu.compute_pass_dispatch_workgroups(compute_pass, 2, 1, 1)
    gpu.compute_pass_end_pipeline_statistics_query(compute_pass)
    gpu.compute_pass_end(compute_pass)
    gpu.compute_pass_release(compute_pass)
    gpu.command_encoder_resolve_query_set(encoder, compute_queries, 0, 1, resolve, 0)
    cb = gpu.command_encoder_finish(encoder)
    testing.expect(t, cb != {})
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)
    gpu.device_poll(featured.device, true, nil)

    encoder = gpu.device_create_command_encoder(featured.device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, resolve, 0, readback, 0, 16)
    cb = gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    gpu.queue_submit(queue, {cb})
    gpu.command_buffer_release(cb)

    ptr = gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := (^[2]u64)(ptr)
        testing.expect_value(t, values[0], u64(0))
        testing.expect(t, values[1] > 0, "compute shader invocations should be nonzero")
        gpu.buffer_unmap(readback)
    }
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_pipeline_statistics_resolve_size :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    if !gpu.adapter_has_feature(fixture.adapter, .Pipeline_Statistics_Query) {
        return
    }
    featured, featured_ok := d3d11_feature_fixture([]gpu.Feature_Name{.Pipeline_Statistics_Query})
    if !featured_ok {
        return
    }
    defer d3d11_test_fixture_destroy(featured)

    queries := gpu.device_create_query_set(featured.device, {
        type                = .Pipeline_Statistics,
        count               = 2,
        pipeline_statistics = []gpu.Pipeline_Statistics_Types {
            .Vertex_Shader_Invocations,
            .Fragment_Shader_Invocations,
        },
    })
    testing.expect(t, queries != {})
    defer gpu.query_set_release(queries)
    // Two queries with two results each need 32 bytes; 16 must be rejected.
    small := gpu.device_create_buffer(featured.device, {
        usage = {.Query_Resolve},
        size  = 16,
    })
    testing.expect(t, small != {})
    defer gpu.buffer_release(small)
    big := gpu.device_create_buffer(featured.device, {
        usage = {.Query_Resolve},
        size  = 32,
    })
    testing.expect(t, big != {})
    defer gpu.buffer_release(big)

    before := g_d3d11_test_errors
    encoder := gpu.device_create_command_encoder(featured.device)
    gpu.command_encoder_resolve_query_set(encoder, queries, 0, 2, small, 0)
    cb := gpu.command_encoder_finish(encoder)
    if cb != {} {
        gpu.command_buffer_release(cb)
    }
    gpu.command_encoder_release(encoder)
    testing.expect(t, g_d3d11_test_errors > before, "too-small resolve destination should fail")

    before = g_d3d11_test_errors
    encoder = gpu.device_create_command_encoder(featured.device)
    gpu.command_encoder_resolve_query_set(encoder, queries, 0, 2, big, 0)
    cb = gpu.command_encoder_finish(encoder)
    if cb != {} {
        gpu.command_buffer_release(cb)
    }
    gpu.command_encoder_release(encoder)
    testing.expect_value(t, g_d3d11_test_errors, before)
}
