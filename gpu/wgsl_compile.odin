#+build !js
#+vet explicit-allocators
package gpu

import "base:runtime"
import "core:mem"
import "core:strings"

import artifact "shader/artifact"
import shader "shader"

/*
Native WGSL compiler integration wrappers.

Wraps the in-tree parser, lowering, validator, SPIR-V/HLSL backends and
reflection extraction for the Vulkan, D3D11 and tooling call sites.
`compile_wgsl_module` produces SPIR-V plus reflection using device-filtered
features and limits, while `wgsl_compile_to_hlsl_entries` emits per-entry HLSL
sources and structured binding metadata for the D3D11 backend. Every owned
result is released with `wgsl_compile_result_destroy` or
`free_wgsl_hlsl_entries`.
*/

/*
Options for runtime WGSL compilation through `compile_wgsl_module`.

When `device` is non-null the compiler uses the device's enabled features to
filter hardware-dependent language features and validates against the device's
limits; `limits` is used only when `device` is empty.
*/
Wgsl_Compile_Options :: struct {
    // Device supplying limits and enabled features, or empty to use `limits`.
    device: Device,
    // Validation limits used when `device` is empty; zero fields use defaults.
    limits: shader.Valid_Limits,
    // SPIR-V generator options (version and device capability switches).
    spirv:  shader.Spirv_Options,
    // Requested pipeline-overridable constants to substitute before validation
    // and SPIR-V emission.
    constants: []shader.Pipeline_Constant,
}

/*
Result of `compile_wgsl_module`.

`spirv_words` and `reflection` are non-nil on success. `diagnostics` holds
cloned compiler diagnostics on failure, and any validation warnings on
success. The result owns the source copy, IR module and reflection, so the
caller may release its WGSL source immediately after compiling; destroy the
result with `wgsl_compile_result_destroy`.
*/
Wgsl_Compile_Result :: struct {
    // Allocator owning every allocation stored in this result.
    allocator:   mem.Allocator,
    // Owned compiled SPIR-V words; empty on failure.
    spirv_words: []u32,
    // Owned reflection data borrowing module and source strings.
    reflection:  ^shader.Reflect_Reflection,
    // Owned cloned diagnostics: errors on failure, warnings on success.
    diagnostics: []shader.Diag_Diagnostic,
    // Owned IR module backing reflection; nil on failure.
    module:      ^shader.Ir_Module,
    // Owned WGSL source copy whose bytes back IR and reflection names.
    source:      string,
}

/*
Reports whether a `compile_wgsl_module` result contains usable output.

Inputs:

- `result`: Compile result to inspect.

Returns:

- `true` when SPIR-V words and reflection data were produced.
*/
wgsl_compile_result_ok :: proc(result: ^Wgsl_Compile_Result) -> bool {
    return len(result.spirv_words) > 0 && result.reflection != nil
}

/*
Frees every allocation owned by a `compile_wgsl_module` result.

Inputs:

- `result`: Result to destroy; nil is ignored.

Note:

- Frees reflection, the IR module, the source copy, SPIR-V words and cloned
  diagnostics, then resets the header to zero so a second destroy is safe.
*/
wgsl_compile_result_destroy :: proc(result: ^Wgsl_Compile_Result) {
    // Ignore nil so callers can destroy conditionally.
    if result == nil {
        return
    }
    allocator := result.allocator
    // Reflection borrows module and source strings, so release it first.
    if result.reflection != nil {
        shader.reflect_destroy(result.reflection)
    }
    if result.module != nil {
        shader.ir_module_destroy(result.module)
    }
    if result.source != "" {
        delete(result.source, allocator)
    }
    // Free the owned SPIR-V words and each cloned diagnostic message.
    if result.spirv_words != nil {
        delete(result.spirv_words, allocator)
    }
    for message in result.diagnostics {
        if message.message != "" {
            delete(message.message, allocator)
        }
    }
    if result.diagnostics != nil {
        delete(result.diagnostics, allocator)
    }
    // Zero the header so destroying it again is a safe no-op.
    result^ = {}
}

