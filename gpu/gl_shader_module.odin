#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import gl "lib/gl"
import shader "shader"

/*
WebGL2 shader-module implementation: GLSL ES compilation, WGSL-to-GLSL
lowering, `.glsl.bindings` sidecar parsing and module lifetime management.

Each module owns one compiled `gl.Shader` per render entry point (a
"variant") plus the binding metadata parsed from the variant's sidecar.
Variants keep their compiled source so the render-pipeline backend can
re-emit a multiview copy; a reference count deletes the GL shader objects,
the metadata, the compilation messages and the label on final release.
*/

/*
Selects the GLSL dialect emitted for a GL context version.

Inputs:

- `version`: Context version reported by `gl.version()` / `caps.version`.

Returns:

- GLSL ES 3.00/3.10/3.20 for ES contexts, or desktop GLSL 330-450 core.
  Desktop 4.6 maps to 450, matching naga's cap.
*/
gl_glsl_target_for_version :: proc "contextless" (version: gl.Version) -> shader.Glsl_Target {
    if version.is_embedded {
        if version.major > 3 || (version.major == 3 && version.minor >= 2) {
            return .OpenGL_ES_3_2
        }
        if version.major == 3 && version.minor >= 1 {
            return .OpenGL_ES_3_1
        }
        return .OpenGL_ES_3_0
    }
    if version.major >= 4 {
        if version.major > 4 || version.minor >= 5 {
            return .OpenGL_4_5
        }
        switch version.minor {
        case 4:
            return .OpenGL_4_4
        case 3:
            return .OpenGL_4_3
        case 2:
            return .OpenGL_4_2
        case 1:
            return .OpenGL_4_1
        case 0:
            return .OpenGL_4_0
        }
    }
    return .OpenGL_3_3
}

/*
Version header every GLSL ES binding sidecar must start with.

Sidecars are emitted by `gpu/shader` and parsed by
`gl_parse_glsl_bindings`; the header rejects stale or foreign sidecar text.
Version 2 sidecars carry trailing shape metadata on `sampler`, `image` and
`ssbo` records.
*/
GL_GLSL_BINDINGS_HEADER :: "# oda glsl bindings v2"

/*
One compiled GLSL ES entry point of a WebGL2 shader module.

Owns the GL shader object, the compiled source text kept for multiview
recompiles and the binding metadata parsed from the sidecar.
*/
GL_Shader_Variant :: struct {
    // Native GL shader object, deleted when the variant is freed.
    shader:   gl.Shader,
    // Shader stage this variant compiles for.
    stage:    Shader_Stage,
    // Binding metadata parsed from the `.glsl.bindings` sidecar.
    bindings: GL_Shader_Bindings,
    // Owned compiled GLSL ES source, including injected defines.
    source:   string,
    // Owned entry-point interface snapshot for WGSL modules.
    io:       Shader_Entry_Point_Io,
    // Owned keys of statically used overrides that have no default.
    required_overrides: []string,
}

/*
State for one WebGL2 shader module.

Wraps the shared shader-module header with the table handle, the owned
label, the compiled render variants and the compilation messages reported
through `shader_module_get_compilation_info`.
*/
GL_Shader_Module_Impl :: struct {
    // Shared shader-module metadata: device, refcount and lifecycle flags.
    using base: _Shader_Module_Impl,
    // Key of this module in the device shader-module table.
    handle:     GL_Shader_Module_Handle,
    // Owned debug label text.
    label:      string,
    // Owned WGSL source, kept so pipeline-constant specializations can be
    // compiled at pipeline creation; empty for GLSL modules.
    wgsl_source: string,
    // Compiled per-entry-point variants; cleared when the module is freed.
    variants:   []GL_Shader_Variant,
    // Owned compilation log messages reported to callers.
    messages:   []Compilation_Message,
    // True when variants carry reflected WGSL entry-point IO metadata.
    has_io_metadata: bool,
    // True when the module was created from a `.odsp` shader package.
    is_package:      bool,
    // Set once the module is torn down. The WebGL2 backend has no shader
    // destroy entry point, so this stays `false`; the flag is kept for parity
    // with the other backends and defensive shader-deletion checks.
    destroyed:  bool,
}

/*
Finds the compiled variant for a shader stage and entry-point name.

Inputs:

- `module`: Shader module to search.
- `stage`: Required shader stage.
- `entry_point`: Requested entry-point name; an empty name selects the first
  variant of `stage`, matching the descriptor rule for single-entry modules.

Returns:

- Pointer to the matching variant, or `nil` when the module has no variant
  for that stage/entry point.

Note:

- Variants without sidecar metadata are single-entry GLSL ES modules, so
  they match any requested entry point of their stage.
*/
@(require_results)
gl_shader_module_find_variant :: proc(
    module: ^GL_Shader_Module_Impl,
    stage: Shader_Stage,
    entry_point: string,
) -> ^GL_Shader_Variant {
    // Match on stage first, then on the requested entry-point name.
    for &variant in module.variants {
        if variant.stage != stage {
            continue
        }
        // An empty request selects the stage's entry point, matching the
        // descriptor rule; modules without sidecar metadata have a single
        // entry point per stage and therefore accept any name.
        if entry_point == "" || !variant.bindings.has_metadata ||
           variant.bindings.entry_point == entry_point {
            return &variant
        }
    }
    return nil
}

/*
Reports whether the module has a compiled variant for a shader stage.

Inputs:

- `module`: Shader module to inspect.
- `stage`: Shader stage to look for.

Returns:

- `true` when at least one variant compiles for `stage`.
*/
gl_shader_module_has_stage :: proc(
    module: ^GL_Shader_Module_Impl,
    stage: Shader_Stage,
) -> bool {
    // Any variant compiled for the stage satisfies the check.
    for variant in module.variants {
        if variant.stage == stage {
            return true
        }
    }
    return false
}

