# Full Screen Radial Blur Effect

Renders a glowing sphere scene into a 512x512 `RGBA8_Unorm` offscreen color
target, draws the scene again in the main pass, and additively blends a 32-tap
radial blur of the offscreen image over it. The ImGui overlay toggles the blur
and debug display and edits the blur scale, strength and origin.

## What this example teaches

- A single-pass post-processing effect built on an offscreen color + depth
  target (`.RGBA8_Unorm`, 512x512) sampled in the main scene pass.
- Loading a 256x1 RGBA8 gradient ramp from KTX (`ktx_app`) and promoting the 1D
  KTX to a 2D height-1 texture for WebGL2/GLES portability
  (`Ktx_Texture_Options.promote_1d_to_2d`), sampled with repeat addressing.
- Two scene pipelines sharing one uniform block: a color-only offscreen pass
  that writes a glow gradient mask, and a Phong scene pass that applies the
  same glow gradient override to bright emitters and lights all other parts.
- A fullscreen additive radial blur pipeline (32 taps, animated gradient
  position, configurable origin/scale/strength) and a non-blended debug
  pipeline using the same fullscreen shader.
- Keeping a shared bind group layout conflict-free with two bind groups and a
  1x1 dummy texture so the offscreen color target is never bound as a sample
  while it is a render attachment.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/radialblur

## Assets

Two files from `odin-gpu-assets` are used:

- `assets/models/glowsphere.gltf`: two meshes sharing the same transformed
  geometry. The outer shell material is bright orange `(1, 0.612, 0)` and the
  inner sphere is black `(0, 0, 0)`. The reference loads it with
  `PreTransformVertices | PreMultiplyVertexColors | FlipY`; the port bakes node
  transforms and material base colors into vertex colors while keeping glTF
  geometry Y-up.
- `assets/textures/particle_gradient_rgba.ktx`: KTX1 `256x1` RGBA8 color
  gradient ramp (`pixelHeight == 0`, a 1D texture). The port requests
  `promote_1d_to_2d = true` from the framework KTX loader so it becomes a D2
  height-1 texture with a `.D2` view; WebGL2/GLES have no 1D texture targets.

Baked vertex layout (36 bytes, matching `MeshVertexInput` in
`radial_blur.wgsl`):

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `color` | `[3]f32` | 12 | 1 (`Float32x3`) |
| `normal` | `[3]f32` | 24 | 2 (`Float32x3`) |

Both meshes of the glow sphere are combined into one vertex/index buffer.

## Offscreen target and resources

The fixed offscreen target is `512 x 512`:

| Resource | Format | Usage / sampler |
| --- | --- | --- |
| Color | `RGBA8_Unorm` | `{.Render_Attachment, .Texture_Binding}` |
| Depth | `Depth24Plus` | depth attachment, cleared to `1.0` |
| Offscreen sampler | — | linear filtering, clamp-to-edge, LOD `0..1` |
| Gradient sampler | — | linear filtering, repeat addressing |
| Dummy texture | `RGBA8_Unorm` 1x1 | `{.Texture_Binding, .Copy_Dst}` |

The offscreen pass clears color to transparent black `(0, 0, 0, 0)` and depth to
`1.0`. The main scene pass clears to the reference dark gray
`(0.025, 0.025, 0.025, 1)` and draws the same mesh with the Phong pipeline.

## Uniforms

`Scene_Uniforms` is a 144-byte block at group 0, binding 0, visible to the
vertex stage:

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `model` | `mat4x4<f32>` | 64 | camera view matrix (reference `modelView`) |
| `gradient_pos` | `f32` | 128 | animated U coordinate into the gradient ramp |

`Blur_Params` is a 16-byte block at group 0, binding 3, visible to the fragment
stage:

| Field | Type | Offset | Default | Purpose |
| --- | --- | ---: | ---: | --- |
| `radial_blur_scale` | `f32` | 0 | 0.35 | radial sample spread |
| `radial_blur_strength` | `f32` | 4 | 0.75 | output multiplier |
| `radial_origin_x` | `f32` | 8 | 0.5 | blur center U |
| `radial_origin_y` | `f32` | 12 | 0.5 | blur center V |

The shader struct stores the origin as `vec2<f32>` at offset 8; the Odin struct
uses two float fields so ImGui sliders can edit each component directly.

## Bind group layout

A single bind group layout is shared by all four pipelines (WGSL bindings are
module-global):

| Binding | Resource | Stage | Used by |
| ---: | --- | --- | --- |
| 0 | scene uniform | vertex | color, phong passes |
| 1 | gradient sampler | fragment | color, phong passes |
| 2 | gradient texture/view | fragment | color, phong passes |
| 3 | blur parameter uniform | fragment | radial blur / display |
| 4 | offscreen sampler | fragment | radial blur / display |
| 5 | offscreen texture/view | fragment | radial blur / display |

Two bind groups switch the texture slots while every entry stays valid:

