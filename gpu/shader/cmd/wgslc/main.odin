package main

import "core:flags"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

import shader "../.."

/*
Command line front end of the WGSL toolchain.

`wgslc` parses, lowers and validates WGSL sources and can also compile them to
SPIR-V, GLSL or HLSL. Checking is the default mode; `--spirv`, `--glsl`
and `--hlsl` select one of the output languages and `-o` names its output.
Every input is processed on its own, so one broken file does not hide the
diagnostics of the next, and the exit code is 0 when every input succeeded, 1
when any input failed and 2 for a malformed command line.

Diagnostics are formatted with the source excerpt of the offending span through
`shader.diag_write_diagnostic`. The compiler modes write one file per entry
point, or exactly one file when `-o` names it and only one entry point was
compiled.
*/

/*
Options are the flags of `wgslc`.

The `usage` and `args` tags are what `core:flags` prints for `--help`; the
comments below repeat them for the reader of this file. `overflow` collects the
positional arguments, which are the WGSL source files to check or compile.
*/
Options :: struct {
    // Check the inputs without producing any output; this is the default.
    check:          bool `usage:"Check shaders: parse, lower and validate (default behaviour)."`,
    // Short alias for `check`, rejected together with a compile mode.
    c:              bool `args:"short=c,hidden" usage:"Alias for --check."`,
    // Compile to SPIR-V binaries; also implied by `-o` on its own.
    spirv:          bool `usage:"Compile shaders to SPIR-V binaries (.spv)."`,
    // Compile to GLSL sources with a `.bindings` sidecar each.
    glsl:           bool `usage:"Compile shaders to GLSL (.glsl and .glsl.bindings)."`,
    // GLSL dialect and version, parsed by `parse_glsl_target`.
    glsl_target:    string `args:"name=glsl-target" usage:"GLSL target: es_3_0 (default), es_3_1, es_3_2, gl_3_3, gl_4_0, gl_4_1, gl_4_2, gl_4_3, gl_4_4, gl_4_5."`,
    // Compile to HLSL sources with a `.bindings` sidecar each.
    hlsl:           bool `usage:"Compile shaders to HLSL (.hlsl and .bindings)."`,
    // Build a single shader package (.odsp) with selected payloads.
    pkg:            bool `args:"name=package" usage:"Write one shader package (.odsp); --spirv/--dxbc/--hlsl/--glsl select payloads."`,
    // Compile HLSL payloads to DXBC with FXC inside --package mode.
    dxbc:           bool `usage:"Include a DXBC payload compiled with FXC (requires --package)."`,
    // Omit the default WGSL payload from a shader package.
    no_wgsl:        bool `usage:"Omit the WGSL payload from a shader package (requires --package)."`,
    // Omit payloads whose backend cannot compile the shader instead of failing.
    skip_unsupported: bool `usage:"Omit payload backends that cannot compile this shader instead of failing the package."`,
    // Copy DXBC payloads and D3D11 metadata from an existing package.
    reuse_dxbc:     string `args:"name=reuse-dxbc" usage:"Copy DXBC payloads and D3D11 metadata from an existing package instead of running FXC."`,
    // HLSL shader model, parsed by `parse_shader_model`.
    shader_model:   string `args:"name=shader-model" usage:"HLSL shader model (default 5_0)."`,
    // HLSL compiler target, parsed by `parse_compiler`.
    compiler:       string `args:"name=compiler" usage:"HLSL compiler target: fxc (default), dxc_2018, dxc_2021."`,
    // Emit one D3D12 register space per bind group in the HLSL output.
    binding_spaces: bool `args:"name=binding-spaces" usage:"Emit D3D12-style HLSL register spaces per bind group."`,
    // Entry point to compile; empty compiles every entry point.
    entry:          string `args:"name=entry" usage:"Entry point to compile (default: all entry points)."`,
    // Output path; requires a single input file and a single entry point.
    o:              string `args:"name=o" usage:"Output path for generated shader (single output only)."`,
    // Positional arguments: the WGSL files to check or compile.
    overflow:       [dynamic]string `usage:"WGSL source files to check or compile."`,
}

