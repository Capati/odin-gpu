/*
Opt-in GPU upload helper for `utils/libktx` textures.

This lives in its own `ktx_app` package (like `../framework/imgui`) so examples
that do not use KTX files do not compile or link the KTX reader. Examples opt in
by importing it directly:

	import ktx_app "../framework/ktx"

	ktx_app.ktx_texture_init_from_file(&texture, ctx.device, ctx.queue, path)
	sampler := ktx_app.ktx_texture_create_sampler(ctx.device, texture, {label = "material"})
	ktx_app.ktx_texture_uninit(&texture)
*/
package ktx_app

// Local packages
import "../../../gpu"
import ktx "../../../utils/libktx"
import fw_utils "../utils"

/*
Options for creating a GPU texture from a `utils/libktx` texture.

`usage` defaults to `{.Texture_Binding, .Copy_Dst}` and `Copy_Dst` is always
added because the upload writes through `gpu.queue_write_texture`. Leave
`view_dimension` as `.Undefined` to derive it from the KTX shape.

When `generate_mipmaps` is true, the source must be a 2D single-layer texture
with only its base level (the metalplate_nomips asset case): the GPU texture is
allocated with `gpu.max_mip_levels(width, height)` levels, level 0 is uploaded,
and the `framework/utils` mipmap generator builds the remaining levels with
render passes.

`view_dimension` overrides the view dimension derived from the KTX shape; the
chosen dimension is also passed as the GPU descriptor's
`texture_binding_view_dimension` so GL/WebGL2 storage targets match the view
(e.g. `.D2_Array` for square six-layer arrays, `.Cube` for cube maps).

When `promote_1d_to_2d` is true, a KTX1 1D texture (`pixelHeight == 0`, e.g. a
1xN gradient ramp) is uploaded as a `height = 1` D2 texture with a `.D2` view.
This is needed for cross-backend portability because WebGL2/GLES have no 1D
texture targets.
*/
Ktx_Texture_Options :: struct {
    label:            string,
    usage:            gpu.Texture_Usages,
    view_dimension:   gpu.Texture_View_Dimension,
    generate_mipmaps: bool,
    promote_1d_to_2d: bool,
}

/*
A GPU texture and default view created from a KTX1 or KTX2 source.

Release it with `ktx_texture_uninit()`.
*/
Ktx_Texture :: struct {
    handle:          gpu.Texture,
    view:            gpu.Texture_View,
    format:          gpu.Texture_Format,
    size:            gpu.Extent_3D,
    mip_level_count: u32,
    view_dimension:  gpu.Texture_View_Dimension,
}

/*
Options for `ktx_texture_create_sampler`.

Omitted/zero-value fields use the reference `vks::Texture2D::loadFromFile`
sampler defaults: linear min/mag/mipmap filtering, repeat addressing on all
axes, anisotropy 8 (the portable setting used by the framework examples) and
LOD 0..texture mip count. Set `anisotropy_clamp = 1` to disable anisotropy,
or set `lod_max_clamp` for a smaller maximum LOD. `compare` and `border_color`
default to `.Undefined`. Use `gpu.device_create_sampler` directly when an axis
needs a different address mode.
*/
Sampler_Options :: struct {
    label:            string,
    address_mode:     Maybe(gpu.Address_Mode),
    mag_filter:       Maybe(gpu.Filter_Mode),
    min_filter:       Maybe(gpu.Filter_Mode),
    mipmap_filter:    Maybe(gpu.Mipmap_Filter_Mode),
    anisotropy_clamp: Maybe(u16),
    lod_min_clamp:    f32,
    lod_max_clamp:    Maybe(f32),
    compare:          gpu.Compare_Function,
    border_color:     gpu.Sampler_Border_Color,
}

