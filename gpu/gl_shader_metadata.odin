#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"
import "core:strings"

// Local packages
import artifact "shader/artifact"

/*
Shared conversion of structured GL metadata from compiled WGSL outputs and
shader packages into the runtime's owned `GL_Shader_Bindings` representation.
*/

@(private = "package")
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

@(private = "package")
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

@(private = "package")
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

@(private = "package")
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

@(private = "package")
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

@(private = "package")
gl_bindings_from_metadata :: proc(
    entry_name: string,
    stage: Shader_Stage,
    data: artifact.GL_Entry_Metadata,
    allocator: runtime.Allocator,
) -> (
    out: GL_Shader_Bindings,
    err_msg: string,
    ok: bool,
) {
    out = GL_Shader_Bindings {
        has_metadata   = true,
        stage          = stage,
        entry_point    = strings.clone(entry_name, allocator),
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
                    "shader entry point '%s' has invalid storage image metadata",
                    entry_name,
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
                    "shader entry point '%s' has invalid sampler metadata",
                    entry_name,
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
                    "shader entry point '%s' has invalid immediate metadata",
                    entry_name,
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

