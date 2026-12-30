# Parallax Mapping

Renders a scaled rock plane with a color map and a combined normal + height map
and switches between five shading strategies: color only, normal mapping,
parallax mapping, steep parallax mapping and parallax occlusion mapping. The
light orbits above the plane and the camera orbits around the plane center.

## What this example teaches

- Tangent-space lighting. The vertex stage moves the world-space light, camera
  and fragment positions into the plane's tangent basis; the fragment stage
  samples a normal map and shades entirely in that basis.
- Four UV displacement strategies driven by the height stored in the normal
  map's alpha channel: biased single-offset parallax mapping, steep parallax
  depth marching and parallax occlusion mapping with binary-search hit
  refinement.
- An improved march compared with the reference (intentional divergence): the
  reference uses a fixed 48-layer march and a single linear interpolation,
  which shows horizontal terracing and swimming when the camera is close and
  near grazing. The port scales the layer count up with grazing angle (capped
  at 128), stops marching as soon as the displaced UV leaves the texture
  range, and binary-refines the occlusion crossing.
- A combined normal + height texture: RGB stores the tangent-space normal
  (`rgb * 2 - 1`), alpha stores height, and height is read as `1 - alpha`.
  This texture has one mip level and is always sampled at explicit LOD 0; the
  color map keeps its 11 mip levels for implicit-derivative sampling.
- Sampling before the border discard: fragments whose displaced UV leaves
  `[0, 1]` are discarded, but textures are sampled first so implicit
  derivatives stay in uniform control flow.
- One bind group layout with a vertex uniform block, a fragment uniform block,
  two material textures and a shared sampler.
- An orbit camera around the scene center and Y-up adaptation of the
  reference's flipped-Y glTF load and tangent basis.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/parallaxmapping

## Assets

All assets come from `odin-gpu-assets`:

| Asset | Shape | Notes |
| --- | --- | --- |
| `assets/models/plane.gltf` | 1 mesh | 4 vertices, 6 indices, no material |
| `assets/textures/rocks_color_rgba.ktx` | `1024x1024` RGBA8, 11 mips | rock color map |
| `assets/textures/rocks_normal_height_rgba.ktx` | `1024x1024` RGBA8, 1 mip | normal + height |

