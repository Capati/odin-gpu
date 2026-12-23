# Odin GPU

<p align="left">
  <a href="https://opensource.org/licenses/MIT">
    <img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT" height="25">
  </a>
  <a href="https://odin-lang.org/">
    <img src="https://img.shields.io/badge/Language-Odin-blue" alt="Language: Odin" height="25">
  </a>
  <a href="#status">
    <img src="https://img.shields.io/badge/Status-WIP-orange" alt="Status: WIP" height="25">
  </a>
</p>

A modern graphics API wrapper for [Odin Language][], inspired by the [WebGPU][]
specification. This library provides abstractions over Vulkan, DirectX 11/12,
Metal, OpenGL, and WebGPU backends.

## Status

> [!WARNING]
> **This project is extremely work-in-progress.**. Until the API is stabilized, break
> changes can happen without notice.

## Overview

The goal is to follow the WebGPU spec in a one-to-one manner not only in the
native backend but in WebGPU itself as well. In case of any deviations due to
constraints of native backends, the implementation of WebGPU should work the
same way; deviations should exist under the hood of native backends and never
affect the spec implementation.

Currently I'm working on [renderlink][] as a "proof of concept" for this
library. You can also check [all examples](./examples).

## Thread safety

All public `gpu` procedures may be called from any thread. Handles must not be
used after `*_release`, and a mutable object must not be used concurrently: do
not map/unmap one buffer from two threads, record into one encoder from two
threads, or submit one command buffer twice.

`device_destroy` and `device_release` are the exception: no other thread may be
using the device.

## Backends

Current development focus is the Vulkan backend and WebGPU/WASM support. The
other backends are parked until the Vulkan implementation stabilizes.

| Feature | Status | Notes |
| --------- | -------- | ------- |
| **Core API** | | |
| Core API Layout | In Progress | Basic types exist, API not yet stable |
| **Backends** | | |
| Vulkan | In Progress | Should be the main backend |
| DirectX 12 | Not Started | Windows support |
| DirectX 11 | Parked | Fallback Windows support |
| Metal | Not Started | Might rely on MoltenVK first |
| OpenGL | Parked | Fallback backend on Linux and Windows |
| WebGPU | In Progress | WASM support |
| WebGL | Not Started | Fallback WASM support, limited features |
| **Advanced** | | |
| Bindless | TODO | |
| Ray Tracing | TODO | |
| Mesh Shaders | TODO | |

## Installation

Tested in Odin version: `dev-2026-11`

Only the `gpu/` folder is required to use the library. Copy this folder next to
your project, then import it:

```odin
import "path/to/gpu"
```

Alternatively, register it as an Odin collection so all your projects can use a
stable import path:

```shell
odin build . -collection:libs=<path-to-this-repo>
```

```odin
import "libs:gpu"
```

### Project Structure

```text
├── gpu            # Core API
│   ├── lib        # Vendored library and bindings
│   └── stash      # D3D11/D3D12/Metal/OpenGL backends, returning later
├── examples       # Collection of examples to show usage
│   └── build      # Examples output folder + assets submodule
├── site           # Showcase website
│   ├── app        # Gallery homepage + per-example canvas pages
│   └── tools      # Manifest staging (prep) + web builds
├── utils          # Additional renderer and utility packages
│   ├── glfw       # Surface creation helpers for GLFW
│   ├── gltf       # glTF loader (+ tools/bench, tools/compare)
│   ├── imgui      # ImGui renderer
│   ├── sdl2/sdl3  # Surface creation helpers for SDL
│   ├── microui    # Micro UI renderer
│   └── tobj       # OBJ loader
├── tests          # Some harness tests
├── tools          # Perf/allocation harnesses and the backend checklist
├── wasm           # Browser shell (webgpu.js, index.html)
├── resources      # Vendored WebGPU headers
└── CHANGELOG.md   # Release notes
```

## Current Implementation

### Shader Model

WGSL is the primary shader language. Each example ships one readable `.wgsl`
file at the example root containing all of its entry points (`vs_main`,
`fs_main`, compute, ...). Vulkan compiles that WGSL to SPIR-V with the in-tree
compiler in `gpu/shader/`; Direct3D 11 compiles it at runtime through the
in-tree HLSL backend and `D3DCompile` (FXC SM 5.0); WebGPU consumes the same
WGSL directly; WebGL2 translates it to GLSL ES 3.00 with the in-tree backend.
No generated shader artifacts are checked in for the examples.

The in-tree WGSL compiler supports feature-gated extensions for packed 4x8
integer dot products, subgroups, atomic storage textures, cooperative matrices,
binding arrays, ray queries, mesh/task shaders, ray tracing pipelines, hit
objects/invocation reordering, `clip_distances`, `primitive_index`,
`draw_index`, and `per_vertex`, plus `debugPrintf` and dual-source blending,
and the F8 extensions (`fragment_depth`, `linear_indexing`, `subgroup_id`,
`subgroup_size_control`, `atomic_vec2u_min_max`,
`readonly_and_readwrite_storage_textures`, `texture_formats_tier1`,
`uniform_buffer_standard_layout`, `texture_and_sampler_let`,
`pointer_composite_access`, `swizzle_assignment`,
`unrestricted_pointer_parameters`, `unrestricted_aliasing`, `buffer_view` and
`subgroup_uniformity`), with SPIR-V generation (SPIR-V 1.4 and KHR/EXT
extensions for mesh and ray features) and WGSL round-trip output. HLSL and
GLSL ES reject unsupported stages, operations and resource types explicitly
because those targets do not support them. The frontend is regression-tested
against the baseline (6,405 cases) and extension (5,048 cases, 63 specs)
WebGPU CTS shader-validation corpora.

