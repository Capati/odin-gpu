# odin-gpu shader compiler plan

WGSL compiler for odin-gpu, written in Odin. The goal is to compile WGSL source
to the artifacts consumed by the backends with real validation and reflection.
This file is the active implementation plan and is kept in sync with the code.

## Reference sources (local only)

Fixed local study checkouts (not part of this repository):

- Naga: local `naga` checkout
- Tint: local `tint` checkout

Always use these two local checkouts as the reference. Do not fetch upstream
sources from the network.

### Naga

- `src\back\hlsl\mod.rs`: `Options`, `BindTarget`, `BindingMap`,
  `ShaderModel`, sampler heap targets, external textures.
- `src\back\hlsl\writer.rs`: writer, `special_constants_binding`
  (`NagaConstants` cbuffer: `first_vertex`, `first_instance`, `other`),
  entry point IO/semantics, matrix/UBO layouts.
- `src\back\hlsl\immediates.rs`: raw `uint4` cbuffer for immediates.
- `src\back\hlsl\storage.rs`, `help.rs`, `conv.rs`, `keywords.rs`:
  byte-address storage access, matrix helpers, type conversions, reserved
  identifiers.

Runtime integration notes:

- `dx12\shader_compilation.rs`: FXC (`d3dcompiler_47.dll`,
  SM 5.1) and DXC (`dxcompiler.dll`, SM 6.x) compile paths.
- `dx12\device.rs`: root signature, binding map allocation,
  `special_constants_binding`, `immediates_target`, pipeline options.
- `dx12\adapter.rs` and `instance.rs`: shader model and compiler selection.
  D3D11 uses the Tint integration below.

### Tint

- `lang\hlsl\writer\common\options.h`: `Options`, `Compiler`
  (`kFXC`, `kDXC_2018`, `kDXC_2021`), `bindings`, `immediate_binding_point`,
  `first_index_offset`, `first_instance_offset`, `num_workgroups_start_offset`,
  `resource_table`, workarounds and polyfill options.
- `lang\hlsl\writer\writer.cc`, `printer\printer.cc`,
  `common\option_helpers.cc`: HLSL emission and binding validation.
