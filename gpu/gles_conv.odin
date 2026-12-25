#+build js
#+vet explicit-allocators
package gpu

// Core
import gl "lib/gl"

Gles_Texture_Format_Desc :: struct {
    internal:   u32,
    external:   u32,
    data_type:  u32,
    compressed: bool,
}

Gles_Vertex_Attrib_Kind :: enum u8 {
    Float,
    Integer,
}

Gles_Vertex_Format_Desc :: struct {
    element_count: i32,
    element_type:  u32,
    attrib_kind:   Gles_Vertex_Attrib_Kind,
}

Gles_Blend_Component_Desc :: struct {
    src:      u32,
    dst:      u32,
    equation: u32,
}

Gles_Blend_Desc :: struct {
    color: Gles_Blend_Component_Desc,
    alpha: Gles_Blend_Component_Desc,
}

Gles_Color_Target_Desc :: struct {
    mask:  Color_Writes,
    blend: Maybe(Gles_Blend_Desc),
}

Gles_Depth_State_Desc :: struct {
    func: u32,
    mask: bool,
}

Gles_Stencil_Side_Desc :: struct {
    func:          u32,
    mask_read:     u32,
    mask_write:    u32,
    reference:     u32,
    pass_op:       u32,
    fail_op:       u32,
    depth_fail_op: u32,
}

Gles_Stencil_State_Desc :: struct {
    front: Gles_Stencil_Side_Desc,
    back:  Gles_Stencil_Side_Desc,
}

Gles_Primitive_State_Desc :: struct {
    front_face:      u32,
    cull_face:       u32,
    unclipped_depth: bool,
    polygon_mode:    u32,
}