/*
Prints the diagnostics of one file, each with the source excerpt of its span.

The list is capped at the first 20 diagnostics plus a summary line, so a file
with a broken region cannot bury the diagnostics of the rest of the run.
*/
print_diagnostics :: proc(src, path: string, diagnostics: []shader.Diag_Diagnostic) {
    // Format into one buffer so the diagnostics of a file are not interleaved
    // with anything else printed during the run.
    sb := strings.builder_make()
    defer strings.builder_destroy(&sb)
    for message, i in diagnostics {
        shader.diag_write_diagnostic(&sb, src, path, message)
        // Cap the output of a file with many diagnostics and count the rest.
        if i >= 19 && len(diagnostics) > 20 {
            remaining := len(diagnostics) - 20
            fmt.sbprintf(&sb, "  ... %d more diagnostics not shown\n", remaining)
            break
        }
    }
    fmt.print(strings.to_string(sb))
}

/*
Returns the language feature set that the directives of `unit` enable.

This is the bridge between a parsed translation unit and the validator and
compilers, which both take a feature set rather than the unit itself.
*/
features_from_unit :: proc(unit: ^shader.Wgsl_Translation_Unit) -> shader.valid_Features {
    // The validator and the back ends ask for a feature set, so the unit is
    // never passed any further than this call.
    return shader.features_from_unit(unit)
}

/*
Parses, lowers and validates one file, printing the diagnostics of each stage.

Returns true when the file produced no error. A parse or lowering failure stops
the pipeline because the later stages would have no module to work with; a
validation failure is reported and its severity decides the result.
*/
@(private = "file")
check_file :: proc(path: string) -> bool {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        fmt.eprintf("wgslc: failed to read '%s'\n", path)
        return false
    }
    defer delete(data, context.allocator)

    // Parse first: without a translation unit there is nothing to lower.
    src := string(data)
    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if len(parsed.diagnostics) > 0 {
        print_diagnostics(src, path, parsed.diagnostics)
    }
    // A failed parse leaves no unit to lower, so the rest is skipped even when
    // the diagnostics above were only warnings.
    if !shader.wgsl_parse_ok(&parsed) {
        return false
    }

    // Lowering turns the tree into the typed IR the validator walks.
    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        print_diagnostics(src, path, lowered.diagnostics)
        return false
    }

    // Validation checks the module against the features its directives enabled.
    options := shader.Valid_Options {
        features = features_from_unit(parsed.unit),
    }
    checked := shader.valid_module(lowered.module, options)
    defer shader.valid_result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        print_diagnostics(src, path, checked.diagnostics[:])
        // Only a failing rule makes the file fail; warnings still pass.
        return shader.valid_result_ok(&checked)
    }
    return true
}

/*
Finds where the output stem ends before an extension in the last path segment.

Only the last path segment is considered, so a dot in a directory name cannot be
mistaken for the extension separator.
*/
@(private = "file")
output_stem_end :: proc(path: string) -> int {
    // Only the last path segment can hold the extension, so compare the dot
    // against the last separator.
    slash := max(
        strings.last_index_rune(path, '/'),
        strings.last_index_rune(path, '\\'),
    )
    dot := strings.last_index_rune(path, '.')
    return dot > slash ? dot : len(path)
}

/*
Returns the SPIR-V output path of `path`: its stem with an `.spv` suffix.

The result is allocated on the default allocator and owned by the caller.
*/
@(private = "file")
default_spirv_path :: proc(path: string) -> string {
    // The stem ends where the extension starts, so the suffix is appended
    // without any intermediate copy of the path.
    return strings.concatenate({path[:output_stem_end(path)], ".spv"})
}

