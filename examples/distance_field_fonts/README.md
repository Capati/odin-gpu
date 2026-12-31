# Distance Field Font Rendering

Compares two ways to draw the same text geometry in split-screen viewports: a
resolution-independent signed-distance-field (SDF) font on the top half, with a
red outline, and a traditional bitmap font on the bottom half, which appears
soft when magnified. The ImGui **Outline** and **Splitscreen** toggles switch
the SDF outline pass and the single- versus two-viewport layout. Ported from
SaschaWillems/Vulkan's `distancefieldfonts` sample; the port displays the text
`WebGPU` instead of the reference's `Vulkan`.

## What this example teaches

- Parsing an AngelCode `.fnt` bitmap font description and generating one
  textured quad plus two triangles per character into a shared vertex/index
  buffer.
- Signed-distance-field text rendering: the SDF atlas stores glyph distance in
  the alpha channel, and the fragment shader uses screen derivatives (`fwidth`)
  and `smoothstep` to produce a crisp fill at any scale plus an optional colored
  outline.
- Comparing two fragment paths over identical glyph geometry: the SDF pipeline
  samples a 512x512 RGBA8 atlas with 10 mip levels, while the bitmap pipeline
  samples a 512x512 RGBA8 atlas with one mip level and outputs its alpha.
- Premultiplied alpha blending (`One` / `One_Minus_Src_Alpha` for color,
  `One` / `Zero` for alpha) with depth testing disabled and two half-height
  viewports sharing the same buffers and uniform block.
- ImGui toggles that mirror the reference Settings panel and change the camera
  projection and vertex shader outline branch without rebuilding pipelines.

## Assets

All assets come from `odin-gpu-assets`:

| Asset | Shape | Notes |
| --- | --- | --- |
| `assets/font.fnt` | 512x512 atlas, 97 glyphs | AngelCode BMFont metrics (Arial Black, size 32) |
| `assets/textures/font_sdf_rgba.ktx` | 512x512 RGBA8, 10 mips | signed-distance-field atlas |
| `assets/textures/font_bitmap_rgba.ktx` | 512x512 RGBA8, 1 mip | bitmap comparison atlas |

`font.fnt` describes one 512x512 texture page and 97 character records (ids
0..126, including control/space entries). Only the `char` records are consumed
by the example; the SDF and bitmap KTX
atlases are sampled with linear filtering, repeat addressing, LOD 0..mip count
and 8x anisotropy, matching the reference default samplers.

## Font parsing and geometry

`parse_font` reads `font.fnt` through the framework file loader and stores one
`Font_Char` record per character id in a 255-entry table:

| Field | Purpose |
| --- | --- |
| `x`, `y` | glyph top-left position in the atlas |
| `width`, `height` | glyph rectangle size in atlas pixels |
| `xoffset`, `yoffset` | glyph placement offset relative to the pen |
| `xadvance` | horizontal pen advance after the glyph |
| `page` | font atlas page (always 0 here) |

`generate_text` walks `DISPLAY_TEXT` (`"WebGPU"`) and emits four vertices and
six indices per character using the reference formulas:

```text
dim_x = width / scale        dim_y = height / scale
us = x / atlasWidth          ue = (x + width) / atlasWidth
ts = y / atlasWidth          te = (y + height) / atlasWidth
xo = xoffset / scale         yo = yoffset / scale
pen_x += xadvance / scale
```

Characters with `width == 0` fall back to 36, matching the reference's quick
ASCII-table behavior. The finished geometry is centered horizontally using the
final pen advance and vertically around the origin. The reference uses a scale
divisor of 36; this port uses `FONT_SCALE = 44` so the wider `WebGPU` word fits
completely inside both 16:9 split-screen viewports with a margin similar to the
reference's `Vulkan` text. The glyph Y positions are mirrored into the
framework's Y-up world so the text appears upright.

`Vertex` is a 20-byte interleaved layout:

| Field | Type | Offset | Location | Purpose |
| --- | --- | ---: | ---: | --- |
| `pos` | `vec3` | 0 | 0 | glyph quad position |
| `uv` | `vec2` | 12 | 1 | atlas texture coordinate |

## Uniforms

The shared `Uniforms` block is 160 bytes with 16-byte alignment:

| Field | Type | Offset | Value |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `modelview` | `mat4x4<f32>` | 64 | camera view matrix (reference `model`) |
| `outline_color` | `vec4<f32>` | 128 | red `(1, 0, 0, 0)` |
| `outline_width` | `f32` | 144 | 0.6 |
| `outline` | `f32` | 148 | 1.0 when Outline is enabled |
| `pad` | `f32[2]` | 152 | 16-byte tail padding |

