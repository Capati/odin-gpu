/*
CPU-based particle system (port of SaschaWillems/Vulkan `particlesystem`).

Four entry points share one module so the example only loads one WGSL file:

  particle_vs_main / particle_fs_main
      Instanced billboard quads for the 512 CPU-updated particles. The
      reference draws `PARTICLE_LIST` point sprites with `gl_PointSize` and
      `gl_PointCoord`; WebGPU has no point-size or point-coordinate builtins,
      so the port emits a screen-facing quad per particle instead. The quad
      size is derived from the same projection formula the reference used for
      `gl_PointSize`, and `PARTICLE_COUNT` particles are drawn in one instanced
      draw (`6` vertices x `512` instances).

  normalmap_vs_main / normalmap_fs_main
      Normal-mapped fireplace environment (floor, logs and base) baked into
      world-space vertices by the Odin loader. The shader preserves the
      reference's tangent-space lighting and its coordinate-space quirks.

Bindings (declared once because WGSL bindings are module-global):

  group(0) @binding(0)  particle uniform buffer   (vertex)
  group(0) @binding(1)  environment uniform buffer (vertex)
  group(0) @binding(2)  particle sampler          (fragment)
  group(0) @binding(3)  smoke particle texture    (fragment)
  group(0) @binding(4)  fire particle texture     (fragment)
  group(0) @binding(5)  environment sampler       (fragment)
  group(0) @binding(6)  floor color map           (fragment)
  group(0) @binding(7)  floor normal map          (fragment)

The reference uses one descriptor set layout with binding 0 (uniform) and
bindings 1/2 (textures) and two descriptor sets with different UBO/texture
types. WGSL has no per-pipeline binding types, so the port gives every
resource its own binding in one shared layout and one bind group. The extra
bindings are unused by each pipeline's shaders and stay valid at all times.
*/

// ---------------------------------------------------------------------------
// Uniform buffers
// ---------------------------------------------------------------------------

/*
Particle uniform block (reference `UniformDataParticles`), 144 bytes:

  projection    mat4x4<f32>  offset   0   (64 bytes)
  modelview     mat4x4<f32>  offset  64   (64 bytes)  camera view matrix
  viewport_dim  vec2<f32>    offset 128   (8 bytes)   framebuffer size in px
  point_size    f32          offset 136   (4 bytes)   reference base size
                                                      (unused; the reference
                                                      hardcodes 8.0 * size)
  padding                    offset 140   (4 bytes)   struct 16-byte alignment
*/
struct Particle_Uniforms {
    projection: mat4x4<f32>,
    modelview: mat4x4<f32>,
    viewport_dim: vec2<f32>,
    point_size: f32,
};

/*
Environment uniform block (reference `UniformDataEnvironment`), 208 bytes:

  projection  mat4x4<f32>  offset   0   (64 bytes)
  model       mat4x4<f32>  offset  64   (64 bytes)  camera view matrix
  normal      mat4x4<f32>  offset 128   (64 bytes)  inverse transpose of view
  light_pos   vec4<f32>    offset 192   (16 bytes)  view-space light position
*/
struct Environment_Uniforms {
    projection: mat4x4<f32>,
    model: mat4x4<f32>,
    normal: mat4x4<f32>,
    light_pos: vec4<f32>,
};

@group(0) @binding(0) var<uniform> particle_ubo: Particle_Uniforms;
@group(0) @binding(1) var<uniform> environment_ubo: Environment_Uniforms;

// Particle textures use linear filtering with mipmaps and clamp-to-edge
// addressing. The reference asks for clamp-to-border transparent black; that
// mode is native-only in WebGPU, so the port clamps to the edge. The smoke
// texture has transparent edges and the fire texture has black RGB at its
// edges, so rotated sprite UVs outside [0, 1] still contribute zero color.
@group(0) @binding(2) var particle_sampler: sampler;
@group(0) @binding(3) var particle_smoke_texture: texture_2d<f32>;
@group(0) @binding(4) var particle_fire_texture: texture_2d<f32>;

