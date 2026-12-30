# Texture Binding Arrays

Native Vulkan showcase of **binding arrays** (descriptor-indexed arrays of
separate textures and samplers), ported from wgpu's `texture_arrays` feature
example. Four 1×1 colour textures are bound as `binding_array<texture_2d<f32>>`
and `binding_array<sampler>` and indexed at runtime, rendering four quadrants:
top-left red, bottom-left blue, top-right green, bottom-right white.

## What this example teaches

- The difference between an **array texture** (`texture_array`: one
  `texture_2d_array<f32>` view with multiple layers) and a **texture binding
  array** (`binding_array<texture_2d<f32>>`: an array of separate 2D texture
  views at one bind point).
- Requesting `.Texture_Binding_Array`, checking for
  `.Sampled_Texture_And_Storage_Buffer_Array_Non_Uniform_Indexing`, and using
  adapter limits (`use_adapter_limits = true`) so the binding-array limits are
  non-zero.
- Uniform indexing: a dynamic-offset uniform buffer selects the binding-array
  element, rendering the left and right quads with two draws using offsets 0
  and 256.
- Non-uniform indexing: a flat per-vertex `i32` index selects the array
  element per fragment, rendering both quads in a single indexed draw.
- Switching between both paths at runtime with ImGui while producing the same
  image.

### Platform and backend support

This example is native-only (`#+build !js`) and Vulkan-only
(`backends = {.Vulkan}`). Binding arrays require descriptor indexing
(update-after-bind descriptors, runtime descriptor arrays and non-uniform
indexing). odin-gpu's D3D11 adapter reports binding-array limits as `0`, the GL
/ WebGL2 backend rejects binding-array layouts, and standard WebGPU does not
expose binding arrays.

## Device setup

`Application_Descriptor` requests the binding-array feature, lists non-uniform
indexing as optional and selects the Vulkan backend:

```odin
app.run(app.Application_Descriptor {
    title = TITLE,
    required_features = []gpu.Feature_Name{.Texture_Binding_Array},
    optional_features = []gpu.Feature_Name{
        .Sampled_Texture_And_Storage_Buffer_Array_Non_Uniform_Indexing,
    },
    backends = {.Vulkan},
    use_adapter_limits = true,
    ...
})
```

`use_adapter_limits = true` is required because the portable downlevel limits
set `max_binding_array_elements_per_shader_stage` and
`max_binding_array_sampler_elements_per_shader_stage` to zero. The framework
enables each optional feature only when the adapter advertises it; the
non-uniform pipeline is created only when `gpu.device_has_feature` reports
`.Sampled_Texture_And_Storage_Buffer_Array_Non_Uniform_Indexing`. Otherwise the
example falls back to the uniform-indexing path.

## Resources

Four 1×1 `.RGBA8_Unorm_Srgb` textures (red, green, blue, white) are created with
`.Texture_Binding` / `.Copy_Dst` usage and uploaded with `queue_write_texture`.
A shared sampler uses nearest filtering and clamp-to-edge addressing, matching
wgpu's default `SamplerDescriptor`.

### Vertex layout

