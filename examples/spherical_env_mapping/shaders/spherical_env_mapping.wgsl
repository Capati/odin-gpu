// Spherical Environment Mapping - samples a matcap from a 2D texture array.
//
// The reference GLSL shader uses one combined `sampler2DArray` binding; WebGPU
// splits that into a filtering sampler and a `texture_2d_array<f32>` view:
//   group(0) @binding(0)  uniform Uniforms (projection, model, normal, view,
//                         texIndex)
//   group(0) @binding(1)  filtering sampler (linear, clamp-to-edge, anisotropic)
//   group(0) @binding(2)  texture_2d_array<f32> with six 256x256 matcaps
//
// Matcap lookup: reflect the normalized view-space position about the view
// normal, project the reflected direction onto the sphere map as
// `r.xy / (2 * length(vec3(r.xy, r.z + 1))) + 0.5`, then sample the selected
// array layer. The fragment color multiplies the matcap by
// `clamp(vertexColor.r * 2, 0, 1)` — the model's material base colors are baked
// into vertex color (`red` for the body, dark gray for the ball/mouth parts),
// so material 0 shows the full matcap and material 1 appears dimmer.

// Must match Uniforms in spherical_env_mapping.odin (272 bytes). The three
// trailing padding floats reach the 16-byte uniform block alignment.
struct Uniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    model: mat4x4<f32>,      // identity; kept for reference layout parity
    normal: mat4x4<f32>,     // inverse-transpose of view * model
    view: mat4x4<f32>,       // camera view matrix
    tex_index: i32,          // selected matcap array layer (0..5)
    _pad0: f32,
    _pad1: f32,
    _pad2: f32,
};

@group(0) @binding(0) var<uniform> ubo: Uniforms;
@group(0) @binding(1) var matcap_sampler: sampler;
@group(0) @binding(2) var matcap_texture: texture_2d_array<f32>;

// Baked glTF vertex: position, normal and material-multiplied color. Matches
// Vertex in spherical_env_mapping.odin (locations 0..2, 36-byte stride).
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) color: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec3<f32>,
    // Normalized view-space position (reference outEyePos).
    @location(1) eye_pos: vec3<f32>,
    // Normalized view-space normal (reference outNormal).
    @location(2) normal: vec3<f32>,
    // Flat integer array layer carried to the fragment stage.
    @location(3) @interpolate(flat) tex_index: i32,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.color = input.color;

    let model_view = ubo.view * ubo.model;
    output.eye_pos = normalize((model_view * vec4<f32>(input.position, 1.0)).xyz);
    output.tex_index = ubo.tex_index;

    // `ubo.normal` is inverse-transpose(view * model), so its upper-left 3x3
    // transforms normals into view space.
    let normal_matrix = mat3x3<f32>(
        ubo.normal[0].xyz,
        ubo.normal[1].xyz,
        ubo.normal[2].xyz,
    );
    output.normal = normalize(normal_matrix * input.normal);
    output.position = ubo.projection * model_view * vec4<f32>(input.position, 1.0);
    return output;
}

struct FragmentInput {
    @location(0) color: vec3<f32>,
    @location(1) eye_pos: vec3<f32>,
    @location(2) normal: vec3<f32>,
    @location(3) @interpolate(flat) tex_index: i32,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // View-space reflection of the eye-to-surface direction about the normal.
    let r = reflect(input.eye_pos, input.normal);
    let r2 = vec3<f32>(r.x, r.y, r.z + 1.0);
    let m = 2.0 * length(r2);
    // Sphere-map projection. This port keeps glTF geometry Y-up instead of the
    // reference loader's FlipY, so view-space Y (and the reflected vector's Y)
    // is mirrored relative to the reference; flipping the V coordinate keeps
    // the matcap lighting upright and matching the reference image.
    let vn = vec2<f32>(r.x / m + 0.5, 0.5 - r.y / m);

    // WGSL array sampling takes the vec2 coordinates and integer layer index
    // as separate operands (GLSL packs them as vec3(vN, inTexIndex)).
    let matcap = textureSample(matcap_texture, matcap_sampler, vn, input.tex_index);

    // Reference tints the grayscale matcap by the baked material color's red
    // channel, doubled and clamped (red material -> 1, gray -> ~0.266).
    let factor = clamp(input.color.r * 2.0, 0.0, 1.0);

    var output: FragmentOutput;
    output.color = vec4<f32>(matcap.rgb * factor, 1.0);
    return output;
}
