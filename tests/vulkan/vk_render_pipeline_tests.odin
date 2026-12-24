#+build !js
package vulkan_tests

// Core
import "core:testing"

// Vendor
import vk "vendor:vulkan"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan render-pipeline creation, state translation and
lifetime handling: stale/released layouts, conservative rasterization and
polygon-mode validation, polygon-mode rendering, deferred release ordering and
vertex attribute offset bounds.
*/

@(private = "file")
VK_Render_Pipeline_Error_State :: struct {
    count: int,
}

@(private = "file")
vk_render_pipeline_error_callback :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    _ = device
    _ = type
    _ = message
    _ = userdata2
    state := cast(^VK_Render_Pipeline_Error_State)userdata1
    if state != nil {
        state.count += 1
    }
}

@(private = "file")
vk_render_pipeline_make_fixture :: proc(
    required_features: []gpu.Feature_Name,
    errors: ^VK_Render_Pipeline_Error_State = nil,
) -> (
    fixture: VK_Test_Fixture,
    ok: bool,
) {
    if errors != nil {
        errors^ = {}
    }
    fixture.instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if fixture.instance == nil {
        return
    }
    fixture.adapter = gpu.instance_create_adapter(fixture.instance, {})
    if fixture.adapter == {} {
        gpu.instance_release(fixture.instance)
        fixture.instance = nil
        return
    }
    if len(required_features) > 0 &&
       !gpu.adapter_has_features(fixture.adapter, required_features) {
        gpu.adapter_release(fixture.adapter)
        fixture.adapter = {}
        gpu.instance_release(fixture.instance)
        fixture.instance = nil
        return
    }

    descriptor := gpu.Device_Descriptor {
        required_features = required_features,
        required_limits   = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    if errors != nil {
        descriptor.uncaptured_error_callback_info = {
            callback  = vk_render_pipeline_error_callback,
            userdata1 = errors,
        }
    } else {
        descriptor.uncaptured_error_callback_info = {
            callback = vk_test_swallow_error,
        }
    }
    fixture.device = gpu.adapter_create_device(fixture.adapter, descriptor)
    if fixture.device == nil {
        gpu.adapter_release(fixture.adapter)
        fixture.adapter = {}
        gpu.instance_release(fixture.instance)
        fixture.instance = nil
        return
    }
    ok = true
    return
}

@(private = "file")
vk_render_pipeline_test_quad_wgsl :: `
@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
    var x = -1.0;
    var y = -1.0;
    if (i == 1u) {
        x = 3.0;
    }
    if (i == 2u) {
        y = 3.0;
    }
    return vec4<f32>(x, y, 0.0, 1.0);
}

@fragment
fn fs() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`

@(private = "file")
vk_render_pipeline_test_tiny_wgsl :: `
@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
    var x = -0.5;
    var y = 0.5;
    if (i == 1u) {
        x = -0.125;
        y = 0.5;
    }
    if (i == 2u) {
        x = -0.5;
        y = 0.125;
    }
    return vec4<f32>(x, y, 0.0, 1.0);
}

@fragment
fn fs() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`

@(private = "file")
vk_render_pipeline_create_pipeline :: proc(
    device: gpu.Device,
    module: gpu.Shader_Module,
    primitive: gpu.Primitive_State,
    layout: gpu.Pipeline_Layout = {},
    buffers: []gpu.Vertex_Buffer_Layout = nil,
) -> gpu.Render_Pipeline {
    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs",
        targets     = targets[:],
    }
    return gpu.device_create_render_pipeline(device, {
        layout      = layout,
        vertex      = {
            module      = module,
            entry_point = "vs",
            buffers     = buffers,
        },
        fragment    = &fragment,
        primitive   = primitive,
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
}

@(private = "file")
vk_render_pipeline_render_pixel :: proc(
    t: ^testing.T,
    instance: gpu.Instance,
    device: gpu.Device,
    pipeline: gpu.Render_Pipeline,
    pixel_x, pixel_y: u32,
) -> (
    color: [4]u8,
    ok: bool,
) {
    width := u32(4)
    height := u32(4)
    extent := gpu.Extent_3D {
        width                 = width,
        height                = height,
        depth_or_array_layers = 1,
    }
    texture := gpu.device_create_texture(device, {
        size   = extent,
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {}, "failed to create the render target")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture, {})
    testing.expect(t, view != {}, "failed to create the render target view")
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    bytes_per_row := u32(256)
    readback_size := uint(bytes_per_row * height)
    readback := gpu.device_create_buffer(device, {
        size  = u64(readback_size),
        usage = {.Map_Read, .Copy_Dst},
    })
    testing.expect(t, readback != {}, "failed to create the readback buffer")
    if readback == {} {
        return
    }
    defer gpu.buffer_release(readback)

    attachment := gpu.Render_Pass_Color_Attachment {
        view        = view,
        depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
        ops         = {
            load        = .Clear,
            store       = .Store,
            clear_value = gpu.COLOR_RED,
        },
    }
    encoder := gpu.device_create_command_encoder(device)
    testing.expect(t, encoder != {}, "failed to create the command encoder")
    if encoder == {} {
        return
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.command_encoder_copy_texture_to_buffer(encoder, {texture = texture}, {
        buffer = readback,
        layout = {
            offset         = 0,
            bytes_per_row  = bytes_per_row,
            rows_per_image = height,
        },
    }, extent)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    testing.expect(t, cmdbuf != {}, "failed to finish the command encoder")
    if cmdbuf == {} {
        return
    }
    defer gpu.command_buffer_release(cmdbuf)

    queue := gpu.device_get_queue(device)
    testing.expect(t, queue != {}, "failed to get the queue")
    if queue == {} {
        return
    }
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})

    future := gpu.buffer_map_async(readback, .Read, 0, readback_size, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "readback mapping failed")
    if status != .Success {
        return
    }
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, readback_size)
    testing.expect(t, ptr != nil, "readback mapping was empty")
    if ptr == nil {
        return
    }
    pixels := cast([^]u8)ptr
    offset := int(pixel_y) * int(bytes_per_row) + int(pixel_x) * 4
    color = {pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]}
    gpu.buffer_unmap(readback)
    ok = true
    return
}

