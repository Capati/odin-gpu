/*
Bitmap font shader (port of SaschaWillems/Vulkan `distancefieldfonts`).

This is the reference comparison path: the same glyph quads sample a
traditional low-resolution font bitmap and output its alpha channel, which
appears soft when magnified compared with the signed-distance-field path.

Bindings (group 0):
  binding 0  Uniforms (projection, modelview)   vertex/fragment
  binding 1  font sampler                       fragment
  binding 2  font texture                       fragment

The reference uses a combined `sampler2D` at binding 1; WGSL splits it into a
sampler and a `texture_2d<f32>` view.
*/

struct Uniforms {
    projection: mat4x4<f32>,
    modelview: mat4x4<f32>,
    outline_color: vec4<f32>,
    outline_width: f32,
    outline: f32,
    _pad0: f32,
    _pad1: f32,
};

@group(0) @binding(0) var<uniform> ubo: Uniforms;
@group(0) @binding(1) var font_sampler: sampler;
@group(0) @binding(2) var font_texture: texture_2d<f32>;

struct VertexInput {
    @location(0) in_pos: vec3<f32>,
    @location(1) in_uv: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) out_uv: vec2<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.out_uv = input.in_uv;
    output.position = ubo.projection * ubo.modelview * vec4<f32>(input.in_pos, 1.0);
    return output;
}

struct FragmentInput {
    @location(0) in_uv: vec2<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let alpha = textureSample(font_texture, font_sampler, input.in_uv).a;
    return vec4<f32>(alpha, alpha, alpha, alpha);
}
