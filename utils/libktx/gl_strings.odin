package libktx

/*
Human-readable names for the OpenGL enums carried in KTX1 headers. Unknown
values fall back to a hexadecimal number at the call site.
*/

/* Returns the display name of a KTX1 GL format value. */
@(private = "package")
gl_format_name :: proc(code: u32) -> (name: string, known: bool) {
    switch code {
    case 0: return "0 (Compressed)", true
    case GL_DEPTH_COMPONENT: return "GL_DEPTH_COMPONENT", true
    case GL_DEPTH_STENCIL: return "GL_DEPTH_STENCIL", true
    case GL_STENCIL_INDEX: return "GL_STENCIL_INDEX", true
    case GL_RED: return "GL_RED", true
    case GL_RG: return "GL_RG", true
    case GL_RGB: return "GL_RGB", true
    case GL_RGBA: return "GL_RGBA", true
    case GL_GREEN: return "GL_GREEN", true
    case GL_BLUE: return "GL_BLUE", true
    case GL_BGR: return "GL_BGR", true
    case GL_BGRA: return "GL_BGRA", true
    case GL_RED_INTEGER: return "GL_RED_INTEGER", true
    case GL_GREEN_INTEGER: return "GL_GREEN_INTEGER", true
    case GL_BLUE_INTEGER: return "GL_BLUE_INTEGER", true
    case GL_RG_INTEGER: return "GL_RG_INTEGER", true
    case GL_RGB_INTEGER: return "GL_RGB_INTEGER", true
    case GL_RGBA_INTEGER: return "GL_RGBA_INTEGER", true
    case GL_BGR_INTEGER: return "GL_BGR_INTEGER", true
    case GL_BGRA_INTEGER: return "GL_BGRA_INTEGER", true
    case GL_SRGB: return "GL_SRGB", true
    case GL_SRGB_ALPHA: return "GL_SRGB_ALPHA", true
    case GL_ALPHA: return "GL_ALPHA", true
    case GL_LUMINANCE: return "GL_LUMINANCE", true
    case GL_LUMINANCE_ALPHA: return "GL_LUMINANCE_ALPHA", true
    case:
        return "", false
    }
}