- `lang\hlsl\writer\raise\`: immediates, `FirstIndexOffset`, shader IO,
  robustness and workarounds.

Runtime integration notes:

- `d3d\ShaderUtils.cpp`: Tint -> HLSL -> FXC/DXC pipeline.
- `TintUtils.h` / `TintUtils.cpp`: `GenerateBindingRemapping`.
- `d3d11\ShaderModuleD3D11.cpp`, `d3d11\PipelineLayoutD3D11.cpp` / `.h`,
  `d3d11\ImmediatesLayoutD3D11.h`: D3D11 reference implementation (FXC, SM
  5.0, binding table, reserved slot 13).
- `d3d12\ShaderModuleD3D12.cpp`, `d3d12\PipelineLayoutD3D12.cpp`: D3D12
  reference implementation (FXC SM 5.1 or DXC SM 6.x, register spaces per bind
  group, root signature).

### Confirmed reference architecture

- Naga and Tint both use **one HLSL writer** for D3D11 and D3D12. There are no
  separate D3D11/D3D12 HLSL emitter packages. The differences live in options,
  binding remapping, the bytecode compiler, and the runtime pipeline layout.
- Naga `Options` carries `shader_model` (5.0 through 6.9), a `binding_map` from
  WGSL `ResourceBinding { group, binding }` to HLSL `BindTarget { space,
  register, ... }`, `special_constants_binding`, `immediates_target`, sampler
  heap targets and robustness/polyfill switches. The D3D12 runtime flattens
  bind groups into descriptor tables using a single space per register class
  and uses `special_constants_binding` for `first_vertex` / `first_instance`
  (and `num_workgroups` in compute).
- Tint `Options` remaps each binding class from a WGSL `BindingPoint { group,
  binding }` to an HLSL `BindingPoint` where `group` is the register space and
  `binding` is the register number. The printer emits `register(RX)` for space
  0 and `register(RX, spaceY)` otherwise; SM 5.0 has no spaces, so D3D11 maps
  every binding to `group = 0`.
- D3D11 uses Tint with `shaderModel = 50`, FXC and profiles `vs_5_0` /
  `ps_5_0` / `cs_5_0`. Binding remapping flattens all bind groups to
  `BindingPoint { group = 0, binding = per-stage binding table index }`.
  Pipeline layout assigns CBV/SRV/sampler slots increasing and UAV slots
  decreasing; CBV slot 13 (`D3D11_COMMONSHADER_CONSTANT_BUFFER_API_SLOT_COUNT -
  1`) is reserved for the immediate constant buffer holding `firstVertex`,
  `firstInstance` and `numWorkgroups`. Tint injects the first vertex/instance
  and workgroup-count offsets from that immediate block and enables the
  `pack`/`unpack` 4x8 and packed-dot polyfills for FXC.
- D3D12 uses the same Tint writer with spaces per bind group
  (`BindingPoint { group = bind group = space, binding = BGL shader register }`),
  FXC profiles `vs_5_1` / `ps_5_1` / `cs_5_1` or DXC SM 6.x profiles, and
  places immediates in register space `MaxBindGroups + 4`. The runtime builds
  the root signature, descriptor tables and root constants from the same
  binding metadata.
- Naga emits WGSL uniform buffers as `cbuffer` values at WGSL offsets, using
  `row_major` transposed matrices and `matCx2` member decomposition helpers.
  Storage buffers become `ByteAddressBuffer` / `RWByteAddressBuffer` with
  explicit byte offsets. Immediates are read through a raw `uint4` cbuffer and
  assembled at entry point start.

## Completed milestones

- [x] **F0**: corpus and test harness. 192-file Naga WGSL corpus parses cleanly
  (`tests/testdata/corpus/naga`, MIT/Apache-2.0, see `NOTICE.md`).
- [x] **F1**: lexer, AST, parser and diagnostics for the WGSL grammar,
  including template-list discovery, attributes and module directives
  (`enable`, `requires`, `diagnostic`).
- [x] **F2**: typed IR (`ir/`), lowering (`lower/`) and a WGSL writer
  (`back/wgsl/`) with stable round-trip. Lowering covers abstract numerics,
  constants/overrides, constructors, operators, control flow, globals, textures,
  atomics, barriers, math/packing builtins and const evaluation. All 38
  example WGSL shaders lower and round-trip; 148/192 Naga corpus files do.
- [x] **F3**: semantic validation (`valid/`) and reflection (`reflect/`).
  Covers scalar feature gating, type/layout invariants, overrides, address
  spaces/access modes, entry point IO/builtins, interpolation/blend pairs,
  uniformity/control-flow, recursion, missing returns, pointer alias analysis
  and resource binding collisions.
- [x] **F4**: SPIR-V backend (`back/spirv/`) and `wgslc --spirv`. Covers
  uniform/storage/push-constant layouts, entry point IO, structured control
  flow, textures/samplers, atomics, barriers, workgroup memory and
  `glsl.std.450` builtins. Validated with `spirv-val` on examples and Naga
  corpus; the 6,405-case baseline WebGPU CTS regression corpus and the
  5,048-case (63-spec) extension CTS corpus are covered. SPIR-V validation
  runs with `spirv-val --target-env vulkan1.2
  --uniform-buffer-standard-layout`.
- [x] **F5**: GLSL ES 3.00 / WebGL2 backend (`back/glsl/`, package `glslgen`)
  and `wgslc --glsl`. Emits one shader per render entry point with bindings
  sidecar (`.glsl.bindings`), combined samplers, WGSL-offset std140 UBOs,
  GLES IO/builtins, math/bit/packing polyfills, and WebGL2 extensions (sample
  variables, sample interpolation, `noperspective`, multiview `view_index`).
  Used by the WebGL2 backend at runtime for WGSL modules; validated with
  `glslangValidator` and browser probes.
- [x] **F6**: HLSL backend (`back/hlsl/`, package `hlslgen`) and
  `wgslc --hlsl`. Emits one HLSL shader per render/compute entry point plus a
  binding/IO sidecar. D3D11 consumes this at runtime: WGSL modules are lowered
  and compiled to HLSL variants, then compiled to DXBC with `D3DCompile`
  (FXC SM 5.0, flat registers, `b13` special constants). Covers atomics,
  `workgroupUniformLoad`, groupshared zero-init, raw-`uint4` immediates,
  storage buffers, textures/samplers, UBO layout, and D3D11 vertex/instance
  offset injection. `Options.binding_spaces` emits D3D12-ready spaced HLSL
  and v1 metadata for SM 5.1/6.x with FXC/DXC profile and compiler metadata.
  Validated by `odin test gpu/shader/back/hlsl -vet` (all example
  shaders compiled with FXC, DXC when present), `tests/d3d11`, and native
  D3D11 smoke runs of the examples.
- [x] **F8**: remaining WGSL extensions. Shared feature registry
  (`gpu/shader/features/`), directive and diagnostic scoping,
  `fragment_depth`, `linear_indexing`, `subgroup_id`,
  `subgroup_size_control`, `atomic_vec2u_min_max`,
  `readonly_and_readwrite_storage_textures`, `texture_formats_tier1`,
  `uniform_buffer_standard_layout`, `texture_and_sampler_let`,
  `pointer_composite_access`, `swizzle_assignment`,
  `unrestricted_pointer_parameters`, `unrestricted_aliasing`, `buffer_view`
  and `subgroup_uniformity`. HLSL/GLSL ES unsupported constructs return
  explicit diagnostics; WGSL round-trip, reflection and SPIR-V validation
  tests cover the new surface. The extension CTS corpus was regenerated with
  5,048 cases from 63 spec files (2,552 expected-valid, 2,496
  expected-invalid). F8.6 then replaced the placeholder SPIR-V buffer-view
  lowering with canonical buffer blocks, typed byte-offset load/store helpers,
  root-binding function specialization and a live Vulkan compute execution
  test (`tests/vulkan/vk_wgsl_buffer_view_tests.odin`).
- [x] **F9**: runtime integration for the WGSL compiler on Vulkan. WGSL modules
  compile in-process to SPIR-V with attached reflection; pipeline creation
  validates explicit layouts, infers default layouts, validates bind groups and
  pipeline stages, and maps override constants to `VkSpecializationInfo`.
  Vulkan implements storage textures/tier-1 formats, uniform buffer
  standard-layout views, subgroup size control, `atomic<vec2u>` min/max,
  descriptor-indexing binding arrays, BLAS/TLAS builds/copy/update/compaction
  and compacted-size query sets, ray queries, ray tracing pipelines with an
  internal SBT, and task/mesh pipelines with `draw_mesh_tasks`, point-output
  mesh shaders and multiview render passes/pipelines/bundles (including
  `Mesh_Shader_Multiview`). D3D11/GLES reject unsupported native
  features/commands explicitly, and WebGPU reports WGSL language support
  through the WASM ABI.
  Live tests under `tests/vulkan/vk_f9_*` cover each phase; all generated
  SPIR-V is validated with `spirv-val --target-env vulkan1.2
  --uniform-buffer-standard-layout`.

## F6: HLSL backend (D3D11 first, D3D12-ready)

### Goal

Add a single `gpu/shader/back/hlsl/` package (`hlslgen`) that emits HLSL SM 5+
per entry point together with binding/IO metadata. Ship the D3D11 path first,
keeping the API and metadata shaped so D3D12 can reuse the same emitter later
with spaces, DXC profiles and root-signature metadata. The D3D12 runtime itself
is a separate backend and is not part of F6.

### Emitter API

- [x] Define `Options` modeled on Tint/Naga:
  - `entry_point` (empty = all render/compute entry points)
  - `shader_model` (`5_0` for D3D11; `5_1` through `6_9` for D3D12/DXC)
  - `compiler` (`Fxc`, `Dxc_2018`, `Dxc_2021`)
  - `binding_spaces`: per-group register spaces (`space = group`) with
    sequential registers per `(group, class)`; the flat D3D11 default allocates
    flat registers in space 0.
  - `binding_map: map[ir.Resource_Binding]Binding_Target`: explicit
    Naga-style per-binding placement (`space`, `register`, optional
    `restrict_indexing`). Entries override automatic allocation, reserve their
    register, validate duplicate collisions and D3D11 register limits, and
    unmapped resources deterministically fill the remaining free slots. Flat
    D3D11 mode requires space 0.
  - `external_texture_binding_map: map[ir.Resource_Binding]External_Texture_Target`:
    explicit Naga-style targets for the three `Texture2D<float4>` planes and
    parameters cbuffer generated for each `texture_external` binding. Unlisted
    external textures allocate three SRVs and one CBV automatically.
  - `uav_slot_count`: UAV registers are allocated top-down per stage so they
    do not overlap D3D11 render-target slots.
  - `max_bind_groups`, `internal_space` and `internal_register`: placement of
    the internal constants block (default `b13` in space 0 for flat D3D11;
    default register `b0` in space `max_bind_groups + 4` for spaced shaders).
  - `force_loop_bounding`: Naga-style countdown guard injected into every
    loop body to defeat compiler infinite-loop reasoning.
  - `restrict_indexing`: Naga-style dynamic index clamping for
    vector/matrix/array indexing in function/private/workgroup/immediate
    storage, and in uniform buffers whose `Binding_Target.restrict_indexing`
    is set.
  - Other polyfills/workarounds are implicit in the emitter: pack/unpack
    helpers, `frexp`/`modf` helpers, and groupshared zero-initialization.
- [x] Define `Output`: entry point name, stage, HLSL source and binding/IO
  metadata sidecar. `Result`/`result_destroy`/`result_ok` follow the GLSL
  backend conventions and own all returned strings and diagnostics.

### Emitter implementation checklist

- [x] Package scaffolding: constants/types, names and HLSL keyword escaping,
  reachability/scan passes, result handling and diagnostics
  (`hlsl-unsupported` for constructs outside baseline).
- [x] Type mapping:
  - scalar/vector/matrix: `bool`, `int`, `uint`, `float`, plus Naga-style
    `double` (f64), `int64_t`/`uint64_t` (i64/u64) and `half` (f16)
    with matching literals, constants, conversions, bitcasts and helpers.
    Target gating is explicit: i64/u64 need DXC SM 6.0+, f16 needs DXC SM 6.2+
    with native 16-bit types; f64 also emits for FXC (f64 storage is lowered to
    raw `uint` pairs using `asdouble`/`asuint`).
  - `row_major` transposed matrices. `matCx2` (f32) and all f16 matrix shapes
    are decomposed into column vectors for top-level/direct UBO members, and
    UBOs containing nested or array wrapped matrices use a separate block
    representation with padding plus `oda_ublk_from_*` conversion helpers
    (Naga-style column wrappers), including dynamic column/array indexing and
    whole-value loads.
  - arrays (constant and override-sized; runtime-sized storage arrays) including
    arrays of arrays via multidimensional declarations/typedefs in locals,
    globals, UBOs, storage, immediates and constructors; structs with explicit
    padding; atomics mapped to HLSL interlocked ops.
- [x] Globals and resources:
  - `uniform` -> `cbuffer` preserving WGSL offsets/alignment, including
    padding fields and `row_major` matrices; nested/array `matCx2` and nested
    f16 structs/arrays use the column-wrapper block representation, and
    mixed 2-byte `f16` layouts are padded with `half` cbuffer fields at exact
    WGSL offsets. Native 16-bit `half`/`half2`/`half3`/`half4` fields and
    f16 matrix column wrappers match WGSL layout under DXC SM 6.2+.
  - `storage` -> `ByteAddressBuffer` / `RWByteAddressBuffer` with explicit
    offsets; read-only vs read-write; storage buffer accesses use raw loads and
    stores, and atomics use `Interlocked*` methods. FXC f64 loads/stores use
    raw `uint` pairs (`asdouble`/`asuint`); i64/u64 and f16 storage follow their
    DXC target gating.
  - separate texture and sampler globals (`Texture1D/2D/2DArray/3D/Cube/
    CubeArray`, `Texture2DMS`, storage `RWTexture*`, `SamplerState`,
    `SamplerComparisonState`).
  - `texture_external` lowered Naga-style to three `Texture2D<float4>` planes
    plus an `oda_external_texture_params` cbuffer (Naga's 208-byte external
    texture parameter layout) and helpers for
    `textureSampleBaseClampToEdge`, `textureLoad` and
    `textureDimensions`, including YUV/RGB conversion, sample/load transforms
    and external texture forwarding through function parameters.
  - `private` -> `static`, `workgroup` -> `groupshared` (used workgroup
    globals are zero-initialized by invocation `SV_GroupIndex == 0` followed
    by a group barrier; when a shader uses pointer parameters to workgroup
    memory, all workgroup globals share one flat `groupshared uint` word array
    with raw offset-based loads/stores/atomics), `immediate` -> raw
    `uint4 oda_immediate_data[4]`
    registers in the internal constants block, assembled into typed values from
    raw words at each access using WGSL storage-like layout.
  - deterministic binding allocation, explicit `binding_map` remapping
    (`register(bN)` / `register(bN, spaceM)`), including
    `special_constants_binding` with `first_vertex`, `first_instance` and
    `num_workgroups`.
- [x] Entry points and IO:
  - vertex/fragment/compute entry points, name remapping, `numthreads`
  - flattened IO structs with semantic names (`TEXCOORD`, `SV_Position`,
    `SV_TargetN`, `SV_Depth`, `SV_IsFrontFace`, `SV_SampleIndex`,
    `SV_SampleMask`, `SV_VertexID`, `SV_InstanceID`,
    `SV_DispatchThreadID`, etc.). User locations are emitted before built-ins
    (sorted ascending) on both vertex outputs and fragment inputs so D3D11
    stage linkage sees matching hardware registers.
  - first-vertex/first-instance offsets injected into `SV_VertexID` /
    `SV_InstanceID` against the internal constants block.
  - interpolation qualifiers (`flat` -> `nointerpolation`, `centroid`,
    `sample`, `noperspective` mapping).
  - depth range convention (`SV_Position.z` already matches WebGPU `[0, 1]`).
- [x] Expressions/statements/builtins:
  - numeric conversions, vector/matrix ops, `mul` argument order matching WGSL
    column/row semantics
  - bit operations, `pack4x8`/`unpack4x8` and `pack2x16`/`unpack2x16`
    helpers, `frexp`/`modf`, `select`, `dot` for integer vectors
  - texture calls (`Sample`, `SampleLevel`, `SampleGrad`, `SampleBias`,
    `SampleCmp*`, `Gather*`, `Load`, `Store`, queries), atomics, barriers,
    `workgroupUniformLoad` (barrier, load, barrier hoisted into the containing
    statement), derivatives, discard
  - control flow (`if`, `switch`, `loop`, `continuing`, `break`, `return`,
    `discard`), with optional Naga-style loop bounding and index restriction
  - pointer parameters: function/private pass `inout` lvalues (copied `in`
    for read-only uniform/immediate pointers); storage pointers are lowered to
    `(ByteAddressBuffer|RWByteAddressBuffer, uint offset)` pairs with forwarding
    and per-call-site buffer-type overloads, covering loads, stores and storage
    atomics. Workgroup pointers are lowered to `uint` byte offsets into the
    flat groupshared memory, covering loads, stores, forwarding and atomics
    (including signed `i32` atomic max/min via a compare-exchange loop because
    the flat backing storage is unsigned).
- [x] Sidecar/metadata:
  - flat D3D11 mode emits `# oda dxbc bindings v2` with `stage`, `entry`,
    `hlsl_entry`, `profile`, `compiler`, `special`, optional
    `immediate <space> <register> <size>`, `workgroup`, `builtins`,
    resource/input metadata, and `<group> <binding> <class> <slot>` rows. The
    D3D11 runtime parser accepts and skips the extra metadata lines. External
    textures emit `# oda external <group> <binding> <p0.space> <p0.reg>
    <p1.space> <p1.reg> <p2.space> <p2.reg> <params.space> <params.reg>`
    metadata; the D3D11 runtime consumes it to expand the binding into three
    plane SRV rows and one parameters CBV row (with matching `resource` rows),
    and binds them for external textures created with
    `device_create_external_texture` (RGBA/NV12/YU12 2D plane views plus a
    208-byte parameters constant buffer).
  - spaced mode emits `# oda hlsl bindings v1` with the same metadata plus
    `resource <class> <space> <register>` and
    `<group> <binding> <class> <space> <register>` rows, rich enough for a
    future D3D12 root signature to derive descriptor ranges, immediates and
    special constants.

