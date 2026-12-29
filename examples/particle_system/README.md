# CPU Based Particle System

Updates 512 particles on the CPU, uploads them as a per-instance vertex buffer
every frame and draws them as billboard quads over a normal-mapped fireplace
environment. The fire particles fade into smoke, the view-space light orbits
above the fireplace, and an ImGui **Pause (P)** checkbox freezes the simulation.

## What this example teaches

- Host-side particle simulation: spawn, fade, velocity integration, rotation,
  type transitions from flame to smoke, and per-frame vertex-buffer upload with
  `queue_write_buffer`.
- Using the simulation struct directly as an instanced vertex buffer:
  `Particle` is a packed 68-byte struct with the reference field offsets and
  is bound with `.Instance` step mode.
- Instanced billboard rendering from a vertex-indexed quad because WebGPU has
  no `gl_PointSize`/`gl_PointCoord` point sprites. The quad size is derived
  from the reference `gl_PointSize` projection formula.
- Premultiplied-alpha blending (`One`, `One_Minus_Src_Alpha` for color;
  `One`, `Zero` for alpha) with depth testing on and depth writes off.
- Four KTX textures with full mip chains loaded through `ktx_app`: two
  `256x256` particle sprites, a `1024x1024` floor color map and a `512x512`
  floor normal map.
- Normal-mapped lighting with tangent/bitangent/normal vectors and the
  reference's coordinate-space quirks, plus an orbiting view-space light.
- A Y-up port of the reference's flipped-Y geometry, camera and particle
  motion, with a deterministic CPU PRNG seed for reproducible captures.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/particlesystem

## Assets

All four textures and the environment model come from `odin-gpu-assets`:

| Asset | Shape | Notes |
| --- | --- | --- |
| `assets/models/fireplace.gltf` | 4 meshes, 1 material | floor, logs and base; white material |
| `assets/textures/particle_smoke.ktx` | `256x256` RGBA8, 9 mips | smoke sprite, clear edges |
| `assets/textures/particle_fire.ktx` | `256x256` RGBA8, 9 mips | fire sprite, black edges |
| `assets/textures/fireplace_colormap_rgba.ktx` | `1024x1024` RGBA8, 11 mips | grass/soil map |
| `assets/textures/fireplace_normalmap_rgba.ktx` | `512x512` RGBA8, 10 mips | floor normal map |

