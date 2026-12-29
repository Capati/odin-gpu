# Offscreen Rendering

Renders the Chinese dragon into a separate 512x512 `RGBA8_Unorm` offscreen
color/depth target with a Y-mirrored model matrix, then draws the main scene in
a second render pass. A ground plane samples the offscreen color image as a
blurred reflection, or a debug fullscreen triangle displays the raw offscreen
render target.

## What this example teaches

- Rendering to an offscreen color + depth target with
  `{.Render_Attachment, .Texture_Binding}` usage and sampling that texture in a
  later render pass of the same command encoder.
- Keeping render-pass descriptors and bind groups conflict-free: the offscreen
  pass binds a shaded layout containing only the camera uniform, while the
  mirror/debug pipelines use a textured layout with uniform + sampler +
  `texture_2d<f32>`.
- Reusing one mesh shader pipeline for the main scene and the mirrored
  offscreen pass by changing only the uniform model matrix, render target and
  cull mode.
- A screen-space reflection trick: the mirror vertex shader projects the plane
  to clip space, the fragment shader converts it to screen UVs and averages a
  7x7 neighborhood of the offscreen image on the front-facing side of the plane.
- ImGui overlay checkbox **Display render target** to inspect the raw offscreen
  color image with a fullscreen triangle.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/offscreen

## Offscreen target and sampler

The offscreen target is fixed at `512 x 512`:

| Resource | Format | Usage |
| --- | --- | --- |
| Color | `RGBA8_Unorm` | `{.Render_Attachment, .Texture_Binding}` |
| Depth | `Depth24Plus` (framework default) | depth attachment |

The offscreen pass clears color to transparent black `(0, 0, 0, 0)` and depth
to `1.0`; the depth target is stored. A linear, clamp-to-edge sampler with LOD
clamps `0..1` samples the color target in the mirror and debug pipelines.

## Models and assets

Two `odin-gpu-assets` glTF models are loaded and baked into world-space
vertex/index buffers with material base colors multiplied into the vertex
colors:

- `assets/models/plane.gltf`: 10x10 ground plane in XZ, material defaults to
  white (only position is consumed by the mirror shader).
- `assets/models/chinesedragon.gltf`: two materials, red body and dark gray
  ball, no textures.

The baked vertex layout is 36 bytes, matching `MeshVertexInput` in
`offscreen.wgsl`:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `color` | `[3]f32` | 12 | 1 (`Float32x3`) |
| `normal` | `[3]f32` | 24 | 2 (`Float32x3`) |

