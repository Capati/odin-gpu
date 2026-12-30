# Deferred Shading

Renders armor and a stone floor into a fixed 2048x2048 G-buffer with three
color attachments and then lights the scene from that G-buffer in a fullscreen
composition pass. A Display combo shows either the final composition or one
G-buffer channel; six point lights animate around the scene.

The two `RGBA16_Float` G-buffer targets require float color buffers. WebGL2
contexts must expose `EXT_color_buffer_float` or `EXT_color_buffer_half_float`;
when neither is available the example detects this through
`gpu.device_format_supports`, skips loading/creating the G-buffer and shows an
unsupported notice in the ImGui window instead of creating invalid targets.
Float render targets are not emulated in the backend.

## What this example teaches

- Three-attachment MRT rendering into two `RGBA16_Float` targets and one
  `RGBA8_Unorm` target with a shared depth attachment. Each sample stores
  8 + 8 + 4 = 20 bytes, inside the portable 32-byte per-sample limit.
- Deferred lighting in a separate fullscreen composition pipeline that samples
  the G-buffer instead of shading geometry directly.
- Two bind group layouts: a scene layout for the G-buffer pass (offscreen
  uniform buffer, material sampler, color and normal textures) and a
  composition layout for the lighting pass (composition uniform buffer,
  G-buffer sampler, position/normal/albedo textures).
- Per-instance offsets in the G-buffer vertex shader (`instance_index` selects
  one of three armor offsets), tangent-space normal mapping written to the
  normal attachment, and specular strength stored in the albedo alpha channel.
- KTX loading for four `1024x1024` RGBA8 textures with full 11-level mip
  chains and separate material/G-buffer samplers.
- Debug display targets (Position, Normals, Albedo and Specular) alongside the
  final lighting composition.
