# Gears

Renders three animated procedural gears (red, green and blue) generated on the
CPU into one shared vertex buffer and one shared index buffer. Each gear is
issued as a separate indexed draw using its own index offset/count and a
non-zero `first_instance` value, which the vertex shader uses to select its
model matrix from a uniform array.

## What this example teaches

- Procedural mesh generation for gear teeth, tooth flanks, front/back faces and
  the inner cylinder wall directly into dynamic vertex and index arrays.
- Keeping GPU allocations small: all gears share one vertex buffer and one index
  buffer; only the draw's index range and first instance differ.
- Using `first_instance` with `@builtin(instance_index)` to index an array of
  model matrices inside one uniform block.
- Depth test/write with back-face culling and per-vertex color with simple
  ambient, diffuse and specular lighting.
- Preserving reference shader quirks intentionally while adapting the world and
  camera to the port's standard Y-up conventions.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/gears

## Gear geometry

Three gear definitions match the reference sample, with the Y-up port's
mirrored positions and negated Z rotation controls:

| Gear | Inner r | Outer r | Width | Teeth | Tooth depth | Color | Position | `rot_speed` | `rot_offset` |
| --- | ---: | ---: | ---: | ---: | ---: | --- | --- | ---: | ---: |
| Red | 1.0 | 4.0 | 1.0 | 20 | 0.7 | `(1, 0, 0)` | `(-3, 0, 0)` | `-1` | `0` |
| Green | 0.5 | 2.0 | 2.0 | 10 | 0.7 | `(0, 1, 0.2)` | `(3.1, 0, 0)` | `2` | `9` |
| Blue | 1.3 | 2.0 | 0.5 | 10 | 0.7 | `(0, 0, 1)` | `(-3.1, 6.2, 0)` | `2` | `30` |

For each gear:

```text
r0 = inner_radius
r1 = outer_radius - tooth_depth / 2
r2 = outer_radius + tooth_depth / 2
da = 2*PI / num_teeth / 4
```

Each tooth spans `4 * da` radians and contributes its front/back faces, tooth
front/back faces, four outer tooth faces (leading flank, tip, trailing flank and
root land) and the inner cylinder wall. `index_start` is captured before that
gear's indices are appended, and `index_count` is the delta after generation.

The shared vertex layout is 36 bytes (`VertexInput` in `gears.wgsl`):

| Field | Type | Offset | Shader location |
| --- | --- | --- | --- |
| `position` | `[3]f32` | 0 | 0 (`Float32x3`) |
| `normal` | `[3]f32` | 12 | 1 (`Float32x3`) |
| `color` | `[3]f32` | 24 | 2 (`Float32x3`) |

## Uniforms and bind group

`Uniforms` is 336 bytes with 16-byte alignment at group 0, binding 0, visible to
the vertex stage:

| Field | Type | Offset | Purpose |
| --- | --- | ---: | --- |
| `projection` | `mat4x4<f32>` | 0 | `[0, 1]` clip-depth projection |
| `view` | `mat4x4<f32>` | 64 | world-space Y-up camera view |
| `light_pos` | `vec4<f32>` | 128 | world-space light `(0, 0, 2.5, 1)` |
| `model` | `array<mat4x4<f32>, 3>` | 144 | per-gear `translate * rotateZ` |

The reference timer speed is `0.25 * 0.25 = 0.0625` cycles per second. The
example wraps `timer` at `1.0` and computes:

```text
degree = timer * 360
model[i] = translate(gear.pos) * rotateZ(radians(gear.rot_speed * degree + gear.rot_offset))
```

The projection is converted from the framework camera's OpenGL-style
`[-1, 1]` near depth to the `[0, 1]` clip-depth range expected by pipelines.

## Y-up adaptation

The reference builds gear geometry in the XY plane and relies on Vulkan's
Y-down viewport, so its blue gear at `( -3.1, -6.2, 0 )` appears above the red
gear. Its look-at camera uses position `(0, 2.5, -16)`, rotation zero, 60-degree
FOV and near/far `0.001/256`.

This port keeps standard Y-up world space by:

- mirroring generated vertex positions and normals across Y, and reversing
  triangle winding so front faces stay CCW with `.Back` culling;
- mirroring the blue gear position to `(-3.1, +6.2, 0)`;
- negating each gear's Z rotation speed and offset (`rot_speed` and
  `rot_offset` in the table above);
- keeping the light at `(0, 0, 2.5)` (its Y is already zero);
- placing the standard orbit camera at target `(0, 2.5, 0)` with radius `16` and
  rotation zero, which puts the eye at `(0, 2.5, 16)` looking along negative Z.

## Shaders

`gears.wgsl` contains one vertex/fragment pair:

- **Vertex stage (`vs_main`):** reads `ubo.model[instance_index]`, computes
  `model_view = view * model`, rotates the normal by the model's upper-left 3x3,
  transforms the vertex position and projects it with `projection`.
- **Reference quirks preserved:** the reference computes
  `outEyePos = vec3(modelView * pos)` (applying `modelView` a second time) and
  computes the view light with GLSL `vec4(lightpos, 1) * modelView`, a row-vector
  multiply. The port writes that multiply as four per-column dot products (the
  same result as `transpose(modelView) * light`). Both are reproduced here so
  the shading matches the upstream image, with comments explaining the
  equivalent WGSL forms.
- **Fragment stage (`fs_main`):** computes the view eye vector and reflection,
  then combines `ambient (0.2) + diffuse (0.5 * max(N·L, 0))` multiplied by the
  per-vertex color with a `0.5` white specular term using
  `pow(max(R·V, 0), 0.8) * 0.25`.

## Frame loop

Each frame in `iterate`:

1. Builds the ImGui overlay and replays queued camera input.
2. Advances the timer, updates all three model matrices and uploads `Uniforms`.
3. Begins the scene pass, binds the pipeline, bind group, shared vertex buffer
   and shared Uint32 index buffer once.
4. Issues one `render_pass_draw_indexed` per gear with its `index_count`,
   `first_index = gear.index_start` and `first_instance = i`, so
   `@builtin(instance_index)` selects `model[i]`.
5. Draws the ImGui overlay in the same pass, submits and presents.

## Controls

The reference has no settings panel; the overlay shows the example title and a
short description. Left-drag orbits the camera, middle-drag pans and
right-drag/wheel zooms using the framework's orbit camera input. Web builds
also show the ImGui frame-time/FPS line in the overlay; native builds show the
same metrics in the window title instead.

## Running

```shell
python build.py gears run
```

Web builds:

```shell
python build.py gears web
python build.py gears web -define:GPU_DEFAULT_BACKEND=GL
```

## Screenshot

![Gears](gears.png)
