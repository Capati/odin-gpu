#+build windows
#+private
#+vet explicit-allocators
package gpu

// Vendor
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

/*
Public-to-D3D11/DXGI conversion helpers.

Maps texture/vertex/index formats, view and aspect formats, compare/stencil/blend
enums, sampler addressing/filtering, primitive/rasterizer enums and buffer/
texture usage flags into native D3D11 and DXGI values.
*/

/*
Maps a public texture format to its typed DXGI format.

Inputs:

- `format`: Public texture format; must not be `.Undefined`.

Returns:

- Matching `dxgi.FORMAT`, or `.UNKNOWN` for unsupported formats.

Note:

- Depth/stencil and SRGB variants map to their typed DXGI counterparts.
- Video formats NV12 and P010 map directly.
*/
d3d11_conv_to_dxgi_format :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    assert_contextless(format != .Undefined, "Invalid texture format", loc)

    // Map each public format family to its typed DXGI format.
    #partial switch format {
    case .R8_Unorm:
        return .R8_UNORM
    case .R8_Snorm:
        return .R8_SNORM
    case .R8_Uint:
        return .R8_UINT
    case .R8_Sint:
        return .R8_SINT

    case .R16_Unorm:
        return .R16_UNORM
    case .R16_Snorm:
        return .R16_SNORM
    case .R16_Uint:
        return .R16_UINT
    case .R16_Sint:
        return .R16_SINT
    case .R16_Float:
        return .R16_FLOAT

    case .RG8_Unorm:
        return .R8G8_UNORM
    case .RG8_Snorm:
        return .R8G8_SNORM
    case .RG8_Uint:
        return .R8G8_UINT
    case .RG8_Sint:
        return .R8G8_SINT

    case .R32_Float:
        return .R32_FLOAT
    case .R32_Uint:
        return .R32_UINT
    case .R32_Sint:
        return .R32_SINT

    case .RG16_Unorm:
        return .R16G16_UNORM
    case .RG16_Snorm:
        return .R16G16_SNORM
    case .RG16_Uint:
        return .R16G16_UINT
    case .RG16_Sint:
        return .R16G16_SINT
    case .RG16_Float:
        return .R16G16_FLOAT

    case .RGBA8_Unorm:
        return .R8G8B8A8_UNORM
    case .RGBA8_Unorm_Srgb:
        return .R8G8B8A8_UNORM_SRGB
    case .RGBA8_Snorm:
        return .R8G8B8A8_SNORM
    case .RGBA8_Uint:
        return .R8G8B8A8_UINT
    case .RGBA8_Sint:
        return .R8G8B8A8_SINT

    case .BGRA8_Unorm:
        return .B8G8R8A8_UNORM
    case .BGRA8_Unorm_Srgb:
        return .B8G8R8A8_UNORM_SRGB

    case .RGB10A2_Uint:
        return .R10G10B10A2_UINT
    case .RGB10A2_Unorm:
        return .R10G10B10A2_UNORM
    case .RG11B10_Ufloat:
        return .R11G11B10_FLOAT
    case .RGB9E5_Ufloat:
        return .R9G9B9E5_SHAREDEXP

    case .RG32_Float:
        return .R32G32_FLOAT
    case .RG32_Uint:
        return .R32G32_UINT
    case .RG32_Sint:
        return .R32G32_SINT

    case .RGBA16_Unorm:
        return .R16G16B16A16_UNORM
    case .RGBA16_Snorm:
        return .R16G16B16A16_SNORM
    case .RGBA16_Uint:
        return .R16G16B16A16_UINT
    case .RGBA16_Sint:
        return .R16G16B16A16_SINT
    case .RGBA16_Float:
        return .R16G16B16A16_FLOAT

    case .RGBA32_Float:
        return .R32G32B32A32_FLOAT
    case .RGBA32_Uint:
        return .R32G32B32A32_UINT
    case .RGBA32_Sint:
        return .R32G32B32A32_SINT

    case .Stencil8:
        return .D24_UNORM_S8_UINT
    case .Depth16_Unorm:
        return .D16_UNORM
    case .Depth24Plus:
        return .D24_UNORM_S8_UINT
    case .Depth24Plus_Stencil8:
        return .D24_UNORM_S8_UINT
    case .Depth32_Float:
        return .D32_FLOAT
    case .Depth32Float_Stencil8:
        return .D32_FLOAT_S8X24_UINT

    case .BC1RGBA_Unorm:
        return .BC1_UNORM
    case .BC1RGBA_Unorm_Srgb:
        return .BC1_UNORM_SRGB
    case .BC2RGBA_Unorm:
        return .BC2_UNORM
    case .BC2RGBA_Unorm_Srgb:
        return .BC2_UNORM_SRGB
    case .BC3RGBA_Unorm:
        return .BC3_UNORM
    case .BC3RGBA_Unorm_Srgb:
        return .BC3_UNORM_SRGB
    case .BC4R_Unorm:
        return .BC4_UNORM
    case .BC4R_Snorm:
        return .BC4_SNORM
    case .BC5RG_Unorm:
        return .BC5_UNORM
    case .BC5RG_Snorm:
        return .BC5_SNORM
    case .BC6HRGB_Ufloat:
        return .BC6H_UF16
    case .BC6HRGB_Float:
        return .BC6H_SF16
    case .BC7RGBA_Unorm:
        return .BC7_UNORM
    case .BC7RGBA_Unorm_Srgb:
        return .BC7_UNORM_SRGB

    case .NV12:
        return .NV12
    case .P010:
        return .P010
    }

    return .UNKNOWN
}

