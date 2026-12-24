package main

import "core:flags"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

import glsl "../../back/glsl"
import hlsl "../../back/hlsl"
import spirv "../../back/spirv"
import diag "../../diag"
import features "../../features"
import lower "../../lower"
import valid "../../valid"
import wgsl "../../wgsl"

Options :: struct {
    check:          bool `usage:"Check shaders: parse, lower and validate (default behaviour)."`,
    c:              bool `args:"short=c,hidden" usage:"Alias for --check."`,
    spirv:          bool `usage:"Compile shaders to SPIR-V binaries (.spv)."`,
    glsl:           bool `usage:"Compile shaders to GLSL ES 3.00 (.glsl and .glsl.bindings)."`,
    hlsl:           bool `usage:"Compile shaders to HLSL (.hlsl and .bindings)."`,
    shader_model:   string `args:"name=shader-model" usage:"HLSL shader model (default 5_0)."`,
    compiler:       string `args:"name=compiler" usage:"HLSL compiler target: fxc (default), dxc_2018, dxc_2021."`,
    binding_spaces: bool `args:"name=binding-spaces" usage:"Emit D3D12-style HLSL register spaces per bind group."`,
    entry:          string `args:"name=entry" usage:"Entry point to compile (default: all entry points)."`,
    o:              string `args:"name=o" usage:"Output path for generated shader (single output only)."`,
    overflow:       [dynamic]string `usage:"WGSL source files to check or compile."`,
}

@(private = "file")
print_diagnostics :: proc(src, path: string, diagnostics: []diag.Diagnostic) {
    sb := strings.builder_make()
    defer strings.builder_destroy(&sb)
    for message, i in diagnostics {
        diag.write_diagnostic(&sb, src, path, message)
        if i >= 19 && len(diagnostics) > 20 {
            remaining := len(diagnostics) - 20
            fmt.sbprintf(&sb, "  ... %d more diagnostics not shown\n", remaining)
            break
        }
    }
    fmt.print(strings.to_string(sb))
}

@(private = "file")
features_from_unit :: proc(unit: ^wgsl.Translation_Unit) -> valid.Features {
    return features.from_unit(unit)
}


@(private = "file")
check_file :: proc(path: string) -> bool {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        fmt.eprintf("wgslc: failed to read '%s'\n", path)
        return false
    }
    defer delete(data, context.allocator)

    src := string(data)
    parsed := wgsl.parse(src)
    defer wgsl.parse_result_destroy(&parsed)
    if len(parsed.diagnostics) > 0 {
        print_diagnostics(src, path, parsed.diagnostics)
    }
    if !wgsl.parse_ok(&parsed) {
        return false
    }

    lowered := lower.lower(parsed.unit, src)
    defer lower.result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        print_diagnostics(src, path, lowered.diagnostics)
        return false
    }

    options := valid.Options {
        features = features_from_unit(parsed.unit),
    }
    checked := valid.validate(lowered.module, options)
    defer valid.result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        print_diagnostics(src, path, checked.diagnostics[:])
        return valid.result_ok(&checked)
    }
    return true
}

@(private = "file")
default_spirv_path :: proc(path: string) -> string {
    slash := -1
    for i := len(path) - 1; i >= 0; i -= 1 {
        if path[i] == '/' || path[i] == '\\' {
            slash = i
            break
        }
    }
    dot := -1
    for i := len(path) - 1; i > slash; i -= 1 {
        if path[i] == '.' {
            dot = i
            break
        }
    }
    end := dot > slash ? dot : len(path)
    return strings.concatenate({path[:end], ".spv"})
}

@(private = "file")
write_spirv_file :: proc(path: string, words: []u32) -> bool {
    bytes := make([]u8, len(words) * 4, context.temp_allocator)
    for w, i in words {
        bytes[i * 4 + 0] = u8(w)
        bytes[i * 4 + 1] = u8(w >> 8)
        bytes[i * 4 + 2] = u8(w >> 16)
        bytes[i * 4 + 3] = u8(w >> 24)
    }
    if err := os.write_entire_file(path, bytes); err != nil {
        fmt.eprintf("wgslc: failed to write '%s': %v\n", path, err)
        return false
    }
    return true
}

