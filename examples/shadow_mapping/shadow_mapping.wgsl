/*
Shadow mapping shader module: the offscreen pass writes scene depth from the
light's point of view (`vs_offscreen`), the scene pass samples that depth with a
comparison sampler and optional 3x3 PCF (`vs_scene` / `fs_scene`), and the debug
quad shows the linearized shadow map (`vs_quad` / `fs_quad`). All three
pipelines share the same uniform block and bind group.
*/

/*
Uniform block shared by every pass. Must match `Frame_Uniforms` in
shadow_mapping.odin: four column-major 4x4 matrices, the light position, the
light's depth range and the PCF toggle.
*/
struct FrameUniforms {
    // Camera projection, already converted to [0, 1] clip-space depth.
    projection: mat4x4<f32>,
    // Camera view matrix.
    view: mat4x4<f32>,
    // Light view-projection used by the offscreen shadow pass.
    depth_vp: mat4x4<f32>,
    // `depth_vp` remapped into shadow-map texture space.
    depth_bias_mvp: mat4x4<f32>,
    // World-space light position; w is 1.
    light_pos: vec4<f32>,
    // Light near and far planes, used to linearize depth in the debug view.
    z_near: f32,
    z_far: f32,
    // Non-zero selects the 3x3 PCF filter over a single center tap.
    pcf: u32,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;

// Shadow map depth written by the offscreen pass and compared in the scene pass.
@group(0) @binding(1) var shadow_map: texture_depth_2d;

// Comparison sampler: a reference in front of the stored depth reads as lit.
@group(0) @binding(2) var shadow_sampler: sampler_comparison;

// Shadow map resolution, used for PCF texel offsets and the debug view.
const SHADOW_MAP_SIZE: f32 = 2048.0;

// Ambient floor for the diffuse term; also the shadow factor when fully occluded.
const AMBIENT: f32 = 0.1;

// Vertex attributes of the baked scene mesh (position, normal, material color).
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) color: vec3<f32>,
};

// The offscreen pass only reads positions.
struct OffscreenVertexInput {
    @location(0) position: vec3<f32>,
};

struct OffscreenVertexOutput {
    @builtin(position) position: vec4<f32>,
};

// Transforms scene vertices into the light's clip space. Vertices are already
// in world space, so no model matrix is needed.
@vertex
fn vs_offscreen(input: OffscreenVertexInput) -> OffscreenVertexOutput {
    var output: OffscreenVertexOutput;
    output.position = frame.depth_vp * vec4<f32>(input.position, 1.0);
    return output;
}

struct SceneVertexOutput {
    @builtin(position) position: vec4<f32>,
    // World-space normal and color, interpolated to the fragment stage.
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    // Shadow-map projective coordinate; divided by w in the fragment stage.
    @location(2) shadow_coord: vec4<f32>,
    // World-space position used for the fragment-stage light vector.
    @location(3) world_position: vec3<f32>,
};

// Scene vertex stage: camera clip position plus the light-space shadow
// coordinate for the fragment stage.
@vertex
fn vs_scene(input: VertexInput) -> SceneVertexOutput {
    var output: SceneVertexOutput;
    output.position = frame.projection * frame.view * vec4<f32>(input.position, 1.0);
    output.normal = input.normal;
    output.color = input.color;
    output.shadow_coord = frame.depth_bias_mvp * vec4<f32>(input.position, 1.0);
    output.world_position = input.position;
    return output;
}

// Values interpolated from the scene vertex stage.
struct SceneFragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) shadow_coord: vec4<f32>,
    @location(3) world_position: vec3<f32>,
};

// One shadow comparison at `offset` (in UV space), returning 1.0 when lit and
// `AMBIENT` when occluded. Coordinates outside the light's depth range stay lit.
fn texture_proj(shadow_coord: vec4<f32>, offset: vec2<f32>) -> f32 {
    var shadow = 1.0;
    if (shadow_coord.z > 0.0 && shadow_coord.z < 1.0 && shadow_coord.w > 0.0) {
        let lit = textureSampleCompareLevel(
            shadow_map,
            shadow_sampler,
            shadow_coord.xy + offset,
            shadow_coord.z,
        );
        shadow = mix(AMBIENT, 1.0, lit);
    }
    return shadow;
}

// 3x3 percentage-closer filtering: average nine comparisons spread 1.5 texels
// around the shadow coordinate.
fn filter_pcf(shadow_coord: vec4<f32>) -> f32 {
    let step = 1.5 / SHADOW_MAP_SIZE;
    var shadow_factor = 0.0;
    var count = 0.0;
    for (var x: i32 = -1; x <= 1; x = x + 1) {
        for (var y: i32 = -1; y <= 1; y = y + 1) {
            let offset = vec2<f32>(f32(x) * step, f32(y) * step);
            shadow_factor += texture_proj(shadow_coord, offset);
            count += 1.0;
        }
    }
    return shadow_factor / count;
}

// Scene fragment stage: diffuse lighting scaled by the shadow factor.
@fragment
fn fs_scene(input: SceneFragmentInput) -> @location(0) vec4<f32> {
    // Perspective divide turns the interpolated projective coordinate into the
    // shadow map UV and depth.
    let shadow_coord = input.shadow_coord / input.shadow_coord.w;
    var shadow = 1.0;
    if (frame.pcf != 0u) {
        shadow = filter_pcf(shadow_coord);
    } else {
        shadow = texture_proj(shadow_coord, vec2<f32>(0.0, 0.0));
    }

    let n = normalize(input.normal);
    let l = normalize(frame.light_pos.xyz - input.world_position);
    let diffuse = max(dot(n, l), AMBIENT) * input.color;
    return vec4<f32>(diffuse * shadow, 1.0);
}

// Fullscreen triangle output for the shadow map debug view.
struct QuadVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

// Fullscreen triangle covering clip space; UV doubles as the triangle position.
// Y is flipped so shadow-map row 0 lands at the top of the screen.
@vertex
fn vs_quad(@builtin(vertex_index) vertex_index: u32) -> QuadVertexOutput {
    var output: QuadVertexOutput;
    let uv = vec2<f32>(f32((vertex_index << 1u) & 2u), f32(vertex_index & 2u));
    output.uv = uv;
    output.position = vec4<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    return output;
}

// Interpolated shadow-map coordinate for the debug quad.
struct QuadFragmentInput {
    @location(0) uv: vec2<f32>,
};

// Converts a non-linear depth value in [0, 1] back into linear view depth.
fn linearize_depth(depth: f32) -> f32 {
    let n = frame.z_near;
    let f = frame.z_far;
    return (2.0 * n) / (f + n - depth * (f - n));
}

// Debug view: read the shadow map depth directly and display 1 - linear depth.
@fragment
fn fs_quad(input: QuadFragmentInput) -> @location(0) vec4<f32> {
    let coord = vec2<i32>(
        i32(input.uv.x * SHADOW_MAP_SIZE),
        i32(input.uv.y * SHADOW_MAP_SIZE),
    );
    let depth = textureLoad(shadow_map, coord, 0);
    return vec4<f32>(vec3<f32>(1.0 - linearize_depth(depth)), 1.0);
}
