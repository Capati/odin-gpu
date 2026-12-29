#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"

/*
Texture and texture-view creation and lifetime.

Textures are typed GPU images created from a validated descriptor or view
format. Core checks format features, dimensions, mip chains, multisampling and
view compatibility before the backend allocates the native resource.
*/

/*
Handle to a texture on the GPU.

It can be created with `device_create_texture()` and freed with
`texture_release()`. `texture_destroy()` releases the native image early while
keeping the handle valid.

Use `texture_create_view()` to bind a texture or use it as a render target.

Corresponds to [WebGPU `GPUTexture`](https://gpuweb.github.io/gpuweb/#texture-interface).
*/
Texture :: distinct Handle

/*
Describes a `Texture`.

For use with `device_create_texture()`.

Corresponds to [WebGPU `GPUTextureDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gputexturedescriptor).
*/
Texture_Descriptor :: struct {
    // Debug label of the texture.
    label:                           string,
    // Size of the texture. All components must be greater than zero. For a
    // regular 1D/2D texture, the unused sizes will be 1. For 2DArray textures,
    // Z is the number of 2D textures in that array.
    size:                            Extent_3D,
    // Mip count of texture. For a texture with no extra mips, this must be 1.
    // `0` is treated as 1.
    mip_level_count:                 u32,
    // Sample count of texture. `0` and `1` both mean a single sample; the only
    // multisampled value supported is 4.
    sample_count:                    u32,
    // Dimensions of the texture. `.Undefined` is treated as `.D2`.
    dimension:                       Texture_Dimension,
    // Format of the texture.
    format:                          Texture_Format,
    // Allowed usages of the texture. If used in other ways, the operation will panic.
    usage:                           Texture_Usages,
    // Specifies what view formats will be allowed when calling
    // `texture_create_view` on this texture.
    //
    // View formats of the same format as the texture are always allowed.
    //
    // Note: currently, only the srgb-ness is allowed to change. (ex:
    // `RGBA8_Unorm` texture + `RGBA8_Unorm_Srgb` view)
    view_formats:                    []Texture_Format,
    // Default view dimension used when binding this texture. `.Undefined`
    // infers it from the texture dimension and array layer count: `.D1`/`.D3`
    // for 1D/3D textures, `.D2` for a single-layer 2D texture and `.D2_Array`
    // for a layered 2D texture. Set `.Cube` or `.Cube_Array` for cube storage
    // on backends without arbitrary binding view dimensions (GL/WebGL2); the
    // texture must be square with 6 or a multiple of 6 layers.
    texture_binding_view_dimension:  Texture_View_Dimension,
}

/*
Default texture descriptor: one mip level, one sample, no usage or formats.
*/
DEFAULT_TEXTURE_DESCRIPTOR :: Texture_Descriptor {
    label                           = "",
    size                            = DEFAULT_EXTENT_3D,
    mip_level_count                 = 1,
    sample_count                    = 1,
    dimension                       = .Undefined,
    format                          = .Undefined,
    usage                           = {},
    view_formats                    = {},
    texture_binding_view_dimension  = .Undefined,
}

/*
Returns the number of array layers stored by a texture descriptor.

1D and 3D textures have one layer; 2D textures use
`size.depth_or_array_layers`.

Inputs:

- `self`: Texture descriptor to inspect.

Returns:

- Number of array layers represented by the descriptor.
*/
texture_descriptor_array_layer_count :: #force_inline proc "contextless" (
    self: Texture_Descriptor,
    loc := #caller_location,
) -> u32 {
    // Dimension must be resolved before layer counting.
    assert_contextless(self.dimension != .Undefined, "Invalid texture dimension", loc)
    #partial switch self.dimension {
    case .D1, .D3:
        return 1
    case .D2:
        return self.size.depth_or_array_layers
    }
    unreachable()
}

/*
Infers the default binding view dimension for a texture shape.

Inputs:

- `dimension`: Resolved texture dimension.
- `depth_or_array_layers`: Depth for 3D textures or array-layer count for 2D
  textures.

Returns:

- `.D1` for 1D textures, `.D3` for 3D textures, `.D2` for single-layer 2D
  textures and `.D2_Array` for layered 2D textures.

Note:

- This matches WebGPU's default view dimension inference when the descriptor
  does not specify `texture_binding_view_dimension`. Cube storage is opt-in via
  an explicit `.Cube` or `.Cube_Array` value.
*/
@(private = "package")
texture_descriptor_infer_binding_view_dimension :: #force_inline proc "contextless" (
    dimension: Texture_Dimension,
    depth_or_array_layers: u32,
) -> Texture_View_Dimension {
    #partial switch dimension {
    case .D1:
        return .D1
    case .D2:
        return .D2 if depth_or_array_layers == 1 else .D2_Array
    case .D3:
        return .D3
    }
    return .D2
}

