#+build windows
#+private
#+vet explicit-allocators
package gpu

// Vendor
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

d3d11_conv_to_dxgi_format :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    assert_contextless(format != .Undefined, "Invalid texture format", loc)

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

// Resource-creation format: typeless where the format can be view-cast, so a
// view can select sRGB/non-sRGB or a depth-stencil aspect.
d3d11_conv_format_typeless :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    assert_contextless(format != .Undefined, "Invalid texture format", loc)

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

    return d3d11_conv_to_dxgi_format(format, loc)
}

// Format used when creating a view (SRV/UAV/DSV/RTV) of `format`. Depth/stencil
// combined formats need aspect-specific view formats.
d3d11_conv_format_for_view :: proc "contextless" (
    format: Texture_Format,
    aspect: Texture_Aspect,
    loc := #caller_location,
) -> dxgi.FORMAT {
    assert_contextless(format != .Undefined, "Invalid texture format", loc)

    #partial switch format {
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

// Depth-stencil view format: DSVs must use the depth-stencil format, never the
// depth read-only SRV format.
d3d11_conv_format_for_dsv :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    return d3d11_conv_to_dxgi_format(format, loc)
}

// Depth/stencil combined formats require aspect-specific SRV formats; other
// formats map directly.
d3d11_conv_format_for_srv_uav :: proc "contextless" (
    format: Texture_Format,
    aspects: Format_Aspects,
    loc := #caller_location,
) -> dxgi.FORMAT {
    if texture_format_is_combined_depth_stencil_format(format, loc) ||
       format == .Depth24Plus ||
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

d3d11_conv_to_vertex_format :: proc "contextless" (
    format: Vertex_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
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

d3d11_conv_to_index_format :: proc "contextless" (
    format: Index_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    #partial switch format {
    case .Uint16:
        return .R16_UINT
    case .Uint32:
        return .R32_UINT
    }
    return .UNKNOWN
}

d3d11_conv_to_compare_function :: proc "contextless" (
    compare: Compare_Function,
    loc := #caller_location,
) -> d3d11.COMPARISON_FUNC {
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

d3d11_conv_to_stencil_op :: proc "contextless" (
    op: Stencil_Operation,
    loc := #caller_location,
) -> d3d11.STENCIL_OP {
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

d3d11_conv_to_blend :: proc "contextless" (
    factor: Blend_Factor,
    loc := #caller_location,
) -> d3d11.BLEND {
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

d3d11_conv_to_blend_op :: proc "contextless" (
    op: Blend_Operation,
    loc := #caller_location,
) -> d3d11.BLEND_OP {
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

d3d11_format_component_count :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> int {
    return card(texture_format_channels(format, loc) & TEXTURE_CHANNEL_RGBA)
}

d3d11_conv_to_color_write_mask :: proc "contextless" (
    writes: Color_Writes,
    loc := #caller_location,
) -> u8 {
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

d3d11_conv_to_address_mode :: proc "contextless" (
    mode: Address_Mode,
    loc := #caller_location,
) -> d3d11.TEXTURE_ADDRESS_MODE {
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

d3d11_conv_to_filter :: proc "contextless" (
    min: Filter_Mode,
    mag: Filter_Mode,
    mip: Mipmap_Filter_Mode,
    compare: bool,
    anisotropy: u16,
    loc := #caller_location,
) -> d3d11.FILTER {
    if anisotropy > 1 {
        if compare {
            return .COMPARISON_ANISOTROPIC
        }
        return .ANISOTROPIC
    }

    if compare {
        switch min {
        case .Nearest:
            switch mag {
            case .Nearest:
                return(
                    .COMPARISON_MIN_MAG_MIP_POINT if mip == .Nearest else .COMPARISON_MIN_MAG_POINT_MIP_LINEAR \
                )
            case .Linear:
                return(
                    .COMPARISON_MIN_POINT_MAG_LINEAR_MIP_POINT if mip == .Nearest else .COMPARISON_MIN_POINT_MAG_MIP_LINEAR \
                )
            }
        case .Linear:
            switch mag {
            case .Nearest:
                return(
                    .COMPARISON_MIN_LINEAR_MAG_MIP_POINT if mip == .Nearest else .COMPARISON_MIN_LINEAR_MAG_POINT_MIP_LINEAR \
                )
            case .Linear:
                return(
                    .COMPARISON_MIN_MAG_LINEAR_MIP_POINT if mip == .Nearest else .COMPARISON_MIN_MAG_MIP_LINEAR \
                )
            }
        }
    }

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

d3d11_conv_to_primitive_topology :: proc "contextless" (
    topology: Primitive_Topology,
    loc := #caller_location,
) -> d3d11.PRIMITIVE_TOPOLOGY {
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

d3d11_conv_to_cull_mode :: proc "contextless" (
    cull: Cull_Mode,
    loc := #caller_location,
) -> d3d11.CULL_MODE {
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

d3d11_conv_to_fill_mode :: proc "contextless" (
    mode: Polygon_Mode,
    loc := #caller_location,
) -> d3d11.FILL_MODE {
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

d3d11_conv_to_buffer_bind_flags :: proc "contextless" (
    uses: Buffer_Uses,
    loc := #caller_location,
) -> d3d11.BIND_FLAGS {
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

d3d11_conv_to_buffer_misc_flags :: proc "contextless" (
    uses: Buffer_Uses,
    loc := #caller_location,
) -> d3d11.RESOURCE_MISC_FLAGS {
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

d3d11_conv_to_texture_bind_flags :: proc "contextless" (
    uses: Texture_Uses,
    loc := #caller_location,
) -> d3d11.BIND_FLAGS {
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
