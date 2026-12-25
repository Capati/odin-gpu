#+build !js
#+vet explicit-allocators
package gpu

import "base:runtime"
import "core:mem"
import "core:strings"

import hlslgen "shader/back/hlsl"
import spirvgen "shader/back/spirv"
import diag "shader/diag"
import features "shader/features"
import ir "shader/ir"
import lower "shader/lower"
import reflect "shader/reflect"
import valid "shader/valid"
import wgsl "shader/wgsl"

// Options for runtime WGSL compilation through `compile_wgsl_module`.
//
// When `device` is non-nil the compiler uses the device's limits and filters
// hardware-dependent language features against the device's enabled features.
Wgsl_Compile_Options :: struct {
    device: Device,
    limits: valid.Limits,
    spirv:  spirvgen.Options,
}

// Result of `compile_wgsl_module`.
//
// `spirv_words` and `reflection` are non-nil on success. `diagnostics` holds
// cloned compiler diagnostics on failure (or warnings, if any). The reflection
// references strings owned by the module, which is kept alive until
// `wgsl_compile_result_destroy`.
Wgsl_Compile_Result :: struct {
    allocator:   mem.Allocator,
    spirv_words: []u32,
    reflection:  ^reflect.Reflection,
    diagnostics: []diag.Diagnostic,
    module:      ^ir.Module,
}

wgsl_compile_result_ok :: proc(result: ^Wgsl_Compile_Result) -> bool {
    return len(result.spirv_words) > 0 && result.reflection != nil
}

wgsl_compile_result_destroy :: proc(result: ^Wgsl_Compile_Result) {
    if result == nil {
        return
    }
    allocator := result.allocator
    if result.reflection != nil {
        reflect.reflection_destroy(result.reflection)
    }
    if result.module != nil {
        ir.module_destroy(result.module)
    }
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
    result^ = {}
}

@(private = "file")
clone_diagnostics :: proc(
    diagnostics: []diag.Diagnostic,
    allocator: mem.Allocator,
) -> []diag.Diagnostic {
    if len(diagnostics) == 0 {
        return nil
    }
    out := make([]diag.Diagnostic, len(diagnostics), allocator)
    for message, i in diagnostics {
        out[i] = message
        if message.message != "" {
            out[i].message = strings.clone(message.message, allocator)
        }
    }
    return out
}

@(private = "file")
features_from_wgsl_unit :: proc(unit: ^wgsl.Translation_Unit) -> valid.Features {
    return features.from_unit(unit)
}

