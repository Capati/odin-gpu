/*
Signed-distance-field font shader (port of SaschaWillems/Vulkan
`distancefieldfonts`).

The SDF glyph atlas stores the signed distance in the alpha channel. The
fragment shader turns that distance into an antialiased fill using the screen
derivative `fwidth`, and optionally adds a colored outline around each glyph.

Bindings (group 0):
  binding 0  Uniforms (projection, modelview, outline settings) vertex/fragment
  binding 1  font sampler                                      fragment
  binding 2  font texture                                      fragment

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
    let distance = textureSample(font_texture, font_sampler, input.in_uv).a;
    let smooth_width = fwidth(distance);
    var alpha = smoothstep(0.5 - smooth_width, 0.5 + smooth_width, distance);
    var rgb = vec3<f32>(alpha);

    if (ubo.outline > 0.0) {
        let w = 1.0 - ubo.outline_width;
        alpha = smoothstep(w - smooth_width, w + smooth_width, distance);
        rgb += mix(vec3<f32>(alpha), ubo.outline_color.rgb, alpha);
    }

    return vec4<f32>(rgb, alpha);
}