/*
Writes `words` to `path` as a little-endian SPIR-V binary.

The byte buffer is built on the temporary allocator because it only has to
outlive the write, and the caller keeps ownership of `words`.
*/
@(private = "file")
write_spirv_file :: proc(path: string, words: []u32) -> bool {
    // SPIR-V is a stream of 32-bit words stored in little-endian byte order,
    // so each word is split into four bytes by hand.
    bytes := make([]u8, len(words) * 4, context.temp_allocator)
    for w, i in words {
        bytes[i * 4 + 0] = u8(w)
        bytes[i * 4 + 1] = u8(w >> 8)
        bytes[i * 4 + 2] = u8(w >> 16)
        bytes[i * 4 + 3] = u8(w >> 24)
    }
    // The buffer belongs to the temporary allocator, so a failed write needs
    // nothing more than a diagnostic; the caller stops on the false result.
    if err := os.write_entire_file(path, bytes); err != nil {
        fmt.eprintf("wgslc: failed to write '%s': %v\n", path, err)
        return false
    }
    return true
}

/*
Compiles one file to SPIR-V and writes the binary to `explicit_out`.

An empty `explicit_out` selects the `.spv` path derived from the input; that
path is owned here and released before returning. Returns true only when a
binary was written.
*/
@(private = "file")
compile_file_spirv :: proc(path: string, explicit_out: string) -> bool {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        fmt.eprintf("wgslc: failed to read '%s'\n", path)
        return false
    }
    defer delete(data, context.allocator)

    src := string(data)
    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if len(parsed.diagnostics) > 0 {
        print_diagnostics(src, path, parsed.diagnostics)
    }
    if !shader.wgsl_parse_ok(&parsed) {
        return false
    }

    // Lowering has to succeed before anything can be validated or compiled.
    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        print_diagnostics(src, path, lowered.diagnostics)
        return false
    }

    // Validation runs first so a broken module never reaches the back end.
    checked := shader.valid_module(lowered.module, shader.Valid_Options {
        features = features_from_unit(parsed.unit),
    })
    defer shader.valid_result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        print_diagnostics(src, path, checked.diagnostics[:])
        // Warnings are reported and the compile still goes ahead; only a
        // failing rule ends the run.
        if !shader.valid_result_ok(&checked) {
            return false
        }
    }

    // The back end turns the module into SPIR-V words; its diagnostics are
    // printed even when it also produced a module.
    compiled := shader.spirv_compile(lowered.module)
    defer shader.spirv_result_destroy(&compiled)
    if len(compiled.diagnostics) > 0 {
        print_diagnostics(src, path, compiled.diagnostics[:])
    }
    // An empty word list is not a usable SPIR-V binary, whatever the result
    // flag says.
    if !shader.spirv_result_ok(&compiled) || len(compiled.words) == 0 {
        return false
    }

    // An explicit -o fixes the output name; otherwise derive it from the input.
    out_path := explicit_out
    owned_out := false
    if len(out_path) == 0 {
        out_path = default_spirv_path(path)
        owned_out = true
    }
    // Only the derived name is ours to free; `-o` belongs to the caller's
    // argument list.
    defer if owned_out {
        delete(out_path)
    }
    if !write_spirv_file(out_path, compiled.words) {
        return false
    }
    fmt.printf("%s -> %s\n", path, out_path)
    return true
}

/*
Returns the input path without its extension: the base name of the generated
shader and sidecar files.
*/
default_output_base :: proc(path: string) -> string {
    // The result is a slice of `path`, so the caller must not free it.
    return path[:output_stem_end(path)]
}