/*
Resolves a shader-module handle to its WebGL2 implementation.

Inputs:

- `shader_module`: Shader-module handle to look up.

Returns:

- Pointer to the live `GL_Shader_Module_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_shader_module_get_impl :: #force_inline proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^GL_Shader_Module_Impl {
    // Resolve through the owning device's shader-module table.
    device_impl := gl_device_get_impl(shader_module.device, loc)
    return get_handle_impl(&device_impl.shader_modules, shader_module.handle, loc)
}

/*
Returns the shared `_Shader_Module_Impl` header of a live module.

Inputs:

- `shader_module`: Shader-module handle to resolve.

Returns:

- Pointer to the shared header, or `nil` for an empty, stale or released
  handle.

Note:

- Unlike `gl_shader_module_get_impl` this probe never panics, so core
  validation can reject stale handles safely.
*/
@(require_results)
gl_shader_module_get_internal_impl :: proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^_Shader_Module_Impl {
    // Empty handles cannot name a live module.
    if shader_module == {} {
        return nil
    }
    device_impl := gl_device_get_impl(shader_module.device, loc)
    // Probe the table without panicking so stale handles return `nil`.
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(GL_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Copies the reflected stage interface of one WebGL2 shader entry point.

Inputs:

- `shader_module`: Shader module to inspect.
- `stage`: Required shader stage.
- `entry_point`: Entry-point name to find.
- `inputs`, `outputs`: Destination lists for the flattened interface values.
- `allocator`: Allocator for any list growth (metadata values are copied).
- `loc`: Caller location reported by handle lookups.

Returns:

- `.Found` after copying the interface, `.NotFound` when the module reflects
  WGSL entry points but none matches, or `.Unavailable` for raw GLSL modules and
  stale handles.
*/
gl_shader_module_get_entry_point_io :: proc(
    shader_module: Shader_Module,
    stage: Shader_Stage,
    entry_point: string,
    inputs: ^[dynamic]Shader_Io_Var,
    outputs: ^[dynamic]Shader_Io_Var,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Shader_Io_Query_Result {
    _ = allocator
    if shader_module == {} || shader_module.device == nil {
        return .Unavailable
    }
    device_impl := gl_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(GL_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil || !impl.has_io_metadata {
        return .Unavailable
    }
    variant := gl_shader_module_find_variant(impl, stage, entry_point)
    if variant == nil {
        return .NotFound
    }
    if !variant.io.valid {
        return .Unavailable
    }
    append(inputs, ..variant.io.inputs)
    append(outputs, ..variant.io.outputs)
    return .Found
}

/*
Raises `count` to cover one used bind group index.
*/
@(private = "file")
gl_bind_group_count_add :: proc(count: ^u32, group: u32) {
    if group < max(u32) {
        count^ = max(count^, group + 1)
    }
}

/*
Returns the number of bind group slots used by a WebGL2 shader entry point.

Inputs:

- `shader_module`: Shader module to inspect.
- `stage`: Required shader stage.
- `entry_point`: Entry-point name to find.
- `loc`: Caller location reported by handle lookups.

Returns:

- `count`: Highest used `@group` index plus one, or zero when none are used.
- `ok`: `true` when binding sidecar metadata covers the requested entry point.
*/
@(require_results)
gl_shader_module_get_bind_group_count :: proc(
    shader_module: Shader_Module,
    stage: Shader_Stage,
    entry_point: string,
    loc := #caller_location,
) -> (
    count: u32,
    ok: bool,
) {
    if shader_module == {} || shader_module.device == nil {
        return 0, false
    }
    device_impl := gl_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(GL_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return 0, false
    }
    variant := gl_shader_module_find_variant(impl, stage, entry_point)
    if variant == nil || !variant.bindings.has_metadata {
        return 0, false
    }
    bindings := variant.bindings
    for block in bindings.blocks {
        gl_bind_group_count_add(&count, block.group)
    }
    for ssbo in bindings.ssbos {
        gl_bind_group_count_add(&count, ssbo.group)
    }
    for image in bindings.images {
        gl_bind_group_count_add(&count, image.group)
    }
    for sampler in bindings.samplers {
        gl_bind_group_count_add(&count, sampler.texture_group)
        if sampler.has_sampler {
            gl_bind_group_count_add(&count, sampler.sampler_group)
        }
    }
    return count, true
}

/*
Frees every owned string and array inside a binding-metadata block and
zeroes it so it can be reused or freed again safely.

Inputs:

- `bindings`: Metadata to free; the struct is reset to its zero value.
- `allocator`: Allocator that owns the cloned strings and arrays.
*/
@(private = "package")
gl_free_shader_bindings :: proc(bindings: ^GL_Shader_Bindings, allocator: runtime.Allocator) {
    // Release the entry-point name and each cloned GLSL name.
    if bindings.entry_point != "" {
        delete(bindings.entry_point, allocator)
    }
    for block in bindings.blocks {
        if block.glsl_name != "" {
            delete(block.glsl_name, allocator)
        }
    }
    for ssbo in bindings.ssbos {
        if ssbo.glsl_name != "" {
            delete(ssbo.glsl_name, allocator)
        }
    }
    for image in bindings.images {
        if image.glsl_name != "" {
            delete(image.glsl_name, allocator)
        }
    }
    // Release the block arrays, then the sampler array.
    if bindings.blocks != nil {
        delete(bindings.blocks, allocator)
    }
    if bindings.ssbos != nil {
        delete(bindings.ssbos, allocator)
    }
    if bindings.images != nil {
        delete(bindings.images, allocator)
    }
    for sampler in bindings.samplers {
        if sampler.glsl_name != "" {
            delete(sampler.glsl_name, allocator)
        }
    }
    if bindings.samplers != nil {
        delete(bindings.samplers, allocator)
    }
    for immediate in bindings.immediates {
        if immediate.glsl_name != "" {
            delete(immediate.glsl_name, allocator)
        }
    }
    if bindings.immediates != nil {
        delete(bindings.immediates, allocator)
    }
    // Reset so the caller cannot double-free the released storage.
    bindings^ = {}
}

/*
Frees the compilation messages collected while compiling a module.

Inputs:

- `messages`: Message slice whose strings and storage are freed.
- `allocator`: Allocator that owns the message strings and the array.
*/
@(private = "package")
gl_free_compilation_messages :: proc(
    messages: []Compilation_Message,
    allocator: runtime.Allocator,
) {
    // Free each owned message string, then the array itself.
    for message in messages {
        if message.message != "" {
            delete(message.message, allocator)
        }
    }
    if messages != nil {
        delete(messages, allocator)
    }
}

/*
Frees compiled shader variants, their GL shader objects and metadata.

Inputs:

- `variants`: Variants to destroy.
- `allocator`: Allocator that owns the variant storage and strings.
- `delete_shaders`: When true the native GL shader objects are deleted;
  pass `false` when the GL objects were already torn down with the device.
*/
@(private = "package")
gl_free_shader_variants :: proc(
    variants: []GL_Shader_Variant,
    allocator: runtime.Allocator,
    delete_shaders := true,
) {
    // Delete the GL shader object, the source text and the metadata.
    for &variant in variants {
        gl_free_shader_variant(&variant, allocator, delete_shaders)
    }
    // Free the variant array itself.
    if variants != nil {
        delete(variants, allocator)
    }
}

/*
Releases one shader variant and its owned metadata.

Inputs:

- `variant`: Variant to release; reset to the zero value.
- `allocator`: Allocator that owns its strings and bindings.
- `delete_shaders`: Delete the native GL shader object when true.
*/
gl_free_shader_variant :: proc(
    variant: ^GL_Shader_Variant,
    allocator: runtime.Allocator,
    delete_shaders := true,
) {
    if delete_shaders && variant.shader != 0 {
        gl.delete_shader(variant.shader)
    }
    if variant.source != "" {
        delete(variant.source, allocator)
    }
    shader_io_entry_destroy(&variant.io, allocator)
    for key in variant.required_overrides {
        delete(key, allocator)
    }
    if variant.required_overrides != nil {
        delete(variant.required_overrides, allocator)
    }
    gl_free_shader_bindings(&variant.bindings, allocator)
    variant^ = {}
}

/*
Maps a sidecar stage keyword to a `Shader_Stage`.

Inputs:

- `name`: Stage keyword (`vertex`, `fragment` or `compute`).

Returns:

- The matching stage and `true`, or a zero stage and `false` for an
  unknown keyword.
*/
@(private = "file")
gl_stage_from_name :: proc(name: string) -> (Shader_Stage, bool) {
    // Only the three sidecar stage keywords are recognised.
    switch name {
    case "vertex":
        return .Vertex, true
    case "fragment":
        return .Fragment, true
    case "compute":
        return .Compute, true
    }
    return {}, false
}

/*
Parses one unsigned decimal token from a binding sidecar.

Inputs:

- `tok`: Token text to parse.

Returns:

- The parsed value and `true`, or `0` and `false` when `tok` is not a
  valid unsigned integer.
*/
@(private = "file")
gl_parse_uint_token :: proc(tok: string) -> (u32, bool) {
    value, ok := strconv.parse_uint(tok)
    return u32(value), ok
}

/*
Maps a sidecar immediate type token to `GL_Immediate_Kind`.

Inputs:

- `tok`: Token such as `f32`, `f32x4`, `i32x2`, `u32`, or `mat4x4`.

Returns:

- The matching kind and `true`, or the zero kind and `false` for an unknown
  token.
*/
@(private = "file")
gl_immediate_kind_from_token :: proc(tok: string) -> (GL_Immediate_Kind, bool) {
    switch tok {
    case "f32":
        return .F32, true
    case "i32":
        return .I32, true
    case "u32":
        return .U32, true
    case "f32x2":
        return .F32x2, true
    case "f32x3":
        return .F32x3, true
    case "f32x4":
        return .F32x4, true
    case "i32x2":
        return .I32x2, true
    case "i32x3":
        return .I32x3, true
    case "i32x4":
        return .I32x4, true
    case "u32x2":
        return .U32x2, true
    case "u32x3":
        return .U32x3, true
    case "u32x4":
        return .U32x4, true
    case "mat2x2":
        return .Mat2x2, true
    case "mat2x3":
        return .Mat2x3, true
    case "mat2x4":
        return .Mat2x4, true
    case "mat3x2":
        return .Mat3x2, true
    case "mat3x3":
        return .Mat3x3, true
    case "mat3x4":
        return .Mat3x4, true
    case "mat4x2":
        return .Mat4x2, true
    case "mat4x3":
        return .Mat4x3, true
    case "mat4x4":
        return .Mat4x4, true
    }
    return {}, false
}

/*
Maps a sidecar dimension token to a texture view dimension.

Inputs:

- `tok`: Token such as `2d`, `2d-array`, `cube-array` or `2d-ms`.

Returns:

- The matching view dimension, whether the token denotes a multisampled
  texture, and `true`; or zero values and `false` for an unknown token.
*/
@(private = "file")
gl_dimension_from_token :: proc(tok: string) -> (dimension: Texture_View_Dimension, multisampled: bool, ok: bool) {
    switch tok {
    case "1d":
        return .D1, false, true
    case "2d":
        return .D2, false, true
    case "2d-array":
        return .D2_Array, false, true
    case "3d":
        return .D3, false, true
    case "cube":
        return .Cube, false, true
    case "cube-array":
        return .Cube_Array, false, true
    case "2d-ms":
        return .D2, true, true
    }
    return .Undefined, false, false
}

/*
Maps a sidecar sampler sample-type token to `Texture_Sample_Type`.

Inputs:

- `tok`: Token such as `f32`, `i32`, `u32` or `depth`.

Returns:

- The matching sample type and `true`, or zero and `false` for an unknown
  token.
*/
@(private = "file")
gl_sample_type_from_token :: proc(tok: string) -> (Texture_Sample_Type, bool) {
    switch tok {
    case "f32":
        return .Float, true
    case "i32":
        return .Sint, true
    case "u32":
        return .Uint, true
    case "depth":
        return .Depth, true
    }
    return .Undefined, false
}

/*
Maps a sidecar storage texel format token to `Texture_Format`.

Inputs:

- `tok`: GLSL image layout qualifier token such as `rgba8` or `r32ui`.

Returns:

- The matching texture format and `true`, or `.Undefined` and `false` for an
  unknown token.
*/
@(private = "file")
gl_storage_format_from_token :: proc(tok: string) -> (Texture_Format, bool) {
    switch tok {
    case "r32f":
        return .R32_Float, true
    case "r32i":
        return .R32_Sint, true
    case "r32ui":
        return .R32_Uint, true
    case "rg32f":
        return .RG32_Float, true
    case "rg32i":
        return .RG32_Sint, true
    case "rg32ui":
        return .RG32_Uint, true
    case "rgba8":
        return .RGBA8_Unorm, true
    case "rgba8_snorm":
        return .RGBA8_Snorm, true
    case "rgba8ui":
        return .RGBA8_Uint, true
    case "rgba8i":
        return .RGBA8_Sint, true
    case "rgba16f":
        return .RGBA16_Float, true
    case "rgba16":
        return .RGBA16_Unorm, true
    case "rgba16_snorm":
        return .RGBA16_Snorm, true
    case "rgba16ui":
        return .RGBA16_Uint, true
    case "rgba16i":
        return .RGBA16_Sint, true
    case "rgba32f":
        return .RGBA32_Float, true
    case "rgba32ui":
        return .RGBA32_Uint, true
    case "rgba32i":
        return .RGBA32_Sint, true
    case "r8":
        return .R8_Unorm, true
    case "r8_snorm":
        return .R8_Snorm, true
    case "r8ui":
        return .R8_Uint, true
    case "r8i":
        return .R8_Sint, true
    case "r16f":
        return .R16_Float, true
    case "r16":
        return .R16_Unorm, true
    case "r16_snorm":
        return .R16_Snorm, true
    case "r16ui":
        return .R16_Uint, true
    case "r16i":
        return .R16_Sint, true
    case "rg8":
        return .RG8_Unorm, true
    case "rg8_snorm":
        return .RG8_Snorm, true
    case "rg8ui":
        return .RG8_Uint, true
    case "rg8i":
        return .RG8_Sint, true
    case "rg16f":
        return .RG16_Float, true
    case "rg16":
        return .RG16_Unorm, true
    case "rg16_snorm":
        return .RG16_Snorm, true
    case "rg16ui":
        return .RG16_Uint, true
    case "rg16i":
        return .RG16_Sint, true
    case "rgb10_a2":
        return .RGB10A2_Unorm, true
    case "rgb10_a2ui":
        return .RGB10A2_Uint, true
    case "r11f_g11f_b10f":
        return .RG11B10_Ufloat, true
    }
    return .Undefined, false
}

/*
Maps a sidecar storage access token to `Storage_Texture_Access`.

Inputs:

- `tok`: Token such as `read`, `write`, `read-write` or `atomic`.

Returns:

- The matching access mode and `true`, or zero and `false` for an unknown
  token.
*/
@(private = "file")
gl_storage_access_from_token :: proc(tok: string) -> (Storage_Texture_Access, bool) {
    switch tok {
    case "read":
        return .Read_Only, true
    case "write":
        return .Write_Only, true
    case "read-write":
        return .Read_Write, true
    case "atomic":
        return .Atomic, true
    }
    return .Undefined, false
}

/*
Maps a sidecar storage buffer access token to writability.

Inputs:

- `tok`: `read` or `read-write`.

Returns:

- `true` for `read-write`, `false` for `read`, and `false` with `ok = false`
  for an unknown token.
*/
@(private = "file")
gl_storage_buffer_writable_from_token :: proc(tok: string) -> (writable: bool, ok: bool) {
    switch tok {
    case "read":
        return false, true
    case "read-write":
        return true, true
    }
    return false, false
}

/*
Parses a `.glsl.bindings` sidecar into shader binding metadata.

Inputs:

- `device`: Device used to report sidecar validation errors.
- `text`: Sidecar text; empty text yields metadata-less bindings.
- `expected_stage`: Stage the module was created for; the sidecar `stage`
  line must agree with it.
- `allocator`: Allocator for the cloned entry-point and GLSL names.

Returns:

- The parsed metadata and `true`, or a zeroed struct and `false` when the
  sidecar is malformed or fails to parse.

Note:

- A sidecar must open with `GL_GLSL_BINDINGS_HEADER` (v2) and carry both a
  `stage` and an `entry` line; `block`, `ssbo`, `image` and `sampler` lines
  record the layout binding each GLSL name maps to plus the shader-visible
  shape (dimension, sample type, storage format/access) used for pipeline
  layout validation.
*/
@(private = "file")
gl_parse_glsl_bindings :: proc(
    device: Device,
    text: string,
    expected_stage: Shader_Stage,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    out: GL_Shader_Bindings,
    ok: bool,
) {
    // Start from a metadata-less result tied to the requested stage.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    out = GL_Shader_Bindings {
        stage = expected_stage,
    }
    // Empty sidecar text leaves the module without binding metadata.
    if len(strings.trim_space(text)) == 0 {
        return out, true
    }
    // Locate the first directive line; the version header must come first.
    lines := strings.split_lines(text, ta)
    first_non_empty := -1
    for line, index in lines {
        if strings.trim_space(line) != "" {
            first_non_empty = index
            break
        }
    }
    if first_non_empty < 0 ||
       strings.trim_space(lines[first_non_empty]) != GL_GLSL_BINDINGS_HEADER {
        gpu_report_validation_error(
            device,
            "GLSL ES binding sidecar is missing its version header",
            loc,
        )
        gl_free_shader_bindings(&out, allocator)
        return {}, false
    }

    // Accumulators for binding directive lines plus seen-flag tracking.
    blocks := make([dynamic]GL_Shader_Binding_Block, 0, 4, allocator)
    ssbos := make([dynamic]GL_Shader_Binding_Block, 0, 4, allocator)
    images := make([dynamic]GL_Shader_Binding_Image, 0, 4, allocator)
    samplers := make([dynamic]GL_Shader_Binding_Sampler, 0, 4, allocator)
    immediates := make([dynamic]GL_Shader_Immediate, 0, 8, allocator)
    have_stage := false
    have_entry := false
    valid := true

    // Parse one directive per non-empty, non-comment line.
    for index in first_non_empty + 1 ..< len(lines) {
        raw := strings.trim_space(lines[index])
        if raw == "" || strings.has_prefix(raw, "#") {
            continue
        }
        fields := strings.fields(raw, ta)
        if len(fields) == 0 {
            continue
        }
        switch fields[0] {
        // `stage <name>`: must match the stage the module was created for.
        case "stage":
            if len(fields) != 2 {
                gpu_report_validation_error(
                    device,
                    "invalid 'stage' line in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            stage, stage_ok := gl_stage_from_name(fields[1])
            if !stage_ok || stage != expected_stage {
                gpu_report_validation_error(
                    device,
                    "GLSL ES binding sidecar stage does not match the shader stage",
                    loc,
                )
                valid = false
                break
            }
            have_stage = true
        // `immediate_size <bytes>`: total size of the shader's immediate block.
        case "immediate_size":
            if len(fields) != 2 {
                gpu_report_validation_error(
                    device,
                    "invalid 'immediate_size' line in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            size, size_ok := gl_parse_uint_token(fields[1])
            if !size_ok {
                gpu_report_validation_error(
                    device,
                    "invalid immediate size in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            out.immediate_size = size
        // `entry <name>`: GLSL entry point used by pipeline variant lookup.
        case "entry":
            if len(fields) != 2 {
                gpu_report_validation_error(
                    device,
                    "invalid 'entry' line in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            // A repeated `entry` line replaces the previously cloned name.
            if out.entry_point != "" {
                delete(out.entry_point, allocator)
            }
            out.entry_point = strings.clone(fields[1], allocator)
            have_entry = true
        // `block <group> <binding> <glsl_name>`: uniform block binding.
        case "block":
            if len(fields) != 4 {
                gpu_report_validation_error(
                    device,
                    "invalid 'block' line in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            group, g_ok := gl_parse_uint_token(fields[1])
            binding, b_ok := gl_parse_uint_token(fields[2])
            if !g_ok || !b_ok {
                gpu_report_validation_error(
                    device,
                    "invalid binding index in GLSL ES block sidecar",
                    loc,
                )
                valid = false
                break
            }
            append(&blocks, GL_Shader_Binding_Block {
                group     = group,
                binding   = binding,
                glsl_name = strings.clone(fields[3], allocator),
            })
        // `ssbo <group> <binding> <block_name> <access>`: shader storage
        // block binding with its read-only/read-write access mode.
        case "ssbo":
            if len(fields) != 5 {
                gpu_report_validation_error(
                    device,
                    "invalid 'ssbo' line in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            group, g_ok := gl_parse_uint_token(fields[1])
            binding, b_ok := gl_parse_uint_token(fields[2])
            writable, access_ok := gl_storage_buffer_writable_from_token(fields[4])
            if !g_ok || !b_ok || !access_ok {
                gpu_report_validation_error(
                    device,
                    "invalid binding index or access in GLSL ES ssbo sidecar",
                    loc,
                )
                valid = false
                break
            }
            append(&ssbos, GL_Shader_Binding_Block {
                group            = group,
                binding          = binding,
                glsl_name        = strings.clone(fields[3], allocator),
                storage_writable = writable,
            })
        // `image <group> <binding> <uniform_name> <dimension> <format>
        // <access>`: storage image binding with its shader-visible shape.
        case "image":
            if len(fields) != 7 {
                gpu_report_validation_error(
                    device,
                    "invalid 'image' line in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            group, g_ok := gl_parse_uint_token(fields[1])
            binding, b_ok := gl_parse_uint_token(fields[2])
            dimension, _, dim_ok := gl_dimension_from_token(fields[4])
            format, format_ok := gl_storage_format_from_token(fields[5])
            access, access_ok := gl_storage_access_from_token(fields[6])
            if !g_ok || !b_ok || !dim_ok || !format_ok || !access_ok {
                gpu_report_validation_error(
                    device,
                    "invalid storage image descriptor in GLSL ES image sidecar",
                    loc,
                )
                valid = false
                break
            }
            append(&images, GL_Shader_Binding_Image {
                group          = group,
                binding        = binding,
                glsl_name      = strings.clone(fields[3], allocator),
                view_dimension = dimension,
                format         = format,
                access         = access,
            })
        // `sampler <tex_group> <tex_binding> <samp_group|-> <samp_binding|->`
        // `<glsl_name> <dimension> <sample> <comparison|->`: sampled texture,
        // its optional sampler binding and the shader-visible sampler shape.
        case "sampler":
            if len(fields) != 9 {
                gpu_report_validation_error(
                    device,
                    "invalid 'sampler' line in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            tg, tg_ok := gl_parse_uint_token(fields[1])
            tb, tb_ok := gl_parse_uint_token(fields[2])
            if !tg_ok || !tb_ok {
                gpu_report_validation_error(
                    device,
                    "invalid texture binding in GLSL ES sampler sidecar",
                    loc,
                )
                valid = false
                break
            }
            dimension, multisampled, dim_ok := gl_dimension_from_token(fields[6])
            sample_type, sample_ok := gl_sample_type_from_token(fields[7])
            comparison := false
            comparison_ok := true
            switch fields[8] {
            case "comparison":
                comparison = true
            case "-":
            case:
                comparison_ok = false
            }
            if !dim_ok || !sample_ok || !comparison_ok {
                gpu_report_validation_error(
                    device,
                    "invalid sampler descriptor in GLSL ES sampler sidecar",
                    loc,
                )
                valid = false
                break
            }
            has_sampler := true
            sg, sb: u32
            if fields[3] == "-" || fields[4] == "-" {
                if fields[3] != "-" || fields[4] != "-" {
                    gpu_report_validation_error(
                        device,
                        "invalid sampler binding in GLSL ES sampler sidecar",
                        loc,
                    )
                    valid = false
                    break
                }
                has_sampler = false
            } else {
                sg_ok, sb_ok: bool
                sg, sg_ok = gl_parse_uint_token(fields[3])
                sb, sb_ok = gl_parse_uint_token(fields[4])
                if !sg_ok || !sb_ok {
                    gpu_report_validation_error(
                        device,
                        "invalid sampler binding in GLSL ES sampler sidecar",
                        loc,
                    )
                    valid = false
                    break
                }
            }
            append(&samplers, GL_Shader_Binding_Sampler {
                texture_group   = tg,
                texture_binding = tb,
                has_sampler     = has_sampler,
                sampler_group   = sg,
                sampler_binding = sb,
                glsl_name       = strings.clone(fields[5], allocator),
                view_dimension  = dimension,
                multisampled    = multisampled,
                sample_type     = sample_type,
                comparison      = comparison,
            })
        // `immediate <offset> <size> <kind> <glsl_name>`: immediate uniform leaf.
        case "immediate":
            if len(fields) != 5 {
                gpu_report_validation_error(
                    device,
                    "invalid 'immediate' line in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            offset, offset_ok := gl_parse_uint_token(fields[1])
            size_bytes, size_ok := gl_parse_uint_token(fields[2])
            kind, kind_ok := gl_immediate_kind_from_token(fields[3])
            if !offset_ok || !size_ok || !kind_ok {
                gpu_report_validation_error(
                    device,
                    "invalid immediate descriptor in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            append(&immediates, GL_Shader_Immediate {
                offset     = offset,
                size_bytes = size_bytes,
                kind       = kind,
                glsl_name  = strings.clone(fields[4], allocator),
            })
        case:
            gpu_report_validation_error(
                device,
                "unknown directive in GLSL ES binding sidecar",
                loc,
            )
            valid = false
        }
        if !valid {
            break
        }
    }

    // Stage and entry metadata are both mandatory.
    if valid && (!have_stage || !have_entry) {
        gpu_report_validation_error(
            device,
            "GLSL ES binding sidecar is missing stage or entry metadata",
            loc,
        )
        valid = false
    }
    // Discard everything parsed so far and report failure.
    if !valid {
        // Free the GLSL names cloned for entries parsed before the error.
        for entry in blocks {
            if entry.glsl_name != "" {
                delete(entry.glsl_name, allocator)
            }
        }
        for entry in ssbos {
            if entry.glsl_name != "" {
                delete(entry.glsl_name, allocator)
            }
        }
        for entry in images {
            if entry.glsl_name != "" {
                delete(entry.glsl_name, allocator)
            }
        }
        for entry in samplers {
            if entry.glsl_name != "" {
                delete(entry.glsl_name, allocator)
            }
        }
        for entry in immediates {
            if entry.glsl_name != "" {
                delete(entry.glsl_name, allocator)
            }
        }
        delete(blocks)
        delete(ssbos)
        delete(images)
        delete(samplers)
        delete(immediates)
        gl_free_shader_bindings(&out, allocator)
        return {}, false
    }
    // Publish the parsed metadata and detach the local arrays.
    out.has_metadata = true
    out.stage = expected_stage
    out.blocks = blocks[:]
    out.ssbos = ssbos[:]
    out.images = images[:]
    out.samplers = samplers[:]
    out.immediates = immediates[:]
    return out, true
}

/*
Injects `#define` lines for the supplied shader defines.

Inputs:

- `source`: GLSL ES source text.
- `defines`: Defines to emit after the leading `#version` line.

Returns:

- The original source when `defines` is empty, otherwise a source whose
  defines follow the first line (or precede the text when the source has
  no newline).

Note:

- The result is allocated with the temp allocator.
*/
@(private = "file")
gl_inject_defines :: proc(source: string, defines: []Shader_Define) -> string {
    // Without defines the source is passed through untouched.
    if len(defines) == 0 {
        return source
    }
    sb := strings.builder_make(default_temp_allocator())
    // Place the defines right after the leading `#version` line.
    first_line_end := strings.index_byte(source, '\n')
    if first_line_end >= 0 {
        strings.write_string(&sb, source[:first_line_end + 1])
        for d in defines {
            if d.value != "" {
                fmt.sbprintf(&sb, "#define %s %s\n", d.name, d.value)
            } else {
                fmt.sbprintf(&sb, "#define %s\n", d.name)
            }
        }
        strings.write_string(&sb, source[first_line_end + 1:])
    } else {
        // Source without a newline: prepend the defines instead.
        for d in defines {
            if d.value != "" {
                fmt.sbprintf(&sb, "#define %s %s\n", d.name, d.value)
            } else {
                fmt.sbprintf(&sb, "#define %s\n", d.name)
            }
        }
        strings.write_string(&sb, source)
    }
    return strings.to_string(sb)
}

/*
Compiles a GLSL ES source string with optional defines.

Inputs:

- `device`: Device used to report compilation errors.
- `source`: GLSL ES source text.
- `stage`: Vertex or fragment stage to compile for.
- `defines`: Defines injected before the source body.

Returns:

- The native GL shader object, or `0` when creation or compilation fails.
*/
@(private)
gl_compile_shader_source_with_defines :: proc(
    device: Device,
    source: string,
    stage: Shader_Stage,
    defines: []Shader_Define,
    loc := #caller_location,
) -> gl.Shader {
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    // Inject defines and create the native shader object.
    source_text := gl_inject_defines(source, defines)
    target: u32 = gl.VERTEX_SHADER if stage == .Vertex else gl.FRAGMENT_SHADER
    shader := gl.create_shader(target)
    if shader == 0 {
        gpu_report_validation_error(device, "failed to create GL shader", loc)
        return 0
    }
    // Upload the source, compile it and report the info log on failure.
    gl.shader_source(shader, source_text)
    gl.compile_shader(shader)
    info_buf: [4096]u8
    if !gl.get_shader_compile_status(shader) {
        info_log := gl.get_shader_info_log(shader, info_buf[:])
        gpu_report_validation_error(
            device,
            fmt.tprintf("GLES: GLSL ES shader compilation failed: %s", info_log),
            loc,
        )
        gl.delete_shader(shader)
        return 0
    }
    return shader
}

/*
Compiles a multiview copy of a vertex shader.

Inputs:

- `device`: Device used to report compilation errors.
- `source`: Vertex source of a compiled variant, defines already injected.
- `view_count`: Number of multiview views; at least two.

Returns:

- A new GL vertex shader with `GL_OVR_multiview2` enabled and
  `layout(num_views = N) in;` declared, or `0` on failure.

Note:

- The extension and layout lines are only injected when the source does
  not already contain `layout(num_views`.
*/
@(private)
gl_compile_multiview_vertex_shader :: proc(
    device: Device,
    source: string,
    view_count: u32,
    loc := #caller_location,
) -> gl.Shader {
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    // Expose the view count to the shader source.
    defines := [1]Shader_Define {
        {
            name  = "ODA_MULTIVIEW_VIEW_COUNT",
            value = fmt.tprintf("%d", view_count),
        },
    }
    source_text := gl_inject_defines(source, defines[:])
    // Add the multiview extension and layout unless already present.
    if !strings.contains(source_text, "layout(num_views") {
        sb := strings.builder_make(default_temp_allocator())
        // Insert after the `#version` line so the header stays first.
        header_end := 0
        if first_line_end := strings.index_byte(source_text, '\n'); first_line_end >= 0 {
            header_end = first_line_end + 1
        }
        strings.write_string(&sb, source_text[:header_end])
        strings.write_string(&sb, "#extension GL_OVR_multiview2 : require\n")
        fmt.sbprintf(&sb, "layout(num_views = %d) in;\n", view_count)
        strings.write_string(&sb, source_text[header_end:])
        source_text = strings.to_string(sb)
    }
    // Compile the rewritten source; the defines are already in place.
    return gl_compile_shader_source_with_defines(device, source_text, .Vertex, nil, loc)
}

/*
Compiles one entry point into a shader variant and appends it.

Inputs:

- `device`: Device used to report compilation errors.
- `shader_text`: GLSL ES source for the entry point.
- `bindings_text`: Binding sidecar text for the entry point.
- `stage`: Shader stage of the variant.
- `defines`: Extra defines injected into the source.
- `allocator`: Allocator for the variant's owned strings and metadata.
- `variants`: Variant list the compiled variant is appended to.
- `messages`: Compilation-message list receiving non-fatal info logs.

Returns:

- `true` when the variant was compiled and appended; `false` after
  reporting a validation error, in which case nothing is retained.
*/
@(private = "package")
gl_compile_variant_with_bindings_into :: proc(
    device: Device,
    shader_text: string,
    bindings: GL_Shader_Bindings,
    stage: Shader_Stage,
    defines: []Shader_Define,
    allocator: runtime.Allocator,
    variants: ^[dynamic]GL_Shader_Variant,
    messages: ^[dynamic]Compilation_Message,
    loc := #caller_location,
) -> bool {
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    owned_bindings := bindings
    // Compile the source for the requested stage.
    source_text := gl_inject_defines(shader_text, defines)
    target: u32 = gl.FRAGMENT_SHADER
    if stage == .Vertex {
        target = gl.VERTEX_SHADER
    } else if stage == .Compute {
        target = gl.COMPUTE_SHADER
    }
    shader := gl.create_shader(target)
    if shader == 0 {
        gl_free_shader_bindings(&owned_bindings, allocator)
        gpu_report_validation_error(device, "failed to create GL shader", loc)
        return false
    }
    gl.shader_source(shader, source_text)
    gl.compile_shader(shader)

    // Capture compile status and info log; fail hard on errors.
    info_buf: [4096]u8
    compiled := gl.get_shader_compile_status(shader)
    info_log := gl.get_shader_info_log(shader, info_buf[:])
    if !compiled {
        msg := strings.clone(info_log, default_temp_allocator())
        gpu_report_validation_error(
            device,
            fmt.tprintf("GLES: GLSL ES shader compilation failed: %s", msg),
            loc,
        )
        gl.delete_shader(shader)
        gl_free_shader_bindings(&owned_bindings, allocator)
        return false
    }

    // Append the compiled variant and record any info-only log output.
    append(variants, GL_Shader_Variant {
        shader   = shader,
        stage    = stage,
        bindings = owned_bindings,
        source   = strings.clone(source_text, allocator),
    })
    if trimmed := strings.trim_space(info_log); len(trimmed) > 0 {
        append(messages, Compilation_Message {
            message      = strings.clone(trimmed, allocator),
            message_type = .Info,
        })
    }
    return true
}

@(private = "file")
gl_compile_variant_into :: proc(
    device: Device,
    shader_text: string,
    bindings_text: string,
    stage: Shader_Stage,
    defines: []Shader_Define,
    allocator: runtime.Allocator,
    variants: ^[dynamic]GL_Shader_Variant,
    messages: ^[dynamic]Compilation_Message,
    loc := #caller_location,
) -> bool {
    // The stage must map onto a GL shader type.
    if stage != .Vertex && stage != .Fragment && stage != .Compute {
        gpu_report_validation_error(device, "unsupported shader stage", loc)
        return false
    }
    // Parse the sidecar before touching the GL context.
    if len(shader_text) == 0 {
        gpu_report_validation_error(device, "GLSL ES shader source is empty", loc)
        return false
    }

    bindings, bindings_ok := gl_parse_glsl_bindings(device, bindings_text, stage, allocator, loc)
    if !bindings_ok {
        return false
    }
    return gl_compile_variant_with_bindings_into(
        device,
        shader_text,
        bindings,
        stage,
        defines,
        allocator,
        variants,
        messages,
        loc,
    )
}

/*
Compiles a shader module from GLSL or WGSL source.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Public shader-module descriptor.

Returns:

- A new `Shader_Module` handle, or `{}` when compilation fails or no
  render variant could be produced.

Note:

- WGSL modules are lowered to GLSL ES entries first; modules without a
  vertex or fragment entry point are rejected.
*/
@(private = "file")
gl_compile_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    device_impl := gl_device_get_impl(device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Variant and message lists use the device allocator.
    variants: [dynamic]GL_Shader_Variant
    variants.allocator = device_impl.allocator
    messages: [dynamic]Compilation_Message
    messages.allocator = device_impl.allocator

    ok := false
    has_io_metadata := false
    // Pick the compilation path from the descriptor's source language.
    #partial switch src in descriptor.source {
    case Shader_Source_GLSL:
        ok = gl_compile_variant_into(
            device,
            src.shader,
            src.bindings,
            src.stage,
            src.defines,
            device_impl.allocator,
            &variants,
            &messages,
            loc,
        )
    // WGSL: lower every render entry point to GLSL, then compile it.
    case Shader_Source_WGSL:
        // Emit the GLSL dialect matching the actual context version.
        target := gl_glsl_target_for_version(device_impl.caps.version)
        entries, compile_error := wgsl_compile_to_glsl_entries(
            src.code,
            device_impl.allocator,
            target,
        )
        if len(compile_error) > 0 {
            gpu_report_validation_error(
                device,
                fmt.tprintf("GLES: WGSL to GLSL ES compilation failed: %s", compile_error),
                loc,
            )
            delete(compile_error, device_impl.allocator)
            return {}
        }
        defer free_wgsl_glsl_entries(entries, device_impl.allocator)
        has_io_metadata = true
        ok = true
        for &entry in entries {
            bindings, bindings_err, bindings_ok := gl_bindings_from_metadata(
                entry.entry_point,
                entry.stage,
                entry.metadata,
                device_impl.allocator,
            )
            if !bindings_ok {
                gpu_report_validation_error(device, bindings_err, loc)
                ok = false
                break
            }
            if !gl_compile_variant_with_bindings_into(
                device,
                entry.source,
                bindings,
                entry.stage,
                nil,
                device_impl.allocator,
                &variants,
                &messages,
                loc,
            ) {
                ok = false
                break
            }
            if len(variants) > 0 {
                variants[len(variants) - 1].io = entry.io
                entry.io = {}
                variants[len(variants) - 1].required_overrides = entry.required_overrides
                entry.required_overrides = nil
            }
        }
    // Prebuilt shader packages are consumed on desktop OpenGL only.
    case Shader_Source_Package:
        when ODIN_OS != .JS {
            return gl_create_shader_module_package(device, descriptor, src, loc)
        } else {
            gpu_report_validation_error(
                device,
                "shader packages are not supported on WebGL2/OpenGL ES; use Shader_Source_WGSL",
                loc,
            )
            return {}
        }
    // Other source languages cannot be consumed by WebGL2.
    case:
        gpu_report_validation_error(
            device,
            "GLES/WebGL backend requires Shader_Source_GLSL or Shader_Source_WGSL",
            loc,
        )
        return {}
    }

    // Roll back partial results when compilation produced no module.
    if !ok || len(variants) == 0 {
        gl_free_shader_variants(variants[:], device_impl.allocator)
        gl_free_compilation_messages(messages[:], device_impl.allocator)
        return {}
    }

    // Publish the module and take ownership of the variant storage.
    wgsl_source: string
    if wgsl, is_wgsl := descriptor.source.(Shader_Source_WGSL); is_wgsl {
        wgsl_source = strings.clone(wgsl.code, device_impl.allocator)
    }
    impl, handle := add_impl(&device_impl.shader_modules, GL_Shader_Module_Impl {
        base = _Shader_Module_Impl{device = device},
        handle = {},
        wgsl_source = wgsl_source,
        variants = variants[:],
        messages = messages[:],
        has_io_metadata = has_io_metadata,
    })
    if impl == nil {
        if wgsl_source != "" {
            delete(wgsl_source, device_impl.allocator)
        }
        gl_free_shader_variants(variants[:], device_impl.allocator)
        gl_free_compilation_messages(messages[:], device_impl.allocator)
        return {}
    }
    impl.handle = handle
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Shader_Module, device, handle)
}

/*
Validates pipeline constants for one GL shader variant.

Package modules reject any non-empty constant list before required-override
checking, matching the package behavior of the other backends. WGSL modules
require every statically used override without a default to be supplied.
*/
@(private = "package")
gl_shader_module_validate_pipeline_constants :: proc(
    device: Device,
    module: ^GL_Shader_Module_Impl,
    variant: ^GL_Shader_Variant,
    constants: []Constant_Entry,
    loc := #caller_location,
) -> bool {
    if module.is_package && len(constants) > 0 {
        gpu_report_validation_error(
            device,
            "pipeline constants are not supported for shader package modules on OpenGL",
            loc,
        )
        return false
    }
    return pipeline_constants_validate_required(
        device,
        variant.required_overrides,
        constants,
        loc,
    )
}

/*
Compiles one WGSL entry point with pipeline-overridable constants applied.

Inputs:

- `device`: Device used to report validation errors.
- `device_impl`: GL device implementation owning the module.
- `module`: WGSL shader module whose source is recompiled.
- `stage`: Stage of the variant to compile.
- `entry_point`: Requested entry point, or empty for the first of the stage.
- `constants`: Non-empty pipeline constants to apply before emission.

Returns:

- The compiled variant (shader object, source, bindings and IO) and `true`,
  or a zero variant and `false` after reporting a validation error.

Note:

- The WGSL source is recompiled into the context's GLSL dialect with the
  requested override values baked in, matching the reference behavior of wgpu
  (`naga::back::pipeline_constants::process_overrides`) and Dawn
  (`SubstituteOverrides`).
*/
@(require_results)
gl_shader_module_compile_specialized_variant :: proc(
    device: Device,
    device_impl: ^GL_Device_Impl,
    module: ^GL_Shader_Module_Impl,
    stage: Shader_Stage,
    entry_point: string,
    constants: []Constant_Entry,
    loc := #caller_location,
) -> (
    variant: GL_Shader_Variant,
    ok: bool,
) {
    if module.is_package && len(constants) > 0 {
        gpu_report_validation_error(
            device,
            "pipeline constants are not supported for shader package modules on OpenGL",
            loc,
        )
        return {}, false
    }
    if len(module.wgsl_source) == 0 {
        gpu_report_validation_error(
            device,
            "pipeline constants require a WGSL shader module with reflection metadata",
            loc,
        )
        return {}, false
    }
    target := gl_glsl_target_for_version(device_impl.caps.version)
    entries, compile_error := wgsl_compile_to_glsl_entries(
        module.wgsl_source,
        device_impl.allocator,
        target,
        constants,
        entry_point,
    )
    if len(compile_error) > 0 {
        gpu_report_validation_error(
            device,
            fmt.tprintf("GLES: WGSL to GLSL ES compilation failed: %s", compile_error),
            loc,
        )
        delete(compile_error, device_impl.allocator)
        return {}, false
    }
    defer free_wgsl_glsl_entries(entries, device_impl.allocator)

    entry_index := -1
    for entry, i in entries {
        if entry.stage == stage {
            entry_index = i
            break
        }
    }
    if entry_index < 0 {
        gpu_report_validation_error(
            device,
            fmt.tprintf("shader module has no %v entry point '%s'", stage, entry_point),
            loc,
        )
        return {}, false
    }

    bindings, bindings_err, bindings_ok := gl_bindings_from_metadata(
        entries[entry_index].entry_point,
        entries[entry_index].stage,
        entries[entry_index].metadata,
        device_impl.allocator,
    )
    if !bindings_ok {
        gpu_report_validation_error(device, bindings_err, loc)
        return {}, false
    }
    variants: [dynamic]GL_Shader_Variant
    variants.allocator = device_impl.allocator
    messages: [dynamic]Compilation_Message
    messages.allocator = device_impl.allocator
    defer gl_free_compilation_messages(messages[:], device_impl.allocator)
    if !gl_compile_variant_with_bindings_into(
        device,
        entries[entry_index].source,
        bindings,
        entries[entry_index].stage,
        nil,
        device_impl.allocator,
        &variants,
        &messages,
        loc,
    ) {
        gl_free_shader_variants(variants[:], device_impl.allocator)
        return {}, false
    }
    variant = variants[0]
    variants[0] = {}
    delete(variants)
    // Transfer the reflected IO snapshot out of the temporary entry list.
    shader_io_entry_destroy(&variant.io, device_impl.allocator)
    variant.io = entries[entry_index].io
    entries[entry_index].io = {}
    variant.required_overrides = entries[entry_index].required_overrides
    entries[entry_index].required_overrides = nil
    return variant, true
}

/*
Compiles a WebGL2 shader module for the public creation path.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Public shader-module descriptor.

Returns:

- A new `Shader_Module` handle, or `{}` on failure.
*/
gl_create_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    return gl_compile_shader_module(device, descriptor, loc)
}

/*
Compiles a WebGL2 shader module ignoring the runtime-check request.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Public shader-module descriptor.
- `runtime_checks`: Ignored; WebGL2 compiles the same shader either way.

Returns:

- A new `Shader_Module` handle, or `{}` on failure.
*/
gl_create_shader_module_trusted :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    runtime_checks: Shader_Runtime_Checks,
    loc := #caller_location,
) -> Shader_Module {
    // WebGL2 compiles the same shader regardless of the requested checks.
    _ = runtime_checks
    return gl_compile_shader_module(device, descriptor, loc)
}

/*
Rejects SPIR-V shader modules on the WebGL2 backend.

Inputs:

- `device`: Device used to report the validation error.
- `descriptor`: Ignored SPIR-V descriptor.

Returns:

- `{}`; SPIR-V modules cannot be consumed by WebGL2.
*/
gl_create_shader_module_spirv :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor_SpirV,
    loc := #caller_location,
) -> Shader_Module {
    // SPIR-V modules are not consumable by WebGL2.
    _ = descriptor
    gpu_report_validation_error(
        device,
        "SPIR-V shader modules are not supported by the GLES/WebGL backend",
        loc,
    )
    return {}
}

/*
Reports the compilation messages collected for a shader module.

Inputs:

- `shader_module`: Module whose messages are reported.
- `callback_info`: Callback invoked synchronously with the messages.

Returns:

- An empty `Future`; the callback has already run.

Note:

- The message slice is owned by the module and stays valid until the
  module is released.
*/
gl_shader_module_get_compilation_info :: proc(
    shader_module: Shader_Module,
    callback_info: Compilation_Info_Callback_Info,
    loc := #caller_location,
) -> Future {
    impl := gl_shader_module_get_impl(shader_module, loc)
    // Report the module's collected messages synchronously.
    info := Compilation_Info {
        messages = impl.messages,
    }
    if callback_info.callback != nil {
        callback_info.callback(.Success, &info, callback_info.userdata1, callback_info.userdata2)
    }
    return {}
}

/*
Returns the shader module's debug label.

Inputs:

- `shader_module`: Module whose label is queried.

Returns:

- The owned label string.
*/
gl_shader_module_get_label :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the module implementation.
    return gl_shader_module_get_impl(shader_module, loc).label
}

/*
Replaces the shader module's debug label.

Inputs:

- `shader_module`: Module whose label is replaced.
- `label`: New label text, cloned by the module.

Note:

- The previous label is freed before the new one is cloned, so `label`
  must not alias the module's current label.
*/
gl_shader_module_set_label :: proc(
    shader_module: Shader_Module,
    label: string,
    loc := #caller_location,
) {
    impl := gl_shader_module_get_impl(shader_module, loc)
    // Resolve the allocator that owns the label text.
    device_impl := gl_device_get_impl(impl.device, loc)
    // Free the old label and clone the replacement.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the shader module's reference count.

Inputs:

- `shader_module`: Module to retain.
*/
gl_shader_module_add_ref :: proc(shader_module: Shader_Module, loc := #caller_location) {
    // Retain the module implementation.
    impl := gl_shader_module_get_impl(shader_module, loc)
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 shader module.

Inputs:

- `shader_module`: Module handle whose reference is dropped.

Note:

- Empty and stale handles are ignored; the last reference deletes the GL
  shader objects, frees the variant metadata, messages and label, and
  retires the device table entry.
*/
gl_shader_module_release :: proc(shader_module: Shader_Module, loc := #caller_location) {
    if shader_module == {} {
        return
    }
    device_impl := gl_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(GL_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Make the context current before deleting the GL shader objects.
        inst_impl := gl_instance_get_impl(device_impl.instance, loc)
        gl_platform_context_guard(&inst_impl.gl_context, loc)
        // Last reference: free variants, GL shaders, messages, label, entry.
        context.allocator = device_impl.allocator
        gl_free_shader_variants(impl.variants, device_impl.allocator, !impl.destroyed)
        impl.variants = nil
        gl_free_compilation_messages(impl.messages, device_impl.allocator)
        impl.messages = nil
        if impl.wgsl_source != "" {
            delete(impl.wgsl_source, device_impl.allocator)
            impl.wgsl_source = ""
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.shader_modules, impl.handle)
    }
}
