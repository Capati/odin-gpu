// Compute image processing - display pass shader.
//
// Draws a textured quad for both halves of the window. The left viewport binds
// the original KTX image; the right viewport binds the write-only storage
// texture that the compute shader filled. The fragment stage simply samples
// whichever texture is bound at group 0, binding 2.
//
// Bind group layout:
//   group(0) @binding(0)  Uniforms (projection and modelview matrices) vertex
//   group(0) @binding(1)  linear sampler                                 fragment
//   group(0) @binding(2)  texture_2d<f32>                                fragment

// Must match Uniforms in compute_image_processing.odin (128 bytes).
struct Uniforms {
    // Projection matrix using the [0, 1] clip-space near depth of WebGPU.
    projection: mat4x4<f32>,
    // Camera view matrix (reference `UniformData::modelView`).
    modelview: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> uniforms: Uniforms;
@group(0) @binding(1) var linear_sampler: sampler;
@group(0) @binding(2) var color_texture: texture_2d<f32>;

// Quad vertex: position in world space and texture coordinates with the
// origin at the top-left of the image. Matches Vertex in the Odin file.
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) uv: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

struct FragmentInput {
    @location(0) uv: vec2<f32>,
};

/*
Transforms the unit quad at z = 0 by the camera view and projection matrices.
The reference shader calls the view matrix `ubo.model`; the port names it
`modelview` to match `UniformData` in the upstream C++ sample.
*/
@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.position = uniforms.projection * uniforms.modelview *
        vec4<f32>(input.position, 1.0);
    output.uv = input.uv;
    return output;
}

// Samples the bound image (original on the left, filtered result on the right).
@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    return textureSample(color_texture, linear_sampler, input.uv);
}
