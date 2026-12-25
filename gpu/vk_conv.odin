#+build !js
#+vet explicit-allocators
package gpu

// Vendor
import gpua "allocator"
import vk "vendor:vulkan"

/*
Conversions between the public GPU types and Vulkan types.

The backend translates formats, usage flags, pipeline state, barrier masks and
memory policy by hand. Most switches cover the full public enum, so adding a
new enum member fails compilation until its Vulkan mapping is provided;
procedures that accumulate flag masks use a named return and leave the mask
empty when no bit applies.
*/

// -----------------------------------------------------------------------------
// Formats and surface state
// -----------------------------------------------------------------------------

/*
Maps a public `Texture_Format` to the closest native `vk.Format`.

Most entries are a direct one-to-one mapping. The depth/stencil emulation
formats use `caps` because the API lets the backend choose a supported Vulkan
replacement when a specific format is unavailable: `.Depth24Plus` selects
`.X8_D24_UNORM_PACK32` only when `caps.texture_d24` is set and otherwise falls
back to `.D32_SFLOAT`; `.Depth24Plus_Stencil8` selects `.D24_UNORM_S8_UINT` only
when `caps.texture_d24_s8` is set and otherwise uses `.D32_SFLOAT_S8_UINT`;
`.Stencil8` prefers `.S8_UINT`, then `.D24_UNORM_S8_UINT`, and finally
`.D32_SFLOAT_S8_UINT`. `.Undefined` maps to `.UNDEFINED`.

The switch covers every `Texture_Format` member, so adding a format fails
compilation until it gets a Vulkan mapping.

Inputs:

- `caps`: Adapter capabilities used to choose the emulated depth/stencil
  format.
- `format`: Public texture format to convert.

Returns:

- The Vulkan format used to create or query the texture.

Note:

- `vk_conv_from_format` cannot always invert a fallback: for example a
  `.Depth24Plus` texture created as `.D32_SFLOAT` reads back as `.Depth32_Float`.
*/
vk_conv_to_format :: proc(caps: VK_Private_Capabilities, format: Texture_Format) -> vk.Format {
    switch format {
    case .R8_Unorm:
        return .R8_UNORM
    case .R8_Snorm:
        return .R8_SNORM
    case .R8_Uint:
        return .R8_UINT
    case .R8_Sint:
        return .R8_SINT
    case .R16_Uint:
        return .R16_UINT
    case .R16_Sint:
        return .R16_SINT
    case .R16_Unorm:
        return .R16_UNORM
    case .R16_Snorm:
        return .R16_SNORM
    case .R16_Float:
        return .R16_SFLOAT
    case .RG8_Unorm:
        return .R8G8_UNORM
    case .RG8_Snorm:
        return .R8G8_SNORM
    case .RG8_Uint:
        return .R8G8_UINT
    case .RG8_Sint:
        return .R8G8_SINT
    case .RG16_Unorm:
        return .R16G16_UNORM
    case .RG16_Snorm:
        return .R16G16_SNORM
    case .R32_Uint:
        return .R32_UINT
    case .R32_Sint:
        return .R32_SINT
    case .R32_Float:
        return .R32_SFLOAT
    case .RG16_Uint:
        return .R16G16_UINT
    case .RG16_Sint:
        return .R16G16_SINT
    case .RG16_Float:
        return .R16G16_SFLOAT
    case .RGBA8_Unorm:
        return .R8G8B8A8_UNORM
    case .RGBA8_Unorm_Srgb:
        return .R8G8B8A8_SRGB
    case .BGRA8_Unorm_Srgb:
        return .B8G8R8A8_SRGB
    case .RGBA8_Snorm:
        return .R8G8B8A8_SNORM
    case .BGRA8_Unorm:
        return .B8G8R8A8_UNORM
    case .RGBA8_Uint:
        return .R8G8B8A8_UINT
    case .RGBA8_Sint:
        return .R8G8B8A8_SINT
    case .RGB10A2_Uint:
        return .A2B10G10R10_UINT_PACK32
    case .RGB10A2_Unorm:
        return .A2B10G10R10_UNORM_PACK32
    case .RG11B10_Ufloat:
        return .B10G11R11_UFLOAT_PACK32
    case .RG32_Uint:
        return .R32G32_UINT
    case .RG32_Sint:
        return .R32G32_SINT
    case .RG32_Float:
        return .R32G32_SFLOAT
    case .RGBA16_Uint:
        return .R16G16B16A16_UINT
    case .RGBA16_Sint:
        return .R16G16B16A16_SINT
    case .RGBA16_Unorm:
        return .R16G16B16A16_UNORM
    case .RGBA16_Snorm:
        return .R16G16B16A16_SNORM
    case .RGBA16_Float:
        return .R16G16B16A16_SFLOAT
    case .RGBA32_Uint:
        return .R32G32B32A32_UINT
    case .RGBA32_Sint:
        return .R32G32B32A32_SINT
    case .RGBA32_Float:
        return .R32G32B32A32_SFLOAT
    case .Depth32_Float:
        return .D32_SFLOAT
    case .Depth32Float_Stencil8:
        return .D32_SFLOAT_S8_UINT

    case .Depth24Plus:
        // Prefer the packed 24-bit format and fall back to 32-bit float.
        return caps.texture_d24 ? .X8_D24_UNORM_PACK32 : .D32_SFLOAT

    case .Depth24Plus_Stencil8:
        // Prefer packed 24-bit depth plus stencil and fall back to 32-bit.
        return caps.texture_d24_s8 ? .D24_UNORM_S8_UINT : .D32_SFLOAT_S8_UINT

    case .Stencil8:
        // Prefer standalone stencil, then a combined depth/stencil fallback.
        if caps.texture_s8 {
            return .S8_UINT
        }
        if caps.texture_d24_s8 {
            return .D24_UNORM_S8_UINT
        }
        return .D32_SFLOAT_S8_UINT

    case .Depth16_Unorm:
        return .D16_UNORM
    case .NV12:
        return .G8_B8R8_2PLANE_420_UNORM
    case .P010:
        return .G10X6_B10X6R10X6_2PLANE_420_UNORM_3PACK16
    case .RGB9E5_Ufloat:
        return .E5B9G9R9_UFLOAT_PACK32
    case .BC1RGBA_Unorm:
        return .BC1_RGBA_UNORM_BLOCK
    case .BC1RGBA_Unorm_Srgb:
        return .BC1_RGBA_SRGB_BLOCK
    case .BC2RGBA_Unorm:
        return .BC2_UNORM_BLOCK
    case .BC2RGBA_Unorm_Srgb:
        return .BC2_SRGB_BLOCK
    case .BC3RGBA_Unorm:
        return .BC3_UNORM_BLOCK
    case .BC3RGBA_Unorm_Srgb:
        return .BC3_SRGB_BLOCK
    case .BC4R_Unorm:
        return .BC4_UNORM_BLOCK
    case .BC4R_Snorm:
        return .BC4_SNORM_BLOCK
    case .BC5RG_Unorm:
        return .BC5_UNORM_BLOCK
    case .BC5RG_Snorm:
        return .BC5_SNORM_BLOCK
    case .BC6HRGB_Ufloat:
        return .BC6H_UFLOAT_BLOCK
    case .BC6HRGB_Float:
        return .BC6H_SFLOAT_BLOCK
    case .BC7RGBA_Unorm:
        return .BC7_UNORM_BLOCK
    case .BC7RGBA_Unorm_Srgb:
        return .BC7_SRGB_BLOCK
    case .ETC2RGB8_Unorm:
        return .ETC2_R8G8B8_UNORM_BLOCK
    case .ETC2RGB8_Unorm_Srgb:
        return .ETC2_R8G8B8_SRGB_BLOCK
    case .ETC2RGB8A1_Unorm:
        return .ETC2_R8G8B8A1_UNORM_BLOCK
    case .ETC2RGB8A1_Unorm_Srgb:
        return .ETC2_R8G8B8A1_SRGB_BLOCK
    case .ETC2RGBA8_Unorm:
        return .ETC2_R8G8B8A8_UNORM_BLOCK
    case .ETC2RGBA8_Unorm_Srgb:
        return .ETC2_R8G8B8A8_SRGB_BLOCK
    case .EACR11_Unorm:
        return .EAC_R11_UNORM_BLOCK
    case .EACR11_Snorm:
        return .EAC_R11_SNORM_BLOCK
    case .EACRG11_Unorm:
        return .EAC_R11G11_UNORM_BLOCK
    case .EACRG11_Snorm:
        return .EAC_R11G11_SNORM_BLOCK

    case .ASTC4x4_Unorm:
        return .ASTC_4x4_UNORM_BLOCK
    case .ASTC5x4_Unorm:
        return .ASTC_5x4_UNORM_BLOCK
    case .ASTC5x5_Unorm:
        return .ASTC_5x5_UNORM_BLOCK
    case .ASTC6x5_Unorm:
        return .ASTC_6x5_UNORM_BLOCK
    case .ASTC6x6_Unorm:
        return .ASTC_6x6_UNORM_BLOCK
    case .ASTC8x5_Unorm:
        return .ASTC_8x5_UNORM_BLOCK
    case .ASTC8x6_Unorm:
        return .ASTC_8x6_UNORM_BLOCK
    case .ASTC8x8_Unorm:
        return .ASTC_8x8_UNORM_BLOCK
    case .ASTC10x5_Unorm:
        return .ASTC_10x5_UNORM_BLOCK
    case .ASTC10x6_Unorm:
        return .ASTC_10x6_UNORM_BLOCK
    case .ASTC10x8_Unorm:
        return .ASTC_10x8_UNORM_BLOCK
    case .ASTC10x10_Unorm:
        return .ASTC_10x10_UNORM_BLOCK
    case .ASTC12x10_Unorm:
        return .ASTC_12x10_UNORM_BLOCK
    case .ASTC12x12_Unorm:
        return .ASTC_12x12_UNORM_BLOCK
    case .ASTC4x4_Unorm_Srgb:
        return .ASTC_4x4_SRGB_BLOCK
    case .ASTC5x4_Unorm_Srgb:
        return .ASTC_5x4_SRGB_BLOCK
    case .ASTC5x5_Unorm_Srgb:
        return .ASTC_5x5_SRGB_BLOCK
    case .ASTC6x5_Unorm_Srgb:
        return .ASTC_6x5_SRGB_BLOCK
    case .ASTC6x6_Unorm_Srgb:
        return .ASTC_6x6_SRGB_BLOCK
    case .ASTC8x5_Unorm_Srgb:
        return .ASTC_8x5_SRGB_BLOCK
    case .ASTC8x6_Unorm_Srgb:
        return .ASTC_8x6_SRGB_BLOCK
    case .ASTC8x8_Unorm_Srgb:
        return .ASTC_8x8_SRGB_BLOCK
    case .ASTC10x5_Unorm_Srgb:
        return .ASTC_10x5_SRGB_BLOCK
    case .ASTC10x6_Unorm_Srgb:
        return .ASTC_10x6_SRGB_BLOCK
    case .ASTC10x8_Unorm_Srgb:
        return .ASTC_10x8_SRGB_BLOCK
    case .ASTC10x10_Unorm_Srgb:
        return .ASTC_10x10_SRGB_BLOCK
    case .ASTC12x10_Unorm_Srgb:
        return .ASTC_12x10_SRGB_BLOCK
    case .ASTC12x12_Unorm_Srgb:
        return .ASTC_12x12_SRGB_BLOCK

    case .Undefined:
        return .UNDEFINED
    }
    unreachable()
}