// Environment textures use the reference default sampler: repeat wrapping,
// linear filtering and linear mip blending with anisotropy.
@group(0) @binding(5) var environment_sampler: sampler;
@group(0) @binding(6) var floor_color_texture: texture_2d<f32>;
@group(0) @binding(7) var floor_normal_texture: texture_2d<f32>;

// ---------------------------------------------------------------------------
// Particle pipelines
// ---------------------------------------------------------------------------

/*
Per-instance particle vertex data matching the packed `Particle` struct in
particle_system.odin (68-byte stride, `.Instance` step mode):

  location 0  pos       vec4<f32>  offset  0
  location 1  color     vec4<f32>  offset 16
  location 2  alpha     f32        offset 32
  location 3  size      f32        offset 36
  location 4  rotation  f32        offset 40
  location 5  kind      i32        offset 44   0 = flame, 1 = smoke

`vel` (offset 48) and `rotation_speed` (offset 64) are CPU-only simulation
fields in the same buffer and are not bound as vertex attributes.
*/
struct Particle_Vertex_Input {
    @location(0) pos: vec4<f32>,
    @location(1) color: vec4<f32>,
    @location(2) alpha: f32,
    @location(3) size: f32,
    @location(4) rotation: f32,
    @location(5) kind: i32,
};

struct Particle_Vertex_Output {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec4<f32>,
    @location(1) alpha: f32,
    @location(2) @interpolate(flat) kind: i32,
    @location(3) rotation: f32,
    @location(4) uv: vec2<f32>,
};

struct Particle_Fragment_Input {
    @location(0) color: vec4<f32>,
    @location(1) alpha: f32,
    @location(2) @interpolate(flat) kind: i32,
    @location(3) rotation: f32,
    @location(4) uv: vec2<f32>,
};

/*
Six UV corners for the two triangle billboard, wound as two triangles:

    0 --- 2        triangle 1: 0, 1, 2
    | \   |        triangle 2: 2, 1, 3
    1 --- 3

UV (0, 0) is the top-left of the sprite (WebGPU/Vulkan point-coordinate
origin and top-left texture origin), matching `gl_PointCoord` in the
reference. Local quad corner coordinates are recovered from the UV as
`corner = (uv.x * 2 - 1, 1 - uv.y * 2)`, so positive corner Y points up in
clip space.
*/
const QUAD_UV: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(0.0, 0.0),
    vec2<f32>(0.0, 1.0),
    vec2<f32>(1.0, 0.0),
    vec2<f32>(1.0, 0.0),
    vec2<f32>(0.0, 1.0),
    vec2<f32>(1.0, 1.0),
);