/*
Maps a public texture format to its typeless DXGI resource-creation format.

Inputs:

- `format`: Public texture format; must not be `.Undefined`.

Returns:

- Typeless `dxgi.FORMAT` where the format supports view casting, otherwise the
  typed format from `d3d11_conv_to_dxgi_format`.

Note:

- Typeless resources allow views to select sRGB/non-sRGB or a depth-stencil
  aspect.
*/
d3d11_conv_format_typeless :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    assert_contextless(format != .Undefined, "Invalid texture format", loc)

    // Map view-castable format families to typeless DXGI formats.
    #partial switch format {
    case .R8_Unorm, .R8_Snorm, .R8_Uint, .R8_Sint:
        return .R8_TYPELESS
    case .R16_Unorm, .R16_Snorm, .R16_Uint, .R16_Sint, .R16_Float:
        return .R16_TYPELESS
    case .RG8_Unorm, .RG8_Snorm, .RG8_Uint, .RG8_Sint:
        return .R8G8_TYPELESS
    case .R32_Float, .R32_Uint, .R32_Sint:
        return .R32_TYPELESS
    case .RG16_Unorm, .RG16_Snorm, .RG16_Uint, .RG16_Sint, .RG16_Float:
        return .R16G16_TYPELESS
    case .RGBA8_Unorm, .RGBA8_Unorm_Srgb, .RGBA8_Snorm, .RGBA8_Uint, .RGBA8_Sint:
        return .R8G8B8A8_TYPELESS
    case .BGRA8_Unorm, .BGRA8_Unorm_Srgb:
        return .B8G8R8A8_TYPELESS
    case .RGB10A2_Uint, .RGB10A2_Unorm:
        return .R10G10B10A2_TYPELESS
    case .RG32_Float, .RG32_Uint, .RG32_Sint:
        return .R32G32_TYPELESS
    case .RGBA16_Unorm, .RGBA16_Snorm, .RGBA16_Uint, .RGBA16_Sint, .RGBA16_Float:
        return .R16G16B16A16_TYPELESS
    case .RGBA32_Float, .RGBA32_Uint, .RGBA32_Sint:
        return .R32G32B32A32_TYPELESS
    case .Stencil8, .Depth24Plus, .Depth24Plus_Stencil8:
        return .R24G8_TYPELESS
    case .Depth16_Unorm:
        return .R16_TYPELESS
    case .Depth32_Float:
        return .R32_TYPELESS
    case .Depth32Float_Stencil8:
        return .R32G8X24_TYPELESS
    case .BC1RGBA_Unorm, .BC1RGBA_Unorm_Srgb:
        return .BC1_TYPELESS
    case .BC2RGBA_Unorm, .BC2RGBA_Unorm_Srgb:
        return .BC2_TYPELESS
    case .BC3RGBA_Unorm, .BC3RGBA_Unorm_Srgb:
        return .BC3_TYPELESS
    case .BC4R_Unorm, .BC4R_Snorm:
        return .BC4_TYPELESS
    case .BC5RG_Unorm, .BC5RG_Snorm:
        return .BC5_TYPELESS
    case .BC6HRGB_Ufloat, .BC6HRGB_Float:
        return .BC6H_TYPELESS
    case .BC7RGBA_Unorm, .BC7RGBA_Unorm_Srgb:
        return .BC7_TYPELESS
    }

    // Formats without typeless variants fall back to the typed mapping.
    return d3d11_conv_to_dxgi_format(format, loc)
}