/*
Creates a sampler for a loaded `Ktx_Texture` using `Sampler_Options`.

The texture's `mip_level_count` is the default maximum LOD, matching the
reference default sampler (`maxLod = mipLevels`). Release the returned sampler
with `gpu.sampler_release()`.
*/
ktx_texture_create_sampler :: proc(
    device: gpu.Device,
    texture: Ktx_Texture,
    options := Sampler_Options{},
    loc := #caller_location,
) -> gpu.Sampler {
    address_mode := options.address_mode.? or_else .Repeat
    mag_filter := options.mag_filter.? or_else .Linear
    min_filter := options.min_filter.? or_else .Linear
    mipmap_filter := options.mipmap_filter.? or_else .Linear
    anisotropy := options.anisotropy_clamp.? or_else 8
    lod_min := options.lod_min_clamp
    lod_max := options.lod_max_clamp.? or_else f32(max(u32(1), texture.mip_level_count))

    return gpu.device_create_sampler(
        device,
        gpu.Sampler_Descriptor {
            label = options.label,
            address_mode_u = address_mode,
            address_mode_v = address_mode,
            address_mode_w = address_mode,
            mag_filter = mag_filter,
            min_filter = min_filter,
            mipmap_filter = mipmap_filter,
            lod_min_clamp = lod_min,
            lod_max_clamp = lod_max,
            compare = options.compare,
            anisotropy_clamp = anisotropy,
            border_color = options.border_color,
        },
        loc,
    )
}

