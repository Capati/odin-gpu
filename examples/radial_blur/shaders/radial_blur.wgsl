// Full screen radial blur effect.
//
// Port of SaschaWillems/Vulkan `radialblur`:
//   colorpass.{vert,frag}    -> color_vs_main / color_fs_main
//   phongpass.{vert,frag}    -> phong_vs_main / phong_fs_main
//   radialblur.{vert,frag}   -> radial_vs_main / radial_fs_main
//
// The scene is first drawn into a 512x512 RGBA8 offscreen target using the
// color-pass shader: glow emitters (any vertex color channel >= 0.9) are
// replaced by a color sampled from the 256x1 gradient ramp at `gradient_pos`,
// while non-emitters write their material color. The main scene pass draws the
// same meshes with Phong shading plus the gradient replacement; a fullscreen
// triangle then additively blends a 32-tap radial blur of the offscreen target
// over the scene. The debug pipeline uses the same fullscreen shader without
// additive blending to show the blurred offscreen result alone.
//
// Bindings (declared once because WGSL bindings are module-global):
//   group(0) @binding(0)  scene uniform (projection, view, gradient_pos)
//   group(0) @binding(1)  gradient sampler (repeat, linear)
//   group(0) @binding(2)  gradient texture_2d<f32>
//   group(0) @binding(3)  blur parameter uniform
//   group(0) @binding(4)  offscreen sampler (clamp-to-edge, linear)
//   group(0) @binding(5)  offscreen texture_2d<f32>
//
// One shared bind group layout serves every pipeline. Two bind groups differ
// only in which texture occupies bindings 2 and 5: the scene group binds the
// real gradient and a 1x1 dummy texture (so the offscreen image is never
// bound while it is a render attachment), and the blur/display group binds a
// dummy gradient texture and the real offscreen image.

struct Scene_Uniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    model: mat4x4<f32>,      // camera view matrix (reference `modelView`)
    gradient_pos: f32,       // animated U coordinate into the gradient ramp
};

struct Blur_Params {
    radial_blur_scale: f32,    // default 0.35
    radial_blur_strength: f32, // default 0.75
    radial_origin: vec2<f32>,  // default (0.5, 0.5)
};

@group(0) @binding(0) var<uniform> scene_ubo: Scene_Uniforms;
@group(0) @binding(1) var gradient_sampler: sampler;
@group(0) @binding(2) var gradient_texture: texture_2d<f32>;
@group(0) @binding(3) var<uniform> blur_params: Blur_Params;
@group(0) @binding(4) var offscreen_sampler: sampler;
@group(0) @binding(5) var offscreen_texture: texture_2d<f32>;

// Shared glow-emitter test from the reference color/phong fragments.
fn is_glow_emitter(color: vec3<f32>) -> bool {
    return color.r >= 0.9 || color.g >= 0.9 || color.b >= 0.9;
}

// ---------------------------------------------------------------------------
// Offscreen color pass: glow gradient mask
// ---------------------------------------------------------------------------

// Baked glTF vertex matching `Vertex` in radial_blur.odin (36-byte stride):
// location 0 position, location 1 material color, location 2 normal.
struct MeshVertexInput {
    @location(0) position: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) normal: vec3<f32>,
};

struct ColorVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec3<f32>,
    @location(1) uv: vec2<f32>,
};

struct ColorFragmentInput {
    @location(0) color: vec3<f32>,
    @location(1) uv: vec2<f32>,
};

@vertex
fn color_vs_main(input: MeshVertexInput) -> ColorVertexOutput {
    var output: ColorVertexOutput;
    output.position =
        scene_ubo.projection * scene_ubo.model * vec4<f32>(input.position, 1.0);
    output.color = input.color;
    // The reference samples the gradient at (gradientPos, 0).
    output.uv = vec2<f32>(scene_ubo.gradient_pos, 0.0);
    return output;
}

@fragment
fn color_fs_main(input: ColorFragmentInput) -> @location(0) vec4<f32> {
    var rgb = input.color;
    if is_glow_emitter(input.color) {
        rgb = textureSampleLevel(gradient_texture, gradient_sampler, input.uv, 0.0).rgb;
    }
    // The reference only assigns `.rgb`; this port writes opaque alpha (the
    // radial blur pipeline blends color additively using RGB only).
    return vec4<f32>(rgb, 1.0);
}