Two NDC quads are uploaded as 8 vertices and 12 `u32` indices (6 per quad):

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[2]f32` | 0 | 0 (`Float32x2`) |
| `tex_coord` | `[2]f32` | 8 | 1 (`Float32x2`) |
| `index` | `i32` | 16 | 2 (`Sint32`) |
| stride | | 20 bytes | |

`index` is `0` for the left quad and `1` for the right quad. The uniform path
ignores it; the non-uniform path uses it via a `@interpolate(flat)` varying.

### Bind groups

Bind group 0 (shared, fragment stage):

| Binding | Resource | Count | Purpose |
| --- | --- | --- | --- |
| 0 | `binding_array<texture_2d<f32>>` | 2 | Top row: red (0), green (1) |
| 1 | `binding_array<texture_2d<f32>>` | 2 | Bottom row: blue (0), white (1) |
| 2 | `binding_array<sampler>` | 2 | Filtering sampler for each element |

Bind group 1 (uniform-indexing path, fragment stage):

| Binding | Resource | Purpose |
| --- | --- | --- |
| 0 | Dynamic-offset uniform buffer, 4-byte minimum | `Uniforms { index: u32 }` |

The uniform buffer is 128 `u32` words (512 bytes): word 0 (byte offset 0) holds
`0` and word 64 (byte offset 256) holds `1`. `render_pass_set_bind_group` takes
the dynamic offset in `[]u32`, aligned to
`minUniformBufferOffsetAlignment` (256 is safe on Vulkan).

## Shaders

Both WGSL files start with `enable binding_array;` and declare runtime-sized
binding arrays whose element count comes from the layout entries' `count = 2`:

```wgsl
@group(0) @binding(0) var texture_array_top: binding_array<texture_2d<f32>>;
@group(0) @binding(1) var texture_array_bottom: binding_array<texture_2d<f32>>;
@group(0) @binding(2) var sampler_array: binding_array<sampler>;
```

The base module (`texture_binding_arrays.wgsl`) holds `vert_main` and
`uniform_main`. `uniform_main` selects the element from a uniform:

```wgsl
rgb = textureSampleLevel(
    texture_array_top[uniforms.index],
    sampler_array[uniforms.index],
    fragment.tex_coord,
    0.0,
).rgb;
```

The non-uniform module (`texture_binding_arrays_non_uniform.wgsl`) holds only
`non_uniform_main` and selects the element from the flat per-quad varying:

```wgsl
rgb = textureSampleLevel(
    texture_array_top[fragment.index],
    sampler_array[fragment.index],
    fragment.tex_coord,
    0.0,
).rgb;
```

Non-constant binding-array indices lower to SPIR-V with the `NonUniform`
decoration and require the device's non-uniform-indexing feature. Both shaders
use `textureSampleLevel(..., 0.0)` because the textures have one mip level; the
top half of each quad (`tex_coord.y <= 0.5`) samples the top texture array and
the bottom half samples the bottom array.

## Pipelines and draw paths

Both render pipelines share the vertex stage (`vert_main`), the 20-byte `Vertex`
layout, `.Triangle_List` topology, CCW front face, culling disabled, no depth
or stencil attachment (the two quads do not overlap) and one colour target in
`ctx.render_format`.

- **Non-uniform indexing (default when supported):** pipeline layout has only
  group 0 and the fragment stage uses `non_uniform_main`. One call draws all 12
  indices:
  `render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)`.
- **Uniform indexing (fallback / selectable):** pipeline layout has groups 0
  and 1 and the fragment stage uses `uniform_main`. Two calls each draw 6
  indices, changing bind group 1's dynamic offset between draws:
  left quad with offset `0` (`first_index = 0`), right quad with offset `256`
  (`first_index = 6`).

## Frame loop

1. Build the ImGui frame and mode selector.
2. Acquire the swapchain view and begin the scene pass (black clear).
3. Bind group 0, the vertex buffer and the index buffer.
4. Issue the non-uniform draw or the two uniform-indexing draws.
5. Render the ImGui draw data, end the pass, submit and present.

## Controls

The ImGui overlay switches the indexing mode:

- **Non-uniform indexing (1 draw)** — visible when the adapter supports
  non-uniform indexing; uses the flat per-quad vertex index.
- **Uniform indexing (2 draws, dynamic offset)** — always available; uses the
  dynamic-offset uniform buffer.

Both modes render the same red/blue left half and green/white right half.

## Resource lifetime

`init` creates textures/views/sampler, geometry, layouts, bind groups,
pipelines, then ImGui. `quit` shuts down ImGui first, then releases pipelines
and pipeline layouts, bind groups and the uniform buffer, bind group layouts,
the sampler and each texture view before its texture, and finally the index and
vertex buffers. `event` forwards input to ImGui; there is no camera or resize
handling because the scene renders directly to the swapchain.

## Running

From the `examples` directory (Vulkan backend):

```shell
python build.py texture_binding_arrays run
```

The example is native-only; web builds are not supported because binding
arrays are not part of standard WebGPU and the WebGL2 backend has no
descriptor-indexing equivalent.

## Screenshot

![Texture Binding Arrays](texture_binding_arrays.png)

## Reference

- <https://github.com/gfx-rs/wgpu/tree/trunk/examples/features/src/texture_arrays>