The reference loads `fireplace.gltf` with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`. The port bakes each
node's global transform into positions and normals:

- positions use `global * vec4(position, 1)` and normals use
  `global * vec4(normal, 0)` normalized (matching the reference's
  `PreTransformVertices` for this uniform-scale/rotation asset),
- UVs are kept as authored,
- tangents are kept unchanged in source-local space, because the reference
  loader applies `PreTransformVertices` to positions and normals but not to
  tangents (preserved as a reference quirk),
- `FlipY` is replaced by the port's Y-up convention: geometry stays Y-up and
  the camera/particle vertical motion is mirrored instead.

All four primitives share one material and are combined into a single vertex
and index buffer. The baked vertex layout is 48 bytes:

| Field | Type | Offset | Shader location |
| --- | --- | ---: | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `uv` | `[2]f32` | 12 | 1 (`Float32x2`) |
| `normal` | `[3]f32` | 20 | 2 (`Float32x3`) |
| `tangent` | `[4]f32` | 32 | 3 (`Float32x4`) |

## CPU particle simulation

`Particle` matches the reference struct field-for-field and byte-for-byte
(68 bytes, all fields 4-byte aligned):

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `pos` | `[4]f32` | 0 | xyz position (`w` unused) |
| `color` | `[4]f32` | 16 | rgb tint (`a` unused by the shader) |
| `alpha` | `f32` | 32 | fade 0..2; passing 2 triggers a transition |
| `size` | `f32` | 36 | multiplier for the `8 * size` sprite size |
| `rotation` | `f32` | 40 | accumulated sprite rotation in radians |
| `type` | `i32` | 44 | `0` = flame, `1` = smoke |
| `vel` | `[4]f32` | 48 | xyz velocity (CPU only) |
| `rotation_speed` | `f32` | 64 | radians/second (CPU only) |

The array is uploaded directly as the particle vertex buffer; only fields at
offsets 0..44 are bound as `.Instance` vertex attributes. `vel` and
`rotation_speed` stay CPU-only even though they live in the same buffer, just
like the reference which copies the whole struct into its particle vertex
buffer.

### Initial state

Each of the 512 particles is spawned as a flame at the emitter:

- velocity y in `[0.5, 7.0]`, x/z zero,
- alpha in `[0, 0.75)`, size in `[1.0, 1.5)`, white color,
- rotation in `[0, 2*pi)`, rotation speed `rnd(2) - rnd(2)`,
- random point in a sphere of radius `8.0`:
  `theta = rnd(2*pi)`, `phi = rnd(pi) - pi/2`, `r = rnd(8)`,
  `x = r*cos(theta)*cos(phi)`, `y = r*sin(phi)`,
  `z = r*sin(theta)*cos(phi)`, plus the emitter position.

After spawning, the initial alpha is overwritten with
`1.0 - abs(pos.y) / (2 * FLAME_RADIUS)`, matching the reference.

The reference seeds its random engine with `time(nullptr)`. This port uses a
fixed xorshift32 seed (`0x9E3779B9`) so every backend and capture is
reproducible while keeping the same spawn distributions.

### Per-frame update

With `particle_timer = dt * 0.45`, each particle updates in order:

- **Flame** (`type == 0`):
  `pos.y += vel.y * particle_timer * 3.5`, `alpha += particle_timer * 2.5`,
  `size -= particle_timer * 0.5`.
- **Smoke** (`type == 1`): `pos.x -= vel.x * dt`, `pos.y += vel.y * dt`,
  `pos.z -= vel.z * dt`, `alpha += particle_timer * 1.25`,
  `size += particle_timer * 0.125`, `color -= particle_timer * 0.05` on all
  four components.
- Every particle: `rotation += particle_timer * rotation_speed`.
- If `alpha > 2.0`, the particle transitions.

Transitions follow the reference: a flame has a 5% chance to become smoke
(`alpha = 0`, color `0.25 + rnd(0.25)` in all components, `pos.x/z` halved,
new smoke velocity `(rnd(1)-rnd(1), minVel.y*2 + rnd(maxVel.y-minVel.y),
rnd(1)-rnd(1))`, new size/rotation speed); otherwise it respawns as a flame
via `init_particle`. Smoke particles always respawn as flames.

After updating, the whole array is uploaded with `queue_write_buffer`. The
simulation and light timer freeze while paused; camera input still works.

## Point sprite adaptation

The reference draws `PARTICLE_LIST` point primitives using `gl_PointSize` and
`gl_PointCoord`. WebGPU exposes neither, so the port generates a billboard quad
from `@builtin(vertex_index)` and draws `6` vertices per particle instance
(`render_pass_draw(6, 512, 0, 0)`).

The reference computes the point sprite pixel diameter as:

```text
spriteSize      = 8.0 * size
eyePos          = modelview * vec4(pos.xyz, 1)
projectedCorner = projection * vec4(0.5 * spriteSize, 0.5 * spriteSize,
                                    eyePos.z, eyePos.w)