### CLI, tooling and tests

- [x] `wgslc --hlsl` with `--entry`, `--shader-model`, `--compiler`,
  `--binding-spaces` and output path handling mirroring `--glsl` (default
  file naming plus sidecar).
- [x] `odin test gpu/shader/back/hlsl -vet` covering:
  - all 30 example WGSL shaders (including compute) emit valid HLSL
  - compile emitted sources with `d3dcompiler_47` (FXC) and DXC when
    available; validate SM 5.0 output has no `space` qualifiers
  - options matrix: FXC SM 5.0 flat registers, FXC SM 5.1 and DXC SM 6.x spaced
    syntax, special constants/immediate metadata, binding spaces, explicit
    binding maps, loop bounding/restricted indexing, polyfills
  - coverage tests for arrays of arrays, f64/i64/u64/f16 scalars and storage/
    immediates/bitcasts, pointer parameters, nested/array `matCx2` UBO blocks,
    external texture lowering and explicit external binding placement
  - error diagnostics for unsupported features (matching GLSL backend parity
    where applicable)
  - memory tracking with no leaks

### D3D11 integration

- [x] `d3d11_shader_module` accepts `Shader_Source_WGSL` and keeps
  `Shader_Source_DXBC` unchanged. (`Shader_Source_HLSL` is not a public
  source type; WGSL is the runtime source path.)
