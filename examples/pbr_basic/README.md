# Physical Based Shading Basics

Renders a 7x7 grid of the selected glTF object with varying metallic and
roughness values, using a compact Cook-Torrance specular BRDF illuminated by
four point lights. The ImGui overlay selects one of eleven material base colors
(Gold, Copper, Chromium, ..., Black) and one of four glTF objects (Sphere,
Teapot, Torusknot, Venus).

## What this example teaches

- PBR specular BRDF composition: GGX normal distribution (D), Schlick-GGX
  geometric shadowing (G), Schlick Fresnel (F), and the
  `D * F * G / (4 * NdotL * NdotV)` specular term.
- Per-instance data through a second vertex buffer with `.Instance` step mode:
  the grid offsets, metallic/roughness values and material color are instance
  attributes, and all 49 grid cells render in one instanced indexed draw call.
- Baking four glTF models into world-space position/normal buffers and
  switching between them with an ImGui combo.
- Two uniform blocks in one bind group: scene matrices/camera position for
  vertex + fragment stages, and a four-light array for fragment shading.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/pbrbasic

## PBR lighting

The fragment stage follows the reference `pbr.frag` BRDF:

- **GGX normal distribution:** `D_GGX(dotNH, roughness)` uses
  `alpha = roughness * roughness`, `alpha2 = alpha * alpha` and
  `alpha2 / (PI * (dotNH² * (alpha2 - 1) + 1)²)`.
- **Geometric shadowing:** `G_SchlicksmithGGX` uses
  `r = roughness + 1`, `k = r² / 8` and the product of the light and view
  geometry terms.
- **Fresnel:** `F_Schlick` mixes `0.04` with the material base color by
  metallic and applies `(1 - cosTheta)⁵`.
- **BRDF:** for each light, if `NdotL > 0` it accumulates
  `(D * F * G) / (4 * NdotL * NdotV) * NdotL` with a fixed white light color
  and `rroughness = max(0.05, roughness)` for the geometry term.
- **Composition:** the shader sums all four lights, adds
  `baseColor * 0.02` as ambient, applies gamma `pow(color, 0.4545)` and writes
  opaque alpha 1. The reference uses specular-only shading (no diffuse term),
  which is preserved here.

Two lights orbit the scene over time and two stay at static corners. The
reference timer speed is `0.25 * 0.25 = 0.0625` cycles per second; the example
wraps the timer at `1.0` and computes the animated light positions from
`timer * 360°`.

## Grid and instancing

The grid has `GRID_SIZE = 7` cells per axis (`49` instances total). For cell
`(x, y)` with `x, y` in `0..6`:

```text
position  = ((x - 3.5) * 2.5, 0, (y - 3.5) * 2.5)
metallic  = clamp(x / 6, 0.1, 1.0)   // varies left to right
roughness = clamp(y / 6, 0.05, 1.0)  // varies top to bottom
```

The `3.5` offset is the reference's `gridSize / 2.0` and intentionally leaves
the grid slightly asymmetric on the XZ plane. Each cell's `Instance` record is
32 bytes and lives in vertex buffer slot 1 with `.Instance` step mode:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `obj_pos` | `[3]f32` | 0 | 2 (`Float32x3`) |
| `roughness` | `f32` | 12 | 3 (`Float32`) |
| `metallic` | `f32` | 16 | 4 (`Float32`) |
| `color` | `[3]f32` | 20 | 5 (`Float32x3`) |

Changing the **Material** combo rewrites only the instance color field into the
instance buffer with `queue_write_buffer` and leaves positions/metallic/
roughness intact. Changing **Object type** only switches which baked
vertex/index buffers the single instanced draw uses.

## Models and vertex layout

The four selectable models are self-contained glTFs already in
`odin-gpu-assets`:

- `assets/models/sphere.gltf`
- `assets/models/teapot.gltf`
- `assets/models/torusknot.gltf`
- `assets/models/venus.gltf`

Each is baked once during `init` with the framework glTF loader. Node global
transforms are applied to positions; inverse-transpose transforms are applied
to normals and renormalized. All primitives of the selected model are combined
into one vertex/index pair. The baked vertex layout is 24 bytes:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `normal` | `[3]f32` | 12 | 1 (`Float32x3`) |

### Model normalization

The upstream sample uses the models at their raw scale, which works for the
default sphere but makes the teapot grid overlap: `teapot.gltf` is about `6.4`
units wide from spout to handle while the grid step is only `2.5`. The body is
about `4` units across, so the visual size is dominated by the spout-and-handle
extent.