/*
Maps a native `vk.Format` back to the public `Texture_Format`.

The reverse table covers every Vulkan format the backend creates or can see in
surface capabilities, including the packed 10-bit and BGRA variants, depth and
stencil formats, compressed color formats, and the two-planar `.NV12` and `.P010`
formats. Formats with no direct public equivalent fall through to `.Undefined`
instead of failing.

Inputs:

- `format`: Vulkan format to inspect.

Returns:

- The matching `Texture_Format`, or `.Undefined` when the format is not part
  of the API's format set.

Note:

- Depth/stencil formats that a driver exposes directly map to their explicit
  public counterparts (`.X8_D24_UNORM_PACK32` to `.Depth24Plus`,
  `.D24_UNORM_S8_UINT` to `.Depth24Plus_Stencil8`, and `.S8_UINT` to `.Stencil8`).
  Emulation fallbacks no longer map back to the format that requested them; see
  `vk_conv_to_format`.
*/
vk_conv_from_format :: proc(format: vk.Format) -> Texture_Format {
    #partial switch format {
    case .R8_UNORM:
        return .R8_Unorm
    case .R8_SNORM:
        return .R8_Snorm
    case .R8_UINT:
        return .R8_Uint
    case .R8_SINT:
        return .R8_Sint
    case .R16_UINT:
        return .R16_Uint
    case .R16_SINT:
        return .R16_Sint
    case .R16_UNORM:
        return .R16_Unorm
    case .R16_SNORM:
        return .R16_Snorm
    case .R16_SFLOAT:
        return .R16_Float
    case .R8G8_UNORM:
        return .RG8_Unorm
    case .R8G8_SNORM:
        return .RG8_Snorm
    case .R8G8_UINT:
        return .RG8_Uint
    case .R8G8_SINT:
        return .RG8_Sint
    case .R16G16_UNORM:
        return .RG16_Unorm
    case .R16G16_SNORM:
        return .RG16_Snorm
    case .R32_UINT:
        return .R32_Uint
    case .R32_SINT:
        return .R32_Sint
    case .R32_SFLOAT:
        return .R32_Float
    case .R16G16_UINT:
        return .RG16_Uint
    case .R16G16_SINT:
        return .RG16_Sint
    case .R16G16_SFLOAT:
        return .RG16_Float
    case .R8G8B8A8_UNORM:
        return .RGBA8_Unorm
    case .R8G8B8A8_SRGB:
        return .RGBA8_Unorm_Srgb
    case .B8G8R8A8_SRGB:
        return .BGRA8_Unorm_Srgb
    case .R8G8B8A8_SNORM:
        return .RGBA8_Snorm
    case .B8G8R8A8_UNORM:
        return .BGRA8_Unorm
    case .R8G8B8A8_UINT:
        return .RGBA8_Uint
    case .R8G8B8A8_SINT:
        return .RGBA8_Sint
    case .A2B10G10R10_UINT_PACK32:
        return .RGB10A2_Uint
    case .A2B10G10R10_UNORM_PACK32:
        return .RGB10A2_Unorm
    case .B10G11R11_UFLOAT_PACK32:
        return .RG11B10_Ufloat
    case .R32G32_UINT:
        return .RG32_Uint
    case .R32G32_SINT:
        return .RG32_Sint
    case .R32G32_SFLOAT:
        return .RG32_Float
    case .R16G16B16A16_UINT:
        return .RGBA16_Uint
    case .R16G16B16A16_SINT:
        return .RGBA16_Sint
    case .R16G16B16A16_UNORM:
        return .RGBA16_Unorm
    case .R16G16B16A16_SNORM:
        return .RGBA16_Snorm
    case .R16G16B16A16_SFLOAT:
        return .RGBA16_Float
    case .R32G32B32A32_UINT:
        return .RGBA32_Uint
    case .R32G32B32A32_SINT:
        return .RGBA32_Sint
    case .R32G32B32A32_SFLOAT:
        return .RGBA32_Float
    case .D32_SFLOAT:
        return .Depth32_Float
    case .D32_SFLOAT_S8_UINT:
        return .Depth32Float_Stencil8

    case .X8_D24_UNORM_PACK32:
        return .Depth24Plus
    case .D24_UNORM_S8_UINT:
        return .Depth24Plus_Stencil8
    case .S8_UINT:
        return .Stencil8

    case .D16_UNORM:
        return .Depth16_Unorm
    case .E5B9G9R9_UFLOAT_PACK32:
        return .RGB9E5_Ufloat
    case .BC1_RGBA_UNORM_BLOCK:
        return .BC1RGBA_Unorm
    case .BC1_RGBA_SRGB_BLOCK:
        return .BC1RGBA_Unorm_Srgb
    case .BC2_UNORM_BLOCK:
        return .BC2RGBA_Unorm
    case .BC2_SRGB_BLOCK:
        return .BC2RGBA_Unorm_Srgb
    case .BC3_UNORM_BLOCK:
        return .BC3RGBA_Unorm
    case .BC3_SRGB_BLOCK:
        return .BC3RGBA_Unorm_Srgb
    case .BC4_UNORM_BLOCK:
        return .BC4R_Unorm
    case .BC4_SNORM_BLOCK:
        return .BC4R_Snorm
    case .BC5_UNORM_BLOCK:
        return .BC5RG_Unorm
    case .BC5_SNORM_BLOCK:
        return .BC5RG_Snorm
    case .BC6H_UFLOAT_BLOCK:
        return .BC6HRGB_Ufloat
    case .BC6H_SFLOAT_BLOCK:
        return .BC6HRGB_Float
    case .BC7_UNORM_BLOCK:
        return .BC7RGBA_Unorm
    case .BC7_SRGB_BLOCK:
        return .BC7RGBA_Unorm_Srgb
    case .ETC2_R8G8B8_UNORM_BLOCK:
        return .ETC2RGB8_Unorm
    case .ETC2_R8G8B8_SRGB_BLOCK:
        return .ETC2RGB8_Unorm_Srgb
    case .ETC2_R8G8B8A1_UNORM_BLOCK:
        return .ETC2RGB8A1_Unorm
    case .ETC2_R8G8B8A1_SRGB_BLOCK:
        return .ETC2RGB8A1_Unorm_Srgb
    case .ETC2_R8G8B8A8_UNORM_BLOCK:
        return .ETC2RGBA8_Unorm
    case .ETC2_R8G8B8A8_SRGB_BLOCK:
        return .ETC2RGBA8_Unorm_Srgb
    case .EAC_R11_UNORM_BLOCK:
        return .EACR11_Unorm
    case .EAC_R11_SNORM_BLOCK:
        return .EACR11_Snorm
    case .EAC_R11G11_UNORM_BLOCK:
        return .EACRG11_Unorm
    case .EAC_R11G11_SNORM_BLOCK:
        return .EACRG11_Snorm

    case .ASTC_4x4_UNORM_BLOCK:
        return .ASTC4x4_Unorm
    case .ASTC_5x4_UNORM_BLOCK:
        return .ASTC5x4_Unorm
    case .ASTC_5x5_UNORM_BLOCK:
        return .ASTC5x5_Unorm
    case .ASTC_6x5_UNORM_BLOCK:
        return .ASTC6x5_Unorm
    case .ASTC_6x6_UNORM_BLOCK:
        return .ASTC6x6_Unorm
    case .ASTC_8x5_UNORM_BLOCK:
        return .ASTC8x5_Unorm
    case .ASTC_8x6_UNORM_BLOCK:
        return .ASTC8x6_Unorm
    case .ASTC_8x8_UNORM_BLOCK:
        return .ASTC8x8_Unorm
    case .ASTC_10x5_UNORM_BLOCK:
        return .ASTC10x5_Unorm
    case .ASTC_10x6_UNORM_BLOCK:
        return .ASTC10x6_Unorm
    case .ASTC_10x8_UNORM_BLOCK:
        return .ASTC10x8_Unorm
    case .ASTC_10x10_UNORM_BLOCK:
        return .ASTC10x10_Unorm
    case .ASTC_12x10_UNORM_BLOCK:
        return .ASTC12x10_Unorm
    case .ASTC_12x12_UNORM_BLOCK:
        return .ASTC12x12_Unorm
    case .ASTC_4x4_SRGB_BLOCK:
        return .ASTC4x4_Unorm_Srgb
    case .ASTC_5x4_SRGB_BLOCK:
        return .ASTC5x4_Unorm_Srgb
    case .ASTC_5x5_SRGB_BLOCK:
        return .ASTC5x5_Unorm_Srgb
    case .ASTC_6x5_SRGB_BLOCK:
        return .ASTC6x5_Unorm_Srgb
    case .ASTC_6x6_SRGB_BLOCK:
        return .ASTC6x6_Unorm_Srgb
    case .ASTC_8x5_SRGB_BLOCK:
        return .ASTC8x5_Unorm_Srgb
    case .ASTC_8x6_SRGB_BLOCK:
        return .ASTC8x6_Unorm_Srgb
    case .ASTC_8x8_SRGB_BLOCK:
        return .ASTC8x8_Unorm_Srgb
    case .ASTC_10x5_SRGB_BLOCK:
        return .ASTC10x5_Unorm_Srgb
    case .ASTC_10x6_SRGB_BLOCK:
        return .ASTC10x6_Unorm_Srgb
    case .ASTC_10x8_SRGB_BLOCK:
        return .ASTC10x8_Unorm_Srgb
    case .ASTC_10x10_SRGB_BLOCK:
        return .ASTC10x10_Unorm_Srgb
    case .ASTC_12x10_SRGB_BLOCK:
        return .ASTC12x10_Unorm_Srgb
    case .ASTC_12x12_SRGB_BLOCK:
        return .ASTC12x12_Unorm_Srgb

    case .G8_B8R8_2PLANE_420_UNORM:
        return .NV12
    case .G10X6_B10X6R10X6_2PLANE_420_UNORM_3PACK16:
        return .P010

    case:
        // Driver-specific or otherwise unsupported native formats.
        return .Undefined
    }
}

