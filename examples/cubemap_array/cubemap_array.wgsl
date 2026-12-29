// Cube Map Array - skybox and reflective object pipelines sampling a
// `texture_cube_array<f32>`.
//
// Both pipelines share one shader module and one bind group:
//   group(0) @binding(0)  uniform Uniforms (projection, view, inverse view,
//                         LOD bias, cube-map index)
//   group(0) @binding(1)  filtering sampler (linear over the full mip chain,
//                         clamp-to-edge)
//   group(0) @binding(2)  texture_cube_array<f32> with three cube maps
//
// WGSL cube-array sampling takes a vec3 direction followed by a separate
// integer array index (GLSL packs both into a vec4). The reference uses
// `textureLod(..., lodBias)` so both entry points use `textureSampleLevel`
// with an explicit LOD from the uniform.
//
// The reference loads its models Y-flipped (Y-down world). This port keeps
// glTF's Y-up geometry, so the texture-space Y flips from the reference are
// undone to keep the cube-array faces upright (skybox: X negated only;
// reflection: Z negated only). For the same reason the fixed view-space light
// is mirrored to (0, +5, 5) so the diffuse/specular lighting matches the
// reference.

// Must match Uniforms in cubemap_array.odin (208 bytes). The two trailing
// padding floats reach the 16-byte uniform block alignment.
struct Uniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    view: mat4x4<f32>,       // camera view matrix (reference ubo.model)
    inv_view: mat4x4<f32>,   // inverse of view (reference ubo.invModel)
    lod_bias: f32,           // explicit LOD passed to textureSampleLevel
    cube_map_index: i32,     // cube map selected inside the array (0..2)
    _pad0: f32,
    _pad1: f32,
};

@group(0) @binding(0) var<uniform> ubo: Uniforms;
@group(0) @binding(1) var cube_sampler: sampler;
@group(0) @binding(2) var cube_texture: texture_cube_array<f32>;

// --- Skybox pipeline --------------------------------------------------------

// Skybox vertex: uses only the cube mesh position (cube.gltf). Matches the
// position attribute of Vertex in cubemap_array.odin (location 0, stride 24).
struct SkyboxVertexInput {
    @location(0) position: vec3<f32>,
};

struct SkyboxVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uvw: vec3<f32>,
};

@vertex
fn vs_skybox(input: SkyboxVertexInput) -> SkyboxVertexOutput {
    var output: SkyboxVertexOutput;
    // Reference skybox.vert uses outUVW = inPos with x/y negated for its
    // Y-down cube mesh. This port's cube is Y-up, so only X is negated.
    output.uvw = vec3<f32>(-input.position.x, input.position.y, input.position.z);

    // Remove translation from the view matrix: mat4(mat3(view)). The cube is
    // rendered around the camera so it fills the background in every direction.
    let view_rotation = mat3x3<f32>(
        ubo.view[0].xyz,
        ubo.view[1].xyz,
        ubo.view[2].xyz,
    );
    output.position = ubo.projection * vec4<f32>(
        view_rotation * input.position,
        1.0,
    );
    return output;
}

struct SkyboxFragmentInput {
    @location(0) uvw: vec3<f32>,
};

struct SkyboxFragmentOutput {
    @location(0) color: vec4<f32>,
};

@fragment
fn fs_skybox(input: SkyboxFragmentInput) -> SkyboxFragmentOutput {
    // Reference skybox.frag samples at explicit LOD `ubo.lodBias`; the layer
    // index is the array index operand to `textureSampleLevel`.
    let color = textureSampleLevel(
        cube_texture,
        cube_sampler,
        input.uvw,
        ubo.cube_map_index,
        ubo.lod_bias,
    );
    var output: SkyboxFragmentOutput;
    output.color = color;
    return output;
}

// --- Reflective object pipeline --------------------------------------------

// Object vertex: world-space position and normal from the baked glTF mesh.
// Matches Vertex in cubemap_array.odin (locations 0 and 1, stride 24).
struct ReflectVertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
};

struct ReflectVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) pos: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) view_vec: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

@vertex
fn vs_reflect(input: ReflectVertexInput) -> ReflectVertexOutput {
    var output: ReflectVertexOutput;
    // Reference reflect.vert transforms by `ubo.model` (the view matrix) and
    // computes lighting in view space with a fixed light at (0, -5, 5). The
    // Y-up equivalent mirrors the light's Y to (0, +5, 5).
    let view_position = ubo.view * vec4<f32>(input.position, 1.0);
    output.position = ubo.projection * view_position;
    output.pos = view_position.xyz;

    // The view matrix is rigid, so its upper-left 3x3 rotates normals.
    let view_rotation = mat3x3<f32>(
        ubo.view[0].xyz,
        ubo.view[1].xyz,
        ubo.view[2].xyz,
    );
    output.normal = view_rotation * input.normal;

    let light_position = vec3<f32>(0.0, 5.0, 5.0);
    output.light_vec = light_position - output.pos;
    output.view_vec = -output.pos;
    return output;
}

struct ReflectFragmentInput {
    @location(0) pos: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) view_vec: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

struct ReflectFragmentOutput {
    @location(0) color: vec4<f32>,
};

@fragment
fn fs_reflect(input: ReflectFragmentInput) -> ReflectFragmentOutput {
    // Reflection vector in view space, rotated to world space by the inverse
    // view matrix (w = 0 ignores translation). The reference then flips Y/Z
    // for its Y-down geometry; with Y-up geometry only Z stays negated.
    let view_position = normalize(input.pos);
    let view_reflection = reflect(view_position, normalize(input.normal));
    let world_reflection = (ubo.inv_view * vec4<f32>(view_reflection, 0.0)).xyz;
    let direction = vec3<f32>(
        world_reflection.x,
        world_reflection.y,
        -world_reflection.z,
    );

    let color = textureSampleLevel(
        cube_texture,
        cube_sampler,
        direction,
        ubo.cube_map_index,
        ubo.lod_bias,
    );

    // Reference lighting: ambient 0.5 * color, Lambert diffuse * color, and a
    // 16-exponent specular highlight scaled by 0.5.
    let n = normalize(input.normal);
    let l = normalize(input.light_vec);
    let v = normalize(input.view_vec);
    let r = reflect(-l, n);
    let ambient = vec3<f32>(0.5) * color.rgb;
    let diffuse = max(dot(n, l), 0.0);
    let specular = pow(max(dot(r, v), 0.0), 16.0) * 0.5;

    var output: ReflectFragmentOutput;
    output.color = vec4<f32>(
        ambient + diffuse * color.rgb + vec3<f32>(specular),
        1.0,
    );
    return output;
}
