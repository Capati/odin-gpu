/*
Deferred shading shader module (port of SaschaWillems/Vulkan `deferred`).

The example renders the scene into a three-attachment G-buffer in one pass and
then combines the attachments in a fullscreen composition pass:

  mrt_vs_main / mrt_fs_main
      Geometry pass outputting three color attachments:
        @location(0) world-space position (RGBA16_Float)
        @location(1) world-space normal   (RGBA16_Float)
        @location(2) albedo + specular    (RGBA8_Unorm, alpha = specular mask)
      The reference uses two shader files (`mrt.vert` / `mrt.frag`) and a
      fullscreen pair (`deferred.vert` / `deferred.frag`); this port keeps both
      pairs as four entry points in one WGSL module.

  deferred_vs_main / deferred_fs_main
      Fullscreen composition pass. Reads the G-buffer, evaluates six point
      lights with diffuse plus Blinn-style specular from albedo alpha, and can
      display any individual G-buffer channel for debugging.

Bindings (declared once because WGSL bindings are module-global):

  Scene pass layout (bindings 0..3):
    group(0) @binding(0)  OffscreenUniforms      (vertex)
    group(0) @binding(1)  material texture sampler (fragment)
    group(0) @binding(2)  material color texture   (fragment)
    group(0) @binding(3)  material normal texture  (fragment)

  Composition pass layout (bindings 4..8):
    group(0) @binding(4)  CompositionUniforms    (fragment)
    group(0) @binding(5)  G-buffer sampler       (fragment)
    group(0) @binding(6)  G-buffer position      (fragment)
    group(0) @binding(7)  G-buffer normal        (fragment)
    group(0) @binding(8)  G-buffer albedo        (fragment)

The reference uses one descriptor set layout with binding 0 uniform, bindings
1/2/3 sampled textures and binding 4 composition uniform, and three descriptor
sets (model, floor, composition). WGSL cannot declare different uniform types
at the same binding, so the port gives the composition pass its own bind group
layout with bindings 4..8. The model and floor passes share the scene layout
and differ only in which material textures are bound.
*/

// ---------------------------------------------------------------------------
// Uniform buffers
// ---------------------------------------------------------------------------

/*
Offscreen uniform block matching `UniformDataOffscreen`, 240 bytes:

  projection      mat4x4<f32>          offset   0   (64 bytes)
  model           mat4x4<f32>          offset  64   (64 bytes) identity
  view            mat4x4<f32>          offset 128   (64 bytes) camera view
  instance_pos    array<vec4<f32>, 3>  offset 192   (48 bytes) instance offsets

`instance_pos` is indexed by `@builtin(instance_index)` in `mrt_vs_main`; the
reference draws the armor model three times with offsets
(0,0,0), (-4,0,-4) and (4,0,-4) while the floor uses instance 0.
*/
struct OffscreenUniforms {
    projection: mat4x4<f32>,
    model: mat4x4<f32>,
    view: mat4x4<f32>,
    instance_pos: array<vec4<f32>, 3>,
};

/*
Composition light matching the reference `Light` struct, 32 bytes:

  position  vec4<f32>  offset  0   (16 bytes) world-space position, w = 0
  color     vec3<f32>  offset 16   (12 bytes) linear RGB intensity
  radius    f32        offset 28   (4 bytes)  attenuation numerator/radius
*/
struct Light {
    position: vec4<f32>,
    color: vec3<f32>,
    radius: f32,
};

/*
Composition uniform block matching `UniformDataComposition`, 224 bytes:

  lights                array<Light, 6>  offset   0   (192 bytes)
  view_pos              vec4<f32>        offset 192   (16 bytes) camera eye
  debug_display_target  i32              offset 208   (4 bytes)
  implicit padding                       offset 212   (12 bytes)

`debug_display_target` selects the debug view: 0 final composition, 1 position,
2 normals, 3 albedo, 4 specular (albedo alpha replicated to RGB).
*/
struct CompositionUniforms {
    lights: array<Light, 6>,
    view_pos: vec4<f32>,
    debug_display_target: i32,
};

