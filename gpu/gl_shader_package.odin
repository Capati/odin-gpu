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
gl_package_view_dimension :: proc(
    dimension: artifact.Image_Dimension,
    multisampled: ^bool = nil,
) -> (
    out: Texture_View_Dimension,
    ok: bool,
) {
    if multisampled != nil {
        multisampled^ = dimension == .D2_Multisampled
    }
    switch dimension {
    case .D1:
        return .D1, true
    case .D2:
        return .D2, true
    case .D2_Array:
        return .D2_Array, true
    case .D3:
        return .D3, true
    case .Cube:
        return .Cube, true
    case .Cube_Array:
        return .Cube_Array, true
    case .D2_Multisampled:
        return .D2, true
    }
    return .Undefined, false
}

@(private = "file")
gl_package_storage_format :: proc(
    format: artifact.Texel_Format,
) -> (
    out: Texture_Format,
    ok: bool,
) {
    switch format {
    case .None, .R64_Uint, .Bgra8_Unorm:
        return .Undefined, false
    case .R32_Float:
        return .R32_Float, true
    case .R32_Sint:
        return .R32_Sint, true
    case .R32_Uint:
        return .R32_Uint, true
    case .Rg32_Float:
        return .RG32_Float, true
    case .Rg32_Sint:
        return .RG32_Sint, true
    case .Rg32_Uint:
        return .RG32_Uint, true
    case .Rgba8_Unorm:
        return .RGBA8_Unorm, true
    case .Rgba8_Snorm:
        return .RGBA8_Snorm, true
    case .Rgba8_Uint:
        return .RGBA8_Uint, true
    case .Rgba8_Sint:
        return .RGBA8_Sint, true
    case .Rgba16_Float:
        return .RGBA16_Float, true
    case .Rgba16_Unorm:
        return .RGBA16_Unorm, true
    case .Rgba16_Snorm:
        return .RGBA16_Snorm, true
    case .Rgba16_Uint:
        return .RGBA16_Uint, true
    case .Rgba16_Sint:
        return .RGBA16_Sint, true
    case .Rgba32_Float:
        return .RGBA32_Float, true
    case .Rgba32_Uint:
        return .RGBA32_Uint, true
    case .Rgba32_Sint:
        return .RGBA32_Sint, true
    case .R8_Unorm:
        return .R8_Unorm, true
    case .R8_Snorm:
        return .R8_Snorm, true
    case .R8_Uint:
        return .R8_Uint, true
    case .R8_Sint:
        return .R8_Sint, true
    case .R16_Float:
        return .R16_Float, true
    case .R16_Unorm:
        return .R16_Unorm, true
    case .R16_Snorm:
        return .R16_Snorm, true
    case .R16_Uint:
        return .R16_Uint, true
    case .R16_Sint:
        return .R16_Sint, true
    case .Rg8_Unorm:
        return .RG8_Unorm, true
    case .Rg8_Snorm:
        return .RG8_Snorm, true
    case .Rg8_Uint:
        return .RG8_Uint, true
    case .Rg8_Sint:
        return .RG8_Sint, true
    case .Rg16_Float:
        return .RG16_Float, true
    case .Rg16_Unorm:
        return .RG16_Unorm, true
    case .Rg16_Snorm:
        return .RG16_Snorm, true
    case .Rg16_Uint:
        return .RG16_Uint, true
    case .Rg16_Sint:
        return .RG16_Sint, true
    case .Rgb10a2_Unorm:
        return .RGB10A2_Unorm, true
    case .Rgb10a2_Uint:
        return .RGB10A2_Uint, true
    case .Rg11b10_Ufloat:
        return .RG11B10_Ufloat, true
    }
    return .Undefined, false
}

@(private = "file")
gl_package_storage_access :: proc(
    access: artifact.Access_Mode,
) -> (
    out: Storage_Texture_Access,
    ok: bool,
) {
    switch access {
    case .Read:
        return .Read_Only, true
    case .Write:
        return .Write_Only, true
    case .Read_Write:
        return .Read_Write, true
    case .Atomic:
        return .Atomic, true
    }
    return .Undefined, false
}

@(private = "file")
gl_package_sample_type :: proc(
    sample_type: artifact.Texture_Sample_Type,
) -> (
    out: Texture_Sample_Type,
    ok: bool,
) {
    switch sample_type {
    case .Undefined:
        return .Undefined, true
    case .Float:
        return .Float, true
    case .Unfilterable_Float:
        return .Float, true
    case .Depth:
        return .Depth, true
    case .Sint:
        return .Sint, true
    case .Uint:
        return .Uint, true
    }
    return .Undefined, false
}