- [x] Compile HLSL at runtime with `D3DCompile` (`vendor:directx/
  d3d_compiler`, `d3dcompiler_47.dll`), profiles `vs_5_0` / `ps_5_0` /
  `cs_5_0`, strictness enabled and debug/skip-optimization flags in debug
  builds.
- [x] Populate `D3D11_Compiled_Shader` bindings/resources/inputs/builtins from
  emitter metadata; cache compiled shaders per module/stage/entry point.
- [x] D3D11 register allocation per stage (Tint model):
  - flatten all bind groups into space 0 (`group = 0`)
  - CBV slots 0..12 increasing, slot 13 reserved for the internal constant
    buffer; SRV and sampler slots increasing; UAV slots decreasing from the
    feature-level limit
  - internal `b13` constant buffer provides `first_vertex`, `first_instance`,
    `num_workgroups` (`D3D11_IMMEDIATE_*_OFFSET`) and user immediates at
    offset 0..64; the vertex/instance offset contract is satisfied by the
    emitter
- [x] Validate register limits per stage against D3D11 caps and reject
  unsupported stages/resources with clear errors.
- [x] Update `examples/framework/shaders.odin`,
  `utils/microui/load_shader.odin`, `utils/imgui/renderer/load_shader.odin`
  and the Summit snow shader loader: on Windows/D3D11 compile WGSL through
  `hlslgen` + runtime D3DCompile instead of rejecting non-Vulkan backends.
- [x] Add `tests/d3d11` cases for WGSL shader creation, render and compute
  pipelines, UBOs and matrices, textures/samplers, vertex inputs, immediates,
  storage/workgroup atomics, `workgroupUniformLoad`, and
  `SV_VertexID`/`SV_InstanceID` offsets. Native D3D11 smoke runs covered the
  examples (triangle, pristine_grid, compute_shader,
  texture_3d, gltf_viewer, and the remaining scene examples)
  with validation enabled and no reported errors or leaks.

### D3D12-readiness (options and metadata only)

- [x] Emit spaces per bind group (`space = group`) and per-group register
  assignment so the same shader source maps to D3D12 descriptor tables.
- [x] Support SM 5.1 / 6.x profiles and DXC option values in the emitter; keep
  FXC SM 5.0 as the D3D11 default.
- [x] Emit immediates as root-constant-compatible raw `uint4` cbuffer (same as
  Naga) and metadata for register space `MaxBindGroups + 4` by default in
  spaced mode (`internal_space`/`internal_register` can override it).
- [x] Keep the sidecar rich enough for a future D3D12 root signature
  (per-stage visibility via entry variants, descriptor ranges via
  resource/group rows, immediates and special constants via `immediate`/
  `special` lines).
- [x] Explicitly out of scope now: `gpu/d3d12_*` runtime (device, queues,
  descriptor heaps, PSOs, root signature creation).

### Remaining F6 limitations

These are rejected explicitly with `hlsl-unsupported` diagnostics rather than
miscompiled:

- scalar/target combinations outside the configured target: i64/u64 require
  DXC SM 6.0+, f16 requires DXC SM 6.2+ with native 16-bit types; storage of
  i64/u64/f16 follows the same target gating (FXC f64 storage is supported via
  raw `uint` pairs). FXC f64 math intrinsics may degrade to float.
- `gpu/d3d12_*` runtime (metadata and spaced HLSL only)

### Acceptance gates

- `odin test gpu/shader/back/hlsl -vet` green with memory tracking clean.
- `wgslc --hlsl` round-trips all example WGSL shaders and compiles with
  FXC (`d3dcompiler_47`) for SM 5.0; D3D12-style options emit valid spaced
  HLSL and SM 6.x output compiles with DXC when present.
- D3D11 runtime compiles WGSL modules at runtime and passes the D3D11 test
  suite; native examples render without validation errors.
- `tools/check.py` remains green (release, debug, js targets) and
  `README.md` documents the new path.

