struct Uniforms {
    offset: u32,
};

@group(0) @binding(0) var<uniform> uniforms: Uniforms;

var<private> state: u32;

// From https://www.reedbeta.com/blog/hash-functions-for-gpu-rendering/
fn pcg_hash(input: u32) -> u32 {
    state = input * 747796405u + 2891336453u;
    let word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

struct VertexInput {
    @location(0) position: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.position = vec4<f32>(input.position, 0.0, 1.0);
    return output;
}

@fragment
fn fs_main(@builtin(position) position: vec4<f32>) -> FragmentOutput {
    let seed = u32(512.0 * position.y + position.x) + uniforms.offset;
    let pcg = pcg_hash(seed);
    let v = f32(pcg) * (1.0 / 4294967295.0);

    var output: FragmentOutput;
    output.color = vec4<f32>(v, v, v, 1.0);
    return output;
}