/*
Maps a public format and aspect to the DXGI format for SRV/UAV/DSV/RTV views.

Inputs:

- `format`: Public texture format.
- `aspect`: Aspect selected by the view.

Returns:

- Aspect-specific DXGI format for combined depth/stencil formats, the
  shader-accessible read format for single-aspect depth formats, otherwise the
  typed format.

Note:

- Stencil-only views use `X24_TYPELESS_G8_UINT`/`X32_TYPELESS_G8X24_UINT`;
  depth views use the non-stencil depth read format. Single-aspect depth
  textures are created typeless, so their SRVs must use `R16_UNORM`/`R32_FLOAT`
  rather than the typed `D16_UNORM`/`D32_FLOAT` DSV formats.
*/
d3d11_conv_format_for_view :: proc "contextless" (
    format: Texture_Format,
    aspect: Texture_Aspect,
    loc := #caller_location,
) -> dxgi.FORMAT {
    assert_contextless(format != .Undefined, "Invalid texture format", loc)

    // Depth-based formats require shader-accessible view formats.
    #partial switch format {
    case .Depth16_Unorm:
        return .R16_UNORM
    case .Depth32_Float:
        return .R32_FLOAT
    case .Depth24Plus, .Stencil8:
        if aspect == .Stencil_Only {
            return .X24_TYPELESS_G8_UINT
        }
        return .R24_UNORM_X8_TYPELESS
    case .Depth24Plus_Stencil8:
        #partial switch aspect {
        case .Stencil_Only:
            return .X24_TYPELESS_G8_UINT
        case .Depth_Only, .All:
            return .R24_UNORM_X8_TYPELESS
        }
    case .Depth32Float_Stencil8:
        #partial switch aspect {
        case .Stencil_Only:
            return .X32_TYPELESS_G8X24_UINT
        case .Depth_Only, .All:
            return .R32_FLOAT_X8X24_TYPELESS
        }
    }

    return d3d11_conv_to_dxgi_format(format, loc)
}

/*
Maps a public format to the DXGI format used by depth-stencil views.

Inputs:

- `format`: Public texture format.

Returns:

- The typed DXGI depth-stencil format from `d3d11_conv_to_dxgi_format`.

Note:

- DSVs must use the combined depth-stencil format, never the read-only depth
  SRV format.
*/
d3d11_conv_format_for_dsv :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    return d3d11_conv_to_dxgi_format(format, loc)
}

/*
Maps a public format/aspect set to the DXGI format for SRV/UAV creation.

Inputs:

- `format`: Public texture format.
- `aspects`: Aspect bits requested for the view.

Returns:

- Stencil-only or depth-only format when a combined depth/stencil (or
  depth24/stencil8) format has a single active aspect; otherwise the typed
  format.

Note:

- Depth and stencil formats map to their shader-accessible read format rather
  than the DSV format.
*/
d3d11_conv_format_for_srv_uav :: proc "contextless" (
    format: Texture_Format,
    aspects: Format_Aspects,
    loc := #caller_location,
) -> dxgi.FORMAT {
    // Depth/stencil formats need shader-accessible SRV/UAV view formats.
    if texture_format_is_combined_depth_stencil_format(format, loc) ||
       format == .Depth16_Unorm ||
       format == .Depth24Plus ||
       format == .Depth32_Float ||
       format == .Stencil8 {
        if .Stencil in aspects && .Depth not_in aspects {
            return d3d11_conv_format_for_view(format, .Stencil_Only, loc)
        }
        if .Depth in aspects {
            return d3d11_conv_format_for_view(format, .Depth_Only, loc)
        }
    }
    return d3d11_conv_to_dxgi_format(format, loc)
}