/*
Copies compiler diagnostics into result-owned storage.

Inputs:

- `diagnostics`: Source diagnostics to clone; empty input returns nil.
- `allocator`: Allocator for the returned slice and cloned messages.

Returns:

- Owned diagnostic slice with cloned `message` strings, or nil when empty.

Note:

- `code` strings are stable identifiers and `span` values index the source, so
  only each diagnostic's `message` string is cloned.
*/
@(private = "file")
clone_diagnostics :: proc(
    diagnostics: []shader.Diag_Diagnostic,
    allocator: mem.Allocator,
) -> []shader.Diag_Diagnostic {
    if len(diagnostics) == 0 {
        return nil
    }
    // Allocate one slot per diagnostic, then clone the owned message text.
    out := make([]shader.Diag_Diagnostic, len(diagnostics), allocator)
    for message, i in diagnostics {
        out[i] = message
        if message.message != "" {
            out[i].message = strings.clone(message.message, allocator)
        }
    }
    return out
}

/*
Builds the validator feature set for a parsed WGSL translation unit.

Inputs:

- `unit`: Parsed translation unit whose enable/requires directives are read.

Returns:

- Default language features plus the features requested by the module.
*/
@(private = "file")
features_from_wgsl_unit :: proc(unit: ^shader.Wgsl_Translation_Unit) -> shader.valid_Features {
    return shader.features_from_unit(unit)
}

/*
Clears language features that the target device has not enabled.

Inputs:

- `device`: Device whose enabled features gate hardware-dependent features; an
  empty device leaves `f` unchanged.
- `f`: Feature set to filter in place.

Note:

- `atomic_vec2u_min_max` lowers to 64-bit atomics, so it requires both
  `Shader_Int64` and `Shader_Int64_Atomic_Min_Max`.
- On Vulkan, missing `uniform_buffer_standard_layout` support also disables the
  relaxed uniform buffer layout feature.
*/
@(private = "file")
filter_features_for_device :: proc(device: Device, f: ^shader.Features_Features) {
    // An empty device means no filtering (standalone compiler use).
    if device == {} {
        return
    }
    if !device_has_feature(device, .Shader_F16) {
        f.f16 = false
    }
    if !device_has_feature(device, .Shader_Int64) {
        // 64-bit atomics require the 64-bit integer type as well.
        f.int64 = false
        f.atomic_vec2u_min_max = false
    }
    if !device_has_feature(device, .Shader_F64) {
        f.float64 = false
    }
    if !device_has_feature(device, .Clip_Distances) {
        f.clip_distances = false
    }
    if !device_has_feature(device, .Dual_Source_Blending) {
        f.dual_source_blending = false
    }
    if !device_has_feature(device, .Primitive_Index) {
        f.primitive_index = false
    }
    if !device_has_feature(device, .Shader_Per_Vertex) {
        f.per_vertex = false
    }
    if !device_has_feature(device, .Shader_Draw_Index) {
        f.draw_index = false
    }
    if !device_has_feature(device, .Subgroup) &&
       !device_has_feature(device, .Subgroup_Size_Control) {
        f.subgroups = false
        f.subgroup_size_control = false
    }
    if !device_has_feature(device, .Subgroup_Size_Control) {
        f.subgroup_size_control = false
    }
    if !device_has_feature(device, .Shader_Int64_Atomic_Min_Max) {
        f.atomic_vec2u_min_max = false
    }
    if !device_has_feature(device, .Cooperative_Matrix) {
        f.cooperative_matrix = false
    }
    if !device_has_feature(device, .Ray_Query) {
        f.ray_query = false
    }
    if !device_has_feature(device, .Mesh_Shader) {
        f.mesh_shader = false
    }
    if !device_has_feature(device, .Ray_Tracing_Pipelines) {
        f.ray_tracing_pipeline = false
        f.ray_tracing_invocation_reorder = false
    }
    when ODIN_OS != .JS {
        if _device_get_internal_impl(device).backend == .Vulkan {
            vk_impl := vk_device_get_impl(device)
            if !vk_impl.caps.uniform_buffer_standard_layout {
                f.uniform_buffer_standard_layout = false
            }
        }
    }
}

/*
Copies a live device's validation limits, or returns a fallback.

Inputs:

- `device`: Device whose negotiated limits are read; an empty device selects
  `fallback`.
- `fallback`: Limits used when `device` is empty.

Returns:

- Validation limits populated from the device or from `fallback`.

Note:

- Only the limits checked by `shader.validate` are copied; zero values are
  replaced with WebGPU defaults by the validator.
*/
@(private = "file")
limits_for_device :: proc(device: Device, fallback: shader.Valid_Limits) -> shader.Valid_Limits {
    // Empty devices use the caller-provided fallback limits.
    if device == {} {
        return fallback
    }
    // Copy only the limit fields consumed by IR validation.
    limits := _device_get_internal_impl(device).limits
    return shader.Valid_Limits {
        max_compute_workgroup_size_x          = limits.max_compute_workgroup_size_x,
        max_compute_workgroup_size_y          = limits.max_compute_workgroup_size_y,
        max_compute_workgroup_size_z          = limits.max_compute_workgroup_size_z,
        max_compute_invocations_per_workgroup = limits.max_compute_invocations_per_workgroup,
        max_bind_groups                       = limits.max_bind_groups,
        max_bindings_per_bind_group           = limits.max_bindings_per_bind_group,
    }
}