gles_texture_format_desc :: proc(
    format: Texture_Format,
    caps: ^Gles_Capabilities,
    loc := #caller_location,
) -> (
    desc: Gles_Texture_Format_Desc,
    ok: bool,
) {
    if format == .Undefined {
        return {}, false
    }
    desc.external = gl.RGBA
    desc.data_type = gl.UNSIGNED_BYTE
    #partial switch format {
    case .R8_Unorm:
        desc.internal = gl.R8; desc.external = gl.RED
    case .R8_Snorm:
        desc.internal = gl.R8_SNORM; desc.external = gl.RED; desc.data_type = gl.BYTE
    case .R8_Uint:
        desc.internal = gl.R8UI; desc.external = gl.RED_INTEGER; desc.data_type = gl.UNSIGNED_BYTE
    case .R8_Sint:
        desc.internal = gl.R8I; desc.external = gl.RED_INTEGER; desc.data_type = gl.BYTE
    case .R16_Unorm:
        if !caps.has_norm16 {return {}, false}
        desc.internal = gl.R16; desc.external = gl.RED; desc.data_type = gl.UNSIGNED_SHORT
    case .R16_Snorm:
        if !caps.has_norm16 {return {}, false}
        desc.internal = gl.R16_SNORM; desc.external = gl.RED; desc.data_type = gl.SHORT
    case .R16_Uint:
        desc.internal = gl.R16UI; desc.external = gl.RED_INTEGER
        desc.data_type = gl.UNSIGNED_SHORT
    case .R16_Sint:
        desc.internal = gl.R16I; desc.external = gl.RED_INTEGER; desc.data_type = gl.SHORT
    case .R16_Float:
        desc.internal = gl.R16F; desc.external = gl.RED; desc.data_type = gl.HALF_FLOAT
    case .RG8_Unorm:
        desc.internal = gl.RG8; desc.external = gl.RG
    case .RG8_Snorm:
        desc.internal = gl.RG8_SNORM; desc.external = gl.RG; desc.data_type = gl.BYTE
    case .RG8_Uint:
        desc.internal = gl.RG8UI; desc.external = gl.RG_INTEGER
    case .RG8_Sint:
        desc.internal = gl.RG8I; desc.external = gl.RG_INTEGER; desc.data_type = gl.BYTE
    case .R32_Float:
        desc.internal = gl.R32F; desc.external = gl.RED; desc.data_type = gl.FLOAT
    case .R32_Uint:
        desc.internal = gl.R32UI; desc.external = gl.RED_INTEGER; desc.data_type = gl.UNSIGNED_INT
    case .R32_Sint:
        desc.internal = gl.R32I; desc.external = gl.RED_INTEGER; desc.data_type = gl.INT
    case .RG16_Unorm:
        if !caps.has_norm16 {return {}, false}
        desc.internal = gl.RG16; desc.external = gl.RG; desc.data_type = gl.UNSIGNED_SHORT
    case .RG16_Snorm:
        if !caps.has_norm16 {return {}, false}
        desc.internal = gl.RG16_SNORM; desc.external = gl.RG; desc.data_type = gl.SHORT
    case .RG16_Uint:
        desc.internal = gl.RG16UI; desc.external = gl.RG_INTEGER
        desc.data_type = gl.UNSIGNED_SHORT
    case .RG16_Sint:
        desc.internal = gl.RG16I; desc.external = gl.RG_INTEGER; desc.data_type = gl.SHORT
    case .RG16_Float:
        desc.internal = gl.RG16F; desc.external = gl.RG; desc.data_type = gl.HALF_FLOAT
    case .RGBA8_Unorm:
        desc.internal = gl.RGBA8
    case .RGBA8_Unorm_Srgb:
        desc.internal = gl.SRGB8_ALPHA8
    case .RGBA8_Snorm:
        desc.internal = gl.RGBA8_SNORM; desc.external = gl.RGBA; desc.data_type = gl.BYTE
    case .RGBA8_Uint:
        desc.internal = gl.RGBA8UI; desc.external = gl.RGBA_INTEGER
    case .RGBA8_Sint:
        desc.internal = gl.RGBA8I; desc.external = gl.RGBA_INTEGER; desc.data_type = gl.BYTE
    case .BGRA8_Unorm:
        if !caps.has_bgra8888 {return {}, false}
        // WebGL2 only accepts BGRA as an external upload format; storage is
        // RGBA8 and the external format performs the channel swizzle.
        desc.internal = gl.RGBA8
        desc.external = gl.BGRA
    case .BGRA8_Unorm_Srgb:
        if !caps.has_bgra8888 {return {}, false}
        desc.internal = gl.SRGB8_ALPHA8
        desc.external = gl.BGRA
    case .RGB10A2_Uint:
        desc.internal = gl.RGB10_A2UI
        desc.external = gl.RGBA_INTEGER
        desc.data_type = gl.UNSIGNED_INT_2_10_10_10_REV
    case .RGB10A2_Unorm:
        desc.internal = gl.RGB10_A2
        desc.external = gl.RGBA
        desc.data_type = gl.UNSIGNED_INT_2_10_10_10_REV
    case .RG11B10_Ufloat:
        desc.internal = gl.R11F_G11F_B10F
        desc.external = gl.RGB
        desc.data_type = gl.UNSIGNED_INT_10F_11F_11F_REV
    case .RGB9E5_Ufloat:
        desc.internal = gl.RGB9_E5
        desc.external = gl.RGB
        desc.data_type = gl.UNSIGNED_INT_5_9_9_9_REV
    case .RG32_Float:
        desc.internal = gl.RG32F; desc.external = gl.RG; desc.data_type = gl.FLOAT
    case .RG32_Uint:
        desc.internal = gl.RG32UI; desc.external = gl.RG_INTEGER; desc.data_type = gl.UNSIGNED_INT
    case .RG32_Sint:
        desc.internal = gl.RG32I; desc.external = gl.RG_INTEGER; desc.data_type = gl.INT
    case .RGBA16_Unorm:
        if !caps.has_norm16 {return {}, false}
        desc.internal = gl.RGBA16; desc.external = gl.RGBA; desc.data_type = gl.UNSIGNED_SHORT
    case .RGBA16_Snorm:
        if !caps.has_norm16 {return {}, false}
        desc.internal = gl.RGBA16_SNORM; desc.external = gl.RGBA; desc.data_type = gl.SHORT
    case .RGBA16_Uint:
        desc.internal = gl.RGBA16UI; desc.external = gl.RGBA_INTEGER
        desc.data_type = gl.UNSIGNED_SHORT
    case .RGBA16_Sint:
        desc.internal = gl.RGBA16I; desc.external = gl.RGBA_INTEGER; desc.data_type = gl.SHORT
    case .RGBA16_Float:
        desc.internal = gl.RGBA16F; desc.external = gl.RGBA; desc.data_type = gl.HALF_FLOAT
    case .RGBA32_Float:
        desc.internal = gl.RGBA32F; desc.external = gl.RGBA; desc.data_type = gl.FLOAT
    case .RGBA32_Uint:
        desc.internal = gl.RGBA32UI; desc.external = gl.RGBA_INTEGER
        desc.data_type = gl.UNSIGNED_INT
    case .RGBA32_Sint:
        desc.internal = gl.RGBA32I; desc.external = gl.RGBA_INTEGER; desc.data_type = gl.INT
    case .Stencil8:
        desc.internal = gl.STENCIL_INDEX8
        desc.external = gl.STENCIL_INDEX
        desc.data_type = gl.UNSIGNED_BYTE
    case .Depth16_Unorm:
        desc.internal = gl.DEPTH_COMPONENT16
        desc.external = gl.DEPTH_COMPONENT
        desc.data_type = gl.UNSIGNED_SHORT
    case .Depth24Plus:
        desc.internal = gl.DEPTH_COMPONENT24
        desc.external = gl.DEPTH_COMPONENT
        desc.data_type = gl.UNSIGNED_INT
    case .Depth24Plus_Stencil8:
        desc.internal = gl.DEPTH24_STENCIL8
        desc.external = gl.DEPTH_STENCIL
        desc.data_type = gl.UNSIGNED_INT_24_8
    case .Depth32_Float:
        desc.internal = gl.DEPTH_COMPONENT32F
        desc.external = gl.DEPTH_COMPONENT
        desc.data_type = gl.FLOAT
    case .Depth32Float_Stencil8:
        desc.internal = gl.DEPTH32F_STENCIL8
        desc.external = gl.DEPTH_STENCIL
        desc.data_type = gl.FLOAT_32_UNSIGNED_INT_24_8_REV
    case .BC1RGBA_Unorm, .BC2RGBA_Unorm, .BC3RGBA_Unorm:
        if !caps.has_s3tc {return {}, false}
        desc.compressed = true
        desc.external = 0
        desc.data_type = 0
        #partial switch format {
        case .BC1RGBA_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_S3TC_DXT1_EXT
        case .BC2RGBA_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_S3TC_DXT3_EXT
        case .BC3RGBA_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_S3TC_DXT5_EXT
        }
    case .BC1RGBA_Unorm_Srgb, .BC2RGBA_Unorm_Srgb, .BC3RGBA_Unorm_Srgb:
        if !caps.has_s3tc_srgb {return {}, false}
        desc.compressed = true
        desc.external = 0
        desc.data_type = 0
        #partial switch format {
        case .BC1RGBA_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT
        case .BC2RGBA_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT
        case .BC3RGBA_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT
        }
    case .BC4R_Unorm, .BC4R_Snorm, .BC5RG_Unorm, .BC5RG_Snorm:
        if !caps.has_rgtc {return {}, false}
        desc.compressed = true
        desc.external = 0
        desc.data_type = 0
        #partial switch format {
        case .BC4R_Unorm:
            desc.internal = gl.COMPRESSED_RED_RGTC1
        case .BC4R_Snorm:
            desc.internal = gl.COMPRESSED_SIGNED_RED_RGTC1
        case .BC5RG_Unorm:
            desc.internal = gl.COMPRESSED_RG_RGTC2
        case .BC5RG_Snorm:
            desc.internal = gl.COMPRESSED_SIGNED_RG_RGTC2
        }
    case .BC6HRGB_Ufloat, .BC6HRGB_Float, .BC7RGBA_Unorm, .BC7RGBA_Unorm_Srgb:
        if !caps.has_bptc {return {}, false}
        desc.compressed = true
        desc.external = 0
        desc.data_type = 0
        #partial switch format {
        case .BC6HRGB_Ufloat:
            desc.internal = gl.COMPRESSED_RGB_BPTC_UNSIGNED_FLOAT
        case .BC6HRGB_Float:
            desc.internal = gl.COMPRESSED_RGB_BPTC_SIGNED_FLOAT
        case .BC7RGBA_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_BPTC_UNORM
        case .BC7RGBA_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB_ALPHA_BPTC_UNORM
        }
    case .ETC2RGB8_Unorm,
         .ETC2RGB8_Unorm_Srgb,
         .ETC2RGB8A1_Unorm,
         .ETC2RGB8A1_Unorm_Srgb,
         .ETC2RGBA8_Unorm,
         .ETC2RGBA8_Unorm_Srgb,
         .EACR11_Unorm,
         .EACR11_Snorm,
         .EACRG11_Unorm,
         .EACRG11_Snorm:
        if !caps.has_etc {return {}, false}
        desc.compressed = true
        desc.external = 0
        desc.data_type = 0
        #partial switch format {
        case .ETC2RGB8_Unorm:
            desc.internal = gl.COMPRESSED_RGB8_ETC2
        case .ETC2RGB8_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ETC2
        case .ETC2RGB8A1_Unorm:
            desc.internal = gl.COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2
        case .ETC2RGB8A1_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2
        case .ETC2RGBA8_Unorm:
            desc.internal = gl.COMPRESSED_RGBA8_ETC2_EAC
        case .ETC2RGBA8_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ETC2_EAC
        case .EACR11_Unorm:
            desc.internal = gl.COMPRESSED_R11_EAC
        case .EACR11_Snorm:
            desc.internal = gl.COMPRESSED_SIGNED_R11_EAC
        case .EACRG11_Unorm:
            desc.internal = gl.COMPRESSED_RG11_EAC
        case .EACRG11_Snorm:
            desc.internal = gl.COMPRESSED_SIGNED_RG11_EAC
        }
    case .ASTC4x4_Unorm,
         .ASTC4x4_Unorm_Srgb,
         .ASTC5x4_Unorm,
         .ASTC5x4_Unorm_Srgb,
         .ASTC5x5_Unorm,
         .ASTC5x5_Unorm_Srgb,
         .ASTC6x5_Unorm,
         .ASTC6x5_Unorm_Srgb,
         .ASTC6x6_Unorm,
         .ASTC6x6_Unorm_Srgb,
         .ASTC8x5_Unorm,
         .ASTC8x5_Unorm_Srgb,
         .ASTC8x6_Unorm,
         .ASTC8x6_Unorm_Srgb,
         .ASTC8x8_Unorm,
         .ASTC8x8_Unorm_Srgb,
         .ASTC10x5_Unorm,
         .ASTC10x5_Unorm_Srgb,
         .ASTC10x6_Unorm,
         .ASTC10x6_Unorm_Srgb,
         .ASTC10x8_Unorm,
         .ASTC10x8_Unorm_Srgb,
         .ASTC10x10_Unorm,
         .ASTC10x10_Unorm_Srgb,
         .ASTC12x10_Unorm,
         .ASTC12x10_Unorm_Srgb,
         .ASTC12x12_Unorm,
         .ASTC12x12_Unorm_Srgb:
        if !caps.has_astc {return {}, false}
        desc.compressed = true
        desc.external = 0
        desc.data_type = 0
        #partial switch format {
        case .ASTC4x4_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_4x4_KHR
        case .ASTC4x4_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR
        case .ASTC5x4_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_5x4_KHR
        case .ASTC5x4_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR
        case .ASTC5x5_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_5x5_KHR
        case .ASTC5x5_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR
        case .ASTC6x5_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_6x5_KHR
        case .ASTC6x5_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR
        case .ASTC6x6_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_6x6_KHR
        case .ASTC6x6_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR
        case .ASTC8x5_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_8x5_KHR
        case .ASTC8x5_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR
        case .ASTC8x6_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_8x6_KHR
        case .ASTC8x6_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR
        case .ASTC8x8_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_8x8_KHR
        case .ASTC8x8_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR
        case .ASTC10x5_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_10x5_KHR
        case .ASTC10x5_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR
        case .ASTC10x6_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_10x6_KHR
        case .ASTC10x6_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR
        case .ASTC10x8_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_10x8_KHR
        case .ASTC10x8_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR
        case .ASTC10x10_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_10x10_KHR
        case .ASTC10x10_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR
        case .ASTC12x10_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_12x10_KHR
        case .ASTC12x10_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR
        case .ASTC12x12_Unorm:
            desc.internal = gl.COMPRESSED_RGBA_ASTC_12x12_KHR
        case .ASTC12x12_Unorm_Srgb:
            desc.internal = gl.COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR
        }
    case:
        return {}, false
    }
    return desc, true
}

