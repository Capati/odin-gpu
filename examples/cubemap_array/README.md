# Cube Map Array

Loads a KTX cube-map array containing three complete cubemaps (18 faces total),
renders the selected cubemap as a skybox, and shades a reflective glTF object
(sphere, teapot, torusknot or venus) with reflections sampled from the same
`texture_cube_array<f32>`.

## What this example teaches

- Loading a cube-map array through the opt-in `ktx_app` framework loader
  (`utils/libktx`), allocating an 18-layer GPU texture and a `.Cube_Array` view
  covering all three cubemaps and nine mip levels. (Native Vulkan/D3D11/GL and
  browser WebGPU support cube arrays; browser WebGL2 does not expose the
  required extension, so the web showcase is WebGPU-only.)
- Sampling `texture_cube_array<f32>` in WGSL with
  `textureSampleLevel(texture, sampler, direction, cube_map_index, lod_bias)`,
  where the vec3 direction and integer cube-map index are separate arguments
  (GLSL's `samplerCubeArray` packs them into a `vec4`).
- Sharing one bind group between two pipelines: a front-culled skybox pipeline
  (translation removed from the view matrix) and a back-culled, depth-tested
  reflection pipeline.
- View-space reflection shading: reflect the view-space position about the
  normal, rotate the reflection into world space with the inverse view matrix,
  and sample the cube-map array at the uniform-selected cube-map index and LOD.
- The reference ImGui controls: cube-map index slider, LOD-bias slider, object
  type combo and skybox checkbox.

## Cube-map array asset

`assets/textures/cubemap_array.ktx` is a KTX1 RGBA8 texture with:

- 256×256 faces,
- three cube maps (`numLayers = 3`, so 18 face layers),
- nine mip levels (a full chain),
- face order per cube map: `+X, -X, +Y, -Y, +Z, -Z`.

`ktx_app.ktx_texture_init_from_file` parses the KTX header/KVD through
`utils/libktx`, maps `GL_RGBA8` to `RGBA8_Unorm`, uploads every face/mip level
to the matching array layer and creates a `.Cube_Array` view whose array layer
count is `3 * 6 = 18`. The example derives `cube_map_count = 18 / 6 = 3` from
the uploaded texture extent.

The sampler uses linear min/mag/mipmap filtering, clamp-to-edge addressing in
all axes, LOD range `0..9` and 16× anisotropy, matching the reference.

## Frame uniforms and bind group

`Uniforms` matches the reference `UniformData` block (208 bytes with 16-byte
alignment):

```text
projection      mat4   64 bytes   [0, 1] clip-depth projection
view            mat4   64 bytes   camera view matrix (reference ubo.model)
inv_view        mat4   64 bytes   inverse view (reference ubo.invModel)
lodBias         f32     4 bytes   explicit LOD for textureSampleLevel
cubeMapIndex    i32     4 bytes   selected cube map 0..2
padding                 8 bytes   reaches 16-byte struct alignment
```

The single bind group (group 0) is shared by both pipelines:

| Binding | Resource | Stage | Purpose |
| --- | --- | --- | --- |
| 0 | `Uniforms` uniform buffer | Vertex + Fragment | Projection, view, inverse view, LOD bias and cube-map index |
| 1 | Filtering sampler | Fragment | Linear mip filtering, clamp-to-edge, 16× anisotropy |
| 2 | `texture_cube_array<f32>` view | Fragment | Three cube maps, nine mip levels |

## Geometry

- **Skybox:** `assets/models/cube.gltf` (24 vertices, 36 indices). The skybox
  pipeline consumes only the position attribute (location 0).
- **Objects:** `assets/models/{sphere,teapot,torusknot,venus}.gltf`, all kept
  resident so the object combo only switches buffers.

The example uses the framework glTF loader and bakes node transforms into
world-space vertices. Positions use the node global matrix; normals use its
inverse transpose (the assets include rotation and non-uniform scale) and are
normalized. The shared vertex layout is 24 bytes:

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `normal` | `[3]f32` | 12 | 1 (`Float32x3`) |

### Y-up adaptation

The reference loads its glTF models with `FlipY` (negating vertex/normal Y
after node transforms), leaving a Y-down world. This port keeps glTF's Y-up
geometry, matching the other ports:

- The cube-array lookup mirrors the Y-dependent terms: the skybox keeps only
  the reference's X negation (`uvw = (-pos.x, pos.y, pos.z)`) and the reflection
  keeps only the reference's Z negation (`direction = (r.x, r.y, -r.z)`).
- The fixed view-space light moves from `(0, -5, 5)` to `(0, 5, 5)`, so the
  diffuse/specular lighting matches the reference.
- The orbit camera has radius 4 around the origin and zero view rotation
  (world-space eye `(0, 0, 4)`); the view matrix matches the reference because
  the pose lies on the Y=0 plane.

This follows the same Y-up convention adaptation used by `hdr_bloom`'s
environment cubemap.

## Shaders

`cubemap_array.wgsl` contains four entry points sharing one module and bind
group:

- **`vs_skybox` / `fs_skybox`:** `vs_skybox` outputs `uvw` from the cube
  position and positions the cube with `projection * mat3(view)` (translation
  removed so it surrounds the camera). `fs_skybox` calls:

  ```wgsl
  let color = textureSampleLevel(
      cube_texture, cube_sampler, input.uvw, ubo.cube_map_index, ubo.lod_bias,
  );
  ```

- **`vs_reflect` / `fs_reflect`:** `vs_reflect` transforms the baked object
  into view space with `view`, rotates normals by `mat3(view)`, and forwards
  the view-space position, light vector from `(0, 5, 5)` and `-position` view
  vector. `fs_reflect` computes:

  ```wgsl
  let view_reflection = reflect(normalize(input.pos), normalize(input.normal));
  let world_reflection = (ubo.inv_view * vec4<f32>(view_reflection, 0.0)).xyz;
  let direction = vec3<f32>(world_reflection.x, world_reflection.y, -world_reflection.z);
  ```

  and samples the cube array at `ubo.cube_map_index` and explicit LOD
  `ubo.lod_bias`. Lighting is `0.5 * color + max(dot(N, L), 0) * color +
  pow(max(dot(R, V), 0), 16) * 0.5`, matching the reference.

## Pipelines

Both pipelines share `.Triangle_List` topology, CCW front faces, no blending,
one color target in `ctx.render_format` and the window `DEFAULT_DEPTH_FORMAT`:

- **Skybox:** `.Front` culling, depth test `.Always` with depth writes disabled;
  rendered first so the inner faces of the cube form the background.
- **Reflection:** `.Back` culling, depth test `.Less_Equal` with depth writes
  enabled; drawn over the skybox.

The scene pass clears color to `(0.025, 0.025, 0.025, 1.0)` and depth to 1.0.

## Camera and frame loop

The camera orbits the origin at radius 4 with zero view rotation (world-space
eye `(0, 0, 4)`), 60° FOV, 0.1..256 depth range and a 0.25 rotation speed. Mouse
drag orbits the camera, middle drag pans, and the wheel or right drag zooms.

Each frame:

1. Builds the ImGui overlay and replays queued camera input.
2. Updates the camera, converts the projection to `[0, 1]` depth, computes
   `inv_view = matrix4_inverse(view)` and uploads `Uniforms` (including the
   current cube-map index and LOD bias).
3. Begins the scene pass with color/depth clear and binds group 0.
4. If enabled, draws the skybox cube with the skybox pipeline, then draws the
   selected object with the reflection pipeline.
5. Renders the ImGui draw data, ends the pass, submits and presents.

## Controls

- **Cube map** slider: selects cube map 0..2 (default 1).
- **LOD bias** slider: selects explicit mip LOD 0..9 for both skybox and
  reflections (higher values blur toward coarser mips).
- **Object type** combo: Sphere, Teapot, Torusknot or Venus (default Sphere).
- **Skybox** checkbox: toggles the background cube (default on).
- **Mouse drag**: orbit the camera.

## Resource lifetime

`init` loads the cube-map array and sampler, loads/bakes the five meshes, then
creates layouts, the uniform buffer/bind group, both pipelines, camera/depth
target and ImGui. `quit` shuts down ImGui, then releases both pipelines, the
pipeline layout, bind group layout, bind group and uniform buffer, the sampler,
the `Ktx_Texture` (view before texture), all mesh vertex/index buffers and the
depth attachment.

## Running

From the `examples` directory:

```shell
python build.py cubemap_array run
```

Web build:

```shell
python build.py cubemap_array web
```

The web demo is WebGPU-only: browsers' WebGL2 contexts generally do not expose
`EXT_texture_cube_map_array`, so the GL/WebGL2 backend cannot create a
`.Cube_Array` view there. Native OpenGL works on drivers that expose the
extension (such as desktop NVIDIA GL).

## Screenshot

![Cube Map Array](cubemap_array.png)

## Reference

- <https://github.com/SaschaWillems/Vulkan/tree/master/examples/texturecubemaparray>
