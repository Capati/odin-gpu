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

GLES_GLSL_BINDINGS_HEADER :: "# oda glsl bindings v1"

Gles_Shader_Variant :: struct {
    shader:   gl.Shader,
    stage:    Shader_Stage,
    bindings: Gles_Shader_Bindings,
    source:   string,
}

Gles_Shader_Module_Impl :: struct {
    using base: _Shader_Module_Impl,
    handle:     Gles_Shader_Module_Handle,
    label:      string,
    variants:   []Gles_Shader_Variant,
    messages:   []Compilation_Message,
    destroyed:  bool,
}

@(require_results)
gles_shader_module_find_variant :: proc(
    module: ^Gles_Shader_Module_Impl,
    stage: Shader_Stage,
    entry_point: string,
) -> ^Gles_Shader_Variant {
    for &variant in module.variants {
        if variant.stage != stage {
            continue
        }
        if !variant.bindings.has_metadata || variant.bindings.entry_point == entry_point {
            return &variant
        }
    }
    return nil
}

gles_shader_module_has_stage :: proc(
    module: ^Gles_Shader_Module_Impl,
    stage: Shader_Stage,
) -> bool {
    for variant in module.variants {
        if variant.stage == stage {
            return true
        }
    }
    return false
}

@(require_results)
gles_shader_module_get_impl :: #force_inline proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^Gles_Shader_Module_Impl {
    device_impl := gles_device_get_impl(shader_module.device, loc)
    return get_handle_impl(&device_impl.shader_modules, shader_module.handle, loc)
}

@(require_results)
gles_shader_module_get_internal_impl :: proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^_Shader_Module_Impl {
    if shader_module == {} {
        return nil
    }
    device_impl := gles_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(Gles_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return nil
    }
    return &impl.base
}

@(private = "file")
gles_free_shader_bindings :: proc(bindings: ^Gles_Shader_Bindings, allocator: runtime.Allocator) {
    if bindings.entry_point != "" {
        delete(bindings.entry_point, allocator)
    }
    for block in bindings.blocks {
        if block.glsl_name != "" {
            delete(block.glsl_name, allocator)
        }
    }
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
    bindings^ = {}
}

@(private = "file")
gles_free_compilation_messages :: proc(
    messages: []Compilation_Message,
    allocator: runtime.Allocator,
) {
    for message in messages {
        if message.message != "" {
            delete(message.message, allocator)
        }
    }
    if messages != nil {
        delete(messages, allocator)
    }
}

@(private = "file")
gles_free_shader_variants :: proc(
    variants: []Gles_Shader_Variant,
    allocator: runtime.Allocator,
    delete_shaders := true,
) {
    for &variant in variants {
        if delete_shaders && variant.shader != 0 {
            gl.delete_shader(variant.shader)
        }
        if variant.source != "" {
            delete(variant.source, allocator)
        }
        gles_free_shader_bindings(&variant.bindings, allocator)
    }
    if variants != nil {
        delete(variants, allocator)
    }
}