gles_vertex_format_desc :: proc(
    format: Vertex_Format,
    loc := #caller_location,
) -> (
    desc: Gles_Vertex_Format_Desc,
    ok: bool,
) {
    #partial switch format {
    case .Unorm8:
        desc = {1, gl.UNSIGNED_BYTE, .Float}
    case .Snorm8:
        desc = {1, gl.BYTE, .Float}
    case .Uint8:
        desc = {1, gl.UNSIGNED_BYTE, .Integer}
    case .Sint8:
        desc = {1, gl.BYTE, .Integer}
    case .Unorm8x2:
        desc = {2, gl.UNSIGNED_BYTE, .Float}
    case .Snorm8x2:
        desc = {2, gl.BYTE, .Float}
    case .Uint8x2:
        desc = {2, gl.UNSIGNED_BYTE, .Integer}
    case .Sint8x2:
        desc = {2, gl.BYTE, .Integer}
    case .Unorm8x4:
        desc = {4, gl.UNSIGNED_BYTE, .Float}
    case .Snorm8x4:
        desc = {4, gl.BYTE, .Float}
    case .Uint8x4:
        desc = {4, gl.UNSIGNED_BYTE, .Integer}
    case .Sint8x4:
        desc = {4, gl.BYTE, .Integer}
    case .Unorm16:
        desc = {1, gl.UNSIGNED_SHORT, .Float}
    case .Snorm16:
        desc = {1, gl.SHORT, .Float}
    case .Uint16:
        desc = {1, gl.UNSIGNED_SHORT, .Integer}
    case .Sint16:
        desc = {1, gl.SHORT, .Integer}
    case .Float16:
        desc = {1, gl.HALF_FLOAT, .Float}
    case .Unorm16x2:
        desc = {2, gl.UNSIGNED_SHORT, .Float}
    case .Snorm16x2:
        desc = {2, gl.SHORT, .Float}
    case .Uint16x2:
        desc = {2, gl.UNSIGNED_SHORT, .Integer}
    case .Sint16x2:
        desc = {2, gl.SHORT, .Integer}
    case .Float16x2:
        desc = {2, gl.HALF_FLOAT, .Float}
    case .Unorm16x4:
        desc = {4, gl.UNSIGNED_SHORT, .Float}
    case .Snorm16x4:
        desc = {4, gl.SHORT, .Float}
    case .Uint16x4:
        desc = {4, gl.UNSIGNED_SHORT, .Integer}
    case .Sint16x4:
        desc = {4, gl.SHORT, .Integer}
    case .Float16x4:
        desc = {4, gl.HALF_FLOAT, .Float}
    case .Uint32:
        desc = {1, gl.UNSIGNED_INT, .Integer}
    case .Sint32:
        desc = {1, gl.INT, .Integer}
    case .Float32:
        desc = {1, gl.FLOAT, .Float}
    case .Uint32x2:
        desc = {2, gl.UNSIGNED_INT, .Integer}
    case .Sint32x2:
        desc = {2, gl.INT, .Integer}
    case .Float32x2:
        desc = {2, gl.FLOAT, .Float}
    case .Uint32x3:
        desc = {3, gl.UNSIGNED_INT, .Integer}
    case .Sint32x3:
        desc = {3, gl.INT, .Integer}
    case .Float32x3:
        desc = {3, gl.FLOAT, .Float}
    case .Uint32x4:
        desc = {4, gl.UNSIGNED_INT, .Integer}
    case .Sint32x4:
        desc = {4, gl.INT, .Integer}
    case .Float32x4:
        desc = {4, gl.FLOAT, .Float}
    case .Unorm10_10_10_2:
        desc = {4, gl.UNSIGNED_INT_2_10_10_10_REV, .Float}
    case .Unorm8x4BGRA:
        desc = {4, gl.UNSIGNED_BYTE, .Float}
    case:
        return {}, false
    }
    return desc, true
}