This port intentionally fits each baked model into its grid cell instead of
copying that overlap bug. Every model is centered on its bounds and uniformly
scaled so its largest extent matches `model_fit_sizes`:

| Model | Raw max extent | Fit extent |
| --- | ---: | ---: |
| Sphere | 2.0 | 2.0 |
| Teapot | 6.43 | 3.0 |
| Torusknot | 1.86 | 2.0 |
| Venus | 2.02 | 2.0 |

The sphere, torusknot and venus stay close to their natural scale. The teapot's
`3.0` fit extent keeps the body close to the sphere's visual size while the
`45°` model rotation and `2.5` grid step leave clear space around each cell.

The object model matrix is a `-90°` rotation around Y, with an additional `45°`
for the teapot (`object_index == 1`), matching the reference.

## Y-up adaptation

The reference loads its models with `PreTransformVertices | FlipY` (Y-down
world), starts a first-person camera at `(10, 13, 1.8)` with rotation
`(-62.5, 90, 0)`, and places four point lights at Y `-7.5` (two animated). This
port keeps glTF geometry Y-up and uses:

- standard first-person world eye `(-10, 13, -1.8)` with mirrored pitch
  `(62.5, 90, 0)`, movement speed `4.0`, rotation speed `0.25`, 60-degree FOV
  and near/far `0.1/256`,
- mirrored light Y coordinates: static lights start at Y `+7.5`, light 0 keeps
  Y `+7.5` while orbiting XZ, and light 1's animated Y is `-sin(angle) * 20`,
- the same model Y rotation (`-90°`, `+45°` for the teapot), since a rotation
  around Y commutes with the Y mirror.

The camera eye uniform is the actual world-space eye (`camera.position`); the
reference's negated camera position maps to the same mirrored world point.

## Shaders

`pbr_basic.wgsl` contains one vertex/fragment pair:

- **Vertex stage:** transforms the baked mesh position by `ubo.model`, adds the
  per-instance `obj_pos` offset, computes world position, rotates the normal by
  `mat3(ubo.model)` and outputs `projection * view * worldPosition`. It forwards
  the per-instance roughness, metallic and base color to the fragment stage.
- **Fragment stage:** computes `N = normalize(normal)`,
  `V = normalize(cam_pos - world_pos)`, loops over all four
  `ubo_params.lights[i]`, evaluates the BRDF for each light direction and
  applies the ambient and gamma composition described above.

## Uniforms and bind group

`Matrices_Uniforms` is 208 bytes with 16-byte alignment (group 0, binding 0):

| Field | Type | Bytes | Purpose |
| --- | --- | --- | --- |
| `projection` | `mat4x4<f32>` | 64 | `[0, 1]` clip-depth projection |
| `model` | `mat4x4<f32>` | 64 | object Y rotation |
| `view` | `mat4x4<f32>` | 64 | camera view matrix |
| `cam_pos` | `vec3<f32>` | 12 | world-space camera eye (padded to 16-byte struct alignment) |

`Lights_Uniforms` is 64 bytes (group 0, binding 1):

| Field | Type | Bytes | Purpose |
| --- | --- | --- | --- |
| `lights` | `array<vec4<f32>, 4>` | 64 | four world-space point lights; `w` unused |

Both buffers live in one bind group layout. Binding 0 is visible to vertex and
fragment stages; binding 1 is visible only to the fragment stage.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui overlay (Material and Object type combos) and replays queued
   first-person camera input.
2. If the Material combo changed, updates the instance colors and rewrites the
   instance buffer.
3. Advances the light timer, updates the four lights and uploads
   `Lights_Uniforms`.
4. Advances the camera, computes the object rotation, converts the projection
   from `[-1, 1]` to `[0, 1]` near depth, and uploads `Matrices_Uniforms`.
5. Begins the scene pass, binds the scene bind group, mesh vertex/index buffers
   and instance buffer (slot 1), then draws all 49 instances in one indexed draw
   call with `render_pass_draw_indexed(..., index_count, GRID_COUNT, ...)`.
6. Renders the ImGui overlay in the same pass, submits and presents.

## Controls

- **Material** combo: selects Gold, Copper, Chromium, Nickel, Titanium, Cobalt,
  Platinum, White, Red, Blue or Black base color.
- **Object type** combo: selects Sphere, Teapot, Torusknot or Venus.
- **W/A/S/D** or **arrow keys**: move the first-person camera.
- **Mouse drag**: look around (framework first-person camera input).

## Running

```shell
python build.py pbr_basic run
```

Web builds:

```shell
python build.py pbr_basic web
python build.py pbr_basic web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Physical Based Shading Basics](pbr_basic.png)
