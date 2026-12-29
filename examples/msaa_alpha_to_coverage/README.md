# Multisampling Alpha to Coverage

Renders 25 copies of the oaktree glTF model in a 5x5 grid with 4x MSAA and
alpha-to-coverage enabled. The leaf material has semi-transparent texels;
alpha-to-coverage turns each fragment's alpha into a per-sample coverage mask,
so overlapping foliage composites into the resolved colour target without a
blend pass or draw-order sorting.

## What this example teaches

- Enabling `Multisample_State.alpha_to_coverage_enabled` on a 4x MSAA render
  pipeline and preserving the base-colour texture's alpha in the first
  fragment output.
- Creating multisampled colour and depth attachments owned by the example,
  then resolving the colour target into the swapchain with
  `Render_Pass_Color_Attachment.resolve_target`.
- Rendering one shared model multiple times with per-draw model matrices and
  per-material textures from the framework glTF loader.
- Keeping a view-space lighting shader (`mat3(view) * normal`, fixed light
  rotated by `mat3(view)`) while adapting the reference's Y-down conventions to
  the port's standard Y-up camera and geometry.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/multisamplingalphatocoverage

## Alpha-to-coverage

The oaktree model has two materials: bark (opaque) and an oak-leaf material
whose RGBA base-colour texture contains transparent and semi-transparent
texels. The pipeline renders with 4x MSAA, writes depth with `.Less_Equal`,
disables culling because the leaf material is double sided, and keeps colour
blending off.

The fragment shader returns `vec4(diffuse * color.rgb, color.a)`. With
`alpha_to_coverage_enabled = true`, the hardware combines that alpha with the
primitive's sample coverage to build a per-sample mask. Alpha zero leaves no
samples covered; alpha one covers all four samples; intermediate values cover a
subset. The 4x colour target is then resolved into the single-sampled swapchain
image, producing soft foliage edges and order-independent transparency.

Validation requires a 4x sample count for alpha-to-coverage, a first colour
target with an alpha channel, and a blendable first colour format. The example
uses `ctx.render_format` for the swapchain-compatible colour target and
`app.DEFAULT_DEPTH_FORMAT` for depth, both with `sample_count = 4`.

## Render targets and passes

The example owns the MSAA attachments because the framework's `sample_count`
fields are not wired into its frame loop:

- `msaa_color`: window-sized texture in `ctx.render_format` with
  `.Render_Attachment` usage and `sample_count = 4`.
- `msaa_depth`: window-sized `DEFAULT_DEPTH_FORMAT` depth target created with
  `app.depth_stencil_texture_init(... sample_count = 4)`.

The scene pass clears the multisampled colour target to `(0, 0, 0.2, 1)` and
depth to 1, draws the grid, and resolves into the swapchain frame view. A
second single-sampled pass loads the resolved image and draws the ImGui
overlay. Resizing recreates only the MSAA colour and depth targets and updates
the camera aspect ratio.

## Model, grid and vertex layout

`assets/models/oaktree.gltf` is self-contained with two nodes/meshes, two
materials, two embedded PNG textures and an embedded buffer. The framework
glTF loader keeps each mesh's vertices in local space and exposes the node's
global transform, so `init_draws` builds one draw item per grid cell, mesh
instance and primitive. Each draw's model matrix is:

```text
translate(grid_position) * node.global
```

The reference repeats the model in a 5x5 grid on the XZ plane at y = 0:

```text
for x, y in -2..2:
    grid_position = (x * 1.25 + (y % 2) * 0.25, 0, y * 1.25)
```

Both oaktree materials use a base-colour texture; the leaf material's alpha
drives coverage. Textures are uploaded as `RGBA8_Unorm` through
`gpu.queue_write_texture` after framework PNG decoding, with a linear, repeat,
linear-mipmap sampler. Materials without an uploaded texture fall back to a
shared 1x1 white texture.