@(private = "file")
compile_file_spirv :: proc(path: string, explicit_out: string) -> bool {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        fmt.eprintf("wgslc: failed to read '%s'\n", path)
        return false
    }
    defer delete(data, context.allocator)

    src := string(data)
    parsed := wgsl.parse(src)
    defer wgsl.parse_result_destroy(&parsed)
    if len(parsed.diagnostics) > 0 {
        print_diagnostics(src, path, parsed.diagnostics)
    }
    if !wgsl.parse_ok(&parsed) {
        return false
    }

    lowered := lower.lower(parsed.unit, src)
    defer lower.result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        print_diagnostics(src, path, lowered.diagnostics)
        return false
    }

    checked := valid.validate(lowered.module, valid.Options {
        features = features_from_unit(parsed.unit),
    })
    defer valid.result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        print_diagnostics(src, path, checked.diagnostics[:])
        return valid.result_ok(&checked)
    }

    compiled := spirv.compile(lowered.module)
    defer spirv.result_destroy(&compiled)
    if len(compiled.diagnostics) > 0 {
        print_diagnostics(src, path, compiled.diagnostics[:])
    }
    if !spirv.result_ok(&compiled) || len(compiled.words) == 0 {
        return false
    }

    out_path := explicit_out
    owned_out := false
    if len(out_path) == 0 {
        out_path = default_spirv_path(path)
        owned_out = true
    }
    defer if owned_out {
        delete(out_path)
    }
    if !write_spirv_file(out_path, compiled.words) {
        return false
    }
    fmt.printf("%s -> %s\n", path, out_path)
    return true
}

@(private = "file")
default_output_base :: proc(path: string) -> string {
    slash := -1
    for i := len(path) - 1; i >= 0; i -= 1 {
        if path[i] == '/' || path[i] == '\\' {
            slash = i
            break
        }
    }
    dot := -1
    for i := len(path) - 1; i > slash; i -= 1 {
        if path[i] == '.' {
            dot = i
            break
        }
    }
    end := dot > slash ? dot : len(path)
    return path[:end]
}

