package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Pipeline-overridable constants: one WGSL module specialized into distinct
// compute pipelines per stage constant set. Runs on every native backend (the
// WebGL2/browser target has no compute stage, so the test is skipped on JS).

PIPELINE_CONSTANTS_WGSL :: `
override scale: u32 = 1u;
override offset: i32 = 0;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(4)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i < 4u) {
        out[i] = i * scale + u32(offset);
    }
}
`

@(private = "file")
pipeline_constants_run :: proc(
    t: ^testing.T,
    f: CTS_Fixture,
    pipeline: gpu.Compute_Pipeline,
    data: gpu.Buffer,
    readback: gpu.Buffer,
    group: gpu.Bind_Group,
) {
    encoder := gpu.device_create_command_encoder(f.device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, data, 0, readback, 0, 16)
    command_buffer := gpu.command_encoder_finish(encoder)
    queue := gpu.device_get_queue(f.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.queue_release(queue)
    gpu.command_buffer_release(command_buffer)
    gpu.command_encoder_release(encoder)
    _ = t
}

@(test)
cts_pipeline_constants_specialize_compute :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    before := cts_errors()
    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = PIPELINE_CONSTANTS_WGSL},
    })
    cts_expect_outcome(t, cts_errors() - before, false, "pipeline constants module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_bind_group_layout(f.device, {
        entries = {
            {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Storage},
            },
        },
    })
    if layout == {} {
        testing.expect(t, false, "failed to create bind group layout")
        return
    }
    defer gpu.bind_group_layout_release(layout)
    pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = {layout},
    })
    if pipeline_layout == {} {
        testing.expect(t, false, "failed to create pipeline layout")
        return
    }
    defer gpu.pipeline_layout_release(pipeline_layout)

    // Two specializations from the same module: full constants and a partial
    // override that keeps the shader's default offset.
    constants_a := []gpu.Constant_Entry {
        {key = "scale", value = 3.0},
        {key = "offset", value = 10.0},
    }
    constants_b := []gpu.Constant_Entry {
        {key = "scale", value = 5.0},
    }
    before = cts_errors()
    pipeline_a := gpu.device_create_compute_pipeline(f.device, {
        layout = pipeline_layout,
        module = module,
        entry_point = "main",
        compilation_options = {constants = constants_a},
    })
    pipeline_b := gpu.device_create_compute_pipeline(f.device, {
        layout = pipeline_layout,
        module = module,
        entry_point = "main",
        compilation_options = {constants = constants_b},
    })
    cts_expect_outcome(t, cts_errors() - before, false, "specialized compute pipelines")
    testing.expect(t, pipeline_a != {} && pipeline_b != {}, "specialized pipeline creation failed")
    if pipeline_a == {} || pipeline_b == {} {
        if pipeline_a != {} {
            gpu.compute_pipeline_release(pipeline_a)
        }
        if pipeline_b != {} {
            gpu.compute_pipeline_release(pipeline_b)
        }
        return
    }
    defer gpu.compute_pipeline_release(pipeline_a)
    defer gpu.compute_pipeline_release(pipeline_b)

    data := gpu.device_create_buffer(f.device, {
        size = 16,
        usage = {.Storage, .Copy_Src},
    })
    defer gpu.buffer_release(data)
    readback := gpu.device_create_buffer(f.device, {
        size = 16,
        usage = {.Copy_Dst, .Map_Read},
    })
    defer gpu.buffer_release(readback)
    group := gpu.device_create_bind_group(f.device, {
        layout = layout,
        entries = {
            {
                binding = 0,
                resource = gpu.Buffer_Binding{buffer = data, offset = 0, size = 16},
            },
        },
    })
    if group == {} {
        testing.expect(t, false, "failed to create bind group")
        return
    }
    defer gpu.bind_group_release(group)

    // First specialization: out[i] = i * 3 + 10.
    pipeline_constants_run(t, f, pipeline_a, data, readback, group)
    values := cts_compute_readback(t, f, readback, 16)
    defer delete(values)
    expected_a := [4]u32{10, 13, 16, 19}
    if len(values) == 4 {
        for want, i in expected_a {
            testing.expectf(t, values[i] == want, "pipeline A out[%d] = %d, want %d", i, values[i], want)
        }
    }

    // Second specialization: out[i] = i * 5 + 0 (offset default retained).
    pipeline_constants_run(t, f, pipeline_b, data, readback, group)
    values_b := cts_compute_readback(t, f, readback, 16)
    defer delete(values_b)
    expected_b := [4]u32{0, 5, 10, 15}
    if len(values_b) == 4 {
        for want, i in expected_b {
            testing.expectf(t, values_b[i] == want, "pipeline B out[%d] = %d, want %d", i, values_b[i], want)
        }
    }

    // A constant that matches no override must be rejected.
    before = cts_errors()
    bad := gpu.device_create_compute_pipeline(f.device, {
        layout = pipeline_layout,
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "not_an_override", value = 2.0}},
        },
    })
    cts_expect_outcome(t, cts_errors() - before, true, "unknown pipeline constant")
    testing.expect(t, bad == {}, "pipeline with an unknown constant was accepted")
    if bad != {} {
        gpu.compute_pipeline_release(bad)
    }
}