@(private = "file")
gl_package_immediate_kind :: proc(
    kind: artifact.Immediate_Kind,
) -> (
    out: GL_Immediate_Kind,
    ok: bool,
) {
    switch kind {
    case .F32:
        return .F32, true
    case .I32:
        return .I32, true
    case .U32:
        return .U32, true
    case .F32x2:
        return .F32x2, true
    case .F32x3:
        return .F32x3, true
    case .F32x4:
        return .F32x4, true
    case .I32x2:
        return .I32x2, true
    case .I32x3:
        return .I32x3, true
    case .I32x4:
        return .I32x4, true
    case .U32x2:
        return .U32x2, true
    case .U32x3:
        return .U32x3, true
    case .U32x4:
        return .U32x4, true
    case .Mat2x2:
        return .Mat2x2, true
    case .Mat2x3:
        return .Mat2x3, true
    case .Mat2x4:
        return .Mat2x4, true
    case .Mat3x2:
        return .Mat3x2, true
    case .Mat3x3:
        return .Mat3x3, true
    case .Mat3x4:
        return .Mat3x4, true
    case .Mat4x2:
        return .Mat4x2, true
    case .Mat4x3:
        return .Mat4x3, true
    case .Mat4x4:
        return .Mat4x4, true
    }
    return {}, false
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
gl_package_bindings_from_entry :: proc(
    entry: artifact.Entry_Metadata,
    stage: Shader_Stage,
    allocator: runtime.Allocator,
) -> (
    out: GL_Shader_Bindings,
    err_msg: string,
    ok: bool,
) {
    data := entry.gl
    out = GL_Shader_Bindings {
        has_metadata   = true,
        stage          = stage,
        entry_point    = strings.clone(entry.name, allocator),
        immediate_size = data.immediate_size,
    }

    if len(data.blocks) > 0 {
        out.blocks = make([]GL_Shader_Binding_Block, len(data.blocks), allocator)
        for block, i in data.blocks {
            out.blocks[i] = GL_Shader_Binding_Block {
                group            = block.group,
                binding          = block.binding,
                glsl_name        = strings.clone(block.glsl_name, allocator),
                storage_writable = block.storage_writable,
            }
        }
    }
    if len(data.ssbos) > 0 {
        out.ssbos = make([]GL_Shader_Binding_Block, len(data.ssbos), allocator)
        for ssbo, i in data.ssbos {
            out.ssbos[i] = GL_Shader_Binding_Block {
                group            = ssbo.group,
                binding          = ssbo.binding,
                glsl_name        = strings.clone(ssbo.glsl_name, allocator),
                storage_writable = ssbo.storage_writable,
            }
        }
    }
    if len(data.images) > 0 {
        out.images = make([]GL_Shader_Binding_Image, len(data.images), allocator)
        for image, i in data.images {
            dimension, dimension_ok := gl_package_view_dimension(image.dimension)
            format, format_ok := gl_package_storage_format(image.format)
            access, access_ok := gl_package_storage_access(image.access)
            if !dimension_ok || !format_ok || !access_ok {
                gl_free_shader_bindings(&out, allocator)
                return {}, fmt.tprintf(
                    "shader package entry point '%s' has invalid storage image metadata",
                    entry.name,
                ), false
            }
            out.images[i] = GL_Shader_Binding_Image {
                group          = image.group,
                binding        = image.binding,
                glsl_name      = strings.clone(image.glsl_name, allocator),
                view_dimension = dimension,
                format         = format,
                access         = access,
            }
        }
    }
    if len(data.samplers) > 0 {
        out.samplers = make([]GL_Shader_Binding_Sampler, len(data.samplers), allocator)
        for sampler, i in data.samplers {
            multisampled := false
            dimension, dimension_ok := gl_package_view_dimension(
                sampler.dimension,
                &multisampled,
            )
            sample_type, sample_ok := gl_package_sample_type(sampler.sample_type)
            if !dimension_ok || !sample_ok {
                gl_free_shader_bindings(&out, allocator)
                return {}, fmt.tprintf(
                    "shader package entry point '%s' has invalid sampler metadata",
                    entry.name,
                ), false
            }
            out.samplers[i] = GL_Shader_Binding_Sampler {
                texture_group   = sampler.texture_group,
                texture_binding = sampler.texture_binding,
                has_sampler     = sampler.has_sampler,
                sampler_group   = sampler.sampler_group,
                sampler_binding = sampler.sampler_binding,
                glsl_name       = strings.clone(sampler.glsl_name, allocator),
                view_dimension  = dimension,
                multisampled    = multisampled,
                sample_type     = sample_type,
                comparison      = sampler.comparison,
            }
        }
    }
    if len(data.immediates) > 0 {
        out.immediates = make([]GL_Shader_Immediate, len(data.immediates), allocator)
        for immediate, i in data.immediates {
            kind, kind_ok := gl_package_immediate_kind(immediate.kind)
            if !kind_ok {
                gl_free_shader_bindings(&out, allocator)
                return {}, fmt.tprintf(
                    "shader package entry point '%s' has invalid immediate metadata",
                    entry.name,
                ), false
            }
            out.immediates[i] = GL_Shader_Immediate {
                offset     = immediate.offset,
                size_bytes = immediate.size_bytes,
                kind       = kind,
                glsl_name  = strings.clone(immediate.glsl_name, allocator),
            }
        }
    }
    return out, "", true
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
        bindings, convert_err, convert_ok := gl_package_bindings_from_entry(
            entry,
            stage,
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
