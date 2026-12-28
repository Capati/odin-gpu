package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Inter-stage IO compatibility rows: fragment inputs must be provided by a
// vertex output at the same location with the same type, interpolation,
// sampling and per-primitive mode.

IO_VALID_VERTEX_WGSL :: `
struct VS_Out {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> VS_Out {
    var out: VS_Out;
    out.position = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    out.color = vec4<f32>(1.0, 1.0, 1.0, 1.0);
    return out;
}
`

IO_VALID_FRAGMENT_WGSL :: `
@fragment
fn fs_main(@location(0) color: vec4<f32>) -> @location(0) vec4<f32> {
    return color;
}
`

IO_MISSING_FRAGMENT_WGSL :: `
@fragment
fn fs_main(@location(1) color: vec4<f32>) -> @location(0) vec4<f32> {
    return color;
}
`

IO_WRONG_TYPE_FRAGMENT_WGSL :: `
@fragment
fn fs_main(@location(0) color: vec3<f32>) -> @location(0) vec4<f32> {
    return vec4<f32>(color, 1.0);
}
`

IO_LINEAR_VERTEX_WGSL :: `
struct VS_Out {
    @builtin(position) position: vec4<f32>,
    @location(0) @interpolate(linear) value: f32,
};

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> VS_Out {
    var out: VS_Out;
    out.position = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    out.value = 1.0;
    return out;
}
`

IO_DEFAULT_INTERP_FRAGMENT_WGSL :: `
@fragment
fn fs_main(@location(0) value: f32) -> @location(0) vec4<f32> {
    return vec4<f32>(value, 0.0, 0.0, 1.0);
}
`

IO_FLAT_VERTEX_WGSL :: `
struct VS_Out {
    @builtin(position) position: vec4<f32>,
    @location(0) @interpolate(flat) value: u32,
};

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> VS_Out {
    var out: VS_Out;
    out.position = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    out.value = 1u;
    return out;
}
`

IO_FLAT_EITHER_FRAGMENT_WGSL :: `
@fragment
fn fs_main(@location(0) @interpolate(flat, either) value: u32) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(value), 0.0, 0.0, 1.0);
}
`

IO_TWO_OUTPUTS_VERTEX_WGSL :: `
struct VS_Out {
    @builtin(position) position: vec4<f32>,
    @location(0) first: vec4<f32>,
    @location(1) second: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> VS_Out {
    var out: VS_Out;
    out.position = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    out.first = vec4<f32>(1.0, 0.0, 0.0, 1.0);
    out.second = vec4<f32>(0.0, 1.0, 0.0, 1.0);
    return out;
}
`

IO_TWO_INPUTS_FRAGMENT_WGSL :: `
@fragment
fn fs_main(
    @location(0) first: vec4<f32>,
    @location(1) second: vec4<f32>,
) -> @location(0) vec4<f32> {
    return first + second;
}
`

@(private = "file")
cts_try_io_pipeline :: proc(
    t: ^testing.T,
    device: gpu.Device,
    vertex_src, fragment_src: string,
    vertex_entry := "vs_main",
    fragment_entry := "fs_main",
) -> (
    gpu.Render_Pipeline,
    bool,
) {
    before := cts_errors()
    vertex := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = vertex_src},
    })
    fragment := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = fragment_src},
    })
    module_errors := cts_errors() - before
    if vertex == {} || fragment == {} || module_errors != 0 {
        if vertex != {} {
            gpu.shader_module_release(vertex)
        }
        if fragment != {} {
            gpu.shader_module_release(fragment)
        }
        return {}, true
    }
    defer gpu.shader_module_release(vertex)
    defer gpu.shader_module_release(fragment)

    targets := cts_plain_target(.RGBA8_Unorm)
    fragment_state := gpu.Fragment_State {
        module      = fragment,
        entry_point = fragment_entry,
        targets     = targets[:],
    }
    return cts_try_render_pipeline(t, device, {
        vertex = {module = vertex, entry_point = vertex_entry},
        fragment = &fragment_state,
    })
}

@(test)
cts_render_pipeline_interstage_io :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    rows := [5]struct {
        vertex, fragment: string,
        vertex_entry:     string,
        fragment_entry:   string,
        should_fail:      bool,
        what:             string,
    } {
        {IO_VALID_VERTEX_WGSL, IO_VALID_FRAGMENT_WGSL, "vs_main", "fs_main", false,
         "matching vertex output and fragment input"},
        {IO_VALID_VERTEX_WGSL, IO_MISSING_FRAGMENT_WGSL, "vs_main", "fs_main", true,
         "fragment input without a vertex output"},
        {IO_VALID_VERTEX_WGSL, IO_WRONG_TYPE_FRAGMENT_WGSL, "vs_main", "fs_main", true,
         "fragment input type mismatch"},
        {IO_LINEAR_VERTEX_WGSL, IO_DEFAULT_INTERP_FRAGMENT_WGSL, "vs_main", "fs_main", true,
         "fragment input interpolation mismatch"},
        {IO_FLAT_VERTEX_WGSL, IO_FLAT_EITHER_FRAGMENT_WGSL, "vs_main", "fs_main", true,
         "fragment input sampling mismatch"},
    }
    for row in rows {
        pipeline, failed := cts_try_io_pipeline(
            t,
            f.device,
            row.vertex,
            row.fragment,
            row.vertex_entry,
            row.fragment_entry,
        )
        cts_expect_outcome(t, failed ? 1 : 0, row.should_fail, row.what)
        if pipeline != {} {
            gpu.render_pipeline_release(pipeline)
        }
    }

    pipeline, failed := cts_try_io_pipeline(
        t,
        f.device,
        IO_VALID_VERTEX_WGSL,
        IO_VALID_FRAGMENT_WGSL,
        "missing_vertex",
        "fs_main",
    )
    cts_expect_outcome(t, failed ? 1 : 0, true, "missing vertex entry point")
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
}

@(test)
cts_render_pipeline_interstage_limit :: proc(t: ^testing.T) {
    limits := cts_base_limits()
    limits.max_inter_stage_shader_variables = 1
    f := cts_make_fixture({required_limits = limits})
    defer cts_destroy_fixture(f)

    pipeline, failed := cts_try_io_pipeline(
        t,
        f.device,
        IO_VALID_VERTEX_WGSL,
        IO_VALID_FRAGMENT_WGSL,
    )
    cts_expect_outcome(t, failed ? 1 : 0, false, "inter-stage variable within the limit")
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }

    pipeline, failed = cts_try_io_pipeline(
        t,
        f.device,
        IO_TWO_OUTPUTS_VERTEX_WGSL,
        IO_TWO_INPUTS_FRAGMENT_WGSL,
    )
    cts_expect_outcome(t, failed ? 1 : 0, true, "inter-stage variable count over the limit")
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
}