@(private = "file")
gles_stage_from_name :: proc(name: string) -> (Shader_Stage, bool) {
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

@(private = "file")
gles_parse_uint_token :: proc(tok: string) -> (u32, bool) {
    value, ok := strconv.parse_uint(tok)
    return u32(value), ok
}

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
    out = Gles_Shader_Bindings {
        stage = expected_stage,
    }
    if len(strings.trim_space(text)) == 0 {
        return out, true
    }
    lines := strings.split_lines(text, context.temp_allocator)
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

    blocks := make([dynamic]Gles_Shader_Binding_Block, 0, 4, allocator)
    samplers := make([dynamic]Gles_Shader_Binding_Sampler, 0, 4, allocator)
    have_stage := false
    have_entry := false
    valid := true

    for index in first_non_empty + 1 ..< len(lines) {
        raw := strings.trim_space(lines[index])
        if raw == "" || strings.has_prefix(raw, "#") {
            continue
        }
        fields := strings.fields(raw, context.temp_allocator)
        if len(fields) == 0 {
            continue
        }
        switch fields[0] {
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
            out.entry_point = strings.clone(fields[1], allocator)
            have_entry = true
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

    if valid && (!have_stage || !have_entry) {
        gpu_report_validation_error(
            device,
            "GLSL ES binding sidecar is missing stage or entry metadata",
            loc,
        )
        valid = false
    }
    if !valid {
        delete(blocks)
        delete(samplers)
        gles_free_shader_bindings(&out, allocator)
        return {}, false
    }
    out.has_metadata = true
    out.stage = expected_stage
    out.blocks = blocks[:]
    out.samplers = samplers[:]
    return out, true
}

@(private = "file")
gles_inject_defines :: proc(source: string, defines: []Shader_Define) -> string {
    if len(defines) == 0 {
        return source
    }
    sb := strings.builder_make(context.temp_allocator)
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

@(private)
gles_compile_shader_source_with_defines :: proc(
    device: Device,
    source: string,
    stage: Shader_Stage,
    defines: []Shader_Define,
    loc := #caller_location,
) -> gl.Shader {
    source_text := gles_inject_defines(source, defines)
    target: u32 = gl.VERTEX_SHADER if stage == .Vertex else gl.FRAGMENT_SHADER
    shader := gl.create_shader(target)
    if shader == 0 {
        gpu_report_validation_error(device, "failed to create GL shader", loc)
        return 0
    }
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

@(private)
gles_compile_multiview_vertex_shader :: proc(
    device: Device,
    source: string,
    view_count: u32,
    loc := #caller_location,
) -> gl.Shader {
    defines := [1]Shader_Define {
        {
            name  = "ODA_MULTIVIEW_VIEW_COUNT",
            value = fmt.tprintf("%d", view_count),
        },
    }
    source_text := gles_inject_defines(source, defines[:])
    if !strings.contains(source_text, "layout(num_views") {
        sb := strings.builder_make(context.temp_allocator)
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
    return gles_compile_shader_source_with_defines(device, source_text, .Vertex, nil, loc)
}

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
    if stage != .Vertex && stage != .Fragment {
        gpu_report_validation_error(
            device,
            "GLES/WebGL backend only supports vertex and fragment shader modules",
            loc,
        )
        return false
    }
    if len(shader_text) == 0 {
        gpu_report_validation_error(device, "GLSL ES shader source is empty", loc)
        return false
    }

    bindings, bindings_ok := gles_parse_glsl_bindings(device, bindings_text, stage, allocator, loc)
    if !bindings_ok {
        return false
    }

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

    info_buf: [4096]u8
    compiled := gl.get_shader_compile_status(shader)
    info_log := gl.get_shader_info_log(shader, info_buf[:])
    if !compiled {
        msg := strings.clone(info_log, context.temp_allocator)
        gpu_report_validation_error(
            device,
            fmt.tprintf("GLES: GLSL ES shader compilation failed: %s", msg),
            loc,
        )
        gl.delete_shader(shader)
        gles_free_shader_bindings(&bindings, allocator)
        return false
    }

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

@(private = "file")
gles_compile_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    device_impl := gles_device_get_impl(device, loc)
    variants: [dynamic]Gles_Shader_Variant
    variants.allocator = device_impl.allocator
    messages: [dynamic]Compilation_Message
    messages.allocator = device_impl.allocator

    ok := false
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
    case Shader_Source_WGSL:
        if len(src.code) == 0 {
            gpu_report_validation_error(device, "WGSL shader source is empty", loc)
            return {}
        }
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
    case:
        gpu_report_validation_error(
            device,
            "GLES/WebGL backend requires Shader_Source_GLSL or Shader_Source_WGSL",
            loc,
        )
        return {}
    }

    if !ok || len(variants) == 0 {
        gles_free_shader_variants(variants[:], device_impl.allocator)
        gles_free_compilation_messages(messages[:], device_impl.allocator)
        return {}
    }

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

gles_create_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    return gles_compile_shader_module(device, descriptor, loc)
}

gles_create_shader_module_trusted :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    runtime_checks: Shader_Runtime_Checks,
    loc := #caller_location,
) -> Shader_Module {
    _ = runtime_checks
    return gles_compile_shader_module(device, descriptor, loc)
}

gles_create_shader_module_spirv :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor_SpirV,
    loc := #caller_location,
) -> Shader_Module {
    _ = descriptor
    gpu_report_validation_error(
        device,
        "SPIR-V shader modules are not supported by the GLES/WebGL backend",
        loc,
    )
    return {}
}

gles_shader_module_get_compilation_info :: proc(
    shader_module: Shader_Module,
    callback_info: Compilation_Info_Callback_Info,
    loc := #caller_location,
) -> Future {
    impl := gles_shader_module_get_impl(shader_module, loc)
    info := Compilation_Info {
        messages = impl.messages,
    }
    if callback_info.callback != nil {
        callback_info.callback(.Success, &info, callback_info.userdata1, callback_info.userdata2)
    }
    return {}
}

gles_shader_module_get_label :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> string {
    return gles_shader_module_get_impl(shader_module, loc).label
}

gles_shader_module_set_label :: proc(
    shader_module: Shader_Module,
    label: string,
    loc := #caller_location,
) {
    impl := gles_shader_module_get_impl(shader_module, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_shader_module_add_ref :: proc(shader_module: Shader_Module, loc := #caller_location) {
    impl := gles_shader_module_get_impl(shader_module, loc)
    add_ref(impl, loc)
}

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