The HLSL emitter also carries D3D12-ready options: per-bind-group register
spaces, SM 5.1/6.x profile and FXC/DXC metadata, and a sidecar rich enough for
a future root-signature backend. The D3D12 runtime itself is not implemented
yet. Precompiled DXBC plus `.dxbc.bindings` sidecars remain supported for the
Direct3D 11 `Shader_Source_DXBC` path.

The native backends still accept other source/artifact formats where their
implementation needs them (SPIR-V, DXBC, GLSL, DXIL and MSL), but the
repository's examples, tests and internal helpers are WGSL-only. No offline
shader artifacts are checked in. For tools that need a precompiled artifact,
`wgslc` (`gpu/shader/cmd/wgslc`) compiles WGSL to SPIR-V, HLSL or GLSL ES
together with the matching binding sidecar; see
[`gpu/shader/README.md`](gpu/shader/README.md).

DXBC modules use `device_create_shader_module_dxbc()` (or the file-based
`device_create_shader_module_dxbc_from_file()`) with a precompiled `.dxbc`
artifact and its adjacent format-v2 `.dxbc.bindings` sidecar.

On Vulkan, the runtime consumes the in-tree compiler directly: WGSL modules
are compiled to SPIR-V with attached reflection metadata (entry point stages
including task/mesh/ray stages, workgroup/subgroup sizes, overrides, resource
bindings and acceleration-structure bindings). Pipeline creation uses that
reflection to validate explicit layouts, infer default layouts when
`Render_Pipeline_Descriptor.layout` / `Compute_Pipeline_Descriptor.layout` is
empty, validate bind groups and pipeline stages, and map override constants to
`VkSpecializationInfo`.

The F9 runtime features are implemented on Vulkan: storage texture reads/writes
and tier-1 formats, uniform buffer standard layout/views, subgroup size
control, `atomic<vec2u>` min/max, descriptor-indexing binding arrays, BLAS/TLAS
with ray queries, ray tracing pipelines with an internal shader binding table,
and task/mesh render pipelines with `render_pass_draw_mesh_tasks` (including
indirect). Adapter feature/limit queries expose the corresponding native
capabilities, and missing features or invalid usage report explicit validation
errors. Direct3D 11 and GLES reject the unsupported native features and commands
explicitly; WebGPU delegates WGSL language support to the browser and advances
the new native fields as unsupported. Live coverage lives in
`tests/vulkan/vk_f9_*.odin`.

### Bind Group Layout

On Vulkan, a WGSL shader module carries reflection metadata, so pipelines can
use a default inferred layout by leaving `layout` empty in the pipeline
descriptor. Retrieve the inferred group layouts with
`render_pipeline_get_bind_group_layout()` or
`compute_pipeline_get_bind_group_layout()` and use them to create bind groups;
an out-of-range index reports a validation error and returns `{}`. Explicit
`Pipeline_Layout` / `Bind_Group_Layout` objects remain supported and are
validated against shader reflection (binding types/access/format, visibility,
array counts, dynamic offsets and immediates). Raw SPIR-V modules have no
reflection metadata, so they require explicit layouts for reflection-based
validation. Direct3D 11 and WebGL2 continue to require explicit bind group
layouts.

```odin
// Vulkan default layout: create the pipeline without a Pipeline_Layout,
// then query the inferred bind group layout.
render_pipeline := gpu.device_create_render_pipeline(device, {
    label = "My Render Pipeline",
    vertex = {
        // vertex state configuration
    },
    // ... rest of pipeline descriptor (layout left empty)
})
defer gpu.render_pipeline_release(render_pipeline)

bind_group_layout := gpu.render_pipeline_get_bind_group_layout(render_pipeline, 0)
defer gpu.bind_group_layout_release(bind_group_layout)

uniform_bind_group := gpu.device_create_bind_group(device, {
    layout  = bind_group_layout,
    entries = {
        // actual resource bindings
    },
})
defer gpu.bind_group_release(uniform_bind_group)
```

An explicit layout follows the same steps as before:

```odin
// 1. Create the bind group layout first
bind_group_layout := gpu.device_create_bind_group_layout(
    device,
    {
        label = "My Bind Group Layout",
        entries = {
            {
                binding = 0,
                visibility = {.Vertex},
                type = gpu.Buffer_Binding_Layout {
                    type = .Uniform,
                    has_dynamic_offset = false,
                    min_binding_size = size_of(la.Matrix4f32),
                },
            },
        },
    },
)
defer gpu.bind_group_layout_release(bind_group_layout)

// 2. Use it to create the pipeline layout
pipeline_layout := gpu.device_create_pipeline_layout(
    device,
    {
        label = "My Pipeline Layout",
        bind_group_layouts = {bind_group_layout},
    },
)
defer gpu.pipeline_layout_release(layout)

// 3. Create the render pipeline with the explicit layout
render_pipeline := gpu.device_create_render_pipeline(
    device,
    {
        label = "My Render Pipeline",
        layout = pipeline_layout,
        vertex = {
            // vertex state configuration
        },
        // ... rest of pipeline descriptor
    },
)

// 4. Later, create bind groups using the same layout
uniform_bind_group := gpu.device_create_bind_group(
    device,
    {
        layout = bind_group_layout,  // Same layout used for pipeline
        entries = {
            // actual resource bindings
        },
    },
)
```

## Examples

Explore [all examples](./examples) to see the implementation in action.

## Contributing

Contributions and feedback are always welcome!

[Odin Language]: https://odin-lang.org/
[WebGPU]: https://www.w3.org/TR/webgpu/
[renderlink]: https://github.com/Capati/renderlink/