gles_conv_to_blend_factor :: proc(factor: Blend_Factor) -> u32 {
    #partial switch factor {
    case .Zero:
        return gl.ZERO
    case .One:
        return gl.ONE
    case .Src:
        return gl.SRC_COLOR
    case .One_Minus_Src:
        return gl.ONE_MINUS_SRC_COLOR
    case .Dst:
        return gl.DST_COLOR
    case .One_Minus_Dst:
        return gl.ONE_MINUS_DST_COLOR
    case .Src_Alpha:
        return gl.SRC_ALPHA
    case .One_Minus_Src_Alpha:
        return gl.ONE_MINUS_SRC_ALPHA
    case .Dst_Alpha:
        return gl.DST_ALPHA
    case .One_Minus_Dst_Alpha:
        return gl.ONE_MINUS_DST_ALPHA
    case .Constant:
        return gl.CONSTANT_COLOR
    case .One_Minus_Constant:
        return gl.ONE_MINUS_CONSTANT_COLOR
    case .Src_Alpha_Saturated:
        return gl.SRC_ALPHA_SATURATE
    case .Src1:
        return gl.SRC1_COLOR
    case .One_Minus_Src1:
        return gl.ONE_MINUS_SRC1_COLOR
    case .Src1_Alpha:
        return gl.SRC1_ALPHA
    case .One_Minus_Src1_Alpha:
        return gl.ONE_MINUS_SRC1_ALPHA
    }
    return gl.ONE
}

