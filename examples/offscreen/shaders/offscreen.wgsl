// Offscreen rendering - mirrored scene sampled by a reflection plane.
//
// Port of SaschaWillems/Vulkan `offscreen/offscreen.{vert,frag}` and
// `offscreen/{phong,mirror,quad}.{vert,frag}`.
//
// The example renders the dragon into a 512x512 RGBA8 target with a mirrored
// model matrix, then renders the ground plane in the main pass. The mirror
// fragment shader projects the plane position back to screen coordinates and
// samples the offscreen image with a 7x7 blur. A debug fullscreen triangle can
// display the raw offscreen target instead.
//
// Bindings (declared once because WGSL bindings are module-global):
//   group(0) @binding(0)  uniform camera matrices + light position
//   group(0) @binding(1)  offscreen texture sampler (fragment)
//   group(0) @binding(2)  offscreen texture_2d<f32> (fragment)
//
// The shaded pipelines use a bind group layout containing only binding 0; the
// mirror and debug pipelines use a layout containing all three. This keeps the
// offscreen color texture out of the bind group used while it is a render
// attachment.

struct Uniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    view: mat4x4<f32>,       // camera view matrix
    model: mat4x4<f32>,      // model matrix (main, mirrored, or identity plane)
    light_pos: vec4<f32>,    // world-space light position, w = 1
};

@group(0) @binding(0) var<uniform> ubo: Uniforms;
@group(0) @binding(1) var offscreen_sampler: sampler;
@group(0) @binding(2) var offscreen_texture: texture_2d<f32>;

// ---------------------------------------------------------------------------
// Phong-shaded glTF model (main scene and mirrored offscreen pass)
// ---------------------------------------------------------------------------

// Baked glTF vertex matching `Vertex` in offscreen.odin (36-byte stride):
// location 0 position, location 1 material color, location 2 normal.
struct MeshVertexInput {
    @location(0) position: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) normal: vec3<f32>,
};

struct MeshVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) eye_pos: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

struct MeshFragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) eye_pos: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

@vertex
fn mesh_vs_main(input: MeshVertexInput) -> MeshVertexOutput {
    var output: MeshVertexOutput;

    // View-space position of the vertex (reference: ubo.view * ubo.model).
    let view_position = ubo.view * ubo.model * vec4<f32>(input.position, 1.0);

    // Reference quirk preserved: the normal is passed through untransformed
    // (no model rotation or view rotation) while the position is in view space.
    output.normal = input.normal;
    output.color = input.color;
    output.eye_pos = view_position.xyz;
    output.light_vec = normalize(ubo.light_pos.xyz - output.eye_pos);
    output.position = ubo.projection * view_position;
    return output;
}

@fragment
fn mesh_fs_main(input: MeshFragmentInput) -> @location(0) vec4<f32> {
    let n = normalize(input.normal);
    let l = normalize(input.light_vec);
    let eye = normalize(-input.eye_pos);
    let reflected = normalize(reflect(-l, n));

    let ambient = vec4<f32>(0.1, 0.1, 0.1, 1.0);
    let diffuse = vec4<f32>(max(dot(n, l), 0.0));

    var specular = vec4<f32>(0.0);
    if dot(input.eye_pos, n) < 0.0 {
        let specular_strength: f32 = 0.75;
        specular = vec4<f32>(0.5, 0.5, 0.5, 1.0)
            * pow(max(dot(reflected, eye), 0.0), 16.0)
            * specular_strength;
    }

    return (ambient + diffuse) * vec4<f32>(input.color, 1.0) + specular;
}

// ---------------------------------------------------------------------------
// Mirror plane
// ---------------------------------------------------------------------------

// Plane vertex only needs position (the shared plane vertex buffer uses the
// same 36-byte layout as the dragon, so the attribute stride is unchanged).
struct MirrorVertexInput {
    @location(0) position: vec3<f32>,
};

struct MirrorVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) clip_position: vec4<f32>,
};

struct MirrorFragmentInput {
    @location(0) clip_position: vec4<f32>,
};

@vertex
fn mirror_vs_main(input: MirrorVertexInput) -> MirrorVertexOutput {
    var output: MirrorVertexOutput;
    let clip_position =
        ubo.projection * ubo.view * ubo.model * vec4<f32>(input.position, 1.0);
    output.position = clip_position;
    // Mirror fragment projects this back to screen space to sample the
    // offscreen render target.
    output.clip_position = clip_position;
    return output;
}

@fragment
fn mirror_fs_main(
    input: MirrorFragmentInput,
    @builtin(front_facing) front_facing: bool,
) -> @location(0) vec4<f32> {
    let ndc = input.clip_position.xy / input.clip_position.w;

    // The reference (Vulkan Y-down NDC) uses ndc * 0.5 + 0.5 directly. This
    // port uses Y-up NDC with texture row 0 at the top, so flip the V
    // coordinate while keeping U unchanged.
    let proj_coord = vec2<f32>(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);

    // Reference slow single-pass 7x7 box blur (1/512 texel step).
    const blur_size: f32 = 1.0 / 512.0;

    var color = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    if front_facing {
        var reflection = vec4<f32>(0.0);
        for (var x: i32 = -3; x <= 3; x += 1) {
            for (var y: i32 = -3; y <= 3; y += 1) {
                let uv = proj_coord + vec2<f32>(f32(x), f32(y)) * blur_size;
                // The offscreen texture has one mip; explicit LOD avoids
                // implicit derivatives inside the front-facing branch.
                reflection += textureSampleLevel(
                    offscreen_texture,
                    offscreen_sampler,
                    uv,
                    0.0,
                ) / 49.0;
            }
        }
        color += reflection;
    }
    return color;
}

// ---------------------------------------------------------------------------
// Debug fullscreen triangle (displays the raw offscreen render target)
// ---------------------------------------------------------------------------

struct FullscreenVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

struct FullscreenFragmentInput {
    @location(0) uv: vec2<f32>,
};

@vertex
fn quad_vs_main(@builtin(vertex_index) vertex_index: u32) -> FullscreenVertexOutput {
    var output: FullscreenVertexOutput;
    let uv = vec2<f32>(
        f32((vertex_index << 1u) & 2u),
        f32(vertex_index & 2u),
    );
    output.uv = uv;
    output.position = vec4<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    return output;
}

@fragment
fn quad_fs_main(input: FullscreenFragmentInput) -> @location(0) vec4<f32> {
    return textureSampleLevel(offscreen_texture, offscreen_sampler, input.uv, 0.0);
}