// ---------------------------------------------------------------------------
// Main Phong pass (same meshes, gradient override for glow emitters)
// ---------------------------------------------------------------------------

struct PhongVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) eye_position: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
    @location(4) uv: vec2<f32>,
};

struct PhongFragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) eye_position: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
    @location(4) uv: vec2<f32>,
};

@vertex
fn phong_vs_main(input: MeshVertexInput) -> PhongVertexOutput {
    var output: PhongVertexOutput;

    // Reference quirk: `model` is the camera view matrix, and the normal is
    // passed through untransformed. `eye_position` is view-space
    // `view * position`, while `light_vec` subtracts the raw input position
    // from the fixed view-space light (0, 0, -5).
    let view_position = scene_ubo.model * vec4<f32>(input.position, 1.0);
    output.position = scene_ubo.projection * view_position;
    output.normal = input.normal;
    output.color = input.color;
    output.eye_position = view_position.xyz;
    let light_pos = vec3<f32>(0.0, 0.0, -5.0);
    output.light_vec = normalize(light_pos - input.position);
    output.uv = vec2<f32>(scene_ubo.gradient_pos, 0.0);
    return output;
}

/*
Main-scene fragment shader: gradient override or classic Phong lighting.

Two paths, matching the reference `phongpass.frag`:

1. Glow emitters (`is_glow_emitter(input.color)`): any material color channel
   >= 0.9 bypasses lighting entirely and samples the 256x1 gradient ramp at
   `input.uv = (gradient_pos, 0)`. The gradient RGB is returned with opaque
   alpha 1.0 (the reference assigns only `.rgb`). Bright emitters therefore
   read as a smooth animated color ramp on both the main scene and the
   offscreen color mask.

2. Lit geometry: everything else (in `glowsphere.gltf`, the black inner
   sphere) uses the reference constant values:
     ambient   = (0.2, 0.2, 0.2, 1.0)
     diffuse   = (0.5, 0.5, 0.5, 0.5) * max(N · L, 0)
     specular  = (0.5, 0.5, 0.5, 1.0) * pow(max(R · V, 0), 4.0) * 0.25
   and combines them component-wise as
     (ambient + diffuse) * vec4(base_color, 1.0) + specular.
   Because the inner sphere's baked material color is black, ambient and
   diffuse contribute zero RGB there and only the white specular highlight is
   visible. For a lit non-black object, ambient/diffuse tint with `base_color`.
   The alpha component follows the same vec4 arithmetic (it is not used for
   the opaque scene output).

Vector conventions (reference quirks preserved):
  The vertex stage passes `input.normal` untransformed, computes
  `input.eye_position = view * position` in view space, and computes
  `input.light_vec` from the fixed view-space light `(0, 0, -5)` minus the raw
  vertex position. These terms are therefore not all in a single consistent
  space, but the reference relies on that combination for its look; the port
  keeps the exact algebra, with Y-up geometry/camera adaptation making the
  vectors mirror consistently for upstream visual parity.
  - `n = normalize(input.normal)`
  - `l = normalize(input.light_vec)` (from surface toward light)
  - `eye = normalize(-input.eye_position)` (view vector toward the camera)
  - `reflected = normalize(reflect(-l, n))`
    (incident light direction mirrored around the normal)
*/
@fragment
fn phong_fs_main(input: PhongFragmentInput) -> @location(0) vec4<f32> {
    if is_glow_emitter(input.color) {
        let rgb = textureSampleLevel(
            gradient_texture,
            gradient_sampler,
            input.uv,
            0.0,
        ).rgb;
        return vec4<f32>(rgb, 1.0);
    }

    let n = normalize(input.normal);
    let l = normalize(input.light_vec);
    let eye = normalize(-input.eye_position);
    let reflected = normalize(reflect(-l, n));

    // Reference Phong terms: ambient 0.2, diffuse 0.5 * N·L, white specular
    // with exponent 4 and strength 0.25.
    let ambient = vec4<f32>(0.2, 0.2, 0.2, 1.0);
    let diffuse = vec4<f32>(0.5, 0.5, 0.5, 0.5) * max(dot(n, l), 0.0);
    let specular_strength: f32 = 0.25;
    let specular = vec4<f32>(0.5, 0.5, 0.5, 1.0)
        * pow(max(dot(reflected, eye), 0.0), 4.0)
        * specular_strength;
    return (ambient + diffuse) * vec4<f32>(input.color, 1.0) + specular;
}

