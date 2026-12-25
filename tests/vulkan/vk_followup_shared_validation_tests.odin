#+build !js
package vulkan_tests

// Core
import "core:strings"
import "core:testing"

// Local
import gpu "../../gpu"

// Focused tests for the shared render-pass and render-pipeline validation rules.

@(private = "file")
vk_followup_primitive_wgsl :: `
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
vk_followup_vertex_wgsl :: `
struct Vertex_Input {
    @location(0) position: vec4<f32>,
}

@vertex
fn vs(input: Vertex_Input) -> @builtin(position) vec4<f32> {
    return input.position;
}

@fragment
fn fs() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`

@(private = "file")
vk_followup_make_fixture :: proc(
    required_features: []gpu.Feature_Name,
) -> (
    fixture: VK_Test_Fixture,
    ok: bool,
) {
    fixture.instance = gpu.create_instance(context.allocator, {
        backends = {.Vulkan},
    })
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
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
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
vk_followup_create_module :: proc(device: gpu.Device, code: string) -> gpu.Shader_Module {
    return gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL {
            code = code,
        },
    })
}

@(private = "file")
vk_followup_create_pipeline :: proc(
    device: gpu.Device,
    module: gpu.Shader_Module,
    primitive: gpu.Primitive_State,
    buffers: []gpu.Vertex_Buffer_Layout = nil,
) -> gpu.Render_Pipeline {
    targets := [1]gpu.Color_Target_State {
        {
            format     = .RGBA8_Unorm,
            write_mask = gpu.COLOR_WRITES_ALL,
        },
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs",
        targets     = targets[:],
    }
    return gpu.device_create_render_pipeline(device, {
        vertex = {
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
vk_followup_expect_validation :: proc(
    t: ^testing.T,
    device: gpu.Device,
    pipeline: gpu.Render_Pipeline,
    needle: string,
    what: string,
) {
    popped := vk_test_pop_error_scope(device)
    testing.expect(t, pipeline == {}, what)
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    if popped.type == .Validation {
        message := vk_test_pop_error_message(&popped)
        testing.expectf(
            t,
            strings.contains(message, needle),
            "expected validation error containing %s, got: %s",
            needle,
            message,
        )
    }
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
}

@(private = "file")
vk_followup_check_featured_polygon_mode :: proc(
    t: ^testing.T,
    adapter: gpu.Adapter,
    mode: gpu.Polygon_Mode,
    feature: gpu.Feature_Name,
) {
    if !gpu.adapter_has_feature(adapter, feature) {
        return
    }
    fixture, ok := vk_followup_make_fixture([]gpu.Feature_Name{feature})
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_followup_create_module(fixture.device, vk_followup_primitive_wgsl)
    testing.expect(t, module != {}, "failed to create the featured shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := vk_followup_create_pipeline(fixture.device, module, {
        topology     = .Triangle_List,
        cull_mode    = .None,
        polygon_mode = mode,
    })
    testing.expect(t, pipeline != {}, "enabled polygon mode feature should be accepted")
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
}

@(private = "file")
vk_followup_check_conservative_non_fill :: proc(
    t: ^testing.T,
    adapter: gpu.Adapter,
    mode: gpu.Polygon_Mode,
    feature: gpu.Feature_Name,
) {
    if !gpu.adapter_has_feature(adapter, .Conservative_Rasterization) ||
       !gpu.adapter_has_feature(adapter, feature) {
        return
    }
    fixture, ok := vk_followup_make_fixture(
        []gpu.Feature_Name{.Conservative_Rasterization, feature},
    )
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_followup_create_module(fixture.device, vk_followup_primitive_wgsl)
    testing.expect(t, module != {}, "failed to create the conservative shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    gpu.device_push_error_scope(fixture.device, .Validation)
    rejected := vk_followup_create_pipeline(fixture.device, module, {
        topology     = .Triangle_List,
        cull_mode    = .None,
        polygon_mode = mode,
        conservative = true,
    })
    vk_followup_expect_validation(
        t,
        fixture.device,
        rejected,
        "conservative rasterization requires fill polygon mode",
        "conservative rasterization with a non-fill polygon mode must be rejected",
    )

    accepted := vk_followup_create_pipeline(fixture.device, module, {
        topology     = .Triangle_List,
        cull_mode    = .None,
        polygon_mode = .Fill,
        conservative = true,
    })
    testing.expect(t, accepted != {}, "conservative fill mode should be accepted")
    if accepted != {} {
        gpu.render_pipeline_release(accepted)
    }
}

@(test)
test_vk_followup_shared_polygon_mode_features :: proc(t: ^testing.T) {
    // A device only exposes features requested at creation.
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_followup_create_module(fixture.device, vk_followup_primitive_wgsl)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    tests := [2]struct {
        mode:    gpu.Polygon_Mode,
        feature: gpu.Feature_Name,
        needle:  string,
    } {
        {
            mode    = .Line,
            feature = .Polygon_Mode_Line,
            needle  = "Polygon_Mode_Line",
        },
        {
            mode    = .Point,
            feature = .Polygon_Mode_Point,
            needle  = "Polygon_Mode_Point",
        },
    }
    for row in tests {
        gpu.device_push_error_scope(fixture.device, .Validation)
        pipeline := vk_followup_create_pipeline(fixture.device, module, {
            topology     = .Triangle_List,
            cull_mode    = .None,
            polygon_mode = row.mode,
        })
        vk_followup_expect_validation(
            t,
            fixture.device,
            pipeline,
            row.needle,
            "polygon mode without its feature must be rejected",
        )
        vk_followup_check_featured_polygon_mode(
            t,
            fixture.adapter,
            row.mode,
            row.feature,
        )
    }
}

@(test)
test_vk_followup_shared_conservative_rasterization_rules :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_followup_create_module(fixture.device, vk_followup_primitive_wgsl)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    // Without the feature, conservative fill mode is rejected as well.
    gpu.device_push_error_scope(fixture.device, .Validation)
    pipeline := vk_followup_create_pipeline(fixture.device, module, {
        topology     = .Triangle_List,
        cull_mode    = .None,
        polygon_mode = .Fill,
        conservative = true,
    })
    vk_followup_expect_validation(
        t,
        fixture.device,
        pipeline,
        "Conservative_Rasterization",
        "conservative rasterization without its feature must be rejected",
    )

    // With the feature enabled, any non-fill mode must be rejected.
    for mode in ([2]gpu.Polygon_Mode{.Line, .Point}) {
        feature :=
            mode == .Line ? gpu.Feature_Name.Polygon_Mode_Line : .Polygon_Mode_Point
        vk_followup_check_conservative_non_fill(t, fixture.adapter, mode, feature)
    }
}

@(test)
test_vk_followup_shared_vertex_attribute_offset_bounds :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_followup_create_module(fixture.device, vk_followup_vertex_wgsl)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    // Zero-stride buffers may use a non-zero offset inside the u32 range.
    valid_attributes := [1]gpu.Vertex_Attribute {
        {
            format          = .Float32x4,
            offset          = 16,
            shader_location = 0,
        },
    }
    valid_buffers := [1]gpu.Vertex_Buffer_Layout {
        {
            array_stride = 0,
            attributes   = valid_attributes[:],
        },
    }
    gpu.device_push_error_scope(fixture.device, .Validation)
    valid_pipeline := vk_followup_create_pipeline(
        fixture.device,
        module,
        {
            topology  = .Triangle_List,
            cull_mode = .None,
        },
        valid_buffers[:],
    )
    popped := vk_test_pop_error_scope(fixture.device)
    testing.expect(t, valid_pipeline != {}, "zero-stride offset inside u32 should be accepted")
    testing.expect_value(t, popped.type, gpu.Error_Type.No_Error)
    if valid_pipeline != {} {
        gpu.render_pipeline_release(valid_pipeline)
    }

    // A zero-stride buffer can carry an offset past the backends' u32 cast.
    invalid_attributes := [1]gpu.Vertex_Attribute {
        {
            format          = .Float32,
            offset          = u64(max(u32)) + 1,
            shader_location = 0,
        },
    }
    invalid_buffers := [1]gpu.Vertex_Buffer_Layout {
        {
            array_stride = 0,
            attributes   = invalid_attributes[:],
        },
    }
    gpu.device_push_error_scope(fixture.device, .Validation)
    invalid_pipeline := vk_followup_create_pipeline(
        fixture.device,
        module,
        {
            topology  = .Triangle_List,
            cull_mode = .None,
        },
        invalid_buffers[:],
    )
    vk_followup_expect_validation(
        t,
        fixture.device,
        invalid_pipeline,
        "vertex attribute offset",
        "a vertex attribute offset past the u32 range must be rejected",
    )

    // Format alignment still applies to zero-stride buffers.
    misaligned_attributes := [1]gpu.Vertex_Attribute {
        {
            format          = .Float32,
            offset          = 2,
            shader_location = 0,
        },
    }
    misaligned_buffers := [1]gpu.Vertex_Buffer_Layout {
        {
            array_stride = 0,
            attributes   = misaligned_attributes[:],
        },
    }
    gpu.device_push_error_scope(fixture.device, .Validation)
    misaligned_pipeline := vk_followup_create_pipeline(
        fixture.device,
        module,
        {
            topology  = .Triangle_List,
            cull_mode = .None,
        },
        misaligned_buffers[:],
    )
    vk_followup_expect_validation(
        t,
        fixture.device,
        misaligned_pipeline,
        "format-aligned",
        "a misaligned zero-stride attribute offset must be rejected",
    )
}

@(private = "file")
vk_followup_expect_ds_uses :: proc(
    t: ^testing.T,
    device_impl: ^gpu._Device_Impl,
    supported: bool,
    depth_read_only, stencil_read_only: bool,
    has_depth, has_stencil: bool,
    expected: gpu.Texture_Uses,
) {
    device_impl.dl_features = supported ? {.Read_Only_Depth_Stencil} : {}
    ds := gpu.Render_Pass_Depth_Stencil_Attachment {
        depth_read_only   = depth_read_only,
        stencil_read_only = stencil_read_only,
    }
    uses := gpu._render_pass_depth_stencil_uses(device_impl, ds, has_depth, has_stencil)
    testing.expect_value(t, uses, expected)
    testing.expect(t, !gpu.texture_uses_is_invalid(uses))
}

@(test)
test_vk_followup_read_only_depth_stencil_uses :: proc(t: ^testing.T) {
    device_impl := new(gpu._Device_Impl)
    defer free(device_impl)

    // With the feature, each aspect tracks its own read-only flag.
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        true,
        true,
        true,
        true,
        true,
        {.Depth_Read, .Stencil_Read},
    )
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        true,
        true,
        false,
        true,
        true,
        {.Depth_Read, .Stencil_Write},
    )
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        true,
        false,
        true,
        true,
        true,
        {.Depth_Write, .Stencil_Read},
    )
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        true,
        false,
        false,
        true,
        true,
        {.Depth_Write, .Stencil_Write},
    )
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        true,
        true,
        true,
        true,
        false,
        {.Depth_Read},
    )
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        true,
        true,
        true,
        false,
        true,
        {.Stencil_Read},
    )

    // Without the feature, every depth/stencil attachment falls back to the
    // combined write uses so backends keep safe layouts and conflict rules.
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        false,
        true,
        true,
        true,
        true,
        {.Depth_Write, .Stencil_Write},
    )
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        false,
        true,
        false,
        true,
        true,
        {.Depth_Write, .Stencil_Write},
    )
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        false,
        false,
        true,
        true,
        true,
        {.Depth_Write, .Stencil_Write},
    )
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        false,
        true,
        true,
        true,
        false,
        {.Depth_Write, .Stencil_Write},
    )
    vk_followup_expect_ds_uses(
        t,
        device_impl,
        false,
        true,
        true,
        false,
        true,
        {.Depth_Write, .Stencil_Write},
    )
    vk_followup_expect_ds_uses(t, device_impl, false, true, true, false, false, {})
}