/*
Maps a Vulkan present mode to the public `Present_Mode`.

`.IMMEDIATE`, `.MAILBOX`, `.FIFO` and `.FIFO_RELAXED` map directly. Any other
Vulkan mode is reported as `.Fifo`, which Vulkan guarantees is supported and
keeps surfaces advertising a usable mode.

Inputs:

- `mode`: Vulkan present mode to translate.

Returns:

- The matching public present mode, or `.Fifo` for an unsupported or unknown
  mode.
*/
vk_conv_from_present_mode :: proc(mode: vk.PresentModeKHR) -> Present_Mode {
    #partial switch mode {
    case .IMMEDIATE:
        return .Immediate
    case .MAILBOX:
        return .Mailbox
    case .FIFO:
        return .Fifo
    case .FIFO_RELAXED:
        return .Fifo_Relaxed
    case:
        // Modes that aren't exposed yet.
        return .Fifo
    }
}

/*
Converts `vk.ImageUsageFlags` into the public `Texture_Usages` set.

`.TRANSFER_SRC` and `.TRANSFER_DST` become `.Copy_Src` and `.Copy_Dst`;
`.SAMPLED` becomes `.Texture_Binding`; both `.COLOR_ATTACHMENT` and
`.DEPTH_STENCIL_ATTACHMENT` become `.Render_Attachment`; `.STORAGE` becomes
`.Storage_Binding`; and `.TRANSIENT_ATTACHMENT` becomes `.Transient_Attachment`.
Flags without a public usage bit, such as `.INPUT_ATTACHMENT`, are ignored.

Inputs:

- `flags`: Vulkan image usage flags reported for a surface or image.

Returns:

- The public usage set described by `flags`.

Note:

- `.Storage_Atomic` is a per-format/device capability rather than a Vulkan
  image usage flag, so it is not reported by this conversion.
*/
vk_conv_from_image_usage_flags :: proc(flags: vk.ImageUsageFlags) -> (usages: Texture_Usages) {
    if .TRANSFER_SRC in flags {
        usages |= {.Copy_Src}
    }
    if .TRANSFER_DST in flags {
        usages |= {.Copy_Dst}
    }
    if .SAMPLED in flags {
        usages |= {.Texture_Binding}
    }
    if .COLOR_ATTACHMENT in flags {
        usages |= {.Render_Attachment}
    }
    if .DEPTH_STENCIL_ATTACHMENT in flags {
        usages |= {.Render_Attachment}
    }
    if .STORAGE in flags {
        usages |= {.Storage_Binding}
    }
    if .TRANSIENT_ATTACHMENT in flags {
        usages |= {.Transient_Attachment}
    }
    return
}

/*
Maps a Vulkan surface color space to the public `Surface_Color_Space`.

Recognized values cover standard, extended, Display P3 and HDR10 spaces:
.SRGB_NONLINEAR` -> `.Srgb`, `.EXTENDED_SRGB_LINEAR_EXT` ->
`.Extended_Srgb_Linear`, `.EXTENDED_SRGB_NONLINEAR_EXT` -> `.Extended_Srgb`,
`.DISPLAY_P3_NONLINEAR_EXT` -> `.Display_P3`, `.DISPLAY_P3_LINEAR_EXT` ->
`.Extended_Display_P3`, `.HDR10_ST2084_EXT` -> `.Bt2100_Pq`, and
`.HDR10_HLG_EXT` -> `.Bt2100_Hlg`.

Inputs:

- `cs`: Vulkan color space reported for a surface format.

Returns:

- The matching public color space and `true` when recognized.
- A zero `Surface_Color_Space` and `false` for any other Vulkan color space;
  callers must ignore the first result when the second is `false`.
*/
@(require_results)
vk_conv_from_color_space :: proc(cs: vk.ColorSpaceKHR) -> (Surface_Color_Space, bool) {
    #partial switch cs {
    case .SRGB_NONLINEAR:
        return .Srgb, true
    case .EXTENDED_SRGB_LINEAR_EXT:
        return .Extended_Srgb_Linear, true
    case .EXTENDED_SRGB_NONLINEAR_EXT:
        return .Extended_Srgb, true
    case .DISPLAY_P3_NONLINEAR_EXT:
        return .Display_P3, true
    case .DISPLAY_P3_LINEAR_EXT:
        return .Extended_Display_P3, true
    case .HDR10_ST2084_EXT:
        return .Bt2100_Pq, true
    case .HDR10_HLG_EXT:
        return .Bt2100_Hlg, true
    case:
        return {}, false
    }
}

/*
Maps a public `Surface_Color_Space` to the Vulkan swapchain color space.

Every `Surface_Color_Space` value has an inverse mapping, including
`.Extended_Display_P3` -> `.DISPLAY_P3_LINEAR_EXT`, so a color space reported
by `vk_conv_from_color_space` can be configured on the swapchain.

Inputs:

- `color_space`: Public surface color space to convert.

Returns:

- The matching `vk.ColorSpaceKHR` for `VkSwapchainCreateInfoKHR`.
*/
vk_conv_to_color_space :: proc(color_space: Surface_Color_Space) -> vk.ColorSpaceKHR {
    switch color_space {
    case .Srgb:
        return .SRGB_NONLINEAR
    case .Extended_Srgb_Linear:
        return .EXTENDED_SRGB_LINEAR_EXT
    case .Extended_Srgb:
        return .EXTENDED_SRGB_NONLINEAR_EXT
    case .Display_P3:
        return .DISPLAY_P3_NONLINEAR_EXT
    case .Extended_Display_P3:
        return .DISPLAY_P3_LINEAR_EXT
    case .Bt2100_Pq:
        return .HDR10_ST2084_EXT
    case .Bt2100_Hlg:
        return .HDR10_HLG_EXT
    }
    unreachable()
}

/*
Converts a semantic `Texture_Uses` set into `vk.ImageUsageFlags`.

This overload translates the image-creation use-set assembled by the tracker:
copies map to transfer usage, `.Resource` to `.SAMPLED`, `.Color_Target` to
`.COLOR_ATTACHMENT`, any depth/stencil read or write bit to
`.DEPTH_STENCIL_ATTACHMENT`, any storage bit to `.STORAGE`, and `.Transient` to
`.TRANSIENT_ATTACHMENT`. Tracker bookkeeping bits such as `.Uninitialized`,
`.Unknown`, `.Complex`, `.Present`, and the sampled read-only aspect bits do
not contribute Vulkan usage flags.

Inputs:

- `uses`: Semantic image uses computed at texture creation.

Returns:

- The corresponding Vulkan image usage mask; `{}` when only ignored bits are
  present.
*/
vk_conv_to_image_usage_flags_from_uses :: proc(uses: Texture_Uses) -> (flags: vk.ImageUsageFlags) {
    if .Copy_Src in uses {
        flags |= {.TRANSFER_SRC}
    }
    if .Copy_Dst in uses {
        flags |= {.TRANSFER_DST}
    }
    if .Resource in uses {
        flags |= {.SAMPLED}
    }
    if .Color_Target in uses {
        flags |= {.COLOR_ATTACHMENT}
    }
    if uses & {.Depth_Read, .Depth_Write, .Stencil_Read, .Stencil_Write} != {} {
        flags |= {.DEPTH_STENCIL_ATTACHMENT}
    }
    storage_uses := Texture_Uses {
        .Storage_Read_Only,
        .Storage_Write_Only,
        .Storage_Read_Write,
        .Storage_Atomic,
    }
    if uses & storage_uses != {} {
        flags |= {.STORAGE}
    }
    if .Transient in uses {
        flags |= {.TRANSIENT_ATTACHMENT}
    }
    return
}

/*
Converts a public `Texture_Usages` set into `vk.ImageUsageFlags`.

Transfer, sampling, storage, transient and attachment usages map directly.
`.Render_Attachment` additionally inspects `format`: depth/stencil formats set
`.DEPTH_STENCIL_ATTACHMENT`, while color formats set `.COLOR_ATTACHMENT`.
`.Storage_Binding` and `.Storage_Atomic` both require `.STORAGE`.

Inputs:

- `usage`: Public usage flags, as supplied to a texture or surface
  configuration.
- `format`: Texture format used to classify `.Render_Attachment`.
- `loc`: Caller location forwarded to the format check, which rejects
  `.Undefined`.

Returns:

- The Vulkan image usage mask for `usage`.
*/
vk_conv_to_image_usage_flags_from_usages :: proc(
    usage: Texture_Usages,
    format: Texture_Format,
    loc := #caller_location,
) -> (flags: vk.ImageUsageFlags) {
    if .Copy_Src in usage {
        flags |= {.TRANSFER_SRC}
    }
    if .Copy_Dst in usage {
        flags |= {.TRANSFER_DST}
    }
    if .Texture_Binding in usage {
        flags |= {.SAMPLED}
    }
    if .Storage_Binding in usage {
        flags |= {.STORAGE}
    }
    if .Storage_Atomic in usage {
        flags |= {.STORAGE}
    }
    if .Transient_Attachment in usage {
        flags |= {.TRANSIENT_ATTACHMENT}
    }
    if .Render_Attachment in usage {
        // The attachment bit depends on the format's depth/stencil aspects.
        if texture_format_is_depth_stencil_format(format, loc) {
            flags |= {.DEPTH_STENCIL_ATTACHMENT}
        } else {
            flags |= {.COLOR_ATTACHMENT}
        }
    }
    return
}

/*
Converts texture usages to `vk.ImageUsageFlags`.

Overload resolution selects `vk_conv_to_image_usage_flags_from_uses` for a
`Texture_Uses` argument and `vk_conv_to_image_usage_flags_from_usages` for a
`Texture_Usages` argument (with the texture format as the second argument).
*/
vk_conv_to_image_usage_flags :: proc {
    vk_conv_to_image_usage_flags_from_uses,
    vk_conv_to_image_usage_flags_from_usages,
}