// ---------------------------------------------------------------------------
// Fullscreen radial blur / debug display
// ---------------------------------------------------------------------------

struct FullscreenVertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

struct FullscreenFragmentInput {
    @location(0) uv: vec2<f32>,
};

@vertex
fn radial_vs_main(@builtin(vertex_index) vertex_index: u32) -> FullscreenVertexOutput {
    var output: FullscreenVertexOutput;
    let uv = vec2<f32>(
        f32((vertex_index << 1u) & 2u),
        f32(vertex_index & 2u),
    );
    output.uv = uv;
    // Reference `quad.vert` uses `uv * 2 - 1`; flip Y for the port's Y-up NDC.
    output.position = vec4<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    return output;
}

/*
Fullscreen 32-tap radial blur of the offscreen color image.

Both the additive `radial_blur` pipeline and the non-blended
`offscreen_display` pipeline use this fragment shader. The pixel being shaded
is `input.uv` in the final swapchain viewport; `offscreen_texture` is the
512x512 scene mask rendered by `color_fs_main`.

Geometry of one output pixel
  Let:
    T = 1 / offscreenSize                    (one offscreen texel in UV space)
    O = blur_params.radial_origin           (blur center, default 0.5,0.5)
    S = blur_params.radial_blur_scale       (0.1..1.0, default 0.35)
    N = 32                                  (SAMPLE_COUNT)

  The base coordinate is:
    base = input.uv + T * 0.5 - O

  Adding half an offscreen texel aligns the lookup with the texel centers of
  the lower-resolution target. For tap `i` in 0..N-1:
    t_i      = i / (N - 1)                   (0 at first tap, 1 at last)
    scale_i  = 1 - S * t_i                   (from 1 down to 1 - S)
    sample_i = base * scale_i + O
             = (input.uv + T * 0.5) - S * t_i * (input.uv + T * 0.5 - O)

  So tap 0 samples the pixel's own screen position (plus the half-texel
  offset), and subsequent taps march linearly toward the blur origin `O`.
  For S = 0.35 the last tap is pulled 35% of the way back to the origin. The
  32 samples are averaged equally and multiplied by `radial_blur_strength`,
  producing the reference's soft streaks radiating from `O`.

Why explicit LOD
  The offscreen image has a single mip level, and the fixed sample loop does
  not need implicit derivatives. `textureSampleLevel(..., 0.0)` keeps sampling
  valid across all backends and avoids non-uniform-control-flow issues around
  the fullscreen pass.

Output and blending
  The shader returns the blurred RGBA value directly. The `radial_blur`
  pipeline uses additive color blending (`One`, `One`) so this result is added
  over the Phong-shaded scene in the main pass. The `offscreen_display`
  pipeline disables blending to show the blurred offscreen result alone.
*/
@fragment
fn radial_fs_main(input: FullscreenFragmentInput) -> @location(0) vec4<f32> {
    // Offscreen texel size in normalized UV units (1 / texture size).
    let texture_size = textureDimensions(offscreen_texture);
    let radial_size = vec2<f32>(
        1.0 / f32(texture_size.x),
        1.0 / f32(texture_size.y),
    );

    // Half-texel center offset minus the blur origin; see the formula above.
    var uv = input.uv;
    uv += radial_size * 0.5 - blur_params.radial_origin;

    var color = vec4<f32>(0.0);
    const SAMPLE_COUNT: i32 = 32;
    for (var i: i32 = 0; i < SAMPLE_COUNT; i += 1) {
        // First tap scale = 1, last tap scale = 1 - radial_blur_scale.
        // Multiplying by uv and adding the origin walks from the current
        // screen position toward radial_origin as i increases.
        let scale =
            1.0 - blur_params.radial_blur_scale * (f32(i) / f32(SAMPLE_COUNT - 1));
        let sample_uv = uv * scale + blur_params.radial_origin;
        color += textureSampleLevel(offscreen_texture, offscreen_sampler, sample_uv, 0.0);
    }
    return (color / f32(SAMPLE_COUNT)) * blur_params.radial_blur_strength;
}