/*
Reports whether a diagnostic list contains at least one error.

Inputs:

- `diagnostics`: Diagnostics to scan.

Returns:

- `true` when any diagnostic has `.Error` severity.
*/
@(private = "file")
has_error_diagnostic :: proc(diagnostics: []shader.Diag_Diagnostic) -> bool {
    for message in diagnostics {
        if message.severity == .Error {
            return true
        }
    }
    return false
}

/*
Formats WGSL diagnostics with the standard WGSL fallback message.

Inputs:

- `src`: WGSL source used to render source excerpts.
- `diagnostics`: Diagnostics to format.
- `allocator`: Allocator for the returned string.

Returns:

- Owned formatted error text, or the fallback when no error is present.

Note:

- The caller owns the returned string and frees it with `delete(..., allocator)`.
*/
@(private = "file")
format_wgsl_errors :: proc(
    src: string,
    diagnostics: []shader.Diag_Diagnostic,
    allocator: runtime.Allocator,
) -> string {
    // Delegate to the public formatter with the WGSL fallback message.
    return wgsl_compile_format_errors(src, diagnostics, allocator)
}

/*
Formats error-severity diagnostics as an owned, human-readable string.

Inputs:

- `src`: WGSL source used for line excerpts and caret placement.
- `diagnostics`: Compiler diagnostics to format; non-error entries are skipped.
- `allocator`: Allocator owning the returned string.
- `fallback`: Text returned when no error diagnostic is present.

Returns:

- Owned formatted string, cloned from `fallback` when no errors were printed.

Note:

- Free the returned string with `delete(text, allocator)` using the same
  allocator.
*/
wgsl_compile_format_errors :: proc(
    src: string,
    diagnostics: []shader.Diag_Diagnostic,
    allocator: runtime.Allocator,
    fallback := "WGSL compilation failed",
) -> string {
    sb := strings.builder_make(allocator)
    defer strings.builder_destroy(&sb)
    // Render each error diagnostic with its source excerpt and caret.
    for message in diagnostics {
        if message.severity != .Error {
            continue
        }
        shader.diag_write_diagnostic(&sb, src, "", message)
    }
    // Fall back to the fixed message when no error was printed.
    if strings.builder_len(sb) == 0 {
        return strings.clone(fallback, allocator)
    }
    return strings.clone(strings.to_string(sb), allocator)
}