/*
Maps a public `Composite_Alpha_Mode` to `vk.CompositeAlphaFlagsKHR`.

`.Premultiplied` and `.Unpremultiplied` select the Vulkan `.PRE_MULTIPLIED` and
`.POST_MULTIPLIED` bits respectively. `.Inherit` selects `.INHERIT`, while
`.Opaque` and `.Auto` both select `.OPAQUE`; callers normally resolve `.Auto`
against the surface capabilities before conversion, so the `.Auto` mapping is a
safe fallback.

Inputs:

- `mode`: Public composite alpha mode to translate.

Returns:

- The single-bit Vulkan composite alpha mask for `mode`.
*/
vk_conv_to_composite_alpha_flags :: proc "contextless" (
    mode: Composite_Alpha_Mode,
) -> vk.CompositeAlphaFlagsKHR {
    switch mode {
    case .Opaque:
        return {.OPAQUE}
    case .Premultiplied:
        return {.PRE_MULTIPLIED}
    case .Unpremultiplied:
        return {.POST_MULTIPLIED}
    case .Inherit:
        return {.INHERIT}
    case .Auto:
        return {.OPAQUE}
    }
    unreachable()
}

/*
Maps a concrete public `Present_Mode` to `vk.PresentModeKHR`.

`.Immediate`, `.Mailbox`, `.Fifo` and `.Fifo_Relaxed` map one-to-one. The
automatic selectors `.Auto_Vsync` and `.Auto_No_Vsync` have no Vulkan
equivalent and are rejected with a panic; callers resolve them from the
surface's supported modes first.

Inputs:

- `mode`: Public present mode to convert.
- `loc`: Caller location attached to the panic for an unsupported mode.

Returns:

- The Vulkan present mode for `mode`.
*/
vk_conv_to_present_mode :: #force_inline proc "contextless" (
    mode: Present_Mode,
    loc := #caller_location,
) -> vk.PresentModeKHR {
    #partial switch mode {
    case .Immediate:
        return .IMMEDIATE
    case .Mailbox:
        return .MAILBOX
    case .Fifo:
        return .FIFO
    case .Fifo_Relaxed:
        return .FIFO_RELAXED
    case:
        panic_contextless("VULKAN: Unsupported present mode", loc)
    }
    unreachable()
}

// -----------------------------------------------------------------------------
// Pipeline state
// -----------------------------------------------------------------------------

/*
Maps a public `Store_Op` to `vk.AttachmentStoreOp`.

`.Store` maps to `.STORE`, `.Discard` to `.DONT_CARE`. `.Undefined` is rejected
with an assertion because a render pass attachment must choose a policy.

Inputs:

- `op`: Store operation for one attachment aspect.
- `loc`: Caller location reported if `op` is `.Undefined`.

Returns:

- The Vulkan store operation.
*/
vk_conv_to_attachment_store_op :: #force_inline proc "contextless" (
    op: Store_Op,
    loc := #caller_location,
) -> vk.AttachmentStoreOp {
    assert_contextless(op != .Undefined, "VULKAN: Invalid store operation", loc)
    #partial switch op {
    case .Store:
        return .STORE
    case .Discard:
        return .DONT_CARE
    }
    unreachable()
}

/*
Maps a public `Load_Op` to `vk.AttachmentLoadOp`.

`.Load`, `.Clear` and `.Dont_Care` map directly. `.Undefined` is rejected with
an assertion because every render pass attachment must choose a load policy.

Inputs:

- `op`: Load operation for one attachment aspect.
- `loc`: Caller location reported if `op` is `.Undefined`.

Returns:

- The Vulkan load operation.
*/
vk_conv_to_attachment_load_op :: #force_inline proc "contextless" (
    op: Load_Op,
    loc := #caller_location,
) -> vk.AttachmentLoadOp {
    assert_contextless(op != .Undefined, "VULKAN: Invalid load operation", loc)
    #partial switch op {
    case .Load:
        return .LOAD
    case .Clear:
        return .CLEAR
    case .Dont_Care:
        return .DONT_CARE
    }
    unreachable()
}

/*
Maps a public `Vertex_Step_Mode` to `vk.VertexInputRate`.

`.Vertex` advances per vertex and maps to `.VERTEX`; `.Instance` advances per
instance and maps to `.INSTANCE`.

Inputs:

- `mode`: Vertex buffer step mode.

Returns:

- The Vulkan vertex input rate.
*/
vk_conv_to_vertex_step_mode :: proc "contextless" (mode: Vertex_Step_Mode) -> vk.VertexInputRate {
    switch mode {
    case .Vertex:
        return .VERTEX
    case .Instance:
        return .INSTANCE
    case:
        unreachable()
    }
}

/*
Maps a public `Vertex_Format` to the matching `vk.Format`.

Each scalar type keeps its channel count and numeric interpretation: unsigned,
signed, normalized or floating-point, with 8-, 16- or 32-bit components in 1-
to 4-component vectors. `.Unorm10_10_10_2` maps to
`.A2B10G10R10_UNORM_PACK32` and `.Unorm8x4BGRA` maps to `.B8G8R8A8_UNORM`. The
switch covers every enum member; 64-bit vertex formats are not part of the
public API.

Inputs:

- `vertex_format`: Public vertex attribute format.

Returns:

- The Vulkan format used in `VkVertexInputAttributeDescription`.
*/
vk_conv_to_vertex_format :: proc(vertex_format: Vertex_Format) -> vk.Format {
    switch vertex_format {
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
        return .R16_SFLOAT
    case .Float16x2:
        return .R16G16_SFLOAT
    case .Float16x4:
        return .R16G16B16A16_SFLOAT
    case .Float32:
        return .R32_SFLOAT
    case .Float32x2:
        return .R32G32_SFLOAT
    case .Float32x3:
        return .R32G32B32_SFLOAT
    case .Float32x4:
        return .R32G32B32A32_SFLOAT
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
        return .A2B10G10R10_UNORM_PACK32
    case .Unorm8x4BGRA:
        return .B8G8R8A8_UNORM
    }
    unreachable()
}

/*
Maps a public `Primitive_Topology` to `vk.PrimitiveTopology`.

Point, line and triangle lists and strips map to their direct Vulkan
counterparts; triangle strips use `.TRIANGLE_STRIP`.

Inputs:

- `topology`: Public primitive topology.

Returns:

- The Vulkan input assembly topology.
*/
vk_conv_to_primitive_topology :: proc "contextless" (
    topology: Primitive_Topology,
) -> vk.PrimitiveTopology {
    switch topology {
    case .Point_List:
        return .POINT_LIST
    case .Line_List:
        return .LINE_LIST
    case .Line_Strip:
        return .LINE_STRIP
    case .Triangle_List:
        return .TRIANGLE_LIST
    case .Triangle_Strip:
        return .TRIANGLE_STRIP
    case:
        unreachable()
    }
}

/*
Maps a public `Front_Face` winding order to `vk.FrontFace`.

`.CW` maps to `.CLOCKWISE` and `.CCW` to `.COUNTER_CLOCKWISE`.

Inputs:

- `front_face`: Public front-face winding order.

Returns:

- The Vulkan front-face mode.
*/
vk_conv_to_front_face :: proc "contextless" (front_face: Front_Face) -> vk.FrontFace {
    switch front_face {
    case .CW:
        return .CLOCKWISE
    case .CCW:
        return .COUNTER_CLOCKWISE
    }
    unreachable()
}

/*
Converts `Vulkan_Swapchain_Create_Flags` to `vk.SwapchainCreateFlagsKHR`.

Every public flag maps to its same-named Vulkan bit, including the extension
bits `.MULTISAMPLED_RENDER_TO_SINGLE_SAMPLED_EXT` and `.PRESENT_TIMING_EXT`.
Unset public flags leave the result clear.

Inputs:

- `flags`: Public Vulkan-specific swapchain creation flags.

Returns:

- The corresponding `VkSwapchainCreateFlagsKHR` bit mask.
*/
vk_conv_to_swapchain_create_flags :: proc(
    flags: Vulkan_Swapchain_Create_Flags,
) -> (out: vk.SwapchainCreateFlagsKHR) {
    if .Split_Instance_Bind_Regions in flags {
        out |= {.SPLIT_INSTANCE_BIND_REGIONS}
    }
    if .Protected in flags {
        out |= {.PROTECTED}
    }
    if .Mutable_Format in flags {
        out |= {.MUTABLE_FORMAT}
    }
    if .Deferred_Memory_Allocation in flags {
        out |= {.DEFERRED_MEMORY_ALLOCATION}
    }
    if .Present_Id_2 in flags {
        out |= {.PRESENT_ID_2}
    }
    if .Present_Wait_2 in flags {
        out |= {.PRESENT_WAIT_2}
    }
    if .Multisampled_Render_To_Single_Sampled in flags {
        out |= {.MULTISAMPLED_RENDER_TO_SINGLE_SAMPLED_EXT}
    }
    if .Present_Timing in flags {
        out |= {.PRESENT_TIMING_EXT}
    }
    return
}

/*
Maps a public `Cull_Mode` to `vk.CullModeFlags`.

`.Front` and `.Back` set the corresponding cull bit; `.None` returns
`vk.CullModeFlags_NONE` so no faces are culled.

Inputs:

- `mode`: Public face culling mode.

Returns:

- The Vulkan cull mode mask.
*/
vk_conv_to_cull_mode_flags :: proc "contextless" (mode: Cull_Mode) -> vk.CullModeFlags {
    switch mode {
    case .Front:
        return {.FRONT}
    case .Back:
        return {.BACK}
    case .None:
        return vk.CullModeFlags_NONE
    }
    unreachable()
}

/*
Maps a sample count to `vk.SampleCountFlags`.

Accepts the powers of two from `1` through `64` and returns the matching
single-bit flag set. Any other value is rejected with a panic because Vulkan
only defines those sample counts.

Inputs:

- `samples`: Requested samples per pixel.
- `loc`: Caller location attached to the panic for an invalid count.

Returns:

- The Vulkan sample count bit for `samples`.
*/
vk_conv_to_sample_count_flags :: proc "contextless" (
    samples: u32,
    loc := #caller_location,
) -> (flags: vk.SampleCountFlags) {
    switch samples {
    case 1:
        return {._1}
    case 2:
        return {._2}
    case 4:
        return {._4}
    case 8:
        return {._8}
    case 16:
        return {._16}
    case 32:
        return {._32}
    case 64:
        return {._64}
    case:
        panic_contextless("Invalid sample count", loc)
    }
}