/*
Returns the resolved binding view dimension of a texture descriptor.

Inputs:

- `self`: Resolved texture descriptor.

Returns:

- `self.texture_binding_view_dimension` when set, otherwise the inferred
  default for the texture dimension and layer count.
*/
@(private = "package")
texture_descriptor_texture_binding_view_dimension :: #force_inline proc "contextless" (
    self: _Texture_Descriptor_Impl,
) -> Texture_View_Dimension {
    if self.texture_binding_view_dimension != .Undefined {
        return self.texture_binding_view_dimension
    }
    return texture_descriptor_infer_binding_view_dimension(
        self.dimension,
        self.size.depth_or_array_layers,
    )
}

/*
Creates a texture.

The descriptor is validated against device limits, the format's allowed usages
and dimension/multisampling rules. `dimension == .Undefined` is treated as
`.D2`; zero `mip_level_count` and `sample_count` mean one.

Inputs:

- `device`: Device that will own the texture.
- `descriptor`: Label, format, dimensions, mip/sample counts, usage and usage
  options.

Returns:

- The new `Texture`, or `{}` when validation or allocation fails.

Note:

- Compressed textures must have block-aligned dimensions; 3D compressed
  textures also require the matching sliced-3D feature.
- Every listed view format must be compatible with the base format and usage.
- `texture_binding_view_dimension` defaults to the dimension/layer inference
  (`.D2_Array` for layered 2D textures). Explicit `.Cube`/`.Cube_Array` values
  require square textures with 6 or a multiple of 6 layers; cube arrays also
  require the `.Cube_Array_Textures` downlevel feature.
*/
device_create_texture :: proc(
    device: Device,
    descriptor: Texture_Descriptor,
    loc := #caller_location,
) -> Texture {
    api := _device_get_device_api_impl(device, loc)
    desc := descriptor

    // Resolve defaults and reject obviously incomplete descriptors first.
    valid := true
    if desc.dimension == .Undefined {
        desc.dimension = .D2
    }
    valid &= gpu_validate(device, desc.format != .Undefined, "Invalid texture format", loc)
    valid &= gpu_validate(device, desc.usage != {}, "Texture usage flags are not set", loc)
    valid &= gpu_validate(device, desc.dimension != .Undefined, "Invalid texture dimension", loc)
    valid &= gpu_validate(device, desc.size.width > 0, "Texture width must be greater than 0", loc)
    valid &= gpu_validate(
        device,
        desc.size.height > 0,
        "Texture height must be greater than 0",
        loc,
    )
    valid &= gpu_validate(
        device,
        desc.size.depth_or_array_layers > 0,
        "Texture depth/layers must be greater than 0",
        loc,
    )

    // Zero counts mean the WebGPU defaults: one sample and one mip level.
    sample_count := desc.sample_count
    if sample_count == 0 {
        sample_count = 1
    }
    mip_level_count := desc.mip_level_count
    if mip_level_count == 0 {
        mip_level_count = 1
    }

    // Resolve and validate the default binding view dimension. Backends without
    // arbitrary texture views (GL/WebGL2) use it to pick the storage target, so
    // cube storage must be requested explicitly rather than inferred from a
    // square, six-layer shape.
    if desc.texture_binding_view_dimension == .Undefined {
        desc.texture_binding_view_dimension = texture_descriptor_infer_binding_view_dimension(
            desc.dimension,
            desc.size.depth_or_array_layers,
        )
    } else {
        #partial switch desc.dimension {
        case .D1:
            valid &= gpu_validate(
                device,
                desc.texture_binding_view_dimension == .D1,
                "1D textures only support the .D1 binding view dimension",
                loc,
            )
        case .D2:
            valid &= gpu_validate(
                device,
                desc.texture_binding_view_dimension == .D2 ||
                desc.texture_binding_view_dimension == .D2_Array ||
                desc.texture_binding_view_dimension == .Cube ||
                desc.texture_binding_view_dimension == .Cube_Array,
                "binding view dimension is not compatible with a 2D texture",
                loc,
            )
        case .D3:
            valid &= gpu_validate(
                device,
                desc.texture_binding_view_dimension == .D3,
                "3D textures only support the .D3 binding view dimension",
                loc,
            )
        }
    }
    #partial switch desc.texture_binding_view_dimension {
    case .D2:
        valid &= gpu_validate(
            device,
            desc.dimension == .D2 && desc.size.depth_or_array_layers == 1,
            "a .D2 binding view dimension requires a single-layer 2D texture",
            loc,
        )
    case .Cube:
        valid &= gpu_validate(
            device,
            desc.dimension == .D2 &&
            desc.size.width == desc.size.height &&
            desc.size.depth_or_array_layers == 6,
            "a .Cube binding view dimension requires a square 2D texture with 6 layers",
            loc,
        )
    case .Cube_Array:
        valid &= gpu_validate(
            device,
            desc.dimension == .D2 &&
            desc.size.width == desc.size.height &&
            is_multiple_of(desc.size.depth_or_array_layers, 6),
            "a .Cube_Array binding view dimension requires a square 2D texture with a multiple of 6 layers",
            loc,
        )
        valid &= gpu_validate(
            device,
            .Cube_Array_Textures in _device_get_internal_impl(device, loc).dl_features,
            "cube array textures are not supported by this device",
            loc,
        )
    }

    // Per-dimension size/limit checks.
    limits := _device_get_internal_impl(device, loc).limits
    #partial switch desc.dimension {
    case .D1:
        valid &= gpu_validate(
            device,
            desc.size.width <= limits.max_texture_dimension_1d,
            "1D texture width exceeds max_texture_dimension_1d",
            loc,
        )
        valid &= gpu_validate(
            device,
            desc.size.height == 1 && desc.size.depth_or_array_layers == 1,
            "1D textures must have height and depth/array layers of 1",
            loc,
        )
    case .D2:
        valid &= gpu_validate(
            device,
            desc.size.width <= limits.max_texture_dimension_2d,
            "2D texture width exceeds max_texture_dimension_2d",
            loc,
        )
        valid &= gpu_validate(
            device,
            desc.size.height <= limits.max_texture_dimension_2d,
            "2D texture height exceeds max_texture_dimension_2d",
            loc,
        )
        valid &= gpu_validate(
            device,
            desc.size.depth_or_array_layers <= limits.max_texture_array_layers,
            "2D texture array layers exceed max_texture_array_layers",
            loc,
        )
    case .D3:
        valid &= gpu_validate(
            device,
            desc.size.width <= limits.max_texture_dimension_3d,
            "3D texture width exceeds max_texture_dimension_3d",
            loc,
        )
        valid &= gpu_validate(
            device,
            desc.size.height <= limits.max_texture_dimension_3d,
            "3D texture height exceeds max_texture_dimension_3d",
            loc,
        )
        valid &= gpu_validate(
            device,
            desc.size.depth_or_array_layers <= limits.max_texture_dimension_3d,
            "3D texture depth exceeds max_texture_dimension_3d",
            loc,
        )
    }

    // Mip chains cannot exceed the largest chain supported by the dimensions.
    max_depth := desc.dimension == .D3 ? desc.size.depth_or_array_layers : 1
    max_levels := max_mip_levels(desc.size.width, desc.size.height, max_depth)
    valid &= gpu_validate(
        device,
        mip_level_count <= max_levels,
        "Mip level count exceeds maximum possible for this texture size",
        loc,
    )

    if texture_format_is_multi_planar(desc.format) {
        valid &= gpu_validate(
            device,
            mip_level_count == 1,
            "Multi-planar textures must have exactly 1 mip level",
            loc,
        )
    }

    // The format must be usable on this device with every requested usage.
    format_features, format_features_ok := device_describe_format_features(
        device,
        desc.format,
        loc,
    )
    valid &= gpu_validate(device, format_features_ok, "Missing format features", loc)
    valid &= gpu_validate(
        device,
        (desc.usage & format_features.allowed_usages) == desc.usage,
        "Requested usage flags are not supported for this format on this device",
        loc,
    )

    // 3D compressed formats require their family's sliced-3D feature.
    if desc.dimension == .D3 && texture_format_is_compressed(desc.format) {
        required := texture_format_required_features(desc.format, loc)
        features := device_get_features(device, loc)
        sliced_ok := false
        if required == .Texture_Compression_BC {
            sliced_ok = has_features(features[:], {.Texture_Compression_BC_Sliced_3D})
        } else if required == .Texture_Compression_ASTC {
            sliced_ok = has_features(features[:], {.Texture_Compression_ASTC_Sliced_3D})
        }
        valid &= gpu_validate(
            device,
            sliced_ok,
            "3D compressed textures require the sliced-3D feature",
            loc,
        )
    }

    if desc.dimension != .D2 {
        valid &= gpu_validate(
            device,
            !texture_format_is_depth_stencil_format(desc.format),
            "Depth textures can only be 2D",
            loc,
        )
    }

    // Compressed and renderable formats are restricted by dimension.
    if desc.dimension != .D2 && desc.dimension != .D3 {
        valid &= gpu_validate(
            device,
            !texture_format_is_compressed(desc.format),
            "Compressed textures can only be 2D or 3D",
            loc,
        )
        valid &= gpu_validate(
            device,
            .Render_Attachment not_in desc.usage,
            "Renderable textures can only be 2D or 3D",
            loc,
        )
    }

    // Multisampled textures are 2D, single-layer, single-mip and non-storage.
    if sample_count > 1 {
        valid &= gpu_validate(
            device,
            mip_level_count == 1,
            "Multisampled textures must have exactly 1 mip level",
            loc,
        )
        valid &= gpu_validate(
            device,
            desc.dimension == .D2,
            "Only 2D textures can be multisampled",
            loc,
        )
        valid &= gpu_validate(
            device,
            desc.size.depth_or_array_layers == 1,
            "Multisampled textures must have a single layer",
            loc,
        )
        valid &= gpu_validate(
            device,
            .Storage_Binding not_in desc.usage,
            "Multisampled textures cannot be storage bindings",
            loc,
        )
        valid &= gpu_validate(device, sample_count == 4, "Only 4x multisampling is supported", loc)
    }

    // Every listed view format must be compatible with the base format and usage.
    for view_format in desc.view_formats {
        view_features, view_ok := device_describe_format_features(device, view_format, loc)
        valid &= gpu_validate(device, view_ok, "Unsupported texture view format", loc)
        valid &= gpu_validate(
            device,
            view_features.allowed_usages & desc.usage == desc.usage,
            "View format does not support the texture's usages",
            loc,
        )
        valid &= gpu_validate(
            device,
            texture_format_remove_srgb_suffix(view_format) ==
            texture_format_remove_srgb_suffix(desc.format),
            "Texture view format is not compatible with the texture format",
            loc,
        )
    }

    // Compressed textures must be block-aligned; 3D variants also need the
    // family-specific sliced-3D feature.
    if texture_format_is_compressed(desc.format) {
        block_width, block_height := texture_format_block_dimensions(desc.format)

        valid &= gpu_validate(
            device,
            is_multiple_of(desc.size.width, block_width),
            "Texture width is not multiple of block width",
            loc,
        )
        valid &= gpu_validate(
            device,
            is_multiple_of(desc.size.height, block_height),
            "Texture height is not multiple of block height",
            loc,
        )

        if desc.dimension == .D3 {
            if texture_format_is_bcn(desc.format) {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Compression_BC_Sliced_3D),
                    "Only BCn formats with Sliced 3D feature can be used for 3D textures",
                    loc,
                )
            } else if texture_format_is_astc(desc.format, loc) {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Compression_ASTC_Sliced_3D),
                    "Only Astc formats with Sliced 3D feature can be used for 3D textures",
                    loc,
                )
            } else {
                valid &= gpu_validate(device, false, "Invalid compressed dimension", loc)
            }
        }
    }

    if !valid {
        return {}
    }

    // Hand the normalized descriptor and backend-internal usage to the HAL.
    resolved := _Texture_Descriptor_Impl {
        label                           = desc.label,
        size                            = desc.size,
        mip_level_count                 = mip_level_count,
        sample_count                    = sample_count,
        dimension                       = desc.dimension,
        format                          = desc.format,
        usage                           = desc.usage,
        internal_usage                  = map_texture_usage_for_texture(desc, format_features),
        memory_flags                    = {},
        view_formats                    = desc.view_formats,
        texture_binding_view_dimension = desc.texture_binding_view_dimension,
    }
    return api.create_texture(device, resolved, loc)
}