### F7: WGSL extensions

- [x] **Extension feature gating and subgroups**: lowering records required
  extension features on the IR (`ir.Module.required_features` and first-use
  spans) and validation checks them against `valid.Features`;
  `enable packed_4x8_integer_dot_product;` and `enable subgroups;` are mapped
  by `wgslc`, the runtime compiler and test helpers. Supports the WGSL subgroup
  builtins (`subgroup_size`, `subgroup_invocation_id`, `subgroup_id`,
  `num_subgroups`), `subgroupBallot` (with optional predicate), vote
  (`subgroupAll`/`subgroupAny`), collective reduce/scan operations, broadcast
  and shuffle variants, quad broadcast/swaps, `subgroupElect`, and
  `subgroupBarrier`. Lowering/validation enforce compute/fragment stages and
  entry-point IO rules, and the WGSL writer round-trips the subgroup extension.
  The SPIR-V backend emits `OpGroupNonUniform*` / subgroup-scoped
  `OpControlBarrier` with the matching `GroupNonUniform*` capabilities and is
  validated with `spirv-val`; HLSL and GLSL ES reject subgroup operations and
  builtins explicitly.
- [x] **Packed 4x8 integer dot product**: feature-gated `dot4I8Packed`,
  `dot4U8Packed`, `pack4xI8`/`pack4xU8`, `pack4xI8Clamp`/`pack4xU8Clamp`,
  and `unpack4xI8`/`unpack4xU8` (lowered to arithmetic with constant folding,
  keeping HLSL/GLSL ES/SPIR-V working).
- [x] **Atomic textures**: `texture_storage_*<..., atomic>` with
  `textureAtomicAdd/Min/Max/And/Or/Xor`, including
  `r32uint`/`r32sint`/`r64uint` storage formats and arrayed textures; SPIR-V
  emits `OpImageTexelPointer` + `OpAtomic*` with `Int64Atomics`/`Int64ImageEXT`
  when needed; HLSL and GLSL ES reject atomic textures explicitly.
- [x] **Ray queries**: `acceleration_structure`, function-local `ray_query`,
  `RayDesc`/`RayIntersection` predeclared types, `RAY_FLAG_*` and
  `RAY_QUERY_INTERSECTION_*` constants, and
  `rayQueryInitialize/Proceed/GenerateIntersection/ConfirmIntersection/Terminate/GetCommittedIntersection/GetCandidateIntersection`;
  SPIR-V emits `OpTypeAccelerationStructureKHR`, `OpTypeRayQueryKHR`,
  `OpRayQuery*KHR` with `Cap_RayQueryKHR`/`SPV_KHR_ray_query`; HLSL and GLSL ES
  reject ray queries explicitly.
- [x] **Binding arrays**: `binding_array<T[, N]>` for textures, samplers,
  acceleration structures and storage-buffer structs, including unbounded
  runtime arrays and nonuniform dynamic indexing. SPIR-V emits descriptor
  array types, dynamic/nonuniform capabilities, `SPV_EXT_descriptor_indexing`,
  `OpAccessChain` + `OpLoad` (handles) or descriptor pointer chains (storage)
  with `Dec_NonUniform`; HLSL and GLSL ES reject binding arrays explicitly.
- [x] **Cooperative matrices**: `coop_mat8x8`/`coop_mat16x16` with A/B/C roles
  and `coopLoad`/`coopLoadT`/`coopStore`/`coopStoreT`/`coopMultiplyAdd`;
  compute-only and uniform-control-flow validation; SPIR-V emits
  `OpTypeCooperativeMatrixKHR`, load/store/mul-add instructions,
  `Cap_CooperativeMatrixKHR`, `Cap_VulkanMemoryModel` and the matching
  extensions; HLSL and GLSL ES reject cooperative matrices explicitly.
- [x] **Mesh shaders**: `@task`, `@mesh(var)`, `@payload(var)`,
  `task_payload` address space, mesh output structs with
  `@builtin(vertices/primitives/vertex_count/primitive_count/triangle_indices/line_indices/point_index/cull_primitive)`
  and `@per_primitive`, plus `@builtin(view_index)` as a mesh input for
  multiview; lowering/validation/round-trip and direct SPIR-V
  `TaskEXT`/`MeshEXT` entry points (`OpEmitMeshTasksEXT`,
  `OpSetMeshOutputsEXT`, output variables, workgroup copy loops,
  `SPV_EXT_mesh_shader`); HLSL and GLSL ES reject mesh stages explicitly.
- [x] **Ray tracing pipeline**: `@ray_generation`/`@miss`/`@any_hit`/`@closest_hit`,
  `ray_payload`/`incoming_ray_payload` address spaces, `@incoming_payload`,
  ray builtins, and `traceRay`; SPIR-V 1.4 entry points with
  `Cap_RayTracingKHR`/`SPV_KHR_ray_tracing`, payload globals, ray builtins and
  `hit_barycentrics` mapped to `HitAttributeKHR`, and `OpTraceRayKHR`; HLSL
  and GLSL ES reject ray tracing stages explicitly.
- [x] **Ray tracing invocation reorder / hit objects**: function-local
  `hit_object`, `hitObjectTraceRay/RecordMiss/RecordFromQuery/RecordEmpty/ExecuteShader/IsHit/IsMiss/IsEmpty/GetIntersection`
  and `reorderThread` (with or without hit object/hint); SPIR-V emits
  `OpTypeHitObjectEXT`, `OpHitObject*EXT`, `OpReorderThread*EXT` with
  `Cap_ShaderInvocationReorderEXT`/`SPV_EXT_shader_invocation_reorder`,
  including `HitObjectAttributeEXT` for triangle barycentrics and
  ray-query tracking for `hitObjectRecordFromQuery`; HLSL and GLSL ES reject
  invocation reordering explicitly.
- [x] **Quick wins**: `clip_distances`, `primitive_index`, `draw_index`,
  `dual_source_blending`, `per_vertex` interpolation (`SPV_KHR_fragment_shader_barycentric`),
  and `debugPrintf` (`NonSemantic.DebugPrintf`), with feature gating,
  validation, WGSL round-trip and SPIR-V generation; unsupported HLSL/GLSL ES
  constructs return explicit `hlsl-unsupported` / `glsl-es-unsupported`
  diagnostics.
- [x] Dedicated tests cover lowering/validation/SPIR-V/WGSL round-trip and
  explicit HLSL/GLSL ES rejection for the F7 extensions, in addition to the
  Naga corpus and WebGPU CTS suites.