gl_PointSize    = viewportDim.x * projectedCorner.x / projectedCorner.w
```

The port computes the same `pointSize`, converts it to NDC half-extents with
`pointSize / viewportDim` and offsets the center clip position by
`corner * halfNDC * clipPos.w`. This produces the same on-screen pixel size at
any depth or aspect ratio and keeps the particle's center depth for depth
testing.

The quad has two triangles over six UV corners `(0,0), (0,1), (1,0), (1,0),
(0,1), (1,1)`; UV `(0,0)` is the top-left of the sprite, matching Vulkan
`gl_PointCoord` and top-left texture origins. Local view-space corner
coordinates are `(uv.x * 2 - 1, 1 - uv.y * 2)` so positive Y points up in clip
space.

## Uniform buffers

`Particle_Uniforms` is a 144-byte block at group 0, binding 0 (vertex stage):

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `modelview` | `mat4x4<f32>` | 64 | camera view matrix |
| `viewport_dim` | `vec2<f32>` | 128 | framebuffer size in pixels |
| `point_size` | `f32` | 136 | reference base size (unused by shader) |

`Environment_Uniforms` is a 208-byte block at group 0, binding 1 (vertex
stage):

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `model` | `mat4x4<f32>` | 64 | camera view matrix (reference `model`) |
| `normal` | `mat4x4<f32>` | 128 | inverse transpose of the view matrix |
| `light_pos` | `vec4<f32>` | 192 | view-space orbiting fire light |

## Bind group layout

WGSL bindings are module-global, so the reference's two descriptor sets
(particle and environment, each with binding 0 uniform and bindings 1/2
textures) are expanded into one shared bind group layout:

| Binding | Resource | Stage | Used by |
| ---: | --- | --- | --- |
| 0 | particle uniform buffer | vertex | particle pipeline |
| 1 | environment uniform buffer | vertex | environment pipeline |
| 2 | particle sampler | fragment | particle pipeline |
| 3 | smoke particle texture (`RGBA8`, 2D) | fragment | particle pipeline |
| 4 | fire particle texture (`RGBA8`, 2D) | fragment | particle pipeline |
| 5 | environment sampler | fragment | environment pipeline |
| 6 | floor color map (`RGBA8`, 2D) | fragment | environment pipeline |
| 7 | floor normal map (`RGBA8`, 2D) | fragment | environment pipeline |

The particle sampler uses linear min/mag/mip filtering, LOD `0..9`,
anisotropy 8 and clamp-to-edge addressing. The reference asks for
clamp-to-border transparent black; clamp-to-border is native-only in WebGPU,
so the port clamps to the edge. The smoke sprite has transparent edge texels
and the fire sprite has black RGB edge texels, so rotated UVs that leave
`[0, 1]` still contribute zero color.

The environment sampler uses the reference default: repeat addressing, linear
filtering and mip blending, LOD `0..11`, anisotropy 8.

## Pipelines

| Property | Particle pipeline | Environment pipeline |
| --- | --- | --- |
| Vertex input | `Particle`, 68-byte `.Instance` | `Environment_Vertex`, 48-byte `.Vertex` |
| Topology | triangle list (quad per instance) | triangle list |
| Culling | none | back-face, CCW front faces |
| Depth test | `Less_Equal` | `Less_Equal` |
| Depth write | off | on |
| Blend | color `One / One_Minus_Src_Alpha`, alpha `One / Zero` | none |
| Entry points | `particle_vs_main` / `particle_fs_main` | `normalmap_*_main` |

The environment is drawn first so it writes depth for the particles to test
against. Particles draw after it in one instanced call of 6 vertices x 512
instances. ImGui draws last in the same render pass.

## Shaders

`particle_system.wgsl` combines both examples' shaders in one module.

### Particle vertex stage

- Copies `color`, `alpha`, flat `type` and `rotation` to the fragment stage
  and passes the quad UV.
- Computes the reference `gl_PointSize` value, converts it to NDC half-extents
  and offsets the center clip position.

### Particle fragment stage

- Fade curve: `alpha = select(2 - inAlpha, inAlpha, inAlpha <= 1)`, turning
  `0..2` into a triangular fade-in/fade-out.
- Rotates the sprite UV around `(0.5, 0.5)` by the particle rotation:
  `x' = cos*(x-0.5) + sin*(y-0.5) + 0.5`,
  `y' = cos*(y-0.5) - sin*(x-0.5) + 0.5`.
- Samples the fire and smoke textures. Both samples execute unconditionally so
  implicit derivatives and mip selection stay in uniform control flow; a
  `select` picks the result by particle type.
- Flame (`type == 0`): RGB is `fire.rgb * color.rgb * alpha`, output alpha is
  forced to `0.0`.
- Smoke (`type == 1`): RGB is `smoke.rgb * color.rgb * alpha`, output alpha is
  `smoke.a * alpha`.
- The premultiplied blend state adds flame RGB without changing destination
  alpha and lets smoke fade using its texture alpha.

