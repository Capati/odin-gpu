# Indirect Rendering

Renders a dense tropical forest of 12 plant meshes with 2048 instances each
(24576 objects total) from one combined vertex/index buffer, one per-instance
vertex buffer and an indirect draw-command buffer. The ImGui **Statistics**
panel reports the object count. Ported from SaschaWillems/Vulkan's
`indirectdraw` sample.

## What this example teaches

- Indirect draw commands: a `Draw_Indexed_Indirect_Command` record (20 bytes)
  stores index count, instance count, first index, vertex offset and first
  instance. The records are uploaded to a `{.Indirect, .Copy_Dst}` buffer and
  consumed by `render_pass_draw_indexed_indirect`.
- Combined glTF geometry: the plants file contains 12 mesh nodes; all of their
  primitives are baked into one vertex and one index buffer, and each indirect
  command records the rebased index range for one node. This lets one vertex
  buffer serve every plant mesh.
- Instanced vertex attributes: a second vertex buffer with `.Instance` step
  mode supplies each plant's world position, Y rotation, random scale and
  texture-array layer (`Sint32`), matching the reference's second input binding.
- Texture arrays with cutouts: a 12-layer 512x512 KTX texture array supplies
  foliage colors with alpha-cutout discard, selected per instance through a
  flat `i32` varying.
- First-person camera input and a minimal Statistics overlay.

## Assets

All assets come from `odin-gpu-assets`:

| Asset | Shape | Notes |
| --- | --- | --- |
| `assets/models/plants.gltf` | 12 nodes/meshes, 9372 verts, 26610 indices | 12 plant meshes |
| `assets/models/plane_circle.gltf` | 191 verts, 192 indices | circular ground plane |
| `assets/models/sphere.gltf` | 2399 verts, 13536 indices | sky sphere |
| `assets/textures/texturearray_plants_rgba.ktx` | 512x512 RGBA8, 12 layers, 10 mips | plants |
| `assets/textures/ground_dry_rgba.ktx` | 512x512 RGBA8, 10 mips | ground |

`plants.gltf` and `plane_circle.gltf` embed their binary buffers as base64 data
URIs. The plant and ground KTX files contain full mip chains. Both samplers use
linear min/mag/mipmap filtering, repeat addressing, LOD 0..mip count and 8x
anisotropy (the portable framework sampler defaults).

## Baked scene geometry

