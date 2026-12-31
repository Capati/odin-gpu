# Examples

Live WebGPU demos (with WebGL2 fallback where supported) of every example:
<https://capati.github.io/odin-gpu/examples/>

Small examples ordered by complexity. Run any of them natively with:

```shell
python build.py <name> run
```

Every example keeps its WGSL shaders and prebuilt `.odsp` packages in its
`shaders/` directory. Regenerate all packages with:

```shell
python examples/build_shaders.py
```

Pass a target name to rebuild one example, for example
`python examples/build_shaders.py compute_nbody`. On Vulkan and WebGPU, build
with `-define:ODIN_SHADER_PACKAGE=true` to load the prebuilt packages instead of
compiling WGSL at module creation. WebGPU packages forward their WGSL payload
to the normal WebGPU shader path; WebGL2 has no package path and keeps using
WGSL. For example:

```shell
python build.py compute_nbody run -define:ODIN_SHADER_PACKAGE=true
```

To verify that the WGSL and shader-package paths agree, run the back-to-back
readback comparison over every example:

```shell
python examples/capture_compare.py
```

It builds each example in debug mode (Vulkan validation layers enabled) with
`ODIN_SHADER_PACKAGE` off and on, runs both with a fixed hidden 640x360 window,
8 frames, a fixed 1/60s step, fixed seed and no input, and requires the final
presented framebuffers to match byte-for-byte. `info` has no rendered frame and
is reported as not run.

## Table of Contents