The shared `app.Gltf_Vertex` layout is 72 bytes, with the pipeline consuming
the three attributes the shader needs:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `normal` | `[3]f32` | 12 | 1 (`Float32x3`) |
| `uv0` | `[2]f32` | 24 | 2 (`Float32x2`) |

## Y-up adaptation

The reference loads `oaktree.gltf` with
`PreTransformVertices | FlipY | FlipUV`, uses a reference-convention
first-person camera at `(0, 1, -4)` with rotation zero, and sets its fixed
light to `(5, -5, 5)`.

This port keeps the glTF geometry Y-up and uses standard framework camera
semantics:

- The equivalent first-person world eye is `(0, 1, 4)` with rotation
  `(0, 0, 0)`, looking down -Z toward the grid (`60°` vertical FOV, near `0.1`,
  far `256`).
- The fixed light is mirrored to `(5, 5, 5)`. The vertex shader rotates that
  vector into view space with `mat3(view)`, matching the reference's
  `mat3(ubo.model) * ubo.lightPos.xyz`.
- The reference's `FlipUV` is applied in the vertex shader as
  `uv = vec2(uv.x, 1.0 - uv.y)` so the leaf texture keeps the reference
  orientation.

The camera, light and foliage colour match the reference's Y-down composition
because world and view-space Y are mirrored together; dot products in the
diffuse term are unchanged.

## Shaders

`msaa_alpha_to_coverage.wgsl` contains one vertex/fragment pair:

- **Vertex stage:** computes `world_position = object.model * position`, then
  `view_position = frame.view * world_position` and
  `clip_position = frame.projection * view_position`. Normals use
  `mat3(view) * mat3(model) * normal` (the node scale is uniform, so
  normalization in the fragment stage is sufficient). The fixed light is
  rotated by `mat3(view)` and the light vector is
  `light_position - view_position.xyz`; UV V is flipped to match the
  reference `FlipUV` load flag.
- **Fragment stage:** samples the base-colour texture, computes
  `diffuse = max(dot(normalize(N), normalize(L)), 0.5)`, and writes
  `vec4(diffuse * color.rgb, color.a)`. The alpha channel is intentionally
  preserved for alpha-to-coverage; the reference also computes view and
  reflection vectors but only uses diffuse in this shader.

## Uniforms and bind groups

`Frame_Uniforms` is 144 bytes with 16-byte alignment:

| Field | Type | Bytes | Purpose |
| --- | --- | --- | --- |
| `projection` | `mat4x4<f32>` | 64 | `[0, 1]` clip-depth projection |
| `view` | `mat4x4<f32>` | 64 | camera view matrix (reference `ubo.model`) |
| `light_pos` | `vec4<f32>` | 16 | fixed mirrored light position |

`Model_Uniforms` is a single 64-byte `model: mat4x4<f32>` transform.
`Frame_Uniforms` lives in bind group 0; each draw's `Model_Uniforms` buffer,
shared sampler and material base-colour texture live in bind group 1.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui frame and replays queued scene input to the camera.
2. Advances the first-person camera, converts the projection from `[-1, 1]` to
   `[0, 1]` near depth, uploads `Frame_Uniforms`, and binds the 4x MSAA colour
   view, swapchain resolve target and 4x depth target.
3. Binds the pipeline, vertex/index buffers and frame group, then loops over
   the 50 draw items (25 grid cells x 2 nodes) binding each object group and
   drawing its indexed primitive.
4. Resolves the 4x scene target into the swapchain image.
5. Begins the single-sampled overlay pass, renders the ImGui draw data, ends
   the pass, submits and presents.

## Controls

- **W/A/S/D** or **arrow keys**: move the first-person camera.
- **Mouse drag**: look around (framework camera input).
- The ImGui status window reports the active 4x alpha-to-coverage state and
  frame time.

## Running

```shell
python build.py msaa_alpha_to_coverage run
```

Web builds:

```shell
python build.py msaa_alpha_to_coverage web
python build.py msaa_alpha_to_coverage web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Multisampling alpha to coverage](msaa_alpha_to_coverage.png)