/*
Particle vertex stage: expand one per-instance particle into a screen-facing
quad whose size matches the reference `gl_PointSize`.

The reference computes:

    spriteSize      = 8.0 * inSize
    eyePos          = modelview * vec4(inPos.xyz, 1.0)
    projectedCorner = projection * vec4(0.5 * spriteSize, 0.5 * spriteSize, eyePos.z, eyePos.w)
    gl_PointSize    = viewportDim.x * projectedCorner.x / projectedCorner.w

`projectedCorner.x` is the clip-space X offset of half the sprite (it uses
the X row of the projection with a `0.5 * spriteSize` input) and
`projectedCorner.w` is the clip-space W of the particle center, so the
resulting pixel diameter is `pointSize`. A quad that should cover exactly
`pointSize` pixels has half-extents of `pointSize / viewportSize` in NDC;
multiplying by `clipPos.w` converts that offset back to clip space:

    half_ndc = pointSize / viewport_dim
    clipPos.xy += corner.xy * half_ndc * clipPos.w

Using the same formula for `pointSize` preserves the reference's apparent
particle size at every distance and viewport aspect ratio. Depth (`clipPos.z`)
stays at the particle center so the billboards depth-test exactly like the
reference point sprites.
*/
@vertex
fn particle_vs_main(
    input: Particle_Vertex_Input,
    @builtin(vertex_index) vertex_index: u32,
) -> Particle_Vertex_Output {
    var output: Particle_Vertex_Output;

    let uv = QUAD_UV[vertex_index];
    let corner = vec2<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);

    let eye_pos = particle_ubo.modelview * vec4<f32>(input.pos.xyz, 1.0);
    let clip_pos = particle_ubo.projection * eye_pos;

    // Same sprite-size projection as the reference compute for gl_PointSize.
    let sprite_size = 8.0 * input.size;
    let projected_corner = particle_ubo.projection *
        vec4<f32>(0.5 * sprite_size, 0.5 * sprite_size, eye_pos.z, eye_pos.w);
    let point_size =
        particle_ubo.viewport_dim.x * projected_corner.x / projected_corner.w;

    let half_ndc = vec2<f32>(
        point_size / particle_ubo.viewport_dim.x,
        point_size / particle_ubo.viewport_dim.y,
    );

    var position = clip_pos;
    position.x += corner.x * half_ndc.x * clip_pos.w;
    position.y += corner.y * half_ndc.y * clip_pos.w;

    output.position = position;
    output.color = input.color;
    output.alpha = input.alpha;
    output.kind = input.kind;
    output.rotation = input.rotation;
    output.uv = uv;
    return output;
}

/*
Particle fragment stage, preserving the reference `particle.frag` math:

- `alpha` fades in from 0 to 1 and then back down to 0 while `inAlpha` runs
  from 0 to 2: `alpha = select(2 - inAlpha, inAlpha, inAlpha <= 1)`. A
  particle is respawned or converted when its `inAlpha` passes 2.0.
- The sprite UV is rotated around (0.5, 0.5) by the particle's accumulated
  rotation:
      x' = cos * (x - 0.5) + sin * (y - 0.5) + 0.5
      y' = cos * (y - 0.5) - sin * (x - 0.5) + 0.5
- `kind == 0` is a flame: sample the fire texture, color RGB is multiplied
  by the per-particle color and fade alpha, and output alpha is forced to
  0.0. `kind == 1` is smoke: sample the smoke texture, multiply RGB the same
  way, and output alpha is `texture.a * alpha`.
- Both textures are sampled unconditionally so implicit derivatives and mip
  selection stay in uniform control flow; the unused sample is discarded by
  the `select` below. Mipmapping matters because particles are small and
  rotated on screen.

The pipeline blends with premultiplied-alpha state:
  color: src = One, dst = One - SrcAlpha, op = Add
  alpha: src = One, dst = Zero,            op = Add
which is the reference additive-looking smoke/flame blend. Flame output
alpha 0 therefore leaves the destination alpha untouched while adding RGB;
smoke uses its texture alpha for the destination factor.
*/
@fragment
fn particle_fs_main(input: Particle_Fragment_Input) -> @location(0) vec4<f32> {
    let alpha = select(
        2.0 - input.alpha,
        input.alpha,
        input.alpha <= 1.0,
    );

    let rot_center = 0.5;
    let rot_cos = cos(input.rotation);
    let rot_sin = sin(input.rotation);
    let rot_uv = vec2<f32>(
        rot_cos * (input.uv.x - rot_center) +
            rot_sin * (input.uv.y - rot_center) + rot_center,
        rot_cos * (input.uv.y - rot_center) -
            rot_sin * (input.uv.x - rot_center) + rot_center,
    );

    let fire_color = textureSample(particle_fire_texture, particle_sampler, rot_uv);
    let smoke_color = textureSample(particle_smoke_texture, particle_sampler, rot_uv);

    let is_flame = input.kind == 0;
    let tex_color = select(smoke_color, fire_color, is_flame);
    let out_alpha = select(smoke_color.a * alpha, 0.0, is_flame);
    let rgb = tex_color.rgb * input.color.rgb * alpha;
    return vec4<f32>(rgb, out_alpha);
}

