# Vertex Attributes

Learn how a graphics pipeline describes the memory layout of vertex data by
rendering the same Sponza scene through two pipelines that share one shader:
one interleaved vertex buffer, and four separate per-attribute buffers. Both
paths produce the same pixels; only the way the vertex data is stored and bound
changes.

## What this example teaches

- How a `Vertex_Buffer_Layout` maps bytes in a vertex buffer to WGSL
  `@location(...)` inputs.
- Why an interleaved layout needs one buffer and four attribute offsets, while
  a separate layout uses four buffer slots with one attribute each.
- How two `Render_Pipeline`s can share one `Shader_Module` and reuse the same
  index buffer.
- How the Sponza glTF scene is converted into both layouts, including baking the
  node transform and materializing per-material color/normal bind groups.

## The same vertex, stored two ways

Each vertex has four attributes:

| Attribute | WGSL input | Format | Bytes | Interleaved offset | Separate slot |
| --- | --- | --- | ---: | ---: | ---: |
| Position | `@location(0)` | `Float32x3` | 12 | 0 | 0 |
| Normal | `@location(1)` | `Float32x3` | 12 | 12 | 1 |
| UV | `@location(2)` | `Float32x2` | 8 | 24 | 2 |
| Tangent | `@location(3)` | `Float32x4` | 16 | 32 | 3 |

In the interleaved layout, `Vertex` is 48 bytes and one buffer binding (slot 0)
describes the whole vertex. The GPU advances 48 bytes per vertex and reads each
attribute at its offset:

```text
one buffer, slot 0, stride 48
+--------+--------+------+----------+--------+--------+------+----------+
| pos.x  | pos.y  | ...  | tangent  | pos.x  | pos.y  | ...  | tangent  |
+--------+--------+------+----------+--------+--------+------+----------+
| <------------- vertex 0 --------->|<------------- vertex 1 --------->|
offset 0 12      24     32
```

In the separate layout, each attribute has its own buffer. All four attributes
use offset 0 inside their buffer, and the buffer slot number is the binding
channel:

```text
slot 0 (stride 12): pos0 = (x,y,z) | pos1 = (x,y,z) | ...
slot 1 (stride 12): nrm0 = (x,y,z) | nrm1 = (x,y,z) | ...
slot 2 (stride 8):  uv0  = (u,v)   | uv1  = (u,v)   | ...
slot 3 (stride 16): tan0 = (x,y,z,w) | tan1 = ...  | ...
```

The shader does not know or care which layout is active: both pipelines expose
the same four `@location` inputs, so `vs_main` and `fs_main` are identical.

## One shader, two pipelines

The interleaved pipeline passes one buffer layout:

```odin
interleaved_layout := gpu.Vertex_Buffer_Layout {
    array_stride = size_of(Vertex), // 48 bytes
    step_mode    = .Vertex,
    attributes = {
        {format = .Float32x3, offset = 0,  shader_location = 0},
        {format = .Float32x3, offset = 12, shader_location = 1},
        {format = .Float32x2, offset = 24, shader_location = 2},
        {format = .Float32x4, offset = 32, shader_location = 3},
    },
}
```

The separate pipeline passes four layouts, one per slot:

```odin
separate_layouts := [4]gpu.Vertex_Buffer_Layout {
    {array_stride = 12, step_mode = .Vertex, attributes = {
        {format = .Float32x3, offset = 0, shader_location = 0},
    }},
    {array_stride = 12, step_mode = .Vertex, attributes = {
        {format = .Float32x3, offset = 0, shader_location = 1},
    }},
    {array_stride = 8, step_mode = .Vertex, attributes = {
        {format = .Float32x2, offset = 0, shader_location = 2},
    }},
    {array_stride = 16, step_mode = .Vertex, attributes = {
        {format = .Float32x4, offset = 0, shader_location = 3},
    }},
}
```

At draw time, the matching vertex buffers are bound to those slots:

