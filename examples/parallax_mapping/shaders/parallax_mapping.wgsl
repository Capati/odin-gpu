/*
Parallax mapping shader module (port of SaschaWillems/Vulkan `parallaxmapping`).

Renders one scaled plane (`plane.gltf`, model scale 0.2) with a rock color map
and a combined normal + height map whose alpha channel stores height. The
fragment stage supports five modes from the reference sample:

  0 Color only
  1 Normal mapping
  2 Parallax mapping
  3 Steep parallax mapping
  4 Parallax occlusion mapping

Bindings (declared once because WGSL bindings are module-global):

  group(0) @binding(0)  Vertex_Uniforms    (vertex)
  group(0) @binding(1)  material sampler   (fragment)
  group(0) @binding(2)  color map texture  (fragment)
  group(0) @binding(3)  normal + height map texture (fragment)
  group(0) @binding(4)  Fragment_Uniforms  (fragment)

The reference uses reflection of the light, camera and fragment positions into
tangent space in the vertex shader. This port also adapts the reference's
flipped-Y world to the framework's Y-up world: world vectors are converted back
to the reference's Y-down space before the reference TBN basis is applied, so
normal-map sampling and lighting match the reference image while the camera can
orbit the scene in standard Y-up space. See `parallax_vs_main` for details.

Intentional divergence from the reference shader: the fixed 48-layer march
shows horizontal terracing and swimming at grazing angles or close camera
views. The port scales the layer count up with grazing angle (capped at 128
for low-end GPUs), stops marching as soon as the ray leaves the UV range, and
refines parallax occlusion mapping with a binary search between the bracketing
layers.
*/

// ---------------------------------------------------------------------------
// Uniform buffers
// ---------------------------------------------------------------------------

/*
Vertex uniform block matching `UniformDataVertexShader`, 224 bytes:

  projection  mat4x4<f32>  offset   0   (64 bytes)
  view        mat4x4<f32>  offset  64   (64 bytes)
  model       mat4x4<f32>  offset 128   (64 bytes)  uniform scale 0.2
  light_pos   vec4<f32>    offset 192   (16 bytes)  port Y-up light, y = 2
  camera_pos  vec4<f32>    offset 208   (16 bytes)  port orbit eye
*/
struct Vertex_Uniforms {
    projection: mat4x4<f32>,
    view: mat4x4<f32>,
    model: mat4x4<f32>,
    light_pos: vec4<f32>,
    camera_pos: vec4<f32>,
};

/*
Fragment uniform block matching `UniformDataFragmentShader`, 16 bytes:

  height_scale    f32  offset  0  default 0.1
  parallax_bias   f32  offset  4  default -0.02
  num_layers      f32  offset  8  default 48.0
  mapping_mode    i32  offset 12  0..4
*/
struct Fragment_Uniforms {
    height_scale: f32,
    parallax_bias: f32,
    num_layers: f32,
    mapping_mode: i32,
};

@group(0) @binding(0) var<uniform> vertex_ubo: Vertex_Uniforms;
@group(0) @binding(1) var material_sampler: sampler;
@group(0) @binding(2) var color_map: texture_2d<f32>;
@group(0) @binding(3) var normal_height_map: texture_2d<f32>;
@group(0) @binding(4) var<uniform> fragment_ubo: Fragment_Uniforms;

// ---------------------------------------------------------------------------
// Vertex stage
// ---------------------------------------------------------------------------

/*
Baked plane vertex matching `Vertex` in parallax_mapping.odin (44-byte stride,
`.Vertex` step mode):

  location 0  position  vec3<f32>  offset  0
  location 1  uv        vec2<f32>  offset 12
  location 2  normal    vec3<f32>  offset 20
  location 3  tangent   vec3<f32>  offset 32

The reference shader also declares tangent as vec3 (the glTF tangent w is
unused).
*/
struct Vertex_Input {
    @location(0) position: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) normal: vec3<f32>,
    @location(3) tangent: vec3<f32>,
};

struct Vertex_Output {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) tangent_light_pos: vec3<f32>,
    @location(2) tangent_view_pos: vec3<f32>,
    @location(3) tangent_frag_pos: vec3<f32>,
};

