// Vertex Attributes - draws the Sponza scene with interleaved or separate
// vertex attribute buffers.
//
// Both render pipelines use this same shader module. The only difference
// between them is the pipeline's vertex input state:
//
//   Interleaved pipeline: slot 0 -> 48-byte stride, locations 0..3 at offsets
//                         0, 12, 24 and 32.
//   Separate pipeline:    slots 0..3 -> one attribute per slot at offset 0.
//
// The shader sees the same four @location inputs in both cases.
//
// Bind group layout:
//   group(0) - frame data shared by every primitive
//     0  uniform FrameUniforms { projection, view, lightPos, viewPos }
//   group(1) - per-material data
//     0  color sampler
//     1  color texture (sRGB-authored RGBA8, sampled as linear bytes)
//     2  normal sampler
//     3  normal texture
//     4  uniform MaterialUniforms { alphaMask, alphaMaskCutoff, padding }

// Must match Frame_Uniforms in vertex_attributes.odin (160 bytes).
// Matrices are column-major and already in the [0, 1] clip-depth convention.
struct FrameUniforms {
    projection: mat4x4<f32>,
    view: mat4x4<f32>,
    light_pos: vec4<f32>,
    view_pos: vec4<f32>,
};

// Must match Material_Uniforms in vertex_attributes.odin (16 bytes).
struct MaterialUniforms {
    alpha_mask: u32,
    alpha_mask_cutoff: f32,
    _pad0: u32,
    _pad1: u32,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;

@group(1) @binding(0) var color_sampler: sampler;
@group(1) @binding(1) var color_texture: texture_2d<f32>;
@group(1) @binding(2) var normal_sampler: sampler;
@group(1) @binding(3) var normal_texture: texture_2d<f32>;
@group(1) @binding(4) var<uniform> material: MaterialUniforms;

// VertexInput shape shared by both pipelines. The shader locations are fed
// from a single interleaved buffer (interleaved pipeline) or four separate
// buffers (separate pipeline); see the pipeline layouts in the Odin file.
struct VertexInput {
    @location(0) position: vec3<f32>, // world-space position (node scale baked)
    @location(1) normal: vec3<f32>,   // world-space normal (normalized on CPU)
    @location(2) uv: vec2<f32>,       // TEXCOORD_0
    @location(3) tangent: vec4<f32>,  // xyz tangent, w handedness sign
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) view_vec: vec3<f32>,  // world-space vector from fragment to eye
    @location(3) light_vec: vec3<f32>, // world-space vector from fragment to light
    @location(4) tangent: vec4<f32>,
};

// Fragment input mirrors VertexOutput without the builtin position.
struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) view_vec: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
    @location(4) tangent: vec4<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;

    // Node transforms were baked into positions and normals on the CPU, so
    // they can be forwarded directly.
    output.normal = input.normal;
    output.uv = input.uv;
    output.tangent = input.tangent;

    let pos = vec4<f32>(input.position, 1.0);
    output.position = frame.projection * frame.view * pos;

    // Lighting is computed in world space: both vectors point from this
    // vertex toward the light and camera respectively.
    output.light_vec = frame.light_pos.xyz - pos.xyz;
    output.view_vec = frame.view_pos.xyz - pos.xyz;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // Sample both textures before the conditional alpha-mask discard. Implicit
    // texture derivatives must stay in uniform control flow on WebGPU/Tint.
    let color = textureSample(color_texture, color_sampler, input.uv);
    let normal_sample =
        textureSample(normal_texture, normal_sampler, input.uv).xyz * 2.0 - vec3<f32>(1.0);

    // glTF alphaMode MASK: discard texels below the material cutoff. Opaque
    // materials set alpha_mask to 0 and skip the test.
    if (material.alpha_mask == 1u) {
        if (color.a < material.alpha_mask_cutoff) {
            discard;
        }
    }

    // Build a tangent-space basis and transform the sampled normal map vector
    // into world space. The bitangent sign comes from the tangent's w
    // component, matching the reference GLSL shader's TBN matrix.
    let n = normalize(input.normal);
    let t = normalize(input.tangent.xyz);
    let b = cross(input.normal, input.tangent.xyz) * input.tangent.w;
    let tbn = mat3x3<f32>(t, b, n);
    let normal = normalize(tbn * normalize(normal_sample));

    // Reference lighting: a small ambient floor, Lambert diffuse toward the
    // light, and a Blinn/Phong-style specular highlight using the reflected
    // light vector. Colors are written directly to the UNORM swapchain and
    // textures are sampled as raw stored values, matching the reference
    // Vulkan sample rather than doing an sRGB conversion here.
    let ambient = 0.1;
    let l = normalize(input.light_vec);
    let v = normalize(input.view_vec);
    let r = reflect(-l, normal);
    let diffuse = max(dot(normal, l), ambient);
    let specular = pow(max(dot(r, v), 0.0), 32.0);

    var output: FragmentOutput;
    output.color = vec4<f32>(diffuse * color.rgb + vec3<f32>(specular), color.a);
    return output;
}