- [Info](#info)
- [Minimal](#minimal)
- [Clear Screen](#clear-screen)
- [Hello Triangle](#hello-triangle)
- [Square](#square)
- [Blend](#blend)
- [Vertex Buffer](#vertex-buffer)
- [Immediates](#immediates)
- [Coordinate System](#coordinate-system)
- [Colored Cube](#colored-cube)
- [Rotating Cube](#rotating-cube)
- [Two Cubes](#two-cubes)
- [Instanced Cube](#instanced-cube)
- [Textured Cube](#textured-cube)
- [Fractal Cube](#fractal-cube)
- [Cubemap](#cubemap)
- [Cube Map Array](#cube-map-array)
- [3D Texture](#3d-texture)
- [Points](#points)
- [Pseudorandom Number Generation](#pseudorandom-number-generation)
- [Out-of-bounds Viewport](#out-of-bounds-viewport)
- [Stencil Triangles](#stencil-triangles)
- [Pristine Grid](#pristine-grid)
- [Multisampling](#multisampling)
- [Multisampling Alpha to Coverage](#multisampling-alpha-to-coverage)
- [Shadow Mapping](#shadow-mapping)
- [HDR Bloom](#hdr-bloom)
- [Specialization Constants](#specialization-constants)
- [Vertex Attributes](#vertex-attributes)
- [Texture Mapping](#texture-mapping)
- [Texture Array](#texture-array)
- [Texture Binding Arrays](#texture-binding-arrays)
- [Runtime Mip Map Generation](#runtime-mip-map-generation)
- [Spherical Environment Mapping](#spherical-environment-mapping)
- [Screenshot](#screenshot)
- [Physical Based Shading Basics](#physical-based-shading-basics)
- [Gears](#gears)
- [Text Overlay](#text-overlay)
- [Offscreen Rendering](#offscreen-rendering)
- [Full Screen Radial Blur Effect](#full-screen-radial-blur-effect)
- [CPU Based Particle System](#cpu-based-particle-system)
- [Deferred Shading](#deferred-shading)
- [Parallax Mapping](#parallax-mapping)
- [Compute Image Processing](#compute-image-processing)
- [Compute N-Body System](#compute-n-body-system)
- [Compute Shader Cloth Simulation](#compute-shader-cloth-simulation)
- [Indirect Rendering](#indirect-rendering)
- [Distance Field Font Rendering](#distance-field-font-rendering)
- [Compute Shader](#compute-shader)
- [Game of Life](#game-of-life)
- [Timestamp Query](#timestamp-query)
- [Occlusion Query](#occlusion-query)
- [Render Bundles](#render-bundles)
- [Mesh Shader](#mesh-shader)
- [Ray Traced Triangle](#ray-traced-triangle)
- [MicroUI](#microui)
- [ImGui Example](#imgui-example)
- [Threaded Upload](#threaded-upload)
- [glTF Cube](#gltf-cube)
- [OBJ Model](#obj-model)
- [glTF Viewer](#gltf-viewer)

### Info

Prints the library version and the selected adapter information.

### Minimal

Minimalistic render pipeline demonstrating how to render a full-screen
colored quad.

### Clear Screen

This example shows how to set up a color target to clear the screen.

### Hello Triangle

This example shows rendering a basic triangle using a vertex buffer that
holds positions and colors.

### Square

This example shows how to render a static colored square with only using
vertex buffers.

### Blend

This example shows blending in sRGB or linear space.

### Vertex Buffer

Generates procedural triangle geometry with subdivision and renders it using
a vertex buffer. Shows how to create and upload vertex data to the GPU.

### Immediates

Renders a ring of spheres, passing each sphere's color and position to the
vertex shader as immediate data (`var<immediate>`) instead of a per-object
uniform buffer or bind group. Vulkan implements immediates with push constants
and Direct3D 12 with root constants; Direct3D 11 and OpenGL emulate them.
Requests the `Immediates` feature optionally; runs on all backends (WebGPU
browsers without the WGSL `immediate_address_space` extension use a
dynamic-offset uniform-buffer fallback).

### Coordinate System

Illustrates the coordinate systems used in WebGPU. WebGPU's coordinate
systems match DirectX and Metal's coordinate systems in a graphics pipeline.
Y-axis is up in normalized device coordinate (NDC): point(-1.0, -1.0) in NDC
is located at the bottom-left corner of NDC. This example has several options
for changing relevant pipeline state, and displaying meshes with WebGPU or
Vulkan style coordinates.

### Colored Cube

This example demonstrates how to render a colored cube.

### Rotating Cube

This example shows how to bind and sample textures.

### Two Cubes

This example shows some of the alignment requirements involved when updating
and binding multiple slices of a uniform buffer. It renders two rotating
cubes which have transform matrices at different offsets in a uniform buffer.

### Instanced Cube

This example shows the use of instancing.

### Textured Cube

This example shows how to generate a texture on the GPU (a Mandelbrot
fractal, rendered into an R8_Unorm texture) and sample it onto a cube,
using a false-color gradient to visualize escape-time values.

### Fractal Cube

Renders a rotating cube that samples the previous frame, producing a fractal
feedback effect.

### Cubemap

This example shows how to render and sample from a cubemap texture.

The example uses a simplified approach: instead of rendering a cube geometry, it
draws a fullscreen triangle and uses the inverse view-projection matrix to
compute the cubemap sampling direction in the fragment shader.

This means:

- No vertex buffers needed
- No depth texture needed
- Only 3 vertices drawn instead of 36

### Cube Map Array

Loads a 256×256 RGBA8 KTX cube-map array with three cubemaps (18 faces) and
nine mip levels. Draws the selected cubemap as a front-culled skybox and shades
a reflective glTF object (sphere, teapot, torusknot or venus) by sampling the
same `texture_cube_array<f32>` view in a back-culled, depth-tested pipeline. The
ImGui overlay selects the cube map, LOD bias, object type and skybox toggle.

### 3D Texture

Demonstrates 3D texture loading and generation using Perlin noise. A 3D noise
texture is procedurally generated on the CPU using fractal Perlin noise and
uploaded to the GPU as a 3D texture. The depth slice through the volume is
animated over time, showing a smoothly changing cross-section of the noise field
rendered on a lit quad.

Features:

- Procedural 3D Perlin noise generation (fractal noise with 6 octaves)
- 3D texture creation and upload (R8Unorm, 128x128x128)
- Animated depth slice through the 3D volume
- Phong lighting (diffuse + specular)
- GUI button to regenerate the noise texture
- Camera interaction (orbit) via mouse

### Points

This example shows how to render points of various sizes using a quad and
instancing.

### Pseudorandom Number Generation

An example demonstrating pseudorandom number generation on the GPU. A
32-bit PCG hash is used which is fast enough to be useful for real-time,
while also being high-quality enough for almost any graphics use-case.

A pseudorandom number generator (PRNG), also known as a deterministic random
bit generator (DRBG), is an algorithm for generating a sequence of numbers
whose properties approximate the properties of sequences of random numbers.

### Out-of-bounds Viewport

The spec doesn't let you set the viewport's values to be out-of-bounds.
Therefore, the viewport's values need to be clamped to the screen-size, which
means the viewport values can't be defined in a way that makes the viewport
go off the screen. This example shows how to render a viewport out-of-bounds.

### Stencil Triangles

This example renders two different sized triangles to display three same sized triangles, by
demonstrating the use of stencil buffers.

First it draws a small "mask" triangle, which sets the stencil buffer at every pixel to 1.

Then, it draws a larger "outer" triangle which only touches pixels where the stencil buffer is less
than 1.

### Pristine Grid

A simple WebGPU implementation of the "Pristine Grid" technique described in
this wonderful little blog post:

https://bgolus.medium.com/the-best-darn-grid-shader-yet-727f9278b9d8

### Multisampling

Renders the Voyager glTF model with hardware 4x multisampling, resolving a
multisampled colour target into the swapchain through
`Render_Pass_Color_Attachment.resolve_target`. The ImGui overlay toggles MSAA on
and off to compare against single-sample rendering.

### Multisampling Alpha to Coverage

Renders 25 copies of the oaktree glTF model in a 5x5 grid with 4x MSAA and
`Multisample_State.alpha_to_coverage_enabled = true`. The leaf material's
semi-transparent texture alpha becomes per-sample coverage, so overlapping
foliage resolves into the swapchain without a blend pass or draw sorting. The
example owns its 4x colour/depth targets, resolves them through
`Render_Pass_Color_Attachment.resolve_target`, and draws the ImGui status
overlay in a second single-sampled pass.

### Shadow Mapping

Renders the scene from the light's point of view into a depth-only
`Depth32_Float` shadow map, then samples that depth texture through a comparison
sampler (`textureSampleCompareLevel`) with optional 3x3 PCF filtering. Covers a
render pass with no colour attachments, polygon depth bias on the shadow
pipeline, and two glTF scenes baked into world-space geometry. The ImGui overlay
switches scenes, toggles PCF and displays the shadow map depth as a quad.

### HDR Bloom

Renders the scene into two `RGBA16_Float` targets (exposed HDR colour and the
bright parts), blurs the bright target with a separable 25-tap Gaussian filter
in a single `RGBA16_Float` target, then composites the scene and blends the
blurred bloom additively over it. Four glTF objects reflect an HDR environment
cube map (`uffizi_cube.ktx`), which is also drawn as the skybox. The ImGui
overlay selects the object, exposure, bloom and skybox toggles. WebGL2 contexts
without float render targets fall back to `RGBA8_Unorm` offscreen targets.

### Specialization Constants

Builds three render pipelines from one WGSL shader module and switches their
lighting model and toon parameters with pipeline-overridable constants
(`override` declarations supplied through `Pipeline_Compilation_Options.constants`
at pipeline creation). The scene is drawn in three viewports (Phong, toon and
textured); the ImGui overlay lets the toon desaturation constant be edited,
recompiling only the toon pipeline. Model transforms/material colours are baked
from `color_teapot_spheres.gltf` and the textured pass samples
`metalplate_nomips_rgba.ktx`.

### Vertex Attributes

Renders the Sponza glTF scene through two pipelines built from the same shader
module: one uses a single interleaved vertex buffer holding position, normal,
UV and tangent data, while the other uses four separate per-attribute buffers.
The model's node transform and materials are baked/uploaded with their color
and normal maps, and the ImGui overlay switches between the interleaved and
separate layouts (separate selected initially, matching the reference sample).

### Texture Mapping

Loads a mipmapped 512×512 RGBA8 KTX texture through the opt-in framework KTX
loader (`ktx_app`), uploads all 10 mip levels, and renders it on a lit quad with
a depth-tested pipeline. The ImGui overlay exposes a LOD-bias slider that feeds
`textureSampleBias`, visibly selecting coarser mip levels as the bias rises.

### Texture Array

Loads a 7-layer 256×256 RGBA8 KTX texture array through the opt-in framework KTX
loader (`ktx_app`) and draws all layers with one indexed instanced draw call:
each cube instance selects its own array layer from a per-instance uniform
entry, and the fragment shader samples the `texture_2d_array<f32>` view with a
clamp-to-edge linear sampler.

### Texture Binding Arrays

Binds arrays of separate textures and samplers (`binding_array<texture_2d<f32>>`
and `binding_array<sampler>`) and indexes them at runtime, ported from wgpu's
`texture_arrays` feature example. Shows uniform indexing through a
dynamic-offset uniform buffer (two draws) and non-uniform indexing through a
flat per-vertex index (one draw), switchable in ImGui. Requires Vulkan
descriptor indexing with binding-array support. Native Vulkan-only example.

### Runtime Mip Map Generation

Loads a 512×512 RGBA8 metal plate KTX that stores only its base level, builds
the full 10-level mip chain on the GPU at runtime by rendering each level from
the previous one, and draws it on a lit tunnel mesh. The ImGui overlay switches
between no mipmaps, bilinear mipmapping and anisotropic mipmapping, and exposes
a LOD-bias slider that feeds `textureSampleBias`.

### Spherical Environment Mapping

Shades a glTF Chinese dragon with spherical environment mapping (matcaps)
stored in a 6-layer 256×256 RGBA8 2D texture array. The fragment shader reflects
the view-space eye vector around the view normal and samples the selected
matcap layer, while material base colors baked into vertex color reproduce the
reference's bright green body and dimmer secondary material. The ImGui overlay
switches between the six material captures.

### Screenshot

Renders the Chinese dragon glTF model and saves the current framebuffer as a
binary PPM image when the ImGui **Take screenshot** button is clicked. The
example copies the swapchain texture into a 256-byte-row-aligned `Map_Read`
buffer, maps it synchronously, converts BGRA/RGBA pixels to P6 PPM, and saves
`screenshot.ppm` natively or triggers a browser download on the web.

### Physical Based Shading Basics

Renders a 7x7 grid of the selected glTF model with a Cook-Torrance specular BRDF
driven by four point lights. The grid varies metallic left-to-right and
roughness top-to-bottom, and the ImGui overlay selects the base material color
and object type. Grid positions and PBR parameters are supplied through
per-instance vertex attributes, so all 49 cells draw in one instanced call.

### Gears

Generates three procedural animated gears on the CPU into one shared vertex
buffer and one shared index buffer. Each gear is drawn with its own index range
and a non-zero `first_instance`; the vertex shader uses `@builtin(instance_index)`
to select the gear's model matrix from a uniform array. The fragment stage adds
ambient, diffuse and specular lighting to the per-vertex colors.

### Text Overlay

Draws a lit torus knot and a self-contained bitmap-font overlay in the same
render pass. The overlay builds a 256x170 R8 font atlas from embedded stb
Consolas glyph data, generates one textured quad per character, and draws the
title, frame time/FPS, GPU name, view matrix and a projected world-space label
with a second alpha-blended pipeline. Space toggles the overlay.

### Offscreen Rendering

Renders a Chinese dragon into a 512x512 `RGBA8_Unorm` color/depth target with a
Y-mirrored model matrix, then samples that target in a second pass to show a
blurred reflection on a ground plane. The ImGui checkbox **Display render
target** switches the final pass to a fullscreen debug view of the offscreen
image.

### Full Screen Radial Blur Effect

Renders a glowing sphere scene into a 512x512 `RGBA8_Unorm` offscreen target,
draws it again with Phong shading and additively blends a 32-tap radial blur of
the offscreen image over the scene. A `256x1` KTX gradient ramp is loaded as a
height-1 2D texture, and ImGui controls toggle the blur/display mode and edit
the blur scale, strength and origin.

### CPU Based Particle System

Updates 512 CPU-simulated flame and smoke particles and uploads them as a
per-instance vertex buffer each frame. A billboard quad shader reproduces the
reference point-sprite size without `gl_PointSize`, blended with premultiplied
alpha over a normal-mapped fireplace environment lit by an orbiting
view-space light. The **Pause (P)** checkbox or `P` key freezes the simulation
and light timer.

### Deferred Shading

Renders armor and a stone floor into a fixed 2048x2048 three-attachment G-buffer
(`RGBA16_Float` position and normal, `RGBA8_Unorm` albedo/specular) plus depth,
then lights the scene from those textures in a fullscreen composition pass with
six animated point lights. The ImGui **Display** combo switches between the
final composition and the Position, Normals, Albedo and Specular G-buffer
channels; `P` or the **Pause (P)** checkbox freezes the light timer. WebGL2
contexts without float render targets show an unsupported notice instead of
creating invalid `RGBA16_Float` G-buffer attachments.

### Parallax Mapping

Renders a scaled rock plane with a color map and a combined normal + height map
(height in alpha) and switches between color-only, normal mapping, parallax
mapping, steep parallax mapping and parallax occlusion mapping from the ImGui
**Mode** combo. Lighting is evaluated in tangent space, the normal + height map
is sampled at explicit LOD 0, and an orbiting light casts moving highlights over
the surface while an orbit camera lets you inspect the displacement from every
side.

### Compute Image Processing

Applies Emboss, Edge detect and Sharpen 3x3 convolution filters to a 1024x1024
image with a compute shader writing into a storage texture, then displays the
original on the left and the filtered result on the right. Exercises compute
pipelines, `textureLoad`/`textureStore`, a compute-written storage texture
sampled by a later render pass, and two viewports sharing one pipeline.

### Compute N-Body System

Simulates 24576 particles around six attractors with two compute passes: one
accumulates gravitational acceleration using a 1024-entry workgroup shared
position cache, and one integrates positions. The same storage buffer is drawn
directly as per-instance billboard quads with additive blending and a gradient
ramp texture.

### Compute Shader Cloth Simulation

Simulates a 60x60 cloth grid falling onto a sphere with 64 ping-pong compute
substeps per frame: horizontal, vertical and diagonal spring forces and sphere
collision update two storage buffers, and the final substep recalculates vertex
normals. The compute-written buffer is drawn directly as a vertex buffer with
the cloth texture, plus a glTF collision sphere, depth testing and ImGui wind
and pause controls.

### Indirect Rendering

Draws a dense forest of 12 plant meshes with 2048 instances each (24576 objects)
from one combined glTF vertex/index buffer, a per-instance vertex buffer and
indexed indirect draw commands stored in a GPU buffer. Plants sample a 12-layer
texture array with alpha cutouts, a baked glTF sphere provides the sky gradient
and a circular ground plane uses a repeating dry texture. The Statistics
overlay reports the object count; when the optional first-instance indirect
feature is unavailable the example falls back to direct indexed draws.

### Distance Field Font Rendering

Compares signed-distance-field text rendering in the top viewport with a
traditional bitmap font in the bottom viewport using the same generated glyph
geometry for the text `WebGPU`. The SDF fragment shader uses `fwidth` and
`smoothstep` to produce a crisp fill at any scale plus an optional red outline,
while the bitmap path samples a single-mip atlas. An ImGui Settings window
toggles Outline and Splitscreen.

### Compute Shader

A compute pass integrates a particle field in an in-place read/write storage
buffer, then a render pass draws that buffer as instanced quads in the same
frame. Exercises compute pipeline creation, `compute_pass_dispatch_workgroups`,
and the compute-to-vertex barrier between the two passes.

Examples keep their shaders in readable `.wgsl` files at the example root,
usually one module with the vertex, fragment and (where needed) compute entry
points together; some examples (for example `compute_image_processing` or
`ray_traced_triangle`) keep compute and display bindings in a second module for
clarity. Vulkan builds compile that WGSL to SPIR-V with the in-tree compiler;
the web build hands the same source to WebGPU or, on the WebGL2 fallback, to
the in-tree WGSL to GLSL ES translator. There are no per-backend shader
artifacts to rebuild.

### Game of Life

Conway's Game of Life simulated on the GPU: a compute pass reads the previous
generation and writes the next into a second storage buffer, ping-ponging between
two grids several times per frame, then a render pass draws the current
generation as instanced quads.

A MicroUI overlay exposes the simulation speed, the seed density, and a
Randomize button.

### Timestamp Query

Measures GPU frame time with timestamp queries: the render pass stamps its start
and end, the encoder resolves the pair into a buffer, and the CPU reads back the
elapsed milliseconds. The first example to use `Query_Set`. Requires the
`Timestamp_Query` feature; the UI reports when the device lacks it.

### Occlusion Query

Six cubes orbit a common centre, each drawn inside its own occlusion query. The
resolved fragment counts are read back to report which cubes are actually
visible — an occluded cube reports 0 even though it was submitted. Scopes a query
inside a render pass, around a draw, unlike the timestamp example.

### Render Bundles

A ring of asteroids around a planet, drawn one call at a time — deliberately
wasteful, since instancing would collapse it. The same scene-recording body feeds
either a `Render_Bundle` (executed with `render_pass_execute_bundles`) or the pass
directly, and a UI toggle switches between them, with the CPU recording time
measured for whichever path is active. The first example to actually execute a
render bundle; the CTS tests only validate bundle descriptors.

Two backend findings came out of it. First, the
`VK_RECLAIM_BATCH_CAP` assertion in `vk_submit_context_drain_refs` encoded an
invariant that is false for any scene binding many distinct resources, and the
example tripped it at 5000 asteroids — the bound has been removed. Second,
`execute_bundles` replayed through the fully validating public setters, so a
bundle paid validation twice and cost about twice what manual recording did. It now
merges the bundle's record-time usage tally into the pass once and replays without
re-checking bindings while still validating draws against the pipeline. Bundles
went from 2x slower to ~1.2-1.4x faster, measured as a rolling average rather than
per frame.

### Mesh Shader

Renders a triangle with a task + mesh shader pipeline, showcasing task
payloads, per-primitive data, primitive culling output and a fragment stage.
Requires Vulkan with mesh shader support. Native Vulkan-only example.

### Ray Traced Triangle

Renders three instances of a triangle with hardware ray tracing. A compute
shader traces one ray per pixel through a BLAS/TLAS using ray queries into a
storage texture, then a render pass blits it to the swapchain. Requires Vulkan
with ray query support. Native Vulkan-only example.

### MicroUI

Renders a MicroUI user interface using the utils/microui renderer.

### ImGui Example

This example demonstrates how to use Dear ImGui to create graphical user interfaces.

### Threaded Upload

Worker threads create buffers and textures and upload through the queue while the
main thread renders. It doubles as a live stress test for the backend's thread
safety: validation errors are counted and trap at shutdown. Native only (uses
`core:thread`).

### glTF Cube

Loads the first mesh primitive from a small glTF 2.0 asset through the
framework's pure-Odin glTF helper and renders its POSITION/NORMAL attributes
and indices. Materials and scene-node transforms are intentionally kept out
of this first loader example.

### OBJ Model

Loads a Wavefront OBJ model through the `tobj` utility package and renders it
with per-vertex normals and colors. The camera is a framework orbit camera: drag
to orbit, wheel to zoom.

### glTF Viewer

Instanced glTF renderer: scene graph, per-mesh instancing, animation,
preset cameras + orbit camera.

TODO:

- IBL