@group(0) @binding(0) var<uniform> offscreen_ubo: OffscreenUniforms;
@group(0) @binding(1) var material_sampler: sampler;
@group(0) @binding(2) var material_color_texture: texture_2d<f32>;
@group(0) @binding(3) var material_normal_texture: texture_2d<f32>;

@group(0) @binding(4) var<uniform> composition_ubo: CompositionUniforms;
@group(0) @binding(5) var gbuffer_sampler: sampler;
@group(0) @binding(6) var gbuffer_position_texture: texture_2d<f32>;
@group(0) @binding(7) var gbuffer_normal_texture: texture_2d<f32>;
@group(0) @binding(8) var gbuffer_albedo_texture: texture_2d<f32>;

// ---------------------------------------------------------------------------
// G-buffer (offscreen MRT) pipeline
// ---------------------------------------------------------------------------

/*
Baked world-space scene vertex matching `Scene_Vertex` in deferred.odin
(48-byte stride, `.Vertex` step mode):

  location 0  position  vec4<f32>  offset  0   (xyz + w = 1)
  location 1  uv        vec2<f32>  offset 16
  location 2  normal    vec3<f32>  offset 24
  location 3  tangent   vec3<f32>  offset 36

The reference glTF vertex also carries a vertex color component, but
`mrt.frag` never reads it (albedo comes entirely from the color map), so the
port drops it from the baked vertex layout. The reference loader leaves
tangents untransformed when baking node transforms, so the port bakes raw
tangent xyz alongside world-space positions/normals.
*/
struct SceneVertexInput {
    @location(0) position: vec4<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) normal: vec3<f32>,
    @location(3) tangent: vec3<f32>,
};

struct MrtVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) world_pos: vec3<f32>,
    @location(3) tangent: vec3<f32>,
};

struct MrtFragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) world_pos: vec3<f32>,
    @location(3) tangent: vec3<f32>,
};

struct GBufferOutput {
    @location(0) position: vec4<f32>,
    @location(1) normal: vec4<f32>,
    @location(2) albedo: vec4<f32>,
};

/*
G-buffer vertex stage (port of `mrt.vert`).

Reference formulas:

    tmpPos       = inPos + instancePos[gl_InstanceIndex]
    gl_Position  = projection * view * model * tmpPos
    outUV        = inUV
    outWorldPos  = vec3(model * tmpPos)
    mNormal      = transpose(inverse(mat3(model)))
    outNormal    = mNormal * normalize(inNormal)
    outTangent   = mNormal * normalize(inTangent)
    outColor     = inColor          (unused by the fragment stage; omitted)

`model` is always the identity matrix in this sample, so the normal matrix is
also identity; the port multiplies the normalized normal/tangent by the model
upper-left 3x3 (a no-op for identity) and leaves the reference's true
inverse-transpose normal matrix unnecessary. The baked inputs are in the
port's Y-up world (reference bakes positions/normals with `FlipY`, leaving
tangents raw).

Instance offsets are applied before the model transform, matching the
reference; the floor mesh is drawn with instance index 0 so it receives the
zero offset.
*/
@vertex
fn mrt_vs_main(
    input: SceneVertexInput,
    @builtin(instance_index) instance_index: u32,
) -> MrtVertexOutput {
    var output: MrtVertexOutput;

    let instance_pos = offscreen_ubo.instance_pos[instance_index];
    let tmp_pos = input.position + instance_pos;

    output.position =
        offscreen_ubo.projection * offscreen_ubo.view * offscreen_ubo.model * tmp_pos;
    output.uv = input.uv;

    // World-space position (`model` is identity in this sample).
    output.world_pos = (offscreen_ubo.model * tmp_pos).xyz;

    // World-space normal and tangent. Model is identity, so this is equivalent
    // to the reference `inverse(transpose(mat3(model))) * normalize(...)`.
    let world_normal = (offscreen_ubo.model *
        vec4<f32>(normalize(input.normal), 0.0)).xyz;
    let world_tangent = (offscreen_ubo.model *
        vec4<f32>(normalize(input.tangent), 0.0)).xyz;
    output.normal = world_normal;
    output.tangent = world_tangent;
    return output;
}

