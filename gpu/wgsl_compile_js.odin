#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"

import shader "shader"

Wgsl_GLSL_Entry :: struct {
    entry_point: string,
    stage:       Shader_Stage,
    source:      string,
    bindings:    string,
}

@(private = "file")
features_from_wgsl_unit_js :: proc(unit: ^shader.Wgsl_Translation_Unit) -> shader.valid_Features {
    return shader.features_from_unit(unit)
}


@(private = "file")
format_wgsl_glsl_errors :: proc(
    src: string,
    diagnostics: []shader.Diag_Diagnostic,
    fallback: string,
    allocator := context.allocator,
) -> string {
    sb := strings.builder_make(allocator)
    defer strings.builder_destroy(&sb)
    for message in diagnostics {
        if message.severity != .Error {
            continue
        }
        shader.diag_write_diagnostic(&sb, src, "", message)
    }
    if strings.builder_len(sb) == 0 {
        return strings.clone(fallback, allocator)
    }
    return strings.clone(strings.to_string(sb), allocator)
}

free_wgsl_glsl_entries :: proc(entries: []Wgsl_GLSL_Entry, allocator: runtime.Allocator) {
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

// Compiles the render entry points of a WGSL module to GLSL ES 3.00 shader
// variants for the WebGL2 backend. Compute entry points are skipped; a module
// with no vertex or fragment entry points is rejected.
wgsl_compile_to_glsl_entries :: proc(
    src: string,
    allocator := context.allocator,
) -> (
    entries: []Wgsl_GLSL_Entry,
    err: string,
) {
    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if !shader.wgsl_parse_ok(&parsed) {
        return nil, format_wgsl_glsl_errors(
            src,
            parsed.diagnostics,
            "WGSL parse failed",
            allocator,
        )
    }

    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    for message in lowered.diagnostics {
        if message.severity == .Error {
            return nil, format_wgsl_glsl_errors(
                src,
                lowered.diagnostics,
                "WGSL lowering failed",
                allocator,
            )
        }
    }

    checked := shader.valid_module(lowered.module, shader.Valid_Options {
            features = features_from_wgsl_unit_js(parsed.unit),
        })
    defer shader.valid_result_destroy(&checked)
    if !shader.valid_result_ok(&checked) {
        return nil, format_wgsl_glsl_errors(
            src,
            checked.diagnostics[:],
            "WGSL validation failed",
            allocator,
        )
    }

    out: [dynamic]Wgsl_GLSL_Entry
    out.allocator = allocator
    for ep in lowered.module.entry_points {
        if ep.stage == .Compute {
            continue
        }
        compiled := shader.glsl_compile(lowered.module, shader.Glsl_Options{entry_point = ep.name})
        if !shader.glsl_result_ok(&compiled) || len(compiled.outputs) == 0 {
            err_text := format_wgsl_glsl_errors(
                src,
                compiled.diagnostics[:],
                "GLSL ES compilation failed",
                allocator,
            )
            shader.glsl_result_destroy(&compiled)
            for entry in out {
                delete(entry.entry_point, allocator)
                delete(entry.source, allocator)
                delete(entry.bindings, allocator)
            }
            delete(out)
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
                continue
            }
            append(&out, Wgsl_GLSL_Entry {
                entry_point = strings.clone(output.entry_point, allocator),
                stage       = stage,
                source      = strings.clone(output.source, allocator),
                bindings    = strings.clone(output.bindings, allocator),
            })
        }
        shader.glsl_result_destroy(&compiled)
    }

    if len(out) == 0 {
        delete(out)
        return nil, strings.clone(
            "shader has no vertex or fragment entry points supported by the WebGL2 backend",
            allocator,
        )
    }
    return out[:], ""
}
