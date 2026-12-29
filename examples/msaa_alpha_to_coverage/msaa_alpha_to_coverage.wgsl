// Alpha-to-coverage foliage shader for the multisampling alpha-to-coverage
// example. The scene is rendered in view space, matching the reference
// `texture.vert`/`texture.frag` pair: the frame block carries the camera view
// matrix as `view`, and the vertex stage transforms positions, normals and the
// fixed light into view space. The fragment stage outputs the base-colour
// texture's alpha as-is; the pipeline's alpha-to-coverage state converts that
// alpha into a per-sample coverage mask.

struct FrameUniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    view: mat4x4<f32>,       // camera view matrix (reference ubo.model)
    light_pos: vec4<f32>,    // fixed light position, mirrored into Y-up
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;

struct ModelUniforms {
    model: mat4x4<f32>, // node transform * grid-cell translation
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
    @location(2) light_vec: vec3<f32>,
};

// Same interpolated values, as read by the fragment stage.
struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) light_vec: vec3<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;

    let world_position = object.model * vec4<f32>(input.position, 1.0);
    let view_position = frame.view * world_position;
    output.clip_position = frame.projection * view_position;

    // The oaktree nodes use a uniform scale and rotation, so mat3(model)
    // preserves the normal direction after normalization. The reference bakes
    // the node transform first and then applies mat3(view).
    let model_rotation = mat3x3<f32>(
        object.model[0].xyz,
        object.model[1].xyz,
        object.model[2].xyz,
    );
    let view_rotation = mat3x3<f32>(
        frame.view[0].xyz,
        frame.view[1].xyz,
        frame.view[2].xyz,
    );
    output.normal = view_rotation * model_rotation * input.normal;

    // The reference loads oaktree.gltf with FlipUV; keep the same V flip so
    // the leaf texture maps in the same orientation as the reference sample.
    output.uv = vec2<f32>(input.uv.x, 1.0 - input.uv.y);

    // The reference computes `mat3(ubo.model) * ubo.lightPos.xyz`: rotate the
    // fixed light vector into view space without its translation. The light
    // vector is the direction from the fragment to the light.
    let light_position = view_rotation * frame.light_pos.xyz;
    output.light_vec = light_position - view_position.xyz;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let base_color = textureSample(color_texture, color_sampler, input.uv);

    let n = normalize(input.normal);
    let l = normalize(input.light_vec);
    let diffuse = max(dot(n, l), 0.5);

    // Preserve texture alpha: alpha-to-coverage uses the first colour output's
    // alpha to build the per-sample coverage mask for this fragment.
    return vec4<f32>(diffuse * base_color.rgb, base_color.a);
}
