// Lit model shading for the multisampling example: the camera, light and
// projection live in `frame`, while each draw supplies its model matrix and
// base-colour texture in the `object` bind group. MSAA sample counts are
// pipeline and render-pass state, not shader state.

struct FrameUniforms {
    projection: mat4x4<f32>,
    view: mat4x4<f32>,
    light_pos: vec4<f32>,
    camera_pos: vec4<f32>,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;

struct ModelUniforms {
    model: mat4x4<f32>,
};

@group(1) @binding(0) var<uniform> object: ModelUniforms;
@group(1) @binding(1) var color_sampler: sampler;
@group(1) @binding(2) var color_texture: texture_2d<f32>;

// glTF vertex attributes: position, normal and UV0.
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) clip_position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) world_position: vec3<f32>,
};

// Same interpolated values, as read by the fragment stage.
struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) world_position: vec3<f32>,
};

// Transforms the model into world and clip space, passing world position for
// the fragment-stage lighting.
@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    let world_position = object.model * vec4<f32>(input.position, 1.0);
    output.clip_position = frame.projection * frame.view * world_position;
    output.normal = mat3x3<f32>(object.model[0].xyz, object.model[1].xyz, object.model[2].xyz) * input.normal;
    output.uv = input.uv;
    output.world_position = world_position.xyz;
    return output;
}

// Textured diffuse + Blinn-Phong style specular, matching the reference sample.
@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let base_color = textureSample(color_texture, color_sampler, input.uv);
    let n = normalize(input.normal);
    let l = normalize(frame.light_pos.xyz - input.world_position);
    let v = normalize(frame.camera_pos.xyz - input.world_position);
    let r = reflect(-l, n);
    let diffuse = max(dot(n, l), 0.15);
    let specular = pow(max(dot(r, v), 0.0), 16.0) * 0.75;
    return vec4<f32>(diffuse * base_color.rgb + vec3<f32>(specular), 1.0);
}