gles_conv_to_blend_component :: proc(component: Blend_Component) -> Gles_Blend_Component_Desc {
    out: Gles_Blend_Component_Desc
    out.src = gles_conv_to_blend_factor(component.src_factor)
    out.dst = gles_conv_to_blend_factor(component.dst_factor)
    #partial switch component.operation {
    case .Add:
        out.equation = gl.FUNC_ADD
    case .Subtract:
        out.equation = gl.FUNC_SUBTRACT
    case .Reverse_Subtract:
        out.equation = gl.FUNC_REVERSE_SUBTRACT
    case .Min:
        out.equation = gl.MIN
    case .Max:
        out.equation = gl.MAX
    case:
        out.equation = gl.FUNC_ADD
    }
    return out
}

gles_conv_to_blend_desc :: proc(blend: Blend_State) -> Gles_Blend_Desc {
    return {
        color = gles_conv_to_blend_component(blend.color),
        alpha = gles_conv_to_blend_component(blend.alpha),
    }
}

gles_conv_to_stencil_op :: proc(operation: Stencil_Operation) -> u32 {
    #partial switch operation {
    case .Zero:
        return gl.ZERO
    case .Replace:
        return gl.REPLACE
    case .Invert:
        return gl.INVERT
    case .Increment_Clamp:
        return gl.INCR
    case .Decrement_Clamp:
        return gl.DECR
    case .Increment_Wrap:
        return gl.INCR_WRAP
    case .Decrement_Wrap:
        return gl.DECR_WRAP
    }
    return gl.KEEP
}