/*
Returns the underlying Metal texture on the Metal backend, otherwise nil.

Inputs:

- `texture`: Texture whose native handle is queried.

Returns:

- The native Metal texture pointer, or `nil` on other backends.
*/
texture_get_native_metal_texture :: proc(texture: Texture, loc := #caller_location) -> rawptr {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_native_metal_texture(texture, loc)
}

/*
Creates a view of the texture.

View formats must be the texture's own format or one listed in its
`view_formats`; the view dimension must be compatible with the texture
dimension, and mip/layer ranges must fit.

Inputs:

- `texture`: Live texture to create a view of.
- `descriptor`: Label, format, dimension, subresource range, swizzle and usage.

Returns:

- The new `Texture_View`, or `{}` when validation or allocation fails.

Note:

- The view holds a reference to the texture; release it with
  `texture_view_release()`.
*/
texture_create_view :: proc(
    texture: Texture,
    descriptor: Texture_View_Descriptor = {},
    loc := #caller_location,
) -> Texture_View {
    if texture == {} {
        return {}
    }
    device := texture.device
    api := _device_get_device_api_impl(device, loc)

    // Resolve the parent texture through the non-panicking metadata lookup so
    // stale or destroyed handles report a validation error.
    texture_impl := _texture_lookup_internal_impl(texture, loc)
    if texture_impl == nil {
        gpu_report_validation_error(device, "texture is not a live handle", loc)
        return {}
    }
    if texture_impl.destroyed {
        gpu_report_validation_error(device, "texture has been destroyed", loc)
        return {}
    }
    texture_desc := texture_get_descriptor(texture, loc)

    valid := true

    // Component swizzle is an optional feature.
    swizzle := descriptor.swizzle
    if swizzle != {} {
        valid &= gpu_validate(
            device,
            has_features(
                _device_get_internal_impl(device, loc).features[:],
                {.Texture_Component_Swizzle},
            ),
            "texture view swizzle requires the [Texture_Component_Swizzle] feature",
            loc,
        )
    }

    // Resolve the aspect and the format that aspect exposes.
    aspect := descriptor.aspect
    aspects := texture_format_aspects_from(texture_desc.format)
    aspect_ok := true
    switch aspect {
    case .All:
    case .Depth_Only:
        aspect_ok = .Depth in aspects
    case .Stencil_Only:
        aspect_ok = .Stencil in aspects
    case .Plane0:
        aspect_ok = .Plane0 in aspects
    case .Plane1:
        aspect_ok = .Plane1 in aspects
    case .Plane2:
        aspect_ok = .Plane2 in aspects
    }
    valid &= gpu_validate(
        device,
        aspect_ok,
        "texture aspect is not present in the texture format",
        loc,
    )

    resolved_format := descriptor.format
    if resolved_format == .Undefined {
        resolved_format = texture_format_aspect_specific_format(texture_desc.format, aspect, loc)
    } else {
        own_format :=
            resolved_format == texture_desc.format ||
            resolved_format ==
                texture_format_aspect_specific_format(texture_desc.format, aspect, loc)
        listed_format := false
        for view_format in texture_desc.view_formats {
            if resolved_format == view_format {
                listed_format = true
                break
            }
        }
        valid &= gpu_validate(
            device,
            own_format || listed_format,
            "texture view format is neither the texture's own nor one of its view formats",
            loc,
        )
    }

    // Resolve the view dimension from the parent texture when unspecified.
    resolved_dimension := descriptor.dimension
    if resolved_dimension == .Undefined {
        #partial switch texture_desc.dimension {
        case .D1:
            resolved_dimension = .D1
        case .D2:
            if texture_descriptor_array_layer_count(texture_desc) == 1 {
                resolved_dimension = .D2
            } else {
                resolved_dimension = .D2_Array
            }
        case .D3:
            resolved_dimension = .D3
        }
    }
    dimension_ok := false
    #partial switch texture_desc.dimension {
    case .D1:
        dimension_ok = resolved_dimension == .D1
    case .D2:
        dimension_ok =
            resolved_dimension == .D2 ||
            resolved_dimension == .D2_Array ||
            resolved_dimension == .Cube ||
            resolved_dimension == .Cube_Array
    case .D3:
        dimension_ok = resolved_dimension == .D3
    case:
        dimension_ok = true
    }
    valid &= gpu_validate(
        device,
        dimension_ok,
        "texture view dimension is not compatible with the texture dimension",
        loc,
    )

    // Resolve the mip and layer ranges; zero/undefined counts mean the rest
    // of the parent subresource chain.
    mip_count_unspecified :=
        descriptor.mip_level_count == 0 || descriptor.mip_level_count == MIP_LEVEL_COUNT_UNDEFINED
    resolved_mip_level_count := descriptor.mip_level_count
    if mip_count_unspecified {
        resolved_mip_level_count =
            intr.saturating_sub(texture_desc.mip_level_count, descriptor.base_mip_level)
    }
    valid &= gpu_validate(
        device,
        descriptor.base_mip_level <= texture_desc.mip_level_count &&
        resolved_mip_level_count > 0 &&
        resolved_mip_level_count <= texture_desc.mip_level_count - descriptor.base_mip_level,
        "texture view mip range is out of bounds",
        loc,
    )

    array_count_unspecified :=
        descriptor.array_layer_count == 0 ||
        descriptor.array_layer_count == ARRAY_LAYER_COUNT_UNDEFINED
    resolved_array_layer_count := descriptor.array_layer_count
    if array_count_unspecified {
        #partial switch resolved_dimension {
        case .D1, .D2, .D3:
            resolved_array_layer_count = 1
        case .Cube:
            resolved_array_layer_count = 6
        case .D2_Array, .Cube_Array:
            resolved_array_layer_count = intr.saturating_sub(
                texture_descriptor_array_layer_count(texture_desc),
                descriptor.base_array_layer,
            )
        case:
            unreachable()
        }
    }

    texture_layers := texture_descriptor_array_layer_count(texture_desc)
    valid &= gpu_validate(
        device,
        descriptor.base_array_layer <= texture_layers &&
        resolved_array_layer_count > 0 &&
        resolved_array_layer_count <= texture_layers - descriptor.base_array_layer,
        "texture view layer range is out of bounds",
        loc,
    )

    // A 2D view covering multiple layers is a 2D-array view.
    if resolved_dimension == .D2 && resolved_array_layer_count > 1 {
        resolved_dimension = .D2_Array
    }

    // Cube views must cover square textures in whole six-layer sets.
    is_cube := resolved_dimension == .Cube || resolved_dimension == .Cube_Array
    if is_cube {
        valid &= gpu_validate(
            device,
            resolved_array_layer_count == 6 ||
            (resolved_dimension == .Cube_Array && resolved_array_layer_count % 6 == 0),
            "cube views must cover whole sets of six layers",
            loc,
        )
        valid &= gpu_validate(
            device,
            descriptor.base_array_layer % 6 == 0,
            "cube views must start at a multiple of six layers",
            loc,
        )
        valid &= gpu_validate(
            device,
            texture_desc.size.width == texture_desc.size.height,
            "cube views require a square texture",
            loc,
        )
    }

    // An empty usage inherits the texture's full usage set; otherwise it must
    // be a subset of the parent's usages.
    resolved_usage: Texture_Usages
    if descriptor.usage == {} {
        resolved_usage = texture_desc.usage
    } else {
        valid &= gpu_validate(
            device,
            texture_desc.usage & descriptor.usage == descriptor.usage,
            "texture view usage must be a subset of the texture's usages",
            loc,
        )
        resolved_usage = descriptor.usage
    }

    if !valid {
        return {}
    }

    // Translate the public usage into the backend internal uses for this
    // resolved format, dimension and mip count.
    format_features := device_texture_format_features(device, resolved_format, loc)
    format_aspects := texture_format_aspects_from(resolved_format)
    resolved_uses := map_texture_usage(
        resolved_usage,
        format_aspects,
        format_features.flags,
        loc,
    )
    mask_copy := Texture_Uses(~(Texture_Uses{.Copy_Src, .Copy_Dst}))
    mask_dimension: Texture_Uses
    #partial switch resolved_dimension {
    case .Cube, .Cube_Array:
        mask_dimension = {.Resource}
    case .D3:
        mask_dimension = {
            .Resource,
            .Storage_Read_Only,
            .Storage_Write_Only,
            .Storage_Read_Write,
        }
    case:
        mask_dimension = ~Texture_Uses{}
    }
    mask_mip := ~Texture_Uses{} if resolved_mip_level_count == 1 else Texture_Uses{.Resource}
    usage := resolved_uses & mask_copy & mask_dimension & mask_mip

    format := resolved_format
    if texture_format_is_depth_stencil_component(format, texture_desc.format, loc) {
        format = texture_desc.format
    }

    resolved_range := Image_Subresource_Range {
        aspect            = aspect,
        base_mip_level    = descriptor.base_mip_level,
        mip_level_count   = resolved_mip_level_count,
        base_array_layer  = descriptor.base_array_layer,
        array_layer_count = resolved_array_layer_count,
    }

    resolved := _Texture_View_Descriptor_Impl {
        label        = descriptor.label,
        format       = format,
        dimension    = resolved_dimension,
        usage        = usage,
        public_usage = resolved_usage,
        range        = resolved_range,
        swizzle      = swizzle,
    }
    return api.texture_create_view(texture, resolved, loc)
}

