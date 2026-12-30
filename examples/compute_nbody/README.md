# Compute N-Body System

Simulates 6 attractors of 4096 particles each with two compute passes and draws
the resulting positions as additive instanced billboards. The ImGui
**Pause (P)** checkbox or `P` key freezes the simulation. Ported from
SaschaWillems/Vulkan's `computenbody` sample.

## What this example teaches

- Two compute passes sharing one read/write storage buffer and one compute
  uniform block: `cs_calculate` accumulates gravitational acceleration and
  updates velocities, then `cs_integrate` advances positions from the new
  velocities.
- Workgroup shared memory: each calculate workgroup caches particle positions
  in a 1024-entry `vec4<f32>` `var<workgroup>` array (16 KiB) and synchronizes
  with `workgroupBarrier()` between loading and reading it.
- Using a compute-written storage buffer directly as a per-instance vertex
  buffer: the same `Particle` array is bound to the render pass with no copy or
  staging pass.
- GPU particle billboards: WebGPU has no `gl_PointSize` or `gl_PointCoord`, so
  each particle expands into a screen-facing quad whose pixel size follows the
  reference point-size projection formula.
- Additive particle blending (`One`/`One` color, `SrcAlpha`/`DstAlpha` alpha),
  a gradient ramp sampled by each particle's wrapped `vel.w` coordinate, and
  two KTX textures loaded through `ktx_app`.
- Deterministic particle initialization with a xorshift32 generator and
  Box-Muller normal transform instead of the reference's `time(nullptr)` seed,
  keeping captures reproducible across backends.

## Assets

Both textures come from `odin-gpu-assets`:

| Asset | Shape | Notes |
| --- | --- | --- |
| `assets/textures/particle01_rgba.ktx` | `64x64` RGBA8, 1 mip | particle sprite |
| `assets/textures/particle_gradient_rgba.ktx` | `256x1` RGBA8, 1 mip | color ramp |

The gradient KTX is a KTX1 1D texture (`pixelHeight == 0`). It is loaded with
`Ktx_Texture_Options.promote_1d_to_2d = true` so it becomes a `256x1` 2D
texture for cross-backend portability. Both textures use one shared sampler
with linear filtering and repeat addressing, matching the reference default
`vks::Texture2D` sampler.

## Buffers and uniforms

`Particle` matches the reference struct and the WGSL storage layout (32 bytes):

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `pos` | `vec4<f32>` | 0 | xyz position, `w` mass |
| `vel` | `vec4<f32>` | 16 | xyz velocity, `w` gradient ramp coordinate |

The particle buffer is created with `{.Storage, .Vertex, .Copy_Dst}`:
compute writes it as storage, and the render pass binds it as an instanced
vertex buffer with `pos` at location 0 and `vel` at location 1.

`ComputeUniforms` is a 32-byte uniform block:

| Field | Type | Offset | Value |
| --- | --- | ---: | --- |
| `delta_t` | `f32` | 0 | frame delta scaled by 0.05 |
| `particle_count` | `u32` | 4 | 24576 (`6 * 4096`) |
| `gravity` | `f32` | 8 | 0.002 |
| `power` | `f32` | 12 | 0.75 |
| `soften` | `f32` | 16 | 0.05 |
| `pad` | `f32[3]` | 20, 24, 28 | 16-byte tail padding |

`FrameUniforms` is a 144-byte uniform block carrying the projection matrix,
view matrix and framebuffer dimensions used by the billboard vertex shader.

## Particle initialization

The deterministic seed is `0x9E3779B9`. The six attractors are at
`(5,0,0)`, `(-5,0,0)`, `(0,0,5)`, `(0,0,-5)`, `(0,4,0)` and `(0,-8,0)`:

- The first particle of each attractor group is a heavy center at 1.5x the
  attractor position with mass 90000 and zero velocity.
- The remaining 4095 particles per group start around their attractor with a
  normal-distributed offset scaled by 0.75 and the reference's
  `position.y *= 2.0 - len * len` adjustment preserved verbatim.
- Their velocity is the cross product of the offset with the angular vector
  `(0.5, 1.5, 0.5)` (negated for odd attractor indices) plus a small normal
  jitter, and their mass is a normal-distributed value in roughly `[0, 75]`.
- Every particle in attractor group `i` gets the gradient coordinate
  `i / 6`, wrapped during the simulation.

## Compute passes

`compute_nbody_compute.wgsl` declares one bind group:

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | particles storage buffer (`read_write`) | compute |
| 1 | `ComputeUniforms` uniform buffer | compute |

Both entry points use `@workgroup_size(256, 1, 1)`. `DISPATCH_COUNT` is
`24576 / 256 = 96` workgroups.