/*
Writes the GLSL sources of `outputs` and their binding sidecars.

With `explicit_out` the file name is fixed, which only makes sense for a single
output entry point. Otherwise the name is derived from the input and the stage,
and entry points that share a stage are told apart by their entry point name.
Returns false as soon as one write fails.
*/
@(private = "file")
write_glsl_outputs :: proc(
    path: string,
    outputs: []shader.Glsl_Output,
    explicit_out: string,
) -> bool {
    // A fixed output name only makes sense when a single shader was produced.
    if len(explicit_out) > 0 {
        // More than one entry point would all be written to the same file, so
        // the request is rejected instead of silently keeping the last one.
        if len(outputs) != 1 {
            fmt.eprintf(
                "wgslc: -o with --glsl requires exactly one output entry point " +
                "(got %d); use --entry to select one\n",
                len(outputs),
            )
            return false
        }
        out_path := explicit_out
        // The binding sidecar always sits next to the shader file, whatever it
        // is called.
        bindings_path := strings.concatenate({out_path, ".bindings"})
        defer delete(bindings_path)
        if err := os.write_entire_file(out_path, transmute([]u8)outputs[0].source); err != nil {
            fmt.eprintf("wgslc: failed to write '%s': %v\n", out_path, err)
            return false
        }
        if err := os.write_entire_file(bindings_path, transmute([]u8)outputs[0].bindings);
           err != nil {
            fmt.eprintf("wgslc: failed to write '%s': %v\n", bindings_path, err)
            return false
        }
        fmt.printf("%s -> %s\n", path, out_path)
        return true
    }

    // Count the outputs per stage: two shaders of one stage would collide, so
    // their names have to include the entry point.
    base := default_output_base(path)
    stage_counts: [9]int
    for output in outputs {
        stage_counts[int(output.stage)] += 1
    }
    // The GLSL back end emits vertex, fragment and compute variants; unknown
    // stages are skipped instead of being misnamed.
    for output in outputs {
        suffix: string
        #partial switch output.stage {
        case .Vertex:
            suffix = "vert"
        case .Fragment:
            suffix = "frag"
        case .Compute:
            suffix = "comp"
        case:
            continue
        }
        count_for_stage := stage_counts[int(output.stage)]
        out_path: string
        if count_for_stage > 1 {
            // The entry point name joins the stage suffix so the files of one
            // stage do not overwrite each other.
            out_path = fmt.aprintf(
                "%s.%s.%s.glsl",
                base,
                output.entry_point,
                suffix,
                allocator = context.temp_allocator,
            )
        } else {
            out_path = fmt.aprintf("%s.%s.glsl", base, suffix, allocator = context.temp_allocator)
        }
        // Both derived names live on the temporary allocator and are dropped
        // when the process moves on to the next output.
        bindings_path := strings.concatenate({out_path, ".bindings"}, context.temp_allocator)
        if err := os.write_entire_file(out_path, transmute([]u8)output.source); err != nil {
            fmt.eprintf("wgslc: failed to write '%s': %v\n", out_path, err)
            return false
        }
        if err := os.write_entire_file(bindings_path, transmute([]u8)output.bindings); err != nil {
            fmt.eprintf("wgslc: failed to write '%s': %v\n", bindings_path, err)
            return false
        }
        fmt.printf("%s -> %s\n", path, out_path)
    }
    return true
}

/*
Compiles one file to GLSL and writes the sources and sidecars.

A non-empty `entry_point` selects a single entry point; `target` selects the
GLSL dialect and version. The front end is the same as in `check_file`: parse,
lower, validate, and only then compile, with the first failing stage ending the
run.
*/
@(private = "file")
compile_file_glsl :: proc(
    path: string,
    entry_point: string,
    explicit_out: string,
    target: shader.Glsl_Target,
) -> bool {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        fmt.eprintf("wgslc: failed to read '%s'\n", path)
        return false
    }
    defer delete(data, context.allocator)

    src := string(data)
    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if len(parsed.diagnostics) > 0 {
        print_diagnostics(src, path, parsed.diagnostics)
    }
    if !shader.wgsl_parse_ok(&parsed) {
        return false
    }

    // Lowering builds the IR the back end emits from.
    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        print_diagnostics(src, path, lowered.diagnostics)
        return false
    }

    // A module that fails validation is never handed to the GLSL back end.
    checked := shader.valid_module(lowered.module, shader.Valid_Options {
        features = features_from_unit(parsed.unit),
    })
    defer shader.valid_result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        print_diagnostics(src, path, checked.diagnostics[:])
        // Warnings are reported and the compile still goes ahead; only a
        // failing rule ends the run.
        if !shader.valid_result_ok(&checked) {
            return false
        }
    }

    // The front end is the same as in `check_file`; only the back end differs.
    compiled := shader.glsl_compile(
        lowered.module,
        shader.Glsl_Options{entry_point = entry_point, target = target},
    )
    defer shader.glsl_result_destroy(&compiled)
    if len(compiled.diagnostics) > 0 {
        print_diagnostics(src, path, compiled.diagnostics[:])
    }
    // No output entry point means there is nothing to write to disk.
    if !shader.glsl_result_ok(&compiled) || len(compiled.outputs) == 0 {
        return false
    }
    return write_glsl_outputs(path, compiled.outputs[:], explicit_out)
}

