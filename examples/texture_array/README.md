# Texture Array

Loads a 7-layer 256×256 RGBA8 KTX texture array and draws all layers with a
single indexed instanced draw call: one cube per layer, each selecting its own
array layer in the fragment shader.

## What this example teaches

- Loading a KTX1/KTX2 texture array with the opt-in `ktx_app` framework loader
  and `utils/libktx`.
- Creating a texture with `depth_or_array_layers = 7` and a `.D2_Array` view.
- Sampling `texture_2d_array<f32>` with
  `textureSample(texture, sampler, uv, i32(layer))`.
- Per-instance model matrix and array-layer selection from a uniform block.
- Instanced indexed rendering of one cube mesh with `instance_count = layers`.

## Texture array asset

`assets/textures/texturearray_rgba.ktx` is a KTX1 RGBA8 file containing a
256×256 texture array with seven layers (stone, grass, water, rock, wood, dark
noise and lava, from left to right in the reference screenshot) and one mip
level. The KTX array layer order is the reverse: layer 0 is lava and layer 6 is
stone. Because the model placement formula puts instance 0 at the rightmost
position (`x = +4.5`), instance `i` samples layer `i` and the row still reads
stone-to-lava from left to right.

```odin
import ktx_app "../framework/ktx"

load_err := ktx_app.ktx_texture_init_from_file(
    &state.texture,
    ctx.device,
    ctx.queue,
    TEXTURE_PATH,
    {label = TITLE + " - texture array"},
)
assert(load_err == .Success, "Failed to load texture array KTX")
```

The loader parses the KTX header/KVD through `utils/libktx`, maps `GL_RGBA8` to
`RGBA8_Unorm`, uploads every array layer to `origin.z = layer` and derives a
`.D2_Array` view. The sampler uses linear filtering, clamp-to-edge addressing
and 8× anisotropy, matching the reference.

## Bind group and per-instance uniforms

| Binding | Resource | Stage | Purpose |
| --- | --- | --- | --- |
| 0 | `Frame_Uniforms` uniform buffer | Vertex | Projection, view and 8 instance entries |
| 1 | Filtering sampler | Fragment | Linear/clamp/anisotropic array sampler |
| 2 | `texture_2d_array<f32>` view | Fragment | 7-layer texture array |

The frame uniform block matches the reference `UniformData` layout:

```text
projection                 mat4   64 bytes
view                       mat4   64 bytes
instances[8] {
    model                  mat4   64 bytes
    arrayIndex             f32     4 bytes
    padding                        12 bytes (80-byte stride)
}
total                             768 bytes
```

Each instance's model matrix is built from the reference formula:

```text
offset = -1.5
center = (layer_count * offset) / 2 - offset / 2
model(i) = translate(i * offset - center, 0, 0) * scale(0.5)
arrayIndex(i) = float(i)
```

With 7 layers the cube centers sit at `x = -4.5, -3, -1.5, 0, 1.5, 3, 4.5` for
instances `i = 6..0`: instance 0 (layer 0, lava) is at `x = +4.5` on the right
and instance 6 (layer 6, stone) is at `x = -4.5` on the left.

## Shaders

`vs_main` uses `@builtin(instance_index)` to read `frame.instances[instance_index]`,
transforms the cube by `projection * view * model`, and forwards the UV plus the
instance's array-layer index:

```wgsl
output.uv = input.uv;
output.array_index = u32(instance.array_index);
```

The layer index is passed to the fragment stage as a `@location(1) @interpolate(flat)`
`u32` varying. Flat interpolation matters: if the layer were interpolated as a
`f32` varying across the face, floating-point rounding could produce values such
as `5.999999` and truncating them to an integer would sample the wrong layer on
some pixels.

`fs_main` samples the selected array layer. Unlike GLSL's `vec3(uv, layer)`
form, WGSL's array sample takes the `vec2` coordinates first and the integer
array index as a separate argument:

```wgsl
let color = textureSample(
    array_texture,
    array_sampler,
    input.uv,
    i32(input.array_index),
);
```

The 24-vertex cube and 36-index mesh are uploaded once; `iterate` draws it with
`render_pass_draw_indexed(rpass, state.index_count, state.layer_count, 0, 0, 0)`,
so one draw call renders all seven cubes.

## Cube geometry and pipeline setup

The cube uses the reference's tightly packed `Vertex` layout:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `uv` | `[2]f32` | 12 | 1 (`Float32x2`) |
| stride | | 20 bytes | |

Six quads give 24 vertices and 36 `u32` indices; both buffers use `.Copy_Dst`
and are created with `device_create_buffer_with_data`.

The render pipeline is created from `texture_array.wgsl` with:

- `.Triangle_List` topology, CCW front face and `cull_mode = .None` (matching
  the reference pipeline, so both visible cube faces render).
- Depth testing and writing enabled with `.Less_Equal` against a window-sized
  `DEFAULT_DEPTH_FORMAT` attachment recreated on resize.
- One swapchain color target using `ctx.render_format` and
  `COLOR_WRITES_ALL`.
- A scene pass clear color of `(0.025, 0.025, 0.025, 1.0)`.

## Resource lifetime

Resources are created once in `init` in this order: KTX texture/sampler, cube
vertex/index buffers, bind group and pipeline layouts, frame uniform buffer and
per-instance data, pipeline, camera and depth attachment. `resize` recreates
only the depth attachment and updates the camera aspect.

`quit` releases the pipeline, layouts, bind group, frame uniform buffer,
sampler and `Ktx_Texture`, then the index/vertex buffers and depth attachment.
That order keeps bind group references (buffer, sampler, texture view) alive
until after the bind group itself is released.

## Camera and frame loop

The camera orbits the origin at radius 7.5 with view rotation `(-35, 0, 0)`,
45-degree vertical FOV and a `0.1..256` depth range, preserving the reference
view matrix. The projection is converted from the framework's OpenGL depth
convention to `[0, 1]` clip depth.

Each frame:

1. Updates the camera and uploads the projection/view portion of the uniform
   block.
2. Begins the scene render pass with the dark-gray clear and depth attachment.
3. Binds the pipeline, uniform/sampler/array bind group and cube buffers.
4. Issues one instanced indexed draw for all layers and presents the frame.

## Controls

- Drag with the mouse to orbit, pan with the middle button, zoom with the wheel
  or right button.

## Running

```shell
python build.py texture_array run
```

Web builds:

```shell
python build.py texture_array web
python build.py texture_array web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Texture Array](texture_array.png)

## Reference

- <https://github.com/SaschaWillems/Vulkan/tree/master/examples/texturearray>
