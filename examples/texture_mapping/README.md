# Texture Mapping

Loads a mipmapped 512×512 RGBA8 KTX texture from disk, uploads every mip level
to the GPU, and renders it on a lit quad. The ImGui overlay exposes a LOD-bias
slider that selects coarser mip levels to show the mip chain working.

## What this example teaches

- Loading a KTX1/KTX2 texture with the framework's opt-in `ktx_app` package,
  which uses `utils/libktx` to validate and decode the container.
- Uploading a complete mip chain into an `RGBA8_Unorm` texture.
- Creating a sampler with linear min/mag/mipmap filtering, repeat wrapping and
  anisotropy.
- Binding a texture view and sampler through a bind group and sampling it with
  `textureSampleBias` using a per-frame LOD bias.
- Drawing a simple indexed quad with a depth-tested render pipeline.

## Texture loading

The asset is `assets/textures/metalplate01_rgba.ktx`, a 512×512 RGBA8 KTX1 file
with 10 mip levels. Loading it goes through the opt-in framework package:

```odin
import ktx_app "../framework/ktx"

load_err := ktx_app.ktx_texture_init_from_file(
    &state.texture,
    ctx.device,
    ctx.queue,
    TEXTURE_PATH,
    {label = TITLE + " - metal plate texture"},
)
assert(load_err == .Success, "Failed to load metal plate KTX")
```

`ktx_texture_init_from_file` reads the file with the framework file loader (so
it works natively and in browser builds), parses KTX metadata through
`utils/libktx`, maps the source format to `gpu.Texture_Format.RGBA8_Unorm`, and
stages each mip level with `gpu.queue_write_texture`. The loader also derives
the default 2D view and records the mip count used by the slider.

## Sampler and bind group

The sampler and texture view are separate resources bound to one group:

| Binding | Resource | Stage | Purpose |
| --- | --- | --- | --- |
| 0 | `Frame_Uniforms` uniform buffer | Vertex | Projection, view matrix, reference-compatible `viewPos`, LOD bias |
| 1 | Filtering sampler | Fragment | Linear min/mag/mipmap filtering, repeat, anisotropy |
| 2 | `texture_2d<f32>` | Fragment | Metal plate texture view |

The projection is converted from the framework's OpenGL `[-1, 1]` depth range
to `[0, 1]` clip depth. The vertex stage uses the camera view matrix to
transform the quad and normal, matching the reference's view-space lighting
setup.

## Shading and mip selection

The quad is created from the reference's four vertices and six indices:

```text
positions: (1,1,0), (-1,1,0), (-1,-1,0), (1,-1,0)
UVs:       (1,1),   (0,1),    (0,0),     (1,0)
normal:    (0,0,1)
indices:   0,1,2, 2,3,0
```

The fragment shader samples with the frame's `lod_bias`:

```wgsl
let color = textureSampleBias(color_texture, color_sampler, input.uv, input.lod_bias);
```

A bias of `0` samples the base mip; increasing the ImGui slider picks smaller
mips and blurs the result. Lighting follows the reference shader: Lambert
diffuse plus a 16-exponent specular highlight scaled by `color.a`, written with
opaque alpha. Because the reference shader mixes its legacy `viewPos` vector
with view-space positions, the Odin example uses a local `reference_view_pos`
helper (the negated view-matrix translation, not the world-space eye) to keep
the specular highlight matched to the reference screenshot.

## Frame loop

Each frame:

1. Builds the ImGui overlay and replays queued camera input.
2. Uploads uniform data including the current LOD bias.
3. Begins a render pass with dark-gray color clear and the depth attachment.
4. Binds the pipeline, group 0, quad vertex/index buffers and draws six indices.
5. Renders the ImGui overlay, submits the command buffer and presents.

## Controls

- **LOD bias** slider in the ImGui overlay changes the mip level bias.
- Mouse drag / wheel controls the framework orbit camera.

## Running

```shell
python build.py texture_mapping run
```

Web builds:

```shell
python build.py texture_mapping web
python build.py texture_mapping web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Texture Mapping](texture_mapping.png)

## Reference

- <https://github.com/SaschaWillems/Vulkan/tree/master/examples/texture>