/*
Maps a `--glsl-target` word to a GLSL dialect and version.

An empty word and `es_3_0` select GLSL ES 3.00. `ok` is false for an unknown
name, which the caller reports instead of compiling for the wrong dialect.
*/
@(private = "file")
parse_glsl_target :: proc(text: string) -> (shader.Glsl_Target, bool) {
    switch text {
    case "", "es_3_0":
        return .OpenGL_ES_3_0, true
    case "es_3_1":
        return .OpenGL_ES_3_1, true
    case "es_3_2":
        return .OpenGL_ES_3_2, true
    case "gl_3_3":
        return .OpenGL_3_3, true
    case "gl_4_0":
        return .OpenGL_4_0, true
    case "gl_4_1":
        return .OpenGL_4_1, true
    case "gl_4_2":
        return .OpenGL_4_2, true
    case "gl_4_3":
        return .OpenGL_4_3, true
    case "gl_4_4":
        return .OpenGL_4_4, true
    case "gl_4_5":
        return .OpenGL_4_5, true
    }
    return .OpenGL_ES_3_0, false
}

/*
Maps a `--compiler` word to an HLSL compiler target.

An empty word selects FXC. `ok` is false for an unknown name, which the caller
reports instead of compiling for the wrong backend.
*/
@(private = "file")
parse_compiler :: proc(text: string) -> (shader.Hlsl_Compiler, bool) {
    // Both spellings of each DXC year are accepted, and a bare `dxc` means the
    // newest supported one.
    switch text {
    case "", "fxc", "FXC":
        return .Fxc, true
    case "dxc_2018", "dxc-2018":
        return .Dxc_2018, true
    case "dxc", "dxc_2021", "dxc-2021":
        return .Dxc_2021, true
    }
    return .Fxc, false
}

/*
Maps a `--shader-model` word to an HLSL shader model.

An empty word and the stage-qualified `vs_5_0`-style spellings select 5.0.
`ok` is false for an unknown name.
*/
@(private = "file")
parse_shader_model :: proc(text: string) -> (shader.Hlsl_Shader_Model, bool) {
    // An empty word defaults to 5.0, which is also the only model with
    // stage-qualified profile names.
    switch text {
    case "", "5_0", "vs_5_0", "ps_5_0", "cs_5_0":
        return .V5_0, true
    case "5_1":
        return .V5_1, true
    case "6_0":
        return .V6_0, true
    case "6_1":
        return .V6_1, true
    case "6_2":
        return .V6_2, true
    case "6_3":
        return .V6_3, true
    case "6_4":
        return .V6_4, true
    case "6_5":
        return .V6_5, true
    case "6_6":
        return .V6_6, true
    case "6_7":
        return .V6_7, true
    case "6_8":
        return .V6_8, true
    case "6_9":
        return .V6_9, true
    }
    return .V5_0, false
}

