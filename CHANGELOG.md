# Changelog

## [31/12/2026]

### Added

- `examples/distance_field_fonts/`: distance-field font rendering example
  (ported from SaschaWillems/Vulkan's `distancefieldfonts`): parses an
  AngelCode `font.fnt` bitmap font description, generates quad/triangle glyph
  geometry for the text `WebGPU` (replacing the reference's `Vulkan`), and
  renders the shared geometry through both a signed-distance-field pipeline
  (using `fwidth`/`smoothstep` and an optional red outline) and a single-mip
  traditional bitmap pipeline in split-screen viewports. Includes premultiplied
  alpha blending, two font KTX atlases (10-mip SDF and 1-mip bitmap), an orbit
  camera and ImGui Outline/Splitscreen toggles; runs on Vulkan, D3D11, desktop
  OpenGL, browser WebGPU and WebGL2.
- `examples/indirect_draw/`: indirect rendering example (ported from
  SaschaWillems/Vulkan's `indirectdraw`): draws 12 plant meshes with 2048
  instances each (24576 objects) from one combined glTF vertex/index buffer,
  a per-instance vertex buffer (position, Y rotation, scale and texture-array
  layer) and indexed indirect draw commands uploaded to a `{.Indirect,
  .Copy_Dst}` buffer. Plant instances use deterministic xorshift32 placement,
  sample a 12-layer 512x512 KTX texture array with alpha cutouts, and are
  combined with a baked circular ground plane and gradient sky sphere under a
  first-person camera and Statistics overlay. Requests optional
  `.Indirect_First_Instance` support and falls back to equivalent direct
  indexed draws when unavailable; runs on Vulkan, D3D11, desktop OpenGL 4.3+
  and browser WebGPU (WebGL2 lacks indirect draws).
- `examples/compute_cloth/`: compute shader cloth simulation example (ported
  from SaschaWillems/Vulkan's `computecloth`): simulates a 60x60 particle grid
  held together by horizontal, vertical and diagonal springs with 64 ping-pong
  compute substeps per frame (`cs_simulate` and `cs_normals` share one WGSL
  helper, with the last substep recalculating vertex normals), sphere collision
  and deterministic xorshift32 wind. The final cloth storage buffer is bound
  directly as a vertex buffer; the reference triangle strips with primitive
  restart are expanded into an equivalent triangle-list index buffer. Renders
  the cloth with the 1024x1024 WebGPU-logo KTX texture, a baked glTF collision
  sphere, depth testing and ImGui wind/pause controls; runs on Vulkan, D3D11,
  desktop OpenGL 4.3+ and browser WebGPU (WebGL2 lacks compute and storage
  resources).

### Fixed

- Framework camera: middle-mouse panning now moves the eye in the drag
  direction (right drag pans right, down drag pans down), matching the
  reference first-person pan instead of moving opposite to the pointer.
  Two-finger touch panning keeps its direct-manipulation direction.
- D3D11: compute bind-group replay now clears the previous compute SRV/UAV
  bindings when installing a new set, preventing a resource from being bound as
  both shader input and UAV at once during ping-pong bind-group swaps such as
  compute cloth's storage buffer swaps.

### Removed

- Removed `.bindings` shader metadata sidecars from `wgslc`, the GLSL/HLSL
  backends and runtime. `wgslc --glsl`/`--hlsl` now require `--package`, and
  precompiled shaders load from `.odsp` packages instead of raw GLSL, DXBC and
  HLSL sources; the `Shader_Source_GLSL`, `Shader_Source_DXBC` and
  `Shader_Source_HLSL` variants and the DXBC file loader were removed. WGSL and
  SPIR-V sources still work; WebGL2 must use WGSL because it has no package
  path.

## [30/12/2026]

### Added

- `examples/compute_nbody/`: compute shader N-body system example (ported from
  SaschaWillems/Vulkan's `computenbody`): simulates 6 attractors of 4096
  particles each with two compute passes sharing one read/write storage buffer
  and compute uniform block. `cs_calculate` caches particle positions in a
  1024-entry `vec4<f32>` workgroup array (16 KiB) with `workgroupBarrier()`,
  accumulates gravitational acceleration and updates velocities and gradient
  coordinates; `cs_integrate` advances positions. The same storage buffer is
  bound directly as a per-instance vertex buffer (no copy) and drawn as six
  vertex billboards with additive blending, a particle sprite KTX, a promoted
  256x1 gradient ramp KTX and the reference point-size projection formula.
  Uses deterministic xorshift/Box-Muller particle initialization and an ImGui
  Pause (P) toggle; runs on Vulkan, D3D11, desktop OpenGL 4.3+ and browser
  WebGPU (WebGL2 lacks compute and storage resources).
- GLSL backend: desktop compute shaders now support `var<workgroup>` shared
  memory, emitted as GLSL `shared` variables, with `workgroupBarrier()`
  emitting `memoryBarrierShared(); barrier();` (matching Naga's GLSL backend).
  Compute entry points zero-initialize used workgroup variables through
  flattened, workgroup-distributed loops followed by a barrier, mirroring
  Tint's `ZeroInitWorkgroupMemory` transform. WebGL2 / GLSL ES 3.00 still rejects
  compute shaders and workgroup memory. Covered by a GLSL backend test.
- `examples/compute_image_processing/`: compute shader image processing example
  (ported from SaschaWillems/Vulkan's `computeshader`): applies Emboss, Edge
  detect and Sharpen 3x3 convolution filters to a 1024x1024 RGBA8 WebGPU logo
  KTX image with
  three compute pipelines (16x16 workgroups), writes the result to a write-only
  `RGBA8_Unorm` storage texture with `textureStore`, and samples that texture
  after the compute pass in the same command encoder. The render pass displays
  the original image on the left and the filtered result on the right using two
  viewports that share one quad pipeline, uniform buffer, and vertex/index
  buffers while switching between input and result bind groups. Includes the
  ImGui Shader combo and the full 11-level source mip chain; runs on Vulkan,
  D3D11, desktop OpenGL 4.3+ and browser WebGPU (WebGL2 lacks compute and
  storage resources).

### Fixed

- HLSL backend: workgroup array zero-initialization now emits typed lvalue
  loops (flattened across nested dimensions, thread-distributed across the
  workgroup, with `[loop]` attributes) matching Naga's HLSL
  `write_compute_workgroup_init` / Tint's `ZeroInitWorkgroupMemory` strategy,
  instead of assigning an aggregate zero-constructor temporary. This prevents
  FXC from allocating an array-sized temp/indexable register per thread on
  large workgroup arrays, fixing large workgroup dispatches stalling on D3D11
  and reducing shader compile time and register pressure.

## [29/12/2026]

### Added

- Framework `Application_Descriptor.optional_features`: enables optional device
  features only when the selected adapter advertises them, letting examples
  choose native shader paths or portable fallbacks via `gpu.device_has_feature`.
  `examples/offscreen/` now uses optional `Clip_Distances` to load the native
  `offscreen_clip.wgsl` (`enable clip_distances;`,
  `@builtin(clip_distances)`) when granted and `offscreen.wgsl` otherwise;
  `examples/timestamp_query/` and `examples/texture_binding_arrays/` use the
  same optional-feature mechanism.
- `examples/immediates/`: `Immediates` is now requested through
  `optional_features`; when a WebGPU browser lacks `immediate_address_space` /
  `setImmediates`, the example uses `immediates_fallback.wgsl` with a 16-slot,
  256-byte-stride dynamic-offset uniform buffer at group 1 instead of failing
  device creation. Vulkan, D3D11, OpenGL, WebGL2 and Chrome's WebGPU keep using
  `var<immediate>`.
- Added `gpu.device_get_texture_format_features` and
  `gpu.device_format_supports` public helpers wrapping the format query used by
  texture/render-pass validation, so examples can check adapter-specific format
  capabilities such as WebGL2 renderable float formats. OpenGL/GLES/WebGL2
  devices always report real adapter capabilities as downlevel backends; other
  backends opt in via `Texture_Adapter_Specific_Format_Features`. Covered by a
  new D3D11 capability test and GL format capability unit test.
  `examples/hdr_bloom/` requests `Texture_Adapter_Specific_Format_Features`
  optionally and selects `RGBA8_Unorm` for its scene, bright and filter targets
  (and matching pipeline targets) when `RGBA16_Float` render targets are
  unavailable, keeping the same shader (which already outputs exposed LDR
  colour) and showing a note in the ImGui overlay.
  `examples/deferred/` now checks its `RGBA16_Float` G-buffer formats through
  the same helper and, when unavailable on WebGL2, skips G-buffer/model
  allocation and displays an unsupported notice instead of failing validation.
  Float render targets are not emulated in the backend.
- HLSL backend: added `@builtin(clip_distances)` vertex output support, split
  into `SV_ClipDistance0`/`SV_ClipDistance1` fields like Tint; D3D11 advertises
  `Feature_Name.Clip_Distances` again and offscreen takes the native clip path
  on D3D11. Added HLSL FXC tests for array sizes 1..8 and a D3D11 runtime test
  verifying actual clipping with five clip distances.
- `examples/parallax_mapping/`: parallax mapping example (ported from
  SaschaWillems/Vulkan's `parallaxmapping`): renders one `plane.gltf` scaled
  0.2 with a `1024x1024` rock color map and a combined normal + height map
  (height in alpha, single mip), switches between Color only, Normal mapping,
  Parallax mapping, Steep parallax mapping and Parallax occlusion mapping from
  the ImGui Mode combo, and lights the surface in tangent space with an
  orbiting light driven by the wrapped 0.125/s timer. Uses one bind group layout
  with vertex/fragment uniform buffers and two textures, explicit LOD 0 sampling
  before the UV border discard, a Pause (P) overlay toggle, and an orbit camera
  around the plane center with Y-up adaptation of the reference flipped-Y
  tangent basis. Improves on the reference's fixed 48-layer march with
  grazing-angle adaptive layer scaling (capped at 128 layers), early exit when
  the UV leaves the texture, and 4-step binary-search parallax occlusion
  refinement to remove close-up/grazing terracing while keeping low-end GPU
  cost bounded.
- `examples/deferred/`: deferred shading example (ported from
  SaschaWillems/Vulkan's `deferred`): renders armor (three instances) and a
  stone floor into a fixed 2048x2048 three-attachment G-buffer (`RGBA16_Float`
  position/normal, `RGBA8_Unorm` albedo with specular alpha) plus depth, then
  lights the scene in a fullscreen composition pass with six animated point
  lights. Uses separate scene and composition bind group layouts and a Display
  combo for the final composition or Position/Normals/Albedo/Specular debug
  targets; loads four `1024x1024` KTX material textures and includes a Pause
  (P) toggle for the light timer.
- `examples/particle_system/`: CPU based particle system example (ported from
  SaschaWillems/Vulkan's `particlesystem`): simulates 512 flame/smoke particles
  on the host, uploads the `Particle` struct as a 68-byte per-instance vertex
  buffer each frame, and draws billboard quads using the reference point-sprite
  size formula (WebGPU has no `gl_PointSize`). Blends with premultiplied alpha
  over a normal-mapped `fireplace.gltf` environment lit by an orbiting
  view-space light, loaded with KTX particle/floor textures through `ktx_app`.
  Adds a Pause (P) overlay toggle and a deterministic CPU PRNG seed; adapts the
  reference's flipped-Y world and mirrored camera/particle motion to Y-up.
- `examples/radial_blur/`: full screen radial blur effect example (ported from
  SaschaWillems/Vulkan's `radialblur`): renders `glowsphere.gltf` into a 512x512
  `RGBA8_Unorm` offscreen color/depth target using a glow-gradient color pass,
  then draws a Phong scene plus an additively blended 32-tap radial blur of the
  offscreen image (or a non-blended debug display). Loads the `256x1` KTX
  `particle_gradient_rgba` gradient ramp as a height-1 2D texture via the new
  `Ktx_Texture_Options.promote_1d_to_2d` option for WebGL2/GLES portability and
  exposes ImGui blur/display toggles and scale/strength/origin sliders.
- `examples/offscreen/`: offscreen rendering mirror example (ported from
  SaschaWillems/Vulkan's `offscreen`): renders `chinesedragon.gltf` into a
  separate 512x512 `RGBA8_Unorm` color/depth target with a mirrored model
  matrix, then samples that target in a second pass to draw a blurred 7x7
  reflection on the `plane.gltf` ground plane. Also provides an ImGui **Display
  render target** checkbox that shows the raw offscreen image with a fullscreen
  triangle; uses separate shaded/textured bind group layouts and Y-up
  camera/model adaptation.
- `examples/text_overlay/`: text overlay example (ported from
  SaschaWillems/Vulkan's `textoverlay`): renders a lit `torusknot.gltf` scene
  and a self-contained bitmap-font overlay in the same render pass. Builds the
  reference 256x170 R8 stb Consolas atlas from embedded glyph data, generates
  one quad per character, draws the title/frame-time/GPU/view-matrix/projected
  label text with an alpha-blended second pipeline (depth test/write disabled),
  and toggles the overlay with Space. Mirrors the reference Y-down camera to
  standard Y-up coordinates.
- `examples/gears/`: Vulkan gears example (ported from SaschaWillems/Vulkan's
  `gears`): generates three procedural animated gears into one shared vertex
  buffer and one shared index buffer, draws each gear with its own index range
  and `first_instance` so `@builtin(instance_index)` selects the model matrix
  from a uniform array, and shades per-vertex colors with ambient/diffuse/
  specular lighting. Mirrors the reference Y-down geometry/camera to standard
  Y-up coordinates while preserving the reference shader quirks.
- `examples/pbr_basic/`: physical based shading basics example (ported from
  SaschaWillems/Vulkan's `pbrbasic`): renders a 7x7 grid of the selected
  `sphere`/`teapot`/`torusknot`/`venus` glTF model with a Cook-Torrance
  specular BRDF (GGX D, Schlick-GGX G, Schlick Fresnel) and four animated point
  lights; grid positions and metallic/roughness/material color are supplied
  through per-instance vertex attributes in one instanced draw call, with ImGui
  Material and Object type combos. Baked models are centered and uniformly fit
  to their grid cell (sphere/torusknot/venus at extent 2.0, teapot at 3.0) to
  avoid the upstream grid's oversized overlapping teapots.
- `examples/screenshot/`: screenshot readback example (ported from
  SaschaWillems/Vulkan's `screenshot`): bakes and renders `chinesedragon.gltf`,
  copies the swapchain texture into a 256-byte-row-aligned `Map_Read` buffer
  when the ImGui button is clicked, converts the readback pixels to binary PPM,
  and saves `screenshot.ppm` natively or triggers a browser download through the
  new framework `save_file` helper (`gpu/wasm/utils.js` `js_save_file`).
- `examples/msaa_alpha_to_coverage/`: multisampling alpha-to-coverage example
  (ported from SaschaWillems/Vulkan's `multisamplingalphatocoverage`): renders a
  5x5 grid of the `oaktree.gltf` model into example-owned 4x MSAA colour/depth
  targets, resolves into the swapchain, and enables
  `Multisample_State.alpha_to_coverage_enabled` so foliage texture alpha maps to
  per-sample coverage without blending or draw-order sorting.

## [28/12/2026]

### Added

- `utils/libktx`: pure-Odin read-only KTX1/KTX2 container reader with header
  validation, DFD/KVD metadata, level/image layout accessors, zlib and
  pure-Odin zstd supercompression decoding, `ktx info` text/JSON builders,
  leak-tracked fixture tests and CTS `ktx info` golden comparisons (tracked via
  the KTX-Software-CTS submodule); added to `tests/tests.py` default targets.
- `examples/texture_mapping/`: texture mapping example (ported from
  SaschaWillems/Vulkan's `texture`): loads a 512x512 RGBA8 KTX with a full
  10-level mip chain through the opt-in `ktx_app` framework loader, renders it
  on a lit depth-tested quad, and exposes an ImGui LOD-bias slider that feeds
  `textureSampleBias`.
- `examples/texture_array/`: texture array example (ported from
  SaschaWillems/Vulkan's `texturearray`): loads a 7-layer 256x256 RGBA8 KTX
  texture array through the opt-in `ktx_app` framework loader, draws all layers
  with a single indexed instanced draw call, and selects each cube instance's
  array layer through a flat integer varying and
  `textureSample(texture, sampler, uv, layer)`.
- `examples/texture_binding_arrays/`: native Vulkan showcase of texture and
  sampler binding arrays (ported from wgpu's `texture_arrays` feature example):
  binds four 1x1 textures through `binding_array<texture_2d<f32>>` /
  `binding_array<sampler>` and switches between uniform indexing (dynamic-offset
  uniform buffer, two draws) and non-uniform indexing (flat per-vertex index,
  one draw) in ImGui.
- `examples/mipmap_generation/`: runtime mipmap generation example (ported from
  SaschaWillems/Vulkan's `texturemipmapgen`): loads a single-level 512x512 RGBA8
  KTX, builds its full 10-level mip chain on the GPU with the new shared
  `framework/utils` mipmap generator (`ktx_app` gained a `generate_mipmaps`
  option, `app.texture_init` now uses the cached wrapper, and the shared file
  loader moved to `framework/utils` so `ktx_app` no longer imports the parent
  application package), and renders a lit tunnel with no-mipmap, bilinear and
  anisotropic sampler modes plus an ImGui LOD-bias slider.
- `examples/cubemap_array/`: cube-map array example (ported from
  SaschaWillems/Vulkan's `texturecubemaparray`): loads a 256x256 RGBA8 KTX cube
  map array with three cubemaps and nine mip levels as a `.Cube_Array` view,
  renders the selected cubemap as a skybox and shades a reflective glTF object
  (sphere/teapot/torusknot/venus) with `texture_cube_array<f32>`, with ImGui
  controls for cube-map index, LOD bias, object type and skybox visibility.
- `examples/spherical_env_mapping/`: spherical environment mapping example
  (ported from SaschaWillems/Vulkan's `sphericalenvmapping`): loads a 6-layer
  256x256 RGBA8 matcap KTX texture array as a `.D2_Array` view, bakes
  `chinesedragon.gltf` node transforms and material base colors into vertex
  color, and shades the dragon with a view-space spherical matcap lookup
  sampled from `texture_2d_array<f32>`; ImGui "Material cap" slider switches
  layers, and the sphere-map V coordinate is flipped to keep the reference
  matcap lighting orientation in the Y-up port.
- `gpu`: `Texture_Descriptor.texture_binding_view_dimension` selects the
  resolved default binding view dimension and GL/WebGL2 storage target
  (`.D2`, `.D2_Array`, `.Cube` or `.Cube_Array`). `.Undefined` infers the
  WebGPU dimension/layer default (`.D2_Array` for layered 2D textures), Cube
  storage is explicit, cubes require square textures with 6 or a multiple of
  6 layers, and cube arrays require the `.Cube_Array_Textures` downlevel
  feature. The KTX/framework texture loaders pass their view dimension through
  it; CTS covers default/explicit validation and sampling square six-layer
  `.D2_Array`, `.Cube` and cube-array storage.

### Changed

- `examples/framework`: redesigned the shared camera around standard Y-up
  world-space semantics (`Camera.position` is the world-space eye, `rotation`
  is Y-up Euler degrees, `target` is the orbit pivot, `view = R *
  translate(-position)`, `view_pos` mirrors the eye with `w = 1`). Renamed
  `.Look_At` to `.Orbit`, removed `flip_y`/hidden Y negations, added
  `camera_set_orbit`, `camera_look_at` and forward/right/up basis accessors,
  and migrated all examples and camera tests while preserving their initial
  view matrices.
- Moved the backend performance checklist from `tools/PERFORMANCE.md` to
  `docs/PERFORMANCE.md`, alongside the formatting guidelines.

### Fixed

- `utils/gltf`: ignore an optional leading UTF-8 BOM in `.gltf`/`.glb` JSON
  payloads and keep `Document.json` as the BOM-free JSON text. Blender's glTF
  exporter emits a BOM, which previously made the `animated_cube_cam.gltf`
  framework load test fail with `Invalid_Json`.
- `examples/texture_mapping` and `examples/texture_3d` now compute the
  reference-compatible legacy `viewPos` locally (negated view-matrix
  translation) so their mixed view-space shading matches the reference
  screenshots with the standard camera; `vertex_attributes` uploads
  `camera.view_pos` directly. First-person movement now follows the
  view-consistent forward/right basis, inverted mouse axes apply to their
  matching screen axis, and gamepad rotation uses `rotation_speed`.
- The WebGPU shim now implements the `Immediates` feature (via the browser's
  WGSL `immediate_address_space` extension), pipeline-layout `immediateSize`,
  and `setImmediates` on render passes, compute passes and render bundles.
  The showcase also falls back to WebGL2 when a WebGPU variant fails to start
  in Auto mode and a WebGL2 build exists.
- `examples/immediates`: the WGSL shader now uses the standard
  `requires immediate_address_space;` directive so it compiles on WebGPU.
- GL/WebGL2 texture creation now chooses the storage target from the resolved
  `texture_binding_view_dimension` instead of treating every square six-layer
  2D texture as a cube map. Six-layer 2D arrays such as `spherical_env_mapping`'s
  matcap texture now bind as `texture_2d_array` on the GL backend instead of
  failing sampled-view validation, while explicit `.Cube`/`.Cube_Array` storage
  still selects cube targets.
- Windows WGL presentation now paces vsync with `DwmFlush` instead of
  `SwapBuffers`/`wglMakeCurrent`, avoiding the NVIDIA driver's busy-spin wait
  and stabilizing native GL frame pacing.

## [27/12/2026]

Unified OpenGL/GLES/WebGL2 backend: the former WebGL2-only gpu/gles_*.odin
backend now serves native desktop OpenGL 3.3+ (WGL/EGL) and GLES alongside
WebGL2, with a desktop-capable GLSL writer, v2 binding sidecars and full CTS
parity.

### Added

- `tests/cts/helpers.odin`: `CTS_USE_GL` config runs the CTS against the GL
  backend on native targets (all 437 tests pass on Windows/WGL, covering
  immediate data, multi-draw indirect/count, occlusion, 1D texture, multisampled,
  indirect, texture-view selector, depth/stencil copy, instance-index/
  first-instance, cube-array sampling and GL sidecar validation suites).
- `gpu/shader`: `Glsl_Target` now covers GLSL ES 3.00-3.20 and desktop GLSL
  3.30-4.50 core; desktop targets emit 1D and `sampler2DMS` texture code, plus
  desktop-target emitter tests.
- `gpu/shader`: GLSL writer emits a `first_instance` uniform so
  `@builtin(instance_index)` equals `uint(gl_InstanceID) + first_instance`;
  gates desktop features by target version with the matching `ARB_*` extension
  directives below core (`texture_cube_map_array`, `shading_language_packing`,
  `sample_shading`/`gpu_shader5`, `shader_texture_image_samples`,
  `texture_query_levels`); supports cube-array samplers on desktop and ES 3.10+;
  emits `textureQueryLevels` on desktop; and bumps the binding sidecar to v2
  with sampler dimension/sample/comparison, storage image dimension/format/
  access and storage buffer access metadata.
- Native GL backend: versioned WGL/EGL core contexts (up to 4.6), occlusion
  query sets, 1D textures, sampleable multisampled textures, indirect draws,
  multi-draw indirect and counted variants, base-vertex indexed draws, and
  limits derived from `GL_MAX_*` queries.
- GL backend: `Immediates` support (emulated with per-leaf GLSL uniform
  variables) across render passes, compute passes and render bundles, including
  partial updates and pipeline-layout immediate-size validation.
- GL backend: sampled texture views apply `TEXTURE_BASE_LEVEL` /
  `TEXTURE_MAX_LEVEL` and restore whole-texture mip state; non-zero layer
  selectors are rejected at draw/dispatch. Framebuffer completeness is checked
  for render passes, swapchains, resolves, copies and clear frames. Depth and
  combined depth/stencil texture-to-texture copies use `glBlitFramebuffer`, and
  GLES buffer readback falls back to `glMapBufferRange` when
  `glGetBufferSubData` is unavailable.
- WebGL2: `queue_copy_external_image_to_texture` uploads `ImageBitmap`,
  `HTMLImageElement`, `HTMLVideoElement`, `HTMLCanvasElement` and
  `OffscreenCanvas` sources with origin, Y-flip, premultiplied-alpha and
  array-layer handling through the JS bridge.
- GL/EGL: Xlib, XCB and Wayland window surfaces (Wayland EGL loaded lazily),
  process-lifetime shared display initialization, and thread-safe display
  lifecycle for concurrent contexts.
- Native downlevel features: `Unrestricted_Index_Buffer` and `Base_Vertex`.
- GL backend: cube-map-array textures, views and samplers gated on a new
  context capability and the `.Cube_Array_Textures` downlevel feature; the
  `first_instance` uniform is uploaded per direct draw (zero for indirect);
  pipeline creation validates the v2 sidecar against the layout's texture view
  dimension, sample type, multisampling, comparison sampler type, storage image
  dimension/format/access and read-only storage blocks.
- Render-pipeline validation: shared vertex/fragment inter-stage interface
  checks (location matching, types, interpolation, sampling and per-primitive
  mode, `max_inter_stage_shader_variables`) and blend-constant draw checks when
  a pipeline blends with the constant color without calling
  `render_pass_set_blend_constant`.
- CPU indirect-argument validation: `gpu/indirect_validate.odin` validates
  indirect draw and dispatch argument records (counts, ranges, alignment,
  `first_instance` feature, vertex/index ranges and dispatch workgroup limits)
  at record and replay time across Vulkan, D3D11 and GL, turning invalid
  commands into validation errors/no-ops instead of driver faults; Vulkan keeps
  a CPU shadow mirror of indirect buffers for the check.
- `gpu/limits.odin`, render-pipeline and render-bundle validation:
  `max_bind_groups_plus_vertex_buffers` is enforced with a 24 default in both
  downlevel tables, at pipeline creation (`layout group count + vertex
  buffers`) and at draw time (highest used bind-group slot plus highest used
  vertex-buffer slot, counting gaps) on every backend; Vulkan caches the slot
  mask state so the check stays O(1) per draw and does not regress render-bundle
  replay.
- `examples/immediates/`: sphere ring rendered with per-draw immediate data
  (`var<immediate>`), `Pipeline_Layout.immediate_size` and
  `render_pass_set_immediates`, plus an ImGui overlay. Native push constants on
  Vulkan (D3D12: root constants), emulated with a constant buffer on D3D11 and
  uniform variables on OpenGL; also available on WebGPU and WebGL2
  (`Immediates` feature).
- `examples/msaa/`: multisampling example (ported from SaschaWillems/Vulkan's
  `multisampling`): renders the Voyager glTF model into 4x colour/depth targets
  and resolves to the swapchain via `resolve_target`, with an ImGui toggle
  between 4x MSAA and single-sampled rendering.
- D3D11 backend: `Depth32_Float`/`Depth16_Unorm` texture views map to their
  shader-accessible SRV formats (`R32_FLOAT`/`R16_UNORM`) instead of the depth
  DSV formats, so sampling a depth texture created typeless works.
- GL backend: texture creation, uploads, copies and the offscreen swapchain
  bind on a scratch texture unit outside the 16 units shader bindings can
  address, so they no longer disturb a comparison sampler paired with a depth
  texture on unit 0 (fixes the sampler/texture mismatch debug warning). Bind
  groups and the active program are resolved lazily before each draw/dispatch
  with dirty-group tracking (full refresh on pipeline changes, program unbound
  while bindings change), so every draw owns the GL state it depends on.
- `examples/shadow_mapping/`: shadow mapping example (ported from
  SaschaWillems/Vulkan's `shadowmapping`): renders scene depth from the light's
  view into a depth-only `Depth32_Float` shadow map and samples it through a
  comparison sampler with optional 3x3 PCF, plus a shadow map debug view and two
  glTF scenes.
- `examples/hdr_bloom/`: HDR bloom example (ported from SaschaWillems/Vulkan's
  `hdr`): renders into two `RGBA16_Float` targets (scene and bright mask), runs a
  separable Gaussian bloom filter and blends it over the scene, with four glTF
  objects reflecting an HDR environment cubemap (`uffizi_cube.ktx`).
- `examples/specialization_constants/`: specialization constants example (ported
  from SaschaWillems/Vulkan's `specializationconstants`): one WGSL shader module
  specialized into Phong, toon and textured pipelines through
  `Pipeline_Compilation_Options.constants`, rendered side by side with an ImGui
  overlay that recreates the toon pipeline when its desaturation constant
  changes.
- `examples/vertex_attributes/`: vertex attribute example (ported from
  SaschaWillems/Vulkan's `vertexattributes`): renders the Sponza glTF scene
  through two pipelines built from one shader module, using either a single
  interleaved vertex buffer or four separate per-attribute buffers, with
  per-material color/normal maps and an ImGui radio to switch layouts.
- `gpu/shader`: `apply_pipeline_constants` / `pipeline_constant_scalar_value`
  substitute requested pipeline-overridable constant values into a lowered IR
  module for back ends without native specialization constants, matching wgpu
  and Dawn value conversion. Vulkan specialization-value encoding now shares the
  same conversion.
- D3D11 and GL backends: pipeline creation applies
  `Pipeline_Compilation_Options.constants` by recompiling the requested WGSL
  entry point with the override values baked in (cached per module on D3D11),
  so specialization constants work on native D3D11, OpenGL and WebGL2.

### Changed

- Moved the browser shell and JS runtimes from top-level `wasm/` into
  `gpu/wasm/`, and moved the WebGL bridge to `gpu/wasm/webgl.js` next to
  `odin.js`. `odin.js` no longer embeds `WebGLInterface`; it instantiates the
  bridge when `webgl.js` is loaded and provides throwing stubs otherwise, so
  WebGPU-only pages can omit `webgl.js`.
- `gpu/shader`: cleaned up GLES-era naming (`GLSL_ES_SIDECAR_HEADER` ->
  `GLSL_SIDECAR_HEADER`, `glsl-es-error`/`glsl-es-unsupported` ->
  `glsl-error`/`glsl-unsupported`, `test_glsl_es_*` -> `test_glsl_*`) and
  updated stale WebGL2/GLSL-ES-only wording for the unified GL target.
- `examples/framework`: web wheel events are normalized to wheel notches
  (`deltaMode` pixel/line/page handling) with GLFW's positive-up sign, matching
  native scroll units and direction; the default camera `wheel_speed` is now
  0.5 per notch so zoom feels the same natively and in the browser.
- `examples/framework/imgui`: `Input_Queue` queues scene input from the event
  callback and replays it to the camera after ImGui's `NewFrame` (mouse and
  keyboard gated on `wants_mouse` / `wants_keyboard` separately), so the first
  click-drag after leaving a focused ImGui window reaches the scene; used by
  `examples/msaa/`.
- Unified the former `gpu/gles_*.odin` WebGL2 backend into `gpu/gl_*.odin`:
  the same backend serves WebGL2/GLES on JS and desktop OpenGL 3.3+ / GLES 3.0+
  on native targets through `gpu/gl_wgl.odin` (WGL) and `gpu/gl_egl.odin`
  (EGL), reporting `Backend_Type.OpenGL` natively and `.OpenGLES` on the web.
- GL entry-point loading is reference-counted across instances, context guards
  are reentrant, and WGL/EGL context creation/teardown is thread-safe.
- `gpu/lib/gl`: desktop fallbacks for texture storage and `f32` depth range /
  clear; native capability probing is core-version aware (compression formats,
  timer queries, read-only depth/stencil).
- GL submit-time validation now covers render-bundle resources; creation
  mapping staging buffers are released.
- `gpu/surface.odin`: surface acquire/present tracks the acquired texture so
  presenting or discarding a stale/non-successful texture is rejected, clears
  acquired state on present/unconfigure and failed reconfigure, and routes
  discard to the backend discard hook when present.

### Fixed

- WebGL2 bridge: indexed draw-buffer state (`ColorMaski`, `Enablei`, `Disablei`,
  `BlendFunci`, `BlendEquationi`, `BlendEquationSeparatei`,
  `BlendFuncSeparatei`) falls back to `OES_draw_buffers_indexed`'s `*OES`
  methods when the unsuffixed WebGL2 context methods are absent.
- `utils/imgui/renderer`: binds the vertex buffer at each command's slice
  instead of using a non-zero `base_vertex`, so ImGui works on WebGL2/GLES 3.0
  when multiple draw lists exist (for example when a Combo popup opens).
- D3D11 backend: depth/stencil and multisampled texture-to-texture copies use
  whole-subresource `CopySubresourceRegion(..., nil)` calls, since D3D11
  requires whole-subresource copies for those resources and silently dropped
  the previous boxed copies.
- D3D11 backend: depth clears only use `ClearView` when the mapped DXGI DSV
  format is depth-only (`D16_UNORM`/`D32_FLOAT`); `Depth24Plus` maps to
  `D24_UNORM_S8_UINT` and now falls back to `ClearDepthStencilView` instead of
  emitting `DEVICE_CLEARVIEW_INVALIDVIEW` debug-layer errors.
- D3D11 surface: HWND swapchains report opaque-only alpha capabilities and no
  longer probe/reject premultiplied alpha via an invalid
  `CreateSwapChainForHwnd` call, removing the DXGI `CreateSwapChain` debug error
  and matching wgpu's DXGI HWND surface capabilities.
- Web runtime: `gpu/wasm/utils.js` file loading now follows the renderlink
  approach — async `fetch` wrapped in `WebAssembly.Suspending` (JSPI) when
  available, with bytes allocated inside wasm via `js_alloc` and returned as
  `{ptr, len}`; `examples/framework/file_loader_js.odin` copies into the
  caller's allocator and releases the wasm block with `gpu.js_free`. Browsers
  without JSPI keep a synchronous XHR fallback using the same allocation
  channel, so the old fixed `LOAD_FILE_BUFFER_SIZE` staging buffer / 8 MiB
  `File too large` limit is gone. `site/src/components/ExampleBoot.tsx` rewrites
  example-relative `assets/...` paths for fetch as well as XHR.
- `tests/tests.py`: focused non-CTS D3D11 test runs (`ODIN_TEST_NAMES` defined)
  are automatically built with `-debug` and run under `cdb.exe`, failing on any
  `D3D11`/`DXGI` `ERROR` or `WARNING` debug output; `--cdb` and `--cdb-timeout`
  expose the same check for any package while full suites and the CTS stay on
  the fast `odin test` path.

## [23/12/2026]

### Added

- `gpu/shader/`: in-tree WGSL compiler written in Odin, including the frontend,
  IR, validation, reflection and SPIR-V/HLSL/GLSL ES backends, plus the `wgslc`
  CLI for offline compilation with binding metadata sidecars.
- `gpu/d3d11_*.odin`: DirectX 11 backend with runtime WGSL to HLSL lowering via
  `D3DCompile`, precompiled DXBC loading, compute, queries, render bundles,
  external textures and downlevel feature gating.
- `gpu/gles_*.odin`: GLES/WebGL2 backend with in-tree WGSL to GLSL ES lowering,
  explicit extension/capability probes, multiview, MSAA and downlevel limits.
- Vulkan acceleration structures and advanced features: BLAS/TLAS builds,
  copy/clone/compaction and size queries, ray queries, ray tracing pipelines
  with an internal shader binding table, task/mesh render pipelines,
  descriptor-indexing binding arrays, multiview, subgroup controls,
  cooperative matrices and external textures.
- `tests/testdata` submodule for the WGSL compiler regression corpus, and
  `tests/vulkan` coverage for acceleration structures, bindless resources, mesh
  and ray tracing pipelines, memory initialization, state and framebuffer cache.
- `tests/d3d11/` backend, capability, pipeline, parity, replay and WGSL/HLSL
  tests, plus `tests/d3d11_bench/`.
- `tests/alloc_tracker/` shared allocation instrumentation for benchmarks.
- `examples/mesh_shader/` and `examples/ray_traced_triangle/`, with READMEs and
  captured screenshots.
- `site/` landing page, documentation and getting-started pages, plus the
  `/examples/<name>/` showcase routes with category filters, search, browser
  capability checks and SEO metadata.

### Changed

- WGSL is now the primary shader language across examples, utils and tests; no
  precompiled shader artifacts are checked in. Vulkan compiles WGSL to SPIR-V,
  DirectX 11 lowers it to HLSL, WebGL2/GLES translates it to GLSL ES, and
  WebGPU consumes the same source directly.
- Shader modules expose DXBC through `Shader_Source_DXBC` and
  `device_create_shader_module_dxbc`/`device_create_shader_module_dxbc_from_file`;
  the old `Shader_Source_HLSL` API was removed.
- Vulkan pipeline creation consumes WGSL reflection metadata for validation,
  inferred bind group layouts and specialization overrides.
- `gpu/webgpu.odin`, `gpu/webgpu_abi.odin`, `wasm/odin.js` and
  `wasm/webgpu.js` were updated for the expanded limits, WGSL features, shader
  source layout, GLES/WebGL2 runtime and new validation stubs.
- Updated EGL, GL/WebGL and VMA bindings; updated ImGui bindings and platform
  backend wrappers; migrated the ImGui and Microui renderers to WGSL.
- `examples/framework` was cleaned up for backend selection, adapter limits and
  surface frame waiting.
- Build, test, benchmark and site tooling moved to Python (`examples/build.py`,
  `tests/tests.py`, `tests/harness/harness.py`, benchmark/capture scripts,
  `site/tools/build_web_all.py`), and the GitHub Pages workflow was updated.
- The showcase migrated from Next.js to an Astro static build with React
  islands, a Shiki-backed code block component and Astro's built-in sitemap
  integration.
- Expanded CTS coverage for execute bundles, limits, pipeline/layout validation,
  render passes, attachment compatibility, bind groups, resource usages and
  error scopes.

### Removed

- obsolete `gpu/stash/` prototypes.
- old batch/shell build scripts and `tests/tests.bat`, replaced by the Python
  tooling.
- precompiled shader artifacts from examples and utils.

## [18/11/2026]

### Added

- `tests/cts/`: Conformance suite covering the public API rules.
- `tests/bench/`: Headless benchmark suite, reporting draw and submit costs, plus
  the timing and allocation harnesses.
- `docs/PERFORMANCE.md`: Backend performance checklist.
- `tests/harness/`: Paced harness for running the examples and checking they keep advancing frames.

### Changed

- `gpu/tracker.odin`: render passes now record what they do to their attachments, so a discarded
  store no longer reads as defined, and a texture rendered to and then sampled is no longer cleared
  again before use.
- `gpu/tracker.odin`: a copy that fills only part of a subresource clears the rest instead of
  recording it as defined.
- `README.md`: documents the thread-safety contract for the public API.

#### Vulkan

- Fixed an out-of-bounds read in the tracker's metadata lookups.
- Image usage is derived through the tracker, so a texture no longer gains attachment usage unless
  it was created with it.

#### Examples

- Removed the scripted measurement mode from `render_bundles`; the headless benchmark suite is the
  measurement path now.

#### Fixes

- Fixed the README project structure and the archived backend path, which named `gpu/parked/`
  instead of `gpu/stash/`.

## [10/12/2026]

### Added

- `gpu/` package: Core API moved out of the repository root.
- `gpu/tracker.odin`: Resource state tracking and barrier computation.
- `gpu/allocator/`: GPU memory allocation layer.
- `utils/gltf/` package based on cgltf.
- `utils/imgui/` package with a custom renderer.
- `utils/glfw/`, `utils/sdl2/`, and `utils/sdl3/` packages for surface creation helpers.
- Many more examples.
- `tests/`: Harness tests to validate specific behaviors and requirements.
- Many other tests added from:
  - gpu
  - gpu/allocator
  - gpu/small_vec
  - utils/gltf
  - utils/tobj

### Changed

- **Sync-by-default on native platforms:** Alongside the spec-style asynchronous API based on
  `request` procedures and callbacks/`Future` (e.g. `instance_request_adapter` and device
  mapping/pop error scopes), the API now exposes synchronous `create` procedures (e.g.
  `instance_create_adapter`), allowing callers to avoid callbacks.

#### Examples

- Moved example-related files into `examples/`.
- Moved assets into a submodule to keep the main repository smaller.
- Updated Sublime Text and VS Code configuration files to run the new examples.

#### Vulkan

- Rewrote the backend with initial thread-safety support.
- Split the monolithic implementation into per-area `vk_*` modules sharing a common `tracker.odin`.
- Drop the 1.3 minium version.
- Refactor deferred deletions.
- Archived the previous implementation at `gpu/stash/vulkan_bk.odin` for reference.
- Made the backend thread-safe: tracker, staging-ring, label, error-scope and query-set locks;
  submission-ordered device-state merges; per-slot command pools for parallel encoders; and
  generation-checked command-buffer handles so a late release cannot cancel a reused slot.
- Queued writes hold their destination until the flush records it, so releasing a buffer or texture
  right after `queue_write_*` is safe.
- Collapsed deferred-write bookkeeping into two recycled flush batches: one tagged temporary list,
  dense per-tracker-index destination arrays with presence bitsets, and one spare batch instead of
  per-array spare twins. The mechanism is Vulkan-only (`vk_deferred_writes.odin` is `!js`), so the
  shared queue impl and the WebGPU build no longer see staging-ring types and no js stub is needed.
- Added `tests/vulkan/vk_thread_safety_tests.odin`.
- `vk_submit_context_drain_refs`: removed `VK_RECLAIM_BATCH_CAP`. The bound assumed a command
  buffer touches only a handful of distinct resources, but nothing in WebGPU caps binds per pass —
  a scene binding one group per draw drains thousands of refs from one finished buffer, which the
  `render_bundles` example does at 5000 asteroids. The per-pass resource usage is unbounded and reclaimed on command-buffer destruction.
- Added the `render_bundles`, `occlusion_query`, `timestamp_query`, `game_of_life`,
  `compute_shader`, and `threaded_upload` examples.
- `render_pass_execute_bundles` no longer re-validates what the bundle already validated at
  record time. A bundle now tallies its resource usage while it is encoded
  (`Render_Bundle_Scope`, which existed unused), and executing it merges that tally into the
  pass scope once before replaying the commands, skipping the per-binding offset checks and the
  usage merge — the same split between recording and bundle execution.
  Draw-time validation against the pipeline (bind-group completeness, vertex slots, vertex and
  index ranges) is deliberately still performed, because the encoder never made those checks.
  Executing a bundle used to record ~2x slower than issuing the commands directly; it is now
  ~1.2-1.4x faster (1000: 430µs vs 606µs, 5000: 1992µs vs 2564µs, release, RTX 3060).
- `wasm/webgpu.js`: `webgpuRenderBundleEncoderSetVertexBuffer` and
  `webgpuRenderBundleEncoderSetIndexBuffer` passed `size` through `unwrapBigInt`, which rejects
  the `WHOLE_SIZE` sentinel (u64 -1) with "Value is outside the 'unsigned long long' value
  range". The render-pass equivalents already used `toOptionalSize64`; both bundle paths now do
  too. Previously any render bundle that bound a buffer with `WHOLE_SIZE` could not execute on
  the web.

#### WebGPU (WASM)

- **JSPI:** Browser-side asynchronous calls still use JavaScript promise callbacks. Blocking on
  these calls from WASM via JSPI.
- Updated `webgpu.js` to respect the current memory layout instead of assuming a C-like layout.
- Moved server-related files from `build/` to `wasm/`.

#### D3D11, D3D12, Metal, and OpenGL

- Moved these backends to `gpu/parked/` until the Vulkan backend is stable enough to support
  further backend development.
