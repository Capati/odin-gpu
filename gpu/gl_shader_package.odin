#+build windows, linux
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"
import "core:strings"

// Local packages
import artifact "shader/artifact"
import shader "shader"

/*
Desktop OpenGL shader-package loading and metadata validation.

Packages are decoded into owned storage and every entry point must already carry
desktop GLSL payload bytes plus GL metadata. The loader validates the package's
GLSL target against the active desktop context, converts the baked GL metadata
into the runtime binding table, and compiles the stored GLSL directly. It never
translates WGSL at runtime and never falls back to WGSL when a GLSL payload is
missing.
*/

@(private = "file")
gl_package_stage :: proc(stage: artifact.Stage) -> (Shader_Stage, bool) {
    switch stage {
    case .Vertex:
        return .Vertex, true
    case .Fragment:
        return .Fragment, true
    case .Compute:
        return .Compute, true
    case .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit, .None:
    }
    return {}, false
}

@(private = "file")
gl_package_shader_target :: proc(
    target: artifact.GLSL_Target,
) -> (
    out: shader.Glsl_Target,
    ok: bool,
) {
    switch target {
    case .Es_3_0:
        return .OpenGL_ES_3_0, true
    case .Es_3_1:
        return .OpenGL_ES_3_1, true
    case .Es_3_2:
        return .OpenGL_ES_3_2, true
    case .Gl_3_3:
        return .OpenGL_3_3, true
    case .Gl_4_0:
        return .OpenGL_4_0, true
    case .Gl_4_1:
        return .OpenGL_4_1, true
    case .Gl_4_2:
        return .OpenGL_4_2, true
    case .Gl_4_3:
        return .OpenGL_4_3, true
    case .Gl_4_4:
        return .OpenGL_4_4, true
    case .Gl_4_5:
        return .OpenGL_4_5, true
    }
    return {}, false
}

@(private = "file")
gl_package_validate_target :: proc(
    device_impl: ^GL_Device_Impl,
    artifact_target: artifact.GLSL_Target,
) -> (
    err_msg: string,
    ok: bool,
) {
    target, target_ok := gl_package_shader_target(artifact_target)
    if !target_ok {
        return "shader package uses an unsupported GLSL target", false
    }
    if shader.glsl_target_is_es(target) {
        return fmt.tprintf(
            "shader package GLSL target %s is GLSL ES; OpenGL shader packages " +
            "require desktop GLSL",
            shader.glsl_target_version_string(target),
        ), false
    }
    version := device_impl.caps.version
    if version.is_embedded {
        return fmt.tprintf(
            "shader package requires a desktop OpenGL context, but the active context is " +
            "OpenGL ES %d.%d",
            version.major,
            version.minor,
        ), false
    }
    target_major, target_minor := shader.glsl_target_version(target)
    if version.major < target_major ||
       (version.major == target_major && version.minor < target_minor) {
        return fmt.tprintf(
            "shader package GLSL target %s requires OpenGL %d.%d, but the active context " +
            "is OpenGL %d.%d",
            shader.glsl_target_version_string(target),
            target_major,
            target_minor,
            version.major,
            version.minor,
        ), false
    }
    return "", true
}

@(private = "file")
gl_package_validate_binding_slot :: proc(
    entry_name: string,
    what: string,
    group, binding: u32,
) -> (
    err_msg: string,
    ok: bool,
) {
    if group >= MAX_BIND_GROUPS {
        return fmt.tprintf(
            "shader package entry point '%s' %s group %d exceeds max_bind_groups",
            entry_name,
            what,
            group,
        ), false
    }
    if binding >= MAX_BINDINGS_PER_BIND_GROUP {
        return fmt.tprintf(
            "shader package entry point '%s' %s binding %d exceeds max_bindings_per_bind_group",
            entry_name,
            what,
            binding,
        ), false
    }
    return "", true
}

