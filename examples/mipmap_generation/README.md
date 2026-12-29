# Runtime Mip Map Generation

Loads a 512×512 metal plate texture that stores only its base mip level, builds
the full 10-level mip chain on the GPU at runtime, and renders it on a lit
tunnel mesh. The ImGui overlay switches between no mipmaps, bilinear mipmapping
and anisotropic mipmapping, and exposes a LOD-bias slider so the generated
levels can be inspected directly.

## What this example teaches

- Loading a KTX file with only level 0 and allocating a full mip chain
  (`gpu.max_mip_levels(512, 512) = 10`) through the opt-in `ktx_app` loader's
  `generate_mipmaps` option.
- Building each mip level on the GPU by rendering a fullscreen triangle from a
  single-level view of level `i - 1` into a single-level view of level `i`
  (`base_mip_level` / `mip_level_count` on `Texture_View_Descriptor`). This is
  the WebGPU-portable equivalent of the reference sample's `vkCmdBlitImage`
  chain.
- Comparing three sampler configurations on the same texture view: no
  mipmaps (`lod_max_clamp = 0`), bilinear mip filtering, and 16× anisotropic
  filtering.
- Applying an ImGui-driven LOD bias with `textureSampleBias` so raising the
  slider visibly selects coarser generated mip levels.

## Texture asset and runtime mip generation

`assets/textures/metalplate_nomips_rgba.ktx` is a KTX1 RGBA8 512×512 texture
with one mip level. It is loaded with:

```odin
load_err := ktx_app.ktx_texture_init_from_file(
    &state.texture,
    ctx.device,
    ctx.queue,
    TEXTURE_PATH,
    {
        label = TITLE + " - runtime mipmapped metal plate",
        generate_mipmaps = true,
    },
)
```

With `generate_mipmaps = true`, the KTX loader:

1. Requires a 2D single-layer source with only its base level, and computes
   `mip_levels = gpu.max_mip_levels(width, height)`.
2. Creates the GPU texture with that mip count and usage
   `{.Texture_Binding, .Render_Attachment, .Copy_Dst}` (the generator samples
   source views and renders into destination views).
3. Uploads level 0 with `queue_write_texture`.
4. Calls `fw_utils.generate_mipmaps(...)` from the shared
   `examples/framework/utils` package (`mipmap.odin` + `mipmap.wgsl`), which
   creates a temporary generator, builds all remaining levels and releases it.

The shared generator (`utils.Generator`) creates one fullscreen-triangle
pipeline (`mipmap.wgsl`), a linear clamp-to-edge sampler, and caches a render
pipeline per destination format. The framework's `app.generate_mipmaps`
(`examples/framework/mipmap_generator.odin`) caches a generator in
`Application.mipmap_generator` for `app.texture_init(... generate_mipmaps =
true)`, while `ktx_app` uses the one-shot `fw_utils.generate_mipmaps` with its
explicit device/queue so it never imports the parent `application` package.
For each level `1..mip_level_count-1` the generator creates:

- a source view of the previous level: `base_mip_level = level - 1`,
  `mip_level_count = 1`, usage `.Texture_Binding`;
- a destination view of the current level: `base_mip_level = level`,
  `mip_level_count = 1`, usage `.Render_Attachment`;
- a bind group with the generator sampler and the source view.

It then renders a fullscreen triangle into the destination view, submits one
command buffer per level so the next level can sample the just-written previous
level, and releases the per-level views and bind group. The cached framework
generator is released during framework shutdown; `app.texture_init(...
generate_mipmaps = true)` uses the same helper.

## Samplers

Three samplers are created with linear min/mag/mipmap filters and mirrored
repeat addressing in all axes, matching the reference:

| Sampler | `lod_max_clamp` | `anisotropy_clamp` | Result |
| --- | --- | --- | --- |
| 0 — No mip maps | 0 | 1 | Always samples LOD 0; shimmer/aliasing on the tunnel walls |
| 1 — Mip maps (bilinear) | mip count (10) | 1 | Smooths the generated chain with trilinear filtering |
| 2 — Mip maps (anisotropic) | mip count (10) | 16 | Default; sharpens oblique tunnel-wall texels with anisotropic filtering |

## Bind group layout

One bind group holds the uniform block and three texture/sampler pairs:

| Binding | Resource | Stage | Purpose |
| --- | --- | --- | --- |
| 0 | `Frame_Uniforms` uniform buffer | Vertex + Fragment | Camera, model rotation, LOD bias and sampler index |
| 1 | `texture_2d<f32>` view (10 mips) | Fragment | Texture paired with the no-mipmaps sampler |
| 2 | Filtering sampler (max LOD 0) | Fragment | No-mipmaps sampler |
| 3 | `texture_2d<f32>` view (10 mips) | Fragment | Texture paired with the bilinear sampler |
| 4 | Filtering sampler (max LOD 10) | Fragment | Bilinear mipmapped sampler |
| 5 | `texture_2d<f32>` view (10 mips) | Fragment | Texture paired with the anisotropic sampler |
| 6 | Filtering sampler (max LOD 10, 16×) | Fragment | Anisotropic mipmapped sampler |