@(private = "file")
ktx2_gpu_format :: proc(format: ktx.VK_Format) -> (gpu.Texture_Format, bool) {
    #partial switch format {
    case .R8_UNORM: return .R8_Unorm, true
    case .R8_SNORM: return .R8_Snorm, true
    case .R8_UINT: return .R8_Uint, true
    case .R8_SINT: return .R8_Sint, true
    case .R16_UNORM: return .R16_Unorm, true
    case .R16_SNORM: return .R16_Snorm, true
    case .R16_UINT: return .R16_Uint, true
    case .R16_SINT: return .R16_Sint, true
    case .R16_SFLOAT: return .R16_Float, true
    case .R8G8_UNORM: return .RG8_Unorm, true
    case .R8G8_SNORM: return .RG8_Snorm, true
    case .R8G8_UINT: return .RG8_Uint, true
    case .R8G8_SINT: return .RG8_Sint, true
    case .R16G16_UNORM: return .RG16_Unorm, true
    case .R16G16_SNORM: return .RG16_Snorm, true
    case .R16G16_UINT: return .RG16_Uint, true
    case .R16G16_SINT: return .RG16_Sint, true
    case .R16G16_SFLOAT: return .RG16_Float, true
    case .R32_UINT: return .R32_Uint, true
    case .R32_SINT: return .R32_Sint, true
    case .R32_SFLOAT: return .R32_Float, true
    case .R8G8B8A8_UNORM: return .RGBA8_Unorm, true
    case .R8G8B8A8_SNORM: return .RGBA8_Snorm, true
    case .R8G8B8A8_UINT: return .RGBA8_Uint, true
    case .R8G8B8A8_SINT: return .RGBA8_Sint, true
    case .R8G8B8A8_SRGB: return .RGBA8_Unorm_Srgb, true
    case .B8G8R8A8_UNORM: return .BGRA8_Unorm, true
    case .B8G8R8A8_SRGB: return .BGRA8_Unorm_Srgb, true
    case .R16G16B16A16_UNORM: return .RGBA16_Unorm, true
    case .R16G16B16A16_SNORM: return .RGBA16_Snorm, true
    case .R16G16B16A16_UINT: return .RGBA16_Uint, true
    case .R16G16B16A16_SINT: return .RGBA16_Sint, true
    case .R16G16B16A16_SFLOAT: return .RGBA16_Float, true
    case .R32G32_UINT: return .RG32_Uint, true
    case .R32G32_SINT: return .RG32_Sint, true
    case .R32G32_SFLOAT: return .RG32_Float, true
    case .R32G32B32A32_UINT: return .RGBA32_Uint, true
    case .R32G32B32A32_SINT: return .RGBA32_Sint, true
    case .R32G32B32A32_SFLOAT: return .RGBA32_Float, true
    case .A2B10G10R10_UINT_PACK32: return .RGB10A2_Uint, true
    case .A2B10G10R10_UNORM_PACK32: return .RGB10A2_Unorm, true
    case .B10G11R11_UFLOAT_PACK32: return .RG11B10_Ufloat, true
    case .E5B9G9R9_UFLOAT_PACK32: return .RGB9E5_Ufloat, true
    case .D16_UNORM: return .Depth16_Unorm, true
    case .D32_SFLOAT: return .Depth32_Float, true
    case .S8_UINT: return .Stencil8, true
    case .D32_SFLOAT_S8_UINT: return .Depth32Float_Stencil8, true
    case .BC1_RGB_UNORM_BLOCK, .BC1_RGBA_UNORM_BLOCK: return .BC1RGBA_Unorm, true
    case .BC1_RGB_SRGB_BLOCK, .BC1_RGBA_SRGB_BLOCK: return .BC1RGBA_Unorm_Srgb, true
    case .BC2_UNORM_BLOCK: return .BC2RGBA_Unorm, true
    case .BC2_SRGB_BLOCK: return .BC2RGBA_Unorm_Srgb, true
    case .BC3_UNORM_BLOCK: return .BC3RGBA_Unorm, true
    case .BC3_SRGB_BLOCK: return .BC3RGBA_Unorm_Srgb, true
    case .BC4_UNORM_BLOCK: return .BC4R_Unorm, true
    case .BC4_SNORM_BLOCK: return .BC4R_Snorm, true
    case .BC5_UNORM_BLOCK: return .BC5RG_Unorm, true
    case .BC5_SNORM_BLOCK: return .BC5RG_Snorm, true
    case .BC6H_UFLOAT_BLOCK: return .BC6HRGB_Ufloat, true
    case .BC6H_SFLOAT_BLOCK: return .BC6HRGB_Float, true
    case .BC7_UNORM_BLOCK: return .BC7RGBA_Unorm, true
    case .BC7_SRGB_BLOCK: return .BC7RGBA_Unorm_Srgb, true
    case .ETC2_R8G8B8_UNORM_BLOCK: return .ETC2RGB8_Unorm, true
    case .ETC2_R8G8B8_SRGB_BLOCK: return .ETC2RGB8_Unorm_Srgb, true
    case .ETC2_R8G8B8A1_UNORM_BLOCK: return .ETC2RGB8A1_Unorm, true
    case .ETC2_R8G8B8A1_SRGB_BLOCK: return .ETC2RGB8A1_Unorm_Srgb, true
    case .ETC2_R8G8B8A8_UNORM_BLOCK: return .ETC2RGBA8_Unorm, true
    case .ETC2_R8G8B8A8_SRGB_BLOCK: return .ETC2RGBA8_Unorm_Srgb, true
    case .EAC_R11_UNORM_BLOCK: return .EACR11_Unorm, true
    case .EAC_R11_SNORM_BLOCK: return .EACR11_Snorm, true
    case .EAC_R11G11_UNORM_BLOCK: return .EACRG11_Unorm, true
    case .EAC_R11G11_SNORM_BLOCK: return .EACRG11_Snorm, true
    case .ASTC_4x4_UNORM_BLOCK: return .ASTC4x4_Unorm, true
    case .ASTC_4x4_SRGB_BLOCK: return .ASTC4x4_Unorm_Srgb, true
    case .ASTC_5x4_UNORM_BLOCK: return .ASTC5x4_Unorm, true
    case .ASTC_5x4_SRGB_BLOCK: return .ASTC5x4_Unorm_Srgb, true
    case .ASTC_5x5_UNORM_BLOCK: return .ASTC5x5_Unorm, true
    case .ASTC_5x5_SRGB_BLOCK: return .ASTC5x5_Unorm_Srgb, true
    case .ASTC_6x5_UNORM_BLOCK: return .ASTC6x5_Unorm, true
    case .ASTC_6x5_SRGB_BLOCK: return .ASTC6x5_Unorm_Srgb, true
    case .ASTC_6x6_UNORM_BLOCK: return .ASTC6x6_Unorm, true
    case .ASTC_6x6_SRGB_BLOCK: return .ASTC6x6_Unorm_Srgb, true
    case .ASTC_8x5_UNORM_BLOCK: return .ASTC8x5_Unorm, true
    case .ASTC_8x5_SRGB_BLOCK: return .ASTC8x5_Unorm_Srgb, true
    case .ASTC_8x6_UNORM_BLOCK: return .ASTC8x6_Unorm, true
    case .ASTC_8x6_SRGB_BLOCK: return .ASTC8x6_Unorm_Srgb, true
    case .ASTC_8x8_UNORM_BLOCK: return .ASTC8x8_Unorm, true
    case .ASTC_8x8_SRGB_BLOCK: return .ASTC8x8_Unorm_Srgb, true
    case .ASTC_10x5_UNORM_BLOCK: return .ASTC10x5_Unorm, true
    case .ASTC_10x5_SRGB_BLOCK: return .ASTC10x5_Unorm_Srgb, true
    case .ASTC_10x6_UNORM_BLOCK: return .ASTC10x6_Unorm, true
    case .ASTC_10x6_SRGB_BLOCK: return .ASTC10x6_Unorm_Srgb, true
    case .ASTC_10x8_UNORM_BLOCK: return .ASTC10x8_Unorm, true
    case .ASTC_10x8_SRGB_BLOCK: return .ASTC10x8_Unorm_Srgb, true
    case .ASTC_10x10_UNORM_BLOCK: return .ASTC10x10_Unorm, true
    case .ASTC_10x10_SRGB_BLOCK: return .ASTC10x10_Unorm_Srgb, true
    case .ASTC_12x10_UNORM_BLOCK: return .ASTC12x10_Unorm, true
    case .ASTC_12x10_SRGB_BLOCK: return .ASTC12x10_Unorm_Srgb, true
    case .ASTC_12x12_UNORM_BLOCK: return .ASTC12x12_Unorm, true
    case .ASTC_12x12_SRGB_BLOCK: return .ASTC12x12_Unorm_Srgb, true
    case:
        return .Undefined, false
    }
}