/*
Releases the texture's native image as soon as possible.

The handle stays valid until `texture_release()`, matching WebGPU semantics.
Calling this more than once is harmless.

Inputs:

- `texture`: Texture whose native image is destroyed.

Note:

- Destroying `{}` is a no-op.
*/
texture_destroy :: proc(texture: Texture, loc := #caller_location) {
    // Empty handles carry no native image to destroy.
    if texture == {} {
        return
    }
    api := _device_get_device_api_impl(texture.device, loc)
    // Let the backend release native image storage early.
    api.texture_destroy(texture, loc)
}

/*
Returns the depth or array-layer count specified when creating the texture.

Inputs:

- `texture`: Texture whose depth/layer count is queried.

Returns:

- The depth for 3D textures or array-layer count for 2D textures.
*/
texture_get_depth_or_array_layers :: proc(texture: Texture, loc := #caller_location) -> u32 {
    api := _device_get_device_api_impl(texture.device, loc)
    // Query the backend-owned descriptor value.
    return api.texture_get_depth_or_array_layers(texture, loc)
}

/*
Returns the descriptor the texture was created with.

The returned `view_formats` slice is borrowed from the texture and must not be
freed. On the browser backend the label and `view_formats` are not recoverable
and come back empty.

Inputs:

- `texture`: Texture whose descriptor is queried.

Returns:

- The normalized texture descriptor.
*/
texture_get_descriptor :: proc(texture: Texture, loc := #caller_location) -> Texture_Descriptor {
    api := _device_get_device_api_impl(texture.device, loc)
    // Backend returns the descriptor captured at creation.
    return api.texture_get_descriptor(texture, loc)
}