/*
Maps a public vertex attribute format to a DXGI format.

Inputs:

- `format`: Public vertex format.

Returns:

- Matching `dxgi.FORMAT`, or `.UNKNOWN` when unsupported.
*/
d3d11_conv_to_vertex_format :: proc "contextless" (
    format: Vertex_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    // Map public vertex formats component-by-component to DXGI formats.
    #partial switch format {
    case .Uint8:
        return .R8_UINT
    case .Uint8x2:
        return .R8G8_UINT
    case .Uint8x4:
        return .R8G8B8A8_UINT
    case .Sint8:
        return .R8_SINT
    case .Sint8x2:
        return .R8G8_SINT
    case .Sint8x4:
        return .R8G8B8A8_SINT
    case .Unorm8:
        return .R8_UNORM
    case .Unorm8x2:
        return .R8G8_UNORM
    case .Unorm8x4:
        return .R8G8B8A8_UNORM
    case .Snorm8:
        return .R8_SNORM
    case .Snorm8x2:
        return .R8G8_SNORM
    case .Snorm8x4:
        return .R8G8B8A8_SNORM

    case .Uint16:
        return .R16_UINT
    case .Uint16x2:
        return .R16G16_UINT
    case .Uint16x4:
        return .R16G16B16A16_UINT
    case .Sint16:
        return .R16_SINT
    case .Sint16x2:
        return .R16G16_SINT
    case .Sint16x4:
        return .R16G16B16A16_SINT
    case .Unorm16:
        return .R16_UNORM
    case .Unorm16x2:
        return .R16G16_UNORM
    case .Unorm16x4:
        return .R16G16B16A16_UNORM
    case .Snorm16:
        return .R16_SNORM
    case .Snorm16x2:
        return .R16G16_SNORM
    case .Snorm16x4:
        return .R16G16B16A16_SNORM
    case .Float16:
        return .R16_FLOAT
    case .Float16x2:
        return .R16G16_FLOAT
    case .Float16x4:
        return .R16G16B16A16_FLOAT

    case .Float32:
        return .R32_FLOAT
    case .Float32x2:
        return .R32G32_FLOAT
    case .Float32x3:
        return .R32G32B32_FLOAT
    case .Float32x4:
        return .R32G32B32A32_FLOAT
    case .Uint32:
        return .R32_UINT
    case .Uint32x2:
        return .R32G32_UINT
    case .Uint32x3:
        return .R32G32B32_UINT
    case .Uint32x4:
        return .R32G32B32A32_UINT
    case .Sint32:
        return .R32_SINT
    case .Sint32x2:
        return .R32G32_SINT
    case .Sint32x3:
        return .R32G32B32_SINT
    case .Sint32x4:
        return .R32G32B32A32_SINT
    case .Unorm10_10_10_2:
        return .R10G10B10A2_UNORM
    case .Unorm8x4BGRA:
        return .B8G8R8A8_UNORM
    }

    return .UNKNOWN
}

/*
Maps a public index format to a DXGI format.

Inputs:

- `format`: Public index format.

Returns:

- `R16_UINT` or `R32_UINT`, or `.UNKNOWN` when unsupported.
*/
d3d11_conv_to_index_format :: proc "contextless" (
    format: Index_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    // Index buffers support only 16- and 32-bit unsigned indices.
    #partial switch format {
    case .Uint16:
        return .R16_UINT
    case .Uint32:
        return .R32_UINT
    }
    return .UNKNOWN
}