@(private = "file")
ktx1_gpu_format :: proc(internal_format: u32) -> (gpu.Texture_Format, bool) {
    switch internal_format {
    case ktx.GL_R8: return .R8_Unorm, true
    case ktx.GL_R8_SNORM: return .R8_Snorm, true
    case ktx.GL_R8I: return .R8_Sint, true
    case ktx.GL_R8UI: return .R8_Uint, true
    case ktx.GL_R16: return .R16_Unorm, true
    case ktx.GL_R16_SNORM: return .R16_Snorm, true
    case ktx.GL_R16I: return .R16_Sint, true
    case ktx.GL_R16UI: return .R16_Uint, true
    case ktx.GL_R16F: return .R16_Float, true
    case ktx.GL_R32I: return .R32_Sint, true
    case ktx.GL_R32UI: return .R32_Uint, true
    case ktx.GL_R32F: return .R32_Float, true
    case ktx.GL_RG8: return .RG8_Unorm, true
    case ktx.GL_RG8_SNORM: return .RG8_Snorm, true
    case ktx.GL_RG16: return .RG16_Unorm, true
    case ktx.GL_RG16_SNORM: return .RG16_Snorm, true
    case ktx.GL_RG16F: return .RG16_Float, true
    case ktx.GL_RG32F: return .RG32_Float, true
    case ktx.GL_RGBA8: return .RGBA8_Unorm, true
    case ktx.GL_RGBA8_SNORM: return .RGBA8_Snorm, true
    case ktx.GL_SRGB8_ALPHA8: return .RGBA8_Unorm_Srgb, true
    case ktx.GL_RGBA16: return .RGBA16_Unorm, true
    case ktx.GL_RGBA16_SNORM: return .RGBA16_Snorm, true
    case ktx.GL_RGBA16F: return .RGBA16_Float, true
    case ktx.GL_RGBA32F: return .RGBA32_Float, true
    case ktx.GL_R11F_G11F_B10F: return .RG11B10_Ufloat, true
    case ktx.GL_RGB9_E5: return .RGB9E5_Ufloat, true
    case ktx.GL_RGB10_A2: return .RGB10A2_Unorm, true
    case ktx.GL_RGB10_A2UI: return .RGB10A2_Uint, true
    case ktx.GL_COMPRESSED_RGB8_ETC2: return .ETC2RGB8_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ETC2: return .ETC2RGB8_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2:
        return .ETC2RGB8A1_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2:
        return .ETC2RGB8A1_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA8_ETC2_EAC: return .ETC2RGBA8_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ETC2_EAC: return .ETC2RGBA8_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_R11_EAC: return .EACR11_Unorm, true
    case ktx.GL_COMPRESSED_SIGNED_R11_EAC: return .EACR11_Snorm, true
    case ktx.GL_COMPRESSED_RG11_EAC: return .EACRG11_Unorm, true
    case ktx.GL_COMPRESSED_SIGNED_RG11_EAC: return .EACRG11_Snorm, true
    case ktx.GL_COMPRESSED_RGB_S3TC_DXT1_EXT,
         ktx.GL_COMPRESSED_RGBA_S3TC_DXT1_EXT:
        return .BC1RGBA_Unorm, true
    case ktx.GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT:
        return .BC1RGBA_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_S3TC_DXT3_EXT: return .BC2RGBA_Unorm, true
    case ktx.GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT: return .BC2RGBA_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_S3TC_DXT5_EXT: return .BC3RGBA_Unorm, true
    case ktx.GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT: return .BC3RGBA_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RED_RGTC1: return .BC4R_Unorm, true
    case ktx.GL_COMPRESSED_SIGNED_RED_RGTC1: return .BC4R_Snorm, true
    case ktx.GL_COMPRESSED_RG_RGTC2: return .BC5RG_Unorm, true
    case ktx.GL_COMPRESSED_SIGNED_RG_RGTC2: return .BC5RG_Snorm, true
    case ktx.GL_COMPRESSED_RGBA_BPTC_UNORM: return .BC7RGBA_Unorm, true
    case ktx.GL_COMPRESSED_SRGB_ALPHA_BPTC_UNORM: return .BC7RGBA_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGB_BPTC_UNSIGNED_FLOAT: return .BC6HRGB_Ufloat, true
    case ktx.GL_COMPRESSED_RGB_BPTC_SIGNED_FLOAT: return .BC6HRGB_Float, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_4x4_KHR: return .ASTC4x4_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR: return .ASTC4x4_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_5x4_KHR: return .ASTC5x4_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR: return .ASTC5x4_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_5x5_KHR: return .ASTC5x5_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR: return .ASTC5x5_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_6x5_KHR: return .ASTC6x5_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR: return .ASTC6x5_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_6x6_KHR: return .ASTC6x6_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR: return .ASTC6x6_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_8x5_KHR: return .ASTC8x5_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR: return .ASTC8x5_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_8x6_KHR: return .ASTC8x6_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR: return .ASTC8x6_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_8x8_KHR: return .ASTC8x8_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR: return .ASTC8x8_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_10x5_KHR: return .ASTC10x5_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR: return .ASTC10x5_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_10x6_KHR: return .ASTC10x6_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR: return .ASTC10x6_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_10x8_KHR: return .ASTC10x8_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR: return .ASTC10x8_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_10x10_KHR: return .ASTC10x10_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR: return .ASTC10x10_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_12x10_KHR: return .ASTC12x10_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR: return .ASTC12x10_Unorm_Srgb, true
    case ktx.GL_COMPRESSED_RGBA_ASTC_12x12_KHR: return .ASTC12x12_Unorm, true
    case ktx.GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR: return .ASTC12x12_Unorm_Srgb, true
    case:
        return .Undefined, false
    }
}