/*
Compiles WGSL source to SPIR-V together with runtime reflection.

Inputs:

- `src`: WGSL source text. The result keeps an owned copy for IR/reflection
  names, so the caller may release `src` after this returns.
- `allocator`: Allocator owning the compiled result and its allocations.
- `options`: Device feature/limit filtering and SPIR-V generator options.

Returns:

- Owned compile result. Check it with `wgsl_compile_result_ok` and release it
  with `wgsl_compile_result_destroy`.

Note:

- Runs parse, lower, validate, SPIR-V generation and reflection in order. On
  failure `spirv_words` is empty, `reflection` and `module` are nil and
  `diagnostics` holds cloned diagnostics. Validation warnings are preserved in
  `diagnostics` on success.
*/
@(require_results)
compile_wgsl_module :: proc(
    src: string,
    allocator: runtime.Allocator,
    options: Wgsl_Compile_Options = {},
) -> Wgsl_Compile_Result {
    ta := default_temp_allocator()
    old_allocator := context.allocator
    if allocator != ta {
        context.allocator = allocator
    }
    defer context.allocator = old_allocator
    temp_allocator_push(ta)
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == ta)

    result: Wgsl_Compile_Result
    result.allocator = allocator
    // Own a source copy so IR and reflection name slices outlive the caller's
    // string for the lifetime of the result.
    result.source = strings.clone(src, result.allocator)

    // Parse the source and return cloned diagnostics on syntax errors.
    parsed := shader.wgsl_parse(result.source)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if !shader.wgsl_parse_ok(&parsed) {
        result.diagnostics = clone_diagnostics(parsed.diagnostics, result.allocator)
        return result
    }

    // Lower to IR, cloning diagnostics before the lowering arena is destroyed.
    lowered := shader.lower_module(parsed.unit, result.source)
    defer shader.lower_result_destroy(&lowered)
    if has_error_diagnostic(lowered.diagnostics) {
        result.diagnostics = clone_diagnostics(lowered.diagnostics, result.allocator)
        return result
    }

    // Substitute requested overrides before validation so shaped resources and
    // device limits are checked against the specialized values.
    if len(options.constants) > 0 {
        if _, resolve_err, resolved := shader.resolve_pipeline_constants(
            lowered.module,
            options.constants,
        ); !resolved {
            result.diagnostics = make([]shader.Diag_Diagnostic, 1, result.allocator)
            result.diagnostics[0] = shader.Diag_Diagnostic {
                severity = .Error,
                message  = strings.clone(resolve_err, result.allocator),
            }
            return result
        }
    }

    // Filter device-dependent language features and apply device limits when a
    // device is supplied.
    compile_features := shader.features_from_unit(parsed.unit)
    if options.device != {} {
        filter_features_for_device(options.device, &compile_features)
    }
    checked := shader.valid_module(lowered.module, shader.Valid_Options {
        features = compile_features,
        limits   = limits_for_device(options.device, options.limits),
    })
    defer shader.valid_result_destroy(&checked)
    if !shader.valid_result_ok(&checked) {
        result.diagnostics = clone_diagnostics(checked.diagnostics[:], result.allocator)
        return result
    }

    // Generate SPIR-V, synthesising a diagnostic when the backend reports
    // failure without any message.
    compiled := shader.spirv_compile(lowered.module, options.spirv)
    defer shader.spirv_result_destroy(&compiled)
    if !shader.spirv_result_ok(&compiled) || len(compiled.words) == 0 {
        diagnostics := compiled.diagnostics[:]
        if len(diagnostics) == 0 {
            result.diagnostics = make([]shader.Diag_Diagnostic, 1, result.allocator)
            result.diagnostics[0] = shader.Diag_Diagnostic {
                severity = .Error,
                message  = strings.clone("SPIR-V compilation failed", result.allocator),
            }
        } else {
            result.diagnostics = clone_diagnostics(diagnostics, result.allocator)
        }
        return result
    }

    // Copy the words and move module ownership into the result before
    // extracting reflection from it.
    result.spirv_words = make([]u32, len(compiled.words), result.allocator)
    copy(result.spirv_words, compiled.words)
    result.module = lowered.module
    lowered.module = nil
    result.reflection = shader.reflect_module(result.module, result.allocator)
    // Keep validation warnings on success; failure diagnostics are handled above.
    if len(checked.diagnostics) > 0 {
        result.diagnostics = clone_diagnostics(checked.diagnostics[:], result.allocator)
    }
    return result
}

/*
Compiles WGSL source to SPIR-V with the default compiler options.

Inputs:

- `src`: WGSL source text.
- `allocator`: Allocator owning the returned words and error string.

Returns:

- `words`: Owned SPIR-V words on success, or nil on failure.
- `err`: Empty string on success, or owned formatted diagnostics on failure.

Note:

- Both outputs are allocated with `allocator`; free `words` and `err` with
  `delete`. Internally delegates to `compile_wgsl_module` and destroys the
  result before returning, so no reflection or IR is retained.
*/
@(require_results)
compile_wgsl_to_spirv :: proc(src: string, allocator: runtime.Allocator) -> (words: []u32, err: string) {
    // Compile through the shared result owner and release it after copying.
    result := compile_wgsl_module(src, allocator)
    defer wgsl_compile_result_destroy(&result)
    if !wgsl_compile_result_ok(&result) {
        // Format cloned diagnostics, falling back when none were recorded.
        if len(result.diagnostics) > 0 {
            return nil, format_wgsl_errors(src, result.diagnostics, allocator)
        }
        return nil, strings.clone("SPIR-V compilation failed", allocator)
    }
    // Copy the words out because the result owns the backing array.
    words = make([]u32, len(result.spirv_words), allocator)
    copy(words, result.spirv_words)
    return words, ""
}

