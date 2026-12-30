struct Uniforms {
    modelViewProjectionMatrix: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> uniforms: Uniforms;

struct VertexInput {
    @location(0) position: vec4<f32>,
    @location(1) uv: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) frag_uv: vec2<f32>,
    @location(1) frag_position: vec4<f32>,
};

struct FragmentInput {
    @location(0) frag_uv: vec2<f32>,
    @location(1) frag_position: vec4<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.position = uniforms.modelViewProjectionMatrix * input.position;
    output.frag_uv = input.uv;
    output.frag_position = vec4<f32>(0.5) * (input.position + vec4<f32>(1.0));
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    var output: FragmentOutput;
    output.color = input.frag_position;
    return output;
}