// Mirrors a Y-up port vector into the reference's flipped-Y world.
fn mirror_y(v: vec3<f32>) -> vec3<f32> {
    return vec3<f32>(v.x, -v.y, v.z);
}

/*
Vertex stage (port of `parallax.vert`).

Reference formulas:

    gl_Position       = projection * view * model * vec4(inPos, 1)
    outUV             = inUV
    N                 = normalize(mat3(model) * inNormal)
    T                 = normalize(mat3(model) * inTangent.xyz)
    B                 = normalize(cross(N, T))
    TBN               = transpose(mat3(T, B, N))
    outTangentFragPos = TBN * vec3(model * vec4(inPos, 1))
    outTangentLightPos = TBN * lightPos.xyz
    outTangentViewPos  = TBN * cameraPos.xyz

The reference loader flips Y on the glTF positions and normals (but not on
tangents), and the reference camera/light live in that flipped-Y world. This
port keeps geometry in Y-up space, so it reconstructs the reference TBN from
the mirrored normal and the raw tangent, and converts the world light, camera
and fragment vectors with `mirror_y` before applying the TBN dot products:

    ref_n = mirror_y(normalize(model3 * normal))
    ref_t = normalize(model3 * tangent)   // tangents were not flipped upstream
    ref_b = normalize(cross(ref_n, ref_t))

    tangent(v) = vec3(dot(ref_t, v), dot(ref_b, v), dot(ref_n, v))
    light/camera/fragment vectors are mirrored with `mirror_y` first

This reproduces the reference tangent-space light/view/fragment positions while
letting the port's orbit camera move around the scene in standard Y-up space.
*/
@vertex
fn parallax_vs_main(input: Vertex_Input) -> Vertex_Output {
    var output: Vertex_Output;

    let model3 = mat3x3<f32>(
        vertex_ubo.model[0].xyz,
        vertex_ubo.model[1].xyz,
        vertex_ubo.model[2].xyz,
    );

    let port_frag =
        (vertex_ubo.model * vec4<f32>(input.position, 1.0)).xyz;
    let port_normal = normalize(model3 * input.normal);
    let port_tangent = normalize(model3 * input.tangent);

    // Reconstruct the reference flipped-Y TBN basis.
    let ref_normal = mirror_y(port_normal);
    let ref_tangent = port_tangent;
    let ref_bitangent = normalize(cross(ref_normal, ref_tangent));

    let ref_frag = mirror_y(port_frag);
    let ref_light = mirror_y(vertex_ubo.light_pos.xyz);
    let ref_view = mirror_y(vertex_ubo.camera_pos.xyz);

    output.position =
        vertex_ubo.projection * vertex_ubo.view * vertex_ubo.model *
        vec4<f32>(input.position, 1.0);
    output.uv = input.uv;
    output.tangent_frag_pos = vec3<f32>(
        dot(ref_tangent, ref_frag),
        dot(ref_bitangent, ref_frag),
        dot(ref_normal, ref_frag),
    );
    output.tangent_light_pos = vec3<f32>(
        dot(ref_tangent, ref_light),
        dot(ref_bitangent, ref_light),
        dot(ref_normal, ref_light),
    );
    output.tangent_view_pos = vec3<f32>(
        dot(ref_tangent, ref_view),
        dot(ref_bitangent, ref_view),
        dot(ref_normal, ref_view),
    );
    return output;
}

// ---------------------------------------------------------------------------
// Fragment stage
// ---------------------------------------------------------------------------

struct Fragment_Input {
    @location(0) uv: vec2<f32>,
    @location(1) tangent_light_pos: vec3<f32>,
    @location(2) tangent_view_pos: vec3<f32>,
    @location(3) tangent_frag_pos: vec3<f32>,
};

// Adaptive-march limits (intentional quality/performance tradeoff over the
// reference's fixed 48-layer march).
const ADAPTIVE_LAYER_SCALE: f32 = 2.0;
const MAX_LAYER_COUNT: i32 = 128;
const REFINE_STEPS: i32 = 4;
const MIN_VIEW_Z: f32 = 0.05;

// Height is stored as `1 - alpha` in the normal + height map.
fn sample_height(uv: vec2<f32>) -> f32 {
    return 1.0 - textureSampleLevel(
        normal_height_map,
        material_sampler,
        uv,
        0.0,
    ).a;
}