```odin
// Interleaved
gpu.render_pass_set_pipeline(rpass, state.pipeline_interleaved)
gpu.render_pass_set_vertex_buffer(rpass, 0, state.interleaved_vertex_buffer, ...)

// Separate
gpu.render_pass_set_pipeline(rpass, state.pipeline_separate)
gpu.render_pass_set_vertex_buffer(rpass, 0, state.separate_position_buffer, ...)
gpu.render_pass_set_vertex_buffer(rpass, 1, state.separate_normal_buffer, ...)
gpu.render_pass_set_vertex_buffer(rpass, 2, state.separate_uv_buffer, ...)
gpu.render_pass_set_vertex_buffer(rpass, 3, state.separate_tangent_buffer, ...)
```

Both pipelines share the same index buffer and the same list of
`Draw_Range`s. Switching the ImGui radio button only changes which pipeline and
vertex buffers are bound; the draw ranges never change.

## Scene and material setup

The example loads `assets/models/Sponza.glb` with the framework glTF loader.
The model has one node with a uniform scale, 103 primitives and 25 materials.

1. **Bake the transform.** The node's world transform is applied to positions
   and normals, then the transformed vertices are appended to both the
   interleaved and separate CPU arrays.
2. **Rebase indices.** Each primitive's indices are offset to the new global
   vertex range and appended to one shared `u32` index buffer. One `Draw_Range`
   remembers the index range and material for each primitive.
3. **Upload both vertex layouts.** Five vertex buffers are created: one
   interleaved buffer and four separate buffers (position, normal, UV, tangent).
4. **Upload materials.** Each glTF material gets a bind group with its base
   color texture, normal texture and a small uniform block containing
   `alphaMask` and `alphaMaskCutoff`. Textures are uploaded as `RGBA8_Unorm`
   with CPU-generated mip chains. Materials without a normal map use a shared
   flat-normal texture.
5. **Bind groups.**
   - Group 0 (per frame): projection matrix, view matrix, light position and
     camera position.
   - Group 1 (per material): color sampler/texture, normal sampler/texture and
     the alpha-mask uniform.

The reference pushes the node matrix and alpha-mask values as push constants.
In this port the single Sponza node transform is baked into the vertices and
the alpha-mask values live in the per-material uniform, so the example works on
backends without immediates/push constants as well.

## Shading

`vertex_attributes.wgsl` is a compact normal-mapped Phong shader:

- The vertex stage transforms world-space positions by `projection * view` and
  passes the direction to the light and camera.
- The fragment stage samples base color and normal maps before the alpha-mask
  `discard` so texture derivatives remain in uniform control flow on WebGPU.
- Tangent-space normals are reconstructed with the vertex normal, tangent and
  bitangent (`cross(normal, tangent) * tangent.w`).
- Diffuse lighting has a `0.1` ambient floor and specular uses the reflected
  light direction with a `32.0` exponent, matching the reference shader.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui frame and replays queued scene input to the camera.
2. Uploads the frame uniform block (`projection`, `view`, `lightPos`, `viewPos`).
3. Begins a render pass clearing color to dark gray and depth to 1.
4. Binds group 0, the shared index buffer, the selected pipeline and the
   matching vertex buffers.
5. For each draw range, binds that primitive's material bind group (group 1)
   and calls `render_pass_draw_indexed`.
6. Renders the ImGui overlay and submits/presents the command buffer.

## Controls

- **Interleaved / Separate** radio button in the ImGui overlay switches the
  vertex layout. `Separate` is selected initially, matching the reference
  sample.
- **W/A/S/D** move the first-person camera (the example raises the movement
  speed to 4.0 world units per second for the scaled Sponza scene).
- Drag with the mouse to look around.

## Running

```shell
python build.py vertex_attributes run
```

Web builds:

```shell
python build.py vertex_attributes web
python build.py vertex_attributes web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Vertex Attributes](vertex_attributes.png)

## Reference

- <https://github.com/SaschaWillems/Vulkan/tree/master/examples/vertexattributes>
