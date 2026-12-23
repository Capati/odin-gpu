struct Uniforms {
    transform: mat4x4<f32>,
    uv_scale: vec2<f32>,
    _pad: vec2<f32>,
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
    @location(1) frag_position: vec4<f32>,
};

struct FragmentInput {
    @location(0) tex_coord: vec2<f32>,
    @location(1) frag_position: vec4<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.position = uniforms.transform * input.position;
    output.tex_coord = input.tex_coord;
    output.frag_position = vec4<f32>(0.5) * (input.position + vec4<f32>(1.0));
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // Centered crop of the full-frame feedback texture to a square aspect
    // (uv_scale updated on resize), then the historical 80% zoom.
    let uv = (input.tex_coord - vec2<f32>(0.5)) * uniforms.uv_scale * vec2<f32>(0.8)
        + vec2<f32>(0.5);
    let tex_color = textureSample(r_color_texture, r_color_sampler, uv);

    // The threshold of 0.01 used in the shader depends on the base gray color.
    let f = select(1.0, 0.0, length(tex_color.rgb - vec3<f32>(0.5)) < 0.01);

    var output: FragmentOutput;
    output.color = vec4<f32>(f) * tex_color + vec4<f32>(1.0 - f) * input.frag_position;
    return output;
}