@(private = "file")
ktx_gpu_format :: proc(source: ^ktx.Texture) -> (gpu.Texture_Format, bool) {
    switch source.class_id {
    case .Texture1:
        t1 := cast(^ktx.Texture1)source
        return ktx1_gpu_format(t1.gl_internal_format)
    case .Texture2:
        t2 := cast(^ktx.Texture2)source
        return ktx2_gpu_format(t2.vk_format)
    }
    return .Undefined, false
}

/*
Creates a GPU texture from a KTX source and uploads every mip level, array
layer, cube face and 3D slice. `source` is loaded on demand if its image data is
not already present. The caller must submit the queue later to flush the staged
writes.

Inputs:

- `result`: Uninitialized `Ktx_Texture` output.
- `device`, `queue`: GPU device and queue used for creation and staging.
- `source`: KTX1 or KTX2 texture from `utils/libktx`.
- `options`: Label, usage and optional view-dimension override.

Returns:

- `.Success` when the GPU texture and its default view were created and all
  image blocks were staged.
*/
ktx_texture_init :: proc(
    result: ^Ktx_Texture,
    device: gpu.Device,
    queue: gpu.Queue,
    source: ^ktx.Texture,
    options := Ktx_Texture_Options{},
    loc := #caller_location,
) -> ktx.Error {
    if result == nil || source == nil {
        return .Invalid_Value
    }

    texture_format, format_ok := ktx_gpu_format(source)
    if !format_ok {
        return .Unsupported_Feature
    }

    data := ktx.texture_get_data(source)
    if data == nil {
        if load_err := ktx.texture_load_image_data(source, nil); load_err != .Success {
            return load_err
        }
        data = ktx.texture_get_data(source)
    }
    if len(data) == 0 {
        return .File_Data_Error
    }

    num_layers := max(u32(1), source.num_layers)
    num_faces := max(u32(1), source.num_faces)
    is_cube := source.is_cubemap && num_faces == 6
    source_mip_levels := max(u32(1), source.num_levels)
    mip_levels := source_mip_levels

    dimension := gpu.Texture_Dimension.D2
    view_dimension := gpu.Texture_View_Dimension.D2
    size := gpu.Extent_3D{source.base_width, source.base_height, num_layers}
    layer_count := num_layers
    level_depth_count := u32(1)

    if is_cube {
        dimension = .D2
        layer_count = num_layers * num_faces
        size = {source.base_width, source.base_height, layer_count}
        view_dimension = source.is_array ? .Cube_Array : .Cube
    } else if source.num_dimensions == 3 {
        dimension = .D3
        layer_count = 1
        size = {source.base_width, source.base_height, source.base_depth}
        view_dimension = .D3
    } else if source.num_dimensions == 2 {
        dimension = .D2
        layer_count = num_layers
        size = {source.base_width, source.base_height, layer_count}
        view_dimension = source.is_array ? .D2_Array : .D2
    } else {
        if source.is_array || num_layers > 1 {
            return .Unsupported_Texture_Type
        }
        layer_count = 1
        size = {source.base_width, 1, 1}
        if options.promote_1d_to_2d {
            dimension = .D2
            view_dimension = .D2
        } else {
            dimension = .D1
            view_dimension = .D1
        }
    }

    if options.generate_mipmaps {
        // The runtime mipmap generator renders into per-level views and samples
        // per-level source views of the same texture.
        if dimension != .D2 || source.num_dimensions != 2 ||
           source.is_array || is_cube || source_mip_levels > 1 {
            return .Unsupported_Feature
        }
        mip_levels = gpu.max_mip_levels(source.base_width, source.base_height)
    }

    if options.view_dimension != .Undefined {
        view_dimension = options.view_dimension
    }

    usage := options.usage
    if usage == {} {
        usage = {.Texture_Binding, .Copy_Dst}
    } else {
        usage |= {.Copy_Dst}
    }
    if options.generate_mipmaps {
        usage |= {.Render_Attachment, .Texture_Binding}
    }

    handle := gpu.device_create_texture(
        device,
        {
            label = options.label,
            size = size,
            mip_level_count = mip_levels,
            sample_count = 1,
            dimension = dimension,
            format = texture_format,
            usage = usage,
            texture_binding_view_dimension = view_dimension,
        },
        loc,
    )
    if handle == {} {
        return .Invalid_Value
    }

    view_layer_count := u32(1)
    if view_dimension == .D2_Array || view_dimension == .Cube || view_dimension == .Cube_Array {
        view_layer_count = layer_count
    }
    view := gpu.texture_create_view(
        handle,
        {
            label = options.label,
            format = texture_format,
            dimension = view_dimension,
            usage = usage,
            aspect = .All,
            base_mip_level = 0,
            mip_level_count = mip_levels,
            base_array_layer = 0,
            array_layer_count = view_layer_count,
        },
        loc,
    )
    if view == {} {
        gpu.texture_release(handle, loc)
        return .Invalid_Value
    }

    for level in 0 ..< source_mip_levels {
        level_width := max(u32(1), source.base_width >> level)
        level_height := max(u32(1), source.base_height >> level)
        if dimension == .D3 {
            level_depth_count = max(u32(1), source.base_depth >> level)
        }

        row_pitch := ktx.texture_get_row_pitch(source, level)
        image_size := ktx.texture_get_image_size(source, level)
        if row_pitch == 0 || image_size == 0 || image_size % u64(row_pitch) != 0 {
            gpu.texture_view_release(view, loc)
            gpu.texture_release(handle, loc)
            return .File_Data_Error
        }
        rows_per_image := u32(image_size / u64(row_pitch))
        if rows_per_image == 0 {
            rows_per_image = 1
        }

        if dimension == .D3 {
            for slice in 0 ..< level_depth_count {
                offset, offset_err := ktx.texture_get_image_offset(source, level, 0, slice)
                if offset_err != .Success || offset > u64(len(data)) ||
                   image_size > u64(len(data)) - offset {
                    gpu.texture_view_release(view, loc)
                    gpu.texture_release(handle, loc)
                    return .File_Data_Error
                }
                image_bytes := data[int(offset):int(offset + image_size)]
                gpu.queue_write_texture(
                    queue = queue,
                    destination = {
                        texture = handle,
                        mip_level = level,
                        origin = {0, 0, slice},
                        aspect = .All,
                    },
                    data = image_bytes,
                    data_layout = {
                        offset = 0,
                        bytes_per_row = row_pitch,
                        rows_per_image = rows_per_image,
                    },
                    write_size = {level_width, level_height, 1},
                    loc = loc,
                )
            }
        } else if is_cube {
            for layer in 0 ..< num_layers {
                for face in 0 ..< num_faces {
                    offset, offset_err := ktx.texture_get_image_offset(source, level, layer, face)
                    if offset_err != .Success || offset > u64(len(data)) ||
                       image_size > u64(len(data)) - offset {
                        gpu.texture_view_release(view, loc)
                        gpu.texture_release(handle, loc)
                        return .File_Data_Error
                    }
                    image_bytes := data[int(offset):int(offset + image_size)]
                    destination_layer := layer * num_faces + face
                    gpu.queue_write_texture(
                        queue = queue,
                        destination = {
                            texture = handle,
                            mip_level = level,
                            origin = {0, 0, destination_layer},
                            aspect = .All,
                        },
                        data = image_bytes,
                        data_layout = {
                            offset = 0,
                            bytes_per_row = row_pitch,
                            rows_per_image = rows_per_image,
                        },
                        write_size = {level_width, level_height, 1},
                        loc = loc,
                    )
                }
            }
        } else {
            for layer in 0 ..< num_layers {
                offset, offset_err := ktx.texture_get_image_offset(source, level, layer, 0)
                if offset_err != .Success || offset > u64(len(data)) ||
                   image_size > u64(len(data)) - offset {
                    gpu.texture_view_release(view, loc)
                    gpu.texture_release(handle, loc)
                    return .File_Data_Error
                }
                image_bytes := data[int(offset):int(offset + image_size)]
                gpu.queue_write_texture(
                    queue = queue,
                    destination = {
                        texture = handle,
                        mip_level = level,
                        origin = {0, 0, layer},
                        aspect = .All,
                    },
                    data = image_bytes,
                    data_layout = {
                        offset = 0,
                        bytes_per_row = row_pitch,
                        rows_per_image = rows_per_image,
                    },
                    write_size = {level_width, level_height, 1},
                    loc = loc,
                )
            }
        }
    }

    if options.generate_mipmaps && mip_levels > 1 {
        if !fw_utils.generate_mipmaps(
            device,
            queue,
            handle,
            source.base_width,
            source.base_height,
            mip_levels,
            texture_format,
            loc = loc,
        ) {
            gpu.texture_view_release(view, loc)
            gpu.texture_release(handle, loc)
            return .Invalid_Value
        }
    }

    result^ = {
        handle = handle,
        view = view,
        format = texture_format,
        size = size,
        mip_level_count = mip_levels,
        view_dimension = view_dimension,
    }
    return .Success
}

