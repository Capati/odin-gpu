#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:strconv"
import "core:strings"
import gl "lib/gl"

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
Version header every GLSL ES binding sidecar must start with.

Sidecars are emitted by `gpu/shader` and parsed by
`gles_parse_glsl_bindings`; the header rejects stale or foreign sidecar
text.
*/
GLES_GLSL_BINDINGS_HEADER :: "# oda glsl bindings v1"

/*
One compiled GLSL ES entry point of a WebGL2 shader module.

Owns the GL shader object, the compiled source text kept for multiview
recompiles and the binding metadata parsed from the sidecar.
*/
Gles_Shader_Variant :: struct {
    // Native GL shader object, deleted when the variant is freed.
    shader:   gl.Shader,
    // Shader stage this variant compiles for.
    stage:    Shader_Stage,
    // Binding metadata parsed from the `.glsl.bindings` sidecar.
    bindings: Gles_Shader_Bindings,
    // Owned compiled GLSL ES source, including injected defines.
    source:   string,
}

/*
State for one WebGL2 shader module.

Wraps the shared shader-module header with the table handle, the owned
label, the compiled render variants and the compilation messages reported
through `shader_module_get_compilation_info`.
*/
Gles_Shader_Module_Impl :: struct {
    // Shared shader-module metadata: device, refcount and lifecycle flags.
    using base: _Shader_Module_Impl,
    // Key of this module in the device shader-module table.
    handle:     Gles_Shader_Module_Handle,
    // Owned debug label text.
    label:      string,
    // Compiled per-entry-point variants; cleared when the module is freed.
    variants:   []Gles_Shader_Variant,
    // Owned compilation log messages reported to callers.
    messages:   []Compilation_Message,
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
gles_shader_module_find_variant :: proc(
    module: ^Gles_Shader_Module_Impl,
    stage: Shader_Stage,
    entry_point: string,
) -> ^Gles_Shader_Variant {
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
gles_shader_module_has_stage :: proc(
    module: ^Gles_Shader_Module_Impl,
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

- Pointer to the live `Gles_Shader_Module_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gles_shader_module_get_impl :: #force_inline proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^Gles_Shader_Module_Impl {
    // Resolve through the owning device's shader-module table.
    device_impl := gles_device_get_impl(shader_module.device, loc)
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

- Unlike `gles_shader_module_get_impl` this probe never panics, so core
  validation can reject stale handles safely.
*/
@(require_results)
gles_shader_module_get_internal_impl :: proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^_Shader_Module_Impl {
    // Empty handles cannot name a live module.
    if shader_module == {} {
        return nil
    }
    device_impl := gles_device_get_impl(shader_module.device, loc)
    // Probe the table without panicking so stale handles return `nil`.
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(Gles_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Frees every owned string and array inside a binding-metadata block and
zeroes it so it can be reused or freed again safely.

Inputs:

- `bindings`: Metadata to free; the struct is reset to its zero value.
- `allocator`: Allocator that owns the cloned strings and arrays.
*/
@(private = "file")
gles_free_shader_bindings :: proc(bindings: ^Gles_Shader_Bindings, allocator: runtime.Allocator) {
    // Release the entry-point name and each cloned GLSL name.
    if bindings.entry_point != "" {
        delete(bindings.entry_point, allocator)
    }
    for block in bindings.blocks {
        if block.glsl_name != "" {
            delete(block.glsl_name, allocator)
        }
    }
    // Release the block array, then the sampler array.
    if bindings.blocks != nil {
        delete(bindings.blocks, allocator)
    }
    for sampler in bindings.samplers {
        if sampler.glsl_name != "" {
            delete(sampler.glsl_name, allocator)
        }
    }
    if bindings.samplers != nil {
        delete(bindings.samplers, allocator)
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
@(private = "file")
gles_free_compilation_messages :: proc(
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
@(private = "file")
gles_free_shader_variants :: proc(
    variants: []Gles_Shader_Variant,
    allocator: runtime.Allocator,
    delete_shaders := true,
) {
    // Delete the GL shader object, the source text and the metadata.
    for &variant in variants {
        if delete_shaders && variant.shader != 0 {
            gl.delete_shader(variant.shader)
        }
        if variant.source != "" {
            delete(variant.source, allocator)
        }
        gles_free_shader_bindings(&variant.bindings, allocator)
    }
    // Free the variant array itself.
    if variants != nil {
        delete(variants, allocator)
    }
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
gles_stage_from_name :: proc(name: string) -> (Shader_Stage, bool) {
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
gles_parse_uint_token :: proc(tok: string) -> (u32, bool) {
    value, ok := strconv.parse_uint(tok)
    return u32(value), ok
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

- A sidecar must open with `GLES_GLSL_BINDINGS_HEADER` and carry both a
  `stage` and an `entry` line; `block` and `sampler` lines record the
  layout binding each GLSL name maps to.
*/
@(private = "file")
gles_parse_glsl_bindings :: proc(
    device: Device,
    text: string,
    expected_stage: Shader_Stage,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    out: Gles_Shader_Bindings,
    ok: bool,
) {
    // Start from a metadata-less result tied to the requested stage.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    out = Gles_Shader_Bindings {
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
       strings.trim_space(lines[first_non_empty]) != GLES_GLSL_BINDINGS_HEADER {
        gpu_report_validation_error(
            device,
            "GLSL ES binding sidecar is missing its version header",
            loc,
        )
        gles_free_shader_bindings(&out, allocator)
        return {}, false
    }

    // Accumulators for `block` and `sampler` lines plus seen-flag tracking.
    blocks := make([dynamic]Gles_Shader_Binding_Block, 0, 4, allocator)
    samplers := make([dynamic]Gles_Shader_Binding_Sampler, 0, 4, allocator)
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
            stage, stage_ok := gles_stage_from_name(fields[1])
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
            group, g_ok := gles_parse_uint_token(fields[1])
            binding, b_ok := gles_parse_uint_token(fields[2])
            if !g_ok || !b_ok {
                gpu_report_validation_error(
                    device,
                    "invalid binding index in GLSL ES block sidecar",
                    loc,
                )
                valid = false
                break
            }
            append(&blocks, Gles_Shader_Binding_Block {
                group     = group,
                binding   = binding,
                glsl_name = strings.clone(fields[3], allocator),
            })
        // `sampler <tex_group> <tex_binding> <samp_group|-> <samp_binding|->`
        // `<glsl_name>`: sampled texture and its optional sampler binding.
        case "sampler":
            if len(fields) != 6 {
                gpu_report_validation_error(
                    device,
                    "invalid 'sampler' line in GLSL ES binding sidecar",
                    loc,
                )
                valid = false
                break
            }
            tg, tg_ok := gles_parse_uint_token(fields[1])
            tb, tb_ok := gles_parse_uint_token(fields[2])
            if !tg_ok || !tb_ok {
                gpu_report_validation_error(
                    device,
                    "invalid texture binding in GLSL ES sampler sidecar",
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
                sg, sg_ok = gles_parse_uint_token(fields[3])
                sb, sb_ok = gles_parse_uint_token(fields[4])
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
            append(&samplers, Gles_Shader_Binding_Sampler {
                texture_group   = tg,
                texture_binding = tb,
                has_sampler     = has_sampler,
                sampler_group   = sg,
                sampler_binding = sb,
                glsl_name       = strings.clone(fields[5], allocator),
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
        for entry in samplers {
            if entry.glsl_name != "" {
                delete(entry.glsl_name, allocator)
            }
        }
        delete(blocks)
        delete(samplers)
        gles_free_shader_bindings(&out, allocator)
        return {}, false
    }
    // Publish the parsed metadata and detach the local arrays.
    out.has_metadata = true
    out.stage = expected_stage
    out.blocks = blocks[:]
    out.samplers = samplers[:]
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
gles_inject_defines :: proc(source: string, defines: []Shader_Define) -> string {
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
gles_compile_shader_source_with_defines :: proc(
    device: Device,
    source: string,
    stage: Shader_Stage,
    defines: []Shader_Define,
    loc := #caller_location,
) -> gl.Shader {
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    // Inject defines and create the native shader object.
    source_text := gles_inject_defines(source, defines)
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
gles_compile_multiview_vertex_shader :: proc(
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
    source_text := gles_inject_defines(source, defines[:])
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
    return gles_compile_shader_source_with_defines(device, source_text, .Vertex, nil, loc)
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
@(private = "file")
gles_compile_variant_into :: proc(
    device: Device,
    shader_text: string,
    bindings_text: string,
    stage: Shader_Stage,
    defines: []Shader_Define,
    allocator: runtime.Allocator,
    variants: ^[dynamic]Gles_Shader_Variant,
    messages: ^[dynamic]Compilation_Message,
    loc := #caller_location,
) -> bool {
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    // WebGL2 has no compute stage, and the source must not be empty.
    if stage != .Vertex && stage != .Fragment {
        gpu_report_validation_error(
            device,
            "GLES/WebGL backend only supports vertex and fragment shader modules",
            loc,
        )
        return false
    }
    // Parse the sidecar before touching the GL context.
    if len(shader_text) == 0 {
        gpu_report_validation_error(device, "GLSL ES shader source is empty", loc)
        return false
    }

    bindings, bindings_ok := gles_parse_glsl_bindings(device, bindings_text, stage, allocator, loc)
    if !bindings_ok {
        return false
    }

    // Compile the source for the requested stage.
    source_text := gles_inject_defines(shader_text, defines)
    target: u32 = gl.VERTEX_SHADER if stage == .Vertex else gl.FRAGMENT_SHADER
    shader := gl.create_shader(target)
    if shader == 0 {
        gles_free_shader_bindings(&bindings, allocator)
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
        gles_free_shader_bindings(&bindings, allocator)
        return false
    }

    // Append the compiled variant and record any info-only log output.
    append(variants, Gles_Shader_Variant {
        shader   = shader,
        stage    = stage,
        bindings = bindings,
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
gles_compile_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    device_impl := gles_device_get_impl(device, loc)
    // Variant and message lists use the device allocator.
    variants: [dynamic]Gles_Shader_Variant
    variants.allocator = device_impl.allocator
    messages: [dynamic]Compilation_Message
    messages.allocator = device_impl.allocator

    ok := false
    // Pick the compilation path from the descriptor's source language.
    #partial switch src in descriptor.source {
    case Shader_Source_GLSL:
        ok = gles_compile_variant_into(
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
    // WGSL: lower every render entry point to GLSL ES, then compile it.
    case Shader_Source_WGSL:
        entries, compile_error := wgsl_compile_to_glsl_entries(src.code, device_impl.allocator)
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
        ok = true
        for entry in entries {
            if !gles_compile_variant_into(
                device,
                entry.source,
                entry.bindings,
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
        gles_free_shader_variants(variants[:], device_impl.allocator)
        gles_free_compilation_messages(messages[:], device_impl.allocator)
        return {}
    }

    // Publish the module and take ownership of the variant storage.
    impl, handle := add_impl(&device_impl.shader_modules, Gles_Shader_Module_Impl {
        base = _Shader_Module_Impl{device = device},
        handle = {},
        variants = variants[:],
        messages = messages[:],
    })
    if impl == nil {
        gles_free_shader_variants(variants[:], device_impl.allocator)
        gles_free_compilation_messages(messages[:], device_impl.allocator)
        return {}
    }
    impl.handle = handle
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Shader_Module, device, handle)
}

/*
Compiles a WebGL2 shader module for the public creation path.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Public shader-module descriptor.

Returns:

- A new `Shader_Module` handle, or `{}` on failure.
*/
gles_create_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    return gles_compile_shader_module(device, descriptor, loc)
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
gles_create_shader_module_trusted :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    runtime_checks: Shader_Runtime_Checks,
    loc := #caller_location,
) -> Shader_Module {
    // WebGL2 compiles the same shader regardless of the requested checks.
    _ = runtime_checks
    return gles_compile_shader_module(device, descriptor, loc)
}

/*
Rejects SPIR-V shader modules on the WebGL2 backend.

Inputs:

- `device`: Device used to report the validation error.
- `descriptor`: Ignored SPIR-V descriptor.

Returns:

- `{}`; SPIR-V modules cannot be consumed by WebGL2.
*/
gles_create_shader_module_spirv :: proc(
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
gles_shader_module_get_compilation_info :: proc(
    shader_module: Shader_Module,
    callback_info: Compilation_Info_Callback_Info,
    loc := #caller_location,
) -> Future {
    impl := gles_shader_module_get_impl(shader_module, loc)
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
gles_shader_module_get_label :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the module implementation.
    return gles_shader_module_get_impl(shader_module, loc).label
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
gles_shader_module_set_label :: proc(
    shader_module: Shader_Module,
    label: string,
    loc := #caller_location,
) {
    impl := gles_shader_module_get_impl(shader_module, loc)
    // Resolve the allocator that owns the label text.
    device_impl := gles_device_get_impl(impl.device, loc)
    // Free the old label and clone the replacement.
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the shader module's reference count.

Inputs:

- `shader_module`: Module to retain.
*/
gles_shader_module_add_ref :: proc(shader_module: Shader_Module, loc := #caller_location) {
    // Retain the module implementation.
    impl := gles_shader_module_get_impl(shader_module, loc)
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
gles_shader_module_release :: proc(shader_module: Shader_Module, loc := #caller_location) {
    if shader_module == {} {
        return
    }
    device_impl := gles_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(Gles_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Last reference: free variants, GL shaders, messages, label, entry.
        context.allocator = device_impl.allocator
        gles_free_shader_variants(impl.variants, device_impl.allocator, !impl.destroyed)
        impl.variants = nil
        gles_free_compilation_messages(impl.messages, device_impl.allocator)
        impl.messages = nil
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.shader_modules, impl.handle)
    }
}