`cs_calculate` runs in 256-thread workgroups with a 1024-entry
`var<workgroup>` position cache:

1. Cache the invocation's own particle `pos` and `vel` (zeros when out of
   range) and start with zero acceleration.
2. For each chunk starting at `i`, load `particles[i + local_id.x].pos` into
   `shared_data[local_id.x]`, then `workgroupBarrier()`.
3. Sum over `j = 0..<256`: `acceleration += gravity * d * other.w /
   pow(dot(d, d) + soften, power)` where `d = other.xyz - position.xyz`.
4. `workgroupBarrier()` again and advance the chunk by `SHARED_DATA_SIZE`
   (1024). This preserves the reference shader's loop step and its 256-entry
   loads per chunk into the 1024-entry array.
5. Update the velocity (`v += delta_t * acceleration`), advance the gradient
   coordinate by `0.1 * delta_t` and wrap it by subtracting 1.0 when it
   exceeds 1.0.

`cs_integrate` advances each particle position with
`pos.xyz += delta_t * vel.xyz`, preserving mass and the gradient coordinate.

The 16 KiB shared array matches the default WebGPU workgroup-storage limit.
The reference picks
`min(1024, maxComputeSharedMemorySize / sizeof(vec4))`; this port fixes it at
1024.

## Render pass and billboards

`compute_nbody.wgsl` declares one bind group:

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | `FrameUniforms` uniform buffer | vertex |
| 1 | particle sampler | fragment |
| 2 | particle sprite texture | fragment |
| 3 | gradient sampler | fragment |
| 4 | gradient ramp texture | fragment |

The reference uses combined `sampler2D` bindings. WGSL has no combined image
sampler, so each sampler and texture is a separate binding here; the same
sampler object is bound at bindings 1 and 3.

Each particle instance draws a six-vertex quad with no culling and additive
blending:

- color: `One`/`One`, add
- alpha: `SrcAlpha`/`DstAlpha`, add

The vertex shader projects the particle position into view and clip space. The
reference `gl_PointSize` formula is reproduced with `sprite_size = 0.005 *
pos.w`, projected onto the clip plane and clamped to `[1, 128]` pixels, then
expanded into NDC corner offsets using `screen_dim`. The quad UV corners match
`gl_PointCoord` with `(0, 0)` at the sprite's top-left. The fragment shader
samples the gradient ramp at `(vel.w, 0.0)` and the particle sprite at the quad
UV, multiplies the two RGB values and returns alpha 0.0 like the reference.
There is no depth attachment.

## Camera

The reference uses a look-at camera at translation `(0, 0, -14)` with rotation
`(-26, 75, 0)`, 60-degree FOV and near/far `0.1/512`. Because the particle
world is procedural rather than loaded from flipped glTF assets, the port
keeps the reference coordinates directly: the orbit camera targets the origin
at radius 14 with the same rotation, which produces the same view matrix.
The framework's projection is converted to `[0, 1]` near depth before upload.
Mouse wheel/zoom/pan speeds are scaled from the orbit radius so camera
inspection is reasonable at this scene scale.

## Frame flow

1. `init_textures` loads both KTX textures and creates the shared sampler.
2. `init_particles` seeds the 24576 particles and uploads the storage/vertex
   buffer.
3. `init_uniform_buffers` creates the compute and frame uniform buffers.
4. `init_layouts` and `init_bind_groups` create the compute and render bind
   groups over the shared resources.
5. `init_pipelines` creates `cs_calculate`, `cs_integrate` and the billboard
   render pipeline.
6. Each frame: update ImGui and camera state, upload the compute and frame
   uniforms, dispatch `cs_calculate`, dispatch `cs_integrate`, then render all
   particles as instanced billboards followed by the ImGui overlay.

## Backend requirements

This example needs compute shaders and storage buffers, supported by Vulkan,
Direct3D 11, desktop OpenGL 4.3+ and browser WebGPU. WebGL2 / OpenGL ES 3.0
has no compute shaders or storage resources, so there is no WebGL2 variant.
No optional device features are required.

On Direct3D 11 the HLSL backend zeroes workgroup arrays with thread-distributed
lvalue loops instead of assigning an aggregate temporary, keeping the shader's
register count and compile time low enough for real-time dispatch.

## Running

```shell
python build.py compute_nbody run
```

The offline shaders live in `shaders/` as `.wgsl` sources plus generated
`.odsp` packages. Regenerate them after editing WGSL with:

```shell
python examples/build_shaders.py compute_nbody
```

Build the Vulkan package path with:

```shell
python build.py compute_nbody run -define:ODIN_SHADER_PACKAGE=true
```

## Screenshot

![Compute N-Body System](compute_nbody.png)

## Ref

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/computenbody