@(private = "file")
gl_package_validate_entry :: proc(
    meta: artifact.Metadata,
    entry: artifact.Entry_Metadata,
    stage: Shader_Stage,
) -> (
    err_msg: string,
    ok: bool,
) {
    _ = stage
    g := entry.gl
    for block in g.blocks {
        slot_err, slot_ok := gl_package_validate_binding_slot(
            entry.name,
            "uniform block",
            block.group,
            block.binding,
        )
        if !slot_ok {
            return slot_err, false
        }
        if len(block.glsl_name) == 0 {
            return fmt.tprintf(
                "shader package entry point '%s' has a uniform block without a GLSL name",
                entry.name,
            ), false
        }
    }
    for ssbo in g.ssbos {
        slot_err, slot_ok := gl_package_validate_binding_slot(
            entry.name,
            "storage block",
            ssbo.group,
            ssbo.binding,
        )
        if !slot_ok {
            return slot_err, false
        }
        if len(ssbo.glsl_name) == 0 {
            return fmt.tprintf(
                "shader package entry point '%s' has a storage block without a GLSL name",
                entry.name,
            ), false
        }
    }
    for image in g.images {
        slot_err, slot_ok := gl_package_validate_binding_slot(
            entry.name,
            "storage image",
            image.group,
            image.binding,
        )
        if !slot_ok {
            return slot_err, false
        }
        if len(image.glsl_name) == 0 {
            return fmt.tprintf(
                "shader package entry point '%s' has a storage image without a GLSL name",
                entry.name,
            ), false
        }
    }
    for sampler in g.samplers {
        tex_err, tex_ok := gl_package_validate_binding_slot(
            entry.name,
            "sampled texture",
            sampler.texture_group,
            sampler.texture_binding,
        )
        if !tex_ok {
            return tex_err, false
        }
        if len(sampler.glsl_name) == 0 {
            return fmt.tprintf(
                "shader package entry point '%s' has a sampled texture without a GLSL name",
                entry.name,
            ), false
        }
        if sampler.has_sampler {
            sampler_err, sampler_ok := gl_package_validate_binding_slot(
                entry.name,
                "sampler",
                sampler.sampler_group,
                sampler.sampler_binding,
            )
            if !sampler_ok {
                return sampler_err, false
            }
        }
    }

    if g.immediate_size > MAX_IMMEDIATE_DATA_BYTES || g.immediate_size % 4 != 0 {
        return fmt.tprintf(
            "shader package entry point '%s' has invalid immediate size %d",
            entry.name,
            g.immediate_size,
        ), false
    }
    max_required: u32
    for immediate_index in entry.used_immediates {
        if int(immediate_index) >= len(meta.immediates) {
            return fmt.tprintf(
                "shader package entry point '%s' references an invalid immediate",
                entry.name,
            ), false
        }
        layout := meta.immediates[int(immediate_index)].layout
        required := (layout.size + 3) & ~u32(3)
        max_required = max(max_required, required)
    }
    if max_required > g.immediate_size {
        return fmt.tprintf(
            "shader package entry point '%s' uses immediate data larger than its " +
            "immediate block",
            entry.name,
        ), false
    }
    for immediate in g.immediates {
        if len(immediate.glsl_name) == 0 ||
           immediate.offset > g.immediate_size ||
           immediate.size_bytes > g.immediate_size - immediate.offset {
            return fmt.tprintf(
                "shader package entry point '%s' has invalid immediate metadata",
                entry.name,
            ), false
        }
    }
    return "", true
}

@(private = "file")
gl_package_validate_metadata :: proc(
    device_impl: ^GL_Device_Impl,
    pkg: ^Shader_Package,
) -> (
    err_msg: string,
    ok: bool,
) {
    meta := pkg.decoded.metadata
    if len(meta.entries) == 0 {
        return "shader package has no shader entry points", false
    }
    for binding in meta.bindings {
        if binding.is_binding_array {
            return "shader package uses binding arrays, which are not supported by the OpenGL backend",
                false
        }
    }
    for feature in meta.required_language_features {
        #partial switch feature {
        case .Binding_Array:
            return "shader package uses binding arrays, which are not supported by the OpenGL backend",
                false
        }
    }

    for entry, entry_index in meta.entries {
        stage, stage_ok := gl_package_stage(entry.stage)
        if !stage_ok {
            return fmt.tprintf(
                "shader package entry point '%s' uses a shader stage that is not supported " +
                "by the OpenGL backend",
                entry.name,
            ), false
        }
        for previous in meta.entries[:entry_index] {
            if previous.name == entry.name && previous.stage == entry.stage {
                return fmt.tprintf(
                    "shader package has a duplicate entry point '%s'",
                    entry.name,
                ), false
            }
        }
        if !entry.has_gl {
            return fmt.tprintf(
                "shader package entry point '%s' has no GLSL payload for the OpenGL backend",
                entry.name,
            ), false
        }
        section, payload, found := shader_package_find_entry_payload(
            pkg,
            .GL,
            .Glsl,
            u32(entry_index),
        )
        if !found || len(section.data) == 0 {
            return fmt.tprintf(
                "shader package entry point '%s' has no GLSL payload for the OpenGL backend",
                entry.name,
            ), false
        }
        config, config_ok := payload.config.(artifact.Glsl_Config)
        if !config_ok {
            return fmt.tprintf(
                "shader package entry point '%s' has invalid GLSL payload metadata",
                entry.name,
            ), false
        }
        target_err, target_ok := gl_package_validate_target(device_impl, config.target)
        if !target_ok {
            return target_err, false
        }
        entry_err, entry_ok := gl_package_validate_entry(meta, entry, stage)
        if !entry_ok {
            return entry_err, false
        }
    }
    return "", true
}