The reference loads all three models with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`. This Y-up port keeps
glTF geometry unflipped and applies each node's global transform directly:

- The plant glTF nodes carry a rotation that puts their Y-down meshes upright,
  so direct node transforms produce the reference Y-up forest.
- Each plant vertex is `Scene_Vertex` (44 bytes), matching the reference
  `vkglTF::Vertex` attributes used by the shaders:

| Field | Type | Offset | Location | Purpose |
| --- | --- | ---: | ---: | --- |
| `position` | `vec3` | 0 | 0 | object-space position |
| `normal` | `vec3` | 12 | 1 | object-space normal |
| `uv` | `vec2` | 24 | 2 | base texture coordinate |
| `color` | `vec3` | 32 | 3 | default white * material base color |

The 12 plant materials all use white vertex color except the palm material,
which keeps `(1,1,1)` while the other plants are multiplied by `0.64`. The
ground node is scaled by 25 and the sky sphere uses identity transforms.

Because `gltf_gpu.bake` combines primitives without exposing their index
ranges, `load_plants` walks the loaded source model directly using the same
primitive-rebasing rules:

1. Each mesh node appends its vertices and rebased indices to the combined
   arrays.
2. For each node with a mesh, the first primitive's `(first_index,
   index_count)` is stored. (The plants file has one primitive per mesh node.)
3. A command is emitted in glTF node order with
   `instance_count = 2048`, `first_index = range start`, `vertex_offset = 0`
   and `first_instance = commandIndex * 2048`.

The ground plane and sky sphere are loaded through `gltf_gpu.load_model` with
the same `bake_scene_vertex` callback.

## Buffers and uniforms

`Instance_Data` is the per-instance vertex layout (32 bytes):

| Field | Type | Offset | Location | Purpose |
| --- | --- | ---: | ---: | --- |
| `pos` | `vec3` | 0 | 4 | world position on the forest floor |
| `rot` | `vec3` | 12 | 5 | Euler rotation (only Y is randomized) |
| `scale` | `f32` | 24 | 6 | instance scale in `[1, 3]` |
| `tex_index` | `i32` | 28 | 7 | texture-array layer / plant type |

`Draw_Indexed_Indirect_Command` matches
`VkDrawIndexedIndirectCommand` and WebGPU's indexed indirect layout (20 bytes):

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `index_count` | `u32` | 0 | indices to draw for this plant mesh |
| `instance_count` | `u32` | 4 | instances in this command (2048) |
| `first_index` | `u32` | 8 | rebased index offset into the combined buffer |
| `vertex_offset` | `i32` | 12 | signed vertex base offset (0) |
| `first_instance` | `u32` | 16 | first instance in the instance buffer |

The indirect buffer is created with `{.Indirect, .Copy_Dst}`. The instance and
indirect command buffers are uploaded once at startup; the host never rewrites
them per frame.

`Graphics_Uniforms` is a 128-byte uniform block:

| Field | Type | Offset | Value |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `modelview` | `mat4x4<f32>` | 64 | camera view matrix |

## Instance distribution

The reference seeds `std::default_random_engine` with the wall clock unless its
benchmark flag is active. This port uses a deterministic xorshift32 generator
with seed `0x9E3779B9`, preserving the reference sampling formulas verbatim:

```text
theta    = 2 * pi * U
phi      = acos(1 - 2 * U)
rotation = (0, pi * U, 0)
position = (sin(phi) * cos(theta), 0, cos(phi)) * 25
scale    = 1 + 2 * U
texIndex = floor(objectIndex / 2048)
```

Each group of 2048 instances shares one texture-array layer and one indirect
command, so both the command order and the texture layer index select the same
plant type.

## Indirect drawing and backends

The plants pipeline binds two vertex buffers and one index buffer:

- slot 0: a `.Vertex`-stepped `Scene_Vertex` buffer from the combined plant mesh
- slot 1: a `.Instance`-stepped `Instance_Data` buffer
- index buffer: `.Uint32` indices into the combined plant vertex buffer

The reference issues one multi-draw indirect call when `multiDrawIndirect` is
available and falls back to one indirect call per command otherwise. WebGPU's
core API exposes single indirect draws (multi-draw is an optional feature), so
this port issues one `render_pass_draw_indexed_indirect` call per command on
every backend, using byte offsets `commandIndex * 20` into the same indirect
buffer.

Non-zero `firstInstance` values in indirect draws require the optional
`.Indirect_First_Instance` device feature on WebGPU. The example requests it in
`optional_features` and checks `device_has_feature`. When the feature is
unavailable, the example falls back to the same number of direct indexed draws
using the command records stored on the CPU and reports the fallback under
**Info** in the overlay. Every draw still covers all 24576 plant objects.

## Shaders and pipelines

All three pipelines share one bind group layout:

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | `GraphicsUniforms` uniform buffer | vertex |
| 1 | plant texture-array sampler | fragment |
| 2 | plant `texture_2d_array<f32>` view | fragment |
| 3 | ground sampler | fragment |
| 4 | ground `texture_2d<f32>` view | fragment |

The reference uses combined `sampler2DArray` and `sampler2D` bindings; WGSL has
no combined image samplers, so each is split into a sampler and a texture
binding. The sky shader references only binding 0.

`indirect_draw.wgsl` renders instanced plants:

- Vertex input locations 0..3 are `Scene_Vertex`; locations 4..7 are
  `Instance_Data` in `.Instance` step mode.
- The reference builds X/Y/Z rotation matrices from `instanceRot` and
  multiplies positions and normals with GLSL row-vector multiplication. WGSL
  uses column vectors, so the shader builds the same matrices column by column
  and applies their transposes (`transpose(rot) * v`).
- `outLightVec = (0, -5, 0) - pos` and `outViewVec = -pos` match the reference
  light and view vectors.
- The fragment stage samples the array layer with a flat `i32` index, discards
  texels with alpha below `0.5`, then computes
  `(0.65 + max(dot(N, L), 0) * inColor) * color.rgb`.

`indirect_draw_ground.wgsl` repeats the ground UV by 32 and samples the dry
ground texture. `indirect_draw_sky.wgsl` rotates the sky sphere by the upper 3x3
of the view matrix (ignoring camera translation), then blends
`(0.93, 0.9, 0.81)` to `(0.35, 0.5, 1.0)` with
`min(0.5 - (v + 0.05), 0.5) / 0.15 + 0.5`.

Pipeline state:

| Pipeline | Vertex buffers | Culling | Depth write | Depth test |
| --- | --- | --- | --- | --- |
| plants | mesh slot 0 + instance slot 1 | none | on | `Less_Equal` |
| ground | mesh slot 0 | back | on | `Less_Equal` |
| sky | mesh slot 0 | front | off | `Less_Equal` |

The scene pass clears color to `(0.18, 0.27, 0.5, 1.0)`, draws the sky sphere
first, then the ground, then the plant forest through the indirect commands,
and finally renders the ImGui overlay.

## Camera

The reference uses a first-person camera at position `(0.4, 1.25, 0)`, rotation
`(-12, 159, 0)`, 60-degree FOV, near/far `0.1/512` and movement speed 5. In the
reference's flipped-model setup the pitch looks slightly downward for this
scene; the port keeps the glTF Y-up world and uses the corresponding Y-up pitch
`(12, 159, 0)` at the same position and clip planes. The projection is
converted to `[0, 1]` near depth before upload. Mouse look/WASD movement use the
framework first-person camera controls.

## Frame flow

1. `init` checks `.Indirect_First_Instance`, loads the plant source model while
   recording the indirect commands, and loads the ground and sky models.
2. `init_instances_and_indirect` generates deterministic instance data and
   uploads the instance and indirect command buffers.
3. `init_textures` loads the plant texture array and ground texture and creates
   their samplers.
4. `init_uniforms`, `init_layouts` and `init_bind_group` create the scene
   resources; `init_pipelines` builds the plants, ground and sky pipelines.
5. `init_camera`, `init_depth_texture` and the ImGui overlay set up the scene.
6. Each frame updates the overlay and camera, uploads the projection/view
   uniforms, records the scene pass, and submits/presents.

## Backend requirements

This example needs indexed indirect draw commands, supported on Vulkan,
Direct3D 11, desktop OpenGL 4.3+ (single indirect draws) and browser WebGPU.
WebGL2 / OpenGL ES 3.0 has no indirect draw support, so there is no WebGL2
variant. No required device features are used; `.Indirect_First_Instance` is
requested optionally with a direct-draw fallback.

## Running

```shell
python build.py indirect_draw run
```

The offline shaders live in `shaders/` as `.wgsl` sources plus generated
`.odsp` packages. Regenerate them after editing WGSL with:

```shell
python examples/build_shaders.py indirect_draw
```

Build the shader-package path with:

```shell
python build.py indirect_draw run -define:ODIN_SHADER_PACKAGE=true
```

## Screenshot

![Indirect Rendering](indirect_draw.png)

## Ref

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/indirectdraw