/*
Returns the texture dimension.

Inputs:

- `texture`: Texture whose dimension is queried.

Returns:

- The texture dimension (`D1`, `D2` or `D3`).
*/
texture_get_dimension :: proc(texture: Texture, loc := #caller_location) -> Texture_Dimension {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_dimension(texture, loc)
}

/*
Returns the texture format.

Inputs:

- `texture`: Texture whose format is queried.

Returns:

- The texture's base format.
*/
texture_get_format :: proc(texture: Texture, loc := #caller_location) -> Texture_Format {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_format(texture, loc)
}

/*
Returns the height specified when creating the texture.

Inputs:

- `texture`: Texture whose height is queried.

Returns:

- The base texture height in texels.
*/
texture_get_height :: proc(texture: Texture, loc := #caller_location) -> u32 {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_height(texture, loc)
}

/*
Returns the mip level count specified when creating the texture.

Inputs:

- `texture`: Texture whose mip count is queried.

Returns:

- The number of mip levels.
*/
texture_get_mip_level_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_mip_level_count(texture, loc)
}

/*
Returns the sample count specified when creating the texture.

Inputs:

- `texture`: Texture whose sample count is queried.

Returns:

- Samples per texel.
*/
texture_get_sample_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_sample_count(texture, loc)
}

/*
Returns the size specified when creating the texture.

Inputs:

- `texture`: Texture whose size is queried.

Returns:

- Base extent of the texture.
*/
texture_get_size :: proc(texture: Texture, loc := #caller_location) -> Extent_3D {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_size(texture, loc)
}

