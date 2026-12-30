package shader

import "base:runtime"
import "core:strings"

import artifact "artifact"

/*
Builds the structured GL metadata of one finished GLSL variant.

The arrays and strings are allocated with the temporary allocator, matching the
sidecar builder. `glsl_metadata_clone` deep-copies them into a result allocator.
*/
glsl_build_metadata :: proc(e: ^Glsl_Emitter) -> artifact.GL_Entry_Metadata {
    ta := context.temp_allocator
    meta: artifact.GL_Entry_Metadata
    meta.immediate_size = e.immediate_size

    blocks := make([dynamic]artifact.GL_Block, 0, len(e.ubos), ta)
    for ubo in e.ubos {
        g := e.m.globals[int(ubo.global)]
        rb := g.binding.? or_else Ir_Resource_Binding{}
        append(&blocks, artifact.GL_Block {
            group            = rb.group,
            binding          = rb.binding,
            glsl_name        = strings.clone(ubo.block_name, ta),
            storage_writable = false,
        })
    }
    meta.blocks = blocks[:]

    ssbos := make([dynamic]artifact.GL_Block, 0, len(e.ssbos), ta)
    for ssbo in e.ssbos {
        g := e.m.globals[int(ssbo.global)]
        rb := g.binding.? or_else Ir_Resource_Binding{}
        append(&ssbos, artifact.GL_Block {
            group            = rb.group,
            binding          = rb.binding,
            glsl_name        = strings.clone(ssbo.block_name, ta),
            storage_writable = g.access != .Read,
        })
    }
    meta.ssbos = ssbos[:]

    images := make([dynamic]artifact.GL_Image, 0, len(e.images), ta)
    for img in e.images {
        append(&images, artifact.GL_Image {
            group     = img.group,
            binding   = img.binding,
            glsl_name = strings.clone(img.name, ta),
            dimension = glsl_artifact_dimension(img.dimension),
            format    = glsl_artifact_format(img.format),
            access    = glsl_artifact_access(img.access),
        })
    }
    meta.images = images[:]

    samplers := make([dynamic]artifact.GL_Sampler, 0, len(e.sampler_uniforms), ta)
    for su in e.sampler_uniforms {
        sample_type: artifact.Texture_Sample_Type
        if su.is_depth {
            sample_type = .Depth
        } else {
            #partial switch su.scalar {
            case .I32:
                sample_type = .Sint
            case .U32:
                sample_type = .Uint
            case .F32, .F16:
                sample_type = .Float
            case:
                sample_type = .Float
            }
        }
        append(&samplers, artifact.GL_Sampler {
            texture_group   = su.texture_group,
            texture_binding = su.texture_binding,
            has_sampler     = su.has_sampler,
            sampler_group   = su.sampler_group,
            sampler_binding = su.sampler_binding,
            glsl_name       = strings.clone(su.name, ta),
            dimension       = glsl_artifact_dimension(su.dimension),
            sample_type     = sample_type,
            comparison      = su.comparison,
        })
    }
    meta.samplers = samplers[:]

    immediates := make([dynamic]artifact.GL_Immediate, 0, len(e.immediates), ta)
    for item in e.immediates {
        kind, _ := glsl_artifact_immediate_kind(item.kind)
        append(&immediates, artifact.GL_Immediate {
            offset     = item.offset,
            size_bytes = item.size_bytes,
            kind       = kind,
            glsl_name  = strings.clone(item.path, ta),
        })
    }
    meta.immediates = immediates[:]
    return meta
}

@(private = "file")
glsl_artifact_dimension :: proc(dim: Ir_Image_Dimension) -> artifact.Image_Dimension {
    // The artifact enum mirrors the IR enum order with a +1 offset (D1 = 1).
    return artifact.Image_Dimension(int(dim) + 1)
}

@(private = "file")
glsl_artifact_format :: proc(format: Ir_Texel_Format) -> artifact.Texel_Format {
    // The artifact enum mirrors the IR enum order with a +1 offset (None = 1).
    return artifact.Texel_Format(int(format) + 1)
}

@(private = "file")
glsl_artifact_access :: proc(access: Ir_Access_Mode) -> artifact.Access_Mode {
    // The artifact enum mirrors the IR enum order with a +1 offset (Read = 1).
    return artifact.Access_Mode(int(access) + 1)
}

