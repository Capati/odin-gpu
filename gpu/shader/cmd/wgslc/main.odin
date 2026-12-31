package main

import "core:flags"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

import shader "../.."

/*
Command line front end of the WGSL toolchain.

`wgslc` parses, lowers and validates WGSL sources, compiles them to standalone
SPIR-V binaries, or writes self-contained shader packages carrying selected
SPIR-V, DXBC, HLSL or GLSL payloads. Checking is the default mode; `--spirv`
compiles a standalone binary, `--package` writes a package and `-o` names the
output. Every input is processed on its own, so one broken file does not hide
the diagnostics of the next, and the exit code is 0 when every input succeeded,
1 when any input failed and 2 for a malformed command line.

Diagnostics are formatted with the source excerpt of the offending span through
`shader.diag_write_diagnostic`.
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
    // Include GLSL payloads in a shader package.
    glsl:           bool `usage:"Include GLSL payloads in a shader package (requires --package)."`,
    // GLSL dialect and version of package payloads, parsed by `parse_glsl_target`.
    glsl_target:    string `args:"name=glsl-target" usage:"GLSL payload target (requires --package): es_3_0 (default), es_3_1, es_3_2, gl_3_3, gl_4_0, gl_4_1, gl_4_2, gl_4_3, gl_4_4, gl_4_5."`,
    // Include HLSL payloads in a shader package.
    hlsl:           bool `usage:"Include HLSL payloads in a shader package (requires --package)."`,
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
package file.
*/
default_output_base :: proc(path: string) -> string {
    // The result is a slice of `path`, so the caller must not free it.
    return path[:output_stem_end(path)]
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

    // `-o` on its own means SPIR-V, which is the only standalone mode that
    // takes a single output file for the whole module.
    package_mode := options.pkg
    spirv_mode := options.spirv || (!package_mode && len(options.o) > 0)
    // Checking is the default mode, so `-c` has to conflict with a compile mode
    // exactly like `--check` does.
    check_mode := options.check || options.c

    if package_mode {
        if check_mode {
            fmt.eprintln("wgslc: --package cannot be combined with --check")
            os.exit(2)
        }
        if len(options.reuse_dxbc) > 0 && options.dxbc {
            fmt.eprintln("wgslc: --dxbc and --reuse-dxbc cannot be combined")
            os.exit(2)
        }
        if len(options.o) > 0 && len(options.overflow) > 1 {
            fmt.eprintln("wgslc: -o requires a single input file")
            os.exit(2)
        }
    } else {
        if options.glsl {
            fmt.eprintln("wgslc: --glsl requires --package")
            os.exit(2)
        }
        if options.hlsl {
            fmt.eprintln("wgslc: --hlsl requires --package")
            os.exit(2)
        }
        if len(options.glsl_target) > 0 {
            fmt.eprintln("wgslc: --glsl-target requires --package")
            os.exit(2)
        }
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
        if check_mode && spirv_mode {
            fmt.eprintln("wgslc: --check cannot be combined with --spirv or -o")
            os.exit(2)
        }
        // A single `-o` file cannot hold the outputs of several inputs.
        if len(options.o) > 0 && len(options.overflow) > 1 {
            fmt.eprintln("wgslc: -o requires a single input file")
            os.exit(2)
        }
    }
    // Resolve the GLSL payload target once before touching any input file.
    glsl_target := shader.Glsl_Target.OpenGL_ES_3_0
    if package_mode && len(options.glsl_target) > 0 {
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
        // Exactly one of the three modes runs for a file; the mode flags cannot
        // be combined, so the order of the branches only has to be exhaustive.
        ok := false
        if package_mode {
            ok = build_package_file(path, package_options, options.o)
        } else if spirv_mode {
            ok = compile_file_spirv(path, options.o)
        } else {
            ok = check_file(path)
        }
        if !ok {
            had_errors = true
        } else if !package_mode && !spirv_mode && len(options.overflow) == 1 {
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