/*
Returns the resolved binding view dimension for this texture.

If the descriptor set `texture_binding_view_dimension`, that value is returned;
otherwise it is inferred from the texture dimension and array layer count.

Inputs:

- `texture`: Texture whose binding view dimension is queried.

Returns:

- The resolved `Texture_View_Dimension`.
*/
texture_get_texture_binding_view_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_View_Dimension {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_texture_binding_view_dimension(texture, loc)
}

/*
Returns the usage flags specified when creating the texture.

Inputs:

- `texture`: Texture whose public usage set is queried.

Returns:

- Usage flags requested at creation.
*/
texture_get_usage :: proc(texture: Texture, loc := #caller_location) -> Texture_Usages {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_usage(texture, loc)
}

/*
Returns the width specified when creating the texture.

Inputs:

- `texture`: Texture whose width is queried.

Returns:

- The base texture width in texels.
*/
texture_get_width :: proc(texture: Texture, loc := #caller_location) -> u32 {
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_width(texture, loc)
}

/*
Returns the texture's debug label.

The string is owned by the texture and stays valid until the next
`texture_set_label()` or until the texture is released.

Inputs:

- `texture`: Texture whose label is queried.

Returns:

- The texture's current debug label.
*/
texture_get_label :: proc(texture: Texture, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(texture.device, loc)
    // The backend owns the label storage for the texture.
    return api.texture_get_label(texture, loc)
}