@(private = "file")
vk_render_pipeline_destroy_order: [4]u8
@(private = "file")
vk_render_pipeline_destroy_count: int
@(private = "file")
vk_render_pipeline_original_destroy_pipeline: vk.ProcDestroyPipeline
@(private = "file")
vk_render_pipeline_original_destroy_pipeline_layout: vk.ProcDestroyPipelineLayout

@(private = "file")
vk_render_pipeline_track_destroy_pipeline :: proc "system" (
    device: vk.Device,
    pipeline: vk.Pipeline,
    allocator: ^vk.AllocationCallbacks,
) {
    if vk_render_pipeline_destroy_count < len(vk_render_pipeline_destroy_order) {
        vk_render_pipeline_destroy_order[vk_render_pipeline_destroy_count] = 1
        vk_render_pipeline_destroy_count += 1
    }
    vk_render_pipeline_original_destroy_pipeline(device, pipeline, allocator)
}

@(private = "file")
vk_render_pipeline_track_destroy_pipeline_layout :: proc "system" (
    device: vk.Device,
    pipeline_layout: vk.PipelineLayout,
    allocator: ^vk.AllocationCallbacks,
) {
    if vk_render_pipeline_destroy_count < len(vk_render_pipeline_destroy_order) {
        vk_render_pipeline_destroy_order[vk_render_pipeline_destroy_count] = 2
        vk_render_pipeline_destroy_count += 1
    }
    vk_render_pipeline_original_destroy_pipeline_layout(device, pipeline_layout, allocator)
}

@(test)
test_vk_render_pipeline_rejects_stale_and_released_layouts :: proc(t: ^testing.T) {
    errors: VK_Render_Pipeline_Error_State
    fixture, ok := vk_render_pipeline_make_fixture(nil, &errors)
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = vk_render_pipeline_test_quad_wgsl},
    })
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    primitive := gpu.Primitive_State {
        topology  = .Triangle_List,
        cull_mode = .None,
    }

    // A layout released on another device can share the same handle bits as a
    // live layout here; validation must reject it instead of panicking.
    second_descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {
            callback = vk_test_swallow_error,
        },
    }
    second_device := gpu.adapter_create_device(fixture.adapter, second_descriptor)
    testing.expect(t, second_device != nil, "failed to create the second device")
    if second_device != nil {
        defer gpu.device_release(second_device)

        own_layout := gpu.device_create_pipeline_layout(fixture.device, {})
        testing.expect(t, own_layout != {}, "failed to create the first layout")
        other_layout := gpu.device_create_pipeline_layout(second_device, {})
        testing.expect(t, other_layout != {}, "failed to create the second layout")
        if own_layout != {} && other_layout != {} {
            testing.expect_value(t, own_layout.handle, other_layout.handle)
            gpu.pipeline_layout_release(other_layout)

            before := errors.count
            rejected := vk_render_pipeline_create_pipeline(
                fixture.device,
                module,
                primitive,
                other_layout,
            )
            testing.expect(
                t,
                rejected == {},
                "a released cross-device layout must be rejected",
            )
            testing.expect(
                t,
                errors.count > before,
                "a stale layout rejection must report a validation error",
            )
            if rejected != {} {
                gpu.render_pipeline_release(rejected)
            }
        } else if other_layout != {} {
            gpu.pipeline_layout_release(other_layout)
        }
        if own_layout != {} {
            gpu.pipeline_layout_release(own_layout)
        }
    }

    // A layout whose public references are gone can stay live while another
    // pipeline borrows it, but it must not create new pipelines.
    explicit_layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, explicit_layout != {}, "failed to create the explicit layout")
    if explicit_layout == {} {
        return
    }
    pipeline_one := vk_render_pipeline_create_pipeline(
        fixture.device,
        module,
        primitive,
        explicit_layout,
    )
    testing.expect(t, pipeline_one != {}, "failed to create the borrowing pipeline")
    if pipeline_one == {} {
        gpu.pipeline_layout_release(explicit_layout)
        return
    }
    gpu.pipeline_layout_release(explicit_layout)

    before := errors.count
    pipeline_two := vk_render_pipeline_create_pipeline(
        fixture.device,
        module,
        primitive,
        explicit_layout,
    )
    testing.expect(t, pipeline_two == {}, "a released layout must be rejected for new pipelines")
    testing.expect(
        t,
        errors.count > before,
        "a released layout rejection must report a validation error",
    )
    if pipeline_two != {} {
        gpu.render_pipeline_release(pipeline_two)
    }
    gpu.render_pipeline_release(pipeline_one)
}

