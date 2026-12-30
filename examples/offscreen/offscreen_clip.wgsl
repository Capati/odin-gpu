/*
Offscreen rendering - native clip-distance mesh variant.

Used when the device has the optional `Clip_Distances` feature (Vulkan and
WebGPU when available). The reference `phong.vert` writes
`gl_ClipDistance[0] = dot(vec4(inPos, 1.0), clipPlane)` from an all-zero
clip plane, which is a no-op for clipping but still requests the native
feature. This module reproduces that write with WGSL's `clip_distances`
extension. `offscreen.wgsl` is the portable fallback when the feature is not
advertised (D3D11/GL/WebGL2 and adapters without clip distance support).

Bindings mirror the shaded layout used by the mesh pipelines:
  group(0) @binding(0)  uniform camera matrices + light position
*/

enable clip_distances;

struct Uniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    view: mat4x4<f32>,       // camera view matrix
    model: mat4x4<f32>,      // model matrix (main or mirrored)
    light_pos: vec4<f32>,    // world-space light position, w = 1
};

@group(0) @binding(0) var<uniform> ubo: Uniforms;

// Baked glTF vertex matching `Vertex` in offscreen.odin (36-byte stride).
struct MeshVertexInput {
    @location(0) position: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) normal: vec3<f32>,
};

struct MeshVertexOutput {
    @builtin(position) position: vec4<f32>,
    @builtin(clip_distances) clip_distances: array<f32, 1>,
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

    // Reference clip-distance write: all-zero clip plane (a no-op).
    let clip_plane = vec4<f32>(0.0, 0.0, 0.0, 0.0);
    output.clip_distances[0] =
        dot(vec4<f32>(input.position, 1.0), clip_plane);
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