/*
Creates a GPU texture from encoded KTX1/KTX2 bytes, loading the CPU image and
uploading before destroying the temporary KTX texture.
*/
ktx_texture_init_from_memory :: proc(
    result: ^Ktx_Texture,
    device: gpu.Device,
    queue: gpu.Queue,
    bytes: []u8,
    options := Ktx_Texture_Options{},
    allocator := context.allocator,
    loc := #caller_location,
) -> ktx.Error {
    if result == nil || len(bytes) == 0 {
        return .Invalid_Value
    }
    cpu_texture, parse_err := ktx.create_from_memory(bytes, {.Load_Image_Data}, allocator)
    if parse_err != .Success {
        return parse_err
    }
    defer ktx.texture_destroy(cpu_texture)
    return ktx_texture_init(result, device, queue, cpu_texture, options, loc)
}

/*
Creates a GPU texture from a KTX1/KTX2 file read through the framework file
loader.
*/
ktx_texture_init_from_file :: proc(
    result: ^Ktx_Texture,
    device: gpu.Device,
    queue: gpu.Queue,
    path: string,
    options := Ktx_Texture_Options{},
    allocator := context.allocator,
    loc := #caller_location,
) -> ktx.Error {
    if result == nil || path == "" {
        return .Invalid_Value
    }
    data, ok := fw_utils.load_file(path, allocator)
    if !ok {
        return .File_Open_Failed
    }
    defer delete(data, allocator)
    return ktx_texture_init_from_memory(result, device, queue, data, options, allocator, loc)
}

/*
Releases the GPU texture and view owned by `texture`.
*/
ktx_texture_uninit :: proc(texture: ^Ktx_Texture, loc := #caller_location) {
    if texture == nil {
        return
    }
    if texture.view != {} {
        gpu.texture_view_release(texture.view, loc)
    }
    if texture.handle != {} {
        gpu.texture_release(texture.handle, loc)
    }
    texture^ = {}
}