- [x] **Extension validation and CTS corpus**: validation enforces directive
  ordering and known/unsupported extension rejection, subtype-specific
  `clip_distances` rules (vertex/mesh output `array<f32, N>` with `1 <= N <= 8`),
  struct-wide `@blend_src` pair rules, immediate store/pointer restrictions,
  subgroup uniform-control-flow requirements (including non-uniform loop
  backedges and uniform shuffle offsets), and `diagnostic(off,
  derivative_uniformity)` suppression. The `primitive_id` /
  `chromium_experimental_primitive_id` aliases lower to `primitive_index`.
  The extension WebGPU CTS corpus under
  `tests/testdata/corpus/webgpu-cts-extensions` now contains 5,048 cases from 63
  spec files (2,552 expected-valid and 2,496 expected-invalid) and is
  exercised by `test_spirv_webgpu_cts_extensions_validation` with SPIR-V
  validation when `spirv-val` is available. The F8 extraction includes the
  new language/device feature names and filters the two device-selection
  cases whose expected outcome depends on the active CTS device rather than
  the shader source.

### Remaining F7 and later

- The D3D12 runtime and Metal backend remain future work; D3D11/HLSL and
  GLSL ES explicitly reject shader constructs requiring capabilities outside
  those targets (e.g. features requiring SM 5.1+, mesh/ray stages, cooperative
  matrices or binding arrays). Runtime support for mesh shaders, ray tracing
  pipelines and bindless descriptor arrays is implemented on Vulkan.

## F8: remaining WGSL extensions

### Goal

Complete frontend, validation, WGSL round-trip and backend coverage for the
WGSL language features still listed as unsupported by the F7 extension corpus,
and grow the extension CTS regression corpus to cover them. SPIR-V is the
reference backend (`spirv-val` must accept generated modules); HLSL and
GLSL ES support what their targets can represent and otherwise return explicit
`hlsl-unsupported` / `glsl-es-unsupported` diagnostics. No invalid shader
source is emitted.

### Scope and reference inventory

Tracked features and expected support boundary:

| Feature | Directive | Primary surface | Backend scope |
|---|---|---|---|
| `fragment_depth` | `requires` | `@builtin(frag_depth, less\|greater)` | SPIR-V depth execution modes, HLSL `SV_Depth*`, GLSL ES explicit reject |
| `linear_indexing` | `requires` | `workgroup_index`, `global_invocation_index` | SPIR-V/HLSL arithmetic lowering; GLSL ES explicit reject |
| `subgroup_id` | `requires` | `subgroup_id`, `num_subgroups` builtins | SPIR-V subgroup builtins; HLSL/GLSL ES explicit reject |
| `subgroup_size_control` | `enable` | `@subgroup_size(expr)` compute attribute | parse/validate/reflect/round-trip; SPIR-V omits `OpExecutionModeId SubgroupSize` (Vulkan 1.2 requires `SubgroupDispatch`); HLSL/GLSL ES explicit reject |
| `atomic_vec2u_min_max` | `enable` | `atomic<vec2u>`, `atomicStoreMin/Max` | SPIR-V 64-bit atomic transform; HLSL/GLSL ES explicit reject |
| `readonly_and_readwrite_storage_textures` | `requires` | storage texture `read`/`read_write`, `textureBarrier` | SPIR-V read/write images; HLSL read-only/writeable storage textures; GLSL ES explicit reject |
| `texture_formats_tier1` | `requires` | tier-1 storage texture formats | SPIR-V/HLSL format mapping; GLSL ES explicit reject |
| `uniform_buffer_standard_layout` | `requires` | storage-like layout for `uniform` | SPIR-V/HLSL layout offsets; GLSL ES explicit reject when not std140-compatible |
| `texture_and_sampler_let` | `requires` | `let` bindings and parameters of handles | SPIR-V handle lets/parameters; HLSL/GLSL alias/inline where supported |
| `pointer_composite_access` | `requires` | direct `p.x`, `p[i]`, `p.xy` access | SPIR-V/HLSL/GLSL pointer access paths |
| `swizzle_assignment` | `requires` | multi-component vector swizzle LHS, compound assign | all backends via component stores/temporaries |
| `unrestricted_pointer_parameters` | `requires` | pointer parameters in all address spaces/store types | SPIR-V `VariablePointers` plus copy-in for uniform/immediate pointers; HLSL/GLSL pointer parameter lowering |
| `unrestricted_aliasing` | `requires` | aliased writable pointer parameters | validation relaxation; backend pointer semantics preserved or rejected |
| `buffer_view` | `requires` | `buffer` / `buffer<N>`, `bufferView<T>` | frontend/validation/reflection/round-trip; SPIR-V canonical buffer blocks with typed byte-offset load/store lowering; HLSL/GLSL ES explicit reject |
| `subgroup_uniformity` | `requires` | subgroup-scoped uniformity analysis | validation-only subgroup uniformity and diagnostic scoping |

Local references: Tint WGSL resolver/reader tests
(`src/tint/lang/wgsl/resolver`, `src/tint/lang/wgsl/reader/parser`) and Naga
`front/wgsl/parse/directive/enable_extension.rs` / `valid/interface.rs`.

### F8.0 — feature registry and harness plumbing

- [x] Extend `valid.Features` and `ir.Module.required_features` as needed; add
  a single source of truth for `enable` vs `requires` names and map them in
  `lower.directive_extension_supported`, `wgslc`, runtime `wgsl_compile*.odin`
  and all test harnesses (`features_from_unit` / `cts_features_from_unit`).
- [x] Update CTS extractor `SUPPORTED_LANG` / `SUPPORTED_DEVICE` with the new
  features (including WebGPU device features used by extension specs such as
  `subgroup-size-control`, `atomic-vec2u-min-max` and storage format features).
- [x] Implement diagnostic control scoping needed by extension tests:
  `@diagnostic` attributes on functions/blocks/statements, severity overrides,
  conflicting diagnostics, unknown rule warnings, and module versus nested
  rule locations (CTS `parse/diagnostic`). Keep `diagnostic(off,
  derivative_uniformity)` and add `subgroup_uniformity` rule plumbing.
- [x] Keep unsupported/unknown extension directives rejected with explicit
  diagnostics; add tests in `lower`, `valid` and parser specs.

### F8.1 — low-risk builtins, attributes and validation extensions

- [x] **`fragment_depth`**: parse the optional builtin depth mode second
  argument (`less`, `greater`), store it on the IR builtin binding, validate
  fragment-only output usage and feature gating, emit matching SPIR-V/HLSL
  depth semantics where supported, reject unsupported GLSL ES targets, and
  round-trip the attribute through the WGSL writer.