- **Scene bind group:** real gradient texture at binding 2, dummy 1x1 at binding 5.
- **Blur bind group:** dummy 1x1 at binding 2, real offscreen image at binding 5.

This mirrors the reference's separate scene/radial descriptor set layouts and
prevents the offscreen image from being bound while it is the active offscreen
render attachment.

## Pipelines

All four pipelines use triangle-list topology, no culling, depth test/write
`Less_Equal`, and one sample:

| Pipeline | Target | Blend | Shader entry points |
| --- | --- | --- | --- |
| Color pass | offscreen `RGBA8_Unorm` | none | `color_vs_main` / `color_fs_main` |
| Phong pass | swapchain | none | `phong_vs_main` / `phong_fs_main` |
| Radial blur | swapchain | additive (`One`, `One`) | `radial_vs_main` / `radial_fs_main` |
| Offscreen display | swapchain | none | `radial_vs_main` / `radial_fs_main` |

The color pass and Phong pass consume mesh position/color/normal vertices; the
radial blur and display passes use no vertex buffer (fullscreen triangle). The
radial blur pipeline's alpha blend equation uses `Src_Alpha` / `Dst_Alpha` as in
the reference. The display pipeline uses the same shader without blending, and
the frame loop only draws it when **Radial blur** is enabled, matching the
reference's `if (blur)` condition.

## Shaders

`radial_blur.wgsl` combines all entry points in one module:

- **Glow detection:** any vertex color channel `>= 0.9` marks a glow emitter.
  Emitters sample `gradient_texture` at `(gradient_pos, 0)` and output that RGB
  color; other geometry is written flat in the color pass or shaded with Phong
  in the main pass.
- **Color pass:** writes the gradient RGB for glow emitters or the material
  color otherwise with opaque alpha (`1.0`; the reference only assigned RGB).
- **Phong pass:** preserves reference quirks — the normal is passed through
  untransformed, `eye_position` is view-space `view * position`, and
  `light_vec` subtracts the raw vertex position from fixed view-space light
  `(0, 0, -5)`. Non-emitters use ambient `0.2`, diffuse `0.5 * max(N·L, 0)`,
  specular `0.5 * 0.25 * pow(max(R·V, 0), 4)`.
- **Radial blur:** samples 32 taps around `radial_origin`:
  `scale = 1 - radial_blur_scale * i / 31`, with the reference
  `uv += radialSize * 0.5 - radial_origin` offset and
  `texture(uv * scale + radial_origin)` lookup, then
  `(sum / 32) * radial_blur_strength`.
- **Fullscreen vertex:** generates a screen-covering triangle from
  `@builtin(vertex_index)` with `uv = ((index << 1) & 2, index & 2)` and flips
  Y for the port's Y-up NDC.

## Animation and Y-up adaptation

The reference uses a look-at camera at `(0, 0, -17.5)` with rotation
`(-16.25, -28.75, 0)`, rotates its yaw by `10` degrees/second, advances
`gradientPos` by `0.1/second` while not paused, and uses a 45-degree FOV with
near/far `1/256`. This port keeps glTF geometry Y-up and uses a standard orbit
camera around the origin:

- radius `17.5`,
- initial rotation `(16.25, -28.75, 0)` (mirrored pitch),
- yaw advanced by `10` degrees/second through `camera_rotate`,
- `gradient_pos` advanced by `0.1/second` and left unwrapped; the repeat
  gradient sampler wraps the ramp texture automatically.

The scene uniform uploads the camera view matrix in the `model` slot, matching
the reference's `uniformDataScene.modelView`. The gradient ramp is a 1D KTX
promoted to D2 height 1 for WebGL2/GLES portability.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui overlay and replays queued camera input.
2. Advances camera smoothing, auto-yaw and `gradient_pos`; uploads both uniform
   blocks.
3. **Pass 1 (offscreen):** binds the color-pass pipeline, scene bind group and
   scene buffers, draws the glow mask into the 512x512 target, and ends the pass.
4. **Pass 2 (scene):** draws the Phong scene, then if blur is enabled binds the
   blur bind group and draws the fullscreen radial blur (additive) or debug
   display (replace) pipeline; renders the ImGui overlay.
5. Submits and presents.

## Controls

- **Radial blur** checkbox: toggles the fullscreen blur/display pass.
- **Display render target only** checkbox: when blur is enabled, uses the
  non-blended fullscreen pipeline to show the radial-blurred offscreen image
  without drawing it additively over the scene.
- **Scale / Strength / Horiz. origin / Vert. origin** sliders: edit
  `Blur_Params` live.
- **Left-drag:** orbit the camera; **middle-drag:** pan; **right-drag/wheel:**
  zoom.

## Running

```shell
python build.py radial_blur run
```

Web builds:

```shell
python build.py radial_blur web
python build.py radial_blur web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Full Screen Radial Blur Effect](radial_blur.png)