// Keeps the ray-march denominator away from zero at grazing angles while
// preserving the sign when the orbit camera views the plane from below.
fn safe_view_z(view_dir: vec3<f32>) -> f32 {
    let z = view_dir.z;
    if abs(z) < MIN_VIEW_Z {
        return select(-MIN_VIEW_Z, MIN_VIEW_Z, z >= 0.0);
    }
    return z;
}

// Scales the march layer count up at grazing angles so each UV step remains
// small, capped at 128 layers for a predictable low-end-GPU worst case.
fn adaptive_layer_count(view_dir: vec3<f32>) -> i32 {
    let base = max(1, i32(fragment_ubo.num_layers));
    let grazing = 1.0 - clamp(abs(view_dir.z), 0.0, 1.0);
    let scaled = f32(base) * (1.0 + ADAPTIVE_LAYER_SCALE * grazing);
    return clamp(i32(ceil(scaled)), 1, MAX_LAYER_COUNT);
}

// True when the displaced UV is outside the `[0, 1]` range and will be
// discarded by the fragment stage.
fn uv_outside_texture(uv: vec2<f32>) -> bool {
    return uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0;
}

/*
Basic parallax mapping:
  height = 1 - alpha
  offset = viewDir.xy * (height * heightScale * 0.5 + parallaxBias)
           / safeViewDir.z
  uv' = uv - offset

`heightScale`/`parallaxBias` come from the fragment uniform block (defaults
0.1 / -0.02); the negative bias avoids border artifacts at low heights.
`safe_view_z` bounds the offset when the orbit camera reaches grazing angles.
*/
fn parallax_mapping(uv: vec2<f32>, view_dir: vec3<f32>) -> vec2<f32> {
    let height = sample_height(uv);
    let offset = view_dir.xy *
        (height * (fragment_ubo.height_scale * 0.5) + fragment_ubo.parallax_bias) /
        safe_view_z(view_dir);
    return uv - offset;
}

/*
Steep parallax mapping: march along the view ray in UV space and return the
UV of the first sample where the sampled height is below the current layer
depth.

The reference marches a fixed `num_layers` (48) steps. This port diverges by
using `adaptive_layer_count` (48 layers at normal incidence scaling up to 128
at grazing angles) and stopping as soon as the ray leaves the UV range, which
removes most grazing-angle terracing while keeping the worst case bounded.
*/
fn steep_parallax_mapping(
    uv: vec2<f32>,
    view_dir: vec3<f32>,
) -> vec2<f32> {
    let layer_count = adaptive_layer_count(view_dir);
    let layers_f = f32(layer_count);
    let layer_depth = 1.0 / layers_f;
    let delta_uv = view_dir.xy * fragment_ubo.height_scale /
        (safe_view_z(view_dir) * layers_f);

    var curr_uv = uv;
    var curr_layer_depth: f32 = 0.0;
    for (var i: i32 = 1; i <= layer_count; i += 1) {
        curr_layer_depth += layer_depth;
        curr_uv -= delta_uv;
        if uv_outside_texture(curr_uv) {
            return curr_uv;
        }
        if sample_height(curr_uv) < curr_layer_depth {
            return curr_uv;
        }
    }
    return curr_uv;
}