/*
One HLSL shader variant produced from a WGSL entry point.

Owns its entry-point name, HLSL source text and structured binding metadata.
Free a whole entry list with `free_wgsl_hlsl_entries`.
*/
Wgsl_HLSL_Entry :: struct {
    // Owned WGSL entry-point name.
    entry_point: string,
    // Shader stage of the variant.
    stage:       Shader_Stage,
    // Owned generated HLSL source text.
    source:      string,
    // Owned structured binding metadata consumed by the D3D11 backend.
    metadata:    artifact.D3D11_Entry_Metadata,
    // Owned entry-point interface snapshot used for pipeline validation.
    io:          Shader_Entry_Point_Io,
    // Owned keys of statically used overrides that have no default.
    required_overrides: []string,
    // Inferred layout bindings when reflection metadata is available.
    inferred_bindings:      []Pipeline_Layout_Inferred_Binding,
    // Rounded immediate data bytes required by this entry point.
    inferred_immediate_size: u32,
    // True when `inferred_bindings` came from reflection metadata.
    has_inferred_layout:    bool,
}

/*
Frees an HLSL entry list produced by `wgsl_compile_to_hlsl_entries`.

Inputs:

- `entries`: Entry slice to free; nil is ignored.
- `allocator`: Allocator that owns the entries and their strings.

Note:

- Pass the same allocator that was used to compile the entries. The caller's
  slice is not cleared because it is passed by value.
*/
free_wgsl_hlsl_entries :: proc(entries: []Wgsl_HLSL_Entry, allocator: runtime.Allocator) {
    // Release each owned string and interface snapshot, then the entry array.
    for &entry in entries {
        if entry.entry_point != "" {
            delete(entry.entry_point, allocator)
        }
        if entry.source != "" {
            delete(entry.source, allocator)
        }
        shader.hlsl_metadata_destroy(entry.metadata, allocator)
        shader_io_entry_destroy(&entry.io, allocator)
        for key in entry.required_overrides {
            delete(key, allocator)
        }
        if entry.required_overrides != nil {
            delete(entry.required_overrides, allocator)
        }
        if entry.inferred_bindings != nil {
            delete(entry.inferred_bindings, allocator)
        }
    }
    if entries != nil {
        delete(entries, allocator)
    }
}

