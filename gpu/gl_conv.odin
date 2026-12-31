#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import gl "lib/gl"

/*
Public-to-GL state conversion helpers shared by the WebGL2 backend.

This file owns the resolved GL descriptor structs plus the pure conversion
procs used by textures, samplers, render pipelines, queues and the adapter:
texture and vertex format mapping, blend/depth/stencil/primitive state,
filter and address modes, texture target selection and per-format
capability reporting.
*/

/*
Resolved GL texture format mapping.

Pairs the sized internal format used for storage with the external format and
component type used to upload pixel data.
*/
GL_Texture_Format_Desc :: struct {
    // Sized internal format passed to `tex_storage_*` and renderbuffers.
    internal:   u32,
    // External pixel format used by `tex_sub_image_*`; zero when compressed.
    external:   u32,
    // Pixel component type used by `tex_sub_image_*`; zero when compressed.
    data_type:  u32,
    // Whether the format is block-compressed.
    compressed: bool,
}

/*
Vertex attribute interpretation used when enabling attribute arrays.

`Float` attributes are converted to floating point by the fixed-function
pipeline; `Integer` attributes stay integral for integer shader inputs.
*/
GL_Vertex_Attrib_Kind :: enum u8 {
    // Attribute is read as floating point (`glVertexAttribPointer`).
    Float,
    // Attribute is read as an integer (`glVertexAttribIPointer`).
    Integer,
}

/*
Resolved GL vertex attribute format.

Carries the component count, GL component type and whether the attribute
feeds an integer shader input.
*/
GL_Vertex_Format_Desc :: struct {
    // Number of components per vertex attribute (1-4).
    element_count: i32,
    // GL component type of the attribute.
    element_type:  u32,
    // Whether the attribute uses the integer attribute pointer path.
    attrib_kind:   GL_Vertex_Attrib_Kind,
}

/*
Resolved GL blend state for the color or alpha channel.

Holds the GL source and destination factors plus the GL blend equation.
*/
GL_Blend_Component_Desc :: struct {
    // GL source blend factor.
    src:      u32,
    // GL destination blend factor.
    dst:      u32,
    // GL blend equation (`FUNC_ADD`, `MIN`, `MAX`, ...).
    equation: u32,
}

/*
Resolved GL blend state for both channels of a color target.
*/
GL_Blend_Desc :: struct {
    // Blend state applied to the RGB channels.
    color: GL_Blend_Component_Desc,
    // Blend state applied to the alpha channel.
    alpha: GL_Blend_Component_Desc,
}

/*
Resolved GL state for one color target.
*/
GL_Color_Target_Desc :: struct {
    // Enabled color write mask bits.
    mask:  Color_Writes,
    // Blend state, absent when the target has blending disabled.
    blend: Maybe(GL_Blend_Desc),
}

/*
Resolved GL depth-stencil state for the depth test.
*/
GL_Depth_State_Desc :: struct {
    // GL comparison function used by the depth test.
    func: u32,
    // Whether depth writes are enabled.
    mask: bool,
}

/*
Resolved GL stencil state for one face.
*/
GL_Stencil_Side_Desc :: struct {
    // GL comparison function used by the stencil test.
    func:          u32,
    // Stencil read mask.
    mask_read:     u32,
    // Stencil write mask.
    mask_write:    u32,
    // Stencil reference value; filled in when the draw is recorded.
    reference:     u32,
    // Operation applied when the stencil and depth tests both pass.
    pass_op:       u32,
    // Operation applied when the stencil test fails.
    fail_op:       u32,
    // Operation applied when the stencil test passes and the depth test fails.
    depth_fail_op: u32,
}

/*
Resolved GL stencil state for the front and back faces.
*/
GL_Stencil_State_Desc :: struct {
    // Stencil state used for front-facing triangles.
    front: GL_Stencil_Side_Desc,
    // Stencil state used for back-facing triangles.
    back:  GL_Stencil_Side_Desc,
}

/*
Resolved GL primitive assembly state.

`cull_face` is zero when culling is disabled, and `polygon_mode` is always
`gl.FILL` because WebGL2 has no polygon mode and the pipeline rejects the
other modes at creation time.
*/
GL_Primitive_State_Desc :: struct {
    // GL front-face winding (`gl.CW` or `gl.CCW`).
    front_face:      u32,
    // GL face to cull, or zero when culling is disabled.
    cull_face:       u32,
    // Whether fragments outside the depth range are clamped, not clipped.
    unclipped_depth: bool,
    // GL polygon rasterization mode; only `gl.FILL` is reachable.
    polygon_mode:    u32,
}