// ---------------------------------------------------------------------------
// Environment (normal-mapped fireplace) pipeline
// ---------------------------------------------------------------------------

/*
World-space baked environment vertex, 48-byte stride (`.Vertex` step mode):

  location 0  position  vec3<f32>  offset  0
  location 1  uv        vec2<f32>  offset 12
  location 2  normal    vec3<f32>  offset 20
  location 3  tangent   vec4<f32>  offset 32   xyz direction, w handedness

The Odin loader applies each glTF node's world transform to positions and
normals, leaves UVs as authored and leaves tangent xyz/w in the source asset's
local space to match the reference loader's `PreTransformVertices` behavior
(that loader transforms positions/normals but not tangents).
*/
struct Environment_Vertex_Input {
    @location(0) position: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) normal: vec3<f32>,
    @location(3) tangent: vec4<f32>,
};

struct Environment_Vertex_Output {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) light_vec: vec3<f32>,
    @location(2) light_vec_b: vec3<f32>,
    @location(3) light_dir: vec3<f32>,
    @location(4) view_vec: vec3<f32>,
};

struct Environment_Fragment_Input {
    @location(0) uv: vec2<f32>,
    @location(1) light_vec: vec3<f32>,
    @location(2) light_vec_b: vec3<f32>,
    @location(3) light_dir: vec3<f32>,
    @location(4) view_vec: vec3<f32>,
};

/*
Normal-map vertex stage (port of `normalmap.vert`).

Preserved reference computations and quirks:

  vertex_position = (environment_ubo.model * vec4(inPos, 1)).xyz
      `model` is the camera view matrix in the reference.
  light_dir = normalize(lightPos.xyz - vertex_position)
      Computed and passed through, though the reference fragment never uses it.
  bi_tangent = cross(inNormal, inTangent.xyz)
  tbn columns = mat3(normal) * tangent, mat3(normal) * bitangent,
                mat3(normal) * normal
      `normal` is the inverse transpose of the camera view matrix.
  light_vec = vec3(lightPos.xyz - vertex_position) * tbnMatrix
      The GLSL row-vector multiply gives a vector whose components are the
      dot products of the view-space light vector with each TBN column.
  light_vec_b = (dot(tangent, lightDist), dot(bitangent, lightDist),
                 dot(normal, lightDist))
      where lightDist = lightPos.xyz - inPos uses the raw baked vertex
      position (view-space light minus world-space position, a reference
      quirk).
  view_vec = (dot(tangent, inPos), dot(bitangent, inPos), dot(normal, inPos))
      Uses the raw baked vertex position as well.
  uv = inUV
  clip_position = projection * model * vec4(inPos, 1)

Keeping these formulas exact preserves the reference's floor and log lighting,
including the bright orange specular highlight near the fire.
*/
@vertex
fn normalmap_vs_main(input: Environment_Vertex_Input) -> Environment_Vertex_Output {
    var output: Environment_Vertex_Output;

    let vertex_position =
        (environment_ubo.model * vec4<f32>(input.position, 1.0)).xyz;
    let light_dir = normalize(environment_ubo.light_pos.xyz - vertex_position);

    let bi_tangent = cross(input.normal, input.tangent.xyz);

    let t0 = (environment_ubo.normal * vec4<f32>(input.tangent.xyz, 0.0)).xyz;
    let t1 = (environment_ubo.normal * vec4<f32>(bi_tangent, 0.0)).xyz;
    let t2 = (environment_ubo.normal * vec4<f32>(input.normal, 0.0)).xyz;

    let to_light = environment_ubo.light_pos.xyz - vertex_position;
    let light_vec = vec3<f32>(
        dot(to_light, t0),
        dot(to_light, t1),
        dot(to_light, t2),
    );

    let light_dist = environment_ubo.light_pos.xyz - input.position;
    let light_vec_b = vec3<f32>(
        dot(input.tangent.xyz, light_dist),
        dot(bi_tangent, light_dist),
        dot(input.normal, light_dist),
    );

    let view_vec = vec3<f32>(
        dot(input.tangent.xyz, input.position),
        dot(bi_tangent, input.position),
        dot(input.normal, input.position),
    );

    output.position = environment_ubo.projection * environment_ubo.model *
        vec4<f32>(input.position, 1.0);
    output.uv = input.uv;
    output.light_vec = light_vec;
    output.light_vec_b = light_vec_b;
    output.light_dir = light_dir;
    output.view_vec = view_vec;
    return output;
}