/*
G-buffer fragment stage (port of `mrt.frag`) writing three MRT targets.

  outPosition = vec4(inWorldPos, 1.0)
  outAlbedo   = texture(colorMap, inUV)  (RGB albedo, alpha = specular mask)

Normal mapping:
  Reference:
    N = normalize(inNormal), T = normalize(inTangent), B = cross(N, T)
    TBN = mat3(T, B, N)
    tnorm = normalize(TBN * normalize(normalMap.xyz * 2 - 1))
    outNormal = vec4(tnorm, 1)

Y-up adaptation detail: the reference loads the models with `FlipY`, which
negates vertex normals (N_ref = mirrorY(N_port)) but not tangents. Its G-buffer
normal is therefore built from `mirrorY(N_port)` and the unflipped tangent.
To reproduce that exact G-buffer in the port's Y-up world (and keep all light
dot products invariant under the world-space Y mirror), the fragment stage
reconstructs the reference TBN with the reflected normal, evaluates the
normal-map transform there, and reflects the resulting normal back into the
port world. For the floor's up-facing normal this flips the normal-map green
channel consistently with the reference image.
*/
@fragment
fn mrt_fs_main(input: MrtFragmentInput) -> GBufferOutput {
    var output: GBufferOutput;

    output.position = vec4<f32>(input.world_pos, 1.0);

    // Reconstruct the reference (flipped-Y) TBN.
    let n_raw = normalize(input.normal);
    let ref_normal = vec3<f32>(n_raw.x, -n_raw.y, n_raw.z);
    let ref_tangent = normalize(input.tangent);
    let ref_bitangent = cross(ref_normal, ref_tangent);
    let tbn = mat3x3<f32>(ref_tangent, ref_bitangent, ref_normal);

    let normal_sample = textureSample(
        material_normal_texture,
        material_sampler,
        input.uv,
    ).xyz;
    let tangent_normal = normalize(normal_sample * 2.0 - vec3<f32>(1.0));
    let gbuffer_normal_ref = normalize(tbn * tangent_normal);

    // Reflect the reference normal back into the port's Y-up world.
    output.normal = vec4<f32>(
        gbuffer_normal_ref.x,
        -gbuffer_normal_ref.y,
        gbuffer_normal_ref.z,
        1.0,
    );

    // Albedo map RGB; alpha carries the per-texel specular mask used by the
    // composition stage (debug target 4 displays `albedo.aaa`).
    output.albedo = textureSample(material_color_texture, material_sampler, input.uv);
    return output;
}

// ---------------------------------------------------------------------------
// Fullscreen composition pipeline
// ---------------------------------------------------------------------------

struct FullscreenVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

struct DeferredFragmentInput {
    @location(0) uv: vec2<f32>,
};

/*
Fullscreen triangle (port of `deferred.vert`).

Reference:
    outUV = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2)
    gl_Position = vec4(outUV * 2 - 1, 0, 1)

The port flips clip-space Y (`1 - uv.y * 2`) so uv.y = 0 is the top of the
screen and samples row 0 of the G-buffer textures, matching the Y-up NDC and
top-left texture convention used by every port example. The triangle covers
the entire viewport with three vertices and no vertex buffer.
*/
@vertex
fn deferred_vs_main(
    @builtin(vertex_index) vertex_index: u32,
) -> FullscreenVertexOutput {
    var output: FullscreenVertexOutput;
    let uv = vec2<f32>(
        f32((vertex_index << 1u) & 2u),
        f32(vertex_index & 2u),
    );
    output.uv = uv;
    output.position = vec4<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    return output;
}