/*
Maps a public compare function to D3D11.

Inputs:

- `compare`: Public compare function.

Returns:

- Matching `d3d11.COMPARISON_FUNC`.

Note:

- `.Undefined` normalizes to `.ALWAYS`.
*/
d3d11_conv_to_compare_function :: proc "contextless" (
    compare: Compare_Function,
    loc := #caller_location,
) -> d3d11.COMPARISON_FUNC {
    // Undefined compare behavior defaults to Always.
    #partial switch compare {
    case .Undefined:
        return .ALWAYS
    case .Never:
        return .NEVER
    case .Less:
        return .LESS
    case .Equal:
        return .EQUAL
    case .Less_Equal:
        return .LESS_EQUAL
    case .Greater:
        return .GREATER
    case .Not_Equal:
        return .NOT_EQUAL
    case .Greater_Equal:
        return .GREATER_EQUAL
    case .Always:
        return .ALWAYS
    }
    return .ALWAYS
}

/*
Maps a public stencil operation to D3D11.

Inputs:

- `op`: Public stencil operation.

Returns:

- Matching `d3d11.STENCIL_OP`; unknown values fall back to `.KEEP`.
*/
d3d11_conv_to_stencil_op :: proc "contextless" (
    op: Stencil_Operation,
    loc := #caller_location,
) -> d3d11.STENCIL_OP {
    // Map public stencil operations to their D3D11 equivalents.
    #partial switch op {
    case .Keep:
        return .KEEP
    case .Zero:
        return .ZERO
    case .Replace:
        return .REPLACE
    case .Invert:
        return .INVERT
    case .Increment_Clamp:
        return .INCR_SAT
    case .Decrement_Clamp:
        return .DECR_SAT
    case .Increment_Wrap:
        return .INCR
    case .Decrement_Wrap:
        return .DECR
    }
    return .KEEP
}

/*
Maps a public blend factor to D3D11.

Inputs:

- `factor`: Public color/alpha blend factor.

Returns:

- Matching `d3d11.BLEND`; `.Undefined` maps to `.ONE` and unknown values fall
  back to `.ONE`.
*/
d3d11_conv_to_blend :: proc "contextless" (
    factor: Blend_Factor,
    loc := #caller_location,
) -> d3d11.BLEND {
    // Map color/alpha blend factors; Undefined defaults to One.
    #partial switch factor {
    case .Undefined, .One:
        return .ONE
    case .Zero:
        return .ZERO
    case .Src:
        return .SRC_COLOR
    case .One_Minus_Src:
        return .INV_SRC_COLOR
    case .Src_Alpha:
        return .SRC_ALPHA
    case .One_Minus_Src_Alpha:
        return .INV_SRC_ALPHA
    case .Dst:
        return .DEST_COLOR
    case .One_Minus_Dst:
        return .INV_DEST_COLOR
    case .Dst_Alpha:
        return .DEST_ALPHA
    case .One_Minus_Dst_Alpha:
        return .INV_DEST_ALPHA
    case .Src_Alpha_Saturated:
        return .SRC_ALPHA_SAT
    case .Constant:
        return .BLEND_FACTOR
    case .One_Minus_Constant:
        return .INV_BLEND_FACTOR
    case .Src1:
        return .SRC1_COLOR
    case .One_Minus_Src1:
        return .INV_SRC1_COLOR
    case .Src1_Alpha:
        return .SRC1_ALPHA
    case .One_Minus_Src1_Alpha:
        return .INV_SRC1_ALPHA
    }
    return .ONE
}

/*
Maps a public blend factor for the alpha channel to D3D11.

Inputs:

- `factor`: Public blend factor.

Returns:

- Alpha-specific D3D11 blend factor for color-style factors; otherwise the
  normal factor mapping.

Note:

- `Src`/`Dst` and their inverse/alpha counterparts map to their explicit-alpha
  equivalents.
*/
d3d11_conv_to_blend_alpha :: proc "contextless" (
    factor: Blend_Factor,
    loc := #caller_location,
) -> d3d11.BLEND {
    // A color-style factor used on the alpha channel maps to its
    // explicitly-alpha equivalent.
    #partial switch factor {
    case .Src:
        return .SRC_ALPHA
    case .One_Minus_Src:
        return .INV_SRC_ALPHA
    case .Dst:
        return .DEST_ALPHA
    case .One_Minus_Dst:
        return .INV_DEST_ALPHA
    case .Src1:
        return .SRC1_ALPHA
    case .One_Minus_Src1:
        return .INV_SRC1_ALPHA
    }
    return d3d11_conv_to_blend(factor, loc)
}