@(private = "file")
glsl_artifact_immediate_kind :: proc(token: string) -> (artifact.Immediate_Kind, bool) {
    switch token {
    case "f32":
        return .F32, true
    case "i32":
        return .I32, true
    case "u32":
        return .U32, true
    case "f32x2":
        return .F32x2, true
    case "f32x3":
        return .F32x3, true
    case "f32x4":
        return .F32x4, true
    case "i32x2":
        return .I32x2, true
    case "i32x3":
        return .I32x3, true
    case "i32x4":
        return .I32x4, true
    case "u32x2":
        return .U32x2, true
    case "u32x3":
        return .U32x3, true
    case "u32x4":
        return .U32x4, true
    case "mat2x2":
        return .Mat2x2, true
    case "mat2x3":
        return .Mat2x3, true
    case "mat2x4":
        return .Mat2x4, true
    case "mat3x2":
        return .Mat3x2, true
    case "mat3x3":
        return .Mat3x3, true
    case "mat3x4":
        return .Mat3x4, true
    case "mat4x2":
        return .Mat4x2, true
    case "mat4x3":
        return .Mat4x3, true
    case "mat4x4":
        return .Mat4x4, true
    }
    return .F32, false
}

glsl_metadata_clone :: proc(
    src: artifact.GL_Entry_Metadata,
    allocator: runtime.Allocator,
) -> artifact.GL_Entry_Metadata {
    out := src
    if len(src.blocks) > 0 {
        out.blocks = make([]artifact.GL_Block, len(src.blocks), allocator)
        for block, i in src.blocks {
            out.blocks[i] = block
            out.blocks[i].glsl_name = strings.clone(block.glsl_name, allocator)
        }
    }
    if len(src.ssbos) > 0 {
        out.ssbos = make([]artifact.GL_Block, len(src.ssbos), allocator)
        for ssbo, i in src.ssbos {
            out.ssbos[i] = ssbo
            out.ssbos[i].glsl_name = strings.clone(ssbo.glsl_name, allocator)
        }
    }
    if len(src.images) > 0 {
        out.images = make([]artifact.GL_Image, len(src.images), allocator)
        for image, i in src.images {
            out.images[i] = image
            out.images[i].glsl_name = strings.clone(image.glsl_name, allocator)
        }
    }
    if len(src.samplers) > 0 {
        out.samplers = make([]artifact.GL_Sampler, len(src.samplers), allocator)
        for sampler, i in src.samplers {
            out.samplers[i] = sampler
            out.samplers[i].glsl_name = strings.clone(sampler.glsl_name, allocator)
        }
    }
    if len(src.immediates) > 0 {
        out.immediates = make([]artifact.GL_Immediate, len(src.immediates), allocator)
        for immediate, i in src.immediates {
            out.immediates[i] = immediate
            out.immediates[i].glsl_name = strings.clone(immediate.glsl_name, allocator)
        }
    }
    return out
}

glsl_metadata_destroy :: proc(meta: artifact.GL_Entry_Metadata, allocator: runtime.Allocator) {
    for block in meta.blocks {
        if len(block.glsl_name) > 0 {
            delete(block.glsl_name, allocator)
        }
    }
    if meta.blocks != nil {
        delete(meta.blocks, allocator)
    }
    for ssbo in meta.ssbos {
        if len(ssbo.glsl_name) > 0 {
            delete(ssbo.glsl_name, allocator)
        }
    }
    if meta.ssbos != nil {
        delete(meta.ssbos, allocator)
    }
    for image in meta.images {
        if len(image.glsl_name) > 0 {
            delete(image.glsl_name, allocator)
        }
    }
    if meta.images != nil {
        delete(meta.images, allocator)
    }
    for sampler in meta.samplers {
        if len(sampler.glsl_name) > 0 {
            delete(sampler.glsl_name, allocator)
        }
    }
    if meta.samplers != nil {
        delete(meta.samplers, allocator)
    }
    for immediate in meta.immediates {
        if len(immediate.glsl_name) > 0 {
            delete(immediate.glsl_name, allocator)
        }
    }
    if meta.immediates != nil {
        delete(meta.immediates, allocator)
    }
}