/*
Parallax occlusion mapping: same adaptive layer march as steep parallax
mapping, followed by a binary search between the last two bracketing samples
instead of the reference's single linear interpolation.

The reference computes:

  prevUV    = currUV + deltaUV
  nextDepth = height - currLayerDepth
  prevDepth = (1 - prevHeight) - currLayerDepth + layerDepth
  uv'       = mix(currUV, prevUV, nextDepth / (nextDepth - prevDepth))

That approximation cannot resolve the height crossing inside one coarse
layer, which is visible as stepping at grazing angles. `REFINE_STEPS` (4)
binary-search iterations over the near/far bracket converge to 1/16 of a layer
and return the bracket midpoint for a smooth displacement. If the ray leaves
the UV range before hitting the heightfield, the march stops early and the
fragment stage discards the outside UV.
*/
fn parallax_occlusion_mapping(
    uv: vec2<f32>,
    view_dir: vec3<f32>,
) -> vec2<f32> {
    let layer_count = adaptive_layer_count(view_dir);
    let layers_f = f32(layer_count);
    let layer_depth = 1.0 / layers_f;
    let delta_uv = view_dir.xy * fragment_ubo.height_scale /
        (safe_view_z(view_dir) * layers_f);

    var near_uv = uv;
    var near_depth: f32 = 0.0;
    var curr_uv = uv;
    var curr_depth: f32 = 0.0;
    var hit = false;

    for (var i: i32 = 1; i <= layer_count; i += 1) {
        curr_depth += layer_depth;
        curr_uv -= delta_uv;
        if uv_outside_texture(curr_uv) {
            return curr_uv;
        }
        if sample_height(curr_uv) < curr_depth {
            hit = true;
            break;
        }
        near_uv = curr_uv;
        near_depth = curr_depth;
    }

    if !hit {
        return curr_uv;
    }

    var far_uv = curr_uv;
    var far_depth = curr_depth;
    for (var i: i32 = 0; i < REFINE_STEPS; i += 1) {
        let mid_uv = (near_uv + far_uv) * 0.5;
        let mid_depth = (near_depth + far_depth) * 0.5;
        if sample_height(mid_uv) < mid_depth {
            far_uv = mid_uv;
            far_depth = mid_depth;
        } else {
            near_uv = mid_uv;
            near_depth = mid_depth;
        }
    }
    return (near_uv + far_uv) * 0.5;
}

/*
Fragment stage (port of `parallax.frag`).

Mode 0 returns the color map directly (`textureSample` with implicit mip
selection). Modes 1..4 select a UV (mode 1 uses the original UV, 2 parallax,
3 steep parallax, 4 parallax occlusion), then:

  normalHeight = textureLod(normalHeightMap, uv, 0)
  color        = texture(colorMap, uv)
  if uv outside [0, 1] -> discard

Discard happens after sampling so implicit derivatives are evaluated in
uniform control flow (the reference has the same ordering).

Lighting in tangent space:
  V = normalize(tangentViewPos - tangentFragPos)
  L = normalize(tangentLightPos - tangentFragPos)
  N = normalize(normalHeight.rgb * 2 - 1)
  H = normalize(L + V)
  ambient  = 0.2 * color
  diffuse  = max(dot(L, N), 0) * color
  specular = 0.15 * pow(max(dot(N, H), 0), 32)
  outColor = (ambient + diffuse + specular, 1.0)

The reference declares `R = reflect(-L, N)` but never uses it; the port omits
that dead local. Mapping mode and mapping parameters are read from the uniform
buffer, so the ImGui Mode combo changes behavior on the next frame.
*/
@fragment
fn parallax_fs_main(input: Fragment_Input) -> @location(0) vec4<f32> {
    let view_dir = normalize(input.tangent_view_pos - input.tangent_frag_pos);

    if fragment_ubo.mapping_mode == 0 {
        return textureSample(color_map, material_sampler, input.uv);
    }

    var uv = input.uv;
    if fragment_ubo.mapping_mode == 2 {
        uv = parallax_mapping(input.uv, view_dir);
    } else if fragment_ubo.mapping_mode == 3 {
        uv = steep_parallax_mapping(input.uv, view_dir);
    } else if fragment_ubo.mapping_mode == 4 {
        uv = parallax_occlusion_mapping(input.uv, view_dir);
    }

    // Sample before the (potentially) discarding border check, as the
    // reference does, so implicit derivatives stay in uniform control flow.
    let normal_height = textureSampleLevel(
        normal_height_map,
        material_sampler,
        uv,
        0.0,
    );
    let color = textureSample(color_map, material_sampler, uv).rgb;

    if uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0 {
        discard;
    }

    let normal = normalize(normal_height.rgb * 2.0 - vec3<f32>(1.0));
    let light_dir = normalize(input.tangent_light_pos - input.tangent_frag_pos);
    let half_vec = normalize(light_dir + view_dir);

    let ambient = 0.2 * color;
    let diffuse = max(dot(light_dir, normal), 0.0) * color;
    let specular = vec3<f32>(0.15) *
        pow(max(dot(normal, half_vec), 0.0), 32.0);
    return vec4<f32>(ambient + diffuse + specular, 1.0);
}
