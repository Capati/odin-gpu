/*
Sky sphere shader (port of SaschaWillems/Vulkan `indirectdraw`).

The sky sphere is centered on the camera: the vertex shader applies only the
rotation part of the view matrix, then the fragment shader blends a warm
horizon color into a blue zenith gradient.

Bindings (group 0):
  binding 0  GraphicsUniforms (projection, view)   vertex
*/

struct GraphicsUniforms {
    projection: mat4x4<f32>,
    modelview: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> ubo: GraphicsUniforms;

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
    output.out_uv = input.in_uv;

    // The reference uses `mat4(mat3(modelview))`: rotation and scale stay,
    // camera translation is discarded so the sphere is centered on the eye.
    let rot = mat3x3<f32>(
        ubo.modelview[0].xyz,
        ubo.modelview[1].xyz,
        ubo.modelview[2].xyz,
    );
    let view_pos = rot * input.in_pos;
    output.position = ubo.projection * vec4<f32>(view_pos, 1.0);
    return output;
}

struct FragmentInput {
    @location(0) out_uv: vec2<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let gradient_start = vec4<f32>(0.93, 0.9, 0.81, 1.0);
    let gradient_end = vec4<f32>(0.35, 0.5, 1.0, 1.0);
    let t = min(0.5 - (input.out_uv.y + 0.05), 0.5) / 0.15 + 0.5;
    return mix(gradient_start, gradient_end, t);
}