/*
Compiles every entry point of a WGSL module to HLSL plus structured binding
metadata.

Inputs:

- `src`: WGSL source text, borrowed only for the duration of the call.
- `allocator`: Allocator owning the returned entries and their strings.
- `uav_slot_count`: Highest UAV register count available to D3D11; UAVs are
  allocated from the top down. Zero selects the HLSL backend default (8).
- `constants`: Pipeline-overridable constant values applied to the module
  before emission; empty keeps the declared defaults.
- `entry_point`: When non-empty, only this WGSL entry point is compiled.

Returns:

- `entries`: Owned per-entry HLSL variants on success, or nil on failure.
- `err`: Empty string on success, or owned formatted error text on failure.

Note:

- Parses, lowers and validates before compiling each entry individually with
  FXC Shader Model 5.0 flat D3D11 registers. The HLSL backend rejects unsupported
  stages and features. Free results with
  `free_wgsl_hlsl_entries(entries, allocator)`.
*/
wgsl_compile_to_hlsl_entries :: proc(
    src: string,
    allocator: runtime.Allocator,
    uav_slot_count: u32 = 8,
    constants: []Constant_Entry = nil,
    entry_point := "",
) -> (
    entries: []Wgsl_HLSL_Entry,
    err: string,
) {
    ta := default_temp_allocator()
    old_allocator := context.allocator
    if allocator != ta {
        context.allocator = allocator
    }
    defer context.allocator = old_allocator
    temp_allocator_push(ta)
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == ta)

    // Parse, lower and validate the module before generating HLSL.
    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if !shader.wgsl_parse_ok(&parsed) {
        return nil, format_wgsl_errors(src, parsed.diagnostics, allocator)
    }

    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    if has_error_diagnostic(lowered.diagnostics) {
        return nil, format_wgsl_errors(src, lowered.diagnostics, allocator)
    }

    checked := shader.valid_module(lowered.module, shader.Valid_Options {
        features = features_from_wgsl_unit(parsed.unit),
    })
    defer shader.valid_result_destroy(&checked)
    if !shader.valid_result_ok(&checked) {
        return nil, format_wgsl_errors(src, checked.diagnostics[:], allocator)
    }

    // D3D11 needs at least one entry point to create module variants.
    if len(lowered.module.entry_points) == 0 {
        return nil, strings.clone("WGSL module has no entry points", allocator)
    }

    // Apply pipeline-overridable constants before emission so the HLSL
    // backend bakes the per-pipeline values into the generated source.
    if len(constants) > 0 {
        requested := make([]shader.Pipeline_Constant, len(constants), ta)
        for constant, i in constants {
            requested[i] = shader.Pipeline_Constant{key = constant.key, value = constant.value}
        }
        if apply_err, applied := shader.apply_pipeline_constants(lowered.module, requested); !applied {
            return nil, strings.clone(apply_err, allocator)
        }
    }

    // Reflect the module once so every emitted entry carries its stage IO.
    reflection := shader.reflect_module(lowered.module, ta)
    defer shader.reflect_destroy(reflection)

    // Overrides without defaults still have to compile for module creation;
    // reflection above records them as required for pipeline creation.
    shader.pipeline_fill_missing_override_placeholders(lowered.module)

    // Accumulate one entry per compiled output; partial results are freed on
    // any later failure.
    out: [dynamic]Wgsl_HLSL_Entry
    out.allocator = allocator
    for ep in lowered.module.entry_points {
        if entry_point != "" && ep.name != entry_point {
            continue
        }
        compiled := shader.hlsl_compile(lowered.module, shader.Hlsl_Options {
            entry_point    = ep.name,
            shader_model   = .V5_0,
            compiler       = .Fxc,
            uav_slot_count = uav_slot_count,
        })
        if !shader.hlsl_result_ok(&compiled) || len(compiled.outputs) == 0 {
            err_text := format_wgsl_errors(src, compiled.diagnostics[:], allocator)
            if len(err_text) == 0 || err_text == "WGSL compilation failed" {
                delete(err_text, allocator)
                err_text = strings.clone("HLSL compilation failed", allocator)
            }
            shader.hlsl_result_destroy(&compiled)
            free_wgsl_hlsl_entries(out[:], allocator)
            return nil, err_text
        }
        // Clone each output into caller-owned storage; skip stages the D3D11
        // backend cannot represent instead of mislabelling them as vertex.
        for output in compiled.outputs {
            stage: Shader_Stage
            #partial switch output.stage {
            case .Vertex:
                stage = .Vertex
            case .Fragment:
                stage = .Fragment
            case .Compute:
                stage = .Compute
            case:
                continue
            }
            io: Shader_Entry_Point_Io
            required_overrides: [dynamic]string
            required_overrides.allocator = allocator
            inferred_bindings: []Pipeline_Layout_Inferred_Binding
            inferred_immediate_size: u32
            has_inferred_layout := false
            if reflected := shader_io_find_reflected_entry(
                reflection,
                stage,
                output.entry_point,
            ); reflected != nil {
                io = shader_io_entry_from_reflection(lowered.module, reflected^, allocator)
                for override_index in reflected.used_overrides {
                    if int(override_index) >= len(reflection.overrides) {
                        continue
                    }
                    override := reflection.overrides[int(override_index)]
                    if !override.has_default {
                        append(&required_overrides, strings.clone(
                            shader.pipeline_constant_override_key(override),
                            allocator,
                        ))
                    }
                }
                inferred, failed_group, failed_binding, inferred_ok :=
                    pipeline_inferred_stage_from_reflection(
                        reflection,
                        reflected,
                        stage,
                        allocator,
                    )
                _ = failed_group
                _ = failed_binding
                if inferred_ok {
                    inferred_bindings = inferred.bindings
                    inferred_immediate_size = inferred.immediate_size
                    has_inferred_layout = true
                }
            }
            append(&out, Wgsl_HLSL_Entry {
                entry_point             = strings.clone(output.entry_point, allocator),
                stage                   = stage,
                source                  = strings.clone(output.source, allocator),
                metadata                = shader.hlsl_metadata_clone(output.metadata, allocator),
                io                      = io,
                required_overrides      = required_overrides[:],
                inferred_bindings       = inferred_bindings,
                inferred_immediate_size = inferred_immediate_size,
                has_inferred_layout     = has_inferred_layout,
            })
        }
        shader.hlsl_result_destroy(&compiled)
    }
    // Reject an empty result instead of returning a silently useless list.
    if len(out) == 0 {
        delete(out)
        return nil, strings.clone("HLSL compilation produced no shader entries", allocator)
    }
    return out[:], ""
}
