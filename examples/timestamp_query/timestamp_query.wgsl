// A deliberately expensive fragment shader: the pass has to do measurable GPU
// work or the timestamp delta would be lost in timer granularity.

// Scalars, not a `vec3`: inside a constant buffer a vector member is aligned
// to 16 bytes, which would pad this block to 32 and disagree with the 16-byte
// `Time_Params` the host declares.
struct TimeParams {
    time: f32,
    pad0: f32,
    pad1: f32,
    pad2: f32,
};

@group(0) @binding(0) var<uniform> params: TimeParams;

struct VertexOutput {
    @location(0) uv: vec2<f32>,
    @builtin(position) pos: vec4<f32>,
};

struct FragmentInput {
    @location(0) uv: vec2<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

// Fullscreen triangle from the vertex index, no vertex buffer.
@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VertexOutput {
    let positions: array<vec2<f32>, 3> = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -3.0),
        vec2<f32>(-1.0, 1.0),
        vec2<f32>(3.0, 1.0),
    );
    let pos = positions[vid];

    var output: VertexOutput;
    output.pos = vec4<f32>(pos, 0.0, 1.0);
    output.uv = pos * vec2<f32>(0.5) + vec2<f32>(0.5);
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // Iterated fractal distance field. The iteration count is fixed, so the cost
    // per pixel is stable and the timestamp readout tracks resolution rather than
    // drifting with the animation.
    let c = (input.uv - vec2<f32>(0.5)) * vec2<f32>(3.0);
    var z = c;
    var t: f32 = 0.0;

    for (var i: i32 = 0; i < 64; i = i + 1) {
        z = vec2<f32>(z.x * z.x - z.y * z.y, 2.0 * z.x * z.y) + c;
        t = t + exp(-8.0 * length(z));
    }

    let hue = vec3<f32>(0.5) + vec3<f32>(0.5) * cos(
        vec3<f32>(6.28318) * (vec3<f32>(t * 0.15 + params.time) + vec3<f32>(0.0, 0.33, 0.67)),
    );

    var output: FragmentOutput;
    output.color = vec4<f32>(hue * vec3<f32>(0.8), 1.0);
    return output;
}