All three texture bindings point at the same full-chain view. The reference
uses a Vulkan `samplers[3]` descriptor array and indexes it with a uniform; WGSL
has no dynamic index into a sampler array, and GLSL ES 3.00 / WebGL2 require
each texture binding to have one combined sampler uniform. Three explicit
pairs satisfy both constraints and work on every backend.

## Frame uniforms

`Frame_Uniforms` matches the reference `UniformData` block (224 bytes with
16-byte alignment):

```text
projection      mat4   64 bytes   [0, 1] clip-depth projection
view            mat4   64 bytes
model           mat4   64 bytes   per-frame rotation about X
viewPos         vec4   16 bytes   world-space camera eye position
lodBias         f32     4 bytes   ImGui LOD-bias slider
samplerIndex    i32     4 bytes   0 = no mipmaps, 1 = bilinear, 2 = anisotropic
padding                 8 bytes   reaches the 16-byte struct alignment
```

## Mesh and vertex layout

`assets/models/tunnel_cylinder.gltf` has a single cylinder mesh (26 vertices,
36 indices) with POSITION, TEXCOORD_0 and NORMAL
attributes. The example bakes the glTF node transform (a −90° Z rotation and
non-uniform scale) into world-space positions and inverse-transpose
world-space normals, keeping glTF's Y-up convention rather than mirroring
vertices like the reference's `FlipY` loader. The cylinder becomes a tunnel
along X from −50 to 50, and the camera sits inside it at `(-40.75, 0, 0)`.

The interleaved vertex layout is 32 bytes:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `uv` | `[2]f32` | 12 | 1 (`Float32x2`) |
| `normal` | `[3]f32` | 24 | 2 (`Float32x3`) |

## Shaders

The vertex shader maps UV to `uv * vec2(2.0, 1.0)` (the reference stretches
the texture around the tunnel), transforms positions by
`projection * view * model`, rotates normals by the model's rotation matrix,
and sends the LOD bias, light vector from the point light at `(-30, 0, 0)`,
and view vector to the fragment stage.

The fragment shader branches on the uniform `frame.sampler_index` (uniform
across the draw, keeping `textureSampleBias` on uniform control flow) and
samples the matching texture/sampler pair:

```wgsl
if frame.sampler_index == 0 {
    color = textureSampleBias(texture_no_mip, sampler_no_mip, input.uv, input.lod_bias);
} else if frame.sampler_index == 1 {
    color = textureSampleBias(texture_mip, sampler_mip, input.uv, input.lod_bias);
} else {
    color = textureSampleBias(texture_aniso, sampler_aniso, input.uv, input.lod_bias);
}
```

Lighting follows the reference: diffuse is `max(dot(N, L), 0.65)`, specular is
`pow(max(dot(R, V), 0.0), 16.0) * color.a` with `R = reflect(L, N)`, and output
alpha is 1.

## Pipeline, camera and frame loop

The render pipeline uses:

- the 32-byte vertex layout above and `.Triangle_List` topology;
- CCW front face with `.Back` culling, matching the reference;
- depth testing and writing with `.Less_Equal` against a window-sized
  `DEFAULT_DEPTH_FORMAT` target recreated on resize;
- one swapchain color target in `ctx.render_format` and no blending;
- a `(0.025, 0.025, 0.025, 1.0)` clear color.

The camera is the reference first-person camera with the framework's standard
Y-up convention: world-space eye `(-40.75, 0, 0)`, rotation `(0, 90, 0)`
(looking along +X down the tunnel), 60° vertical FOV, 0.1..1024 depth range,
movement speed 2.5 and rotation speed 0.5. The model rotates about X by
`timer * 360°`; the
reference timer advances at `0.25 * 0.05 = 0.0125` cycles/s, so one rotation
takes 80 seconds. WASD/mouse first-person controls are active.

Each frame:

1. Builds the ImGui overlay and replays queued camera input.
2. Advances the camera and timer, converts the projection to `[0, 1]` depth,
   and uploads `Frame_Uniforms` (including sampler index and LOD bias).
3. Begins the scene pass with color/depth clear, binds the pipeline, bind
   group, vertex and index buffers, and issues one indexed draw of the tunnel.
4. Renders the ImGui draw data, ends the pass, submits and presents.

## Controls

- **LOD bias** slider (0..10): feeds `textureSampleBias`; higher values sample
  coarser generated mip levels.
- **Sampler type** combo: No mip maps / Mip maps (bilinear) / Mip maps
  (anisotropic); anisotropic is the default.
- **Mouse/keyboard**: first-person camera (WASD/arrow keys move, drag to look).

## Resource lifetime

`init` loads the texture (which runs the framework mipmap generator), creates
three samplers, loads/bakes the mesh, creates layouts, uniform buffer/bind
group, pipeline, camera/depth target and ImGui. `quit` shuts down ImGui, then
releases the pipeline, layouts, bind group and uniform buffer, the three
samplers, the `Ktx_Texture` (view before texture), the index/vertex buffers and
the depth attachment. The framework releases its cached mipmap generator
resources after the example's `quit` callback and before device release (and
on startup failure).

## Running

From the `examples` directory:

```shell
python build.py mipmap_generation run
```

Web builds:

```shell
python build.py mipmap_generation web
python build.py mipmap_generation web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Runtime Mip Map Generation](mipmap_generation.png)

## Reference

- <https://github.com/SaschaWillems/Vulkan/tree/master/examples/texturemipmapgen>