- [x] **`linear_indexing`**: add `workgroup_index` and
  `global_invocation_index` compute builtins with feature gating, stage/type
  validation, uniformity classification and SPIR-V/HLSL/GLSL lowering derived
  from existing workgroup/invocation builtins and workgroup size; add WGSL
  writer/reflection support.
- [x] **`subgroup_id`**: promote the existing scaffold to full support: accept
  `requires subgroup_id;`, enable the feature flag, validate builtins,
  uniformity (`subgroup_id` non-uniform, `num_subgroups` uniform), lower to
  SPIR-V subgroup builtins, and reject explicitly in HLSL/GLSL ES.
- [x] **`subgroup_size_control`**: parse `enable subgroup_size_control;` and
  compute-only `@subgroup_size(expr)`; store const/override expressions on the
  IR entry point, validate const/override i32/u32 values, power-of-two
  constants and workgroup-size-x multiple constraints, reflect the attribute,
  reject HLSL/GLSL ES and round-trip through WGSL. SPIR-V records the
  semantics in IR/validation/reflection, but intentionally omits
  `OpExecutionModeId SubgroupSize` because Vulkan 1.2 validation rejects that
  execution mode without the `SubgroupDispatch` capability (WebGPU does not
  expose it). Pipeline-time override min/max limit checks remain
  runtime/pipeline responsibilities.
- [x] **`atomic_vec2u_min_max`**: parse `enable atomic_vec2u_min_max;`, allow
  `atomic<vec2u>` only under the feature, restrict it to storage `read_write`
  per CTS, implement `atomicStoreMin` / `atomicStoreMax` for `atomic<vec2u>`,
  emit SPIR-V using the Tint-style vec2u-to-u64 atomic transform, reject
  unsupported backends explicitly and update WGSL writer/reflection.

### F8.2 — storage textures, formats and handle values

- [x] **`readonly_and_readwrite_storage_textures`**: parse `read` and
  `read_write` storage texture access modes, gate both and `textureBarrier()`
  behind the feature, validate format/access combinations and stages, extend
  IR image access/lowering, emit SPIR-V image reads/writes, and add explicit
  HLSL/GLSL rejection where read/read-write storage textures are not
  representable. Update reflection and WGSL round-trip.
- [x] **`texture_formats_tier1`**: extend `Texel_Format`/lowering/validation
  with the tier-1 storage formats (`r8*`, `rg8*`, `r16*`, `rg16*`,
  `rgb10a2*`, `rg11b10*`), implement SPIR-V image format mapping, feature
  gating and read/write-only restrictions, and explicit backend rejection for
  unmapped formats. Cover the interaction with read/read-write storage
  textures.
- [x] **`texture_and_sampler_let`**: allow `let` bindings and function
  parameters of texture/sampler handle types under the feature; extend IR
  local/value handling and lowering, validate handle type restrictions, lower
  in SPIR-V (resolve/inline opaque handles or function parameters per Tint),
  support HLSL/GLSL where the target permits or reject explicitly, and round-trip
  through the WGSL writer.

### F8.3 — layout, pointer and lvalue extensions

- [x] **`uniform_buffer_standard_layout`**: make uniform layout computation
  switch to storage-like alignment/stride rules under the feature, bypass the
  extra uniform-only validation rules, emit matching SPIR-V/HLSL offsets and
  explicit padding, explicitly reject GLSL ES layouts that cannot be
  represented, and update reflection and WGSL output.
- [x] **`pointer_composite_access`**: accept direct member/index/swizzle
  access on pointer values without `*`, lower to existing pointer access
  chains (including assignments and call-result pointers), gate syntax behind
  the feature, update the WGSL writer and verify SPIR-V/HLSL/GLSL output.
- [x] **`swizzle_assignment`**: implement multi-component vector swizzle
  lvalues, compound assignments, chained swizzles, constant/dynamic indexing
  into swizzle views and pointer swizzles (with `pointer_composite_access`),
  rejecting duplicates, mixed schemes, out-of-bounds/mismatched types and
  address-of swizzle views; lower to safe component stores/temporaries across
  all backends and round-trip through WGSL.
- [x] **`unrestricted_pointer_parameters`**: replace the temporary
  immediate-only gate with complete feature-gated pointer parameter support
  for storage/uniform/workgroup/immediate/private/function address spaces and
  non-constructible store types (atomics, runtime/override arrays, structs);
  add SPIR-V `VariablePointers*` capabilities/decorations, extend HLSL/GLSL
  pointer parameter lowering or emit explicit unsupported diagnostics, and
  cover CTS pointer/restrictions tests.
- [x] **`unrestricted_aliasing`**: relax alias analysis for pointer parameters
  under the feature, preserve aliasing semantics in SPIR-V and HLSL/GLSL
  where possible, and reject with explicit backend diagnostics when a target
  cannot preserve aliased writes.
- [x] **`buffer_view`**: add `buffer` / `buffer<N>` opaque types with
  address-space, size, alignment and override rules; implement
  `bufferView<T>(ptr, offset)` lowering to address-space pointers, reflection
  metadata, SPIR-V canonical buffer blocks with typed byte-offset load/store
  lowering across storage/uniform/workgroup address spaces, buffer-root/view
  function-parameter specialization, HLSL/GLSL support where representable or
  explicit rejection, and WGSL round-trip.

### F8.4 — subgroup uniformity and diagnostics

- [x] **`subgroup_uniformity`**: extend the uniformity analyzer with
  subgroup-scope uniformity tracking (workgroup vs subgroup uniformity,
  subgroup collective/result rules and uniform-control-flow requirements),
  wire the `subgroup_uniformity` diagnostic rule into module/function
  directives, and verify against CTS `uniformity` subgroup scopes, including
  `compute_builtin_values` and `uniform_subgroup_ops`.

### F8.5 — CTS corpus, tests and documentation

- [x] Regenerate extension CTS records with the new supported features and
  expand `tests/testdata/corpus/webgpu-cts-extensions` (or add a dedicated
  F8 corpus if size warrants) with per-spec caps, deduplication and updated
  `NOTICE.md` counts; bump the minimum-case assertion in
  `test_spirv_webgpu_cts_extensions_validation`.
- [x] Add focused tests in `lower`, `valid`, `reflect`, `back/wgsl`,
  `back/spirv`, `back/hlsl` and `back/glsl` for each feature, including
  valid/invalid gating, WGSL round-trip, SPIR-V `spirv-val`, FXC/DXC/GLSL
  validation where available, explicit rejection diagnostics and memory
  tracking.
