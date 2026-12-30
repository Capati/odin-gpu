// Mipmap Generation - renders a tunnel mesh with a runtime-generated mip chain.
//
// Bind group layout:
//   group(0) @binding(0)  uniform FrameUniforms (projection, view, model,
//                         viewPos, lodBias and samplerIndex)
//   group(0) @binding(1)  texture_2d<f32> metalplate view (10 mip levels)
//   group(0) @binding(2)  sampler with max LOD 0 (no mip maps)
//   group(0) @binding(3)  the same texture view paired with the bilinear sampler
//   group(0) @binding(4)  sampler with bilinear mip filtering
//   group(0) @binding(5)  the same texture view paired with the anisotropic sampler
//   group(0) @binding(6)  sampler with anisotropic mip filtering
//
// The three texture/sampler pairs replace the reference GLSL `samplers[3]`
// uniform sampler array. Each pair uses a distinct texture binding because
// GLSL ES 3.00 / WebGL2 require a texture to be sampled through a single
// combined sampler uniform; all three bindings point at the same Metalplate
// view. The fragment shader branches on `frame.sampler_index` (uniform across
// every fragment) and passes `frame.lod_bias` to `textureSampleBias` to select
// a coarser mip level.

// Must match Frame_Uniforms in mipmap_generation.odin (224 bytes). The two
// trailing padding floats reach the 16-byte uniform block alignment.
struct FrameUniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    view: mat4x4<f32>,
    model: mat4x4<f32>,      // per-frame rotation about X
    view_pos: vec4<f32>,     // world-space camera eye position
    lod_bias: f32,           // mip LOD bias from the ImGui slider
    sampler_index: i32,      // 0 = no mipmaps, 1 = bilinear, 2 = anisotropic
    _pad0: f32,
    _pad1: f32,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;
@group(0) @binding(1) var texture_no_mip: texture_2d<f32>;
@group(0) @binding(2) var sampler_no_mip: sampler;
@group(0) @binding(3) var texture_mip: texture_2d<f32>;
@group(0) @binding(4) var sampler_mip: sampler;
@group(0) @binding(5) var texture_aniso: texture_2d<f32>;
@group(0) @binding(6) var sampler_aniso: sampler;

// Tunnel vertex: world-space position, UV and normal. Matches Vertex in
// mipmap_generation.odin (locations 0..2, 32-byte stride).
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) normal: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) lod_bias: f32,
    @location(2) normal: vec3<f32>,
    @location(3) view_vec: vec3<f32>,
    @location(4) light_vec: vec3<f32>,
};

struct FragmentInput {
    @location(0) uv: vec2<f32>,
    @location(1) lod_bias: f32,
    @location(2) normal: vec3<f32>,
    @location(3) view_vec: vec3<f32>,
    @location(4) light_vec: vec3<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    // The reference stretches the texture around the tunnel by doubling U.
    output.uv = input.uv * vec2<f32>(2.0, 1.0);
    output.lod_bias = frame.lod_bias;

    let world_position = frame.model * vec4<f32>(input.position, 1.0);
    output.position = frame.projection * frame.view * world_position;

    // `frame.model` is a pure rotation about X, so its upper-left 3x3 equals
    // the inverse transpose used by the reference for normals.
    let rotation = mat3x3<f32>(
        frame.model[0].xyz,
        frame.model[1].xyz,
        frame.model[2].xyz,
    );
    output.normal = rotation * input.normal;

    // Point light on the tunnel axis, matching the reference's (-30, 0, 0).
    let light_position = vec3<f32>(-30.0, 0.0, 0.0);
    output.light_vec = world_position.xyz - light_position;
    output.view_vec = frame.view_pos.xyz - world_position.xyz;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // `frame.sampler_index` is uniform for the whole draw, so the derivative-
    // dependent textureSampleBias calls stay on a uniform control-flow path.
    var color: vec4<f32>;
    if frame.sampler_index == 0 {
        // Sampler 0 clamps max LOD to 0: always samples mip level 0.
        color = textureSampleBias(
            texture_no_mip,
            sampler_no_mip,
            input.uv,
            input.lod_bias,
        );
    } else if frame.sampler_index == 1 {
        color = textureSampleBias(
            texture_mip,
            sampler_mip,
            input.uv,
            input.lod_bias,
        );
    } else {
        color = textureSampleBias(
            texture_aniso,
            sampler_aniso,
            input.uv,
            input.lod_bias,
        );
    }

    // Reference lighting: diffuse has a 0.65 ambient floor, the 16-exponent
    // specular highlight is scaled by the metalplate texture's alpha channel,
    // and output alpha is forced to 1.
    let n = normalize(input.normal);
    let l = normalize(input.light_vec);
    let v = normalize(input.view_vec);
    let r = reflect(l, n);
    let diffuse = max(dot(n, l), 0.65);
    let specular = pow(max(dot(r, v), 0.0), 16.0) * color.a;

    var output: FragmentOutput;
    output.color = vec4<f32>(diffuse * color.rgb + vec3<f32>(specular), 1.0);
    return output;
}
