# Compute Shader Cloth Simulation

Simulates a 60x60 cloth particle grid held together by horizontal, vertical and
diagonal springs with 64 compute substeps per frame, colliding with a sphere at
the origin, then draws the compute-written storage buffer directly as a vertex
buffer. The ImGui **Simulate wind** checkbox adds deterministic sideways wind
and **Pause (P)** or the `P` key freezes the simulation. Ported from
SaschaWillems/Vulkan's `computecloth` sample.

## What this example teaches

- Multiple compute dispatches per frame with ping-pong storage buffers:
  `cs_simulate` reads `particle_in` and writes `particle_out`, and alternating
  bind groups swap the two buffers for each of the 64 simulation substeps.
- Compute-written storage buffers used directly as vertex buffers: the same
  `Particle` array is bound to the render pass as an ordinary vertex buffer with
  no copy or staging pass.
- Two compute entry points sharing one WGSL simulation helper (`cs_simulate`
  and `cs_normals`) so the final substep statically enables normal calculation
  without an in-pass immediate update.
- Combined scene rendering: a baked glTF collision sphere and the cloth share
  one depth attachment, one graphics uniform block and one bind group layout,
  while the cloth samples a 1024x1024 KTX texture.
- Porting a triangle-strip cloth mesh with primitive restart (`0xFFFFFFFF`) to
  WebGPU's triangle-list model by expanding the grid into an equivalent index
  buffer.
- Deterministic wind: a persistent xorshift32 generator and the reference's
  wrapped timer drive the sideways gravity impulse, keeping captures repeatable.

## Assets

Both assets come from `odin-gpu-assets`:

| Asset | Shape | Notes |
| --- | --- | --- |
| `assets/models/sphere.gltf` | 2399 vertices, 13536 indices | collision sphere |
| `assets/textures/webgpu_cloth_rgba.ktx` | `1024x1024` RGBA8, 1 mip | WebGPU cloth texture |

The sphere is loaded through the framework glTF baker with a 24-byte
position + normal vertex. Each node's global transform is applied to positions
and its inverse transpose to normals; the sphere is symmetric, so the reference
`FlipY` pre-transform is not needed in the port's Y-up world.

The cloth texture uses the reference `vks::Texture2D::loadFromFile` sampler
defaults: linear filtering, repeat addressing, anisotropy 8 and one mip level.

## Buffers and uniforms

`Particle` matches the reference struct and the WGSL storage layout (64 bytes):

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `pos` | `vec4<f32>` | 0 | xyz world position, `w` 1.0 |
| `vel` | `vec4<f32>` | 16 | xyz velocity, `w` 0.0 |
| `uv` | `vec4<f32>` | 32 | xy cloth texture coordinate |
| `normal` | `vec4<f32>` | 48 | xyz calculated vertex normal |

Both cloth buffers are created with `{.Storage, .Vertex, .Copy_Dst}` and
initialized with identical particle data so each ping-pong buffer is well
defined on the first frame. Starting from read set 0 and toggling before each
substep leaves the final 64-substep result in buffer 1, which the render pass
binds as its vertex buffer.

Particles are laid out column-major as `i + j * GRID_SIZE` spanning 5x5 units
in XZ, with `uv = (1 - du * i, dv * j)` matching the reference's swapped and
rotated cloth mapping. In the reference's Y-down world the cloth starts at
`y = -2` and gravity is `(0, 9.8, 0)`; this port mirrors the world into the
framework's Y-up space, so the cloth starts at `y = +2` with gravity
`(0, -9.8, 0)`.

`ComputeUniforms` is an 80-byte uniform block:

| Field | Type | Offset | Value |
| --- | --- | ---: | --- |
| `delta_t` | `f32` | 0 | clamped frame delta scaled by 0.0025 |
| `particle_mass` | `f32` | 4 | 0.1 |
| `spring_stiffness` | `f32` | 8 | 2000.0 |
| `damping` | `f32` | 12 | 0.25 |
| `rest_dist_h` | `f32` | 16 | `5 / 59` |
| `rest_dist_v` | `f32` | 20 | `5 / 59` |
| `rest_dist_d` | `f32` | 24 | diagonal rest length |
| `sphere_radius` | `f32` | 28 | 1.0 |
| `sphere_pos` | `vec4<f32>` | 32 | `(0, 0, 0, 0)` |
| `gravity` | `vec4<f32>` | 48 | `(0, -9.8, 0, 0)` plus wind x/z |
| `particle_count` | `vec2<u32>` | 64 | `(60, 60)` |
| padding | 8 bytes | 72 | 16-byte struct tail padding |

Frame delta is clamped to `0.02` and scaled by `0.0025`, matching the reference
`Compute::UniformData`, and `delta_t` is zero while paused. The timer advances
at `dt * 0.25` and wraps into `[0, 1]`. When wind is enabled, two xorshift32
samples produce values in `[1, 12]` whose difference scales `cos`/`sin` of the
wrapped angle into the gravity x/z components.

`GraphicsUniforms` is a 144-byte uniform block:

| Field | Type | Offset | Value |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `view` | `mat4x4<f32>` | 64 | camera view matrix |
| `light_pos` | `vec4<f32>` | 128 | fixed world-space light position |

## Cloth geometry and indices

The reference builds the cloth mesh as triangle strips between rows with a
`0xFFFFFFFF` primitive-restart index between strips. WebGPU has no primitive
restart, so `init_cloth_buffers` expands each grid cell into two triangles and
uploads an equivalent triangle-list `u32` index buffer:

```text
top_left     top_right
   +-----------+          triangles:
   | \         |            (top_left, bottom_left, top_right)
   |   \       |            (bottom_left, bottom_right, top_right)
   |     \     |
   +-----------+
bottom_left  bottom_right
```