- [x] Update `gpu/shader/README.md` and the root `README.md`
  feature list/status as each extension lands.

### F8.6 ? SPIR-V buffer view lowering

- [x] Replace the placeholder SPIR-V `bufferView` / `bufferArrayView` lowering
  with canonical storage/uniform buffer blocks (runtime array of `u32` words,
  stride 4) and typed byte-offset load/store helpers for scalars, vectors,
  matrices, arrays, structs and `f16` sub-word accesses.
- [x] Implement `bufferLength` for sized, override-sized and unsized buffers and
  propagate it through buffer pointer parameters; implement `arrayLength` for
  `bufferView` / `bufferArrayView` sizes, trailing runtime-array struct members
  and dynamic offsets/indices.
- [x] Specialize regular functions per root buffer binding and view descriptor
  (offset/local offset/size/root length operands) so storage, uniform and
  workgroup buffer pointers and buffer views work across function calls,
  including pointer parameters and writes through views.
- [x] Add structural `spirv-val` coverage (`test_spirv_compile_f86_buffer_views`)
  and live Vulkan compute readback coverage
  (`tests/vulkan/vk_wgsl_buffer_view_tests.odin`) exercising sized/unsized
  storage buffers, uniform buffers, workgroup buffers, structs/arrays/vectors/
  matrices, helper functions and dynamic offsets/indices.
- Runtime integration note: uniform raw buffers use standard-layout blocks;
  Vulkan validation layers require `VK_KHR_uniform_buffer_standard_layout` /
  `uniformBufferStandardLayout` to be enabled when running those shaders on a
  real device (currently covered by `spirv-val
  --uniform-buffer-standard-layout` and the compiler tests).

### F8 acceptance gates

- All new features are feature-gated with explicit `missing-feature` or
  `unknown-extension` diagnostics; no invalid code is generated for unsupported
  targets.
- Baseline CTS (6,405 cases) and updated extension CTS corpus pass with zero
  failures; valid corpus shaders compile and pass `spirv-val` when available.
- `odin test gpu/shader/{wgsl,ir,lower,valid,reflect} -vet`,
  `odin test gpu/shader/back/{wgsl,spirv,glsl,hlsl} -vet`,
  `odin test tests/d3d11 -vet` and `tools/check.py` remain green with memory
  tracking clean.
- WGSL writer round-trips all new syntax; HLSL/GLSL ES unsupported cases have
  dedicated diagnostics tests.

### Out of scope for F8

- Runtime API/pipeline implementation for these language features (only
  reflection/entry-point metadata needed by the compiler is in scope).
- D3D12 runtime implementation and device feature negotiation.
- Extensions not present in the local CTS validation snapshot.

## Layout

```
gpu/shader/
  diag/       shared source spans, diagnostics and formatting
  wgsl/       lexer, tokens, AST, parser
  ir/         typed IR (F2)
  lower/      AST -> IR lowering (F2)
  valid/      WGSL validation rules (F3)
  reflect/    reflection data extracted from the IR (F3, package `shader_reflect`)
  back/       code generators: wgsl (F2), spirv (F4), glsl (F5), hlsl (F6)
  cmd/wgslc/  command line driver (`wgslc --check/--spirv/--glsl`, F6 `--hlsl`)
```

The vendored test corpora live outside the library in the `tests/testdata`
submodule (`Capati/odin-gpu-testdata`). Initialize it before running the corpus
tests:

```sh
git submodule update --init tests/testdata
```

The compiler packages are standalone: they do not import the `gpu` package.
On native builds `gpu.compile_wgsl_to_spirv` and
`gpu.wgsl_compile_to_hlsl_entries` (`gpu/wgsl_compile.odin`) wrap parse, lower,
validate and SPIR-V/HLSL generation for the example loaders, while the
Vulkan shader-module path keeps consuming SPIR-V and the D3D11 path compiles the
HLSL variants with `D3DCompile`. The browser build hands WGSL to WebGPU directly;
WebGL2 uses the GLSL ES backend.

## Running the tests

Corpus tests require the `tests/testdata` submodule
(`git submodule update --init tests/testdata`).

```sh
odin test gpu/shader/wgsl -vet
odin test gpu/shader/ir -vet
odin test gpu/shader/lower -vet
odin test gpu/shader/valid -vet
odin test gpu/shader/reflect -vet
odin test gpu/shader/back/wgsl -vet   # includes example/Naga corpus round-trip
odin test gpu/shader/back/spirv -vet  # includes Naga + WebGPU CTS baseline/extensions and spirv-val when available
odin test gpu/shader/back/glsl -vet   # includes examples and glslangValidator when available
odin test gpu/shader/back/hlsl -vet   # F6: examples and FXC/DXC validation when available
```

Useful test knobs:

- `-define:ODIN_WGSL_TEST_STRIDE=n` with
  `-define:ODIN_WGSL_FULL_TRUNCATION=true` runs the exhaustive truncation sweep
  (every `n` bytes by default) instead of the sampled cut points.

## Command line

```sh
odin build gpu/shader/cmd/wgslc
wgslc --check some.wgsl
wgslc --spirv some.wgsl          # writes some.spv
wgslc --spirv some.wgsl -o out.spv
wgslc --glsl some.wgsl           # writes some.vert.glsl/some.frag.glsl + .bindings
wgslc --glsl some.wgsl --entry fs_main -o out.frag.glsl
wgslc --hlsl some.wgsl           # F6: writes some.vert.hlsl/some.frag.hlsl + metadata
```

`wgslc --check` parses, lowers to IR and validates. `wgslc --spirv` performs
the same pipeline and then compiles validated IR to a little-endian SPIR-V
binary; `-o` sets the output path for a single input. The SPIR-V backend is
validated in tests with `spirv-val --target-env vulkan1.2
--uniform-buffer-standard-layout` when available.

`wgslc --glsl` performs the same pipeline and emits GLSL ES 3.00 sources plus
the `# oda glsl bindings v1` sidecars consumed by the GLES/WebGL2 backend.
`--entry` selects a single render entry point and `-o` writes one selected
output (with `path.bindings` alongside it); when several entry points of the
same stage exist, the entry point name is included in the default filename.
The GLSL ES backend tests validate generated shaders with `glslangValidator`
when it is on `PATH`.

`wgslc --hlsl` (F6) emits HLSL sources plus binding/IO metadata for the D3D11
path and the prepared D3D12 options (`--shader-model`, `--compiler`,
`--binding-spaces`).