@(private = "file")
gl_package_required_overrides :: proc(
    meta: artifact.Metadata,
    allocator: runtime.Allocator,
) -> []string {
    required: [dynamic]string
    required.allocator = allocator
    for override in meta.overrides {
        if override.has_default {
            continue
        }
        key := override.has_id ? fmt.tprintf("%d", override.id) : override.name
        append(&required, strings.clone(key, allocator))
    }
    return required[:]
}

/*
Creates a desktop OpenGL shader module from a shader package.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Module descriptor carrying the debug label.
- `src`: Package bytes.

Returns:

- A new `Shader_Module` with one directly compiled GLSL variant per package
  entry point, or `{}` after reporting validation errors.

Note:

- Requires a desktop GLSL payload and GL metadata for every entry point; missing
  payloads are rejected rather than recompiled from WGSL or translated at
  runtime.
*/
gl_create_shader_module_package :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    src: Shader_Source_Package,
    loc := #caller_location,
) -> Shader_Module {
    device_impl := gl_device_get_impl(device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)

    pkg := new(Shader_Package, device_impl.allocator)
    pkg^ = {}
    defer {
        shader_package_destroy(pkg)
        free(pkg, device_impl.allocator)
    }

    decode_err := shader_package_decode(src.data, device_impl.allocator, pkg)
    if len(decode_err) > 0 {
        gpu_report_validation_error(
            device,
            fmt.tprintf("invalid shader package: %s", decode_err),
            loc,
        )
        return {}
    }
    if !shader_package_validate_device(device, pkg.decoded.metadata, loc) {
        return {}
    }
    package_err, package_ok := gl_package_validate_metadata(device_impl, pkg)
    if !package_ok {
        gpu_report_validation_error(device, package_err, loc)
        return {}
    }

    meta := pkg.decoded.metadata
    variants := make([dynamic]GL_Shader_Variant, 0, len(meta.entries), device_impl.allocator)
    messages := make([dynamic]Compilation_Message, 0, 0, device_impl.allocator)
    transferred := false
    defer if !transferred {
        gl_free_shader_variants(variants[:], device_impl.allocator)
        gl_free_compilation_messages(messages[:], device_impl.allocator)
    }

    for entry, entry_index in meta.entries {
        stage, stage_ok := gl_package_stage(entry.stage)
        if !stage_ok {
            gpu_report_validation_error(
                device,
                "shader package entry point has an unsupported OpenGL stage",
                loc,
            )
            return {}
        }
        section, _, found := shader_package_find_entry_payload(
            pkg,
            .GL,
            .Glsl,
            u32(entry_index),
        )
        if !found {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "shader package entry point '%s' has no GLSL payload for the OpenGL backend",
                    entry.name,
                ),
                loc,
            )
            return {}
        }
        bindings, convert_err, convert_ok := gl_bindings_from_metadata(
            entry.name,
            stage,
            entry.gl,
            device_impl.allocator,
        )
        if !convert_ok {
            gpu_report_validation_error(device, convert_err, loc)
            return {}
        }
        if !gl_compile_variant_with_bindings_into(
            device,
            string(section.data),
            bindings,
            stage,
            nil,
            device_impl.allocator,
            &variants,
            &messages,
            loc,
        ) {
            return {}
        }
        // Constants are unsupported for OpenGL packages, so every no-default
        // override is unsatisfiable and must reject pipeline creation.
        variants[len(variants) - 1].required_overrides = gl_package_required_overrides(
            meta,
            device_impl.allocator,
        )
    }

    impl, handle := add_impl(&device_impl.shader_modules, GL_Shader_Module_Impl {
        base = _Shader_Module_Impl{device = device},
        handle = {},
        variants = variants[:],
        messages = messages[:],
        is_package = true,
    })
    if impl == nil {
        return {}
    }
    transferred = true
    impl.handle = handle
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Shader_Module, device, handle)
}