/*
Maps a public texture format to its GL internal/external format and type.

Inputs:

- `format`: Public texture format to translate.
- `caps`: Probed WebGL capabilities deciding extension-gated formats.
- `loc`: Caller location for validation messages.

Returns:

- `desc`: Resolved GL format mapping.
- `ok`: `false` when the format is `.Undefined`, extension-gated and
  unsupported, or has no WebGL2 mapping.

Note:

- Compressed formats report `external` and `data_type` as zero because they
  are uploaded through the compressed entry points with the internal format
  only.
- BGRA8 storage is RGBA8 on WebGL2; the external `BGRA` format performs the
  channel swizzle during uploads.
- Extension-gated formats are rejected rather than substituted, so callers
  can report the exact format as unsupported.
*/
gl_texture_format_desc :: proc(
    format: Texture_Format,
    caps: ^GL_Capabilities,
    loc := #caller_location,
) -> (
    desc: GL_Texture_Format_Desc,
    ok: bool,
) {
    // The undefined format never resolves to a GL format.
    if format == .Undefined {
        return {}, false
    }
    // Default to an RGBA8 upload layout; each case overrides what it needs.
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
    // Formats without a WebGL2 mapping fail the conversion.
    case:
        return {}, false
    }
    // Every handled format produced a complete mapping.
    return desc, true
}

/*
Maps a public vertex format to its GL attribute description.

Inputs:

- `format`: Public vertex format to translate.
- `loc`: Caller location for future validation messages.

Returns:

- `desc`: Resolved component count, GL component type and attribute kind.
- `ok`: `false` for formats without a WebGL2 mapping.

Note:

- `Unorm8x4BGRA` reuses the unsigned-byte path; the BGRA ordering only
  describes how the vertex data is laid out in memory.
*/
gl_vertex_format_desc :: proc(
    format: Vertex_Format,
    loc := #caller_location,
) -> (
    desc: GL_Vertex_Format_Desc,
    ok: bool,
) {
    // Every case states the component count, GL type and attribute kind.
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
    // Formats WebGL2 cannot express leave the caller to report the failure.
    case:
        return {}, false
    }
    return desc, true
}

/*
Reports whether a vertex attribute format needs normalized conversion.

Inputs:

- `format`: Resolved attribute component count, type and attribute kind.

Returns:

- `true` when a floating-point attribute uses a normalized integer format.
*/
@(require_results)
gl_vertex_format_is_normalized :: proc "contextless" (format: GL_Vertex_Format_Desc) -> bool {
    if format.attrib_kind == .Integer {
        return false
    }
    return(
        format.element_type == gl.BYTE ||
        format.element_type == gl.UNSIGNED_BYTE ||
        format.element_type == gl.SHORT ||
        format.element_type == gl.UNSIGNED_SHORT ||
        format.element_type == gl.UNSIGNED_INT_2_10_10_10_REV \
    )
}

/*
Maps a public blend factor to its GL blend factor enum.

Inputs:

- `factor`: Public blend factor.

Returns:

- The GL blend factor; unknown factors fall back to `gl.ONE`.

Note:

- The `.Src1`/`.One_Minus_Src1` factors need `EXT_blend_func_extended`, which
  the adapter probes but does not advertise as a feature.
*/
gl_conv_to_blend_factor :: proc(factor: Blend_Factor) -> u32 {
    // Translate each public blend factor to the matching GL enum.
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
    // Unknown factors degrade to the neutral `ONE` factor.
    return gl.ONE
}