/*
Maps a public blend operation to D3D11.

Inputs:

- `op`: Public blend operation.

Returns:

- Matching `d3d11.BLEND_OP`; unknown values fall back to `.ADD`.
*/
d3d11_conv_to_blend_op :: proc "contextless" (
    op: Blend_Operation,
    loc := #caller_location,
) -> d3d11.BLEND_OP {
    // Map public blend operations; unknown values default to Add.
    #partial switch op {
    case .Add:
        return .ADD
    case .Subtract:
        return .SUBTRACT
    case .Reverse_Subtract:
        return .REV_SUBTRACT
    case .Min:
        return .MIN
    case .Max:
        return .MAX
    }
    return .ADD
}

/*
Returns the number of channels in a public texture format.

Inputs:

- `format`: Public texture format.

Returns:

- Count of red/green/blue/alpha channels present.
*/
d3d11_format_component_count :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> int {
    // Count only RGBA channel bits reported by the shared format helper.
    return card(texture_format_channels(format, loc) & TEXTURE_CHANNEL_RGBA)
}

/*
Maps public color-write enable flags to a D3D11 write mask byte.

Inputs:

- `writes`: Channel-write flags.

Returns:

- Bitmask with D3D11 red/green/blue/alpha bits set.
*/
d3d11_conv_to_color_write_mask :: proc "contextless" (
    writes: Color_Writes,
    loc := #caller_location,
) -> u8 {
    // Set the D3D11 write-enable bit for each requested channel.
    mask: u8
    if .Red in writes {
        mask |= 1 << u8(d3d11.COLOR_WRITE_ENABLE.RED)
    }
    if .Green in writes {
        mask |= 1 << u8(d3d11.COLOR_WRITE_ENABLE.GREEN)
    }
    if .Blue in writes {
        mask |= 1 << u8(d3d11.COLOR_WRITE_ENABLE.BLUE)
    }
    if .Alpha in writes {
        mask |= 1 << u8(d3d11.COLOR_WRITE_ENABLE.ALPHA)
    }
    return mask
}

/*
Maps a public sampler address mode to D3D11.

Inputs:

- `mode`: Public address mode.

Returns:

- Matching `d3d11.TEXTURE_ADDRESS_MODE`; unknown values fall back to `.CLAMP`.
*/
d3d11_conv_to_address_mode :: proc "contextless" (
    mode: Address_Mode,
    loc := #caller_location,
) -> d3d11.TEXTURE_ADDRESS_MODE {
    // Map sampler address modes; unknown values default to Clamp.
    #partial switch mode {
    case .Clamp_To_Edge:
        return .CLAMP
    case .Repeat:
        return .WRAP
    case .Mirror_Repeat:
        return .MIRROR
    case .Clamp_To_Border:
        return .BORDER
    }
    return .CLAMP
}

