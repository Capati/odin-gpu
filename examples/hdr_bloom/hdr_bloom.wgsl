/*
HDR bloom shader module. The scene pass renders the skybox (`vs_skybox` /
`fs_skybox`) and the selected object (`vs_object` / `fs_object`) into two
offscreen targets (RGBA16F when available, RGBA8 LDR fallback otherwise): the
exposed HDR colour and the bright parts used for bloom. The shader applies
exposure and outputs `[0, 1]` colours, so the same code works for both target
formats. `fs_blur_horizontal` and `fs_blur_vertical` run the separable Gaussian
bloom filter, and `fs_composition` copies the scene target to the swapchain
before the vertical bloom pass is blended additively over it.
*/

/*
Frame uniform block shared by every scene pipeline. Must match
`Frame_Uniforms` in hdr_bloom.odin: three column-major matrices followed by the
manual exposure scale.
*/
struct FrameUniforms {
    projection: mat4x4<f32>,
    modelview: mat4x4<f32>,
    inverse_modelview: mat4x4<f32>,
    exposure: f32,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;
// Shared linear, clamp-to-edge sampler for the environment cube and post targets.
@group(0) @binding(1) var linear_sampler: sampler;
// HDR environment cube map used for the skybox and object reflections.
@group(0) @binding(2) var env_map: texture_cube<f32>;
// Scene colour target (binding 3) and bloom/bright target (binding 4).
@group(0) @binding(3) var scene_texture: texture_2d<f32>;
@group(0) @binding(4) var bloom_texture: texture_2d<f32>;

// Vertex position and normal of the baked world-space meshes.
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
};

// Skybox only reads positions; the cube is baked with its node transform.
struct SkyboxVertexInput {
    @location(0) position: vec3<f32>,
};

struct SkyboxVertexOutput {
    @builtin(position) position: vec4<f32>,
    // Direction in world space used to sample the environment cube map.
    @location(0) direction: vec3<f32>,
};

/*
Skybox vertex stage. The cube is rotated by the camera view rotation around
the origin (translation ignored), so it always surrounds the camera while
sampling the environment with the unrotated world direction.
*/
@vertex
fn vs_skybox(input: SkyboxVertexInput) -> SkyboxVertexOutput {
    var output: SkyboxVertexOutput;
    let view_rotation = mat3x3<f32>(
        frame.modelview[0].xyz,
        frame.modelview[1].xyz,
        frame.modelview[2].xyz,
    );
    let rotated = view_rotation * input.position;
    output.direction = input.position;
    output.position = frame.projection * vec4<f32>(rotated, 1.0);
    return output;
}

struct SkyboxFragmentInput {
    @location(0) direction: vec3<f32>,
};

struct ObjectVertexOutput {
    @builtin(position) position: vec4<f32>,
    // View-space normal, position, and light/view vectors for the fragment stage.
    @location(0) normal: vec3<f32>,
    @location(1) view_position: vec3<f32>,
    @location(2) view_vector: vec3<f32>,
    @location(3) light_vector: vec3<f32>,
};

// Object vertex stage: camera projection plus view-space lighting vectors.
@vertex
fn vs_object(input: VertexInput) -> ObjectVertexOutput {
    var output: ObjectVertexOutput;
    let view_position = frame.modelview * vec4<f32>(input.position, 1.0);
    let view_rotation = mat3x3<f32>(
        frame.modelview[0].xyz,
        frame.modelview[1].xyz,
        frame.modelview[2].xyz,
    );
    output.position = frame.projection * view_position;
    output.normal = view_rotation * input.normal;
    output.view_position = view_position.xyz;
    // Fixed view-space light position from the reference sample. The
    // reference's Y-down world is mirrored to glTF/WebGPU Y-up here, so the
    // view-space light's Y is mirrored as well (+5 instead of -5).
    let light_position = vec3<f32>(0.0, 5.0, 5.0);
    output.light_vector = light_position - view_position.xyz;
    output.view_vector = -view_position.xyz;
    return output;
}

struct ObjectFragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) view_position: vec3<f32>,
    @location(2) view_vector: vec3<f32>,
    @location(3) light_vector: vec3<f32>,
};

// Scene pass colour targets: exposed HDR colour and bloom bright mask.
struct GBufferOutput {
    @location(0) color0: vec4<f32>,
    @location(1) color1: vec4<f32>,
};