- Animated point lights, the wrapped reference timer, pause that freezes lights
  at the pause frame (unlike the reference's static-table reset) and resumes
  the same orbit phase, plus a Y-up adaptation of the reference's flipped-Y
  models and an orbit camera around the scene center.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/deferred

## Assets

All assets come from `odin-gpu-assets`:

| Asset | Shape | Notes |
| --- | --- | --- |
| `assets/models/armor/armor.gltf` | 2 meshes, 1 material | 15843 vertices, 57651 indices |
| `assets/models/deferred_floor.gltf` | 1 mesh | 4-vertex, 6-index plane scaled 4x |
| `assets/models/armor/colormap_rgba.ktx` | `1024x1024` RGBA8, 11 mips | armor albedo/specular |
| `assets/models/armor/normalmap_rgba.ktx` | `1024x1024` RGBA8, 11 mips | armor normal map |
| `assets/textures/stonefloor01_color_rgba.ktx` | `1024x1024` RGBA8, 11 mips | floor color/spec |
| `assets/textures/stonefloor01_normal_rgba.ktx` | `1024x1024` RGBA8, 11 mips | floor normal map |

The reference loads both glTF files with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`. The port bakes each
node's global transform into positions and normals and leaves UVs and tangents
as authored:

- positions use `global * vec4(position, 1)` and normals use
  `global * vec4(normal, 0)` normalized,
- tangents stay in source-local space because the reference loader transforms
  positions/normals but not tangents (preserved as a reference quirk),
- vertex color is omitted: the reference passes it to the fragment shader but
  never reads it because albedo comes from the color map,
- `FlipY` is replaced by the port's Y-up world convention; the shader mirrors
  the reference's flipped-Y normal-map space as documented below.

All armor primitives are combined into one vertex/index buffer and drawn with
`instance_count = 3`; the floor is drawn with `instance_count = 1`.

The common bake/upload/draw plumbing comes from the opt-in
`examples/framework/gltf_gpu` helper (the port's analog of `vkglTF::Model`):
`gltf_gpu.load_model` walks mesh-instance primitives, calls `bake_scene_vertex`
for each source vertex, uploads combined `Baked_Model` buffers and frees the
temporary CPU arrays; `gltf_gpu.draw_indexed` binds the buffers and records
the indexed draw; `gltf_gpu.release_model` releases them in `quit`.

Baked vertex layout (48 bytes, `.Vertex` step mode):

| Field | Type | Offset | Shader location |
| --- | --- | ---: | --- |
| `position` | `[4]f32` | 0 | 0 (`Float32x4`, xyz + w=1) |
| `uv` | `[2]f32` | 16 | 1 (`Float32x2`) |
| `normal` | `[3]f32` | 24 | 2 (`Float32x3`) |
| `tangent` | `[3]f32` | 36 | 3 (`Float32x3`) |

## G-buffer

The G-buffer size is fixed at `2048 x 2048` like the reference and does not
follow the window size. Three color textures and one depth texture are created
once:

| Attachment | Format | Usage | Clear |
| --- | --- | --- | --- |
| Position | `RGBA16_Float` | `{.Render_Attachment, .Texture_Binding}` | `(0, 0, 0, 0)` |
| Normal | `RGBA16_Float` | `{.Render_Attachment, .Texture_Binding}` | `(0, 0, 0, 0)` |
| Albedo | `RGBA8_Unorm` | `{.Render_Attachment, .Texture_Binding}` | `(0, 0, 0, 0)` |
| Depth | `Depth24Plus` | depth attachment | depth `1.0`, stencil `0.0` |

- Position stores the world-space vertex position.
- Normal stores the normal-mapped world-space normal.
- Albedo stores RGB albedo and, in alpha, the specular mask (`albedo.aaa` is
  the Specular debug view).
- Depth uses the framework's `DEFAULT_DEPTH_FORMAT` (the reference picks a
  device-supported depth format); the G-buffer pass tests and writes depth with
  `Less_Equal`.

All three color attachments and depth are owned by one `app.Render_Target`:
`render_target_init` creates the textures/views and cached clear/store color
attachments plus the depth target, `render_target_descriptor` supplies the
G-buffer render-pass descriptor, and `render_target_uninit` releases them in
`quit`.

Material sampler (shared by the four KTX textures): created with
`ktx_app.ktx_texture_create_sampler` using default linear min/mag/mipmap
filtering, repeat addressing, LOD `0..11` (the texture mip count) and
anisotropy 8. G-buffer sampler: nearest min/mag filtering, clamp-to-edge, LOD
`0..1` (each attachment has one mip level).

## Uniform buffers

`Offscreen_Uniforms` is a 240-byte block at group 0, binding 0 (vertex stage):

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `model` | `mat4x4<f32>` | 64 | model matrix (identity in this sample) |
| `view` | `mat4x4<f32>` | 128 | camera view matrix |
| `instance_pos` | `array<vec4<f32>, 3>` | 192 | armor instance offsets, `w = 0` |

`instance_pos` values are `(0, 0, 0, 0)`, `(-4, 0, -4, 0)` and
`(4, 0, -4, 0)`. The floor uses instance index 0, receiving the zero offset.

`Composition_Uniforms` is a 224-byte block at group 0, binding 4 (fragment
stage). `Light` is a 32-byte struct with `position` at offset 0, `color` at
offset 16 and `radius` at offset 28:

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `lights` | `array<Light, 6>` | 0 | six point lights (192 bytes) |
| `view_pos` | `vec4<f32>` | 192 | camera eye position (`w = 0`) |
| `debug_display_target` | `i32` | 208 | 0 final, 1 position, 2 normal, 3 albedo, 4 specular |

## Lights and animation

All six lights use the reference colors and radii. `y` values are mirrored
from the reference's flipped-Y world into the port's Y-up world:

| Light | Static position | Color | Radius | Animation |
| ---: | --- | --- | ---: | --- |
| 0 | `(0, 0, 1)` | `(1.5, 1.5, 1.5)` | `3.75` | orbit x/z, radius 5 |
| 1 | `(-2, 0, 0)` | `(1, 0, 0)` | `15` | orbit x/z, radius 2, +45° |
| 2 | `(2, 1, 0)` | `(0, 0, 2.5)` | `5` | orbit x/z, radius 2 |
| 3 | `(0, 0.9, 0.5)` | `(1, 1, 0)` | `2` | static |
| 4 | `(0, 0.5, 0)` | `(0, 1, 0.2)` | `5` | orbit x/z, radius 5 |
| 5 | `(0, 1, 0)` | `(1, 0.7, 0.3)` | `25` | orbit x/z, radius 10 |

The timer advances by `0.25 * dt` and wraps into `[0, 1)` (one orbit per four
seconds). With `angle = timer * 2*pi`, the animated x/z positions are:

- light 0: `x = sin(angle) * 5`, `z = cos(angle) * 5`
- light 1: `x = -4 + sin(angle + 45°) * 2`, `z = cos(angle + 45°) * 2`
- light 2: `x = 4 + sin(angle) * 2`, `z = cos(angle) * 2`
- light 4: `x = sin(angle + 90°) * 5`, `z = -cos(angle + 45°) * 5`
- light 5: `x = sin(-angle + 135°) * 10`, `z = -cos(-angle - 45°) * 10`

The reference resets the light table to its static values every frame before
the pause check, so pausing snaps animated lights back to their static
positions. This port intentionally differs: the light table is recomputed only
while not paused. Pausing with `P` leaves the composition uniforms at their
last orbited positions (the scene lighting stays unchanged), and because the
timer stops too, unpausing resumes the same orbit phase smoothly.

## Bind group layouts

The reference uses one descriptor set layout with uniform binding 0, sampled
textures at bindings 1..3 and composition uniform at binding 4, with separate
descriptor sets for the armor model, floor and composition. WGSL global
bindings cannot bind two different uniform structs at the same binding, so the
port splits the layout per pass:

Scene layout (bindings 0..3, shared by the armor and floor bind groups):

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | `Offscreen_Uniforms` buffer | vertex |
| 1 | material sampler | fragment |
| 2 | material color texture (`RGBA8` 2D) | fragment |
| 3 | material normal texture (`RGBA8` 2D) | fragment |

Composition layout (bindings 4..8):

| Binding | Resource | Stage |
| ---: | --- | --- |
| 4 | `Composition_Uniforms` buffer | fragment |
| 5 | G-buffer sampler | fragment |
| 6 | G-buffer position (`RGBA16_Float` 2D) | fragment |
| 7 | G-buffer normal (`RGBA16_Float` 2D) | fragment |
| 8 | G-buffer albedo (`RGBA8_Unorm` 2D) | fragment |

The two scene bind groups differ only in which color/normal material textures
they bind at entries 2 and 3. The composition group binds the three G-buffer
attachments. Descriptor construction uses the framework's thin `app.*`
constructors mirroring upstream `vks::initializers` (`uniform_layout_entry`,
`sampler_layout_entry`, `texture_layout_entry`, `uniform_binding`,
`sampler_binding`, `texture_binding`, `vertex_attribute`, `color_target`,
`multisample_state`).

## Pipelines

| Property | Offscreen G-buffer pipeline | Composition pipeline |
| --- | --- | --- |
| Vertex input | `Scene_Vertex`, 48-byte stride, `.Vertex` | none (fullscreen triangle) |
| Fragment targets | Position, Normal, Albedo | swapchain color |
| Topology | triangle list | triangle list |
| Culling | back-face, CCW front faces | none |
| Depth | test/write `Less_Equal` | no depth attachment |
| Blend | none | none |
| Entry points | `mrt_vs_main` / `mrt_fs_main` | `deferred_vs_main` / `deferred_fs_main` |

The reference composition pipeline culls front faces and uses the base render
pass depth attachment; the port culls nothing because its generated fullscreen
triangle always faces the view, and the composition pass has no depth buffer.
The composition pass clears the swapchain to the reference dark blue
`(0, 0, 0.2, 0)` and then draws the fullscreen triangle and ImGui overlay.

## Shaders

`deferred.wgsl` holds all four entry points in one module.

### G-buffer vertex stage (`mrt_vs_main`)

- Adds `instance_pos[instance_index]` to the input position (`pos.w = 1`),
  matching `inPos + instancePos[gl_InstanceIndex]`.
- Computes clip position as `projection * view * model * tmp_pos`.
- Computes world position as `(model * tmp_pos).xyz`.
- Passes world normal and tangent normalized. `model` is always identity, so
  this matches the reference's `transpose(inverse(mat3(model)))` result.
- Passes UV through unchanged.

### G-buffer fragment stage (`mrt_fs_main`)

- Writes `position = vec4(world_pos, 1.0)`.
- Samples the material normal map and transforms it through the TBN matrix to
  write the world-space normal attachment.
- Samples the material color map and writes `albedo` including its alpha
  specular mask.

Y-up normal-map adaptation: the reference loader's `FlipY` negates glTF normals
but not tangents, so the reference TBN uses `N_ref = mirrorY(N_port)` with the
unflipped tangent. To reproduce the exact reference G-buffer in the port's Y-up
world (keeping lighting dot products invariant under the world Y mirror), the
fragment stage constructs the reference TBN with the reflected normal,
evaluates `TBN * normalize(normalMap * 2 - 1)`, and reflects the result back
with `-y`. The reference also passes vertex color through varyings but never
reads it; the port omits that unused path.

### Fullscreen vertex stage (`deferred_vs_main`)

Generates a screen-covering triangle from `vertex_index` with
`uv = ((index << 1) & 2, index & 2)` and position
`(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1)`. The Y flip maps `uv.y = 0` to the top of
the screen so it samples the top row of the G-buffer textures.

### Composition fragment stage (`deferred_fs_main`)

- Reads position, normal and albedo from the three G-buffer textures with the
  nearest/clamp sampler.
- If `debug_display_target > 0`, returns the selected debug channel with opaque
  alpha: 1 position RGB, 2 normal RGB, 3 albedo RGB, 4 albedo alpha replicated
  (`albedo.aaa` for the Specular view).
- Otherwise evaluates the six lights with `ambient = 0.0`:
  - `L = normalize(light.position - frag_pos)`,
    `dist = length(light.position - frag_pos)`,
    `V = normalize(view_pos - frag_pos)`.
  - `atten = radius / (dist^2 + 1)`.
  - Diffuse: `light.color * albedo.rgb * max(0, dot(N, L)) * atten`.
  - Reflection: `R = reflect(-L, N)`,
    specular: `light.color * albedo.a * pow(max(0, dot(R, V)), 16) * atten`.
  - Sum all diffuse and specular contributions and write opaque alpha 1.
- The reference's distance/radius early-out is commented out; the port keeps
  the always-lit attenuation formula.

## Camera and Y-up adaptation

Reference camera: first-person type, position `(2.15, 0.3, -8.75)`, rotation
`(-0.75, 12.5, 0)`, rotation speed 0.25, FOV 60, near/far 0.1/256. The
reference loads both models with `FlipY`; the port keeps geometry in standard
Y-up world space and mirrors the camera position to `(-2.15, 0.3, 8.75)`.

Instead of first-person movement, the port uses an orbit camera around the
scene center `(0, 0, 0)` so the whole floor and armor group can be inspected
from every side. `camera_look_at` keeps the mirrored reference eye as the
initial position and aims at the origin, producing a slightly different initial
rotation (about 1° closer to the center) from the reference's first-person
rotation; the initial framing is otherwise preserved. Left-drag orbits around
the center, middle-drag pans and right-drag/wheel zooms.

Light positions mirror their reference Y values (`-1 -> +1`, `-0.9 -> +0.9`,
`-0.5 -> +0.5`, `-1 -> +1` for the moving lights); the instance offsets and
floor stay at `y = 0`. The composition `view_pos` is the port camera eye with
`w = 0`; the reference's `vec4(camera.position, 0) * vec4(-1, 1, -1, 1)` equals
that eye in its flipped-Y world. G-buffer positions/normals, light positions
and view position therefore share the port's Y-up space while preserving the
reference lighting layout.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui overlay and replays queued orbit camera input.
2. Advances camera smoothing; when not paused advances the wrapped timer.
3. Resets/animate the six lights, fills both uniform blocks and uploads them
   with `queue_write_buffer`.
4. Begins the G-buffer pass at viewport `2048 x 2048`, clears all attachments,
   draws the floor (instance count 1) then the armor (instance count 3) with
   their material bind groups, and ends the pass.
5. Begins the composition pass with the swapchain color view, binds the
   composition group, draws the fullscreen triangle, then draws the ImGui
   overlay and ends the pass.
6. Submits and presents.

## Controls

- **Display** combo: `Final composition`, `Position`, `Normals`, `Albedo`,
  `Specular`.
- **Pause (P)** checkbox or `P` key: freezes the light timer; camera movement
  remains active.
- **Left-drag:** orbit the camera around the scene center; **middle-drag:** pan;
  **right-drag/wheel:** zoom.

Dear ImGui lifecycle and the camera input queue are owned by `im_app.Overlay`:
`overlay_init` creates the context, platform backend, GPU renderer and input
queue, `overlay_begin_frame`/`overlay_end_frame` wrap the example's UI building,
`overlay_handle_event` forwards events and queues camera input,
`overlay_apply_camera_input` replays it after `NewFrame`, `overlay_draw` draws
the overlay into the composition pass, and `overlay_shutdown` releases it.

## Running

```shell
python build.py deferred run
```

Web builds:

```shell
python build.py deferred web
python build.py deferred web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Deferred Shading](deferred.png)