/*
Selects the D3D11 sampler filter from min/mag/mip, comparison and anisotropy.

Inputs:

- `min`: Minification filter mode.
- `mag`: Magnification filter mode.
- `mip`: Mipmap filter mode.
- `compare`: Whether a comparison sampler is requested.
- `anisotropy`: Anisotropy clamp value.

Returns:

- Matching `d3d11.FILTER` enumeration value.

Note:

- Anisotropy greater than one selects anisotropic (or comparison anisotropic)
  filtering; otherwise min/mag/mip combinations select point/linear filters and
  comparison variants.
*/
d3d11_conv_to_filter :: proc "contextless" (
    min: Filter_Mode,
    mag: Filter_Mode,
    mip: Mipmap_Filter_Mode,
    compare: bool,
    anisotropy: u16,
    loc := #caller_location,
) -> d3d11.FILTER {
    // Anisotropy above one selects anisotropic filtering before point/linear
    // combinations are considered.
    if anisotropy > 1 {
        if compare {
            return .COMPARISON_ANISOTROPIC
        }
        return .ANISOTROPIC
    }

    // Comparison samplers select the COMPARISON_* filter family.
    if compare {
        switch min {
        case .Nearest:
            switch mag {
            case .Nearest:
                if mip == .Nearest {
                    return .COMPARISON_MIN_MAG_MIP_POINT
                }
                return .COMPARISON_MIN_MAG_POINT_MIP_LINEAR
            case .Linear:
                if mip == .Nearest {
                    return .COMPARISON_MIN_POINT_MAG_LINEAR_MIP_POINT
                }
                return .COMPARISON_MIN_POINT_MAG_MIP_LINEAR
            }
        case .Linear:
            switch mag {
            case .Nearest:
                if mip == .Nearest {
                    return .COMPARISON_MIN_LINEAR_MAG_MIP_POINT
                }
                return .COMPARISON_MIN_LINEAR_MAG_POINT_MIP_LINEAR
            case .Linear:
                if mip == .Nearest {
                    return .COMPARISON_MIN_MAG_LINEAR_MIP_POINT
                }
                return .COMPARISON_MIN_MAG_MIP_LINEAR
            }
        }
    }

    // Non-comparison sampling selects the standard min/mag/mip filter family.
    switch min {
    case .Nearest:
        switch mag {
        case .Nearest:
            return .MIN_MAG_MIP_POINT if mip == .Nearest else .MIN_MAG_POINT_MIP_LINEAR
        case .Linear:
            return(
                .MIN_POINT_MAG_LINEAR_MIP_POINT if mip == .Nearest else .MIN_POINT_MAG_MIP_LINEAR \
            )
        }
    case .Linear:
        switch mag {
        case .Nearest:
            return(
                .MIN_LINEAR_MAG_MIP_POINT if mip == .Nearest else .MIN_LINEAR_MAG_POINT_MIP_LINEAR \
            )
        case .Linear:
            return .MIN_MAG_LINEAR_MIP_POINT if mip == .Nearest else .MIN_MAG_MIP_LINEAR
        }
    }
    return .MIN_MAG_MIP_POINT
}

/*
Maps a public primitive topology to D3D11.

Inputs:

- `topology`: Public primitive topology.

Returns:

- Matching `d3d11.PRIMITIVE_TOPOLOGY`.

Note:

- Unknown topologies are unreachable.
*/
d3d11_conv_to_primitive_topology :: proc "contextless" (
    topology: Primitive_Topology,
    loc := #caller_location,
) -> d3d11.PRIMITIVE_TOPOLOGY {
    // Map the five public primitive topologies directly.
    #partial switch topology {
    case .Point_List:
        return .POINTLIST
    case .Line_List:
        return .LINELIST
    case .Line_Strip:
        return .LINESTRIP
    case .Triangle_List:
        return .TRIANGLELIST
    case .Triangle_Strip:
        return .TRIANGLESTRIP
    }
    unreachable()
}

/*
Maps a public cull mode to D3D11.

Inputs:

- `cull`: Public cull mode.

Returns:

- Matching `d3d11.CULL_MODE`; unknown values fall back to `.NONE`.
*/
d3d11_conv_to_cull_mode :: proc "contextless" (
    cull: Cull_Mode,
    loc := #caller_location,
) -> d3d11.CULL_MODE {
    // Map cull modes; unknown values default to no culling.
    #partial switch cull {
    case .None:
        return .NONE
    case .Front:
        return .FRONT
    case .Back:
        return .BACK
    }
    return .NONE
}

/*
Maps a public polygon mode to D3D11.

Inputs:

- `mode`: Public polygon mode.

Returns:

- `.SOLID` or `.WIREFRAME`; `.Point` maps to `.SOLID`.

Note:

- D3D11 has no point-fill rasterizer mode; callers gate `.Point` on the feature.
*/
d3d11_conv_to_fill_mode :: proc "contextless" (
    mode: Polygon_Mode,
    loc := #caller_location,
) -> d3d11.FILL_MODE {
    // Map fill modes; Point falls back to solid fill.
    #partial switch mode {
    case .Fill:
        return .SOLID
    case .Line:
        return .WIREFRAME
    case .Point:
        // D3D11 has no point-fill rasterizer mode; a point list is the closest
        // topology-level equivalent. Callers gate this behind the feature.
        return .SOLID
    }
    return .SOLID
}

