struct Uniforms {
    matrix: mat4x4<f32>,
    resolution: vec2<f32>,
    size: f32,
};

@group(0) @binding(0) var<uniform> uniforms: Uniforms;
@group(0) @binding(1) var texture_sampler: sampler;
@group(0) @binding(2) var texture_color: texture_2d<f32>;

struct VertexInput {
    @location(0) position: vec4<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) texcoord: vec2<f32>,
};

struct FragmentInput {
    @location(0) texcoord: vec2<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

const points: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(-1.0, -1.0),
    vec2<f32>(1.0, -1.0),
    vec2<f32>(-1.0, 1.0),
    vec2<f32>(-1.0, 1.0),
    vec2<f32>(1.0, -1.0),
    vec2<f32>(1.0, 1.0),
);

@vertex
fn vs_distance_sized(
    input: VertexInput,
    @builtin(vertex_index) vertex_index: u32,
) -> VertexOutput {
    let pos = points[vertex_index];
    let clip_pos = uniforms.matrix * input.position;

    // Distance-sized: scale by clip_pos.w so the point shrinks with distance.
    let point_pos = vec4<f32>(
        pos * vec2<f32>(uniforms.size) / uniforms.resolution * vec2<f32>(clip_pos.w),
        0.0,
        0.0,
    );

    var output: VertexOutput;
    output.position = clip_pos + point_pos;
    output.texcoord = pos * vec2<f32>(0.5) + vec2<f32>(0.5);
    return output;
}

@vertex
fn vs_fixed_size(
    input: VertexInput,
    @builtin(vertex_index) vertex_index: u32,
) -> VertexOutput {
    let pos = points[vertex_index];
    let clip_pos = uniforms.matrix * input.position;

    // Fixed-size: constant pixel size regardless of depth (no clip_pos.w factor).
    let point_pos = vec4<f32>(
        pos * vec2<f32>(uniforms.size) / uniforms.resolution,
        0.0,
        0.0,
    );

    var output: VertexOutput;
    output.position = clip_pos + point_pos;
    output.texcoord = pos * vec2<f32>(0.5) + vec2<f32>(0.5);
    return output;
}

@fragment
fn fs_orange() -> FragmentOutput {
    var output: FragmentOutput;
    output.color = vec4<f32>(1.0, 0.5, 0.2, 1.0);
    return output;
}

@fragment
fn fs_textured(input: FragmentInput) -> FragmentOutput {
    let color = textureSample(texture_color, texture_sampler, input.texcoord);
    if (color.a < 0.1) {
        discard;
    }

    var output: FragmentOutput;
    output.color = color;
    return output;
}
