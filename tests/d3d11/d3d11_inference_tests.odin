#+build windows
package d3d11_tests

// Core
import "core:testing"

// Local packages
import gpu "../../gpu"

@(private = "file")
d3d11_inference_run_compute_u32 :: proc(
    t: ^testing.T,
    device: gpu.Device,
    pipeline: gpu.Compute_Pipeline,
) -> u32 {
    result: u32
    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    if layout == {} {
        testing.expect(t, false, "inferred compute layout missing")
        return 0
    }
    storage := gpu.device_create_buffer(device, {
        usage = {.Storage, .Copy_Src},
        size  = 16,
    })
    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    group := gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = storage,
                    offset = 0,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    if storage == {} || readback == {} || group == {} {
        if group != {} {gpu.bind_group_release(group)}
        if readback != {} {gpu.buffer_destroy(readback); gpu.buffer_release(readback)}
        if storage != {} {gpu.buffer_destroy(storage); gpu.buffer_release(storage)}
        return 0
    }
    defer gpu.bind_group_release(group)
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)
    defer gpu.buffer_destroy(storage)
    defer gpu.buffer_release(storage)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage, 0, readback, 0, 16)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, ptr != nil, "compute readback map failed")
    if ptr != nil {
        result = (^[4]u32)(ptr)[0]
        gpu.buffer_unmap(readback)
    }
    return result
}

@(test)
test_d3d11_compute_pipeline_inferred_layout :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    source := `
@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;
@compute @workgroup_size(1)
fn main() {
    out[0] = 42u;
}
`
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, pipeline != {}, "inferred compute pipeline creation failed")
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    result := d3d11_inference_run_compute_u32(t, fixture.device, pipeline)
    testing.expect_value(t, result, u32(42))
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_render_pipeline_inferred_layout :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    source := `
struct Color { value: vec4<f32> };
@group(0) @binding(0) var<uniform> color: Color;

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> @builtin(position) vec4<f32> {
    let positions = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    return vec4<f32>(positions[index], 0.0, 1.0);
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return color.value;
}
`
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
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
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        vertex = {
            module      = module,
            entry_point = "vs_main",
        },
        fragment = &fragment,
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .None,
        },
        multisample = {count = 1, mask = max(u32)},
    })
    testing.expect(t, pipeline != {}, "inferred render pipeline creation failed")
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    layout := gpu.render_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "inferred render layout missing")
    if layout == {} {
        return
    }

    color_data := [1][4]f32{{1, 0, 0, 1}}
    color_buffer := gpu.device_create_buffer_with_data(fixture.device, {
        usage = {.Uniform, .Copy_Dst},
    }, color_data[:])
    testing.expect(t, color_buffer != {})
    if color_buffer == {} {
        return
    }
    defer gpu.buffer_destroy(color_buffer)
    defer gpu.buffer_release(color_buffer)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = color_buffer,
                    offset = 0,
                    size   = 16,
                },
            },
        },
    })
    testing.expect(t, group != {})
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    texture := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    if texture == {} {
        return
    }
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    testing.expect(t, view != {})
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 1, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_bind_group(pass, 0, group)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    pixel := d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect_value(t, pixel, [4]u8{255, 0, 0, 255})
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(private = "file")
d3d11_inference_required_override_case :: proc(
    t: ^testing.T,
    fixture: D3D11_Test_Fixture,
    source: string,
    key: string,
    value: f64,
    expected: u32,
    what: string,
) {
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    testing.expectf(t, module != {}, "%s module creation failed", what)
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module      = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = key, value = value}},
        },
    })
    testing.expectf(t, pipeline != {}, "%s pipeline creation failed", what)
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    result := d3d11_inference_run_compute_u32(t, fixture.device, pipeline)
    testing.expectf(t, result == expected, "%s result %d, want %d", what, result, expected)
    testing.expect_value(t, g_d3d11_test_errors, 0)
}

@(test)
test_d3d11_required_override_placeholder_array_size :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    source := `
override count: u32;
var<workgroup> values: array<u32, count>;
@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;
@compute @workgroup_size(1)
fn main() {
    values[0] = 7u;
    out[0] = values[0] + count;
}
`
    d3d11_inference_required_override_case(
        t,
        fixture,
        source,
        "count",
        4.0,
        11,
        "workgroup array-size override",
    )
}

@(test)
test_d3d11_required_override_placeholder_divisor :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    source := `
override divisor: u32;
@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;
@compute @workgroup_size(1)
fn main() {
    out[0] = 100u / divisor;
}
`
    d3d11_inference_required_override_case(
        t,
        fixture,
        source,
        "divisor",
        4.0,
        25,
        "divisor override",
    )
}
