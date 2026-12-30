# odin-gpu shader compiler

A WGSL shader compiler for odin-gpu, written in Odin. It turns WGSL source into
the shader code each graphics backend needs, with validation, clear error
messages and reflection data (what a shader expects to be bound).

## What it does

- Parses and validates WGSL, including a broad set of extensions
- Extracts reflection data for bindings and entry points
- Generates output for each target:

| Output | Used by |
|---|---|
| SPIR-V | Vulkan |
| HLSL | D3D11 (ready for D3D12) |
| GLSL ES 3.00-3.20 / desktop GLSL 3.30-4.50 | OpenGL, OpenGL ES, WebGL2 |
| WGSL | Round-trip from the compiler's internal representation |

In the browser, WebGPU receives the WGSL directly. On native builds,
`gpu/wgsl_compile.odin` wraps parse, lower, validate and generate for the
example loaders (`gpu.compile_wgsl_to_spirv` and
`gpu.wgsl_compile_to_hlsl_entries`); the Vulkan shader module path compiles WGSL
in-process to SPIR-V with reflection, the D3D11 path compiles the emitted HLSL
with `D3DCompile`, and the unified GL/WebGL2 backend emits GLSL for the context
version with a v2 `.glsl.bindings` sidecar describing sampler and storage shape
alongside the binding table.

The shader package is standalone: it does not import the `gpu` package.

## Layout

```
gpu/shader/               package shader (files grouped by filename prefix)
  diag.odin, features.odin
  wgsl_*.odin             lexer, tokens, AST, parser
  ir_*.odin               typed IR
  lower_*.odin            AST -> IR lowering
  valid_*.odin            WGSL validation rules
  reflect.odin            reflection data extracted from the IR
  back_wgsl_*.odin        WGSL round-trip generator
  back_spirv_*.odin       SPIR-V generator
  back_glsl_*.odin        GLSL ES / desktop GLSL generator
  back_hlsl_*.odin        HLSL generator
  cmd/wgslc/              command line driver (separate `main` package)
```

## Command line

```sh
odin build gpu/shader/cmd/wgslc

wgslc --check shader.wgsl    # validate only (default)
wgslc --spirv shader.wgsl    # SPIR-V (.spv)
wgslc --glsl shader.wgsl     # GLSL ES + .glsl.bindings v2 sidecars
wgslc --hlsl shader.wgsl     # HLSL + .bindings metadata
wgslc --package --spirv shader.wgsl  # self-contained .odsp package
```

`--package` writes one `.odsp` package per input; `--spirv`, `--dxbc`, `--hlsl`
and `--glsl` select payloads (SPIR-V is the default), `--dxbc` runs FXC, and
`--no-wgsl` omits the default WGSL payload. The examples keep their `.wgsl`
sources and generated `.odsp` packages in `<example>/shaders/` and rebuild
them with `python examples/build_shaders.py`.

`--check` parses, lowers to IR and validates. `--o` sets the output path for a
single input, and `--entry` selects one entry point for `--glsl` and `--hlsl`.
`--glsl` also accepts `--glsl-target` (`es_3_0` default, `es_3_1`, `es_3_2`,
`gl_3_3` through `gl_4_5`); targets that support compute emit compute shaders.
`--hlsl` also accepts `--shader-model` (default `5_0`), `--compiler` (`fxc`,
`dxc_2018`, `dxc_2021`) and `--binding-spaces` for D3D12-style register spaces
per bind group.

## Running the tests

The corpus tests use the `tests/testdata` submodule:

```sh
git submodule update --init tests/testdata
```

```sh
odin test gpu/shader -vet
```

The SPIR-V tests use `spirv-val` when it is on `PATH`; the GLSL and HLSL
tests use `glslangValidator` and FXC/DXC respectively. `odin test tests/d3d11
-vet` covers the D3D11 runtime path that consumes the HLSL output, and
`tools/check.py` runs the release, debug and JS strict checks.

## What's left

The compiler front end, reflection, WGSL extensions, the four output backends
and the Vulkan runtime integration are implemented. The items below are still
open.

### Major missing pieces

#### D3D12 runtime

The shader side is prepared, but there is no runtime to use it.

Still to build:

- Device and queues
- Descriptor heaps
- Root signature creation
- Pipeline state objects

What the HLSL backend already gives you:

- One register space per bind group
- Shader Model 5.1 (FXC) and 6.x (DXC) output
- Immediates and special constants in their own register space (by default, the
  maximum bind group count plus 4)
- A metadata file describing bindings, from which the root signature can be built

#### Metal

There is no Metal support yet. The current code layout has no Metal shader
generator, so expect to need both that and the runtime backend.

### Gaps in features that already exist

- **Override-dependent `@subgroup_size`.** Fixed sizes and full subgroups work
  on Vulkan through `VK_EXT_subgroup_size_control` (fixed sizes on compute,
  full subgroups also on task/mesh), but a `@subgroup_size` expression that
  depends on an override is rejected at pipeline creation instead of being
  resolved against the adapter's limits.
- **64-bit floats with FXC.** Math functions on `f64` may silently run at
  `float` precision.

### Shader features missing from HLSL and GLSL

These work through SPIR-V (Vulkan). HLSL and GLSL report a clear error
instead. GLSL ES 3.00 on WebGL2 also rejects cube-array samplers, while desktop
GLSL and GLSL ES 3.10+ support them through the target's extension or core
version.

- Subgroup operations and built-ins, including `subgroup_id`
- Subgroup size control
- Ray queries, ray tracing pipelines and invocation reordering
- Mesh and task shaders
- Binding arrays
- Atomic textures and `atomic<vec2u>` min/max
- Cooperative matrices
- Buffer views

This is intentional for D3D11 and WebGL2 where the target can't express a
feature. Once D3D12 work starts, decide which of these to add to HLSL for
Shader Model 5.1 and 6.x. Binding arrays, subgroups, ray tracing and mesh
shaders are natural candidates.

## Before calling any item done

- The relevant compiler package tests pass with `-vet` and no memory leaks.
- `odin test tests/d3d11 -vet` passes.
- `tools/check.py` passes for release, debug and JS targets.
- Generated SPIR-V passes `spirv-val`.
- Unsupported targets report an error and never emit invalid shader code.
- The READMEs reflect the change.
