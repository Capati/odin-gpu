// Texture Array - samples a `texture_2d_array<f32>` with instanced cubes.
//
// One draw call renders `layer_count` instances of the same cube. The vertex
// shader selects each instance's model matrix and array-layer index from the
// uniform buffer, transforms the cube and forwards the UV plus the layer index
// to the fragment stage. The fragment shader performs the array sample:
//
//     textureSample(array_texture, array_sampler, uv, i32(layer))
//
// Bind group layout:
//   group(0) @binding(0)  uniform FrameUniforms { projection, view,
//                         instances[8] { model, array_index, padding } }
//   group(0) @binding(1)  filtering sampler
//   group(0) @binding(2)  texture_2d_array<f32>

// Per-instance data. Must match Per_Instance_Data in texture_array.odin. The
// model matrix is 64 bytes, followed by the array layer index and explicit
// padding that rounds the struct to an 80-byte uniform array stride.
struct Instance {
    model: mat4x4<f32>,
    array_index: f32,
    _pad0: f32,
    _pad1: f32,
    _pad2: f32,
};

// Must match Frame_Uniforms in texture_array.odin (768 bytes).
struct FrameUniforms {
    projection: mat4x4<f32>,
    view: mat4x4<f32>,
    instances: array<Instance, 8>,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;
@group(0) @binding(1) var array_sampler: sampler;
@group(0) @binding(2) var array_texture: texture_2d_array<f32>;

// Cube vertex: position and texture coordinate. Matches Vertex in
// texture_array.odin (locations 0 and 1; 20-byte stride).
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) uv: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    // Integer array layer index. Marked `flat` so the fragment receives the
    // exact layer number without perspective interpolation (interpolating an
    // integer as f32 and truncating it can pick the neighbouring layer at
    // values like 5.999999).
    @location(1) @interpolate(flat) array_index: u32,
};

struct FragmentInput {
    @location(0) uv: vec2<f32>,
    @location(1) @interpolate(flat) array_index: u32,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(
    input: VertexInput,
    @builtin(instance_index) instance_index: u32,
) -> VertexOutput {
    var output: VertexOutput;
    let instance = frame.instances[instance_index];
    let model_view = frame.view * instance.model;
    output.position = frame.projection * model_view * vec4<f32>(input.position, 1.0);
    output.uv = input.uv;
    // The uniform stores the reference sample's float arrayIndex; convert it
    // to an integer once per vertex for the flat-array-index varying.
    output.array_index = u32(instance.array_index);
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // `textureSample` for a texture_2d_array takes vec2<f32> coordinates plus
    // an integer array index. `input.array_index` selects the layer encoded by
    // the instance's per-instance data; every fragment of a cube therefore
    // samples one array layer with the clamp-to-edge linear sampler.
    let color = textureSample(
        array_texture,
        array_sampler,
        input.uv,
        i32(input.array_index),
    );
    var output: FragmentOutput;
    output.color = color;
    return output;
}