The reference loads `plane.gltf` with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`. The port bakes the
plane through `gltf_gpu.load_model` and its `bake_plane_vertex` callback:

- positions use `transform * vec4(position, 1)` and normals use
  `normalize(transform * vec4(normal, 0))` (the plane node transform is
  identity),
- tangents stay in source-local space because the reference loader transforms
  positions/normals but not tangents (preserved as a reference quirk),
- vertex color is omitted because the shader never reads it,
- `FlipY` is replaced by the port's Y-up world convention; the vertex shader
  reconstructs the reference flipped-Y TBN and mirrors world vectors into it.

The glTF tangent is a vec4 whose `w` component is unused; the port stores its
first three components. Baked vertex layout (44 bytes, `.Vertex` step mode):

| Field | Type | Offset | Shader location |
| --- | --- | ---: | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `uv` | `[2]f32` | 12 | 1 (`Float32x2`) |
| `normal` | `[3]f32` | 20 | 2 (`Float32x3`) |
| `tangent` | `[3]f32` | 32 | 3 (`Float32x3`) |

`gltf_gpu.load_model` combines all primitives, uploads the vertex/index
buffers and frees the temporary CPU arrays; `gltf_gpu.draw_indexed` binds the
buffers and records the indexed draw; `gltf_gpu.release_model` releases them
in `quit`.

## Textures and sampler

| Texture | Size | Mips | Sampling |
| --- | --- | ---: | --- |
| `color_map` | `1024x1024` RGBA8 | 11 | implicit `textureSample` |
| `normal_height_map` | `1024x1024` RGBA8 | 1 | explicit `textureSampleLevel(..., 0.0)` |

Both are loaded through `ktx_app.ktx_texture_init_from_file` and sampled with
one shared `gpu.Sampler` created by `ktx_app.ktx_texture_create_sampler`: linear
min/mag/mipmap filtering, repeat addressing on all axes, LOD `0..11` (the color
map's mip count) and anisotropy 8, matching the portable reference default
sampler. The normal + height shader path uses explicit LOD 0, so its single mip
level is sufficient.

## Uniform buffers

`Vertex_Uniforms` is a 224-byte block at group 0, binding 0 (vertex stage):

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `view` | `mat4x4<f32>` | 64 | camera view matrix |
| `model` | `mat4x4<f32>` | 128 | uniform scale `0.2` |
| `light_pos` | `vec4<f32>` | 192 | Y-up orbiting light (`y = 2`) |
| `camera_pos` | `vec4<f32>` | 208 | current orbit camera eye (`w = 1`) |

`Fragment_Uniforms` is a 16-byte block at group 0, binding 4 (fragment stage):

| Field | Type | Offset | Default | Purpose |
| --- | --- | ---: | ---: | --- |
| `height_scale` | `f32` | 0 | `0.1` | height displacement scale |
| `parallax_bias` | `f32` | 4 | `-0.02` | basic parallax bias |
| `num_layers` | `f32` | 8 | `48.0` | base steep/occlusion layers |
| `mapping_mode` | `i32` | 12 | `4` | 0..4 mode combo value |

## Bind group layout

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | `Vertex_Uniforms` buffer | vertex |
| 1 | material sampler | fragment |
| 2 | color map (`RGBA8` 2D) | fragment |
| 3 | normal + height map (`RGBA8` 2D) | fragment |
| 4 | `Fragment_Uniforms` buffer | fragment |

Descriptor construction uses the framework's thin `app.*` constructors:
`uniform_layout_entry`, `sampler_layout_entry`, `texture_layout_entry`,
`uniform_binding`, `sampler_binding`, `texture_binding`, `vertex_attribute`,
`color_target` and `multisample_state`.

## Pipeline

| Property | Value |
| --- | --- |
| Vertex input | `Vertex`, 44-byte stride, `.Vertex` |
| Fragment target | swapchain format |
| Topology | triangle list |
| Culling | none (reference `VK_CULL_MODE_NONE`) |
| Depth | `Depth24Plus`, test/write `Less_Equal` |
| Blend | none |
| Samples | 1 |
| Entry points | `parallax_vs_main` / `parallax_fs_main` |

The reference declares the shader tangent input as `vec4` while only reading
`xyz`; the port feeds three tangent floats, which produces the same shading.
The scene pass clears the swapchain to the reference dark gray
`(0.025, 0.025, 0.025, 1)` and draws the plane followed by the ImGui overlay
into the same depth-attached pass.

## Shaders

### Vertex stage (`parallax_vs_main`)

- Transforms clip position with `projection * view * model * vec4(pos, 1)`.
- Passes UV through unchanged.
- Computes `N = normalize(mat3(model) * normal)` and
  `T = normalize(mat3(model) * tangent)` in the port's Y-up world.
- Mirrors `N` to reconstruct the reference flipped-Y normal and computes
  `B = normalize(cross(N_ref, T))`, yielding the reference tangent basis.
- Mirrors the world fragment, light and camera positions with `mirror_y`, then
  outputs their tangent-space coordinates as
  `(dot(T, v), dot(B, v), dot(N_ref, v))`.

The reference vertex shader computes the same tangent-space coordinates from
its own TBN. Because the reference loads the plane with `FlipY` (negating
normals but not tangents), reconstructing its TBN from the mirrored normal
keeps every tangent-space vector identical while the port camera orbits in
standard Y-up space.

### Fragment stage (`parallax_fs_main`)

- Mode `0` (Color only) returns `texture(color_map, uv)` directly.
- Modes `1..4` select a UV: mode 1 keeps the original UV (normal mapping),
  mode 2 applies basic parallax mapping, mode 3 steep parallax mapping and
  mode 4 parallax occlusion mapping.
- Basic parallax mapping:

  ```text
  height = 1 - alpha(normal_height_map, uv)
  offset = view_dir.xy * (height * height_scale * 0.5 + parallax_bias)
           / safe_view_z(view_dir)
  uv' = uv - offset
  ```

  `safe_view_z` clamps `|view_dir.z|` to at least `0.05` (preserving sign) so
  the offset stays bounded when the orbit camera reaches grazing angles or
  views the plane from below.

- Steep parallax and parallax occlusion mapping use an adaptive march:

  ```text
  grazing    = 1 - clamp(|view_dir.z|, 0, 1)
  layers     = clamp(ceil(num_layers * (1 + 2 * grazing)), 1, 128)
  layer_step = 1 / layers
  delta_uv   = view_dir.xy * height_scale
               / (safe_view_z(view_dir) * layers)
  ```

  At normal incidence this starts from the reference `num_layers` (48); at
  grazing angles it scales up to the 128-layer cap so each UV step stays
  small while keeping the worst-case sample count modest for low-end GPUs.
  The loop advances one layer at a time:

  ```text
  uv -= delta_uv
  depth += layer_step
  if uv outside [0, 1]: return uv (fragment stage discards it)
  sample height = 1 - alpha(normal_height_map, uv)
  while height >= depth
  ```

  Returning as soon as a monotonic UV march leaves `[0, 1]` is equivalent to
  finishing the march and discarding the final out-of-range UV, but skips the
  remaining height samples for border pixels.

  Steep parallax mapping returns the first sample where
  `height < depth`. Parallax occlusion mapping instead keeps the previous
  and current bracketing samples and performs 4 binary-search iterations
  between them, returning the bracket midpoint (1/16 of a layer precision).
  The reference uses a fixed 48-layer march and one linear interpolation
  between the final two layers; the adaptive layer count, border early-out
  and binary refinement intentionally reduce grazing-angle terracing and
  close-camera artifacts.

- After selecting the UV, the normal + height map is sampled at explicit LOD
  0 and the color map is sampled with implicit derivatives. UVs outside
  `[0, 1]` are discarded after sampling.
- Tangent-space lighting:

  ```text
  V = normalize(tangent_view_pos - tangent_frag_pos)
  L = normalize(tangent_light_pos - tangent_frag_pos)
  N = normalize(normal_rgb * 2 - 1)
  H = normalize(L + V)
  ambient  = 0.2 * color
  diffuse  = max(dot(L, N), 0) * color
  specular = 0.15 * pow(max(dot(N, H), 0), 32)
  out      = (ambient + diffuse + specular, 1)
  ```

- The reference declares an unused `R = reflect(-L, N)`; the port omits that
  dead local.

## Light and timer

The reference base timer speed is `0.25` and `parallaxmapping` multiplies it
by `0.5`, so the wrapped timer advances by `0.125/s` (one orbit per 8 s). The
reference light starts at `(0, -2, 0, 1)`, keeps its Y fixed and animates X/Z
while not paused:

```text
angle      = timer * 2*pi
light_pos  = (sin(angle) * 1.5, 2.0, cos(angle) * 1.5, 1)
```

The port mirrors the static reference Y `-2` to `+2` for its Y-up world and
computes X/Z from the frozen timer, so pausing with `P` holds the light at its
current orbit position and unpausing resumes the same phase.

## Camera and Y-up adaptation

Reference camera: first-person type, position `(0, 1.25, -1.5)`, rotation
`(-45, 0, 0)`, rotation speed 1.0, FOV 60, near/far 0.1/256. The reference
loads the plane with `FlipY`; the port keeps standard Y-up geometry and mirrors
the reference eye to `(0, 1.25, 1.5)`.

Instead of first-person movement, the port uses an orbit camera around the
scene center `(0, 0, 0)`. `camera_look_at` keeps the mirrored reference eye and
aims at the origin, giving an initial pitch of about 39.8 degrees instead of
the reference's fixed 45 degree rotation (the reference view axis crosses the
ground plane 0.25 units past the origin). The initial framing is therefore
slightly flatter and centered on the plane. Left-drag orbits around the plane
center, middle-drag pans and right-drag/wheel zooms; `camera_pos` always holds
the current orbit eye so parallax, normal mapping and lighting update
consistently as the view moves.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui overlay and replays queued orbit camera input.
2. Advances camera smoothing; when not paused advances the wrapped timer.
3. Fills both uniform blocks and uploads them with `queue_write_buffer`.
4. Begins the scene pass, binds the pipeline and bind group, draws the plane
   with `gltf_gpu.draw_indexed`, draws the ImGui overlay and ends the pass.
5. Submits and presents.

## Controls

- **Mode** combo: `Color only`, `Normal mapping`, `Parallax mapping`,
  `Steep parallax mapping`, `Parallax occlusion mapping`.
- **Pause (P)** checkbox or `P` key: freezes the light timer; the camera
  remains interactive. The reference only shows the Mode combo in its overlay;
  the port also surfaces pause in the UI while keeping the reference `P` key.
- **Left-drag:** orbit the camera around the plane center; **middle-drag:**
  pan; **right-drag/wheel:** zoom.

Dear ImGui lifecycle and the camera input queue are owned by `im_app.Overlay`:
`overlay_init` creates the context, platform backend, GPU renderer and input
queue, `overlay_begin_frame`/`overlay_end_frame` wrap the example's UI building,
`overlay_handle_event` forwards events and queues camera input,
`overlay_apply_camera_input` replays it after `NewFrame`, `overlay_draw` draws
the overlay into the scene pass, and `overlay_shutdown` releases it.

## Running

```shell
python build.py parallax_mapping run
```

Web builds:

```shell
python build.py parallax_mapping web
python build.py parallax_mapping web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Parallax Mapping](parallax_mapping.png)
