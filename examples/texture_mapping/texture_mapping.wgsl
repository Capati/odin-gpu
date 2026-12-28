// Texture Mapping - loads a mipmapped 512x512 metal plate texture and displays
// it on a lit quad.
//
// Bind group layout:
//   group(0) @binding(0)  uniform FrameUniforms (projection, view, viewPos,
//                         lodBias and padding)
//   group(0) @binding(1)  linear mipmap/repeat sampler
//   group(0) @binding(2)  texture_2d<f32>
//
// The fragment shader applies the LOD bias supplied through the uniform to
// `textureSampleBias`, which selects a coarser mip level when the ImGui slider
// is raised. Lighting uses the reference sample's view-space shading path.

// Must match Frame_Uniforms in texture_mapping.odin (160 bytes). The explicit
// padding packs the trailing f32 lod bias to a 16-byte uniform block boundary.
struct FrameUniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    model_view: mat4x4<f32>, // camera view matrix (reference ubo.model)
    view_pos: vec4<f32>,     // world-space camera eye position from the reference
    lod_bias: f32,           // mip LOD bias from the ImGui slider
    _pad0: f32,
    _pad1: f32,
    _pad2: f32,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;
@group(0) @binding(1) var color_sampler: sampler;
@group(0) @binding(2) var color_texture: texture_2d<f32>;

// Quad vertex: world-space position, texture coordinate and normal. Matches
// Vertex in texture_mapping.odin (locations 0, 1, 2; 32-byte stride).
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
    output.uv = input.uv;
    output.lod_bias = frame.lod_bias;

    // The quad is already in world space; the reference passes the camera view
    // matrix as `ubo.model` and transforms positions/normals into view space.
    let view_position = frame.model_view * vec4<f32>(input.position, 1.0);
    output.position = frame.projection * view_position;

    // The view matrix is a rigid rotation plus translation, so its upper-left
    // 3x3 is orthonormal and can rotate normals directly. The reference uses
    // mat3(inverse(transpose(ubo.model))), which gives the same result here.
    let rotation = mat3x3<f32>(
        frame.model_view[0].xyz,
        frame.model_view[1].xyz,
        frame.model_view[2].xyz,
    );
    output.normal = rotation * input.normal;

    // The reference places a point light at the view-space origin
    // (mat3(view) * vec3(0.0)), so the light vector is simply -view_position.
    // The view vector keeps the reference's mixed viewPos - view-space pos
    // formula to reproduce the sample's shading look.
    let light_position = rotation * vec3<f32>(0.0);
    output.light_vec = light_position - view_position.xyz;
    output.view_vec = frame.view_pos.xyz - view_position.xyz;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // Sample with an explicit LOD bias: 0 selects the base mip, positive values
    // blur toward coarser mip levels, matching the reference GLSL
    // `texture(samplerColor, inUV, inLodBias)` call.
    let color = textureSampleBias(
        color_texture,
        color_sampler,
        input.uv,
        input.lod_bias,
    );

    // Reference lighting: white Lambert diffuse plus a 16-exponent specular
    // highlight scaled by the texture's alpha channel. Output alpha is forced
    // to 1, so the quad stays opaque even where the metal plate texture has
    // transparent or translucent texels.
    let n = normalize(input.normal);
    let l = normalize(input.light_vec);
    let v = normalize(input.view_vec);
    let r = reflect(-l, n);
    let diffuse = max(dot(n, l), 0.0);
    let specular = pow(max(dot(r, v), 0.0), 16.0) * color.a;

    var output: FragmentOutput;
    output.color = vec4<f32>(vec3<f32>(diffuse) * color.rgb + vec3<f32>(specular), 1.0);
    return output;
}
