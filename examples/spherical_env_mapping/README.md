# Spherical Environment Mapping

Shades a glTF Chinese dragon with spherical environment mapping (matcaps)
stored in a 2D texture array. The ImGui overlay switches between the six
material captures at runtime.

## What this example teaches

- Loading a 2D texture array through the opt-in `ktx_app` framework loader
  (`utils/libktx`), allocating a 6-layer GPU texture and a `.D2_Array` view.
- Spherical environment mapping (matcap shading) without lights: reflect the
  normalized view-space eye vector around the view-space normal, project the
  reflection onto the sphere map, and sample the matcap array at the selected
  layer.
- Passing an integer layer index from the uniform block to the fragment stage
  through a `@interpolate(flat)` varying, then sampling with WGSL's separate
  coordinate + array-index operands.
- Baking glTF node transforms and material base colors into vertex color
  (`PreTransformVertices | PreMultiplyVertexColors`) so the fragment shader's
  `color.r * 2` tint reproduces the reference's red body material and dimmer
  gray material.

## Matcap texture array

`assets/textures/matcap_array_rgba.ktx` is a KTX1 RGBA8 texture with:

- 256×256 texels,
- six layers (one material capture per layer),
- one mip level.

`ktx_app.ktx_texture_init_from_file` parses the KTX header/KVD through
`utils/libktx`, maps `GL_RGBA8` to `RGBA8_Unorm`, uploads all six layers to
`origin.z = layer`, passes `texture_binding_view_dimension = .D2_Array` when
creating the GPU texture (so GL/WebGL2 allocate a 2D-array storage target
instead of treating square six-layer storage as a cube map), and creates a
`.D2_Array` view (`array_layer_count = 6`). The example derives
`matcap_layer_count = 6` from the uploaded texture extent.

The sampler uses linear min/mag/mipmap filtering, clamp-to-edge addressing in
all axes, LOD range `0..1` and 16× anisotropy, matching the reference
`Texture2DArray` defaults.

## Shader math

The WGSL shader is a direct port of `sem.vert` / `sem.frag`:

- **Vertex stage:** transforms by `modelView = view * model`; forwards
  `normalize(modelView * vec4(position, 1))` as the view-space eye position,
  `normalize(mat3(normal) * normal)` as the view-space normal, the baked vertex
  color and the flat `texIndex` uniform.
- **Fragment stage:** computes the view-space reflection
  `r = reflect(eyePos, normal)`, projects it onto the sphere map:

  ```wgsl
  let r2 = vec3<f32>(r.x, r.y, r.z + 1.0);
  let m = 2.0 * length(r2);
  let vn = vec2<f32>(r.x / m + 0.5, 0.5 - r.y / m);
  let matcap = textureSample(matcap_texture, matcap_sampler, vn, input.tex_index);
  ```

  The sphere-map V coordinate is flipped because this port keeps glTF geometry
  Y-up while the reference loader mirrors it with `FlipY`: the view-space Y
  axis (and reflected vector) is mirrored relative to the reference, so
  `0.5 - r.y / m` restores the reference matcap lighting orientation.

  and tints the matcap by `clamp(color.r * 2.0, 0.0, 1.0)` with output alpha 1.

The reference uses a combined `sampler2DArray` binding and packs the layer
index into `vec3(vN, inTexIndex)`. WebGPU splits the sampler and texture and
WGSL takes the layer index as a separate integer operand, so the bind group has
separate sampler (binding 1) and texture (binding 2) entries.

## Uniforms and bind group

`Uniforms` matches the reference `UniformData` block (272 bytes with 16-byte
alignment):

```text
projection      mat4   64 bytes   [0, 1] clip-depth projection
model           mat4   64 bytes   identity (reference layout parity)
normal          mat4   64 bytes   inverse-transpose of view * model
view            mat4   64 bytes   camera view matrix
texIndex        i32     4 bytes   selected matcap layer 0..5
padding                12 bytes   reaches 16-byte struct alignment
```

Bind group (group 0):

| Binding | Resource | Stage | Purpose |
| --- | --- | --- | --- |
| 0 | `Uniforms` uniform buffer | Vertex | Projection, model, normal matrix, view and material-cap index |
| 1 | Filtering sampler | Fragment | Linear/clamp/anisotropic matcap sampler |
| 2 | `texture_2d_array<f32>` view | Fragment | Six 256×256 matcap layers |

## Model and vertex layout

`assets/models/chinesedragon.gltf` has an embedded buffer, two meshes/nodes and
two materials with no textures or `COLOR_0` attribute:

- body material base color `(0.69, 0, 0)` → `color.r * 2` clamps to 1 (full
  matcap),
- secondary material base color `(0.133, 0.133, 0.133)` → tint ≈ 0.266
  (dimmer matcap).

The framework glTF loader supplies default white vertex color; the example
bakes each node's global transform into positions, its inverse transpose into
normals, multiplies `material.base_color_factor` into vertex color, and
combines both meshes into one vertex/index buffer. The interleaved layout is
36 bytes:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `normal` | `[3]f32` | 12 | 1 (`Float32x3`) |
| `color` | `[3]f32` | 24 | 2 (`Float32x3`) |

### Y-up adaptation

The reference loads the model with `FlipY` (Y-down world). This port keeps
glTF's Y-up geometry and node transforms, keeps the reference camera position
`(0, 0, -3.5)`, and mirrors the pitch from `-25` to `+25` degrees (rotation
`(25, 23.75, 0)`), following the `shadow_mapping` convention. Because the
camera/geometry adaptation mirrors view-space Y relative to the reference, the
matcap sphere-map lookup flips V (`0.5 - r.y / m`) so the lighting highlights
keep the same screen orientation as the reference image. The matcap lookup uses
view-space eye position/normal and the view-space normal matrix, so the rest of
the shading math is unchanged.

## Pipeline and camera

The render pipeline uses `.Triangle_List`, CCW front face, `.Back` culling,
depth testing/writing with `.Less_Equal` against a window-sized
`DEFAULT_DEPTH_FORMAT` target, no blending and one swapchain color target. The
scene pass clears to `(0.025, 0.025, 0.025, 1.0)`.

The look-at camera sits at `(0, 0, -3.5)`, rotation `(25, 23.75, 0)`, 60° FOV,
0.1..256 depth range and 0.75 rotation speed. Mouse drag orbits the dragon.

Each frame:

1. Builds the ImGui overlay and replays queued camera input.
2. Advances the camera, converts the projection to `[0, 1]` depth, computes
   `normal = inverseTranspose(view * model)` and uploads `Uniforms` (including
   the selected material cap).
3. Begins the scene pass and binds the pipeline, bind group, vertex/index
   buffers.
4. Draws the dragon and the ImGui draw data, ends the pass, submits and
   presents.

## Controls

- **Material cap** slider: selects matcap layer 0..5 (default 0).
- **Mouse drag**: orbit the look-at camera.

## Resource lifetime

`init` loads the texture array and sampler, loads/bakes the dragon, then creates
layouts, the uniform buffer/bind group, pipeline, camera/depth target and ImGui.
`quit` shuts down ImGui, then releases the pipeline, pipeline layout, bind group
layout, bind group and uniform buffer, the sampler, the `Ktx_Texture` (view
before texture), the index/vertex buffers and the depth attachment.

## Running

From the `examples` directory:

```shell
python build.py spherical_env_mapping run
```

Web builds:

```shell
python build.py spherical_env_mapping web
python build.py spherical_env_mapping web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Spherical Environment Mapping](spherical_env_mapping.png)

## Reference

- <https://github.com/SaschaWillems/Vulkan/tree/master/examples/sphericalenvmapping>
