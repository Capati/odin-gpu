#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"

import shader "shader"

/*
WebGL2 WGSL compiler integration wrappers for JavaScript builds.

Wraps the in-tree parser, lowering, validator and GLSL ES backend to compile a
WGSL module into per-entry GLSL ES 3.00 sources plus their binding sidecars.
Only vertex and fragment entry points are emitted because WebGL2 has no compute
stage. Returned entry lists are caller-owned and freed with
`free_wgsl_glsl_entries`.
*/

/*
One GLSL ES shader variant produced from a WGSL entry point.

Owns its entry-point name, GLSL ES source text and binding sidecar. Free a whole
entry list with `free_wgsl_glsl_entries`.
*/
Wgsl_GLSL_Entry :: struct {
    // Owned WGSL entry-point name.
    entry_point: string,
    // Shader stage of the variant.
    stage:       Shader_Stage,
    // Owned generated GLSL ES source text.
    source:      string,
    // Owned binding sidecar consumed by the GLES/WebGL2 backend.
    bindings:    string,
    // Owned entry-point interface snapshot used for pipeline validation.
    io:          Shader_Entry_Point_Io,
    // Owned keys of statically used overrides that have no default.
    required_overrides: []string,
}

/*
Builds the validator feature set for a parsed WGSL translation unit on JS.

Inputs:

- `unit`: Parsed translation unit whose enable/requires directives are read.

Returns:

- Default language features plus the features requested by the module.
*/
@(private = "file")
features_from_wgsl_unit_js :: proc(unit: ^shader.Wgsl_Translation_Unit) -> shader.valid_Features {
    return shader.features_from_unit(unit)
}

/*
Formats error-severity diagnostics as an owned, human-readable GLSL error.

Inputs:

- `src`: WGSL source used for line excerpts and caret placement.
- `diagnostics`: Compiler diagnostics to format; non-error entries are skipped.
- `fallback`: Text returned when no error diagnostic is present.
- `allocator`: Allocator owning the returned string.

Returns:

- Owned formatted string, cloned from `fallback` when no errors were printed.

Note:

- Free the returned string with `delete(text, allocator)` using the same
  allocator.
*/
@(private = "file")
format_wgsl_glsl_errors :: proc(
    src: string,
    diagnostics: []shader.Diag_Diagnostic,
    fallback: string,
    allocator: runtime.Allocator,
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
Frees a GLSL entry list produced by `wgsl_compile_to_glsl_entries`.

Inputs:

- `entries`: Entry slice to free; nil is ignored.
- `allocator`: Allocator that owns the entries and their strings.

Note:

- Pass the same allocator that was used to compile the entries. The caller's
  slice is not cleared because it is passed by value.
*/
free_wgsl_glsl_entries :: proc(entries: []Wgsl_GLSL_Entry, allocator: runtime.Allocator) {
    // Release each owned string and interface snapshot, then the entry array.
    for &entry in entries {
        if entry.entry_point != "" {
            delete(entry.entry_point, allocator)
        }
        if entry.source != "" {
            delete(entry.source, allocator)
        }
        if entry.bindings != "" {
            delete(entry.bindings, allocator)
        }
        shader_io_entry_destroy(&entry.io, allocator)
        for key in entry.required_overrides {
            delete(key, allocator)
        }
        if entry.required_overrides != nil {
            delete(entry.required_overrides, allocator)
        }
    }
    if entries != nil {
        delete(entries, allocator)
    }
}

/*
Compiles the render entry points of a WGSL module to GLSL variants.

Inputs:

- `src`: WGSL source text, borrowed only for the duration of the call.
- `allocator`: Allocator owning the returned entries and their strings.
- `target`: GLSL dialect and version to emit (defaults to GLSL ES 3.00).
- `constants`: Pipeline-overridable constant values applied to the module
  before emission; empty keeps the declared defaults.
- `entry_point`: When non-empty, only this WGSL entry point is compiled.

Returns:

- `entries`: Owned per-entry GLSL ES variants on success, or nil on failure.
- `err`: Empty string on success, or owned formatted error text on failure.

Note:

- Compute entry points are skipped because WebGL2 has no compute stage; a module
  with no vertex or fragment entry points is rejected. The GLSL ES backend
  rejects unsupported stages and features. Free results with
  `free_wgsl_glsl_entries(entries, allocator)`.
*/
wgsl_compile_to_glsl_entries :: proc(
    src: string,
    allocator: runtime.Allocator,
    target := shader.Glsl_Target.OpenGL_ES_3_0,
    constants: []Constant_Entry = nil,
    entry_point := "",
) -> (
    entries: []Wgsl_GLSL_Entry,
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

    // Parse the source and report parse diagnostics immediately.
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

    // Lower to IR and stop on any lowering error diagnostic.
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

    // Validate the lowered module with its declared language features.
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

    // Apply pipeline-overridable constants before emission so the GLSL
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

    // Overrides without defaults still have to compile for module creation:
    // the reflection above records them as required for pipeline creation, so
    // any pipeline that omits one is rejected before this placeholder variant
    // can be used.
    for &o in lowered.module.overrides {
        if o.init_const == nil && o.init_expr == nil {
            o.init_const = shader.Ir_Const_Zero{}
        }
    }

    // Accumulate compiled variants; compute entry points only compile when the
    // GLSL target supports them, and partial results are freed on failure.
    out: [dynamic]Wgsl_GLSL_Entry
    out.allocator = allocator
    for ep in lowered.module.entry_points {
        if entry_point != "" && ep.name != entry_point {
            continue
        }
        if ep.stage == .Compute && !shader.glsl_target_supports_compute(target) {
            continue
        }
        compiled := shader.glsl_compile(
            lowered.module,
            shader.Glsl_Options{entry_point = ep.name, target = target},
        )
        if !shader.glsl_result_ok(&compiled) || len(compiled.outputs) == 0 {
            err_text := format_wgsl_glsl_errors(
                src,
                compiled.diagnostics[:],
                "GLSL ES compilation failed",
                allocator,
            )
            shader.glsl_result_destroy(&compiled)
            free_wgsl_glsl_entries(out[:], allocator)
            return nil, err_text
        }
        // Clone each output into caller-owned storage; skip stages WebGL2
        // cannot represent instead of mislabelling them as vertex.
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
            }
            append(&out, Wgsl_GLSL_Entry {
                entry_point        = strings.clone(output.entry_point, allocator),
                stage              = stage,
                source             = strings.clone(output.source, allocator),
                bindings           = strings.clone(output.bindings, allocator),
                io                 = io,
                required_overrides = required_overrides[:],
            })
        }
        shader.glsl_result_destroy(&compiled)
    }

    // Reject modules that produced no variant for this GLSL target.
    if len(out) == 0 {
        delete(out)
        return nil, strings.clone(
            "shader has no supported entry points for this GLSL target",
            allocator,
        )
    }
    return out[:], ""
}