gles_conv_to_compare_func :: proc(fun: Compare_Function) -> u32 {
    #partial switch fun {
    case .Never:
        return gl.NEVER
    case .Less:
        return gl.LESS
    case .Less_Equal:
        return gl.LEQUAL
    case .Equal:
        return gl.EQUAL
    case .Greater_Equal:
        return gl.GEQUAL
    case .Greater:
        return gl.GREATER
    case .Not_Equal:
        return gl.NOTEQUAL
    }
    return gl.ALWAYS
}

gles_conv_to_stencil_state :: proc(state: Stencil_State) -> Gles_Stencil_State_Desc {
    make_side :: proc(
        side: Stencil_Face_State,
        read_mask, write_mask: u32,
    ) -> Gles_Stencil_Side_Desc {
        return {
            func          = gles_conv_to_compare_func(side.compare),
            fail_op       = gles_conv_to_stencil_op(side.fail_op),
            depth_fail_op = gles_conv_to_stencil_op(side.depth_fail_op),
            pass_op       = gles_conv_to_stencil_op(side.pass_op),
            mask_read     = read_mask,
            mask_write    = write_mask,
        }
    }
    return {
        front = make_side(state.front, state.read_mask, state.write_mask),
        back  = make_side(state.back, state.read_mask, state.write_mask),
    }
}

