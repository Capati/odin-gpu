package libktx

import "core:fmt"

/*
OpenGL format, type and internal-format constants used by KTX1.
*/

/* Constant `GL_ALPHA` for OpenGL format tables. */
GL_ALPHA :: u32(0x1906)
/* Constant `GL_ALPHA12` for OpenGL format tables. */
GL_ALPHA12 :: u32(0x803D)
/* Constant `GL_ALPHA16` for OpenGL format tables. */
GL_ALPHA16 :: u32(0x803E)
/* Constant `GL_ALPHA16F_ARB` for OpenGL format tables. */
GL_ALPHA16F_ARB :: u32(0x881C)
/* Constant `GL_ALPHA16I_EXT` for OpenGL format tables. */
GL_ALPHA16I_EXT :: u32(0x8D8A)
/* Constant `GL_ALPHA16UI_EXT` for OpenGL format tables. */
GL_ALPHA16UI_EXT :: u32(0x8D78)
/* Constant `GL_ALPHA16_SNORM` for OpenGL format tables. */
GL_ALPHA16_SNORM :: u32(0x9018)
/* Constant `GL_ALPHA32F_ARB` for OpenGL format tables. */
GL_ALPHA32F_ARB :: u32(0x8816)
/* Constant `GL_ALPHA32I_EXT` for OpenGL format tables. */
GL_ALPHA32I_EXT :: u32(0x8D84)
/* Constant `GL_ALPHA32UI_EXT` for OpenGL format tables. */
GL_ALPHA32UI_EXT :: u32(0x8D72)
/* Constant `GL_ALPHA4` for OpenGL format tables. */
GL_ALPHA4 :: u32(0x803B)
/* Constant `GL_ALPHA8` for OpenGL format tables. */
GL_ALPHA8 :: u32(0x803C)
/* Constant `GL_ALPHA8I_EXT` for OpenGL format tables. */
GL_ALPHA8I_EXT :: u32(0x8D90)
/* Constant `GL_ALPHA8UI_EXT` for OpenGL format tables. */
GL_ALPHA8UI_EXT :: u32(0x8D7E)
/* Constant `GL_ALPHA8_EXT` for OpenGL format tables. */
GL_ALPHA8_EXT :: u32(0x803C)
/* Constant `GL_ALPHA8_SNORM` for OpenGL format tables. */
GL_ALPHA8_SNORM :: u32(0x9014)
/* Constant `GL_ALPHA_INTEGER` for OpenGL format tables. */
GL_ALPHA_INTEGER :: u32(0x8D97)
/* Constant `GL_ATC_RGBA_EXPLICIT_ALPHA_AMD` for OpenGL format tables. */
GL_ATC_RGBA_EXPLICIT_ALPHA_AMD :: u32(0x8C93)
/* Constant `GL_ATC_RGBA_INTERPOLATED_ALPHA_AMD` for OpenGL format tables. */
GL_ATC_RGBA_INTERPOLATED_ALPHA_AMD :: u32(0x87EE)
/* Constant `GL_ATC_RGB_AMD` for OpenGL format tables. */
GL_ATC_RGB_AMD :: u32(0x8C92)
/* Constant `GL_BGR` for OpenGL format tables. */
GL_BGR :: u32(0x80E0)
/* Constant `GL_BGRA` for OpenGL format tables. */
GL_BGRA :: u32(0x80E1)
/* Constant `GL_BGRA_INTEGER` for OpenGL format tables. */
GL_BGRA_INTEGER :: u32(0x8D9B)
/* Constant `GL_BGR_INTEGER` for OpenGL format tables. */
GL_BGR_INTEGER :: u32(0x8D9A)
/* Constant `GL_BLUE` for OpenGL format tables. */
GL_BLUE :: u32(0x1905)
/* Constant `GL_BLUE_INTEGER` for OpenGL format tables. */
GL_BLUE_INTEGER :: u32(0x8D96)
/* Constant `GL_BYTE` for OpenGL format tables. */
GL_BYTE :: u32(0x1400)
/* Constant `GL_COLOR_INDEX` for OpenGL format tables. */
GL_COLOR_INDEX :: u32(0x1900)
/* Constant `GL_COLOR_INDEX12_EXT` for OpenGL format tables. */
GL_COLOR_INDEX12_EXT :: u32(0x80E6)
/* Constant `GL_COLOR_INDEX16_EXT` for OpenGL format tables. */
GL_COLOR_INDEX16_EXT :: u32(0x80E7)
/* Constant `GL_COLOR_INDEX1_EXT` for OpenGL format tables. */
GL_COLOR_INDEX1_EXT :: u32(0x80E2)
/* Constant `GL_COLOR_INDEX2_EXT` for OpenGL format tables. */
GL_COLOR_INDEX2_EXT :: u32(0x80E3)
/* Constant `GL_COLOR_INDEX4_EXT` for OpenGL format tables. */
GL_COLOR_INDEX4_EXT :: u32(0x80E4)
/* Constant `GL_COLOR_INDEX8_EXT` for OpenGL format tables. */
GL_COLOR_INDEX8_EXT :: u32(0x80E5)
/* Constant `GL_COMPRESSED_ALPHA` for OpenGL format tables. */
GL_COMPRESSED_ALPHA :: u32(0x84E9)
/* Constant `GL_COMPRESSED_INTENSITY` for OpenGL format tables. */
GL_COMPRESSED_INTENSITY :: u32(0x84EC)
/* Constant `GL_COMPRESSED_LUMINANCE` for OpenGL format tables. */
GL_COMPRESSED_LUMINANCE :: u32(0x84EA)
/* Constant `GL_COMPRESSED_LUMINANCE_ALPHA` for OpenGL format tables. */
GL_COMPRESSED_LUMINANCE_ALPHA :: u32(0x84EB)
/* Constant `GL_COMPRESSED_LUMINANCE_ALPHA_LATC2_EXT` for OpenGL format tables. */
GL_COMPRESSED_LUMINANCE_ALPHA_LATC2_EXT :: u32(0x8C72)
/* Constant `GL_COMPRESSED_LUMINANCE_LATC1_EXT` for OpenGL format tables. */
GL_COMPRESSED_LUMINANCE_LATC1_EXT :: u32(0x8C70)
/* Constant `GL_COMPRESSED_R11_EAC` for OpenGL format tables. */
GL_COMPRESSED_R11_EAC :: u32(0x9270)
/* Constant `GL_COMPRESSED_RED` for OpenGL format tables. */
GL_COMPRESSED_RED :: u32(0x8225)
/* Constant `GL_COMPRESSED_RED_RGTC1` for OpenGL format tables. */
GL_COMPRESSED_RED_RGTC1 :: u32(0x8DBB)
/* Constant `GL_COMPRESSED_RG` for OpenGL format tables. */
GL_COMPRESSED_RG :: u32(0x8226)
/* Constant `GL_COMPRESSED_RG11_EAC` for OpenGL format tables. */
GL_COMPRESSED_RG11_EAC :: u32(0x9272)
/* Constant `GL_COMPRESSED_RGB` for OpenGL format tables. */
GL_COMPRESSED_RGB :: u32(0x84ED)
/* Constant `GL_COMPRESSED_RGB8_ETC2` for OpenGL format tables. */
GL_COMPRESSED_RGB8_ETC2 :: u32(0x9274)
/* Constant `GL_COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2` for OpenGL format tables. */
GL_COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2 :: u32(0x9276)
/* Constant `GL_COMPRESSED_RGBA` for OpenGL format tables. */
GL_COMPRESSED_RGBA :: u32(0x84EE)
/* Constant `GL_COMPRESSED_RGBA8_ETC2_EAC` for OpenGL format tables. */
GL_COMPRESSED_RGBA8_ETC2_EAC :: u32(0x9278)
/* Constant `GL_COMPRESSED_RGBA_ASTC_10x10_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_10x10_KHR :: u32(0x93BB)
/* Constant `GL_COMPRESSED_RGBA_ASTC_10x5_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_10x5_KHR :: u32(0x93B8)
/* Constant `GL_COMPRESSED_RGBA_ASTC_10x6_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_10x6_KHR :: u32(0x93B9)
/* Constant `GL_COMPRESSED_RGBA_ASTC_10x8_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_10x8_KHR :: u32(0x93BA)
/* Constant `GL_COMPRESSED_RGBA_ASTC_12x10_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_12x10_KHR :: u32(0x93BC)
/* Constant `GL_COMPRESSED_RGBA_ASTC_12x12_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_12x12_KHR :: u32(0x93BD)
/* Constant `GL_COMPRESSED_RGBA_ASTC_3x3x3_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_3x3x3_OES :: u32(0x93C0)
/* Constant `GL_COMPRESSED_RGBA_ASTC_4x3x3_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_4x3x3_OES :: u32(0x93C1)
/* Constant `GL_COMPRESSED_RGBA_ASTC_4x4_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_4x4_KHR :: u32(0x93B0)
/* Constant `GL_COMPRESSED_RGBA_ASTC_4x4x3_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_4x4x3_OES :: u32(0x93C2)
/* Constant `GL_COMPRESSED_RGBA_ASTC_4x4x4_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_4x4x4_OES :: u32(0x93C3)
/* Constant `GL_COMPRESSED_RGBA_ASTC_5x4_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_5x4_KHR :: u32(0x93B1)
/* Constant `GL_COMPRESSED_RGBA_ASTC_5x4x4_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_5x4x4_OES :: u32(0x93C4)
/* Constant `GL_COMPRESSED_RGBA_ASTC_5x5_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_5x5_KHR :: u32(0x93B2)
/* Constant `GL_COMPRESSED_RGBA_ASTC_5x5x4_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_5x5x4_OES :: u32(0x93C5)
/* Constant `GL_COMPRESSED_RGBA_ASTC_5x5x5_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_5x5x5_OES :: u32(0x93C6)
/* Constant `GL_COMPRESSED_RGBA_ASTC_6x5_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_6x5_KHR :: u32(0x93B3)
/* Constant `GL_COMPRESSED_RGBA_ASTC_6x5x5_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_6x5x5_OES :: u32(0x93C7)
/* Constant `GL_COMPRESSED_RGBA_ASTC_6x6_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_6x6_KHR :: u32(0x93B4)
/* Constant `GL_COMPRESSED_RGBA_ASTC_6x6x5_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_6x6x5_OES :: u32(0x93C8)
/* Constant `GL_COMPRESSED_RGBA_ASTC_6x6x6_OES` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_6x6x6_OES :: u32(0x93C9)
/* Constant `GL_COMPRESSED_RGBA_ASTC_8x5_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_8x5_KHR :: u32(0x93B5)
/* Constant `GL_COMPRESSED_RGBA_ASTC_8x6_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_8x6_KHR :: u32(0x93B6)
/* Constant `GL_COMPRESSED_RGBA_ASTC_8x8_KHR` for OpenGL format tables. */
GL_COMPRESSED_RGBA_ASTC_8x8_KHR :: u32(0x93B7)
/* Constant `GL_COMPRESSED_RGBA_BPTC_UNORM` for OpenGL format tables. */
GL_COMPRESSED_RGBA_BPTC_UNORM :: u32(0x8E8C)
/* Constant `GL_COMPRESSED_RGBA_FXT1_3DFX` for OpenGL format tables. */
GL_COMPRESSED_RGBA_FXT1_3DFX :: u32(0x86B1)
/* Constant `GL_COMPRESSED_RGBA_PVRTC_2BPPV1_IMG` for OpenGL format tables. */
GL_COMPRESSED_RGBA_PVRTC_2BPPV1_IMG :: u32(0x8C03)
/* Constant `GL_COMPRESSED_RGBA_PVRTC_2BPPV2_IMG` for OpenGL format tables. */
GL_COMPRESSED_RGBA_PVRTC_2BPPV2_IMG :: u32(0x9137)
/* Constant `GL_COMPRESSED_RGBA_PVRTC_4BPPV1_IMG` for OpenGL format tables. */
GL_COMPRESSED_RGBA_PVRTC_4BPPV1_IMG :: u32(0x8C02)
/* Constant `GL_COMPRESSED_RGBA_PVRTC_4BPPV2_IMG` for OpenGL format tables. */
GL_COMPRESSED_RGBA_PVRTC_4BPPV2_IMG :: u32(0x9138)
/* Constant `GL_COMPRESSED_RGBA_S3TC_DXT1_EXT` for OpenGL format tables. */
GL_COMPRESSED_RGBA_S3TC_DXT1_EXT :: u32(0x83F1)
/* Constant `GL_COMPRESSED_RGBA_S3TC_DXT3_EXT` for OpenGL format tables. */
GL_COMPRESSED_RGBA_S3TC_DXT3_EXT :: u32(0x83F2)
/* Constant `GL_COMPRESSED_RGBA_S3TC_DXT5_EXT` for OpenGL format tables. */
GL_COMPRESSED_RGBA_S3TC_DXT5_EXT :: u32(0x83F3)
/* Constant `GL_COMPRESSED_RGB_BPTC_SIGNED_FLOAT` for OpenGL format tables. */
GL_COMPRESSED_RGB_BPTC_SIGNED_FLOAT :: u32(0x8E8E)
/* Constant `GL_COMPRESSED_RGB_BPTC_UNSIGNED_FLOAT` for OpenGL format tables. */
GL_COMPRESSED_RGB_BPTC_UNSIGNED_FLOAT :: u32(0x8E8F)
/* Constant `GL_COMPRESSED_RGB_FXT1_3DFX` for OpenGL format tables. */
GL_COMPRESSED_RGB_FXT1_3DFX :: u32(0x86B0)
/* Constant `GL_COMPRESSED_RGB_PVRTC_2BPPV1_IMG` for OpenGL format tables. */
GL_COMPRESSED_RGB_PVRTC_2BPPV1_IMG :: u32(0x8C01)
/* Constant `GL_COMPRESSED_RGB_PVRTC_4BPPV1_IMG` for OpenGL format tables. */
GL_COMPRESSED_RGB_PVRTC_4BPPV1_IMG :: u32(0x8C00)
/* Constant `GL_COMPRESSED_RGB_S3TC_DXT1_EXT` for OpenGL format tables. */
GL_COMPRESSED_RGB_S3TC_DXT1_EXT :: u32(0x83F0)
/* Constant `GL_COMPRESSED_RG_RGTC2` for OpenGL format tables. */
GL_COMPRESSED_RG_RGTC2 :: u32(0x8DBD)
/* Constant `GL_COMPRESSED_SIGNED_LUMINANCE_ALPHA_LATC2_EXT` for OpenGL format tables. */
GL_COMPRESSED_SIGNED_LUMINANCE_ALPHA_LATC2_EXT :: u32(0x8C73)
/* Constant `GL_COMPRESSED_SIGNED_LUMINANCE_LATC1_EXT` for OpenGL format tables. */
GL_COMPRESSED_SIGNED_LUMINANCE_LATC1_EXT :: u32(0x8C71)
/* Constant `GL_COMPRESSED_SIGNED_R11_EAC` for OpenGL format tables. */
GL_COMPRESSED_SIGNED_R11_EAC :: u32(0x9271)
/* Constant `GL_COMPRESSED_SIGNED_RED_RGTC1` for OpenGL format tables. */
GL_COMPRESSED_SIGNED_RED_RGTC1 :: u32(0x8DBC)
/* Constant `GL_COMPRESSED_SIGNED_RG11_EAC` for OpenGL format tables. */
GL_COMPRESSED_SIGNED_RG11_EAC :: u32(0x9273)
/* Constant `GL_COMPRESSED_SIGNED_RG_RGTC2` for OpenGL format tables. */
GL_COMPRESSED_SIGNED_RG_RGTC2 :: u32(0x8DBE)
/* Constant `GL_COMPRESSED_SLUMINANCE` for OpenGL format tables. */
GL_COMPRESSED_SLUMINANCE :: u32(0x8C4A)
/* Constant `GL_COMPRESSED_SLUMINANCE_ALPHA` for OpenGL format tables. */
GL_COMPRESSED_SLUMINANCE_ALPHA :: u32(0x8C4B)
/* Constant `GL_COMPRESSED_SRGB` for OpenGL format tables. */
GL_COMPRESSED_SRGB :: u32(0x8C48)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR :: u32(0x93DB)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR :: u32(0x93D8)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR :: u32(0x93D9)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR :: u32(0x93DA)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR :: u32(0x93DC)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR :: u32(0x93DD)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_3x3x3_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_3x3x3_OES :: u32(0x93E0)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x3x3_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x3x3_OES :: u32(0x93E1)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR :: u32(0x93D0)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x3_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x3_OES :: u32(0x93E2)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x4_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x4_OES :: u32(0x93E3)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR :: u32(0x93D1)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4x4_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4x4_OES :: u32(0x93E4)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR :: u32(0x93D2)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x4_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x4_OES :: u32(0x93E5)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x5_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x5_OES :: u32(0x93E6)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR :: u32(0x93D3)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5x5_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5x5_OES :: u32(0x93E7)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR :: u32(0x93D4)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x5_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x5_OES :: u32(0x93E8)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x6_OES` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x6_OES :: u32(0x93E9)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR :: u32(0x93D5)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR :: u32(0x93D6)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR :: u32(0x93D7)
/* Constant `GL_COMPRESSED_SRGB8_ALPHA8_ETC2_EAC` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ALPHA8_ETC2_EAC :: u32(0x9279)
/* Constant `GL_COMPRESSED_SRGB8_ETC2` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_ETC2 :: u32(0x9275)
/* Constant `GL_COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2` for OpenGL format tables. */
GL_COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2 :: u32(0x9277)
/* Constant `GL_COMPRESSED_SRGB_ALPHA` for OpenGL format tables. */
GL_COMPRESSED_SRGB_ALPHA :: u32(0x8C49)
/* Constant `GL_COMPRESSED_SRGB_ALPHA_BPTC_UNORM` for OpenGL format tables. */
GL_COMPRESSED_SRGB_ALPHA_BPTC_UNORM :: u32(0x8E8D)
/* Constant `GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV1_EXT` for OpenGL format tables. */
GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV1_EXT :: u32(0x8A56)
/* Constant `GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV2_IMG` for OpenGL format tables. */
GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV2_IMG :: u32(0x93F0)
/* Constant `GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV1_EXT` for OpenGL format tables. */
GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV1_EXT :: u32(0x8A57)
/* Constant `GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV2_IMG` for OpenGL format tables. */
GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV2_IMG :: u32(0x93F1)
/* Constant `GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT` for OpenGL format tables. */
GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT :: u32(0x8C4D)
/* Constant `GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT` for OpenGL format tables. */
GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT :: u32(0x8C4E)
/* Constant `GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT` for OpenGL format tables. */
GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT :: u32(0x8C4F)
/* Constant `GL_COMPRESSED_SRGB_PVRTC_2BPPV1_EXT` for OpenGL format tables. */
GL_COMPRESSED_SRGB_PVRTC_2BPPV1_EXT :: u32(0x8A54)
/* Constant `GL_COMPRESSED_SRGB_PVRTC_4BPPV1_EXT` for OpenGL format tables. */
GL_COMPRESSED_SRGB_PVRTC_4BPPV1_EXT :: u32(0x8A55)
/* Constant `GL_COMPRESSED_SRGB_S3TC_DXT1_EXT` for OpenGL format tables. */
GL_COMPRESSED_SRGB_S3TC_DXT1_EXT :: u32(0x8C4C)
/* Constant `GL_DEPTH24_STENCIL8` for OpenGL format tables. */
GL_DEPTH24_STENCIL8 :: u32(0x88F0)
/* Constant `GL_DEPTH32F_STENCIL8` for OpenGL format tables. */
GL_DEPTH32F_STENCIL8 :: u32(0x8CAD)
/* Constant `GL_DEPTH32F_STENCIL8_NV` for OpenGL format tables. */
GL_DEPTH32F_STENCIL8_NV :: u32(0x8DAC)
/* Constant `GL_DEPTH_COMPONENT` for OpenGL format tables. */
GL_DEPTH_COMPONENT :: u32(0x1902)
/* Constant `GL_DEPTH_COMPONENT16` for OpenGL format tables. */
GL_DEPTH_COMPONENT16 :: u32(0x81A5)
/* Constant `GL_DEPTH_COMPONENT24` for OpenGL format tables. */
GL_DEPTH_COMPONENT24 :: u32(0x81A6)
/* Constant `GL_DEPTH_COMPONENT32` for OpenGL format tables. */
GL_DEPTH_COMPONENT32 :: u32(0x81A7)
/* Constant `GL_DEPTH_COMPONENT32F` for OpenGL format tables. */
GL_DEPTH_COMPONENT32F :: u32(0x8CAC)
/* Constant `GL_DEPTH_COMPONENT32F_NV` for OpenGL format tables. */
GL_DEPTH_COMPONENT32F_NV :: u32(0x8DAB)
/* Constant `GL_DEPTH_STENCIL` for OpenGL format tables. */
GL_DEPTH_STENCIL :: u32(0x84F9)
/* Constant `GL_DOUBLE` for OpenGL format tables. */
GL_DOUBLE :: u32(0x140A)
/* Constant `GL_ETC1_RGB8_OES` for OpenGL format tables. */
GL_ETC1_RGB8_OES :: u32(0x8D64)
/* Constant `GL_FLOAT` for OpenGL format tables. */
GL_FLOAT :: u32(0x1406)
/* Constant `GL_FLOAT_32_UNSIGNED_INT_24_8_REV` for OpenGL format tables. */
GL_FLOAT_32_UNSIGNED_INT_24_8_REV :: u32(0x8DAD)
/* Constant `GL_GREEN` for OpenGL format tables. */
GL_GREEN :: u32(0x1904)
/* Constant `GL_GREEN_INTEGER` for OpenGL format tables. */
GL_GREEN_INTEGER :: u32(0x8D95)
/* Constant `GL_HALF_FLOAT` for OpenGL format tables. */
GL_HALF_FLOAT :: u32(0x140B)
/* Constant `GL_HALF_FLOAT_OES` for OpenGL format tables. */
GL_HALF_FLOAT_OES :: u32(0x8D61)
/* Constant `GL_INT` for OpenGL format tables. */
GL_INT :: u32(0x1404)
/* Constant `GL_INT64` for OpenGL format tables. */
GL_INT64 :: u32(0x140E)
/* Constant `GL_INTENSITY` for OpenGL format tables. */
GL_INTENSITY :: u32(0x8049)
/* Constant `GL_INTENSITY12` for OpenGL format tables. */
GL_INTENSITY12 :: u32(0x804C)
/* Constant `GL_INTENSITY16` for OpenGL format tables. */
GL_INTENSITY16 :: u32(0x804D)
/* Constant `GL_INTENSITY16F_ARB` for OpenGL format tables. */
GL_INTENSITY16F_ARB :: u32(0x881D)
/* Constant `GL_INTENSITY16I_EXT` for OpenGL format tables. */
GL_INTENSITY16I_EXT :: u32(0x8D8B)
/* Constant `GL_INTENSITY16UI_EXT` for OpenGL format tables. */
GL_INTENSITY16UI_EXT :: u32(0x8D79)
/* Constant `GL_INTENSITY16_SNORM` for OpenGL format tables. */
GL_INTENSITY16_SNORM :: u32(0x901B)
/* Constant `GL_INTENSITY32F_ARB` for OpenGL format tables. */
GL_INTENSITY32F_ARB :: u32(0x8817)
/* Constant `GL_INTENSITY32I_EXT` for OpenGL format tables. */
GL_INTENSITY32I_EXT :: u32(0x8D85)
/* Constant `GL_INTENSITY32UI_EXT` for OpenGL format tables. */
GL_INTENSITY32UI_EXT :: u32(0x8D73)
/* Constant `GL_INTENSITY4` for OpenGL format tables. */
GL_INTENSITY4 :: u32(0x804A)
/* Constant `GL_INTENSITY8` for OpenGL format tables. */
GL_INTENSITY8 :: u32(0x804B)
/* Constant `GL_INTENSITY8I_EXT` for OpenGL format tables. */
GL_INTENSITY8I_EXT :: u32(0x8D91)
/* Constant `GL_INTENSITY8UI_EXT` for OpenGL format tables. */
GL_INTENSITY8UI_EXT :: u32(0x8D7F)
/* Constant `GL_INTENSITY8_SNORM` for OpenGL format tables. */
GL_INTENSITY8_SNORM :: u32(0x9017)
/* Constant `GL_INVALID_VALUE` for OpenGL format tables. */
GL_INVALID_VALUE :: u32(0x501)
/* Constant `GL_LUMINANCE` for OpenGL format tables. */
GL_LUMINANCE :: u32(0x1909)
/* Constant `GL_LUMINANCE12` for OpenGL format tables. */
GL_LUMINANCE12 :: u32(0x8041)
/* Constant `GL_LUMINANCE12_ALPHA12` for OpenGL format tables. */
GL_LUMINANCE12_ALPHA12 :: u32(0x8047)
/* Constant `GL_LUMINANCE12_ALPHA4` for OpenGL format tables. */
GL_LUMINANCE12_ALPHA4 :: u32(0x8046)
/* Constant `GL_LUMINANCE16` for OpenGL format tables. */
GL_LUMINANCE16 :: u32(0x8042)
/* Constant `GL_LUMINANCE16F_ARB` for OpenGL format tables. */
GL_LUMINANCE16F_ARB :: u32(0x881E)
/* Constant `GL_LUMINANCE16I_EXT` for OpenGL format tables. */
GL_LUMINANCE16I_EXT :: u32(0x8D8C)
/* Constant `GL_LUMINANCE16UI_EXT` for OpenGL format tables. */
GL_LUMINANCE16UI_EXT :: u32(0x8D7A)
/* Constant `GL_LUMINANCE16_ALPHA16` for OpenGL format tables. */
GL_LUMINANCE16_ALPHA16 :: u32(0x8048)
/* Constant `GL_LUMINANCE16_ALPHA16_SNORM` for OpenGL format tables. */
GL_LUMINANCE16_ALPHA16_SNORM :: u32(0x901A)
/* Constant `GL_LUMINANCE16_SNORM` for OpenGL format tables. */
GL_LUMINANCE16_SNORM :: u32(0x9019)
/* Constant `GL_LUMINANCE32F_ARB` for OpenGL format tables. */
GL_LUMINANCE32F_ARB :: u32(0x8818)
/* Constant `GL_LUMINANCE32I_EXT` for OpenGL format tables. */
GL_LUMINANCE32I_EXT :: u32(0x8D86)
/* Constant `GL_LUMINANCE32UI_EXT` for OpenGL format tables. */
GL_LUMINANCE32UI_EXT :: u32(0x8D74)
/* Constant `GL_LUMINANCE4` for OpenGL format tables. */
GL_LUMINANCE4 :: u32(0x803F)
/* Constant `GL_LUMINANCE4_ALPHA4` for OpenGL format tables. */
GL_LUMINANCE4_ALPHA4 :: u32(0x8043)
/* Constant `GL_LUMINANCE4_ALPHA4_EXT` for OpenGL format tables. */
GL_LUMINANCE4_ALPHA4_EXT :: u32(0x8043)
/* Constant `GL_LUMINANCE6_ALPHA2` for OpenGL format tables. */
GL_LUMINANCE6_ALPHA2 :: u32(0x8044)
/* Constant `GL_LUMINANCE8` for OpenGL format tables. */
GL_LUMINANCE8 :: u32(0x8040)
/* Constant `GL_LUMINANCE8I_EXT` for OpenGL format tables. */
GL_LUMINANCE8I_EXT :: u32(0x8D92)
/* Constant `GL_LUMINANCE8UI_EXT` for OpenGL format tables. */
GL_LUMINANCE8UI_EXT :: u32(0x8D80)
/* Constant `GL_LUMINANCE8_ALPHA8` for OpenGL format tables. */
GL_LUMINANCE8_ALPHA8 :: u32(0x8045)
/* Constant `GL_LUMINANCE8_ALPHA8_EXT` for OpenGL format tables. */
GL_LUMINANCE8_ALPHA8_EXT :: u32(0x8045)
/* Constant `GL_LUMINANCE8_ALPHA8_SNORM` for OpenGL format tables. */
GL_LUMINANCE8_ALPHA8_SNORM :: u32(0x9016)
/* Constant `GL_LUMINANCE8_EXT` for OpenGL format tables. */
GL_LUMINANCE8_EXT :: u32(0x8040)
/* Constant `GL_LUMINANCE8_SNORM` for OpenGL format tables. */
GL_LUMINANCE8_SNORM :: u32(0x9015)
/* Constant `GL_LUMINANCE_ALPHA` for OpenGL format tables. */
GL_LUMINANCE_ALPHA :: u32(0x190A)
/* Constant `GL_LUMINANCE_ALPHA16F_ARB` for OpenGL format tables. */
GL_LUMINANCE_ALPHA16F_ARB :: u32(0x881F)
/* Constant `GL_LUMINANCE_ALPHA16I_EXT` for OpenGL format tables. */
GL_LUMINANCE_ALPHA16I_EXT :: u32(0x8D8D)
/* Constant `GL_LUMINANCE_ALPHA16UI_EXT` for OpenGL format tables. */
GL_LUMINANCE_ALPHA16UI_EXT :: u32(0x8D7B)
/* Constant `GL_LUMINANCE_ALPHA32F_ARB` for OpenGL format tables. */
GL_LUMINANCE_ALPHA32F_ARB :: u32(0x8819)
/* Constant `GL_LUMINANCE_ALPHA32I_EXT` for OpenGL format tables. */
GL_LUMINANCE_ALPHA32I_EXT :: u32(0x8D87)
/* Constant `GL_LUMINANCE_ALPHA32UI_EXT` for OpenGL format tables. */
GL_LUMINANCE_ALPHA32UI_EXT :: u32(0x8D75)
/* Constant `GL_LUMINANCE_ALPHA8I_EXT` for OpenGL format tables. */
GL_LUMINANCE_ALPHA8I_EXT :: u32(0x8D93)
/* Constant `GL_LUMINANCE_ALPHA8UI_EXT` for OpenGL format tables. */
GL_LUMINANCE_ALPHA8UI_EXT :: u32(0x8D81)
/* Constant `GL_LUMINANCE_ALPHA_INTEGER` for OpenGL format tables. */
GL_LUMINANCE_ALPHA_INTEGER :: u32(0x8D9D)
/* Constant `GL_LUMINANCE_INTEGER` for OpenGL format tables. */
GL_LUMINANCE_INTEGER :: u32(0x8D9C)
/* Constant `GL_PALETTE4_R5_G6_B5_OES` for OpenGL format tables. */
GL_PALETTE4_R5_G6_B5_OES :: u32(0x8B92)
/* Constant `GL_PALETTE4_RGB5_A1_OES` for OpenGL format tables. */
GL_PALETTE4_RGB5_A1_OES :: u32(0x8B94)
/* Constant `GL_PALETTE4_RGB8_OES` for OpenGL format tables. */
GL_PALETTE4_RGB8_OES :: u32(0x8B90)
/* Constant `GL_PALETTE4_RGBA4_OES` for OpenGL format tables. */
GL_PALETTE4_RGBA4_OES :: u32(0x8B93)
/* Constant `GL_PALETTE4_RGBA8_OES` for OpenGL format tables. */
GL_PALETTE4_RGBA8_OES :: u32(0x8B91)
/* Constant `GL_PALETTE8_R5_G6_B5_OES` for OpenGL format tables. */
GL_PALETTE8_R5_G6_B5_OES :: u32(0x8B97)
/* Constant `GL_PALETTE8_RGB5_A1_OES` for OpenGL format tables. */
GL_PALETTE8_RGB5_A1_OES :: u32(0x8B99)
/* Constant `GL_PALETTE8_RGB8_OES` for OpenGL format tables. */
GL_PALETTE8_RGB8_OES :: u32(0x8B95)
/* Constant `GL_PALETTE8_RGBA4_OES` for OpenGL format tables. */
GL_PALETTE8_RGBA4_OES :: u32(0x8B98)
/* Constant `GL_PALETTE8_RGBA8_OES` for OpenGL format tables. */
GL_PALETTE8_RGBA8_OES :: u32(0x8B96)
/* Constant `GL_R11F_G11F_B10F` for OpenGL format tables. */
GL_R11F_G11F_B10F :: u32(0x8C3A)
/* Constant `GL_R16` for OpenGL format tables. */
GL_R16 :: u32(0x822A)
/* Constant `GL_R16F` for OpenGL format tables. */
GL_R16F :: u32(0x822D)
/* Constant `GL_R16I` for OpenGL format tables. */
GL_R16I :: u32(0x8233)
/* Constant `GL_R16UI` for OpenGL format tables. */
GL_R16UI :: u32(0x8234)
/* Constant `GL_R16_SNORM` for OpenGL format tables. */
GL_R16_SNORM :: u32(0x8F98)
/* Constant `GL_R32F` for OpenGL format tables. */
GL_R32F :: u32(0x822E)
/* Constant `GL_R32I` for OpenGL format tables. */
GL_R32I :: u32(0x8235)
/* Constant `GL_R32UI` for OpenGL format tables. */
GL_R32UI :: u32(0x8236)
/* Constant `GL_R3_G3_B2` for OpenGL format tables. */
GL_R3_G3_B2 :: u32(0x2A10)
/* Constant `GL_R8` for OpenGL format tables. */
GL_R8 :: u32(0x8229)
/* Constant `GL_R8I` for OpenGL format tables. */
GL_R8I :: u32(0x8231)
/* Constant `GL_R8UI` for OpenGL format tables. */
GL_R8UI :: u32(0x8232)
/* Constant `GL_R8_SNORM` for OpenGL format tables. */
GL_R8_SNORM :: u32(0x8F94)
/* Constant `GL_RED` for OpenGL format tables. */
GL_RED :: u32(0x1903)
/* Constant `GL_RED_INTEGER` for OpenGL format tables. */
GL_RED_INTEGER :: u32(0x8D94)
/* Constant `GL_RG` for OpenGL format tables. */
GL_RG :: u32(0x8227)
/* Constant `GL_RG16` for OpenGL format tables. */
GL_RG16 :: u32(0x822C)
/* Constant `GL_RG16F` for OpenGL format tables. */
GL_RG16F :: u32(0x822F)
/* Constant `GL_RG16I` for OpenGL format tables. */
GL_RG16I :: u32(0x8239)
/* Constant `GL_RG16UI` for OpenGL format tables. */
GL_RG16UI :: u32(0x823A)
/* Constant `GL_RG16_SNORM` for OpenGL format tables. */
GL_RG16_SNORM :: u32(0x8F99)
/* Constant `GL_RG32F` for OpenGL format tables. */
GL_RG32F :: u32(0x8230)
/* Constant `GL_RG32I` for OpenGL format tables. */
GL_RG32I :: u32(0x823B)
/* Constant `GL_RG32UI` for OpenGL format tables. */
GL_RG32UI :: u32(0x823C)
/* Constant `GL_RG8` for OpenGL format tables. */
GL_RG8 :: u32(0x822B)
/* Constant `GL_RG8I` for OpenGL format tables. */
GL_RG8I :: u32(0x8237)
/* Constant `GL_RG8UI` for OpenGL format tables. */
GL_RG8UI :: u32(0x8238)
/* Constant `GL_RG8_SNORM` for OpenGL format tables. */
GL_RG8_SNORM :: u32(0x8F95)
/* Constant `GL_RGB` for OpenGL format tables. */
GL_RGB :: u32(0x1907)
/* Constant `GL_RGB10` for OpenGL format tables. */
GL_RGB10 :: u32(0x8052)
/* Constant `GL_RGB10_A2` for OpenGL format tables. */
GL_RGB10_A2 :: u32(0x8059)
/* Constant `GL_RGB10_A2UI` for OpenGL format tables. */
GL_RGB10_A2UI :: u32(0x906F)
/* Constant `GL_RGB12` for OpenGL format tables. */
GL_RGB12 :: u32(0x8053)
/* Constant `GL_RGB16` for OpenGL format tables. */
GL_RGB16 :: u32(0x8054)
/* Constant `GL_RGB16F` for OpenGL format tables. */
GL_RGB16F :: u32(0x881B)
/* Constant `GL_RGB16I` for OpenGL format tables. */
GL_RGB16I :: u32(0x8D89)
/* Constant `GL_RGB16UI` for OpenGL format tables. */
GL_RGB16UI :: u32(0x8D77)
/* Constant `GL_RGB16_SNORM` for OpenGL format tables. */
GL_RGB16_SNORM :: u32(0x8F9A)
/* Constant `GL_RGB32F` for OpenGL format tables. */
GL_RGB32F :: u32(0x8815)
/* Constant `GL_RGB32I` for OpenGL format tables. */
GL_RGB32I :: u32(0x8D83)
/* Constant `GL_RGB32UI` for OpenGL format tables. */
GL_RGB32UI :: u32(0x8D71)
/* Constant `GL_RGB4` for OpenGL format tables. */
GL_RGB4 :: u32(0x804F)
/* Constant `GL_RGB5` for OpenGL format tables. */
GL_RGB5 :: u32(0x8050)
/* Constant `GL_RGB565` for OpenGL format tables. */
GL_RGB565 :: u32(0x8D62)
/* Constant `GL_RGB5_A1` for OpenGL format tables. */
GL_RGB5_A1 :: u32(0x8057)
/* Constant `GL_RGB8` for OpenGL format tables. */
GL_RGB8 :: u32(0x8051)
/* Constant `GL_RGB8I` for OpenGL format tables. */
GL_RGB8I :: u32(0x8D8F)
/* Constant `GL_RGB8UI` for OpenGL format tables. */
GL_RGB8UI :: u32(0x8D7D)
/* Constant `GL_RGB8_SNORM` for OpenGL format tables. */
GL_RGB8_SNORM :: u32(0x8F96)
/* Constant `GL_RGB9_E5` for OpenGL format tables. */
GL_RGB9_E5 :: u32(0x8C3D)
/* Constant `GL_RGBA` for OpenGL format tables. */
GL_RGBA :: u32(0x1908)
/* Constant `GL_RGBA12` for OpenGL format tables. */
GL_RGBA12 :: u32(0x805A)
/* Constant `GL_RGBA16` for OpenGL format tables. */
GL_RGBA16 :: u32(0x805B)
/* Constant `GL_RGBA16F` for OpenGL format tables. */
GL_RGBA16F :: u32(0x881A)
/* Constant `GL_RGBA16I` for OpenGL format tables. */
GL_RGBA16I :: u32(0x8D88)
/* Constant `GL_RGBA16UI` for OpenGL format tables. */
GL_RGBA16UI :: u32(0x8D76)
/* Constant `GL_RGBA16_SNORM` for OpenGL format tables. */
GL_RGBA16_SNORM :: u32(0x8F9B)
/* Constant `GL_RGBA2` for OpenGL format tables. */
GL_RGBA2 :: u32(0x8055)
/* Constant `GL_RGBA32F` for OpenGL format tables. */
GL_RGBA32F :: u32(0x8814)
/* Constant `GL_RGBA32I` for OpenGL format tables. */
GL_RGBA32I :: u32(0x8D82)
/* Constant `GL_RGBA32UI` for OpenGL format tables. */
GL_RGBA32UI :: u32(0x8D70)
/* Constant `GL_RGBA4` for OpenGL format tables. */
GL_RGBA4 :: u32(0x8056)
/* Constant `GL_RGBA8` for OpenGL format tables. */
GL_RGBA8 :: u32(0x8058)
/* Constant `GL_RGBA8I` for OpenGL format tables. */
GL_RGBA8I :: u32(0x8D8E)
/* Constant `GL_RGBA8UI` for OpenGL format tables. */
GL_RGBA8UI :: u32(0x8D7C)
/* Constant `GL_RGBA8_SNORM` for OpenGL format tables. */
GL_RGBA8_SNORM :: u32(0x8F97)
/* Constant `GL_RGBA_INTEGER` for OpenGL format tables. */
GL_RGBA_INTEGER :: u32(0x8D99)
/* Constant `GL_RGB_INTEGER` for OpenGL format tables. */
GL_RGB_INTEGER :: u32(0x8D98)
/* Constant `GL_RG_INTEGER` for OpenGL format tables. */
GL_RG_INTEGER :: u32(0x8228)
/* Constant `GL_SHORT` for OpenGL format tables. */
GL_SHORT :: u32(0x1402)
/* Constant `GL_SLUMINANCE` for OpenGL format tables. */
GL_SLUMINANCE :: u32(0x8C46)
/* Constant `GL_SLUMINANCE8` for OpenGL format tables. */
GL_SLUMINANCE8 :: u32(0x8C47)
/* Constant `GL_SLUMINANCE8_ALPHA8` for OpenGL format tables. */
GL_SLUMINANCE8_ALPHA8 :: u32(0x8C45)
/* Constant `GL_SLUMINANCE_ALPHA` for OpenGL format tables. */
GL_SLUMINANCE_ALPHA :: u32(0x8C44)
/* Constant `GL_SR8` for OpenGL format tables. */
GL_SR8 :: u32(0x8FBD)
/* Constant `GL_SR8_EXT` for OpenGL format tables. */
GL_SR8_EXT :: u32(0x8FBD)
/* Constant `GL_SRG8` for OpenGL format tables. */
GL_SRG8 :: u32(0x8FBE)
/* Constant `GL_SRG8_EXT` for OpenGL format tables. */
GL_SRG8_EXT :: u32(0x8FBE)
/* Constant `GL_SRGB` for OpenGL format tables. */
GL_SRGB :: u32(0x8C40)
/* Constant `GL_SRGB8` for OpenGL format tables. */
GL_SRGB8 :: u32(0x8C41)
/* Constant `GL_SRGB8_ALPHA8` for OpenGL format tables. */
GL_SRGB8_ALPHA8 :: u32(0x8C43)
/* Constant `GL_SRGB_ALPHA` for OpenGL format tables. */
GL_SRGB_ALPHA :: u32(0x8C42)
/* Constant `GL_STENCIL_INDEX` for OpenGL format tables. */
GL_STENCIL_INDEX :: u32(0x1901)
/* Constant `GL_STENCIL_INDEX1` for OpenGL format tables. */
GL_STENCIL_INDEX1 :: u32(0x8D46)
/* Constant `GL_STENCIL_INDEX16` for OpenGL format tables. */
GL_STENCIL_INDEX16 :: u32(0x8D49)
/* Constant `GL_STENCIL_INDEX4` for OpenGL format tables. */
GL_STENCIL_INDEX4 :: u32(0x8D47)
/* Constant `GL_STENCIL_INDEX8` for OpenGL format tables. */
GL_STENCIL_INDEX8 :: u32(0x8D48)
/* Constant `GL_UNSIGNED_BYTE` for OpenGL format tables. */
GL_UNSIGNED_BYTE :: u32(0x1401)
/* Constant `GL_UNSIGNED_BYTE_2_3_3_REV` for OpenGL format tables. */
GL_UNSIGNED_BYTE_2_3_3_REV :: u32(0x8362)
/* Constant `GL_UNSIGNED_BYTE_3_3_2` for OpenGL format tables. */
GL_UNSIGNED_BYTE_3_3_2 :: u32(0x8032)
/* Constant `GL_UNSIGNED_INT` for OpenGL format tables. */
GL_UNSIGNED_INT :: u32(0x1405)
/* Constant `GL_UNSIGNED_INT64` for OpenGL format tables. */
GL_UNSIGNED_INT64 :: u32(0x140F)
/* Constant `GL_UNSIGNED_INT_10F_11F_11F_REV` for OpenGL format tables. */
GL_UNSIGNED_INT_10F_11F_11F_REV :: u32(0x8C3B)
/* Constant `GL_UNSIGNED_INT_10_10_10_2` for OpenGL format tables. */
GL_UNSIGNED_INT_10_10_10_2 :: u32(0x8036)
/* Constant `GL_UNSIGNED_INT_24_8` for OpenGL format tables. */
GL_UNSIGNED_INT_24_8 :: u32(0x84FA)
/* Constant `GL_UNSIGNED_INT_2_10_10_10_REV` for OpenGL format tables. */
GL_UNSIGNED_INT_2_10_10_10_REV :: u32(0x8368)
/* Constant `GL_UNSIGNED_INT_5_9_9_9_REV` for OpenGL format tables. */
GL_UNSIGNED_INT_5_9_9_9_REV :: u32(0x8C3E)
/* Constant `GL_UNSIGNED_INT_8_8_8_8` for OpenGL format tables. */
GL_UNSIGNED_INT_8_8_8_8 :: u32(0x8035)
/* Constant `GL_UNSIGNED_INT_8_8_8_8_REV` for OpenGL format tables. */
GL_UNSIGNED_INT_8_8_8_8_REV :: u32(0x8367)
/* Constant `GL_UNSIGNED_SHORT` for OpenGL format tables. */
GL_UNSIGNED_SHORT :: u32(0x1403)
/* Constant `GL_UNSIGNED_SHORT_1_5_5_5_REV` for OpenGL format tables. */
GL_UNSIGNED_SHORT_1_5_5_5_REV :: u32(0x8366)
/* Constant `GL_UNSIGNED_SHORT_4_4_4_4` for OpenGL format tables. */
GL_UNSIGNED_SHORT_4_4_4_4 :: u32(0x8033)
/* Constant `GL_UNSIGNED_SHORT_4_4_4_4_REV` for OpenGL format tables. */
GL_UNSIGNED_SHORT_4_4_4_4_REV :: u32(0x8365)
/* Constant `GL_UNSIGNED_SHORT_5_5_5_1` for OpenGL format tables. */
GL_UNSIGNED_SHORT_5_5_5_1 :: u32(0x8034)
/* Constant `GL_UNSIGNED_SHORT_5_6_5` for OpenGL format tables. */
GL_UNSIGNED_SHORT_5_6_5 :: u32(0x8363)
/* Constant `GL_UNSIGNED_SHORT_5_6_5_REV` for OpenGL format tables. */
GL_UNSIGNED_SHORT_5_6_5_REV :: u32(0x8364)

/* Returns the GL format paired with an internal format. */
gl_format_from_internal_format :: proc(internal_format: u32) -> u32 {
    switch internal_format {
    case GL_R8:
        return GL_RED
    case GL_RG8:
        return GL_RG
    case GL_RGB8:
        return GL_RGB
    case GL_RGBA8:
        return GL_RGBA
    case GL_R8_SNORM:
        return GL_RED
    case GL_RG8_SNORM:
        return GL_RG
    case GL_RGB8_SNORM:
        return GL_RGB
    case GL_RGBA8_SNORM:
        return GL_RGBA
    case GL_R8UI:
        return GL_RED
    case GL_RG8UI:
        return GL_RG
    case GL_RGB8UI:
        return GL_RGB
    case GL_RGBA8UI:
        return GL_RGBA
    case GL_R8I:
        return GL_RED
    case GL_RG8I:
        return GL_RG
    case GL_RGB8I:
        return GL_RGB
    case GL_RGBA8I:
        return GL_RGBA
    case GL_SR8:
        return GL_RED
    case GL_SRG8:
        return GL_RG
    case GL_SRGB8:
        return GL_RGB
    case GL_SRGB8_ALPHA8:
        return GL_RGBA
    case GL_R16:
        return GL_RED
    case GL_RG16:
        return GL_RG
    case GL_RGB16:
        return GL_RGB
    case GL_RGBA16:
        return GL_RGBA
    case GL_R16_SNORM:
        return GL_RED
    case GL_RG16_SNORM:
        return GL_RG
    case GL_RGB16_SNORM:
        return GL_RGB
    case GL_RGBA16_SNORM:
        return GL_RGBA
    case GL_R16UI:
        return GL_RED
    case GL_RG16UI:
        return GL_RG
    case GL_RGB16UI:
        return GL_RGB
    case GL_RGBA16UI:
        return GL_RGBA
    case GL_R16I:
        return GL_RED
    case GL_RG16I:
        return GL_RG
    case GL_RGB16I:
        return GL_RGB
    case GL_RGBA16I:
        return GL_RGBA
    case GL_R16F:
        return GL_RED
    case GL_RG16F:
        return GL_RG
    case GL_RGB16F:
        return GL_RGB
    case GL_RGBA16F:
        return GL_RGBA
    case GL_R32UI:
        return GL_RED
    case GL_RG32UI:
        return GL_RG
    case GL_RGB32UI:
        return GL_RGB
    case GL_RGBA32UI:
        return GL_RGBA
    case GL_R32I:
        return GL_RED
    case GL_RG32I:
        return GL_RG
    case GL_RGB32I:
        return GL_RGB
    case GL_RGBA32I:
        return GL_RGBA
    case GL_R32F:
        return GL_RED
    case GL_RG32F:
        return GL_RG
    case GL_RGB32F:
        return GL_RGB
    case GL_RGBA32F:
        return GL_RGBA
    case GL_R3_G3_B2:
        return GL_RGB
    case GL_RGB4:
        return GL_RGB
    case GL_RGB5:
        return GL_RGB
    case GL_RGB565:
        return GL_RGB
    case GL_RGB10:
        return GL_RGB
    case GL_RGB12:
        return GL_RGB
    case GL_RGBA2:
        return GL_RGBA
    case GL_RGBA4:
        return GL_RGBA
    case GL_RGBA12:
        return GL_RGBA
    case GL_RGB5_A1:
        return GL_RGBA
    case GL_RGB10_A2:
        return GL_RGBA
    case GL_RGB10_A2UI:
        return GL_RGBA
    case GL_R11F_G11F_B10F:
        return GL_RGB
    case GL_RGB9_E5:
        return GL_RGB
    case GL_COMPRESSED_RGB_S3TC_DXT1_EXT:
        return GL_RGB
    case GL_COMPRESSED_RGBA_S3TC_DXT1_EXT:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_S3TC_DXT5_EXT:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_S3TC_DXT3_EXT:
        return GL_RGBA
    case GL_COMPRESSED_SRGB_S3TC_DXT1_EXT:
        return GL_RGB
    case GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT:
        return GL_RGBA
    case GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT:
        return GL_RGBA
    case GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT:
        return GL_RGBA
    case GL_COMPRESSED_LUMINANCE_LATC1_EXT:
        return GL_RED
    case GL_COMPRESSED_LUMINANCE_ALPHA_LATC2_EXT:
        return GL_RG
    case GL_COMPRESSED_SIGNED_LUMINANCE_LATC1_EXT:
        return GL_RED
    case GL_COMPRESSED_SIGNED_LUMINANCE_ALPHA_LATC2_EXT:
        return GL_RG
    case GL_COMPRESSED_RED_RGTC1:
        return GL_RED
    case GL_COMPRESSED_RG_RGTC2:
        return GL_RG
    case GL_COMPRESSED_SIGNED_RED_RGTC1:
        return GL_RED
    case GL_COMPRESSED_SIGNED_RG_RGTC2:
        return GL_RG
    case GL_COMPRESSED_RGB_BPTC_UNSIGNED_FLOAT:
        return GL_RGB
    case GL_COMPRESSED_RGB_BPTC_SIGNED_FLOAT:
        return GL_RGB
    case GL_COMPRESSED_RGBA_BPTC_UNORM:
        return GL_RGBA
    case GL_COMPRESSED_SRGB_ALPHA_BPTC_UNORM:
        return GL_RGBA
    case GL_ETC1_RGB8_OES:
        return GL_RGB
    case GL_COMPRESSED_RGB8_ETC2:
        return GL_RGB
    case GL_COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2:
        return GL_RGBA
    case GL_COMPRESSED_RGBA8_ETC2_EAC:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ETC2:
        return GL_RGB
    case GL_COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ETC2_EAC:
        return GL_RGBA
    case GL_COMPRESSED_R11_EAC:
        return GL_RED
    case GL_COMPRESSED_RG11_EAC:
        return GL_RG
    case GL_COMPRESSED_SIGNED_R11_EAC:
        return GL_RED
    case GL_COMPRESSED_SIGNED_RG11_EAC:
        return GL_RG
    case GL_COMPRESSED_RGB_PVRTC_2BPPV1_IMG:
        return GL_RGB
    case GL_COMPRESSED_RGB_PVRTC_4BPPV1_IMG:
        return GL_RGB
    case GL_COMPRESSED_RGBA_PVRTC_2BPPV1_IMG:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_PVRTC_4BPPV1_IMG:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_PVRTC_2BPPV2_IMG:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_PVRTC_4BPPV2_IMG:
        return GL_RGBA
    case GL_COMPRESSED_SRGB_PVRTC_2BPPV1_EXT:
        return GL_RGB
    case GL_COMPRESSED_SRGB_PVRTC_4BPPV1_EXT:
        return GL_RGB
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV1_EXT:
        return GL_RGBA
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV1_EXT:
        return GL_RGBA
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV2_IMG:
        return GL_RGBA
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV2_IMG:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_4x4_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_5x4_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_5x5_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_6x5_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_6x6_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_8x5_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_8x6_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_8x8_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_10x5_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_10x6_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_10x8_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_10x10_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_12x10_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_12x12_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_3x3x3_OES:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_4x3x3_OES:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_4x4x3_OES:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_4x4x4_OES:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_5x4x4_OES:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_5x5x4_OES:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_5x5x5_OES:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_6x5x5_OES:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_6x6x5_OES:
        return GL_RGBA
    case GL_COMPRESSED_RGBA_ASTC_6x6x6_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_3x3x3_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x3x3_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x3_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x4_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4x4_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x4_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x5_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5x5_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x5_OES:
        return GL_RGBA
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x6_OES:
        return GL_RGBA
    case GL_ATC_RGB_AMD:
        return GL_RGB
    case GL_ATC_RGBA_EXPLICIT_ALPHA_AMD:
        return GL_RGBA
    case GL_ATC_RGBA_INTERPOLATED_ALPHA_AMD:
        return GL_RGBA
    case GL_PALETTE4_RGB8_OES:
        return GL_RGB
    case GL_PALETTE4_RGBA8_OES:
        return GL_RGBA
    case GL_PALETTE4_R5_G6_B5_OES:
        return GL_RGB
    case GL_PALETTE4_RGBA4_OES:
        return GL_RGBA
    case GL_PALETTE4_RGB5_A1_OES:
        return GL_RGBA
    case GL_PALETTE8_RGB8_OES:
        return GL_RGB
    case GL_PALETTE8_RGBA8_OES:
        return GL_RGBA
    case GL_PALETTE8_R5_G6_B5_OES:
        return GL_RGB
    case GL_PALETTE8_RGBA4_OES:
        return GL_RGBA
    case GL_PALETTE8_RGB5_A1_OES:
        return GL_RGBA
    case GL_DEPTH_COMPONENT16:
        return GL_DEPTH_COMPONENT
    case GL_DEPTH_COMPONENT24:
        return GL_DEPTH_COMPONENT
    case GL_DEPTH_COMPONENT32:
        return GL_DEPTH_COMPONENT
    case GL_DEPTH_COMPONENT32F:
        return GL_DEPTH_COMPONENT
    case GL_DEPTH_COMPONENT32F_NV:
        return GL_DEPTH_COMPONENT
    case GL_STENCIL_INDEX1:
        return GL_STENCIL_INDEX
    case GL_STENCIL_INDEX4:
        return GL_STENCIL_INDEX
    case GL_STENCIL_INDEX8:
        return GL_STENCIL_INDEX
    case GL_STENCIL_INDEX16:
        return GL_STENCIL_INDEX
    case GL_DEPTH24_STENCIL8:
        return GL_DEPTH_STENCIL
    case GL_DEPTH32F_STENCIL8:
        return GL_DEPTH_STENCIL
    case GL_DEPTH32F_STENCIL8_NV:
        return GL_DEPTH_STENCIL
    case:
        return GL_INVALID_VALUE
    }
}

/* Returns the GL type paired with an internal format. */
gl_type_from_internal_format :: proc(internal_format: u32) -> u32 {
    switch internal_format {
    case GL_R8:
        return GL_UNSIGNED_BYTE
    case GL_RG8:
        return GL_UNSIGNED_BYTE
    case GL_RGB8:
        return GL_UNSIGNED_BYTE
    case GL_RGBA8:
        return GL_UNSIGNED_BYTE
    case GL_R8_SNORM:
        return GL_BYTE
    case GL_RG8_SNORM:
        return GL_BYTE
    case GL_RGB8_SNORM:
        return GL_BYTE
    case GL_RGBA8_SNORM:
        return GL_BYTE
    case GL_R8UI:
        return GL_UNSIGNED_BYTE
    case GL_RG8UI:
        return GL_UNSIGNED_BYTE
    case GL_RGB8UI:
        return GL_UNSIGNED_BYTE
    case GL_RGBA8UI:
        return GL_UNSIGNED_BYTE
    case GL_R8I:
        return GL_BYTE
    case GL_RG8I:
        return GL_BYTE
    case GL_RGB8I:
        return GL_BYTE
    case GL_RGBA8I:
        return GL_BYTE
    case GL_SR8:
        return GL_UNSIGNED_BYTE
    case GL_SRG8:
        return GL_UNSIGNED_BYTE
    case GL_SRGB8:
        return GL_UNSIGNED_BYTE
    case GL_SRGB8_ALPHA8:
        return GL_UNSIGNED_BYTE
    case GL_R16:
        return GL_UNSIGNED_SHORT
    case GL_RG16:
        return GL_UNSIGNED_SHORT
    case GL_RGB16:
        return GL_UNSIGNED_SHORT
    case GL_RGBA16:
        return GL_UNSIGNED_SHORT
    case GL_R16_SNORM:
        return GL_SHORT
    case GL_RG16_SNORM:
        return GL_SHORT
    case GL_RGB16_SNORM:
        return GL_SHORT
    case GL_RGBA16_SNORM:
        return GL_SHORT
    case GL_R16UI:
        return GL_UNSIGNED_SHORT
    case GL_RG16UI:
        return GL_UNSIGNED_SHORT
    case GL_RGB16UI:
        return GL_UNSIGNED_SHORT
    case GL_RGBA16UI:
        return GL_UNSIGNED_SHORT
    case GL_R16I:
        return GL_SHORT
    case GL_RG16I:
        return GL_SHORT
    case GL_RGB16I:
        return GL_SHORT
    case GL_RGBA16I:
        return GL_SHORT
    case GL_R16F:
        return GL_HALF_FLOAT
    case GL_RG16F:
        return GL_HALF_FLOAT
    case GL_RGB16F:
        return GL_HALF_FLOAT
    case GL_RGBA16F:
        return GL_HALF_FLOAT
    case GL_R32UI:
        return GL_UNSIGNED_INT
    case GL_RG32UI:
        return GL_UNSIGNED_INT
    case GL_RGB32UI:
        return GL_UNSIGNED_INT
    case GL_RGBA32UI:
        return GL_UNSIGNED_INT
    case GL_R32I:
        return GL_INT
    case GL_RG32I:
        return GL_INT
    case GL_RGB32I:
        return GL_INT
    case GL_RGBA32I:
        return GL_INT
    case GL_R32F:
        return GL_FLOAT
    case GL_RG32F:
        return GL_FLOAT
    case GL_RGB32F:
        return GL_FLOAT
    case GL_RGBA32F:
        return GL_FLOAT
    case GL_R3_G3_B2:
        return GL_UNSIGNED_BYTE_2_3_3_REV
    case GL_RGB4:
        return GL_UNSIGNED_SHORT_4_4_4_4
    case GL_RGB5:
        return GL_UNSIGNED_SHORT_5_5_5_1
    case GL_RGB565:
        return GL_UNSIGNED_SHORT_5_6_5
    case GL_RGB10:
        return GL_UNSIGNED_INT_10_10_10_2
    case GL_RGB12:
        return GL_UNSIGNED_SHORT
    case GL_RGBA2:
        return GL_UNSIGNED_BYTE
    case GL_RGBA4:
        return GL_UNSIGNED_SHORT_4_4_4_4
    case GL_RGBA12:
        return GL_UNSIGNED_SHORT
    case GL_RGB5_A1:
        return GL_UNSIGNED_SHORT_5_5_5_1
    case GL_RGB10_A2:
        return GL_UNSIGNED_INT_2_10_10_10_REV
    case GL_RGB10_A2UI:
        return GL_UNSIGNED_INT_2_10_10_10_REV
    case GL_R11F_G11F_B10F:
        return GL_UNSIGNED_INT_10F_11F_11F_REV
    case GL_RGB9_E5:
        return GL_UNSIGNED_INT_5_9_9_9_REV
    case GL_COMPRESSED_RGB_S3TC_DXT1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_S3TC_DXT1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_S3TC_DXT5_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_S3TC_DXT3_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_S3TC_DXT1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_LUMINANCE_LATC1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_LUMINANCE_ALPHA_LATC2_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SIGNED_LUMINANCE_LATC1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SIGNED_LUMINANCE_ALPHA_LATC2_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RED_RGTC1:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RG_RGTC2:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SIGNED_RED_RGTC1:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SIGNED_RG_RGTC2:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGB_BPTC_UNSIGNED_FLOAT:
        return GL_FLOAT
    case GL_COMPRESSED_RGB_BPTC_SIGNED_FLOAT:
        return GL_FLOAT
    case GL_COMPRESSED_RGBA_BPTC_UNORM:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_ALPHA_BPTC_UNORM:
        return GL_UNSIGNED_BYTE
    case GL_ETC1_RGB8_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGB8_ETC2:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA8_ETC2_EAC:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ETC2:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ETC2_EAC:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_R11_EAC:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RG11_EAC:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SIGNED_R11_EAC:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SIGNED_RG11_EAC:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGB_PVRTC_2BPPV1_IMG:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGB_PVRTC_4BPPV1_IMG:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_PVRTC_2BPPV1_IMG:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_PVRTC_4BPPV1_IMG:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_PVRTC_2BPPV2_IMG:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_PVRTC_4BPPV2_IMG:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_PVRTC_2BPPV1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_PVRTC_4BPPV1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV1_EXT:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV2_IMG:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV2_IMG:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_4x4_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_5x4_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_5x5_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_6x5_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_6x6_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_8x5_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_8x6_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_8x8_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_10x5_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_10x6_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_10x8_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_10x10_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_12x10_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_12x12_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_3x3x3_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_4x3x3_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_4x4x3_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_4x4x4_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_5x4x4_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_5x5x4_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_5x5x5_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_6x5x5_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_6x6x5_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_RGBA_ASTC_6x6x6_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_3x3x3_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x3x3_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x3_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x4_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4x4_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x4_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x5_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5x5_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x5_OES:
        return GL_UNSIGNED_BYTE
    case GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x6_OES:
        return GL_UNSIGNED_BYTE
    case GL_ATC_RGB_AMD:
        return GL_UNSIGNED_BYTE
    case GL_ATC_RGBA_EXPLICIT_ALPHA_AMD:
        return GL_UNSIGNED_BYTE
    case GL_ATC_RGBA_INTERPOLATED_ALPHA_AMD:
        return GL_UNSIGNED_BYTE
    case GL_PALETTE4_RGB8_OES:
        return GL_UNSIGNED_BYTE
    case GL_PALETTE4_RGBA8_OES:
        return GL_UNSIGNED_BYTE
    case GL_PALETTE4_R5_G6_B5_OES:
        return GL_UNSIGNED_SHORT_5_6_5
    case GL_PALETTE4_RGBA4_OES:
        return GL_UNSIGNED_SHORT_4_4_4_4
    case GL_PALETTE4_RGB5_A1_OES:
        return GL_UNSIGNED_SHORT_5_5_5_1
    case GL_PALETTE8_RGB8_OES:
        return GL_UNSIGNED_BYTE
    case GL_PALETTE8_RGBA8_OES:
        return GL_UNSIGNED_BYTE
    case GL_PALETTE8_R5_G6_B5_OES:
        return GL_UNSIGNED_SHORT_5_6_5
    case GL_PALETTE8_RGBA4_OES:
        return GL_UNSIGNED_SHORT_4_4_4_4
    case GL_PALETTE8_RGB5_A1_OES:
        return GL_UNSIGNED_SHORT_5_5_5_1
    case GL_DEPTH_COMPONENT16:
        return GL_UNSIGNED_SHORT
    case GL_DEPTH_COMPONENT24:
        return GL_UNSIGNED_INT_24_8
    case GL_DEPTH_COMPONENT32:
        return GL_UNSIGNED_INT
    case GL_DEPTH_COMPONENT32F:
        return GL_FLOAT
    case GL_DEPTH_COMPONENT32F_NV:
        return GL_FLOAT
    case GL_STENCIL_INDEX1:
        return GL_UNSIGNED_BYTE
    case GL_STENCIL_INDEX4:
        return GL_UNSIGNED_BYTE
    case GL_STENCIL_INDEX8:
        return GL_UNSIGNED_BYTE
    case GL_STENCIL_INDEX16:
        return GL_UNSIGNED_SHORT
    case GL_DEPTH24_STENCIL8:
        return GL_UNSIGNED_INT_24_8
    case GL_DEPTH32F_STENCIL8:
        return GL_FLOAT_32_UNSIGNED_INT_24_8_REV
    case GL_DEPTH32F_STENCIL8_NV:
        return GL_FLOAT_32_UNSIGNED_INT_24_8_REV
    case:
        return GL_INVALID_VALUE
    }
}

/* Returns the component byte size for a GL type value. */
gl_type_size_from_type :: proc(value: u32) -> u32 {
    switch value {
    case GL_BYTE, GL_UNSIGNED_BYTE, GL_UNSIGNED_BYTE_3_3_2, GL_UNSIGNED_BYTE_2_3_3_REV:
        return 1
    case GL_SHORT, GL_UNSIGNED_SHORT, GL_UNSIGNED_SHORT_5_6_5, GL_UNSIGNED_SHORT_4_4_4_4, GL_UNSIGNED_SHORT_5_5_5_1, GL_UNSIGNED_SHORT_5_6_5_REV, GL_UNSIGNED_SHORT_4_4_4_4_REV, GL_UNSIGNED_SHORT_1_5_5_5_REV, GL_HALF_FLOAT:
        return 2
    case GL_INT, GL_UNSIGNED_INT, GL_UNSIGNED_INT_8_8_8_8, GL_UNSIGNED_INT_8_8_8_8_REV, GL_UNSIGNED_INT_10_10_10_2, GL_UNSIGNED_INT_2_10_10_10_REV, GL_UNSIGNED_INT_24_8, GL_UNSIGNED_INT_10F_11F_11F_REV, GL_UNSIGNED_INT_5_9_9_9_REV, GL_FLOAT, GL_FLOAT_32_UNSIGNED_INT_24_8_REV:
        return 4
    case:
        return GL_INVALID_VALUE
    }
}

/* Computes the block layout of a GL internal format. */
gl_format_size_from_internal_format :: proc(internal_format: u32) -> Format_Size {
    switch internal_format {
    case GL_R8, GL_R8_SNORM, GL_R8UI, GL_R8I, GL_SR8:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(8)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RG8, GL_RG8_SNORM, GL_RG8UI, GL_RG8I, GL_SRG8:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(16)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB8, GL_RGB8_SNORM, GL_RGB8UI, GL_RGB8I, GL_SRGB8:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(24)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGBA8, GL_RGBA8_SNORM, GL_RGBA8UI, GL_RGBA8I, GL_SRGB8_ALPHA8:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_R16, GL_R16_SNORM, GL_R16UI, GL_R16I, GL_R16F:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(16)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RG16, GL_RG16_SNORM, GL_RG16UI, GL_RG16I, GL_RG16F:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB16, GL_RGB16_SNORM, GL_RGB16UI, GL_RGB16I, GL_RGB16F:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(48)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGBA16, GL_RGBA16_SNORM, GL_RGBA16UI, GL_RGBA16I, GL_RGBA16F:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_R32UI, GL_R32I, GL_R32F:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RG32UI, GL_RG32I, GL_RG32F:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB32UI, GL_RGB32I, GL_RGB32F:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(96)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGBA32UI, GL_RGBA32I, GL_RGBA32F:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_R3_G3_B2:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(8)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB4:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(12)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB5:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(16)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB565:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(16)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB10:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB12:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(36)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGBA2:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(8)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGBA4:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(16)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGBA12:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(48)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB5_A1:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB10_A2:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_RGB10_A2UI:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_R11F_G11F_B10F, GL_RGB9_E5:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Packed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGB_S3TC_DXT1_EXT, GL_COMPRESSED_RGBA_S3TC_DXT1_EXT, GL_COMPRESSED_SRGB_S3TC_DXT1_EXT, GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_S3TC_DXT5_EXT, GL_COMPRESSED_RGBA_S3TC_DXT3_EXT, GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT, GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_LUMINANCE_LATC1_EXT, GL_COMPRESSED_SIGNED_LUMINANCE_LATC1_EXT:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_LUMINANCE_ALPHA_LATC2_EXT, GL_COMPRESSED_SIGNED_LUMINANCE_ALPHA_LATC2_EXT:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RED_RGTC1, GL_COMPRESSED_SIGNED_RED_RGTC1:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RG_RGTC2, GL_COMPRESSED_SIGNED_RG_RGTC2:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGB_BPTC_UNSIGNED_FLOAT, GL_COMPRESSED_RGB_BPTC_SIGNED_FLOAT, GL_COMPRESSED_RGBA_BPTC_UNORM, GL_COMPRESSED_SRGB_ALPHA_BPTC_UNORM:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_ETC1_RGB8_OES, GL_COMPRESSED_RGB8_ETC2, GL_COMPRESSED_SRGB8_ETC2, GL_COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2, GL_COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA8_ETC2_EAC, GL_COMPRESSED_SRGB8_ALPHA8_ETC2_EAC:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_R11_EAC, GL_COMPRESSED_SIGNED_R11_EAC:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RG11_EAC, GL_COMPRESSED_SIGNED_RG11_EAC:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGB_PVRTC_2BPPV1_IMG, GL_COMPRESSED_SRGB_PVRTC_2BPPV1_EXT, GL_COMPRESSED_RGBA_PVRTC_2BPPV1_IMG, GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV1_EXT:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(8)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        out.min_blocks_x = u32(2)
        out.min_blocks_y = u32(2)
        return out
    case GL_COMPRESSED_RGB_PVRTC_4BPPV1_IMG, GL_COMPRESSED_SRGB_PVRTC_4BPPV1_EXT, GL_COMPRESSED_RGBA_PVRTC_4BPPV1_IMG, GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV1_EXT:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        out.min_blocks_x = u32(2)
        out.min_blocks_y = u32(2)
        return out
    case GL_COMPRESSED_RGBA_PVRTC_2BPPV2_IMG, GL_COMPRESSED_SRGB_ALPHA_PVRTC_2BPPV2_IMG:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(8)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_PVRTC_4BPPV2_IMG, GL_COMPRESSED_SRGB_ALPHA_PVRTC_4BPPV2_IMG:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_4x4_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_5x4_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(5)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_5x5_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(5)
        out.block_height = u32(5)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_6x5_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(6)
        out.block_height = u32(5)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_6x6_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(6)
        out.block_height = u32(6)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_8x5_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(8)
        out.block_height = u32(5)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_8x6_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(8)
        out.block_height = u32(6)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_8x8_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(8)
        out.block_height = u32(8)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_10x5_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(10)
        out.block_height = u32(5)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_10x6_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(10)
        out.block_height = u32(6)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_10x8_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(10)
        out.block_height = u32(8)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_10x10_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(10)
        out.block_height = u32(10)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_12x10_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(12)
        out.block_height = u32(10)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_12x12_KHR, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(12)
        out.block_height = u32(12)
        out.block_depth = u32(1)
        return out
    case GL_COMPRESSED_RGBA_ASTC_3x3x3_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_3x3x3_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(3)
        out.block_height = u32(3)
        out.block_depth = u32(3)
        return out
    case GL_COMPRESSED_RGBA_ASTC_4x3x3_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x3x3_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(3)
        out.block_depth = u32(3)
        return out
    case GL_COMPRESSED_RGBA_ASTC_4x4x3_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x3_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(3)
        return out
    case GL_COMPRESSED_RGBA_ASTC_4x4x4_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4x4_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(4)
        return out
    case GL_COMPRESSED_RGBA_ASTC_5x4x4_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4x4_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(5)
        out.block_height = u32(4)
        out.block_depth = u32(4)
        return out
    case GL_COMPRESSED_RGBA_ASTC_5x5x4_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x4_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(5)
        out.block_height = u32(5)
        out.block_depth = u32(4)
        return out
    case GL_COMPRESSED_RGBA_ASTC_5x5x5_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5x5_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(5)
        out.block_height = u32(5)
        out.block_depth = u32(5)
        return out
    case GL_COMPRESSED_RGBA_ASTC_6x5x5_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5x5_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(6)
        out.block_height = u32(5)
        out.block_depth = u32(5)
        return out
    case GL_COMPRESSED_RGBA_ASTC_6x6x5_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x5_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(6)
        out.block_height = u32(6)
        out.block_depth = u32(5)
        return out
    case GL_COMPRESSED_RGBA_ASTC_6x6x6_OES, GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6x6_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(6)
        out.block_height = u32(6)
        out.block_depth = u32(6)
        return out
    case GL_ATC_RGB_AMD:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_ATC_RGBA_EXPLICIT_ALPHA_AMD, GL_ATC_RGBA_INTERPOLATED_ALPHA_AMD:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Compressed}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(128)
        out.block_width = u32(4)
        out.block_height = u32(4)
        out.block_depth = u32(1)
        return out
    case GL_PALETTE4_RGB8_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Palettized}
        out.palette_size_in_bits = u32(384)
        out.block_size_in_bits = u32(4)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_PALETTE4_RGBA8_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Palettized}
        out.palette_size_in_bits = u32(512)
        out.block_size_in_bits = u32(4)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_PALETTE4_R5_G6_B5_OES, GL_PALETTE4_RGBA4_OES, GL_PALETTE4_RGB5_A1_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Palettized}
        out.palette_size_in_bits = u32(256)
        out.block_size_in_bits = u32(4)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_PALETTE8_RGB8_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Palettized}
        out.palette_size_in_bits = u32(6144)
        out.block_size_in_bits = u32(8)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_PALETTE8_RGBA8_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Palettized}
        out.palette_size_in_bits = u32(8192)
        out.block_size_in_bits = u32(8)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_PALETTE8_R5_G6_B5_OES, GL_PALETTE8_RGBA4_OES, GL_PALETTE8_RGB5_A1_OES:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Palettized}
        out.palette_size_in_bits = u32(4096)
        out.block_size_in_bits = u32(8)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_DEPTH_COMPONENT16:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Depth}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(16)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_DEPTH_COMPONENT24, GL_DEPTH_COMPONENT32, GL_DEPTH_COMPONENT32F, GL_DEPTH_COMPONENT32F_NV:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Depth}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_STENCIL_INDEX1:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Stencil}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(1)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_STENCIL_INDEX4:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Stencil}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(4)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_STENCIL_INDEX8:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Stencil}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(8)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_STENCIL_INDEX16:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Stencil}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(16)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_DEPTH24_STENCIL8:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Depth, .Stencil}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(32)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case GL_DEPTH32F_STENCIL8, GL_DEPTH32F_STENCIL8_NV:
        out := Format_Size{min_blocks_x = 1, min_blocks_y = 1}
        out.flags = {.Depth, .Stencil}
        out.palette_size_in_bits = u32(0)
        out.block_size_in_bits = u32(64)
        out.block_width = u32(1)
        out.block_height = u32(1)
        out.block_depth = u32(1)
        return out
    case:
        return Format_Size{min_blocks_x = 1, min_blocks_y = 1}
    }
}

/* Returns the display name of a GL format value, or its hex value. */
gl_format_string :: proc(format: u32) -> string {
    switch format {
    case 0:
        return "0 (Compressed)"
    case 6402:
        return "GL_DEPTH_COMPONENT"
    case 34041:
        return "GL_DEPTH_STENCIL"
    case 6401:
        return "GL_STENCIL_INDEX"
    case 6403:
        return "GL_RED"
    case 33319:
        return "GL_RG"
    case 6407:
        return "GL_RGB"
    case 6408:
        return "GL_RGBA"
    case 6404:
        return "GL_GREEN"
    case 6405:
        return "GL_BLUE"
    case 32992:
        return "GL_BGR"
    case 32993:
        return "GL_BGRA"
    case 36244:
        return "GL_RED_INTEGER"
    case 36245:
        return "GL_GREEN_INTEGER"
    case 36246:
        return "GL_BLUE_INTEGER"
    case 33320:
        return "GL_RG_INTEGER"
    case 36248:
        return "GL_RGB_INTEGER"
    case 36249:
        return "GL_RGBA_INTEGER"
    case 36250:
        return "GL_BGR_INTEGER"
    case 36251:
        return "GL_BGRA_INTEGER"
    case 35904:
        return "GL_SRGB"
    case 35906:
        return "GL_SRGB_ALPHA"
    case 6406:
        return "GL_ALPHA"
    case 6409:
        return "GL_LUMINANCE"
    case 6410:
        return "GL_LUMINANCE_ALPHA"
    case:
        return fmt.tprintf("0x%x", format)
    }
}