/*
Maps a public `Stencil_Operation` to `vk.StencilOp`.

All eight operations map directly: keep, zero, replace, invert, increment and
decrement clamped, and increment and decrement wrapped.

Inputs:

- `op`: Public stencil operation.

Returns:

- The Vulkan stencil operation.
*/
vk_conv_to_stencil_op :: proc "contextless" (op: Stencil_Operation) -> vk.StencilOp {
    switch op {
    case .Keep:
        return .KEEP
    case .Zero:
        return .ZERO
    case .Replace:
        return .REPLACE
    case .Invert:
        return .INVERT
    case .Increment_Clamp:
        return .INCREMENT_AND_CLAMP
    case .Increment_Wrap:
        return .INCREMENT_AND_WRAP
    case .Decrement_Clamp:
        return .DECREMENT_AND_CLAMP
    case .Decrement_Wrap:
        return .DECREMENT_AND_WRAP
    }
    unreachable()
}

/*
Maps a public `Compare_Function` to `vk.CompareOp`.

`.Undefined` and `.Always` both map to `.ALWAYS`; every other comparison maps
to its direct Vulkan counterpart.

Inputs:

- `fun`: Public comparison function.

Returns:

- The Vulkan compare operation.
*/
vk_conv_to_compare_op :: proc "contextless" (fun: Compare_Function) -> vk.CompareOp {
    switch fun {
    case .Undefined, .Always:
        return .ALWAYS
    case .Never:
        return .NEVER
    case .Less:
        return .LESS
    case .Less_Equal:
        return .LESS_OR_EQUAL
    case .Equal:
        return .EQUAL
    case .Greater_Equal:
        return .GREATER_OR_EQUAL
    case .Greater:
        return .GREATER
    case .Not_Equal:
        return .NOT_EQUAL
    }
    unreachable()
}

/*
Maps a public `Blend_Factor` to `vk.BlendFactor`.

Source, destination, constant, one-minus and alpha-saturated factors map
directly. `.Src1`, `.One_Minus_Src1`, `.Src1_Alpha` and
`.One_Minus_Src1_Alpha` map to the Vulkan source-1 factors used by dual-source
blending. `.Undefined` is rejected with an assertion because a blend state must
choose a factor.

Inputs:

- `factor`: Public blend factor.
- `loc`: Caller location reported if `factor` is `.Undefined`.

Returns:

- The Vulkan blend factor.
*/
vk_conv_to_blend_factor :: proc "contextless" (
    factor: Blend_Factor,
    loc := #caller_location,
) -> vk.BlendFactor {
    assert_contextless(factor != .Undefined, "Invalid blend factor", loc)
    #partial switch factor {
    case .Zero:
        return .ZERO
    case .One:
        return .ONE
    case .Src:
        return .SRC_COLOR
    case .One_Minus_Src:
        return .ONE_MINUS_SRC_COLOR
    case .Src_Alpha:
        return .SRC_ALPHA
    case .One_Minus_Src_Alpha:
        return .ONE_MINUS_SRC_ALPHA
    case .Dst:
        return .DST_COLOR
    case .One_Minus_Dst:
        return .ONE_MINUS_DST_COLOR
    case .Dst_Alpha:
        return .DST_ALPHA
    case .One_Minus_Dst_Alpha:
        return .ONE_MINUS_DST_ALPHA
    case .Src_Alpha_Saturated:
        return .SRC_ALPHA_SATURATE
    case .Constant:
        return .CONSTANT_COLOR
    case .One_Minus_Constant:
        return .ONE_MINUS_CONSTANT_COLOR
    case .Src1:
        return .SRC1_COLOR
    case .One_Minus_Src1:
        return .ONE_MINUS_SRC1_COLOR
    case .Src1_Alpha:
        return .SRC1_ALPHA
    case .One_Minus_Src1_Alpha:
        return .ONE_MINUS_SRC1_ALPHA
    }
    unreachable()
}

/*
Maps a public `Blend_Operation` to `vk.BlendOp`.

`.Add`, `.Subtract`, `.Reverse_Subtract`, `.Min` and `.Max` map directly to
their Vulkan equivalents.

Inputs:

- `operation`: Public blend equation.

Returns:

- The Vulkan blend operation.
*/
vk_conv_to_blend_op :: proc "contextless" (operation: Blend_Operation) -> vk.BlendOp {
    switch operation {
    case .Add:
        return .ADD
    case .Subtract:
        return .SUBTRACT
    case .Reverse_Subtract:
        return .REVERSE_SUBTRACT
    case .Min:
        return .MIN
    case .Max:
        return .MAX
    }
    unreachable()
}

/*
Converts a public `Color_Writes` mask to `vk.ColorComponentFlags`.

Each channel bit in `writes` sets the matching `.R`, `.G`, `.B` or `.A` write
mask bit. An empty set returns an empty Vulkan mask, disabling all color
writes.

Inputs:

- `writes`: Public color channel write mask.

Returns:

- The Vulkan color component write mask.
*/
vk_conv_to_color_component_flags :: proc "contextless" (
    writes: Color_Writes,
) -> (flags: vk.ColorComponentFlags) {
    if .Red in writes {
        flags |= {.R}
    }
    if .Green in writes {
        flags |= {.G}
    }
    if .Blue in writes {
        flags |= {.B}
    }
    if .Alpha in writes {
        flags |= {.A}
    }
    return
}

// -----------------------------------------------------------------------------
// Buffer uses and barriers
// -----------------------------------------------------------------------------

/*
Converts a semantic `Buffer_Uses` set to `vk.BufferUsageFlags`.

`.Copy_Src` and `.Copy_Dst` map to `.TRANSFER_SRC` and `.TRANSFER_DST`;
`.Uniform` maps to `.UNIFORM_BUFFER`; `.Storage_Read_Only` and
`.Storage_Read_Write` map to `.STORAGE_BUFFER`; `.Index`, `.Vertex` and
`.Indirect` map to `.INDEX_BUFFER`, `.VERTEX_BUFFER` and `.INDIRECT_BUFFER`.
`.Query_Resolve` and `.Acceleration_Structure_Query` both add `.TRANSFER_DST`
because their results are written through the transfer engine.
`.Acceleration_Structure_Scratch` adds `.STORAGE_BUFFER` and
`.SHADER_DEVICE_ADDRESS`; BLAS/TLAS inputs add
`.ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_KHR` and
`.SHADER_DEVICE_ADDRESS`; and ray-tracing shader data adds
`.SHADER_BINDING_TABLE_KHR` and `.SHADER_DEVICE_ADDRESS`.

`.Map_Read` and `.Map_Write` do not have Vulkan usage bits, so a buffer with
only mapping uses returns `{}`; `vk_create_buffer` substitutes `.TRANSFER_DST`
and adds `.SHADER_DEVICE_ADDRESS` for ray-tracing `.Indirect` buffers itself.

Inputs:

- `usage`: Semantic uses requested for the buffer.

Returns:

- The Vulkan buffer usage mask for the GPU-visible parts of `usage`.
*/
vk_conv_to_buffer_usage_flags :: #force_inline proc "contextless" (
    usage: Buffer_Uses,
) -> (flags: vk.BufferUsageFlags) {
    if .Copy_Src in usage {
        flags |= {.TRANSFER_SRC}
    }
    if .Copy_Dst in usage {
        flags |= {.TRANSFER_DST}
    }
    if .Query_Resolve in usage {
        // Query results are copied into the buffer by the transfer engine.
        flags |= {.TRANSFER_DST}
    }
    if .Uniform in usage {
        flags |= {.UNIFORM_BUFFER}
    }
    if usage & {.Storage_Read_Only, .Storage_Read_Write} != {} {
        flags |= {.STORAGE_BUFFER}
    }
    if .Index in usage {
        flags |= {.INDEX_BUFFER}
    }
    if .Vertex in usage {
        flags |= {.VERTEX_BUFFER}
    }
    if .Indirect in usage {
        flags |= {.INDIRECT_BUFFER}
    }
    if .Acceleration_Structure_Scratch in usage {
        // Scratch is accessed through its device address.
        flags += {.STORAGE_BUFFER, .SHADER_DEVICE_ADDRESS}
    }
    accel_input_usage := Buffer_Uses {
        .Bottom_Level_Acceleration_Structure_Input,
        .Top_Level_Acceleration_Structure_Input,
    }
    if usage & accel_input_usage != {} {
        // Build inputs are read by the acceleration-structure builder.
        flags += {.ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_KHR, .SHADER_DEVICE_ADDRESS}
    }
    if .Acceleration_Structure_Query in usage {
        // Acceleration-structure query output is written through transfer.
        flags += {.TRANSFER_DST}
    }
    if .Ray_Tracing_Pipeline_Shader_Data in usage {
        // Shader binding tables live in device-address buffers.
        flags += {.SHADER_BINDING_TABLE_KHR, .SHADER_DEVICE_ADDRESS}
    }
    return
}

/*
Chooses the memory property flag a buffer allocation should prefer.

Any buffer with `.Map_Read` or `.Map_Write` in `usage` asks for
`.HOST_VISIBLE`; all other buffers ask for `.DEVICE_LOCAL`. The result is a
preference mask used when selecting a memory type, not a full list of the
memory properties the allocation ends up with.

Inputs:

- `usage`: Semantic uses of the buffer being created.

Returns:

- `{.HOST_VISIBLE}` for mappable buffers, otherwise `{.DEVICE_LOCAL}`.
*/
vk_infer_memory_flags :: #force_inline proc "contextless" (
    usage: Buffer_Uses,
) -> vk.MemoryPropertyFlags {
    if usage & {.Map_Read, .Map_Write} != {} {
        return {.HOST_VISIBLE}
    }
    return {.DEVICE_LOCAL}
}