The projection is rebuilt each frame with the reference split-screen rules:
30-degree FOV and aspect `width / (height * 0.5)` while **Splitscreen** is on,
or 45-degree FOV and the normal window aspect when off. Near/far planes are
`1.0 / 256.0`, and the matrix is converted to `[0, 1]` near depth before
upload.

## Textures, shaders and pipelines

Both pipelines share one bind group layout:

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | `Uniforms` uniform buffer | vertex and fragment |
| 1 | font sampler | fragment |
| 2 | font `texture_2d<f32>` view | fragment |

The reference uses combined `sampler2D` bindings for each font texture; WGSL
has no combined image samplers, so this port splits each into a sampler and a
texture binding. Two bind groups are created for the same layout: the SDF group
binds the SDF sampler/atlas and the bitmap group binds the bitmap
sampler/atlas.

`distance_field_fonts_sdf.wgsl`:

- The vertex shader projects the glyph quad with
  `projection * modelview * vec4(in_pos, 1.0)` and forwards the UV.
- The fragment shader reads the atlas alpha as distance, takes
  `smooth_width = fwidth(distance)`, and computes
  `alpha = smoothstep(0.5 - smooth_width, 0.5 + smooth_width, distance)`
  for the white fill.
- When `outline > 0`, it computes `w = 1.0 - outline_width`, rebuilds `alpha`
  at `w ± smooth_width`, and adds `mix(vec3(alpha), outline_color.rgb, alpha)`
  to the RGB result, matching the reference shader's white fill with red rim.

`distance_field_fonts_bitmap.wgsl`:

- Uses the same vertex transform and UV forwarding.
- The fragment shader samples the bitmap atlas alpha and returns
  `vec4(alpha, alpha, alpha, alpha)`, showing the blurry magnified bitmap look
  under the same blend state.

Both pipelines use triangle-list topology, no culling, no depth attachment and
premultiplied alpha blending:

| Blend target | Operation | Source factor | Destination factor |
| --- | --- | --- | --- |
| color | `Add` | `One` | `One_Minus_Src_Alpha` |
| alpha | `Add` | `One` | `Zero` |

## Camera and viewports

The reference camera looks at the glyph plane from a look-at position two units
away with identity rotation, using near/far `1/256`. The port places an orbit
camera targeting the origin at radius 2 with zero rotation; the text quads sit
at `z = 0`. The scene clear color is the reference default
`(0.025, 0.025, 0.025, 1.0)`.

The default split-screen layout renders the SDF text in the top half viewport
`(0, 0, width, height / 2)` and the bitmap text in the bottom half viewport
`(0, height / 2, width, height / 2)`. Turning off **Splitscreen** uses one
full-window viewport and the 45-degree projection.

## UI and controls

The ImGui Settings window contains the reference checkboxes:

- **Outline** — enables the red SDF outline branch in the fragment shader.
- **Splitscreen** — switches between the two-viewport comparison (default) and
  the single full-height viewport.

Mouse input reuses the framework orbit camera (left-drag rotates, middle-drag
pans, right-drag zooms).

## Frame flow

1. `init` parses `font.fnt`, loads both font atlases and creates their
   samplers.
2. `generate_text` builds the `WebGPU` glyph vertex and index buffers.
3. `init_uniforms`, `init_layouts`, `init_bind_groups` and `init_pipelines`
   create the shared uniform block, layout, SDF/bitmap bind groups and the two
   pipelines.
4. `init_camera` frames the text plane, then the ImGui overlay and color-only
   render pass descriptor are created.
5. Each frame updates the overlay and camera input, uploads the projection,
   view and outline uniforms, records the SDF viewport and optional bitmap
   viewport, and draws the overlay before presenting.

## Backend requirements

This example uses core rendering features only: textures, samplers, alpha
blending, `fwidth` derivatives and multiple viewports. It runs on Vulkan,
Direct3D 11, desktop OpenGL/OpenGL ES, browser WebGPU and WebGL2 with no
optional device features.

## Running

```shell
python build.py distance_field_fonts run
```

The offline shaders live in `shaders/` as `.wgsl` sources plus generated
`.odsp` packages. Regenerate them after editing WGSL with:

```shell
python examples/build_shaders.py distance_field_fonts
```

Build the shader-package path with:

```shell
python build.py distance_field_fonts run -define:ODIN_SHADER_PACKAGE=true
```

## Screenshot

![Distance Field Font Rendering](distance_field_fonts.png)

## Ref

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/distancefieldfonts