/*
Writes the HLSL sources of `outputs` and their binding sidecars.

The naming rules match `write_glsl_outputs`, except that every stage has its own
suffix (`vert`, `frag`, `comp`, `task`, `mesh` and the ray tracing stages), so
only entry points of the same stage need their entry point name in the file
name. Returns false as soon as one write fails.
*/
@(private = "file")
write_hlsl_outputs :: proc(
    path: string,
    outputs: []shader.Hlsl_Output,
    explicit_out: string,
) -> bool {
    // A fixed output name only makes sense when a single shader was produced.
    if len(explicit_out) > 0 {
        if len(outputs) != 1 {
            fmt.eprintf(
                "wgslc: -o with --hlsl requires exactly one output entry point " +
                "(got %d); use --entry to select one\n",
                len(outputs),
            )
            return false
        }
        out_path := explicit_out
        // The binding sidecar is always named after the shader file, so `-o`
        // only has to name the shader itself.
        bindings_path := strings.concatenate({out_path, ".bindings"})
        defer delete(bindings_path)
        if err := os.write_entire_file(out_path, transmute([]u8)outputs[0].source); err != nil {
            fmt.eprintf("wgslc: failed to write '%s': %v\n", out_path, err)
            return false
        }
        if err := os.write_entire_file(bindings_path, transmute([]u8)outputs[0].bindings);
           err != nil {
            fmt.eprintf("wgslc: failed to write '%s': %v\n", bindings_path, err)
            return false
        }
        fmt.printf("%s -> %s\n", path, out_path)
        return true
    }

    // Every stage has its own suffix, so only entry points of the same stage
    // need their entry point name in the file name.
    base := default_output_base(path)
    // One bucket per `Ir_Shader_Stage` member, indexed by the enum value itself,
    // so a new stage has to be given a suffix in the switch below as well.
    stage_counts: [9]int
    for output in outputs {
        stage_counts[int(output.stage)] += 1
    }
    for output in outputs {
        // The suffix decides the file extension; `count_for_stage` decides
        // whether the entry point name has to join it.
        suffix := "vert"
        count_for_stage := stage_counts[int(output.stage)]
        switch output.stage {
        case .Vertex:
            suffix = "vert"
        case .Fragment:
            suffix = "frag"
        case .Compute:
            suffix = "comp"
        case .Task:
            suffix = "task"
        case .Mesh:
            suffix = "mesh"
        case .Ray_Generation:
            suffix = "rgen"
        case .Miss:
            suffix = "rmiss"
        case .Any_Hit:
            suffix = "rahit"
        case .Closest_Hit:
            suffix = "rchit"
        }
        out_path: string
        if count_for_stage > 1 {
            out_path = fmt.aprintf(
                "%s.%s.%s.hlsl",
                base,
                output.entry_point,
                suffix,
                allocator = context.temp_allocator,
            )
        } else {
            out_path = fmt.aprintf("%s.%s.hlsl", base, suffix, allocator = context.temp_allocator)
        }
        bindings_path := strings.concatenate({out_path, ".bindings"}, context.temp_allocator)
        if err := os.write_entire_file(out_path, transmute([]u8)output.source); err != nil {
            fmt.eprintf("wgslc: failed to write '%s': %v\n", out_path, err)
            return false
        }
        if err := os.write_entire_file(bindings_path, transmute([]u8)output.bindings); err != nil {
            fmt.eprintf("wgslc: failed to write '%s': %v\n", bindings_path, err)
            return false
        }
        fmt.printf("%s -> %s\n", path, out_path)
    }
    return true
}

