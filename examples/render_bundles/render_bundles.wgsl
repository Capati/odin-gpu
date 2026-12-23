// Textured sphere lit by a single static directional light.
//
// `frame_uniforms` (group 0) holds the frame view-projection and is rebound
// once per pass; `model_uniforms` (group 1) holds this object's transform and
// is what the per-draw bind group supplies.

struct FrameUniforms {
    view_projection: mat4x4<f32>,
};

struct ModelUniforms {
    model: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> frame_uniforms: FrameUniforms;
@group(1) @binding(0) var<uniform> model_uniforms: ModelUniforms;
@group(1) @binding(1) var mesh_texture: texture_2d<f32>;
@group(1) @binding(2) var mesh_sampler: sampler;

struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
};

struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    let world = model_uniforms.model * vec4<f32>(input.position, 1.0);
    let model3 = mat3x3<f32>(
        model_uniforms.model[0].xyz,
        model_uniforms.model[1].xyz,
        model_uniforms.model[2].xyz,
    );

    var output: VertexOutput;
    output.position = frame_uniforms.view_projection * world;
    // Uniform scale only, so the upper 3x3 rotates the normal without an
    // inverse-transpose.
    output.normal = model3 * input.normal;
    output.uv = input.uv;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    let texel = textureSample(mesh_texture, mesh_sampler, input.uv);

    // Very simple lighting, matching the reference: a static direction plus a
    // small ambient term.
    let light_direction = normalize(vec3<f32>(1.0, 1.0, 1.0));
    let ambient = vec3<f32>(0.05, 0.05, 0.05);
    let light = saturate(
        ambient + vec3<f32>(max(dot(normalize(input.normal), light_direction), 0.0)),
    );

    var output: FragmentOutput;
    output.color = vec4<f32>(texel.rgb * light, texel.a);
    return output;
}