gles_conv_to_primitive_state :: proc(state: Primitive_State) -> Gles_Primitive_State_Desc {
    out: Gles_Primitive_State_Desc
    // spirv-cross --fixup-clipspace only remaps depth here; clip-space Y is not
    // inverted, so WebGPU front-face winding maps directly to GL.
    switch state.front_face {
    case .CW:
        out.front_face = gl.CW
    case .CCW:
        out.front_face = gl.CCW
    }
    switch state.cull_mode {
    case .Front:
        out.cull_face = gl.FRONT
    case .Back:
        out.cull_face = gl.BACK
    case .None:
        out.cull_face = 0
    }
    switch state.polygon_mode {
    case .Fill:
        out.polygon_mode = gl.FILL
    case .Line:
        out.polygon_mode = gl.LINE
    case .Point:
        out.polygon_mode = gl.POINT
    }
    out.unclipped_depth = state.unclipped_depth
    return out
}

gles_conv_to_primitive_topology :: proc(
    topology: Primitive_Topology,
    loc := #caller_location,
) -> u32 {
    switch topology {
    case .Point_List:
        return gl.POINTS
    case .Line_List:
        return gl.LINES
    case .Line_Strip:
        return gl.LINE_STRIP
    case .Triangle_List:
        return gl.TRIANGLES
    case .Triangle_Strip:
        return gl.TRIANGLE_STRIP
    }
    return gl.TRIANGLES
}

gles_conv_to_filter_modes :: proc(
    min, mag: Filter_Mode,
    mip: Mipmap_Filter_Mode,
) -> (
    min_filter: u32,
    mag_filter: u32,
) {
    switch mag {
    case .Nearest:
        mag_filter = gl.NEAREST
    case .Linear:
        mag_filter = gl.LINEAR
    }
    switch {
    case min == .Nearest && mip == .Nearest:
        min_filter = gl.NEAREST_MIPMAP_NEAREST
    case min == .Nearest && mip == .Linear:
        min_filter = gl.NEAREST_MIPMAP_LINEAR
    case min == .Linear && mip == .Nearest:
        min_filter = gl.LINEAR_MIPMAP_NEAREST
    case min == .Linear && mip == .Linear:
        min_filter = gl.LINEAR_MIPMAP_LINEAR
    }
    return
}

gles_conv_to_address_mode :: proc(mode: Address_Mode) -> u32 {
    #partial switch mode {
    case .Repeat:
        return gl.REPEAT
    case .Mirror_Repeat:
        return gl.MIRRORED_REPEAT
    case .Clamp_To_Border:
        return gl.CLAMP_TO_BORDER
    }
    return gl.CLAMP_TO_EDGE
}

gles_texture_target_from_desc :: proc(
    desc: _Texture_Descriptor_Impl,
    loc := #caller_location,
) -> (
    target: u32,
    ok: bool,
) {
    #partial switch desc.dimension {
    case .D1:
        return 0, false
    case .D2:
        if desc.size.width == desc.size.height && desc.size.depth_or_array_layers == 6 {
            return gl.TEXTURE_CUBE_MAP, true
        }
        if desc.size.depth_or_array_layers > 1 {
            return gl.TEXTURE_2D_ARRAY, true
        }
        return gl.TEXTURE_2D, true
    case .D3:
        return gl.TEXTURE_3D, true
    case:
        return 0, false
    }
}

gles_is_layered_target :: proc(target: u32) -> bool {
    return target == gl.TEXTURE_2D_ARRAY || target == gl.TEXTURE_3D
}

gles_format_is_int_render_target :: proc(
    format: Texture_Format,
) -> (
    is_int: bool,
    is_signed: bool,
) {
    #partial switch format {
    case .R8_Uint,
         .R16_Uint,
         .RG8_Uint,
         .RG16_Uint,
         .R32_Uint,
         .RG32_Uint,
         .RGBA8_Uint,
         .RGBA16_Uint,
         .RGBA32_Uint,
         .RGB10A2_Uint:
        return true, false
    case .R8_Sint,
         .R16_Sint,
         .RG8_Sint,
         .RG16_Sint,
         .R32_Sint,
         .RG32_Sint,
         .RGBA8_Sint,
         .RGBA16_Sint,
         .RGBA32_Sint:
        return true, true
    }
    return false, false
}