/*
Compiles one file to HLSL and writes the sources and sidecars.

A non-empty `entry_point` selects a single entry point. The shader model,
compiler target and binding space options are forwarded to the HLSL backend; an
unknown shader model or compiler name is reported before anything is compiled.
*/
@(private = "file")
compile_file_hlsl :: proc(
    path: string,
    entry_point: string,
    explicit_out: string,
    model_text: string,
    compiler_text: string,
    binding_spaces: bool,
) -> bool {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        fmt.eprintf("wgslc: failed to read '%s'\n", path)
        return false
    }
    defer delete(data, context.allocator)

    src := string(data)
    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if len(parsed.diagnostics) > 0 {
        print_diagnostics(src, path, parsed.diagnostics)
    }
    if !shader.wgsl_parse_ok(&parsed) {
        return false
    }

    // Lowering builds the IR the HLSL back end emits from.
    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        print_diagnostics(src, path, lowered.diagnostics)
        return false
    }

    // A module that fails validation is never handed to the HLSL back end.
    checked := shader.valid_module(lowered.module, shader.Valid_Options {
        features = features_from_unit(parsed.unit),
    })
    defer shader.valid_result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        print_diagnostics(src, path, checked.diagnostics[:])
        // Warnings are reported and the compile still goes ahead; only a
        // failing rule ends the run.
        if !shader.valid_result_ok(&checked) {
            return false
        }
    }

    // Reject an unknown shader model or compiler before compiling anything.
    model, model_ok := parse_shader_model(model_text)
    if !model_ok {
        fmt.eprintf("wgslc: unknown HLSL shader model '%s'\n", model_text)
        return false
    }
    compiler, compiler_ok := parse_compiler(compiler_text)
    if !compiler_ok {
        fmt.eprintf("wgslc: unknown HLSL compiler '%s'\n", compiler_text)
        return false
    }
    // The parsed model and compiler target are what the back end keys its
    // profile names and register layout off.
    compiled := shader.hlsl_compile(lowered.module, shader.Hlsl_Options {
        entry_point    = entry_point,
        shader_model   = model,
        compiler       = compiler,
        binding_spaces = binding_spaces,
    })
    defer shader.hlsl_result_destroy(&compiled)
    if len(compiled.diagnostics) > 0 {
        print_diagnostics(src, path, compiled.diagnostics[:])
    }
    // No output entry point means there is nothing to write to disk.
    if !shader.hlsl_result_ok(&compiled) || len(compiled.outputs) == 0 {
        return false
    }
    return write_hlsl_outputs(path, compiled.outputs[:], explicit_out)
}