/*
Maps public buffer usages to D3D11 bind flags.

Inputs:

- `uses`: Requested buffer usages.

Returns:

- Combined `d3d11.BIND_FLAGS` for vertex/index/constant/UAV/SRV bindings.

Note:

- GPU-writable storage buffers must not also be mappable; asserts otherwise.
- Copy-only buffers receive SRV+UAV flags so compute-shader buffer<->texture
  blits can bind them.
*/
d3d11_conv_to_buffer_bind_flags :: proc "contextless" (
    uses: Buffer_Uses,
    loc := #caller_location,
) -> d3d11.BIND_FLAGS {
    // Accumulate bind flags for each requested buffer usage.
    bind_flags: d3d11.BIND_FLAGS

    if .Vertex in uses {
        bind_flags |= {.VERTEX_BUFFER}
    }
    if .Index in uses {
        bind_flags |= {.INDEX_BUFFER}
    }
    if .Uniform in uses {
        bind_flags |= {.CONSTANT_BUFFER}
    }
    if .Storage_Read_Write in uses {
        assert_contextless(
            !buffer_uses_is_mappable(uses),
            "GPU-writable storage buffer cannot also be mappable",
            loc,
        )
        bind_flags |= {.UNORDERED_ACCESS}
    }
    if .Storage_Read_Only in uses {
        bind_flags |= {.SHADER_RESOURCE}
    }

    // D3D11 has no native buffer<->texture copy path. Buffers that exist purely
    // as CopySrc/CopyDst staging for such copies go through a compute-shader copy
    // instead, which requires SRV and UAV binding.
    if buffer_uses_is_subset(uses, BUFFER_USES_COPY) && uses != {} {
        bind_flags |= {.SHADER_RESOURCE, .UNORDERED_ACCESS}
    }

    return bind_flags
}

/*
Maps public buffer usages to D3D11 resource misc flags.

Inputs:

- `uses`: Requested buffer usages.

Returns:

- Misc flags enabling raw views for storage/copy-only buffers and draw-
  indirect arguments for indirect buffers.
*/
d3d11_conv_to_buffer_misc_flags :: proc "contextless" (
    uses: Buffer_Uses,
    loc := #caller_location,
) -> d3d11.RESOURCE_MISC_FLAGS {
    // Enable raw views for storage/copy buffers and indirect-args for indirect.
    misc_flags: d3d11.RESOURCE_MISC_FLAGS

    if (uses & (Buffer_Uses{.Storage_Read_Write, .Storage_Read_Only})) != {} {
        misc_flags |= {.BUFFER_ALLOW_RAW_VIEWS}
    }
    if buffer_uses_is_subset(uses, BUFFER_USES_COPY) && uses != {} {
        misc_flags |= {.BUFFER_ALLOW_RAW_VIEWS}
    }
    if .Indirect in uses {
        misc_flags |= {.DRAWINDIRECT_ARGS}
    }

    return misc_flags
}

/*
Maps public texture usages to D3D11 bind flags.

Inputs:

- `uses`: Requested texture usages.

Returns:

- Combined `d3d11.BIND_FLAGS` for render-target, depth-stencil, UAV and SRV
  bindings.
*/
d3d11_conv_to_texture_bind_flags :: proc "contextless" (
    uses: Texture_Uses,
    loc := #caller_location,
) -> d3d11.BIND_FLAGS {
    // Accumulate render-target, depth-stencil, UAV and SRV bind flags.
    bind_flags: d3d11.BIND_FLAGS

    if .Color_Target in uses {
        bind_flags |= {.RENDER_TARGET}
    }
    if uses & (Texture_Uses{.Depth_Read, .Depth_Write, .Stencil_Read, .Stencil_Write}) != {} {
        bind_flags |= {.DEPTH_STENCIL}
    }
    if uses & (Texture_Uses{.Storage_Write_Only, .Storage_Read_Write, .Storage_Atomic}) != {} {
        bind_flags |= {.UNORDERED_ACCESS}
    }
    if uses & (Texture_Uses{.Resource, .Storage_Read_Only, .Depth_Sampled, .Stencil_Sampled}) !=
       {} {
        bind_flags |= {.SHADER_RESOURCE}
    }

    return bind_flags
}