@(private = "file")
filter_features_for_device :: proc(device: Device, f: ^features.Features) {
    if device == {} {
        return
    }
    if !device_has_feature(device, .Shader_F16) {
        f.f16 = false
    }
    if !device_has_feature(device, .Shader_Int64) {
        // i64/u64 atomic min/max requires the 64-bit integer type as well.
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

@(private = "file")
limits_for_device :: proc(device: Device, fallback: valid.Limits) -> valid.Limits {
    if device == {} {
        return fallback
    }
    limits := _device_get_internal_impl(device).limits
    return valid.Limits {
        max_compute_workgroup_size_x          = limits.max_compute_workgroup_size_x,
        max_compute_workgroup_size_y          = limits.max_compute_workgroup_size_y,
        max_compute_workgroup_size_z          = limits.max_compute_workgroup_size_z,
        max_compute_invocations_per_workgroup = limits.max_compute_invocations_per_workgroup,
        max_bind_groups                       = limits.max_bind_groups,
        max_bindings_per_bind_group           = limits.max_bindings_per_bind_group,
    }
}


@(private = "file")
has_error_diagnostic :: proc(diagnostics: []diag.Diagnostic) -> bool {
    for message in diagnostics {
        if message.severity == .Error {
            return true
        }
    }
    return false
}

@(private = "file")
format_wgsl_errors :: proc(
    src: string,
    diagnostics: []diag.Diagnostic,
    allocator: runtime.Allocator,
) -> string {
    return wgsl_compile_format_errors(src, diagnostics, "WGSL compilation failed", allocator)
}

// Formats compiler diagnostics using the current allocator. Returns an owned
// string; free it with `delete` using the same allocator.
wgsl_compile_format_errors :: proc(
    src: string,
    diagnostics: []diag.Diagnostic,
    fallback := "WGSL compilation failed",
    allocator := context.allocator,
) -> string {
    sb := strings.builder_make(allocator)
    defer strings.builder_destroy(&sb)
    for message in diagnostics {
        if message.severity != .Error {
            continue
        }
        diag.write_diagnostic(&sb, src, "", message)
    }
    if strings.builder_len(sb) == 0 {
        return strings.clone(fallback, allocator)
    }
    return strings.clone(strings.to_string(sb), allocator)
}

// Compiles WGSL source to SPIR-V together with runtime reflection.
//
// The result owns the SPIR-V words, reflection data, cloned diagnostics and
// the IR module backing reflection strings. Destroy it with
// `wgsl_compile_result_destroy`.
@(require_results)
compile_wgsl_module :: proc(
    src: string,
    options: Wgsl_Compile_Options = {},
) -> Wgsl_Compile_Result {
    result: Wgsl_Compile_Result
    result.allocator = context.allocator

    parsed := wgsl.parse(src)
    defer wgsl.parse_result_destroy(&parsed)
    if !wgsl.parse_ok(&parsed) {
        result.diagnostics = clone_diagnostics(parsed.diagnostics, result.allocator)
        return result
    }

    lowered := lower.lower(parsed.unit, src)
    defer lower.result_destroy(&lowered)
    if has_error_diagnostic(lowered.diagnostics) {
        result.diagnostics = clone_diagnostics(lowered.diagnostics, result.allocator)
        return result
    }

    compile_features := features.from_unit(parsed.unit)
    if options.device != {} {
        filter_features_for_device(options.device, &compile_features)
    }
    checked := valid.validate(lowered.module, valid.Options {
        features = compile_features,
        limits   = limits_for_device(options.device, options.limits),
    })
    defer valid.result_destroy(&checked)
    if !valid.result_ok(&checked) {
        result.diagnostics = clone_diagnostics(checked.diagnostics[:], result.allocator)
        return result
    }

    compiled := spirvgen.compile(lowered.module, options.spirv)
    defer spirvgen.result_destroy(&compiled)
    if !spirvgen.result_ok(&compiled) || len(compiled.words) == 0 {
        diagnostics := compiled.diagnostics[:]
        if len(diagnostics) == 0 {
            result.diagnostics = make([]diag.Diagnostic, 1, result.allocator)
            result.diagnostics[0] = diag.Diagnostic {
                severity = .Error,
                message  = strings.clone("SPIR-V compilation failed", result.allocator),
            }
        } else {
            result.diagnostics = clone_diagnostics(diagnostics, result.allocator)
        }
        return result
    }

    result.spirv_words = make([]u32, len(compiled.words), result.allocator)
    copy(result.spirv_words, compiled.words)
    result.module = lowered.module
    lowered.module = nil
    result.reflection = reflect.reflect_module(result.module, result.allocator)
    return result
}

// Compiles WGSL source to SPIR-V with the in-tree shader compiler.
//
// The returned words and error string are allocated with the current
// allocator; the caller owns both and frees them with `delete`. On failure
// `words` is nil and `err` contains the formatted compiler diagnostics.
@(require_results)
compile_wgsl_to_spirv :: proc(src: string) -> (words: []u32, err: string) {
    result := compile_wgsl_module(src)
    defer wgsl_compile_result_destroy(&result)
    if !wgsl_compile_result_ok(&result) {
        if len(result.diagnostics) > 0 {
            return nil, format_wgsl_errors(src, result.diagnostics, context.allocator)
        }
        return nil, strings.clone("SPIR-V compilation failed", context.allocator)
    }
    words = make([]u32, len(result.spirv_words), context.allocator)
    copy(words, result.spirv_words)
    return words, ""
}

Wgsl_HLSL_Entry :: struct {
    entry_point: string,
    stage:       Shader_Stage,
    source:      string,
    bindings:    string,
}

free_wgsl_hlsl_entries :: proc(entries: []Wgsl_HLSL_Entry, allocator := context.allocator) {
    for entry in entries {
        if entry.entry_point != "" {
            delete(entry.entry_point, allocator)
        }
        if entry.source != "" {
            delete(entry.source, allocator)
        }
        if entry.bindings != "" {
            delete(entry.bindings, allocator)
        }
    }
    if entries != nil {
        delete(entries, allocator)
    }
}

// Compiles all entry points of a WGSL module to HLSL source variants plus
// their binding sidecars. The caller owns the entries and frees them with
// free_wgsl_hlsl_entries.
wgsl_compile_to_hlsl_entries :: proc(
    src: string,
    uav_slot_count: u32 = 8,
    allocator := context.allocator,
) -> (
    entries: []Wgsl_HLSL_Entry,
    err: string,
) {
    parsed := wgsl.parse(src)
    defer wgsl.parse_result_destroy(&parsed)
    if !wgsl.parse_ok(&parsed) {
        return nil, format_wgsl_errors(src, parsed.diagnostics, allocator)
    }

    lowered := lower.lower(parsed.unit, src)
    defer lower.result_destroy(&lowered)
    if has_error_diagnostic(lowered.diagnostics) {
        return nil, format_wgsl_errors(src, lowered.diagnostics, allocator)
    }

    checked := valid.validate(lowered.module, valid.Options {
        features = features_from_wgsl_unit(parsed.unit),
    })
    defer valid.result_destroy(&checked)
    if !valid.result_ok(&checked) {
        return nil, format_wgsl_errors(src, checked.diagnostics[:], allocator)
    }

    if len(lowered.module.entry_points) == 0 {
        return nil, strings.clone("WGSL module has no entry points", allocator)
    }

    out: [dynamic]Wgsl_HLSL_Entry
    out.allocator = allocator
    for ep in lowered.module.entry_points {
        compiled := hlslgen.compile(lowered.module, hlslgen.Options {
            entry_point    = ep.name,
            shader_model   = .V5_0,
            compiler       = .Fxc,
            uav_slot_count = uav_slot_count,
        })
        if !hlslgen.result_ok(&compiled) || len(compiled.outputs) == 0 {
            err_text := format_wgsl_errors(src, compiled.diagnostics[:], allocator)
            if len(err_text) == 0 || err_text == "WGSL compilation failed" {
                delete(err_text, allocator)
                err_text = strings.clone("HLSL compilation failed", allocator)
            }
            hlslgen.result_destroy(&compiled)
            free_wgsl_hlsl_entries(out[:], allocator)
            return nil, err_text
        }
        for output in compiled.outputs {
            stage: Shader_Stage
            #partial switch output.stage {
            case .Vertex:
                stage = .Vertex
            case .Fragment:
                stage = .Fragment
            case .Compute:
                stage = .Compute
            }
            append(&out, Wgsl_HLSL_Entry {
                entry_point = strings.clone(output.entry_point, allocator),
                stage       = stage,
                source      = strings.clone(output.source, allocator),
                bindings    = strings.clone(output.bindings, allocator),
            })
        }
        hlslgen.result_destroy(&compiled)
    }
    return out[:], ""
}