/* Returns the display name of a KTX1 GL internal format value. */
@(private = "package")
gl_internal_format_name :: proc(code: u32) -> (name: string, known: bool) {
    switch code {
    case GL_R8: return "GL_R8", true
    case GL_R8_SNORM: return "GL_R8_SNORM", true
    case GL_R16: return "GL_R16", true
    case GL_R16_SNORM: return "GL_R16_SNORM", true
    case GL_RG8: return "GL_RG8", true
    case GL_RG8_SNORM: return "GL_RG8_SNORM", true
    case GL_RG16: return "GL_RG16", true
    case GL_RG16_SNORM: return "GL_RG16_SNORM", true
    case GL_R3_G3_B2: return "GL_R3_G3_B2", true
    case GL_RGB4: return "GL_RGB4", true
    case GL_RGB5: return "GL_RGB5", true
    case GL_RGB565: return "GL_RGB565", true
    case GL_RGB8: return "GL_RGB8", true
    case GL_RGB8_SNORM: return "GL_RGB8_SNORM", true
    case GL_RGB10: return "GL_RGB10", true
    case GL_RGB12: return "GL_RGB12", true
    case GL_RGB16: return "GL_RGB16", true
    case GL_RGB16_SNORM: return "GL_RGB16_SNORM", true
    case GL_RGBA2: return "GL_RGBA2", true
    case GL_RGBA4: return "GL_RGBA4", true
    case GL_RGB5_A1: return "GL_RGB5_A1", true
    case GL_RGBA8: return "GL_RGBA8", true
    case GL_RGBA8_SNORM: return "GL_RGBA8_SNORM", true
    case GL_RGB10_A2: return "GL_RGB10_A2", true
    case GL_RGB10_A2UI: return "GL_RGB10_A2UI", true
    case GL_RGBA12: return "GL_RGBA12", true
    case GL_RGBA16: return "GL_RGBA16", true
    case GL_RGBA16_SNORM: return "GL_RGBA16_SNORM", true
    case GL_SR8_EXT: return "GL_SR8", true
    case GL_SRG8_EXT: return "GL_SRG8", true
    case GL_SRGB8: return "GL_SRGB8", true
    case GL_SRGB8_ALPHA8: return "GL_SRGB8_ALPHA8", true
    case GL_R16F: return "GL_R16F", true
    case GL_RG16F: return "GL_RG16F", true
    case GL_RGB16F: return "GL_RGB16F", true
    case GL_RGBA16F: return "GL_RGBA16F", true
    case GL_R32F: return "GL_R32F", true
    case GL_RG32F: return "GL_RG32F", true
    case GL_RGB32F: return "GL_RGB32F", true
    case GL_RGBA32F: return "GL_RGBA32F", true
    case GL_R11F_G11F_B10F: return "GL_R11F_G11F_B10F", true
    case GL_RGB9_E5: return "GL_RGB9_E5", true
    case GL_R8I: return "GL_R8I", true
    case GL_R8UI: return "GL_R8UI", true
    case GL_R16I: return "GL_R16I", true
    case GL_R16UI: return "GL_R16UI", true
    case GL_R32I: return "GL_R32I", true
    case GL_R32UI: return "GL_R32UI", true
    case GL_RG8I: return "GL_RG8I", true
    case GL_RG8UI: return "GL_RG8UI", true
    case GL_RG16I: return "GL_RG16I", true
    case GL_RG16UI: return "GL_RG16UI", true
    case GL_RG32I: return "GL_RG32I", true
    case GL_RG32UI: return "GL_RG32UI", true
    case GL_RGB8I: return "GL_RGB8I", true
    case GL_RGB8UI: return "GL_RGB8UI", true
    case GL_RGB16I: return "GL_RGB16I", true
    case GL_RGB16UI: return "GL_RGB16UI", true
    case GL_RGB32I: return "GL_RGB32I", true
    case GL_RGB32UI: return "GL_RGB32UI", true
    case GL_RGBA8I: return "GL_RGBA8I", true
    case GL_RGBA8UI: return "GL_RGBA8UI", true
    case GL_RGBA16I: return "GL_RGBA16I", true
    case GL_RGBA16UI: return "GL_RGBA16UI", true
    case GL_RGBA32I: return "GL_RGBA32I", true
    case GL_RGBA32UI: return "GL_RGBA32UI", true
    case GL_DEPTH_COMPONENT16: return "GL_DEPTH_COMPONENT16", true
    case GL_DEPTH_COMPONENT24: return "GL_DEPTH_COMPONENT24", true
    case GL_DEPTH_COMPONENT32: return "GL_DEPTH_COMPONENT32", true
    case GL_DEPTH_COMPONENT32F: return "GL_DEPTH_COMPONENT32F", true
    case GL_DEPTH24_STENCIL8: return "GL_DEPTH24_STENCIL8", true
    case GL_DEPTH32F_STENCIL8: return "GL_DEPTH32F_STENCIL8", true
    case GL_STENCIL_INDEX1: return "GL_STENCIL_INDEX1", true
    case GL_STENCIL_INDEX4: return "GL_STENCIL_INDEX4", true
    case GL_STENCIL_INDEX8: return "GL_STENCIL_INDEX8", true
    case GL_STENCIL_INDEX16: return "GL_STENCIL_INDEX16", true
    case GL_COMPRESSED_RED: return "GL_COMPRESSED_RED", true
    case GL_COMPRESSED_RG: return "GL_COMPRESSED_RG", true
    case GL_COMPRESSED_RGB: return "GL_COMPRESSED_RGB", true
    case GL_COMPRESSED_RGBA: return "GL_COMPRESSED_RGBA", true
    case GL_COMPRESSED_SRGB: return "GL_COMPRESSED_SRGB", true
    case GL_COMPRESSED_SRGB_ALPHA: return "GL_COMPRESSED_SRGB_ALPHA", true
    case GL_COMPRESSED_RED_RGTC1: return "GL_COMPRESSED_RED_RGTC1", true
    case GL_COMPRESSED_SIGNED_RED_RGTC1: return "GL_COMPRESSED_SIGNED_RED_RGTC1", true
    case GL_COMPRESSED_RG_RGTC2: return "GL_COMPRESSED_RG_RGTC2", true
    case GL_COMPRESSED_SIGNED_RG_RGTC2: return "GL_COMPRESSED_SIGNED_RG_RGTC2", true
    case GL_COMPRESSED_RGBA_BPTC_UNORM: return "GL_COMPRESSED_RGBA_BPTC_UNORM", true
    case GL_COMPRESSED_SRGB_ALPHA_BPTC_UNORM: return "GL_COMPRESSED_SRGB_ALPHA_BPTC_UNORM", true
    case GL_COMPRESSED_RGB_BPTC_SIGNED_FLOAT: return "GL_COMPRESSED_RGB_BPTC_SIGNED_FLOAT", true
    case GL_COMPRESSED_RGB_BPTC_UNSIGNED_FLOAT: return "GL_COMPRESSED_RGB_BPTC_UNSIGNED_FLOAT", true
    case GL_COMPRESSED_RGB8_ETC2: return "GL_COMPRESSED_RGB8_ETC2", true
    case GL_COMPRESSED_SRGB8_ETC2: return "GL_COMPRESSED_SRGB8_ETC2", true
    case GL_COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2:
        return "GL_COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2", true
    case GL_COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2:
        return "GL_COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2", true
    case GL_COMPRESSED_RGBA8_ETC2_EAC: return "GL_COMPRESSED_RGBA8_ETC2_EAC", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ETC2_EAC: return "GL_COMPRESSED_SRGB8_ALPHA8_ETC2_EAC", true
    case GL_COMPRESSED_R11_EAC: return "GL_COMPRESSED_R11_EAC", true
    case GL_COMPRESSED_SIGNED_R11_EAC: return "GL_COMPRESSED_SIGNED_R11_EAC", true
    case GL_COMPRESSED_RG11_EAC: return "GL_COMPRESSED_RG11_EAC", true
    case GL_COMPRESSED_SIGNED_RG11_EAC: return "GL_COMPRESSED_SIGNED_RG11_EAC", true
    case GL_COMPRESSED_RGBA_ASTC_4x4_KHR: return "GL_COMPRESSED_RGBA_ASTC_4x4_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_5x4_KHR: return "GL_COMPRESSED_RGBA_ASTC_5x4_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_5x5_KHR: return "GL_COMPRESSED_RGBA_ASTC_5x5_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_6x5_KHR: return "GL_COMPRESSED_RGBA_ASTC_6x5_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_6x6_KHR: return "GL_COMPRESSED_RGBA_ASTC_6x6_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_8x5_KHR: return "GL_COMPRESSED_RGBA_ASTC_8x5_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_8x6_KHR: return "GL_COMPRESSED_RGBA_ASTC_8x6_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_8x8_KHR: return "GL_COMPRESSED_RGBA_ASTC_8x8_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_10x5_KHR: return "GL_COMPRESSED_RGBA_ASTC_10x5_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_10x6_KHR: return "GL_COMPRESSED_RGBA_ASTC_10x6_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_10x8_KHR: return "GL_COMPRESSED_RGBA_ASTC_10x8_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_10x10_KHR: return "GL_COMPRESSED_RGBA_ASTC_10x10_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_12x10_KHR: return "GL_COMPRESSED_RGBA_ASTC_12x10_KHR", true
    case GL_COMPRESSED_RGBA_ASTC_12x12_KHR: return "GL_COMPRESSED_RGBA_ASTC_12x12_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR", true
    case GL_COMPRESSED_RGB_S3TC_DXT1_EXT: return "GL_COMPRESSED_RGB_S3TC_DXT1_EXT", true
    case GL_COMPRESSED_RGBA_S3TC_DXT1_EXT: return "GL_COMPRESSED_RGBA_S3TC_DXT1_EXT", true
    case GL_COMPRESSED_RGBA_S3TC_DXT3_EXT: return "GL_COMPRESSED_RGBA_S3TC_DXT3_EXT", true
    case GL_COMPRESSED_RGBA_S3TC_DXT5_EXT: return "GL_COMPRESSED_RGBA_S3TC_DXT5_EXT", true
    case GL_COMPRESSED_RGB_FXT1_3DFX: return "GL_COMPRESSED_RGB_FXT1_3DFX", true
    case GL_COMPRESSED_RGBA_FXT1_3DFX: return "GL_COMPRESSED_RGBA_FXT1_3DFX", true
    case GL_COMPRESSED_SRGB_S3TC_DXT1_EXT: return "GL_COMPRESSED_SRGB_S3TC_DXT1_EXT", true
    case GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT:
        return "GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT", true
    case GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT:
        return "GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT", true
    case GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT:
        return "GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT", true
    case GL_COMPRESSED_RGBA_ASTC_3x3x3_OES: return "GL_COMPRESSED_RGBA_ASTC_3x3x3_OES", true
    case GL_COMPRESSED_RGBA_ASTC_4x3x3_OES: return "GL_COMPRESSED_RGBA_ASTC_4x3x3_OES", true
    case GL_COMPRESSED_RGBA_ASTC_4x4x3_OES: return "GL_COMPRESSED_RGBA_ASTC_4x4x3_OES", true
    case GL_COMPRESSED_RGBA_ASTC_4x4x4_OES: return "GL_COMPRESSED_RGBA_ASTC_4x4x4_OES", true
    case GL_COMPRESSED_RGBA_ASTC_5x4x4_OES: return "GL_COMPRESSED_RGBA_ASTC_5x4x4_OES", true
    case GL_COMPRESSED_RGBA_ASTC_5x5x4_OES: return "GL_COMPRESSED_RGBA_ASTC_5x5x4_OES", true
    case GL_COMPRESSED_RGBA_ASTC_5x5x5_OES: return "GL_COMPRESSED_RGBA_ASTC_5x5x5_OES", true
    case GL_COMPRESSED_RGBA_ASTC_6x5x5_OES: return "GL_COMPRESSED_RGBA_ASTC_6x5x5_OES", true
    case GL_COMPRESSED_RGBA_ASTC_6x6x5_OES: return "GL_COMPRESSED_RGBA_ASTC_6x6x5_OES", true
    case GL_COMPRESSED_RGBA_ASTC_6x6x6_OES: return "GL_COMPRESSED_RGBA_ASTC_6x6x6_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_3x3x3_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_3x3x3_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x3x3_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x3x3_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x3_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x3_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x4_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x4_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4x4_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4x4_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x4_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x4_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x5_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x5_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5x5_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5x5_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x5_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x5_OES", true
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x6_OES:
        return "GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x6_OES", true
    case GL_COMPRESSED_RGB_PVRTC_4BPPV1_IMG:
        return "GL_COMPRESSED_RGB_PVRTC_4BPPV1_IMG", true
    case GL_COMPRESSED_RGB_PVRTC_2BPPV1_IMG:
        return "GL_COMPRESSED_RGB_PVRTC_2BPPV1_IMG", true
    case GL_COMPRESSED_RGBA_PVRTC_4BPPV1_IMG:
        return "GL_COMPRESSED_RGBA_PVRTC_4BPPV1_IMG", true
    case GL_COMPRESSED_RGBA_PVRTC_2BPPV1_IMG:
        return "GL_COMPRESSED_RGBA_PVRTC_2BPPV1_IMG", true
    case GL_COMPRESSED_SRGB_PVRTC_2BPPV1_EXT:
        return "GL_COMPRESSED_SRGB_PVRTC_2BPPV1_EXT", true
    case GL_COMPRESSED_SRGB_PVRTC_4BPPV1_EXT:
        return "GL_COMPRESSED_SRGB_PVRTC_4BPPV1_EXT", true
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV1_EXT:
        return "GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV1_EXT", true
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV1_EXT:
        return "GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV1_EXT", true
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV2_IMG:
        return "GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV2_IMG", true
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV2_IMG:
        return "GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV2_IMG", true
    case GL_ETC1_RGB8_OES: return "GL_ETC1_RGB8_OES", true
    case GL_ALPHA8_EXT: return "GL_ALPHA8_EXT", true
    case GL_LUMINANCE4_ALPHA4_EXT: return "GL_LUMINANCE4_ALPHA4_EXT", true
    case GL_LUMINANCE8_ALPHA8_EXT: return "GL_LUMINANCE8_ALPHA8_EXT", true
    case GL_LUMINANCE8_EXT: return "GL_LUMINANCE8_EXT", true
    case:
        return "", false
    }
}

