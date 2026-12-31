/*
Ground rendering shader (port of SaschaWillems/Vulkan `indirectdraw`).

The circular ground plane uses the shared scene uniforms and repeats the dry
ground texture 32 times across its UV range.

Bindings (group 0):
  binding 0  GraphicsUniforms (projection, view)   vertex
  binding 3  ground sampler                        fragment
  binding 4  ground texture                        fragment

The reference uses a combined `sampler2D` at binding 2; WGSL splits it into a
sampler and a `texture_2d<f32>` view.
*/

struct GraphicsUniforms {
    projection: mat4x4<f32>,
    modelview: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> ubo: GraphicsUniforms;
@group(0) @binding(3) var ground_sampler: sampler;
@group(0) @binding(4) var ground_texture: texture_2d<f32>;

struct VertexInput {
    @location(0) in_pos: vec3<f32>,
    @location(1) in_normal: vec3<f32>,
    @location(2) in_uv: vec2<f32>,
    @location(3) in_color: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) out_uv: vec2<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.out_uv = input.in_uv * 32.0;
    output.position = ubo.projection * ubo.modelview * vec4<f32>(input.in_pos, 1.0);
    return output;
}

struct FragmentInput {
    @location(0) out_uv: vec2<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    return textureSample(ground_texture, ground_sampler, input.out_uv);
}
