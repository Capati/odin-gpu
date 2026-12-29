# Text Overlay

Draws a lit torus knot with a depth-tested mesh pipeline, then renders a custom
bitmap-font text overlay on top of it in the same render pass. The overlay shows
the example title, frame time/FPS, GPU name, control hints, the live view-matrix
rows and a projected world-space label ("A torus knot") centered on the model.
Space toggles the overlay.

## What this example teaches

- Building a 256x170 single-channel (`R8_Unorm`) font atlas on the CPU from
  embedded bitmap/glyph tables and uploading it with `queue_write_texture`.
- Generating one textured quad per character with position and UV vertex
  attributes, then drawing the entire text in one non-indexed draw call.
- A second render pipeline with alpha blending enabled and depth test/write
  disabled, sharing the same render pass and depth attachment as the 3D scene.
- Sampling a font texture through a separate bind group entry (`sampler` +
  `texture_2d<f32>`) while the mesh pipeline samples the same bind group's
  camera uniform block.
- Keeping a small text overlay self-contained without a GUI library: pixel-space
  text layout, alignment, and projecting a world-space point to anchor a label.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/textoverlay

## Font atlas and glyphs

The reference embeds `stb_font_consolas_24_latin1.inl` and calls its bitmap
generator at startup. This port keeps the same glyph data in
`font_consolas_24.odin`:

- **Atlas dimensions:** `256 x 170`, 1 byte per pixel (`R8_Unorm`).
- **Character range:** Latin-1 starting at ASCII 32, `224` glyphs.
- **Packed bitmap:** the upstream generator's bitstream decodes each texel as
  one control bit; `0` is transparent and `1` is followed by three intensity
  bits forming `(bits & 7) * 0x20 + 0x1f`.
- **Glyph metrics:** per-glyph quad offsets (`x0/y0/x1/y1`), atlas UVs
  (`s0/t0/s1/t1`) and pen `advance` are computed into `Font_Char` entries.
- **Sampler:** linear mag/min/mipmap filtering, repeat addressing and LOD clamps
  `0..1`, matching the reference sampler.

At startup `font_consolas_24_build` fills `state.font_chars` and the 43,520-byte
coverage atlas, creates the texture with `{.Texture_Binding, .Copy_Dst}`, and
uploads it through `queue_write_texture`. No external font asset or submodule
change is required.

## Text layout and glyph buffer

`add_text(text, x, y, align)` takes top-left screen pixel coordinates and an
alignment (`Left`, `Center`, `Right`). Converting pixels to NDC uses the same
scale as the reference:

```text
char_w = 1.5 * UI_SCALE / width
char_h = 1.5 * UI_SCALE / height
x_ndc  = x / width  * 2 - 1
y_ndc  = 1 - y / height * 2     // Y-up port NDC
```

Because the port uses Y-up normalized device coordinates (the reference uses
Vulkan's Y-down coordinates), glyph `y0/y1` offsets are subtracted from the NDC
base y position. Each glyph becomes two triangles / six vertices:

```text
(top-left, top-right, bottom-left)
(top-right, bottom-right, bottom-left)
```

Glyph vertices are interleaved position + UV, 16 bytes each:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[2]f32` | 0 | 0 (`Float32x2`) |
| `uv` | `[2]f32` | 8 | 1 (`Float32x2`) |

The per-frame glyph buffer holds up to `TEXTOVERLAY_MAX_CHAR_COUNT = 2048`
characters (`2048 * 6 * 16 = 196,608` bytes) and is updated with
`queue_write_buffer` before the render pass.

The displayed lines mirror the reference layout:

- top-left (`5, 5`, `25`, `45`, `65`, `85` px): title, smoothed frame time/FPS,
  adapter name, Space toggle hint and mouse-drag hint;
- top-right (`width - 5`, right-aligned): `"model view matrix"` plus four
  `%+.2f` rows of the current view matrix;
- projected world origin: `"A torus knot"`, centered on the model.

## Torus knot scene and uniforms

The dragon-less 3D scene is `assets/models/torusknot.gltf`, baked into one
world-space vertex/index buffer using the framework glTF loader. Only POSITION
and NORMAL are consumed (24-byte stride):

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `normal` | `[3]f32` | 12 | 1 (`Float32x3`) |

The reference loads the model with `PreTransformVertices |
PreMultiplyVertexColors | FlipY`. This port keeps glTF geometry Y-up and uses
the equivalent standard orbit camera around the origin at radius `2.5` with
mirrored pitch `(25, 0, 0)` instead of the look-at camera
`(0, 0, -2.5)` rotation `(-25, 0, 0)`. FOV is `60` degrees with near/far
`0.1/256`.

`Uniforms` is 144 bytes at group 0, binding 0, visible to the vertex stage:

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `model_view` | `mat4x4<f32>` | 64 | camera view matrix (reference `model`) |
| `light_pos` | `vec4<f32>` | 128 | world-space light `(0, 0, 0, 1)` |

`text_overlay.wgsl` keeps both pipelines in one module and therefore uses one
shared bind group layout with distinct module-global bindings:

| Binding | Resource | Visibility | Used by |
| ---: | --- | --- | --- |
| 0 | uniform `Uniforms` | vertex | mesh pipeline |
| 1 | filtering sampler | fragment | text pipeline |
| 2 | `texture_2d<f32>` font atlas | fragment | text pipeline |

The mesh pipeline uses the reference lighting math, including the fact that
the light position is transformed by the rotation-only `mat3(model)` instead of
the full view matrix (so with a world-origin light and no model transform, the
light vector equals the view vector). The fragment shader outputs
`(diffuse + specular) * 0.25` on white.

## Pipelines and render pass

Both pipelines render in the same pass after clearing to dark blue
`(0, 0, 0.2, 1)` and depth `1.0`:

- **Mesh pipeline:** triangle list, CCW front faces with back-face culling,
  depth test/write enabled (`Less_Equal`), no blending, one swapchain-format
  color target.
- **Text pipeline:** triangle list, no culling, depth test/write disabled
  (`Always`, `depth_write_enabled = false`), blending enabled with the reference
  factors:
  - color: `Src_Alpha * src + (1 - Src_Alpha) * dst`
  - alpha: `(1 - Src_Alpha) * src + 0 * dst`
  - the fragment shader samples the atlas red channel and outputs
    `vec4(coverage)` so the glyph coverage drives blending.

The text pipeline still carries the render pass's depth format so it is
compatible with the shared pass, even though it never tests or writes depth.

## Controls

- **Space:** toggle the custom text overlay on or off.
- **Left-drag:** orbit the camera around the origin.
- **Middle-drag:** pan the camera and orbit target.
- **Right-drag / mouse wheel:** zoom.

## Running

```shell
python build.py text_overlay run
```

Web builds:

```shell
python build.py text_overlay web
python build.py text_overlay web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Text Overlay](text_overlay.png)
