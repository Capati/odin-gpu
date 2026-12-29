# Screenshot

Renders the Chinese dragon glTF model and saves the current framebuffer as a
binary PPM image. The ImGui overlay has a **Take screenshot** button; after the
current frame is submitted, the example copies the swapchain colour texture into
a mapped readback buffer and writes `screenshot.ppm`.

## What this example teaches

- Reading back a rendered frame through
  `command_encoder_copy_texture_to_buffer` with a 256-byte-aligned row pitch,
  then mapping it synchronously with `buffer_map_sync`.
- Configuring the surface with `.Copy_Src` (the framework already requests
  `{.Render_Attachment, .Copy_Src, .Copy_Dst}`), so the acquired swapchain
  texture can be the copy source directly.
- Converting the mapped BGRA/RGBA swapchain pixels into a binary P6 PPM image
  and saving it through the framework's platform file helper: a native file
  write on desktop and a browser download on the web.
- Rendering a baked glTF model with a view-space projection while preserving the
  reference shader's mixed-space lighting parity.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/screenshot

## Capture flow

Each frame renders the dragon and ImGui overlay into the swapchain image. When
the **Take screenshot** button is clicked, `state.screenshot_requested` is set
before the frame's ImGui draw data is rendered. After the render pass ends, the
same command encoder records:

```odin
gpu.command_encoder_copy_texture_to_buffer(
    encoder,
    gpu.Texel_Copy_Texture_Info{texture = frame.texture, aspect = .All},
    gpu.Texel_Copy_Buffer_Info {
        buffer = state.readback_buffer,
        layout = {
            offset         = 0,
            bytes_per_row  = state.readback_row_pitch,
            rows_per_image = state.readback_height,
        },
    },
    {width = state.readback_width, height = state.readback_height, depth_or_array_layers = 1},
)
```

The readback buffer has `{.Map_Read, .Copy_Dst}` usage and is allocated at the
window size:

- pixel rows are `width * 4` bytes rounded up to a 256-byte multiple
  (`command_encoder_copy_texture_to_buffer` requires this alignment),
- the buffer size is `row_pitch * height`,
- it is recreated on resize together with the depth target.

After `queue_submit`, the example maps the readback buffer with
`buffer_map_sync(.Read)`, copies the pixels out, unmaps the buffer, builds a
binary PPM (`P6`, width, height, max value 255, RGB pixel rows), and calls
`app.save_file("screenshot.ppm", ppm)`:

- **Native:** writes `screenshot.ppm` in the working directory.
- **Browser:** triggers a download of `screenshot.ppm` via the framework's
  `js_utils.js_save_file` bridge (the bytes are copied into a Blob before the
  wasm buffer is released).

The mapped range is copied before `buffer_unmap` because the browser's
`buffer_map_sync` returns a temporary heap copy that unmap frees. Surface
formats are inspected so BGRA swapchains swap red and blue while writing RGB PPM
rows; RGBA formats copy in order.

The frame is presented after the readback completes, matching the reference
sample's submit -> screenshot copy -> present order.

## Model and vertex layout

`assets/models/chinesedragon.gltf` is self-contained with two nodes/meshes, two
materials and an embedded buffer. The reference loads it with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`. This port keeps the
geometry Y-up, bakes each node's global transform into world-space positions
and inverse-transpose normals, and multiplies the material base color into the
default white vertex color (red body material and dark gray ball material).

The interleaved layout is 36 bytes:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `normal` | `[3]f32` | 12 | 1 (`Float32x3`) |
| `color` | `[3]f32` | 24 | 2 (`Float32x3`) |

## Shaders

`screenshot.wgsl` ports `screenshot/mesh.vert` and `mesh.frag`:

- **Vertex stage:** computes `world_position = ubo.model * position` (the model
  matrix is identity because the dragon is baked), `view_position = ubo.view *
  world_position`, and `clip_position = ubo.projection * view_position`.
  Normals are transformed by `mat3(ubo.model)` exactly like the reference,
  staying in model/world space while positions move to view space. The constant
  light position is subtracted from the view-space position and the view vector
  is `-view_position.xyz`.
- **Fragment stage:** normalizes the normal, light and view vectors, computes
  `ambient = 0.1`, `diffuse = max(dot(N, L), 0.0)`, and a 16-exponent specular
  term scaled by `0.75` using `reflect(-L, N)`, then writes
  `(ambient + diffuse) * color + specular` with alpha 1.

### Y-up adaptation

The reference loads the dragon Y-flipped (`FlipY`), uses look-at camera
`position = (0, 0, -3)` and rotation `(-25, 23.75, 0)`, and a vertex-shader
light at `(1, -1, 1)`. This port keeps glTF geometry Y-up and uses:

- orbit camera radius 3 around the origin with mirrored pitch
  `(25, 23.75, 0)`, 60-degree vertical FOV, near 0.1 and far 512,
- mirrored constant light `(1, 1, 1)` in the shader.

The reference's mixed-space shading (world/model normals against view-space
light and view vectors) is kept intentionally to reproduce the reference
lighting; world and view-space Y are mirrored consistently, so the dot products
match the reference image.

## Uniforms and bind group

`Uniforms` is 192 bytes with 16-byte alignment and matches the shader block:

| Field | Type | Bytes | Purpose |
| --- | --- | --- | --- |
| `projection` | `mat4x4<f32>` | 64 | `[0, 1]` clip-depth projection |
| `model` | `mat4x4<f32>` | 64 | identity (reference layout parity) |
| `view` | `mat4x4<f32>` | 64 | camera view matrix |

The reference C++ struct also carries a trailing `texIndex` int that its
screenshot shaders never read; this port keeps the shader's 192-byte matrix
block. Bind group 0 contains the single `Uniforms` uniform buffer.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui overlay (including the **Take screenshot** button) and
   replays queued camera input.
2. Advances the orbit camera, converts the projection from `[-1, 1]` to `[0, 1]`
   near depth, and uploads `Uniforms`.
3. Begins the scene pass with the dark-gray reference clear color and depth
   target, draws the dragon, renders the ImGui draw data, and ends the pass.
4. If a screenshot was requested, records the swapchain-to-buffer copy into the
   aligned readback buffer.
5. Submits the command buffer; if a screenshot was requested, maps the readback
   buffer, builds and saves the PPM, and then presents the frame.

## Controls

- **ImGui:** expand **Functions** and click **Take screenshot** to capture the
  current frame; the status line reports `Screenshot saved as screenshot.ppm`.
- **Mouse drag**: orbit the camera around the dragon.
- **Mouse wheel / right drag**: zoom; **middle drag**: pan.

## Running

```shell
python build.py screenshot run
```

When run from the `examples` directory, the native screenshot is written to
`examples/build/screenshot.ppm`.

Web builds:

```shell
python build.py screenshot web
python build.py screenshot web -define:GPU_DEFAULT_BACKEND=GL
```

In browser builds, **Take screenshot** triggers a download named
`screenshot.ppm`.

## Screenshot

![Screenshot](screenshot.png)