@(test)
test_vk_render_pipeline_release_is_safe_and_orders_layout :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = vk_render_pipeline_test_quad_wgsl},
    })
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, layout != {}, "failed to create the pipeline layout")
    if layout == {} {
        return
    }
    pipeline := vk_render_pipeline_create_pipeline(
        fixture.device,
        module,
        {topology = .Triangle_List, cull_mode = .None},
        layout,
    )
    testing.expect(t, pipeline != {}, "failed to create the render pipeline")
    if pipeline == {} {
        gpu.pipeline_layout_release(layout)
        return
    }
    // Release the public layout handle; the pipeline borrow keeps it alive.
    gpu.pipeline_layout_release(layout)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    original_destroy_pipeline := device_impl.fp.DestroyPipeline
    original_destroy_layout := device_impl.fp.DestroyPipelineLayout
    defer device_impl.fp.DestroyPipeline = original_destroy_pipeline
    defer device_impl.fp.DestroyPipelineLayout = original_destroy_layout
    vk_render_pipeline_original_destroy_pipeline = original_destroy_pipeline
    vk_render_pipeline_original_destroy_pipeline_layout = original_destroy_layout
    vk_render_pipeline_destroy_count = 0
    device_impl.fp.DestroyPipeline = vk_render_pipeline_track_destroy_pipeline
    device_impl.fp.DestroyPipelineLayout = vk_render_pipeline_track_destroy_pipeline_layout

    // No command buffer was ever acquired, so the deferred release queues drain
    // synchronously. The pipeline must be destroyed before its layout.
    gpu.render_pipeline_release(pipeline)
    testing.expect_value(t, vk_render_pipeline_destroy_count, 2)
    if vk_render_pipeline_destroy_count >= 2 {
        testing.expect_value(t, vk_render_pipeline_destroy_order[0], u8(1))
        testing.expect_value(t, vk_render_pipeline_destroy_order[1], u8(2))
    }

    // Null and already-released handles are no-ops.
    gpu.render_pipeline_release({})
    gpu.render_pipeline_release(pipeline)
    testing.expect_value(t, vk_render_pipeline_destroy_count, 2)
}

@(test)
test_vk_render_pipeline_polygon_mode_requires_feature :: proc(t: ^testing.T) {
    errors: VK_Render_Pipeline_Error_State
    fixture, ok := vk_render_pipeline_make_fixture(nil, &errors)
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = vk_render_pipeline_test_quad_wgsl},
    })
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    for mode in ([2]gpu.Polygon_Mode{.Line, .Point}) {
        before := errors.count
        pipeline := vk_render_pipeline_create_pipeline(fixture.device, module, {
            topology     = .Triangle_List,
            cull_mode    = .None,
            polygon_mode = mode,
        })
        testing.expectf(
            t,
            pipeline == {},
            "polygon mode %v without its feature must be rejected",
            mode,
        )
        testing.expect(
            t,
            errors.count > before,
            "missing polygon mode feature must report a validation error",
        )
        if pipeline != {} {
            gpu.render_pipeline_release(pipeline)
        }
    }
}

@(test)
test_vk_render_pipeline_line_polygon_mode_renders_lines :: proc(t: ^testing.T) {
    fixture, ok := vk_render_pipeline_make_fixture([]gpu.Feature_Name{.Polygon_Mode_Line})
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = vk_render_pipeline_test_quad_wgsl},
    })
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := vk_render_pipeline_create_pipeline(fixture.device, module, {
        topology     = .Triangle_List,
        cull_mode    = .None,
        polygon_mode = .Line,
    })
    testing.expect(t, pipeline != {}, "failed to create the line pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    color, rendered := vk_render_pipeline_render_pixel(
        t,
        fixture.instance,
        fixture.device,
        pipeline,
        1,
        1,
    )
    if rendered {
        // Pixel (1, 1) is inside the full-screen triangle but away from its
        // edges, so line mode must leave the clear color in place.
        testing.expect_value(t, color, [4]u8{255, 0, 0, 255})
    }
}

