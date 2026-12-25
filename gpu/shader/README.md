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
| GLSL ES 3.00 | WebGL2 |
| WGSL | Round-trip from the compiler's internal representation |

In the browser, WebGPU receives the WGSL directly.

This package has no dependency on the gpu` package.`

## Command line

```sh
odin build gpu/shader/cmd/wgslc

wgslc --check shader.wgsl    # validate only
wgslc --spirv shader.wgsl    # SPIR-V
wgslc --glsl shader.wgsl     # GLSL ES + binding files
wgslc --hlsl shader.wgsl     # HLSL + metadata files
```

# What's left

The planned compiler milestones from previous history are all marked complete.
The items below are still open.

## 1. Major missing pieces

### D3D12 runtime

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

### Metal

There is no Metal support yet. The current code layout has no Metal shader
generator, so expect to need both that and the runtime backend.

## 2. Gaps in features that already exist

- **Subgroup size control has no effect on the GPU.** `@subgroup_size` is
    parsed, validated and reflected, but the SPIR-V output leaves out the
    requested size. Vulkan 1.2 rejects it without an extra capability.
- **Subgroup size limits for overrides.** When the size comes from an override,
    the min/max check is left to pipeline creation. The plan doesn't say
    whether the runtime does it.
- **64-bit floats with FXC.** Math functions on `f64` may silently run at
    `float` precision.

## 3. Shader features missing from HLSL and GLSL ES

These work through SPIR-V (Vulkan). HLSL and GLSL ES report a clear error
instead.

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
