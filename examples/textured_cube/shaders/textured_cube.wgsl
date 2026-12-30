struct Uniforms {
    transform: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> uniforms: Uniforms;
@group(0) @binding(1) var r_color_texture: texture_2d<f32>;
@group(0) @binding(2) var r_color_sampler: sampler;

struct VertexInput {
    @location(0) position: vec4<f32>,
    @location(1) tex_coord: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) tex_coord: vec2<f32>,
};

struct FragmentInput {
    @location(0) tex_coord: vec2<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.position = uniforms.transform * input.position;
    output.tex_coord = input.tex_coord;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    var output: FragmentOutput;
    let tex = textureSample(r_color_texture, r_color_sampler, input.tex_coord);
    let v = tex.r;
    let color = vec3<f32>(1.0 - v * 5.0, 1.0 - v * 15.0, 1.0 - v * 50.0);
    output.color = vec4<f32>(color, 1.0);
    return output;
}