// Applies manual exposure and splits bright pixels above the bloom threshold.
fn write_gbuffer(color: vec4<f32>) -> GBufferOutput {
    var output: GBufferOutput;
    let exposed = vec3<f32>(1.0) - exp(-color.rgb * frame.exposure);
    output.color0 = vec4<f32>(exposed, 1.0);
    let luminance = dot(exposed, vec3<f32>(0.2126, 0.7152, 0.0722));
    let threshold = 0.75;
    if (luminance > threshold) {
        output.color1 = vec4<f32>(exposed, 1.0);
    } else {
        output.color1 = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    output.color1.a = 1.0;
    return output;
}

// Skybox fragment stage: samples the environment cube map in the direction of
// the cube vertex.
@fragment
fn fs_skybox(input: SkyboxFragmentInput) -> GBufferOutput {
    // The KTX environment map is authored for the reference's Y-down world
    // (its bright sky is on the -Y face); mirror Y when sampling from the
    // Y-up world so the building appears upright.
    let direction = normalize(vec3<f32>(input.direction.x, -input.direction.y, input.direction.z));
    let color = textureSample(env_map, linear_sampler, direction);
    return write_gbuffer(color);
}

// Reflect/refract shading from the reference sample: metallic reflection of
// the environment cube map with Blinn-Phong specular and geometric attenuation.
@fragment
fn fs_object(input: ObjectFragmentInput) -> GBufferOutput {
    let inverse_rotation = mat3x3<f32>(
        frame.inverse_modelview[0].xyz,
        frame.inverse_modelview[1].xyz,
        frame.inverse_modelview[2].xyz,
    );
    let world_view = inverse_rotation * normalize(input.view_vector);
    let normal = normalize(input.normal);
    let world_normal = inverse_rotation * normal;

    let n_dot_l = max(dot(normal, input.light_vector), 0.0);
    let eye_dir = normalize(input.view_vector);
    let half_vec = normalize(input.light_vector + eye_dir);
    let n_dot_h = max(dot(normal, half_vec), 0.0);
    let n_dot_v = max(dot(normal, eye_dir), 0.0);
    let v_dot_h = max(dot(eye_dir, half_vec), 0.0);

    // Geometric attenuation.
    let nh2 = 2.0 * n_dot_h;
    let g1 = (nh2 * n_dot_v) / v_dot_h;
    let g2 = (nh2 * n_dot_l) / v_dot_h;
    let geo_att = min(1.0, min(g1, g2));

    let f0 = 0.6;
    let k = 0.2;

    // Fresnel (Schlick approximation).
    var fresnel = pow(1.0 - v_dot_h, 5.0);
    fresnel *= (1.0 - f0);
    fresnel += f0;

    let spec = (fresnel * geo_att) / (n_dot_v * n_dot_l * 3.14);
    let reflection = reflect(-world_view, world_normal);
    // Same Y-down environment convention as the skybox: mirror the lookup
    // direction's Y into the Y-up world.
    let env_direction = vec3<f32>(reflection.x, -reflection.y, reflection.z);
    var color = textureSample(env_map, linear_sampler, env_direction);
    color = vec4<f32>(color.rgb * n_dot_l * (k + spec * (1.0 - k)), 1.0);
    return write_gbuffer(color);
}

// Fullscreen triangle output shared by every post-processing pass.
struct FullscreenOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

/*
Fullscreen triangle. All backends store attachment row 0 at texture v = 0, so
uv.y = 0 at the top of the screen samples the top row.
*/
@vertex
fn vs_fullscreen(@builtin(vertex_index) index: u32) -> FullscreenOutput {
    var output: FullscreenOutput;
    let uv = vec2<f32>(f32((index << 1u) & 2u), f32(index & 2u));
    output.uv = uv;
    output.position = vec4<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    return output;
}

struct FullscreenFragmentInput {
    @location(0) uv: vec2<f32>,
};

// Symmetric 25-tap Gaussian weights from the reference bloom filter.
const BLUR_WEIGHTS: array<f32, 25> = array<f32, 25>(
    0.0024499299678342,
    0.0043538453346397,
    0.0073599963704157,
    0.0118349786570722,
    0.0181026699707781,
    0.0263392293891488,
    0.0364543006660986,
    0.0479932050577658,
    0.0601029809166942,
    0.0715974486241365,
    0.0811305381519717,
    0.0874493212267511,
    0.0896631113333857,
    0.0874493212267511,
    0.0811305381519717,
    0.0715974486241365,
    0.0601029809166942,
    0.0479932050577658,
    0.0364543006660986,
    0.0263392293891488,
    0.0181026699707781,
    0.0118349786570722,
    0.0073599963704157,
    0.0043538453346397,
    0.0024499299678342,
);

// UV step per tap, normalized to the target height so both passes have the
// same pixel radius on non-square targets.
const BLUR_SCALE: f32 = 0.003;

// Separable Gaussian blur around the current UV along `axis`.
fn blur(uv: vec2<f32>, axis: vec2<f32>) -> vec4<f32> {
    var color = vec4<f32>(0.0);
    let center = 12.0;
    for (var i: i32 = 0; i < 25; i = i + 1) {
        let offset = (f32(i) - center) * BLUR_SCALE;
        let sample_uv = uv + axis * offset;
        color += textureSampleLevel(bloom_texture, linear_sampler, sample_uv, 0.0)
            * BLUR_WEIGHTS[i];
    }
    return color;
}

// First bloom pass: horizontal blur of the bright mask into the filter target.
@fragment
fn fs_blur_horizontal(input: FullscreenFragmentInput) -> @location(0) vec4<f32> {
    let dimensions = textureDimensions(bloom_texture);
    let aspect = f32(dimensions.y) / f32(dimensions.x);
    return blur(input.uv, vec2<f32>(aspect, 0.0));
}

// Second bloom pass: vertical blur, blended additively over the scene.
@fragment
fn fs_blur_vertical(input: FullscreenFragmentInput) -> @location(0) vec4<f32> {
    return blur(input.uv, vec2<f32>(0.0, 1.0));
}

// Composition pass: copies the exposed scene colour to the swapchain target.
@fragment
fn fs_composition(input: FullscreenFragmentInput) -> @location(0) vec4<f32> {
    return textureSampleLevel(scene_texture, linear_sampler, input.uv, 0.0);
}