@(test)
cts_pipeline_constants_dependent_override :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    src := `
override base_value: u32 = 1u;
override derived_value: u32 = base_value * 2u + 1u;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(4)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i < 4u) {
        out[i] = derived_value + i;
    }
}
`
    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    if module == {} {
        testing.expect(t, false, "dependent override module failed")
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(f.device, {
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "base_value", value = 5.0}},
        },
    })
    if pipeline == {} {
        testing.expect(t, false, "dependent override pipeline failed")
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    if layout == {} {
        testing.expect(t, false, "dependent override layout missing")
        return
    }
    data := gpu.device_create_buffer(f.device, {
        size = 16,
        usage = {.Storage, .Copy_Src},
    })
    readback := gpu.device_create_buffer(f.device, {
        size = 16,
        usage = {.Copy_Dst, .Map_Read},
    })
    if data == {} || readback == {} {
        testing.expect(t, false, "dependent override buffers failed")
        return
    }
    defer gpu.buffer_release(data)
    defer gpu.buffer_release(readback)
    group := gpu.device_create_bind_group(f.device, {
        layout = layout,
        entries = {
            {
                binding = 0,
                resource = gpu.Buffer_Binding{buffer = data, offset = 0, size = 16},
            },
        },
    })
    if group == {} {
        testing.expect(t, false, "dependent override bind group failed")
        return
    }
    defer gpu.bind_group_release(group)

    pipeline_constants_run(t, f, pipeline, data, readback, group)
    values := cts_compute_readback(t, f, readback, 16)
    defer delete(values)
    expected := [4]u32{11, 12, 13, 14}
    if len(values) == 4 {
        for want, i in expected {
            testing.expectf(t, values[i] == want, "dependent out[%d] = %d, want %d", i, values[i], want)
        }
    }
}

@(test)
cts_pipeline_constants_validation_rules :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    src := `
override required_value: u32;
override unused_value: u32;
override defaulted: u32 = 1u;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(4)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i < 4u) {
        out[i] = required_value + defaulted + i;
    }
}
`
    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    if module == {} {
        testing.expect(t, false, "validation rules module failed")
        return
    }
    defer gpu.shader_module_release(module)

    // A statically used override with no default must be supplied.
    before := cts_errors()
    missing := gpu.device_create_compute_pipeline(f.device, {
        module = module,
        entry_point = "main",
    })
    cts_expect_outcome(t, cts_errors() - before, true, "missing required override")
    testing.expect(t, missing == {}, "pipeline missing a required override was accepted")

    // The unused no-default override does not need a value.
    before = cts_errors()
    ok := gpu.device_create_compute_pipeline(f.device, {
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "required_value", value = 2.0}},
        },
    })
    cts_expect_outcome(t, cts_errors() - before, false, "required override supplied")
    testing.expect(t, ok != {}, "pipeline with the required override failed")
    if ok != {} {
        gpu.compute_pipeline_release(ok)
    }

    // Duplicate keys are rejected, even when the last would otherwise win.
    before = cts_errors()
    duplicate := gpu.device_create_compute_pipeline(f.device, {
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{
                {key = "required_value", value = 2.0},
                {key = "required_value", value = 3.0},
            },
        },
    })
    cts_expect_outcome(t, cts_errors() - before, true, "duplicate pipeline constant")
    testing.expect(t, duplicate == {}, "pipeline with duplicate constant keys was accepted")
}
