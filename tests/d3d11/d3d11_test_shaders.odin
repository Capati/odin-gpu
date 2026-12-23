#+build windows
package d3d11_tests

// Shared WGSL shader sources for the Direct3D 11 backend tests.

TEST_WGSL_FULLSCREEN_COLOR :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
    @location(0) color: vec4<f32>,
};
@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VSOut {
    var corners = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    var out: VSOut;
    out.pos = vec4<f32>(corners[vid], 0.0, 1.0);
    out.color = vec4<f32>(0.25, 0.5, 0.75, 1.0);
    return out;
}
@fragment
fn fs_main(input: VSOut) -> @location(0) vec4<f32> {
    return input.color;
}
`

TEST_WGSL_COMPUTE_42 :: `
@group(0) @binding(0) var<storage, read_write> data: array<u32>;

@compute @workgroup_size(1, 1, 1)
fn cs_main() {
    data[0] = 42u;
}
`

TEST_WGSL_COMPUTE_42_BINDING_3 :: `
@group(0) @binding(3) var<storage, read_write> data: array<u32>;

@compute @workgroup_size(1, 1, 1)
fn cs_main() {
    data[0] = 42u;
}
`

TEST_WGSL_BUILTIN_OFFSETS :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
    @location(0) color: vec4<f32>,
};
@vertex
fn vs_main(
    @builtin(vertex_index) vid: u32,
    @builtin(instance_index) iid: u32,
) -> VSOut {
    var corners = array<vec2<f32>, 4>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
        vec2<f32>(0.0, 0.0),
    );
    var idx = vid - 1u;
    if (idx > 4u) {
        idx = 3u;
    }
    var out: VSOut;
    out.pos = vec4<f32>(corners[idx], 0.0, 1.0);
    let green = select(0.0, 1.0, iid == 5u);
    out.color = vec4<f32>(0.0, green, 0.0, 1.0);
    return out;
}
`

TEST_WGSL_STRIP_RESTART :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
    @location(0) color: vec4<f32>,
};
@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VSOut {
    var positions = array<vec2<f32>, 6>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(-0.5, -1.0),
        vec2<f32>(-1.0, -0.5),
    );
    var colors = array<vec4<f32>, 6>(
        vec4<f32>(0.0, 1.0, 0.0, 1.0),
        vec4<f32>(0.0, 1.0, 0.0, 1.0),
        vec4<f32>(0.0, 1.0, 0.0, 1.0),
        vec4<f32>(1.0, 0.0, 0.0, 1.0),
        vec4<f32>(1.0, 0.0, 0.0, 1.0),
        vec4<f32>(1.0, 0.0, 0.0, 1.0),
    );
    let idx = vid % 6u;
    var out: VSOut;
    out.pos = vec4<f32>(positions[idx], 0.0, 1.0);
    out.color = colors[idx];
    return out;
}
`

TEST_WGSL_TEXTURE_ARRAY_COMP :: `
@group(0) @binding(0) var tex: texture_2d<f32>;

@compute @workgroup_size(1, 1, 1)
fn cs_main() {
    let sample = textureLoad(tex, vec2<i32>(0, 0), 0);
    _ = sample;
}
`
