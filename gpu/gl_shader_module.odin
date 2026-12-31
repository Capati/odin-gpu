#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"
import "core:strings"
import gl "lib/gl"
import shader "shader"

/*
WebGL2 shader-module implementation: GLSL ES compilation, WGSL-to-GLSL
lowering, structured binding metadata conversion and module lifetime management.

Each module owns one compiled `gl.Shader` per render entry point (a
"variant") plus its structured binding metadata.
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
One compiled GLSL ES entry point of a WebGL2 shader module.

Owns the GL shader object, the compiled source text kept for multiview
recompiles and the structured binding metadata.
*/
GL_Shader_Variant :: struct {
    // Native GL shader object, deleted when the variant is freed.
    shader:   gl.Shader,
    // Shader stage this variant compiles for.
    stage:    Shader_Stage,
    // Structured binding metadata for this variant.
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
    // compiled at pipeline creation; empty for package modules.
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

- An empty entry-point name selects the first variant of the requested stage.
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
        // An empty request selects the stage's first entry point.
        if entry_point == "" || variant.bindings.entry_point == entry_point {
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
  WGSL/package entry points but none matches, or `.Unavailable` for stale
  handles.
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
- `ok`: `true` when binding metadata covers the requested entry point.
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
Compiles a GLSL ES source string.

Inputs:

- `device`: Device used to report compilation errors.
- `source`: GLSL ES source text.
- `stage`: Vertex or fragment stage to compile for.

Returns:

- The native GL shader object, or `0` when creation or compilation fails.
*/
@(private)
gl_compile_shader_source :: proc(
    device: Device,
    source: string,
    stage: Shader_Stage,
    loc := #caller_location,
) -> gl.Shader {
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    target: u32 = gl.VERTEX_SHADER if stage == .Vertex else gl.FRAGMENT_SHADER
    shader := gl.create_shader(target)
    if shader == 0 {
        gpu_report_validation_error(device, "failed to create GL shader", loc)
        return 0
    }
    // Upload the source, compile it and report the info log on failure.
    gl.shader_source(shader, source)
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

- A new GL vertex shader with `ODA_MULTIVIEW_VIEW_COUNT` and
  `GL_OVR_multiview2` enabled plus `layout(num_views = N) in;`, or `0` on
  failure.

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
    sb := strings.builder_make(default_temp_allocator())
    // Insert after the `#version` line so the header stays first.
    header_end := 0
    if first_line_end := strings.index_byte(source, '\n'); first_line_end >= 0 {
        header_end = first_line_end + 1
    }
    strings.write_string(&sb, source[:header_end])
    fmt.sbprintf(&sb, "#define ODA_MULTIVIEW_VIEW_COUNT %d\n", view_count)
    if !strings.contains(source, "layout(num_views") {
        strings.write_string(&sb, "#extension GL_OVR_multiview2 : require\n")
        fmt.sbprintf(&sb, "layout(num_views = %d) in;\n", view_count)
    }
    strings.write_string(&sb, source[header_end:])
    return gl_compile_shader_source(device, strings.to_string(sb), .Vertex, loc)
}

/*
Compiles one entry point into a shader variant and appends it.

Inputs:

- `device`: Device used to report compilation errors.
- `shader_text`: GLSL ES source for the entry point.
- `bindings`: Structured binding metadata for the entry point.
- `stage`: Shader stage of the variant.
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
    allocator: runtime.Allocator,
    variants: ^[dynamic]GL_Shader_Variant,
    messages: ^[dynamic]Compilation_Message,
    loc := #caller_location,
) -> bool {
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    owned_bindings := bindings
    // Compile the source for the requested stage.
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
    gl.shader_source(shader, shader_text)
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
        source   = strings.clone(shader_text, allocator),
    })
    if trimmed := strings.trim_space(info_log); len(trimmed) > 0 {
        append(messages, Compilation_Message {
            message      = strings.clone(trimmed, allocator),
            message_type = .Info,
        })
    }
    return true
}

/*
Compiles a shader module from WGSL or a shader package.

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
            "GLES/WebGL backend requires Shader_Source_WGSL or Shader_Source_Package",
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