/*
Builds the pipeline stage mask that covers shader accesses for a queue.

Graphics queues contribute vertex and fragment shader stages, plus task and
mesh shader stages when `mesh_shader` is true. Compute queues contribute the
compute shader stage, plus the ray-tracing shader stage when `ray_tracing` is
true. Other queue types, such as transfer-only queues, produce an empty stage
mask.

Inputs:

- `queue_flags`: Queue flags the barriers will be recorded on.
- `ray_tracing`: Whether ray-tracing pipelines are enabled.
- `mesh_shader`: Whether mesh shader pipelines are enabled.

Returns:

- The shader pipeline stages supported by the queue and enabled features.
*/
vk_shader_stages :: proc "contextless" (
    queue_flags: vk.QueueFlags,
    ray_tracing: bool = false,
    mesh_shader: bool = false,
) -> (stages: vk.PipelineStageFlags) {
    if .GRAPHICS in queue_flags {
        stages |= {.VERTEX_SHADER, .FRAGMENT_SHADER}
        if mesh_shader {
            stages |= {.TASK_SHADER_EXT, .MESH_SHADER_EXT}
        }
    }
    if .COMPUTE in queue_flags {
        stages |= {.COMPUTE_SHADER}
        if ray_tracing {
            stages |= {.RAY_TRACING_SHADER_KHR}
        }
    }
    return
}

/*
Translates semantic buffer uses into barrier stage and access masks.

Each use adds a stage/access pair:

- `.Map_Read` and `.Map_Write` add `.HOST` with `.HOST_READ` or `.HOST_WRITE`.
- `.Copy_Src` and `.Copy_Dst` add `.TRANSFER` with `.TRANSFER_READ` or
  `.TRANSFER_WRITE`.
- `.Uniform`, `.Storage_Read_Only` and `.Storage_Read_Write` add shader stages
  with `.UNIFORM_READ`, `.SHADER_READ`, or `.SHADER_READ` plus `.SHADER_WRITE`.
- `.Index` and `.Vertex` add `.VERTEX_INPUT` with `.INDEX_READ` or
  `.VERTEX_ATTRIBUTE_READ`.
- `.Indirect` adds `.DRAW_INDIRECT` and `.INDIRECT_COMMAND_READ`.
- `.Query_Resolve` adds `.TRANSFER` and `.TRANSFER_WRITE`.
- Acceleration-structure inputs and scratch add
  `.ACCELERATION_STRUCTURE_BUILD_KHR` with `.ACCELERATION_STRUCTURE_READ_KHR`,
  `.ACCELERATION_STRUCTURE_WRITE_KHR` and `.SHADER_READ`;
  `.Acceleration_Structure_Query` adds `.TRANSFER` and `.TRANSFER_WRITE`;
  `.Ray_Tracing_Pipeline_Shader_Data` adds `.RAY_TRACING_SHADER_KHR` and
  `.SHADER_READ`.

Bits that only describe state, such as `.Uninitialized`, contribute nothing.

Inputs:

- `uses`: Semantic buffer uses to convert.
- `queue_flags`: Queue flags used to pick shader stages for shader accesses.
- `ray_tracing`: Include ray-tracing shader stages.
- `mesh_shader`: Include task/mesh shader stages.

Returns:

- `stages`: Pipeline stage mask for `uses`; may be `{}` when no bit mapped.
- `access`: Access mask for `uses`.
*/
vk_conv_buffer_uses_to_barrier :: proc "contextless" (
    uses: Buffer_Uses,
    queue_flags: vk.QueueFlags,
    ray_tracing: bool = false,
    mesh_shader: bool = false,
) -> (
    stages: vk.PipelineStageFlags,
    access: vk.AccessFlags,
) {
    shader_stages := vk_shader_stages(queue_flags, ray_tracing, mesh_shader)

    if .Map_Read in uses {
        stages += {.HOST}
        access += {.HOST_READ}
    }
    if .Map_Write in uses {
        stages += {.HOST}
        access += {.HOST_WRITE}
    }
    if .Copy_Src in uses {
        stages += {.TRANSFER}
        access += {.TRANSFER_READ}
    }
    if .Copy_Dst in uses {
        stages += {.TRANSFER}
        access += {.TRANSFER_WRITE}
    }
    if .Uniform in uses {
        stages += shader_stages
        access += {.UNIFORM_READ}
    }
    if .Storage_Read_Only in uses {
        stages += shader_stages
        access += {.SHADER_READ}
    }
    if .Storage_Read_Write in uses {
        stages += shader_stages
        access += {.SHADER_READ, .SHADER_WRITE}
    }
    if .Index in uses {
        stages += {.VERTEX_INPUT}
        access += {.INDEX_READ}
    }
    if .Vertex in uses {
        stages += {.VERTEX_INPUT}
        access += {.VERTEX_ATTRIBUTE_READ}
    }
    if .Indirect in uses {
        stages += {.DRAW_INDIRECT}
        access += {.INDIRECT_COMMAND_READ}
    }
    if .Query_Resolve in uses {
        // `vkCmdCopyQueryPoolResults` is a transfer-class write.
        stages += {.TRANSFER}
        access += {.TRANSFER_WRITE}
    }

    // Build inputs and scratch share one stage; the combined access mask
    // covers both read-only inputs and read/write scratch.
    acceleration_structure_inputs := Buffer_Uses {
        .Bottom_Level_Acceleration_Structure_Input,
        .Top_Level_Acceleration_Structure_Input,
        .Acceleration_Structure_Scratch,
    }
    if uses & acceleration_structure_inputs != {} {
        stages += {.ACCELERATION_STRUCTURE_BUILD_KHR}
        access += {
            .ACCELERATION_STRUCTURE_READ_KHR,
            .ACCELERATION_STRUCTURE_WRITE_KHR,
            .SHADER_READ,
        }
    }

    if .Acceleration_Structure_Query in uses {
        // Acceleration-structure query results are written through transfer.
        stages += {.TRANSFER}
        access += {.TRANSFER_WRITE}
    }
    if .Ray_Tracing_Pipeline_Shader_Data in uses {
        stages += {.RAY_TRACING_SHADER_KHR}
        access += {.SHADER_READ}
    }

    return
}

/*
Picks the Vulkan image layout that matches a semantic `Texture_Uses` set.

Color targets always use `.COLOR_ATTACHMENT_OPTIMAL`. Depth/stencil uses pick
one of the four depth/stencil attachment layouts from which aspects are
written: both writes use `.DEPTH_STENCIL_ATTACHMENT_OPTIMAL`, a stencil-only
write uses `.DEPTH_READ_ONLY_STENCIL_ATTACHMENT_OPTIMAL`, a depth-only write
uses `.DEPTH_ATTACHMENT_STENCIL_READ_ONLY_OPTIMAL`, and reads with no write use
`.DEPTH_STENCIL_READ_ONLY_OPTIMAL`. Any storage use selects `.GENERAL`. Then
sampling uses `.SHADER_READ_ONLY_OPTIMAL`, copy destinations and sources use the
transfer layouts, presentation uses `.PRESENT_SRC_KHR`, and everything else
(including `.Uninitialized`) uses `.UNDEFINED`.

Inputs:

- `usage`: Semantic uses of a texture subresource.

Returns:

- The Vulkan image layout for the state, with `.UNDEFINED` reserved for a
  transition source.
*/
vk_conv_texture_uses_to_image_layout :: proc(usage: Texture_Uses) -> vk.ImageLayout {
    if .Color_Target in usage {
        return .COLOR_ATTACHMENT_OPTIMAL
    }

    depth_uses := Texture_Uses {
        .Depth_Read,
        .Depth_Write,
        .Stencil_Read,
        .Stencil_Write,
    }

    // A depth-stencil set's layout follows which aspect is written: one written
    // and one read shares the layout with a read-only aspect.
    if usage & depth_uses != {} {
        depth_write := .Depth_Write in usage
        stencil_write := .Stencil_Write in usage
        switch {
        case depth_write && stencil_write:
            return .DEPTH_STENCIL_ATTACHMENT_OPTIMAL
        case stencil_write:
            return .DEPTH_READ_ONLY_STENCIL_ATTACHMENT_OPTIMAL
        case depth_write:
            return .DEPTH_ATTACHMENT_STENCIL_READ_ONLY_OPTIMAL
        case:
            return .DEPTH_STENCIL_READ_ONLY_OPTIMAL
        }
    }

    storage_uses := Texture_Uses {
        .Storage_Read_Only,
        .Storage_Write_Only,
        .Storage_Read_Write,
        .Storage_Atomic,
    }
    if usage & storage_uses != {} {
        return .GENERAL
    }

    if .Resource in usage {
        return .SHADER_READ_ONLY_OPTIMAL
    }
    if .Copy_Dst in usage {
        return .TRANSFER_DST_OPTIMAL
    }
    if .Copy_Src in usage {
        return .TRANSFER_SRC_OPTIMAL
    }
    if .Present in usage {
        return .PRESENT_SRC_KHR
    }

    // Uninitialized: only valid as a transition source.
    return .UNDEFINED
}

// -----------------------------------------------------------------------------
// Image, descriptor and sampler helpers
// -----------------------------------------------------------------------------

/*
Maps a bind group layout entry to its Vulkan descriptor type.

Buffer bindings map to buffer descriptor types: `.Storage` and
`.Read_Only_Storage` use `.STORAGE_BUFFER` (or `.STORAGE_BUFFER_DYNAMIC` when
`has_dynamic_offset` is set), and `.Uniform` uses `.UNIFORM_BUFFER` (or
`.UNIFORM_BUFFER_DYNAMIC`). Sampler, texture, storage texture and
acceleration-structure layouts map to `.SAMPLER`, `.SAMPLED_IMAGE`,
`.STORAGE_IMAGE` and `.ACCELERATION_STRUCTURE_KHR`. External textures have no
direct Vulkan descriptor type, and `.Undefined` buffer bindings are not valid,
so both branches are unreachable.

Inputs:

- `entry`: Bind group layout entry whose union variant is inspected.

Returns:

- The Vulkan descriptor type for `entry`.
*/
vk_conv_to_descriptor_type :: proc(entry: Bind_Group_Layout_Entry) -> vk.DescriptorType {
    switch b in entry.type {
    case Buffer_Binding_Layout:
        #partial switch b.type {
        case .Storage, .Read_Only_Storage:
            return .STORAGE_BUFFER_DYNAMIC if b.has_dynamic_offset else .STORAGE_BUFFER
        case .Uniform:
            return .UNIFORM_BUFFER_DYNAMIC if b.has_dynamic_offset else .UNIFORM_BUFFER
        case .Undefined:
            unreachable()
        }
    case Sampler_Binding_Layout:
        return .SAMPLER
    case Texture_Binding_Layout:
        return .SAMPLED_IMAGE
    case Storage_Texture_Binding_Layout:
        return .STORAGE_IMAGE
    case Acceleration_Structure_Binding_Layout:
        return .ACCELERATION_STRUCTURE_KHR
    case External_Texture_Binding_Layout:
        // no direct VkDescriptorType equivalent
        unreachable()
    }

    unreachable()
}