/*
Converts one blend component to resolved GL blend state.

Inputs:

- `component`: Public blend component (source/destination factors and
  operation).

Returns:

- The resolved GL factors and blend equation.
*/
gl_conv_to_blend_component :: proc(component: Blend_Component) -> GL_Blend_Component_Desc {
    out: GL_Blend_Component_Desc
    // Convert both factors first, then the blend equation.
    out.src = gl_conv_to_blend_factor(component.src_factor)
    out.dst = gl_conv_to_blend_factor(component.dst_factor)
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

/*
Converts a public blend state into resolved GL color and alpha state.

Inputs:

- `blend`: Public blend state.

Returns:

- The resolved `GL_Blend_Desc`.
*/
gl_conv_to_blend_desc :: proc(blend: Blend_State) -> GL_Blend_Desc {
    // Color and alpha channels convert independently.
    return {
        color = gl_conv_to_blend_component(blend.color),
        alpha = gl_conv_to_blend_component(blend.alpha),
    }
}

/*
Maps a public stencil operation to its GL enum.

Inputs:

- `operation`: Public stencil operation.

Returns:

- The GL stencil operation; unknown operations fall back to `gl.KEEP`.
*/
gl_conv_to_stencil_op :: proc(operation: Stencil_Operation) -> u32 {
    // Translate each public stencil operation to the matching GL enum.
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
    // Unknown operations leave the stencil buffer untouched.
    return gl.KEEP
}

/*
Maps a public compare function to its GL enum.

Inputs:

- `fun`: Public compare function.

Returns:

- The GL compare function; unknown functions fall back to `gl.ALWAYS`.
*/
gl_conv_to_compare_func :: proc(fun: Compare_Function) -> u32 {
    // Translate each public compare function to the matching GL enum.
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
    // Unknown compare functions always pass.
    return gl.ALWAYS
}

/*
Converts a public stencil state into per-face GL stencil state.

Inputs:

- `state`: Public stencil state with its shared read/write masks.

Returns:

- The resolved `GL_Stencil_State_Desc`.

Note:

- The stencil reference value is not part of the pipeline state; it is
  applied per draw together with the recorded reference.
*/
gl_conv_to_stencil_state :: proc(state: Stencil_State) -> GL_Stencil_State_Desc {
    // Both faces are converted with the same state-level read/write masks.
    make_side :: proc(
        side: Stencil_Face_State,
        read_mask, write_mask: u32,
    ) -> GL_Stencil_Side_Desc {
        return {
            func          = gl_conv_to_compare_func(side.compare),
            fail_op       = gl_conv_to_stencil_op(side.fail_op),
            depth_fail_op = gl_conv_to_stencil_op(side.depth_fail_op),
            pass_op       = gl_conv_to_stencil_op(side.pass_op),
            mask_read     = read_mask,
            mask_write    = write_mask,
        }
    }
    return {
        front = make_side(state.front, state.read_mask, state.write_mask),
        back  = make_side(state.back, state.read_mask, state.write_mask),
    }
}

/*
Converts a public primitive state into GL rasterization state.

Inputs:

- `state`: Public primitive state (front face, cull mode, polygon mode,
  unclipped depth).

Returns:

- The resolved `GL_Primitive_State_Desc`.

Note:

- The shader writer negates `gl_Position.y` to put GL's bottom-left window
  origin into WebGPU's top-left framebuffer convention (as Dawn/Tint and
  Naga's `ADJUST_COORDINATE_SPACE` do). That mirrors triangle winding, so the
  GL front-face direction is inverted relative to the WebGPU value.
- WebGL2 has no polygon mode; the pipeline rejects non-fill modes, so
  `polygon_mode` only ever resolves to `gl.FILL`.
*/
gl_conv_to_primitive_state :: proc(state: Primitive_State) -> GL_Primitive_State_Desc {
    out: GL_Primitive_State_Desc
    // The clip-space Y flip in the shader writer mirrors winding on the target.
    switch state.front_face {
    case .CW:
        out.front_face = gl.CCW
    case .CCW:
        out.front_face = gl.CW
    }
    // Cull mode selects the discarded face; `.None` leaves culling disabled.
    switch state.cull_mode {
    case .Front:
        out.cull_face = gl.FRONT
    case .Back:
        out.cull_face = gl.BACK
    case .None:
        out.cull_face = 0
    }
    // Only fill mode is reachable because pipeline creation rejects the rest.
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

/*
Maps a public primitive topology to its GL draw mode.

Inputs:

- `topology`: Public primitive topology.
- `loc`: Caller location for future validation messages.

Returns:

- The GL topology enum; unknown values fall back to `gl.TRIANGLES`.
*/
gl_conv_to_primitive_topology :: proc(
    topology: Primitive_Topology,
    loc := #caller_location,
) -> u32 {
    // Point, line and triangle lists/strips map to their GL topology enums.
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

/*
Converts public filter modes into GL minification/magnification filters.

Inputs:

- `min`: Public minification filter.
- `mag`: Public magnification filter.
- `mip`: Public mipmap filter.

Returns:

- `min_filter`: GL minification filter folding in the mipmap mode.
- `mag_filter`: GL magnification filter.

Note:

- The magnification filter ignores `mip`; only minification combines the
  filter and mipmap modes into a single GL enum.
*/
gl_conv_to_filter_modes :: proc(
    min, mag: Filter_Mode,
    mip: Mipmap_Filter_Mode,
) -> (
    min_filter: u32,
    mag_filter: u32,
) {
    // Magnification ignores the mipmap mode entirely.
    switch mag {
    case .Nearest:
        mag_filter = gl.NEAREST
    case .Linear:
        mag_filter = gl.LINEAR
    }
    // Minification selects one of the four GL mipmap minification filters.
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

/*
Maps a public address mode to its GL wrap mode.

Inputs:

- `mode`: Public address mode.

Returns:

- The GL wrap mode; `Clamp_To_Edge` and unknown values fall back to
  `gl.CLAMP_TO_EDGE`.

Note:

- `gl.CLAMP_TO_BORDER` only exists in WebGL2 through
  `EXT_texture_border_clamp`; the sampler applies border clamping only when
  `GL_Capabilities.has_border_clamp` is set.
*/
gl_conv_to_address_mode :: proc(mode: Address_Mode) -> u32 {
    #partial switch mode {
    case .Repeat:
        return gl.REPEAT
    case .Mirror_Repeat:
        return gl.MIRRORED_REPEAT
    case .Clamp_To_Border:
        return gl.CLAMP_TO_BORDER
    }
    // `Clamp_To_Edge` and unknown modes fall back to the GL default.
    return gl.CLAMP_TO_EDGE
}

/*
Selects the GL texture target for a resolved texture descriptor.

Inputs:

- `desc`: Resolved texture descriptor.
- `loc`: Caller location for future validation messages.

Returns:

- `target`: GL texture target, or zero when the dimension is unsupported.
- `ok`: `false` for unsupported dimensions.

Note:

- Desktop GL maps 1D textures to `TEXTURE_1D`; WebGL2/GLES reject them earlier
  in `gl_texture_describe`.
- GL has no texture views, so the storage target must match the resolved
  binding view dimension. `.D2` maps to `TEXTURE_2D`, `.D2_Array` to
  `TEXTURE_2D_ARRAY`, `.Cube` to `TEXTURE_CUBE_MAP` and `.Cube_Array` to
  `TEXTURE_CUBE_MAP_ARRAY` (matching wgpu-hal and Dawn's compatibility-mode
  OpenGL/GLES target selection).
*/
gl_texture_target_from_desc :: proc(
    desc: _Texture_Descriptor_Impl,
    loc := #caller_location,
) -> (
    target: u32,
    ok: bool,
) {
    // 1D, 2D and 3D dimensions map to their GL targets.
    #partial switch desc.dimension {
    case .D1:
        return gl.TEXTURE_1D, true
    case .D2:
        #partial switch texture_descriptor_texture_binding_view_dimension(desc) {
        case .D2_Array:
            return gl.TEXTURE_2D_ARRAY, true
        case .Cube:
            return gl.TEXTURE_CUBE_MAP, true
        case .Cube_Array:
            return gl.TEXTURE_CUBE_MAP_ARRAY, true
        case .D2, .D1, .D3, .Undefined:
        }
        return gl.TEXTURE_2D, true
    case .D3:
        return gl.TEXTURE_3D, true
    case:
        return 0, false
    }
}

/*
Reports whether a GL texture target addresses layers as a third dimension.

Inputs:

- `target`: GL texture target.

Returns:

- `true` for `TEXTURE_2D_ARRAY`, `TEXTURE_CUBE_MAP_ARRAY` and `TEXTURE_3D`,
  which use the layered upload and framebuffer-attachment paths.
*/
gl_is_layered_target :: proc(target: u32) -> bool {
    // Cube maps and plain 2D textures address their layers as faces or tiles.
    return(
        target == gl.TEXTURE_2D_ARRAY ||
        target == gl.TEXTURE_CUBE_MAP_ARRAY ||
        target == gl.TEXTURE_3D \
    )
}

/*
Reports whether a texture format needs the integer render-target paths.

Inputs:

- `format`: Public texture format to classify.

Returns:

- `is_int`: Whether the format is an integer color format.
- `is_signed`: Whether that integer format is signed.
*/
gl_format_is_int_render_target :: proc(
    format: Texture_Format,
) -> (
    is_int: bool,
    is_signed: bool,
) {
    // Unsigned integer formats need integer clears but no signed conversion.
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
    // Non-integer formats use the normalized render-target paths.
    return false, false
}

/*
Reports the format capabilities the WebGL2 backend can actually honour.

Inputs:

- `caps`: Probed WebGL capabilities deciding extension-gated formats.
- `features`: Enabled device features; unused because WebGL2 support is
  decided purely by the probed capabilities.
- `format`: Public texture format to query.
- `loc`: Caller location for validation messages.

Returns:

- The supported `Texture_Format_Capabilities`; empty when the format is
  `.Undefined` or unsupported by this backend.

Note:

- Storage bindings are never reported: WebGL2 has no storage images.
- Multisample flags follow `GL_MAX_SAMPLES`; depth/stencil formats report
  multisampling but no multisample resolve, matching WebGPU.
- Compressed formats are sample/copy only and never render targets.
*/
gl_texture_format_capabilities :: proc(
    caps: ^GL_Capabilities,
    features: Features,
    format: Texture_Format,
    loc := #caller_location,
) -> (
    out: Texture_Format_Capabilities,
) {
    if format == .Undefined {
        return {}
    }
    if _, ok := gl_texture_format_desc(format, caps, loc); !ok {
        return {}
    }
    _ = features

    // Every supported format can be a copy source and destination.
    base := Texture_Format_Capabilities{.Copy_Src, .Copy_Dst}
    unfilterable := base | {.Sampled}
    filterable := unfilterable | {.Sampled_Linear}
    // Multisample flags available to renderable formats on this context.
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

    // Depth/stencil formats are sampled and attached, never multisample-resolved.
    if texture_format_is_depth_stencil_format(format) {
        return depth
    }
    if texture_format_is_compressed(format) {
        // Compressed formats are sample/copy only, never render attachments.
        return filterable
    }

    // Color formats pick their feature set from the probed capabilities.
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
            // Native extension: rendering to normalized 16-bit formats is
            // exposed with Texture_Format_16Bit_Norm alone, without Tier 1.
            result = filterable_renderable
        }
    case .R16_Snorm, .RG16_Snorm, .RGBA16_Snorm:
        if caps.has_norm16 {
            // EXT_texture_norm16 only makes UNORM renderable; SNORM
            // rendering additionally requires EXT_render_snorm. This remains
            // part of the native extension behavior until GL Tier 1 support
            // gates Tier 1-only usages on Texture_Formats_Tier1.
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

    // Storage image bindings need GL 4.3+ / ES 3.1+.
    if gl_caps_supports_compute(caps) {
        storage_ro_wo := Texture_Format_Capabilities{.Storage_Read_Only, .Storage_Write_Only}
        storage_rw := storage_ro_wo | {.Storage_Read_Write}
        #partial switch format {
        case .R32_Uint, .R32_Sint, .R32_Float:
            result |= storage_rw
        case .RGBA8_Unorm,
             .RGBA8_Snorm,
             .RGBA8_Uint,
             .RGBA8_Sint,
             .RGBA16_Uint,
             .RGBA16_Sint,
             .RGBA16_Float,
             .RG32_Uint,
             .RG32_Sint,
             .RG32_Float,
             .RGBA32_Uint,
             .RGBA32_Sint,
             .RGBA32_Float:
            result |= storage_ro_wo
        case .R16_Unorm,
             .R16_Snorm,
             .RG16_Unorm,
             .RG16_Snorm,
             .RGBA16_Unorm,
             .RGBA16_Snorm:
            has_norm16_feature := false
            for feature in features {
                if feature == .Texture_Format_16Bit_Norm {
                    has_norm16_feature = true
                    break
                }
            }
            if has_norm16_feature {
                result |= storage_ro_wo
            }
        }
    }
    return result
}