/*
Normal-map fragment stage (port of `normalmap.frag`).

Lighting constants from the reference:
  light_radius    = 45.0
  ambient         = 0.25
  specular_color  = (0.85, 0.5, 0.0)

Sample the color map and decode the normal map from [0, 1] RGB to [-1, 1]:

    rgb    = texture(color_map, uv).rgb
    normal = normalize((texture(normal_map, uv).rgb - 0.5) * 2.0)

The light vector in tangent space comes from `light_vec_b` (the reference's
`inLightVecB`):

    dist_sqr = dot(light_vec_b, light_vec_b)
    l_vec    = light_vec_b * inverseSqrt(dist_sqr)

Distance attenuation falls off linearly to `ambient` over `light_radius`:

    atten = max(clamp(1 - (1 / 45) * sqrt(dist_sqr), 0, 1), 0.25)

Diffuse is `clamp(dot(l_vec, normal), 0, 1)`. Specular uses the Blinn-like
reflection from the normalized negated `light_vec` (`inLightVec`) with the
normalized `view_vec` (`inViewVec`), exponent 4:

    light       = normalize(-light_vec)
    view        = normalize(view_vec)
    reflect_dir = reflect(-light, normal)
    specular    = pow(max(dot(view, reflect_dir), 0), 4)

Final color applies attenuation to color, diffuse and specular:

    rgb_out = (rgb * atten + (diffuse * rgb + 0.5 * specular * specular_color))
              * atten

The result is opaque (`alpha = 1.0`), matching the reference. The orange
specular term produces the warm highlight on the grass floor around the fire
as the view-space light orbits at `2 * pi * timer` in the uniform update.
*/
@fragment
fn normalmap_fs_main(input: Environment_Fragment_Input) -> @location(0) vec4<f32> {
    const LIGHT_RADIUS: f32 = 45.0;
    let specular_color = vec3<f32>(0.85, 0.5, 0.0);
    let inv_radius = 1.0 / LIGHT_RADIUS;
    let ambient = 0.25;

    let rgb = textureSample(floor_color_texture, environment_sampler, input.uv).rgb;
    let normal = normalize(
        (textureSample(floor_normal_texture, environment_sampler, input.uv).rgb -
            vec3<f32>(0.5)) * 2.0,
    );

    let dist_sqr = dot(input.light_vec_b, input.light_vec_b);
    let l_vec = input.light_vec_b * inverseSqrt(dist_sqr);
    let atten = max(clamp(1.0 - inv_radius * sqrt(dist_sqr), 0.0, 1.0), ambient);
    let diffuse = clamp(dot(l_vec, normal), 0.0, 1.0);

    let light = normalize(-input.light_vec);
    let view = normalize(input.view_vec);
    let reflect_dir = reflect(-light, normal);
    let specular = pow(max(dot(view, reflect_dir), 0.0), 4.0);

    let color = (rgb * atten +
        (diffuse * rgb + 0.5 * specular * specular_color)) * atten;
    return vec4<f32>(color, 1.0);
}