/* Returns the display name of a KTX1 GL type value. */
@(private = "package")
gl_type_name :: proc(code: u32) -> (name: string, known: bool) {
    switch code {
    case 0: return "0 (Compressed)", true
    case GL_UNSIGNED_BYTE: return "GL_UNSIGNED_BYTE", true
    case GL_BYTE: return "GL_BYTE", true
    case GL_UNSIGNED_SHORT: return "GL_UNSIGNED_SHORT", true
    case GL_SHORT: return "GL_SHORT", true
    case GL_UNSIGNED_INT: return "GL_UNSIGNED_INT", true
    case GL_INT: return "GL_INT", true
    case GL_HALF_FLOAT: return "GL_HALF_FLOAT", true
    case GL_FLOAT: return "GL_FLOAT", true
    case GL_UNSIGNED_BYTE_3_3_2: return "GL_UNSIGNED_BYTE_3_3_2", true
    case GL_UNSIGNED_BYTE_2_3_3_REV: return "GL_UNSIGNED_BYTE_2_3_3_REV", true
    case GL_UNSIGNED_SHORT_5_6_5: return "GL_UNSIGNED_SHORT_5_6_5", true
    case GL_UNSIGNED_SHORT_5_6_5_REV: return "GL_UNSIGNED_SHORT_5_6_5_REV", true
    case GL_UNSIGNED_SHORT_4_4_4_4: return "GL_UNSIGNED_SHORT_4_4_4_4", true
    case GL_UNSIGNED_SHORT_4_4_4_4_REV: return "GL_UNSIGNED_SHORT_4_4_4_4_REV", true
    case GL_UNSIGNED_SHORT_5_5_5_1: return "GL_UNSIGNED_SHORT_5_5_5_1", true
    case GL_UNSIGNED_SHORT_1_5_5_5_REV: return "GL_UNSIGNED_SHORT_1_5_5_5_REV", true
    case GL_UNSIGNED_INT_8_8_8_8: return "GL_UNSIGNED_INT_8_8_8_8", true
    case GL_UNSIGNED_INT_8_8_8_8_REV: return "GL_UNSIGNED_INT_8_8_8_8_REV", true
    case GL_UNSIGNED_INT_10_10_10_2: return "GL_UNSIGNED_INT_10_10_10_2", true
    case GL_UNSIGNED_INT_2_10_10_10_REV: return "GL_UNSIGNED_INT_2_10_10_10_REV", true
    case GL_UNSIGNED_INT_24_8: return "GL_UNSIGNED_INT_24_8", true
    case GL_UNSIGNED_INT_10F_11F_11F_REV: return "GL_UNSIGNED_INT_10F_11F_11F_REV", true
    case GL_UNSIGNED_INT_5_9_9_9_REV: return "GL_UNSIGNED_INT_5_9_9_9_REV", true
    case GL_FLOAT_32_UNSIGNED_INT_24_8_REV: return "GL_FLOAT_32_UNSIGNED_INT_24_8_REV", true
    case:
        return "", false
    }
}