@(private = "file")
write_glsl_outputs :: proc(path: string, outputs: []glsl.Output, explicit_out: string) -> bool {
    if len(explicit_out) > 0 {
        if len(outputs) != 1 {
            fmt.eprintf(
                "wgslc: -o with --glsl requires exactly one output entry point (got %d); use --entry to select one\n",
                len(outputs),
            )
            return false
        }
        out_path := explicit_out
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

    base := default_output_base(path)
    vertex_outputs := 0
    fragment_outputs := 0
    for output in outputs {
        if output.stage == .Vertex {
            vertex_outputs += 1
        } else {
            fragment_outputs += 1
        }
    }
    for output in outputs {
        suffix := output.stage == .Vertex ? "vert" : "frag"
        count_for_stage := output.stage == .Vertex ? vertex_outputs : fragment_outputs
        out_path: string
        if count_for_stage > 1 {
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

@(private = "file")
compile_file_glsl :: proc(path: string, entry_point: string, explicit_out: string) -> bool {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        fmt.eprintf("wgslc: failed to read '%s'\n", path)
        return false
    }
    defer delete(data, context.allocator)

    src := string(data)
    parsed := wgsl.parse(src)
    defer wgsl.parse_result_destroy(&parsed)
    if len(parsed.diagnostics) > 0 {
        print_diagnostics(src, path, parsed.diagnostics)
    }
    if !wgsl.parse_ok(&parsed) {
        return false
    }

    lowered := lower.lower(parsed.unit, src)
    defer lower.result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        print_diagnostics(src, path, lowered.diagnostics)
        return false
    }

    checked := valid.validate(lowered.module, valid.Options {
        features = features_from_unit(parsed.unit),
    })
    defer valid.result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        print_diagnostics(src, path, checked.diagnostics[:])
        return valid.result_ok(&checked)
    }

    compiled := glsl.compile(lowered.module, glsl.Options{entry_point = entry_point})
    defer glsl.result_destroy(&compiled)
    if len(compiled.diagnostics) > 0 {
        print_diagnostics(src, path, compiled.diagnostics[:])
    }
    if !glsl.result_ok(&compiled) || len(compiled.outputs) == 0 {
        return false
    }
    return write_glsl_outputs(path, compiled.outputs[:], explicit_out)
}

@(private = "file")
parse_compiler :: proc(text: string) -> (hlsl.Compiler, bool) {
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

@(private = "file")
parse_shader_model :: proc(text: string) -> (hlsl.Shader_Model, bool) {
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

@(private = "file")
write_hlsl_outputs :: proc(path: string, outputs: []hlsl.Output, explicit_out: string) -> bool {
    if len(explicit_out) > 0 {
        if len(outputs) != 1 {
            fmt.eprintf(
                "wgslc: -o with --hlsl requires exactly one output entry point (got %d); use --entry to select one\n",
                len(outputs),
            )
            return false
        }
        out_path := explicit_out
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

    base := default_output_base(path)
    stage_counts: [9]int
    for output in outputs {
        stage_counts[int(output.stage)] += 1
    }
    for output in outputs {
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
    parsed := wgsl.parse(src)
    defer wgsl.parse_result_destroy(&parsed)
    if len(parsed.diagnostics) > 0 {
        print_diagnostics(src, path, parsed.diagnostics)
    }
    if !wgsl.parse_ok(&parsed) {
        return false
    }

    lowered := lower.lower(parsed.unit, src)
    defer lower.result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        print_diagnostics(src, path, lowered.diagnostics)
        return false
    }

    checked := valid.validate(lowered.module, valid.Options {
        features = features_from_unit(parsed.unit),
    })
    defer valid.result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        print_diagnostics(src, path, checked.diagnostics[:])
        return valid.result_ok(&checked)
    }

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
    compiled := hlsl.compile(lowered.module, hlsl.Options {
        entry_point    = entry_point,
        shader_model   = model,
        compiler       = compiler,
        binding_spaces = binding_spaces,
    })
    defer hlsl.result_destroy(&compiled)
    if len(compiled.diagnostics) > 0 {
        print_diagnostics(src, path, compiled.diagnostics[:])
    }
    if !hlsl.result_ok(&compiled) || len(compiled.outputs) == 0 {
        return false
    }
    return write_hlsl_outputs(path, compiled.outputs[:], explicit_out)
}

main :: proc() {
    options: Options
    flags.parse_or_exit(&options, os.args, .Unix)
    defer delete(options.overflow)

    if len(options.overflow) == 0 {
        flags.write_usage(os.to_stream(os.stderr), Options, filepath.base(os.args[0]), .Unix)
        fmt.eprintln("wgslc: expected at least one input file")
        os.exit(2)
    }

    glsl_mode := options.glsl
    hlsl_mode := options.hlsl
    spirv_mode := options.spirv || (len(options.o) > 0 && !glsl_mode && !hlsl_mode)
    mode_count := (spirv_mode ? 1 : 0) + (glsl_mode ? 1 : 0) + (hlsl_mode ? 1 : 0)
    if mode_count > 1 {
        fmt.eprintln("wgslc: --spirv, --glsl and --hlsl cannot be combined")
        os.exit(2)
    }
    if options.check && (spirv_mode || glsl_mode || hlsl_mode) {
        fmt.eprintln("wgslc: --check cannot be combined with --spirv, --glsl, --hlsl or -o")
        os.exit(2)
    }
    if len(options.o) > 0 && len(options.overflow) > 1 {
        fmt.eprintln("wgslc: -o requires a single input file")
        os.exit(2)
    }
    if len(options.entry) > 0 && !glsl_mode && !hlsl_mode {
        fmt.eprintln("wgslc: --entry requires --glsl or --hlsl")
        os.exit(2)
    }

    had_errors := false
    for path in options.overflow {
        ok := false
        if glsl_mode {
            ok = compile_file_glsl(path, options.entry, options.o)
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
        } else if !spirv_mode && !glsl_mode && !hlsl_mode && len(options.overflow) == 1 {
            fmt.printf("%s: ok\n", path)
        }
    }

    if had_errors {
        os.exit(1)
    }
}