/*
Sets the texture's debug label.

The texture keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `texture`: Texture whose label is updated.
- `label`: New debug label.
*/
texture_set_label :: proc(texture: Texture, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(texture.device, loc)
    // Let the backend copy the label into texture-owned storage.
    api.texture_set_label(texture, label, loc)
}

/*
Increments the texture's reference count.

Inputs:

- `texture`: Texture receiving another reference.
*/
texture_add_ref :: proc(texture: Texture, loc := #caller_location) {
    api := _device_get_device_api_impl(texture.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.texture_add_ref(texture, loc)
}

/*
Decrements the texture's reference count, destroying it at zero.

Inputs:

- `texture`: Texture whose reference is released.
*/
texture_release :: proc(texture: Texture, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if texture == {} {
        return
    }
    api := _device_get_device_api_impl(texture.device, loc)
    // Let the backend drop its reference and free at zero.
    api.texture_release(texture, loc)
}

// -----------------------------------------------------------------------------
// @private
// -----------------------------------------------------------------------------

/*
Resolved texture descriptor with backend-internal usage and memory flags.
*/
_Texture_Descriptor_Impl :: struct {
    // Normalized public descriptor fields.
    using desc:     Texture_Descriptor,
    // Backend-internal usage set and allocation memory flags.
    internal_usage: Texture_Uses,
    memory_flags:   Memory_Flags,
}

/*
Shared texture state embedded at the start of every native texture implementation.
*/
_Texture_Impl :: struct {
    // Normalized descriptor and owning device.
    using desc_impl: _Texture_Descriptor_Impl,
    device:          Device,
    // Tracker slot and full-resource selector.
    tracker_index:   Tracker_Index,
    full_range:      Texture_Selector,
    destroyed:       bool,
    ref:             Ref_Count_Type,
}

/*
Returns the shared implementation header behind a `Texture` handle.

Inputs:

- `texture`: Non-empty texture handle.

Returns:

- The backend-specific implementation header.
*/
_texture_get_internal_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(texture != {}, "invalid texture", loc)
    api := _device_get_device_api_impl(texture.device, loc)
    return api.texture_get_internal_impl(texture, loc)
}

/*
Returns shared texture metadata when `texture` is live, or nil.

Inputs:

- `texture`: Public texture handle to resolve.

Returns:

- Shared texture header, or `nil` when the handle is stale or foreign.
*/
_texture_lookup_internal_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if texture == {} || texture.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(texture.device, loc)
    lookup := api.texture_get_internal_impl_if_valid
    // Backends without metadata parity cannot answer the safe lookup.
    if lookup == nil {
        return nil
    }
    return lookup(texture, loc)
}

/*
Returns the shared tracker index assigned to `texture`.

Inputs:

- `texture`: Texture whose tracker index is queried.

Returns:

- The resource tracker index for the texture.
*/
_texture_tracker_index :: proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> Tracker_Index {
    impl := _texture_get_internal_impl(texture, loc)
    return impl.tracker_index
}
