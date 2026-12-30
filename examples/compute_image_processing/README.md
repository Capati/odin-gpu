# Compute Image Processing

Applies a 3x3 image filter with a compute shader and displays the original
image on the left and the filtered result on the right. The ImGui **Shader**
combo switches between Emboss, Edge detect and Sharpen, matching
SaschaWillems/Vulkan's `computeshader` sample.

## What this example teaches

- Compute shader dispatch over an image: three compute pipelines share one
  16x16 workgroup size and one bind group. Each frame dispatches a 64x64 grid
  covering the 1024x1024 source image and writes the selected filter result to
  a storage texture.
- Image load/store: the input is bound as a sampled `texture_2d<f32>` and read
  with `textureLoad(..., 0)` (matching `imageLoad` at LOD 0); the result is a
  write-only `texture_storage_2d<rgba8unorm, write>` written with
  `textureStore`. This needs only core WebGPU storage texture support.
- Using one texture as a compute destination and then as a sampled texture:
  the result texture is created with `{.Storage_Binding, .Texture_Binding}`.
  The compute pass fills it, and the render pass samples it in the same
  command encoder; the tracker inserts the compute-to-fragment dependency.
- Separate compute and display shader modules matching the reference's split
  between filter shaders and the display quad shader:
  `compute_image_processing_filters.wgsl` binds the input and result images,
  while `compute_image_processing.wgsl` binds the frame uniform, sampler and
  sampled image. WGSL permits different resource variables to share a
  group/binding when no single entry point references both, so this is a
  structural choice, not a WGSL requirement.
- Two viewports in one render pass reuse the same vertex/index buffers,
  uniform buffer and display pipeline; only the bound group changes between
  the left (original) and right (filtered) draws.
- The reference's 3x3 convolution kernels and normalization constants,
  including luminance averaging for Emboss/Edge detect and per-channel
  sharpening.

## Assets

All assets come from `odin-gpu-assets`:

| Asset | Shape | Notes |
| --- | --- | --- |
| `assets/textures/webgpu_rgba.ktx` | `1024x1024` RGBA8, 11 mips | WebGPU logo on black |

The image combines the blue WebGPU mark from WebGPU Native Examples'
`doc/images/webgpu-logo.png` with the bold wordmark from
`assets/textures/webgpu.png` (Apache-2.0), composited onto an opaque black
background, scaled to 1024x1024, and stored with an 11-level mip chain.

`ktx_app.ktx_texture_init_from_file` loads the KTX1 texture and uploads every
mip level. The input sampler mirrors `vks::Texture2D::loadFromFile`: linear
min/mag/mipmap filtering, repeat addressing and anisotropic filtering with
`lod_max_clamp` set to the texture's mip count. The result sampler uses linear
filtering and clamp-to-edge addressing; the reference uses clamp-to-border
opaque white, which is not a core WebGPU sampler mode and only affects the
outermost filtered pixels.

## Compute pass

`compute_image_processing_filters.wgsl` declares one bind group:

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | input image (`texture_2d<f32>`, sampled with `textureLoad`) | compute |
| 1 | result image (`texture_storage_2d<rgba8unorm, write>`) | compute |

The matching `Storage_Texture_Binding_Layout` uses `.Write_Only`, format
`.RGBA8_Unorm` and `.D2`, with `.Compute` visibility.

All three entry points cover the image with `@workgroup_size(16, 16, 1)` and
read each texel from `center + offset` at LOD 0. Out-of-bounds `textureLoad`
reads return zero, matching the reference's border behaviour. The 3x3 kernels
are:

| Filter | Kernel | Denom | Offset | Data |
| --- | --- | ---: | ---: | --- |
| Emboss | `[-1, 0, 0; 0, -1, 0; 0, 0, 2]` | 1.0 | 0.5 | `(r + g + b) / 3` per texel |
| Edge detect | center `1`, eight neighbours `-1/8` | 0.1 | 0.0 | `(r + g + b) / 3` per texel |
| Sharpen | center `9`, eight neighbours `-1` | 1.0 | 0.0 | independent `r`, `g`, `b` channels |

Each result value is clamped to `[0, 1]` and written with alpha `1.0`, matching
the reference `conv()` helper and `imageStore` calls. Because the output is a
write-only storage texture, the example works with core WebGPU storage textures
instead of requiring read/write storage texture support.

## Display pass

`compute_image_processing.wgsl` draws a unit quad at the origin:

| Binding | Resource | Stage |
| ---: | --- | --- |
| 0 | `Uniforms` buffer (`projection`, `modelview`, 128 bytes) | vertex |
| 1 | linear sampler | fragment |
| 2 | sampled `texture_2d<f32>` | fragment |

The reference uses a combined `sampler2D` at binding 1; WGSL has no combined
image sampler type, so the port splits it into separate sampler (binding 1)
and texture (binding 2) entries. The fragment stage samples the bound texture
with `textureSample`, and the vertex stage computes
`projection * modelview * vec4(position, 1)`.

Two bind groups over this layout differ only in the sampler and view they bind:

- **Display input group:** input sampler + original KTX view (left half).
- **Display result group:** result sampler + compute storage texture view
  (right half).

The quad geometry is four vertices (position + UV, 20-byte stride) and six
indices (`0,1,2, 2,3,0`). Culling is disabled like the reference pipeline.
Vertices are ordered top-right, top-left, bottom-left, bottom-right in Y-up
world space with V = 0 at the top row so the KTX image is upright.

## Camera and viewports

The reference camera is at `(0, 0, -2)` in Vulkan coordinates with 60-degree
FOV, near/far `1/256`, and a projection aspect of
`(window_width * 0.5) / window_height` because two viewports sit side by side.
The port places a still Y-up camera at `(0, 0, +2)` looking along -Z, keeps the
same FOV/near/far, and converts the framework's OpenGL-style projection to
`[0, 1]` near depth before uploading it.

Each frame renders two viewports with the same quad and pipeline:

1. Left viewport `(0, 0, width/2, height)` binds the input image group.
2. Right viewport `(width/2, 0, width/2, height)` binds the filtered result
   group.

The square image is centered vertically in each half-window viewport, leaving
the reference's dark gray clear bars above and below. Resizing only updates the
camera aspect; the 1024x1024 textures and bind groups stay fixed.

## Frame flow

1. `init_texture` loads `webgpu_rgba.ktx` (1024x1024, 11 mips) and creates the
   input and result samplers.
2. `init_result_texture` creates the 1024x1024 `RGBA8_Unorm` storage texture
   with `{.Storage_Binding, .Texture_Binding}` usage.
3. `init_geometry` uploads the quad vertex and index buffers.
4. `init_layouts` creates the compute and display bind group layouts and their
   pipeline layouts.
5. `init_bind_groups` creates the uniform buffer and the compute, display
   input and display result bind groups.
6. `init_pipelines` creates the display render pipeline and the three compute
   pipelines (`cs_emboss`, `cs_edgedetect`, `cs_sharpen`).
7. `iterate` builds the ImGui Shader combo, uploads uniforms, dispatches the
   selected compute pipeline, then renders the left and right viewports and the
   overlay in one render pass.

## Backend requirements

This example requires compute shaders and storage textures, supported by
Vulkan, Direct3D 11, desktop OpenGL 4.3+ and browser WebGPU. WebGL2 / OpenGL ES
3.0 has no compute shader or storage resource support, so there is no WebGL2
variant. The compute shader uses a write-only storage texture and a sampled
input texture; no optional device features are required.

## Running

```shell
python build.py compute_image_processing run
```

## Screenshot

![Compute Image Processing](compute_image_processing.png)

## Ref

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/computeshader