/*
Converts a public `Shader_Stages` mask to `vk.ShaderStageFlags`.

Maps all nine public stages: `.Vertex` -> `.VERTEX`, `.Fragment` ->
`.FRAGMENT`, `.Compute` -> `.COMPUTE`, `.Task` -> `.TASK_EXT`, `.Mesh` ->
`.MESH_EXT`, `.Ray_Generation` -> `.RAYGEN_KHR`, `.Ray_Miss` -> `.MISS_KHR`,
`.Ray_Any_Hit` -> `.ANY_HIT_KHR`, and `.Ray_Closest_Hit` ->
`.CLOSEST_HIT_KHR`. Unset bits add nothing.

Inputs:

- `stage`: Binding visibility mask from a bind group layout entry.

Returns:

- The Vulkan shader stage mask for descriptor set layout bindings.
*/
vk_conv_to_shader_stage_flags :: proc(stage: Shader_Stages) -> (flags: vk.ShaderStageFlags) {
    if .Vertex in stage {
        flags += {.VERTEX}
    }
    if .Fragment in stage {
        flags += {.FRAGMENT}
    }
    if .Compute in stage {
        flags += {.COMPUTE}
    }
    if .Task in stage {
        flags += {.TASK_EXT}
    }
    if .Mesh in stage {
        flags += {.MESH_EXT}
    }
    if .Ray_Generation in stage {
        flags += {.RAYGEN_KHR}
    }
    if .Ray_Miss in stage {
        flags += {.MISS_KHR}
    }
    if .Ray_Any_Hit in stage {
        flags += {.ANY_HIT_KHR}
    }
    if .Ray_Closest_Hit in stage {
        flags += {.CLOSEST_HIT_KHR}
    }
    return
}

/*
Maps a public `Index_Format` to `vk.IndexType`.

`.Uint16` maps to `.UINT16` and `.Uint32` to `.UINT32`. `.Undefined` panics
because an index buffer binding must declare a width.

Inputs:

- `index_format`: Public index buffer format.
- `loc`: Caller location attached to the panic for `.Undefined`.

Returns:

- The Vulkan index type.
*/
vk_conv_to_index_type :: #force_inline proc "contextless" (
    index_format: Index_Format,
    loc := #caller_location,
) -> vk.IndexType {
    switch index_format {
    case .Uint16:
        return .UINT16
    case .Uint32:
        return .UINT32
    case .Undefined:
        panic_contextless("Invalid index format", loc)
    }
    unreachable()
}

/*
Maps a public `Texture_Dimension` to `vk.ImageType`.

`.D1`, `.D2` and `.D3` map directly. `.Undefined` is rejected with an assertion
because callers resolve a default dimension before creating an image.

Inputs:

- `dim`: Public texture dimension.
- `loc`: Caller location reported if `dim` is `.Undefined`.

Returns:

- The Vulkan image type.
*/
vk_conv_to_image_type :: #force_inline proc "contextless" (
    dim: Texture_Dimension,
    loc := #caller_location,
) -> vk.ImageType {
    assert_contextless(dim != .Undefined, "Invalid texture dimension", loc)
    #partial switch dim {
    case .D1:
        return .D1
    case .D2:
        return .D2
    case .D3:
        return .D3
    }
    unreachable()
}

/*
Builds a `vk.Extent3D` from a public `Extent_3D` and texture dimension.

`width` and `height` come from `extent`. For `.D1` and `.D2` geometry the
Vulkan depth is set to `1`; for `.D3` it is `extent.depth_or_array_layers`.
`.Undefined` is rejected with an assertion.

Inputs:

- `extent`: Public texture extent.
- `dim`: Texture dimension deciding whether the third component is depth.
- `loc`: Caller location reported if `dim` is `.Undefined`.

Returns:

- The Vulkan 3D extent for image creation.
*/
vk_conv_to_extent_3d :: #force_inline proc "contextless" (
    extent: Extent_3D,
    dim: Texture_Dimension,
    loc := #caller_location,
) -> vk.Extent3D {
    assert_contextless(dim != .Undefined, "Invalid texture dimension", loc)
    vk_extent := vk.Extent3D {
        width  = extent.width,
        height = extent.height,
    }
    #partial switch dim {
    case .D1, .D2:
        vk_extent.depth = 1
    case .D3:
        vk_extent.depth = extent.depth_or_array_layers
    }
    return vk_extent
}

/*
Maps a resolved `Texture_View_Dimension` to `vk.ImageViewType`.

`.D1`, `.D2`, `.D2_Array`, `.Cube`, `.Cube_Array` and `.D3` map directly. The
caller resolves `.Undefined` from the texture's dimension before calling this
helper, so it falls into the unreachable branch.

Inputs:

- `dim`: Resolved public texture view dimension.

Returns:

- The Vulkan image view type.
*/
vk_conv_to_image_view_type :: proc(dim: Texture_View_Dimension) -> vk.ImageViewType {
    #partial switch dim {
    case .D1:
        return .D1
    case .D2:
        return .D2
    case .D2_Array:
        return .D2_ARRAY
    case .Cube:
        return .CUBE
    case .Cube_Array:
        return .CUBE_ARRAY
    case .D3:
        return .D3
    }
    unreachable()
}

/*
Builds the Vulkan image aspect mask for a texture aspect and format.

For `.All`, the result contains `.DEPTH` and/or `.STENCIL` when `format` has
those aspects, both planes for multi-planar formats, and `.COLOR` otherwise.
`.Depth_Only`, `.Stencil_Only`,
`.Plane0`, `.Plane1` and `.Plane2` return their single matching Vulkan aspect
bit without checking whether `format` actually supports that aspect; callers
validate the requested aspect before creating views or copy regions.

Inputs:

- `aspect`: Public aspect selector.
- `format`: Texture format used to classify `.All`.

Returns:

- The Vulkan image aspect mask.
*/
vk_conv_to_image_aspect_flags :: proc(
    aspect: Texture_Aspect,
    format: Texture_Format,
) -> vk.ImageAspectFlags {
    depth := texture_format_has_depth_aspect(format)
    stencil := texture_format_has_stencil_aspect(format)

    switch aspect {
    case .All:
        switch {
        case depth && stencil:
            return {.DEPTH, .STENCIL}
        case depth:
            return {.DEPTH}
        case stencil:
            return {.STENCIL}
        case texture_format_is_multi_planar(format):
            return {.PLANE_0, .PLANE_1}
        case:
            return {.COLOR}
        }
    case .Depth_Only:
        return {.DEPTH}
    case .Stencil_Only:
        return {.STENCIL}
    case .Plane0:
        return {.PLANE_0}
    case .Plane1:
        return {.PLANE_1}
    case .Plane2:
        return {.PLANE_2}
    }
    unreachable()
}

/*
Maps a public `Filter_Mode` to `vk.Filter`.

`.Nearest` and `.Linear` map one-to-one for texture magnification and
minification.

Inputs:

- `mode`: Public filter mode.

Returns:

- The Vulkan filter mode.
*/
vk_conv_to_filter :: proc "contextless" (mode: Filter_Mode) -> vk.Filter {
    switch mode {
    case .Nearest:
        return .NEAREST
    case .Linear:
        return .LINEAR
    }
    unreachable()
}

/*
Maps a public `Mipmap_Filter_Mode` to `vk.SamplerMipmapMode`.

`.Nearest` and `.Linear` map one-to-one for mip level selection.

Inputs:

- `mode`: Public mipmap filter mode.

Returns:

- The Vulkan sampler mipmap mode.
*/
vk_conv_to_sampler_filter_mode :: proc "contextless" (
    mode: Mipmap_Filter_Mode,
) -> vk.SamplerMipmapMode {
    switch mode {
    case .Nearest:
        return .NEAREST
    case .Linear:
        return .LINEAR
    }
    unreachable()
}

/*
Maps a public `Address_Mode` to `vk.SamplerAddressMode`.

`.Clamp_To_Edge`, `.Repeat`, `.Mirror_Repeat` and `.Clamp_To_Border` map to
their direct Vulkan counterparts.

Inputs:

- `mode`: Public sampler address mode.

Returns:

- The Vulkan sampler address mode.
*/
vk_conv_to_sampler_address_mode :: proc "contextless" (
    mode: Address_Mode,
) -> vk.SamplerAddressMode {
    switch mode {
    case .Clamp_To_Edge:
        return .CLAMP_TO_EDGE
    case .Repeat:
        return .REPEAT
    case .Mirror_Repeat:
        return .MIRRORED_REPEAT
    case .Clamp_To_Border:
        return .CLAMP_TO_BORDER
    }
    unreachable()
}

/*
Maps a public `Sampler_Border_Color` to `vk.BorderColor`.

`.Undefined`, `.Transparent_Black` and `.Zero` all become
`.FLOAT_TRANSPARENT_BLACK`; Vulkan has no distinct zero border color, and the
transparent-black constant is all zeroes. The opaque variants map directly.

Inputs:

- `border`: Public border color choice.

Returns:

- The Vulkan border color enum.
*/
vk_conv_to_border_color :: proc(border: Sampler_Border_Color) -> vk.BorderColor {
    switch border {
    case .Undefined, .Transparent_Black, .Zero:
        // No separate Vulkan value exists for undefined or zero borders.
        return .FLOAT_TRANSPARENT_BLACK
    case .Opaque_Black:
        return .FLOAT_OPAQUE_BLACK
    case .Opaque_White:
        return .FLOAT_OPAQUE_WHITE
    }
    // Unreachable for valid enum values; keep a safe fallback.
    return .FLOAT_TRANSPARENT_BLACK
}

// -----------------------------------------------------------------------------
// Buffer memory selection
// -----------------------------------------------------------------------------

/*
Chooses the allocator memory location for a buffer's semantic uses.

`.Map_Read` selects `.Gpu_To_Cpu`; a buffer that only needs CPU write access
selects `.Cpu_To_Gpu`; all other buffers select `.Gpu_Only`. When both mapping
bits are present, `.Map_Read` wins because the allocation should be CPU-cached
for reads.

Inputs:

- `usage`: Semantic uses of the buffer.

Returns:

- The allocator memory location best suited to `usage`.
*/
vk_buffer_usage_to_location :: proc "contextless" (usage: Buffer_Uses) -> gpua.Memory_Location {
    is_cpu_read := .Map_Read in usage
    is_cpu_write := .Map_Write in usage
    // Any CPU-readable buffer (including Map_Read|Map_Write) prefers cached
    // host memory to avoid uncached reads over PCIe.
    if is_cpu_read {
        return .Gpu_To_Cpu
    }
    if is_cpu_write {
        return .Cpu_To_Gpu
    }
    return .Gpu_Only
}