The drag on rotation is `10` degrees per second around Y. Port-world dragon
position is `(0, +1, 0)` (the reference's Y-down `(0, -1, 0)` mirrored). Three
model matrices are uploaded every frame:

```text
main       = rotateY(angle) * translate(0, +1, 0)
mirror     = identity
offscreen  = rotateY(angle) * scale(1, -1, 1) * translate(0, +1, 0)
```

The offscreen matrix mirrors the dragon across the ground plane `y = 0`.

## Uniforms and bind groups

`Uniforms` is a 208-byte block (group 0, binding 0, vertex stage):

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `view` | `mat4x4<f32>` | 64 | camera view matrix |
| `model` | `mat4x4<f32>` | 128 | main, plane identity or mirrored model |
| `light_pos` | `vec4<f32>` | 192 | world-space light `(0, 0, 0, 1)` |

Three uniform buffers/bind groups hold the main, mirror and offscreen model
variants. The WGSL module declares all three bindings because bindings are
module-global, but the bind group layouts are split:

| Layout | Bindings | Used by |
| --- | --- | --- |
| Shaded | 0 uniform | main dragon, offscreen dragon |
| Textured | 0 uniform, 1 sampler, 2 texture_2d | mirror plane, debug triangle |

The shaded layout's uniform is vertex-only; in the textured layout bindings 1
and 2 are fragment-stage resources.

Keeping the offscreen color texture out of the shaded bind group matters: the
offscreen image is a render attachment while the offscreen dragon is drawn, and
binding it as a sampled texture in that pass would violate attachment usage
rules even if the entry point never samples it.

## Pipelines

All four pipelines render in one render pass each and use depth
test/write `Less_Equal` with one sample:

| Pipeline | Layout | Target | Cull | Entry points |
| --- | --- | --- | --- | --- |
| Debug | Textured | swapchain | none | `quad_vs_main` / `quad_fs_main` |
| Mirror | Textured | swapchain | none | `mirror_vs_main` / `mirror_fs_main` |
| Shaded | Shaded | swapchain | back | `mesh_vs_main` / `mesh_fs_main` |
| Shaded offscreen | Shaded | `RGBA8_Unorm` | front | `mesh_vs_main` / `mesh_fs_main` |

Debug uses no vertex buffer (fullscreen triangle); mirror uses the plane's
position attribute only; both shaded pipelines use the dragon's
position/color/normal attributes. The offscreen pipeline uses front-face
culling because the Y-mirrored model matrix flips triangle winding. The
mirror/debug pipelines match the reference's disabled culling.

## Shaders

`offscreen.wgsl` contains all four entry-point pairs:

- **Mesh vertex (`mesh_vs_main`):** computes view-space position
  `view * model * pos`, passes through the input normal and color, and computes
  the light vector from `light_pos`. The reference leaves the normal
  untransformed (no model/view rotation) and uses a world-origin light; the
  port preserves that quirk so the dragon shading matches upstream.
- **Mesh fragment (`mesh_fs_main`):** normalizes normal/light/eye vectors,
  applies the reference ambient `0.1`, diffuse `max(N·L, 0)`, and conditional
  specular (`dot(eye_pos, normal) < 0`, exponent `16`, strength `0.75`), then
  multiplies `(ambient + diffuse)` by the baked vertex color.
- **Mirror (`mirror_vs_main` / `mirror_fs_main`):** outputs clip position and
  forwards it as a varying. The fragment shader divides by `w`, converts NDC to
  screen UVs (flipping V for the port's Y-up NDC/top-row texture convention),
  and averages a 7x7 box blur (`1/512` step) of the offscreen image when
  `@builtin(front_facing)` is true. The plane base is opaque black, so the
  reflection adds over it.
- **Debug (`quad_vs_main` / `quad_fs_main`):** emits one fullscreen triangle
  from `@builtin(vertex_index)` and samples the offscreen image at its
  top-left UVs.

The reference `phong.vert` also writes a zero `gl_ClipDistance[0]` from an
all-zero clip plane (a no-op) and requests `shaderClipDistance`. The port omits
that no-op so the shader remains portable to WebGPU/WebGL2.

## Y-up adaptation

The reference loads both models with `PreTransformVertices |
PreMultiplyVertexColors | FlipY`, uses a look-at camera at `(0, 1, -6)` with
rotation `(-2.5, 0, 0)`, and lights from the origin. This port keeps glTF
geometry Y-up, places the dragon at `(0, +1, 0)`, and uses the equivalent
standard orbit camera:

- rotation `(2.5, 0, 0)` (mirrored pitch),
- radius `6.0`,
- target `(0, cos(2.5°), -sin(2.5°)) ≈ (0, 0.99905, -0.04362)` on the reference
  view axis,
- FOV `60` degrees, near/far `0.1/256`.

The light stays at the origin; the mirror matrix mirrors the port-world dragon
across the plane `y = 0`.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui overlay and replays queued camera input.
2. Advances the dragon yaw, updates all three uniform blocks and uploads them.
3. **Pass 1 (offscreen):** binds the shaded offscreen pipeline and offscreen
   bind group, draws the dragon into the 512x512 target, and ends the pass.
4. **Pass 2 (scene):** either draws the fullscreen debug triangle or draws the
   mirror plane with the mirror pipeline followed by the main dragon with the
   shaded pipeline; then renders the ImGui overlay.
5. Submits and presents.

## Controls

- **Display render target** checkbox: show the raw 512x512 offscreen color image
  instead of the mirror scene.
- **Left-drag:** orbit the camera; **middle-drag:** pan; **right-drag/wheel:**
  zoom.

## Running

```shell
python build.py offscreen run
```

Web builds:

```shell
python build.py offscreen web
python build.py offscreen web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Offscreen Rendering](offscreen.png)