gles_texture_format_capabilities :: proc(
    caps: ^Gles_Capabilities,
    features: Features,
    format: Texture_Format,
    loc := #caller_location,
) -> (
    out: Texture_Format_Capabilities,
) {
    if format == .Undefined {
        return {}
    }
    if _, ok := gles_texture_format_desc(format, caps, loc); !ok {
        return {}
    }
    _ = features

    base := Texture_Format_Capabilities{.Copy_Src, .Copy_Dst}
    unfilterable := base | {.Sampled}
    filterable := unfilterable | {.Sampled_Linear}
    sample_flags := Texture_Format_Capabilities{.Multisample_X2, .Multisample_X4}
    if caps.max_samples >= 8 {
        sample_flags |= {.Multisample_X8}
    }
    if caps.max_samples >= 16 {
        sample_flags |= {.Multisample_X16}
    }
    renderable := unfilterable | {.Color_Attachment} | sample_flags | {.Multisample_Resolve}
    filterable_renderable :=
        filterable |
        {.Color_Attachment, .Color_Attachment_Blend} |
        sample_flags |
        {.Multisample_Resolve}
    depth := base | {.Sampled, .Depth_Stencil_Attachment} | sample_flags

    if texture_format_is_depth_stencil_format(format) {
        return depth
    }
    if texture_format_is_compressed(format) {
        // Compressed formats are sample/copy only, never render attachments.
        return filterable
    }

    result: Texture_Format_Capabilities
    #partial switch format {
    case .R8_Unorm, .RG8_Unorm, .RGBA8_Unorm, .RGBA8_Unorm_Srgb, .RGB10A2_Unorm:
        result = filterable_renderable
    case .R8_Snorm, .RG8_Snorm, .RGBA8_Snorm:
        // 8-bit SNORM is filterable only.
        result = filterable
    case .R8_Uint,
         .R8_Sint,
         .R16_Uint,
         .R16_Sint,
         .RG8_Uint,
         .RG8_Sint,
         .RG16_Uint,
         .RG16_Sint,
         .R32_Uint,
         .R32_Sint,
         .RG32_Uint,
         .RG32_Sint,
         .RGBA8_Uint,
         .RGBA8_Sint,
         .RGBA16_Uint,
         .RGBA16_Sint,
         .RGBA32_Uint,
         .RGBA32_Sint,
         .RGB10A2_Uint:
        result = renderable
    case .R16_Unorm, .RG16_Unorm, .RGBA16_Unorm:
        if caps.has_norm16 {
            result = filterable_renderable
        }
    case .R16_Snorm, .RG16_Snorm, .RGBA16_Snorm:
        if caps.has_norm16 {
            // EXT_texture_norm16 only makes UNORM renderable; SNORM
            // rendering additionally requires EXT_render_snorm.
            if caps.has_render_snorm {
                result = filterable_renderable
            } else {
                result = filterable
            }
        }
    case .R16_Float, .RG16_Float, .RGBA16_Float:
        if caps.has_half_float_color {
            result = filterable_renderable
        } else {
            result = filterable
        }
    case .R32_Float, .RG32_Float, .RGBA32_Float:
        result = unfilterable
        if caps.has_float_linear {
            result |= {.Sampled_Linear}
        }
        if caps.has_float_color {
            result |= {.Color_Attachment} | sample_flags | {.Multisample_Resolve}
            if caps.has_float_blend {
                result |= {.Color_Attachment_Blend}
            }
        }
    case .RG11B10_Ufloat:
        if caps.has_float_color {
            result = filterable_renderable
        } else {
            result = filterable
        }
    case .RGB9E5_Ufloat:
        result = filterable
    case .BGRA8_Unorm, .BGRA8_Unorm_Srgb:
        if caps.has_bgra8888 {
            result = filterable_renderable
        }
    }

    // Storage bindings are not supported by the WebGL2 backend.
    result &~= {.Storage_Read_Only, .Storage_Write_Only, .Storage_Read_Write, .Storage_Atomic}
    return result
}