/*
Collects the memory types that host-only staging buffers should use.

A memory type is selected when every property flag it has is contained in
`known_memory_flags`, it has both `.HOST_VISIBLE` and `.HOST_COHERENT`, and it
does not have `.DEVICE_LOCAL`. This excludes unified-memory types that would
route staging copies through the device-local heap and excludes flags the
allocator does not reason about, such as `.PROTECTED`.

Inputs:

- `memory_properties`: Physical device memory properties; a nil pointer returns
  `0`.
- `known_memory_flags`: Set of memory property bits the allocator supports.

Returns:

- A bit mask with one bit per matching memory type index (`1 << i`).
*/
@(require_results)
vk_compute_host_only_memory_types :: proc(
    memory_properties: ^vk.PhysicalDeviceMemoryProperties,
    known_memory_flags: vk.MemoryPropertyFlags,
) -> u32 {
    out: u32
    if memory_properties == nil {
        return out
    }
    for i in 0 ..< int(memory_properties.memoryTypeCount) {
        flags := memory_properties.memoryTypes[i].propertyFlags
        // Require a host-coherent, non-device-local type with only known flags.
        if (flags &~ known_memory_flags) == {} &&
           .HOST_VISIBLE in flags &&
           .HOST_COHERENT in flags &&
           .DEVICE_LOCAL not_in flags {
            out |= u32(1) << u32(i)
        }
    }
    return out
}

/*
Memory-type masks chosen for a buffer allocation.

`location` selects the allocator heap policy, `primary_bits` is the mask tried
first, `fallback_bits` is the wider mask to retry if the primary allocation
runs out of memory, and `has_fallback` says whether `fallback_bits` differs from
`primary_bits`. A non-staging selection has `fallback_bits = 0` and
`has_fallback = false`; a staging selection that finds no host-only memory also
has no fallback.
*/
VK_Buffer_Memory_Selection :: struct {
    // Allocator memory location that matches the buffer's CPU access pattern.
    location:      gpua.Memory_Location,
    // Memory-type bits to try first (`1 << memoryTypeIndex`).
    primary_bits:  u32,
    // Wider memory-type mask to retry on out-of-memory; zero for non-staging.
    fallback_bits: u32,
    // Whether `fallback_bits` is populated and differs from `primary_bits`.
    has_fallback:  bool,
}

/*
Chooses the allocator location and memory-type masks for a buffer.

Valid memory types are the intersection of `raw_memory_type_bits` and
`valid_memory_types`. A staging buffer is a write-mappable buffer with no
`.Map_Read` and no GPU use other than `.Copy_Src`; if any valid memory type is
also in `host_only_memory_types`, the selection prefers only those host-only
types and records all valid types as a fallback. Other buffers, including
mappable primaries that also have shader or vertex uses, keep the full valid
mask as their primary selection without a fallback entry.

Inputs:

- `usage`: Semantic uses of the buffer.
- `raw_memory_type_bits`: `memoryTypeBits` from the buffer's Vulkan memory
  requirements.
- `valid_memory_types`: Mask of memory types whose property flags the allocator
  supports, supplied by the device on creation.
- `host_only_memory_types`: Mask of host-visible, host-coherent, non-device-
  local memory types from `vk_compute_host_only_memory_types`.

Returns:

- The chosen allocation location and memory-type masks.

Note:

- `primary_bits` can be zero when no requirement memory type is valid; callers
  must fail the allocation in that case.
*/
@(require_results)
vk_buffer_memory_selection :: proc(
    usage: Buffer_Uses,
    raw_memory_type_bits: u32,
    valid_memory_types: u32,
    host_only_memory_types: u32,
) -> VK_Buffer_Memory_Selection {
    location := vk_buffer_usage_to_location(usage)
    valid_bits := raw_memory_type_bits & valid_memory_types

    is_cpu_read := .Map_Read in usage
    is_cpu_write := .Map_Write in usage
    // A write-only staging buffer feeds copies, so host-only memory avoids a
    // device-local round trip; other buffers keep the full valid mask.
    is_staging :=
        is_cpu_write && !is_cpu_read && (usage &~ Buffer_Uses{.Map_Write, .Copy_Src}) == {}
    if is_staging {
        host_only_bits := valid_bits & host_only_memory_types
        if host_only_bits != 0 {
            // Prefer host-only types and keep all valid types as the OOM fallback.
            return {
                location      = location,
                primary_bits  = host_only_bits,
                fallback_bits = valid_bits,
                has_fallback  = host_only_bits != valid_bits,
            }
        }
    }

    return {
        location     = location,
        primary_bits = valid_bits,
    }
}

// -----------------------------------------------------------------------------
// Component swizzle
// -----------------------------------------------------------------------------

/*
Maps a public `Texture_Component_Swizzle` to `vk.ComponentMapping`.

Each of the four output channels converts independently: `.Undefined` becomes
`.IDENTITY`, while `.Zero`, `.One`, `.R`, `.G`, `.B` and `.A` map to the
matching Vulkan component swizzle. The result is assigned to
`VkImageViewCreateInfo::components`.

For depth/stencil formats, `VK_COMPONENT_SWIZZLE_ONE` only has defined results
when `VK_KHR_maintenance5`'s `depthStencilSwizzleOneSupport` property is true.
Without it, `.One` is mapped to `.A`, which samples as 1.0 for depth/stencil
views.

Inputs:

- `swizzle`: Per-channel public texture view swizzle.
- `is_depth_stencil`: Whether the view format has a depth or stencil aspect.
- `supports_swizzle_one`: Whether the device supports swizzle one on
  depth/stencil views.

Returns:

- The Vulkan component mapping for the view.
*/
vk_conv_component_swizzle :: proc(
    swizzle: Texture_Component_Swizzle,
    is_depth_stencil := false,
    supports_swizzle_one := true,
) -> vk.ComponentMapping {
    map_component :: proc(
        component: Component_Swizzle,
        is_depth_stencil: bool,
        supports_swizzle_one: bool,
    ) -> vk.ComponentSwizzle {
        switch component {
        case .Undefined:
            return .IDENTITY
        case .Zero:
            return .ZERO
        case .One:
            // Depth/stencil views fall back to `.A` (samples as 1.0) when
            // maintenance5 swizzle-one support is unavailable.
            return is_depth_stencil && !supports_swizzle_one ? .A : .ONE
        case .R:
            return .R
        case .G:
            return .G
        case .B:
            return .B
        case .A:
            return .A
        }
        return .IDENTITY
    }
    return {
        r = map_component(swizzle.r, is_depth_stencil, supports_swizzle_one),
        g = map_component(swizzle.g, is_depth_stencil, supports_swizzle_one),
        b = map_component(swizzle.b, is_depth_stencil, supports_swizzle_one),
        a = map_component(swizzle.a, is_depth_stencil, supports_swizzle_one),
    }
}

// -----------------------------------------------------------------------------
// Acceleration structures
// -----------------------------------------------------------------------------

/*
Converts the public build flags into Vulkan acceleration-structure build flags.

`Use_Transform` is not a build flag (the BLAS geometry path applies the
transform matrix itself), while `Allow_Ray_Hit_Vertex_Return` maps to
`ALLOW_DATA_ACCESS` so ray-hit shaders can read triangle vertices.

Inputs:

- `flags`: Public acceleration-structure build flags.

Returns:

- The Vulkan build flags for a BLAS or TLAS build.
*/
vk_conv_acceleration_structure_flags :: proc(
    flags: Acceleration_Structure_Flags,
) -> vk.BuildAccelerationStructureFlagsKHR {
    out: vk.BuildAccelerationStructureFlagsKHR

    // Incremental updates and compaction are only valid when requested.
    if .Allow_Update in flags {
        out += {.ALLOW_UPDATE}
    }
    if .Allow_Compaction in flags {
        out += {.ALLOW_COMPACTION}
    }

    // Build strategy hints.
    if .Prefer_Fast_Trace in flags {
        out += {.PREFER_FAST_TRACE}
    }
    if .Prefer_Fast_Build in flags {
        out += {.PREFER_FAST_BUILD}
    }
    if .Low_Memory in flags {
        out += {.LOW_MEMORY}
    }

    // Vertex-return requests need the data-access build flag on Vulkan.
    if .Allow_Ray_Hit_Vertex_Return in flags {
        out += {.ALLOW_DATA_ACCESS}
    }
    return out
}

/*
Converts the public per-geometry flags into Vulkan geometry flags.

Inputs:

- `flags`: Public geometry flags for one BLAS geometry.

Returns:

- The Vulkan geometry flags for the geometry description.
*/
vk_conv_acceleration_geometry_flags :: proc(
    flags: Acceleration_Structure_Geometry_Flags,
) -> vk.GeometryFlagsKHR {
    out: vk.GeometryFlagsKHR

    // Opaque geometry skips any-hit shaders.
    if .Opaque in flags {
        out += {.OPAQUE}
    }

    // Opt out of duplicate any-hit invocations for the same primitive.
    if .No_Duplicate_Any_Hit_Invocation in flags {
        out += {.NO_DUPLICATE_ANY_HIT_INVOCATION}
    }
    return out
}

/*
Converts the public per-instance flags into Vulkan geometry instance flags.

`Front_Face_CCW` flips the Vulkan default winding to counter-clockwise, and
the force flags override the BLAS geometry's opacity.

Inputs:

- `flags`: Public instance flags for one TLAS instance.

Returns:

- The Vulkan geometry instance flags for the instance description.
*/
vk_conv_acceleration_instance_flags :: proc(
    flags: Acceleration_Structure_Instance_Flags,
) -> vk.GeometryInstanceFlagsKHR {
    out: vk.GeometryInstanceFlagsKHR

    // Vulkan's default is clockwise, so CCW requests flip the facing.
    if .Front_Face_CCW in flags {
        out += {.TRIANGLE_FLIP_FACING}
    }

    // Override opacity regardless of the referenced BLAS geometry flags.
    if .Force_Opaque in flags {
        out += {.FORCE_OPAQUE}
    }
    if .Force_No_Opaque in flags {
        out += {.FORCE_NO_OPAQUE}
    }
    return out
}
