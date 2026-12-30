// Text overlay - 3D scene plus a custom bitmap-font overlay.
//
// Port of SaschaWillems/Vulkan `textoverlay`'s four shader files:
//   mesh.vert / mesh.frag  -> mesh_* entry points
//   text.vert / text.frag  -> text_* entry points
//
// One WGSL module holds both pipelines. They share a bind group layout:
//
//   group(0) @binding(0)  uniform camera block (mesh vertex stage)
//   group(0) @binding(1)  sampling font atlas (text fragment stage)
//   group(0) @binding(2)  R8 font atlas texture (text fragment stage)
//
// The mesh pipeline only uses binding 0; the text pipeline only uses bindings
// 1 and 2. Keeping the declarations in one module requires distinct binding
// numbers because WGSL bindings are module-global.

struct Uniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    model_view: mat4x4<f32>, // camera view matrix (reference calls it model)
    light_pos: vec4<f32>,    // world-space light, w = 1
};

@group(0) @binding(0) var<uniform> ubo: Uniforms;
@group(0) @binding(1) var font_sampler: sampler;
@group(0) @binding(2) var font_texture: texture_2d<f32>;

// ---------------------------------------------------------------------------
// Mesh pipeline: lit torus knot
// ---------------------------------------------------------------------------

// Baked glTF vertex: position and normal at locations 0 and 1 (24-byte
// stride). The reference also carried UVs, but neither mesh shader uses them.
struct MeshVertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
};

struct MeshVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) view_vec: vec3<f32>,
    @location(2) light_vec: vec3<f32>,
};

struct MeshFragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) view_vec: vec3<f32>,
    @location(2) light_vec: vec3<f32>,
};

@vertex
fn mesh_vs_main(input: MeshVertexInput) -> MeshVertexOutput {
    var output: MeshVertexOutput;

    let view_position = ubo.model_view * vec4<f32>(input.position, 1.0);

    // The reference computes mat3(transpose(inverse(model))) * normalize(n). The
    // view matrix here is a rigid transform (rotation + translation), so its
    // upper-left 3x3 is orthonormal and is already the inverse-transpose.
    let normal_matrix = mat3x3<f32>(
        ubo.model_view[0].xyz,
        ubo.model_view[1].xyz,
        ubo.model_view[2].xyz,
    );
    output.normal = normal_matrix * normalize(input.normal);

    // Reference quirk preserved: the light position is transformed by the
    // rotation-only 3x3 (`mat3(model) * lightPos.xyz`) rather than by the full
    // view matrix. With light_pos at the world origin this makes the light
    // vector equal to the view vector, matching the upstream image.
    let light_position = normal_matrix * ubo.light_pos.xyz;
    output.light_vec = light_position - view_position.xyz;
    output.view_vec = -view_position.xyz;
    output.position = ubo.projection * view_position;
    return output;
}

@fragment
fn mesh_fs_main(input: MeshFragmentInput) -> @location(0) vec4<f32> {
    let n = normalize(input.normal);
    let l = normalize(input.light_vec);
    let v = normalize(input.view_vec);
    let r = reflect(-l, n);

    let diffuse = max(dot(n, l), 0.0);
    let specular = pow(max(dot(r, v), 0.0), 1.0);
    return vec4<f32>(vec3<f32>(diffuse + specular) * vec3<f32>(0.25), 1.0);
}

// ---------------------------------------------------------------------------
// Text pipeline: one textured quad per glyph
// ---------------------------------------------------------------------------

// Interleaved glyph quad vertex (16-byte stride): NDC position and atlas UV.
struct TextVertexInput {
    @location(0) position: vec2<f32>,
    @location(1) uv: vec2<f32>,
};

struct TextVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

struct TextFragmentInput {
    @location(0) uv: vec2<f32>,
};

@vertex
fn text_vs_main(input: TextVertexInput) -> TextVertexOutput {
    var output: TextVertexOutput;
    output.position = vec4<f32>(input.position, 0.0, 1.0);
    output.uv = input.uv;
    return output;
}

@fragment
fn text_fs_main(input: TextFragmentInput) -> @location(0) vec4<f32> {
    // The font atlas stores coverage in its single red channel. The reference
    // broadcasts it to all four channels; blending then uses it as alpha.
    let coverage = textureSample(font_texture, font_sampler, input.uv).r;
    return vec4<f32>(coverage, coverage, coverage, coverage);
}