/*
Composition fragment stage (port of `deferred.frag`).

1. Read the three G-buffer attachments with the nearest/clamp sampler:
     frag_pos = position.rgb
     normal   = normal.rgb
     albedo   = albedo (rgb = surface color, a = specular mask)

2. Debug display: when `debug_display_target > 0`, return one channel with
   alpha 1.0:
     1 position.rgb, 2 normal.rgb, 3 albedo.rgb, 4 albedo.aaa (specular).
   (The reference uses a switch; the port writes the equivalent if/else chain.)

3. Lighting composition (reference constants):
     ambient = 0.0, lightCount = 6
     frag_color = albedo.rgb * 0.0
   For each of the six lights:
     L      = normalize(light.position.xyz - frag_pos)
     dist   = length(light.position.xyz - frag_pos)
     V      = normalize(view_pos.xyz - frag_pos)
     atten  = light.radius / (pow(dist, 2.0) + 1.0)
     N      = normalize(normal)
     diffuse  = light.color * albedo.rgb * max(0, dot(N, L)) * atten
     R        = reflect(-L, N)
     specular = light.color * albedo.a * pow(max(0, dot(R, V)), 16) * atten
     frag_color += diffuse + specular

   The reference's distance/radius early-out is commented out; the port keeps
   the same always-lit attenuation formula. Output is opaque alpha 1.0.

   Lights are in world space and their Y coordinates are mirrored with the
   port's Y-up world (see deferred.odin); positions, view position and normals
   all live in the same space, so diffuse/specular dot products match the
   reference lighting layout. The lights animate in the uniform update; the
   composition shader itself is static.
*/
@fragment
fn deferred_fs_main(input: DeferredFragmentInput) -> @location(0) vec4<f32> {
    let gbuffer_pos = textureSample(
        gbuffer_position_texture,
        gbuffer_sampler,
        input.uv,
    ).rgb;
    let gbuffer_normal = textureSample(
        gbuffer_normal_texture,
        gbuffer_sampler,
        input.uv,
    ).rgb;
    let gbuffer_albedo = textureSample(
        gbuffer_albedo_texture,
        gbuffer_sampler,
        input.uv,
    );

    // Debug channel display (reference `switch (displayDebugTarget)`).
    let debug_target = composition_ubo.debug_display_target;
    if debug_target > 0 {
        var debug_color = vec3<f32>(0.0, 0.0, 0.0);
        if debug_target == 1 {
            debug_color = gbuffer_pos;
        } else if debug_target == 2 {
            debug_color = gbuffer_normal;
        } else if debug_target == 3 {
            debug_color = gbuffer_albedo.rgb;
        } else if debug_target == 4 {
            debug_color = gbuffer_albedo.aaa;
        }
        return vec4<f32>(debug_color, 1.0);
    }

    // Final deferred composition: six point lights, no ambient.
    let ambient: f32 = 0.0;
    var frag_color = gbuffer_albedo.rgb * ambient;

    let view_dir = normalize(composition_ubo.view_pos.xyz - gbuffer_pos);
    let n = normalize(gbuffer_normal);

    for (var i: i32 = 0; i < 6; i += 1) {
        let light = composition_ubo.lights[i];

        // Vector from fragment to light and distance.
        let light_offset = light.position.xyz - gbuffer_pos;
        let dist = length(light_offset);
        let l = normalize(light_offset);

        // Reference attenuation: radius / (dist^2 + 1).
        let atten = light.radius / (pow(dist, 2.0) + 1.0);

        // Lambert diffuse.
        let n_dot_l = max(0.0, dot(n, l));
        let diffuse = light.color * gbuffer_albedo.rgb * n_dot_l * atten;

        // Specular: albedo alpha is the specular mask, exponent 16.
        let r = reflect(-l, n);
        let n_dot_r = max(0.0, dot(r, view_dir));
        let specular =
            light.color * gbuffer_albedo.a * pow(n_dot_r, 16.0) * atten;

        frag_color += diffuse + specular;
    }

    return vec4<f32>(frag_color, 1.0);
}