### Normal-map vertex stage

Preserves the reference `normalmap.vert` formulas and quirks:

- `vertex_position = (model * vec4(inPos, 1)).xyz` where `model` is the view
  matrix.
- `light_dir = normalize(lightPos.xyz - vertex_position)` (computed and passed
  through; unused by the fragment shader).
- `bi_tangent = cross(inNormal, inTangent.xyz)`.
- TBN columns are `mat3(normal) * tangent`, `mat3(normal) * bitangent` and
  `mat3(normal) * normal`, where `normal` is the inverse transpose of the view
  matrix.
- `light_vec = vec3(lightPos.xyz - vertex_position) * tbnMatrix`, written as
  three dot products against the TBN columns.
- `light_vec_b` and `view_vec` are dot products of the object-space tangent
  basis with the raw baked `inPos` (and `lightPos - inPos`), preserving the
  reference's mixed-space lighting calculations.
- `uv = inUV`, `clip_position = projection * model * vec4(inPos, 1)`.

### Normal-map fragment stage

- Samples the color map and decodes the normal map as
  `normalize((normalSample.rgb - 0.5) * 2)`.
- Computes `dist_sqr` and tangent-space light direction from `light_vec_b`.
- Attenuation falls off linearly over `LIGHT_RADIUS = 45` and clamps to an
  ambient floor of `0.25`.
- Diffuse is `clamp(dot(l, normal), 0, 1)`.
- Specular reflects the normalized negated `light_vec` around the normal and
  raises `max(dot(view, reflected), 0)` to exponent 4, tinted by the orange
  `(0.85, 0.5, 0.0)` specular color.
- Final color is `(rgb * atten + (diffuse * rgb + 0.5 * specular *
  specular_color)) * atten`, opaque alpha 1.

## Animation and Y-up adaptation

The reference loads models with `FlipY`, starts its look-at camera at
`(0, 0, -75)` with rotation `(-15, 45, 0)`, FOV 60, near/far `1/256`, uses
particle emitter `(0, -FLAME_RADIUS + 2, 0)`, and advances the global timer by
`0.25 * 8 = 2.0` per second (wrapping at 1.0). This port keeps glTF geometry
Y-up and adapts:

- Camera: orbit around the origin with radius 75, mirrored pitch/yaw rotation
  `(15, 45, 0)`, FOV 60, near/far `1/256`.
- Particle emitter: mirrored to `(0, +FLAME_RADIUS - 2, 0) = (0, 6, 0)`.
- Vertical particle motion: flame and smoke y updates use `+=`/mirrored signs
  so flames and smoke rise on screen like the reference.
- Timer: advances by `2.0 * dt` while running and wraps to `[0, 1)`; the light
  position is `(sin(2*pi*timer) * 1.5, 0, cos(2*pi*timer) * 1.5)` in view
  space, orbiting twice per second in the reference's flipped-Y world. Because
  the mirrored Y camera/geometry convention keeps view-space coordinates
  equivalent, the light orbit formula is unchanged.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui overlay and replays queued camera input.
2. Advances camera smoothing; when not paused, advances the wrapped timer,
   updates all 512 particles and uploads their instance buffer.
3. Uploads both uniform blocks.
4. Begins the scene pass (clear `0.025, 0.025, 0.025, 1`, depth clear 1.0):
   draws the environment, then the instanced particle billboards, then the
   ImGui overlay.
5. Submits and presents.

## Controls

- **Pause (P)** checkbox or `P` key: toggles particle simulation and light
  animation; camera input remains active.
- **Left-drag:** orbit the camera; **middle-drag:** pan; **right-drag/wheel:**
  zoom. Because this scene's orbit radius is 75, pan and zoom are scaled from
  `CAMERA_RADIUS` (`0.0005` pan per pixel, `0.05` wheel per notch and `0.00015`
  right-drag zoom per pixel) instead of the framework's absolute unit-scale
  defaults.

## Running

```shell
python build.py particle_system run
```

Web builds:

```shell
python build.py particle_system web
python build.py particle_system web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![CPU Based Particle System](particle_system.png)