/*
Runs the command line: parse the flags, reject contradictory combinations and
then process every input file.

Usage errors exit with 2 before any file is touched, a failed input makes the
process exit with 1 after every input has been tried, and a single successful
check prints `<path>: ok`.
*/
main :: proc() {
    // Usage errors are reported before any file is read.
    options: Options
    flags.parse_or_exit(&options, os.args, .Unix)
    defer delete(options.overflow)

    if len(options.overflow) == 0 {
        // The usage text goes to stderr so it cannot be mistaken for the
        // diagnostics of a file.
        flags.write_usage(os.to_stream(os.stderr), Options, filepath.base(os.args[0]), .Unix)
        fmt.eprintln("wgslc: expected at least one input file")
        os.exit(2)
    }

    // `-o` on its own means SPIR-V, which is the only mode that takes a single
    // output file for the whole module.
    package_mode := options.pkg
    glsl_mode := options.glsl
    hlsl_mode := options.hlsl
    spirv_mode := options.spirv ||
        (!package_mode && len(options.o) > 0 && !glsl_mode && !hlsl_mode)
    // Checking is the default mode, so `-c` has to conflict with a compile mode
    // exactly like `--check` does.
    check_mode := options.check || options.c

    if package_mode {
        if check_mode {
            fmt.eprintln("wgslc: --package cannot be combined with --check")
            os.exit(2)
        }
        if len(options.entry) > 0 {
            fmt.eprintln("wgslc: --entry is not supported with --package")
            os.exit(2)
        }
        if len(options.reuse_dxbc) > 0 && options.dxbc {
            fmt.eprintln("wgslc: --dxbc and --reuse-dxbc cannot be combined")
            os.exit(2)
        }
        if len(options.shader_model) > 0 || len(options.compiler) > 0 || options.binding_spaces {
            fmt.eprintln(
                "wgslc: --package uses fixed D3D11 HLSL settings (FXC, shader model 5_0, flat registers); " +
                "remove --shader-model, --compiler or --binding-spaces",
            )
            os.exit(2)
        }
        if len(options.o) > 0 && len(options.overflow) > 1 {
            fmt.eprintln("wgslc: -o requires a single input file")
            os.exit(2)
        }
    } else {
        if options.dxbc {
            fmt.eprintln("wgslc: --dxbc requires --package")
            os.exit(2)
        }
        if options.no_wgsl {
            fmt.eprintln("wgslc: --no-wgsl requires --package")
            os.exit(2)
        }
        if len(options.reuse_dxbc) > 0 {
            fmt.eprintln("wgslc: --reuse-dxbc requires --package")
            os.exit(2)
        }
        if options.skip_unsupported {
            fmt.eprintln("wgslc: --skip-unsupported requires --package")
            os.exit(2)
        }
        mode_count := (spirv_mode ? 1 : 0) + (glsl_mode ? 1 : 0) + (hlsl_mode ? 1 : 0)
        if mode_count > 1 {
            fmt.eprintln("wgslc: --spirv, --glsl and --hlsl cannot be combined")
            os.exit(2)
        }
        if check_mode && (spirv_mode || glsl_mode || hlsl_mode) {
            fmt.eprintln("wgslc: --check cannot be combined with --spirv, --glsl, --hlsl or -o")
            os.exit(2)
        }
        // A single `-o` file cannot hold the outputs of several inputs, and the
        // entry point option only exists in the two back ends that emit one file
        // per entry point.
        if len(options.o) > 0 && len(options.overflow) > 1 {
            fmt.eprintln("wgslc: -o requires a single input file")
            os.exit(2)
        }
        if len(options.entry) > 0 && !glsl_mode && !hlsl_mode {
            fmt.eprintln("wgslc: --entry requires --glsl or --hlsl")
            os.exit(2)
        }
    }
    // Resolve the GLSL target once before touching any input file.
    glsl_target := shader.Glsl_Target.OpenGL_ES_3_0
    if glsl_mode && len(options.glsl_target) > 0 {
        target_ok: bool
        glsl_target, target_ok = parse_glsl_target(options.glsl_target)
        if !target_ok {
            fmt.eprintf("wgslc: unknown GLSL target '%s'\n", options.glsl_target)
            os.exit(2)
        }
    }

    package_options: Package_Options
    if package_mode {
        package_options = Package_Options {
            spirv            = options.spirv,
            dxbc             = options.dxbc,
            hlsl             = options.hlsl,
            glsl             = options.glsl,
            no_wgsl          = options.no_wgsl,
            skip_unsupported = options.skip_unsupported,
            reuse_dxbc_path  = options.reuse_dxbc,
            glsl_target      = glsl_target,
        }
        if !(package_options.spirv || package_options.dxbc || package_options.hlsl || package_options.glsl) {
            package_options.spirv = true
        }
    }

    // Every input is processed, so one broken file does not hide the errors of
    // the next; the first failure still decides the exit code.
    had_errors := false
    for path in options.overflow {
        // Exactly one of the four modes runs for a file; the mode flags cannot
        // be combined, so the order of the branches only has to be exhaustive.
        ok := false
        if package_mode {
            ok = build_package_file(path, package_options, options.o)
        } else if glsl_mode {
            ok = compile_file_glsl(path, options.entry, options.o, glsl_target)
        } else if hlsl_mode {
            ok = compile_file_hlsl(
                path,
                options.entry,
                options.o,
                options.shader_model,
                options.compiler,
                options.binding_spaces,
            )
        } else if spirv_mode {
            ok = compile_file_spirv(path, options.o)
        } else {
            ok = check_file(path)
        }
        if !ok {
            had_errors = true
        } else if !package_mode && !spirv_mode && !glsl_mode && !hlsl_mode && len(options.overflow) == 1 {
            // The single-input check is the only mode quiet enough to confirm
            // itself with a line; the compilers already print what they wrote.
            fmt.printf("%s: ok\n", path)
        }
    }

    // Every input has been tried by now, so a failure can end the process.
    if had_errors {
        os.exit(1)
    }
}