The index buffer has `59 * 59 * 6 = 20886` indices and uses `{.Index,
.Copy_Dst}`. The cloth pipeline uses `Triangle_List` topology with no culling.

## Compute passes

`compute_cloth_compute.wgsl` declares one bind group:

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | `particle_in` storage buffer (`read`) | compute |
| 1 | `particle_out` storage buffer (`read_write`) | compute |
| 2 | `ComputeUniforms` uniform buffer | compute |

Two bind groups are created for ping-pong: group 0 reads buffer 0 and writes
buffer 1; group 1 reads buffer 1 and writes buffer 0. Both entry points use
`@workgroup_size(10, 10, 1)` and each dispatch covers the 60x60 grid with
`6 x 6 x 1` workgroups. The helper `simulate(global_id, calculate_normals)`
runs on each invocation:

1. Read the current particle and start the force from `gravity * particle_mass`.
2. Add spring forces from horizontal, vertical and diagonal neighbors inside
   the grid. Each spring force is
   `normalize(p0 - p1) * stiffness * (length(p0 - p1) - rest_dist)`.
3. Add damping `-damping * velocity`, compute acceleration
   `force / particle_mass`, and integrate semi-implicitly:
   `out_pos = pos + vel * dt + 0.5 * acceleration * dt * dt` and
   `out_vel = vel + acceleration * dt`.
4. If a particle moves inside `sphere_radius + 0.01`, push it back to that
   radius along its current offset and zero its velocity.
5. On `cs_normals` only, sum face normals of the surrounding grid cells from
   the pre-step positions, normalize and negate the result to compensate for
   the Y-mirrored cross-product handedness.

`cs_simulate` runs the first 63 substeps and `cs_normals` runs the last one.
Using two entry points removes the need for the reference `calculateNormals`
push constant and keeps the whole 64-substep loop inside one compute pass.

## Render pass and shaders

`compute_cloth.wgsl` declares one bind group:

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | `GraphicsUniforms` uniform buffer | vertex |
| 1 | cloth sampler | fragment |
| 2 | cloth texture | fragment |

The reference uses one combined `sampler2D`; WGSL splits it into separate
sampler and texture bindings. The cloth pipeline binds the final particle
buffer as a single vertex buffer with stride 64:

| Location | Attribute | Format | Offset |
| ---: | --- | --- | ---: |
| 0 | `in_pos` | `Float32x3` | 0 |
| 1 | `in_uv` | `Float32x2` | 32 |
| 2 | `in_normal` | `Float32x3` | 48 |

The vertex shader transforms position with the view and projection matrices
and passes world-space light and view vectors. The fragment shader samples the
cloth texture, computes `diffuse = max(dot(n, l), 0.15)` and a
`pow(max(dot(r, v), 0.0), 8.0) * 0.2` specular term, returning
`diffuse * color + specular`.

`compute_cloth_sphere.wgsl` shares the same render bind group layout and uses
only binding 0. It shades the baked sphere with gray `0.5` color, the same
`diffuse = max(dot(n, l), 0.15)` term and a
`pow(max(dot(r, v), 0.0), 32.0)` specular term. Both pipelines use depth
testing with depth writes and `Less_Equal`, no culling and the framework's
multisample state; the render pass clears color to black and clears depth.

## Camera

The reference uses a look-at camera at translation `(0, 0, -5)` with rotation
`(-30, -45, 0)`, 60-degree FOV and near/far `0.1/512`. Mirroring the world Y
axis for the framework's Y-up space flips the pitch to `+30` degrees while
yaw and roll keep their signs. The port places the orbit camera at radius 5
with rotation `(30, -45, 0)` targeting the origin, uses the same FOV and near/far
planes and converts the projection to `[0, 1]` near depth before upload. The
fixed world-space light position is mirrored to `(-2, -4, -2, 1)`.

## Frame flow

1. `init` initializes pause/wind state and the deterministic xorshift seed.
2. `init_cloth_buffers` builds the particle grid, both ping-pong buffers and
   the expanded triangle-list index buffer.
3. `init_sphere_model`, `init_texture` and `init_uniforms` load the sphere,
   cloth texture, sampler, uniform buffers and reference defaults.
4. `init_layouts`, `init_bind_groups` and `init_pipelines` create the compute
   and render resources, including both `cs_simulate` and `cs_normals`
   pipelines.
5. `init_camera`, `init_depth_texture` and the ImGui overlay set up the scene.
6. Each frame updates the ImGui overlay and camera, uploads both uniform
   blocks, runs the 64-substep compute pass, then renders the sphere, draws the
   cloth with the index buffer and writes the ImGui overlay.

## Backend requirements

This example needs compute shaders and storage buffers, which are available on
Vulkan, Direct3D 11, desktop OpenGL 4.3+ and browser WebGPU. WebGL2 /
OpenGL ES 3.0 has no compute shaders or storage resources, so there is no
WebGL2 variant. No optional device features are required.

The cloth buffers are read as shader storage resources and written as storage
UAVs on alternating dispatches while also serving as vertex buffers. On
Direct3D 11 the backend clears compute input/output bindings before a bind
group swap moves the same buffer between the two roles, avoiding a
simultaneous SRV/UAV binding hazard.

## Running

```shell
python build.py compute_cloth run
```

The offline shaders live in `shaders/` as `.wgsl` sources plus generated
`.odsp` packages. Regenerate them after editing WGSL with:

```shell
python examples/build_shaders.py compute_cloth
```

Build the shader-package path with:

```shell
python build.py compute_cloth run -define:ODIN_SHADER_PACKAGE=true
```

## Screenshot

![Compute Shader Cloth Simulation](compute_cloth.png)

## Ref

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/computecloth