@(test)
test_vk_render_pipeline_point_polygon_mode_feature :: proc(t: ^testing.T) {
    fixture, ok := vk_render_pipeline_make_fixture([]gpu.Feature_Name{.Polygon_Mode_Point})
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = vk_render_pipeline_test_quad_wgsl},
    })
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := vk_render_pipeline_create_pipeline(fixture.device, module, {
        topology     = .Triangle_List,
        cull_mode    = .None,
        polygon_mode = .Point,
    })
    testing.expect(t, pipeline != {}, "failed to create the point pipeline")
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
}

@(test)
test_vk_render_pipeline_conservative_rasterization :: proc(t: ^testing.T) {
    fixture, ok := vk_render_pipeline_make_fixture(
        []gpu.Feature_Name{.Conservative_Rasterization},
    )
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = vk_render_pipeline_test_tiny_wgsl},
    })
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    standard := vk_render_pipeline_create_pipeline(fixture.device, module, {
        topology     = .Triangle_List,
        cull_mode    = .None,
        conservative = false,
    })
    conservative := vk_render_pipeline_create_pipeline(fixture.device, module, {
        topology     = .Triangle_List,
        cull_mode    = .None,
        conservative = true,
    })
    // Release is a no-op for empty handles, so register cleanup unconditionally.
    defer gpu.render_pipeline_release(standard)
    defer gpu.render_pipeline_release(conservative)

    testing.expect(
        t,
        standard != {} && conservative != {},
        "failed to create the standard or conservative pipeline",
    )
    if standard == {} || conservative == {} {
        return
    }

    standard_color, standard_ok := vk_render_pipeline_render_pixel(
        t,
        fixture.instance,
        fixture.device,
        standard,
        1,
        1,
    )
    conservative_color, conservative_ok := vk_render_pipeline_render_pixel(
        t,
        fixture.instance,
        fixture.device,
        conservative,
        1,
        1,
    )
    if standard_ok {
        // The tiny triangle overlaps pixel (1, 1) but does not cover its
        // center, so ordinary rasterization leaves the clear color there.
        testing.expect_value(t, standard_color, [4]u8{255, 0, 0, 255})
    }
    if conservative_ok {
        // Conservative overestimation fills every pixel the triangle touches.
        testing.expect_value(t, conservative_color, [4]u8{0, 255, 0, 255})
    }
}

@(test)
test_vk_render_pipeline_conservative_requires_fill_mode :: proc(t: ^testing.T) {
    errors: VK_Render_Pipeline_Error_State
    fixture, ok := vk_render_pipeline_make_fixture(
        []gpu.Feature_Name{.Conservative_Rasterization, .Polygon_Mode_Line},
        &errors,
    )
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = vk_render_pipeline_test_quad_wgsl},
    })
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    before := errors.count
    pipeline := vk_render_pipeline_create_pipeline(fixture.device, module, {
        topology     = .Triangle_List,
        cull_mode    = .None,
        polygon_mode = .Line,
        conservative = true,
    })
    testing.expect(
        t,
        pipeline == {},
        "conservative rasterization with line mode must be rejected",
    )
    testing.expect(
        t,
        errors.count > before,
        "conservative rasterization with a non-fill mode must report an error",
    )
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
}

@(test)
test_vk_render_pipeline_vertex_attribute_offset_bounds :: proc(t: ^testing.T) {
    errors: VK_Render_Pipeline_Error_State
    fixture, ok := vk_render_pipeline_make_fixture(nil, &errors)
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = vk_render_pipeline_test_quad_wgsl},
    })
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    attributes := [1]gpu.Vertex_Attribute {
        {
            format          = .Float32,
            offset          = u64(max(u32)) + 1,
            shader_location = 0,
        },
    }
    buffers := [1]gpu.Vertex_Buffer_Layout {
        {
            array_stride = 0,
            attributes   = attributes[:],
        },
    }
    before := errors.count
    pipeline := vk_render_pipeline_create_pipeline(
        fixture.device,
        module,
        {topology = .Triangle_List, cull_mode = .None},
        {},
        buffers[:],
    )
    testing.expect(
        t,
        pipeline == {},
        "a vertex attribute offset past the Vulkan u32 range must be rejected",
    )
    testing.expect(
        t,
        errors.count > before,
        "an oversized vertex attribute offset must report a validation error",
    )
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
}
