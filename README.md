# Odin GPU

<p align="left">
  <a href="https://opensource.org/licenses/MIT">
    <img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT" height="25">
  </a>
  <a href="https://odin-lang.org/">
    <img src="https://img.shields.io/badge/Language-Odin-blue" alt="Language: Odin" height="25">
  </a>
  <a href="https://capati.github.io/odin-gpu/docs/">
    <img src="https://img.shields.io/badge/Status-WIP-orange.svg" alt="Status: WIP" height="25">
  </a>
</p>

A modern graphics API for [Odin][], inspired by the [WebGPU][] specification.
One API over Vulkan, DirectX 11, WebGPU and OpenGL/WebGL2, with a built-in WGSL
compiler.

[Website](https://capati.github.io/odin-gpu/) &middot;
[Documentation](https://capati.github.io/odin-gpu/docs/) &middot;
[Getting started](https://capati.github.io/odin-gpu/getting-started/) &middot;
[Examples](https://capati.github.io/odin-gpu/examples/)

> [!WARNING]
> **This project is a work in progress.** The API is still stabilizing and can
> change without notice.

## Supported Platforms

The package currently builds for Windows, Linux, macOS and JS/WASM targets.
Backend status by platform:

| API | Windows | Linux | macOS | Web (WASM) |
| --- | --- | --- | --- | --- |
| Vulkan | In Progress | In Progress | In Progress (MoltenVK) | |
| DirectX 11 | In Progress (fallback) | | | |
| WebGPU | | | | In Progress |
| OpenGL / WebGL2 | In Progress | In Progress (EGL) | Planned (EGL/ANGLE) | In Progress (subset) |
| DirectX 12 | Planned | | | |
| Metal | | | Planned | |

`In Progress` means the backend exists but spec coverage and validation are
still being worked on. macOS OpenGL is planned through EGL/ANGLE; the current
build includes the EGL backend on Linux only because `gpu/lib/egl` links
`system:EGL` directly. See the
[documentation](https://capati.github.io/odin-gpu/docs/#backends) for details.

## Getting started

Tested with Odin version `dev-2026-12a`.

Only the `gpu/` folder is required to use the library. Copy it next to your
project, then import it:

```odin
import "path/to/gpu"
```

Alternatively, register the repository as an Odin collection for a stable
import path across projects:

```shell
odin build . -collection:libs=<path-to-this-repo>
```

```odin
import "libs:gpu"
```

## Examples

Explore [all examples](./examples) or try the
[live WebGPU/WebGL2 demos](https://capati.github.io/odin-gpu/examples/) in the browser.
The smallest complete program is
[`examples/minimal`](./examples/minimal).

## Repository Structure

```text
├── gpu            # Core API
│   ├── allocator  # Backend memory allocators (Vulkan, D3D12, Metal)
│   ├── lib        # Vendored library and bindings
│   ├── shader     # WGSL shader compiler (see gpu/shader/README.md)
│   ├── small_vec  # Small-vector container
│   └── wasm       # Browser shell (index.html, webgl.js, webgpu.js, odin.js, utils.js)
├── examples       # Collection of examples to show usage
│   └── build      # Examples output folder + assets submodule
├── site           # Landing page + showcase website (Astro)
│   ├── src        # Astro pages (landing, gallery, demos) + React islands
│   └── tools      # Manifest staging (prep) + web builds
├── utils          # Additional renderer and utility packages
│   ├── glfw       # Surface creation helpers for GLFW
│   ├── gltf       # glTF loader (+ tools/bench, tools/compare)
│   ├── imgui      # ImGui renderer
│   ├── libktx     # Read-only KTX1/KTX2 container reader
│   ├── sdl2/sdl3  # Surface creation helpers for SDL
│   ├── microui    # Micro UI renderer
│   └── tobj       # OBJ loader
├── tests          # Test suites (unit, Vulkan, D3D11, CTS, benchmarks)
│   └── testdata   # Shader test corpora submodule
├── docs           # Formatting guidelines and backend performance checklist
├── tools          # Checks, doc coverage and VMA verification
├── resources      # Vendored WebGPU headers
└── CHANGELOG.md   # Release notes
```

## Contributing

Contributions and feedback are always welcome! See the
[documentation](https://capati.github.io/odin-gpu/docs/) and
[examples](./examples) to get started.

## Acknowledgements

odin-gpu builds on the work of these specifications and open-source projects:

- [Odin](https://odin-lang.org/) ([GitHub](https://github.com/odin-lang/Odin)) —
  language and vendor bindings
- [WebGPU](https://www.w3.org/TR/webgpu/) and
  [WGSL](https://www.w3.org/TR/WGSL/) — API and shader language specifications
- [wgpu / Naga](https://github.com/gfx-rs/wgpu) — WebGPU ecosystem reference and
  WGSL test corpus
- [Dawn / Tint](https://dawn.googlesource.com/dawn) — WGSL/HLSL reference
  implementation
- [WebGPU CTS](https://github.com/gpuweb/cts) — conformance and shader
  validation test cases
- [wgpu-native](https://github.com/gfx-rs/wgpu-native) and
  [webgpu-headers](https://github.com/webgpu-native/webgpu-headers) — native
  WebGPU headers and runtime reference
- [Vulkan](https://www.khronos.org/vulkan/),
  [OpenGL / OpenGL ES](https://www.khronos.org/opengl/),
  [EGL](https://www.khronos.org/egl/) and
  [ANGLE](https://chromium.googlesource.com/angle/angle) — graphics API and
  bindings reference
- [Sascha Willems' Vulkan examples](https://github.com/SaschaWillems/Vulkan) —
  reference examples ported to odin-gpu
- [Vulkan Memory Allocator](https://github.com/GPUOpen-LibrariesAndSDKs/VulkanMemoryAllocator)
  and [D3D12 Memory Allocator](https://github.com/GPUOpen-LibrariesAndSDKs/D3D12MemoryAllocator)
- [Dear ImGui](https://github.com/ocornut/imgui),
  [Dear Bindings](https://github.com/dearimgui/dear_bindings) and
  [microui](https://github.com/rxi/microui) — UI libraries and bindings
- [GLFW](https://www.glfw.org/) ([GitHub](https://github.com/glfw/glfw)) and
  [SDL](https://www.libsdl.org/) ([GitHub](https://github.com/libsdl-org/SDL)) —
  windowing and surface helpers
- [cgltf](https://github.com/jkuhlmann/cgltf),
  [tinyobjloader](https://github.com/tinyobjloader/tinyobjloader) and
  [tobj](https://github.com/Twinklebear/tobj) — asset loaders
- [KTX-Software](https://github.com/KhronosGroup/KTX-Software) — KTX container
  behaviour, format tables and fixtures for the read-only `utils/libktx` port
- [zstd](https://github.com/facebook/zstd) — reference decompression algorithms
  for the pure-Odin zstd decoder
- [Astro](https://astro.build/) and [Shiki](https://shiki.style/) — showcase
  site and syntax highlighting;

## License

MIT — see [LICENSE](./LICENSE).

[Odin]: https://odin-lang.org/
[WebGPU]: https://www.w3.org/TR/webgpu/
