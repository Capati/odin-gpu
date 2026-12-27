#+vet explicit-allocators
package gpu

/*
Shared texture copy and clear validation used by the native backends.

The helpers in this file own the descriptor-level rules for texture subresource
copies, buffer/texture texel copies, texture-to-texture copies and texture
clears. Backends resolve live handles and record native commands; they delegate
the shared rules here so every backend accepts and rejects the same inputs.
*/

/*
Expands a public copy aspect against a format into the format aspects selected.

`.All` selects every aspect the format owns, while a specific selector selects
that aspect only when the format exposes it. An empty result means the aspect is
not valid for the format.

Inputs:

- `format`: Texture format to resolve the aspect against.
- `aspect`: Public aspect selector.

Returns:

- The format aspects selected by `aspect`, or an empty set when invalid.
*/
_texture_copy_aspects :: proc(format: Texture_Format, aspect: Texture_Aspect) -> Format_Aspects {
    aspects := texture_format_aspects_from(format)
    selected: Format_Aspects
    switch aspect {
    case .All:
        selected = aspects
    case .Depth_Only:
        if .Depth in aspects {
            selected = {.Depth}
        }
    case .Stencil_Only:
        if .Stencil in aspects {
            selected = {.Stencil}
        }
    case .Plane0:
        if .Plane0 in aspects {
            selected = {.Plane0}
        }
    case .Plane1:
        if .Plane1 in aspects {
            selected = {.Plane1}
        }
    case .Plane2:
        if .Plane2 in aspects {
            selected = {.Plane2}
        }
    }
    return selected
}

/*
Reports whether a buffer/texture copy aspect is valid for a format and
direction.

The aspect must select exactly one aspect of the format, and depth/stencil
formats must also support copying that aspect in the requested direction.

Inputs:

- `format`: Texture format being copied.
- `aspect`: Public aspect selector.
- `buffer_to_texture`: Direction of the copy.

Returns:

- `true` when the aspect is copyable for the format and direction.
*/
_texture_buffer_copy_aspect_valid :: proc(
    format: Texture_Format,
    aspect: Texture_Aspect,
    buffer_to_texture: bool,
) -> bool {
    selected := _texture_copy_aspects(format, aspect)
    if card(selected) != 1 {
        return false
    }
    return texture_format_depth_stencil_copy_supported(format, aspect, buffer_to_texture)
}

/*
Validates a texture copy region used by queue host writes.

The selected mip must exist, the extent must be non-zero, the origin and extent
must stay inside the mip-relative bounds, multisampled textures may copy only a
single layer, and the aspect must belong to the texture format.

Inputs:

- `device`: Device reporting validation errors.
- `texture_impl`: Texture containing the region.
- `mip_level`: Mip level selected by the copy.
- `origin`: Copy origin in texels or layers.
- `copy_size`: Copy extent.
- `aspect`: Texture aspect being copied.
- `loc`: Caller location attached to validation errors.

Returns:

- `true` when the region and aspect are valid; `false` otherwise.
*/
_texture_copy_region_validate :: proc(
    device: Device,
    texture_impl: ^_Texture_Impl,
    mip_level: u32,
    origin: Origin_3D,
    copy_size: Extent_3D,
    aspect: Texture_Aspect,
    loc := #caller_location,
) -> bool {
    desc := texture_impl.desc
    valid := true
    if mip_level >= desc.mip_level_count {
        gpu_report_validation_error(device, "copy mip level is out of range", loc)
        valid = false
    }
    if copy_size.width == 0 ||
       copy_size.height == 0 ||
       copy_size.depth_or_array_layers == 0 {
        gpu_report_validation_error(device, "copy extent must be non-zero", loc)
        valid = false
    }
    if !valid {
        return false
    }

    // Check the copy rectangle against the mip-relative dimensions.
    base_w := max(u32(1), desc.size.width >> mip_level)
    base_h := max(u32(1), desc.size.height >> mip_level)
    if origin.x > base_w ||
       origin.y > base_h ||
       copy_size.width > base_w - origin.x ||
       copy_size.height > base_h - origin.y {
        gpu_report_validation_error(device, "copy extent is out of texture bounds", loc)
        valid = false
    }

    // Check 3D depth or array-layer bounds for the copy origin and extent.
    if desc.dimension == .D3 {
        base_d := max(u32(1), desc.size.depth_or_array_layers >> mip_level)
        if origin.z > base_d || copy_size.depth_or_array_layers > base_d - origin.z {
            gpu_report_validation_error(device, "copy depth is out of texture bounds", loc)
            valid = false
        }
    } else {
        layers := desc.size.depth_or_array_layers
        if origin.z > layers || copy_size.depth_or_array_layers > layers - origin.z {
            gpu_report_validation_error(device, "copy array layer range is out of bounds", loc)
            valid = false
        }
    }

    // Multisampled textures can only copy a single layer.
    if copy_size.depth_or_array_layers > 1 && desc.sample_count > 1 {
        gpu_report_validation_error(
            device,
            "cannot copy multiple layers of a multisampled texture",
            loc,
        )
        valid = false
    }

    // The aspect must select an aspect that the format actually owns.
    if card(_texture_copy_aspects(desc.format, aspect)) == 0 {
        gpu_report_validation_error(
            device,
            "copy aspect is not valid for the texture format",
            loc,
        )
        valid = false
    }
    return valid
}

/*
Validates a buffer/texture texel copy shared by both transfer directions.

The check covers live handles on this device, copy usages, single-sampled
textures, mip bounds, aspect validity and direction support, rectangle bounds,
compressed block alignment and the linear buffer layout, including its 256-byte
row pitch rule and the buffer size needed for the described data.

Inputs:

- `device`: Device owning both resources and reporting errors.
- `texture`: Public texture handle named by the copy.
- `texture_impl`: Shared implementation header of `texture`.
- `buffer`: Public buffer handle named by the copy.
- `buffer_impl`: Shared implementation header of `buffer`.
- `texture_info`: Texture side, including mip, origin and aspect.
- `buffer_info`: Buffer side, including its layout.
- `size`: Copy extent in texels or blocks.
- `buffer_to_texture`: `true` for buffer-to-texture, `false` for the reverse.
- `loc`: Caller location reported with validation errors.

Returns:

- `true` when the copy can be recorded; `false` after reporting errors.
*/
@(require_results)
_texture_buffer_copy_validate :: proc(
    device: Device,
    texture: Texture,
    texture_impl: ^_Texture_Impl,
    buffer: Buffer,
    buffer_impl: ^_Buffer_Impl,
    texture_info: Texel_Copy_Texture_Info,
    buffer_info: Texel_Copy_Buffer_Info,
    size: Extent_3D,
    buffer_to_texture: bool,
    loc := #caller_location,
) -> bool {
    desc := texture_impl.desc
    valid := true
    valid &= gpu_validate(device, !texture_impl.destroyed, "copy texture has been destroyed", loc)
    valid &= gpu_validate(device, !buffer_impl.destroyed, "copy buffer has been destroyed", loc)
    valid &= gpu_validate(
        device,
        texture.device == device,
        "copy texture belongs to another device",
        loc,
    )
    valid &= gpu_validate(
        device,
        buffer.device == device,
        "copy buffer belongs to another device",
        loc,
    )

    // Check the directional copy usage requirements.
    if buffer_to_texture {
        valid &= gpu_validate(
            device,
            .Copy_Dst in desc.usage,
            "copy destination texture requires the [Copy_Dst] usage",
            loc,
        )
        valid &= gpu_validate(
            device,
            .Copy_Src in buffer_impl.public_usage,
            "copy source buffer requires the [Copy_Src] usage",
            loc,
        )
    } else {
        valid &= gpu_validate(
            device,
            .Copy_Src in desc.usage,
            "copy source texture requires the [Copy_Src] usage",
            loc,
        )
        valid &= gpu_validate(
            device,
            .Copy_Dst in buffer_impl.public_usage,
            "copy destination buffer requires the [Copy_Dst] usage",
            loc,
        )
    }

    valid &= gpu_validate(
        device,
        desc.sample_count == 1,
        "multisampled textures cannot be copied to or from a buffer",
        loc,
    )
    valid &= gpu_validate(
        device,
        texture_info.mip_level < desc.mip_level_count,
        "copy mip level is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        device,
        _texture_buffer_copy_aspect_valid(
            desc.format,
            texture_info.aspect,
            buffer_to_texture,
        ),
        "copy aspect is not valid for the texture format",
        loc,
    )
    if !valid {
        return false
    }

    // Compute the mip-relative dimensions and check the copy rectangle.
    mip_width := max(u32(1), desc.size.width >> texture_info.mip_level)
    mip_height := max(u32(1), desc.size.height >> texture_info.mip_level)
    mip_depth := max(u32(1), desc.size.depth_or_array_layers >> texture_info.mip_level)
    valid &= gpu_validate(
        device,
        u64(texture_info.origin.x) + u64(size.width) <= u64(mip_width) &&
        u64(texture_info.origin.y) + u64(size.height) <= u64(mip_height),
        "copy rectangle is out of bounds",
        loc,
    )
    if desc.dimension == .D3 {
        valid &= gpu_validate(
            device,
            u64(texture_info.origin.z) + u64(size.depth_or_array_layers) <= u64(mip_depth),
            "copy depth is out of bounds",
            loc,
        )
    } else {
        valid &= gpu_validate(
            device,
            u64(texture_info.origin.z) + u64(size.depth_or_array_layers) <=
            u64(desc.size.depth_or_array_layers),
            "copy layers are out of bounds",
            loc,
        )
    }

    // Derive the block layout and validate the buffer offset alignment.
    layout := buffer_info.layout
    block_width, block_height := texture_format_block_dimensions(desc.format)
    block_size := texture_format_block_copy_size(desc.format, texture_info.aspect)
    if block_size == 0 {
        gpu_report_validation_error(
            device,
            "copy aspect is not valid for the texture format",
            loc,
        )
        return false
    }
    width_blocks :=
        (u64(size.width) + u64(block_width) - 1) / u64(block_width)
    height_blocks :=
        (u64(size.height) + u64(block_height) - 1) / u64(block_height)
    layers := u64(size.depth_or_array_layers)
    bytes_in_last_row := width_blocks * u64(block_size)

    aspects := texture_format_aspects_from(desc.format)
    offset_alignment := u64(block_size)
    if .Depth in aspects || .Stencil in aspects {
        offset_alignment = max(offset_alignment, 4)
    }
    valid &= gpu_validate(
        device,
        layout.offset % offset_alignment == 0,
        "copy buffer offset is not block aligned",
        loc,
    )

    // Compressed copies must align origins and extents to whole texel blocks.
    if texture_format_is_compressed(desc.format) {
        valid &= gpu_validate(
            device,
            texture_info.origin.x % block_width == 0 &&
            texture_info.origin.y % block_height == 0 &&
            size.width % block_width == 0 &&
            size.height % block_height == 0,
            "compressed copy rectangle must be block aligned",
            loc,
        )
    }

    // Validate or derive bytesPerRow and rowsPerImage layout values.
    bytes_per_row := u64(layout.bytes_per_row)
    rows_per_image := u64(layout.rows_per_image)
    defined_pitch :=
        layout.bytes_per_row != COPY_STRIDE_UNDEFINED && layout.bytes_per_row != 0
    defined_rows :=
        layout.rows_per_image != COPY_STRIDE_UNDEFINED && layout.rows_per_image != 0
    if defined_pitch {
        valid &= gpu_validate(
            device,
            bytes_per_row % 256 == 0,
            "copy bytesPerRow must be a multiple of 256",
            loc,
        )
        valid &= gpu_validate(
            device,
            bytes_per_row >= bytes_in_last_row,
            "copy bytesPerRow is smaller than a row",
            loc,
        )
    } else {
        valid &= gpu_validate(
            device,
            height_blocks <= 1 && layers <= 1,
            "copy bytesPerRow is required for a multi-row copy",
            loc,
        )
        bytes_per_row = (bytes_in_last_row + 255) & ~u64(255)
    }
    if !defined_rows {
        valid &= gpu_validate(
            device,
            layers <= 1,
            "copy rowsPerImage is required for a multi-image copy",
            loc,
        )
        rows_per_image = height_blocks
    } else {
        valid &= gpu_validate(
            device,
            rows_per_image >= height_blocks,
            "copy rowsPerImage is smaller than the copy height",
            loc,
        )
    }

    // Sum in 128 bits so huge caller strides cannot wrap the buffer check.
    if valid {
        required := u128(layout.offset)
        if layers > 1 {
            required += u128(bytes_per_row) * u128(rows_per_image) * u128(layers - 1)
        }
        if height_blocks > 1 {
            required += u128(bytes_per_row) * u128(height_blocks - 1)
        }
        required += u128(bytes_in_last_row)
        valid &= gpu_validate(
            device,
            required <= u128(buffer_impl.visible_size),
            "copy buffer is too small for the layout",
            loc,
        )
    }

    return valid
}

/*
Validates a texture-to-texture copy shared by all native backends.

The textures must be live on this device, expose source and destination copy
usages, share sample count and copy-compatible formats, select matching valid
aspects, and keep both ranges in bounds. Depth/stencil copies must include every
aspect the format owns, multisampled and depth/stencil copies must cover the
whole subresource on both sides, compressed copies must be block aligned, and
two ranges of the same texture must not share a subresource.

Inputs:

- `device`: Device owning both textures and reporting errors.
- `source_handle`: Public source texture handle.
- `source_impl`: Shared implementation header of the source texture.
- `destination_handle`: Public destination texture handle.
- `destination_impl`: Shared implementation header of the destination texture.
- `source`: Source subresource information.
- `destination`: Destination subresource information.
- `copy_size`: Copy extent in texels or blocks.
- `loc`: Caller location attached to validation errors.

Returns:

- `true` when the copy can be recorded; `false` after reporting errors.
*/
@(require_results)
_texture_copy_texture_validate :: proc(
    device: Device,
    source_handle: Texture,
    source_impl: ^_Texture_Impl,
    destination_handle: Texture,
    destination_impl: ^_Texture_Impl,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) -> bool {
    src_desc := source_impl.desc
    dst_desc := destination_impl.desc
    valid := true
    valid &= gpu_validate(device, !source_impl.destroyed, "copy source has been destroyed", loc)
    valid &= gpu_validate(
        device,
        !destination_impl.destroyed,
        "copy destination has been destroyed",
        loc,
    )
    valid &= gpu_validate(
        device,
        source_handle.device == device,
        "copy source belongs to another device",
        loc,
    )
    valid &= gpu_validate(
        device,
        destination_handle.device == device,
        "copy destination belongs to another device",
        loc,
    )
    valid &= gpu_validate(
        device,
        .Copy_Src in src_desc.usage,
        "copy source requires the [Copy_Src] usage",
        loc,
    )
    valid &= gpu_validate(
        device,
        .Copy_Dst in dst_desc.usage,
        "copy destination requires the [Copy_Dst] usage",
        loc,
    )
    valid &= gpu_validate(
        device,
        src_desc.sample_count == dst_desc.sample_count,
        "copy textures must have the same sample count",
        loc,
    )
    valid &= gpu_validate(
        device,
        texture_format_remove_srgb_suffix(src_desc.format, loc) ==
        texture_format_remove_srgb_suffix(dst_desc.format, loc),
        "copy textures must have compatible formats",
        loc,
    )

    // Both sides must select the same valid aspect. Depth/stencil formats
    // require every aspect the format owns, and multi-planar copies are
    // single-plane.
    src_aspects := _texture_copy_aspects(src_desc.format, source.aspect)
    dst_aspects := _texture_copy_aspects(dst_desc.format, destination.aspect)
    src_aspect_ok := card(src_aspects) > 0
    dst_aspect_ok := card(dst_aspects) > 0
    if texture_format_is_depth_stencil_format(src_desc.format) {
        src_aspect_ok = src_aspects == texture_format_aspects_from(src_desc.format)
    }
    if texture_format_is_depth_stencil_format(dst_desc.format) {
        dst_aspect_ok = dst_aspects == texture_format_aspects_from(dst_desc.format)
    }
    if texture_format_is_multi_planar(src_desc.format) {
        src_aspect_ok = card(src_aspects) == 1
    }
    if texture_format_is_multi_planar(dst_desc.format) {
        dst_aspect_ok = card(dst_aspects) == 1
    }
    valid &= gpu_validate(
        device,
        src_aspect_ok,
        "copy source aspect is not valid for the texture format",
        loc,
    )
    valid &= gpu_validate(
        device,
        dst_aspect_ok,
        "copy destination aspect is not valid for the texture format",
        loc,
    )
    valid &= gpu_validate(
        device,
        source.aspect == destination.aspect && src_aspects == dst_aspects,
        "copy source and destination aspects must match",
        loc,
    )
    valid &= gpu_validate(
        device,
        copy_size.width > 0 && copy_size.height > 0 && copy_size.depth_or_array_layers > 0,
        "copy extent must be non-zero",
        loc,
    )
    valid &= gpu_validate(
        device,
        source.mip_level < src_desc.mip_level_count,
        "copy source mip level is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        device,
        destination.mip_level < dst_desc.mip_level_count,
        "copy destination mip level is out of bounds",
        loc,
    )
    if !valid {
        return false
    }

    // Compressed copies must align origins and extents to whole texel blocks.
    if texture_format_is_compressed(src_desc.format) ||
       texture_format_is_compressed(dst_desc.format) {
        block_width, block_height := texture_format_block_dimensions(src_desc.format)
        valid &= gpu_validate(
            device,
            source.origin.x % block_width == 0 &&
            source.origin.y % block_height == 0 &&
            destination.origin.x % block_width == 0 &&
            destination.origin.y % block_height == 0 &&
            copy_size.width % block_width == 0 &&
            copy_size.height % block_height == 0,
            "compressed copy rectangle must be block aligned",
            loc,
        )
    }

    // Selected mip extents are rounded up to whole blocks for compressed
    // formats so a copy can cover the physical storage of a sub-block mip.
    src_mip_width := max(u32(1), src_desc.size.width >> source.mip_level)
    src_mip_height := max(u32(1), src_desc.size.height >> source.mip_level)
    src_mip_depth :=
        max(u32(1), src_desc.size.depth_or_array_layers >> source.mip_level)
    dst_mip_width := max(u32(1), dst_desc.size.width >> destination.mip_level)
    dst_mip_height := max(u32(1), dst_desc.size.height >> destination.mip_level)
    dst_mip_depth :=
        max(u32(1), dst_desc.size.depth_or_array_layers >> destination.mip_level)
    if texture_format_is_compressed(src_desc.format) {
        block_width, block_height := texture_format_block_dimensions(src_desc.format)
        src_mip_width = (src_mip_width + block_width - 1) / block_width * block_width
        src_mip_height = (src_mip_height + block_height - 1) / block_height * block_height
        dst_mip_width = (dst_mip_width + block_width - 1) / block_width * block_width
        dst_mip_height = (dst_mip_height + block_height - 1) / block_height * block_height
    }

    // Multisampled copies must cover the whole subresource on both sides.
    if src_desc.sample_count > 1 {
        valid &= gpu_validate(
            device,
            source.origin.x == 0 &&
            source.origin.y == 0 &&
            destination.origin.x == 0 &&
            destination.origin.y == 0 &&
            copy_size.width == src_mip_width &&
            copy_size.height == src_mip_height &&
            copy_size.width == dst_mip_width &&
            copy_size.height == dst_mip_height,
            "a multisampled copy must cover the whole subresource",
            loc,
        )
    }

    // Reject overlapping source and destination subresource rectangles.
    if !_validate_copy_texture_to_texture_overlap(
        device,
        source,
        destination,
        copy_size,
        src_desc.dimension,
        loc,
    ) {
        valid = false
    }

    // Depth/stencil copies require matching whole-subresource extents.
    if texture_format_is_depth_stencil_format(src_desc.format) {
        valid &= gpu_validate(
            device,
            source.origin.x == 0 &&
            source.origin.y == 0 &&
            destination.origin.x == 0 &&
            destination.origin.y == 0 &&
            copy_size.width == src_mip_width &&
            copy_size.height == src_mip_height &&
            copy_size.width == dst_mip_width &&
            copy_size.height == dst_mip_height,
            "a depth/stencil copy must cover the whole subresource",
            loc,
        )
    }

    // Check rectangles and depth/layer ranges in 64 bits so additions cannot
    // wrap past the bounds test.
    valid &= gpu_validate(
        device,
        u64(source.origin.x) + u64(copy_size.width) <= u64(src_mip_width) &&
        u64(source.origin.y) + u64(copy_size.height) <= u64(src_mip_height),
        "copy source rectangle is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        device,
        u64(destination.origin.x) + u64(copy_size.width) <= u64(dst_mip_width) &&
        u64(destination.origin.y) + u64(copy_size.height) <= u64(dst_mip_height),
        "copy destination rectangle is out of bounds",
        loc,
    )
    if src_desc.dimension == .D3 {
        valid &= gpu_validate(
            device,
            u64(source.origin.z) + u64(copy_size.depth_or_array_layers) <= u64(src_mip_depth),
            "copy source depth is out of bounds",
            loc,
        )
    } else {
        valid &= gpu_validate(
            device,
            u64(source.origin.z) + u64(copy_size.depth_or_array_layers) <=
            u64(src_desc.size.depth_or_array_layers),
            "copy source layers are out of bounds",
            loc,
        )
    }
    if dst_desc.dimension == .D3 {
        valid &= gpu_validate(
            device,
            u64(destination.origin.z) + u64(copy_size.depth_or_array_layers) <=
            u64(dst_mip_depth),
            "copy destination depth is out of bounds",
            loc,
        )
    } else {
        valid &= gpu_validate(
            device,
            u64(destination.origin.z) + u64(copy_size.depth_or_array_layers) <=
            u64(dst_desc.size.depth_or_array_layers),
            "copy destination layers are out of bounds",
            loc,
        )
    }

    return valid
}

/*
Validates and resolves a texture clear subresource range.

Base indices must name existing mips and layers. Omitted counts resolve to all
remaining entries; 3D clears always cover one layer starting at zero. The aspect
must be `.All` or name an aspect the texture format owns.

Inputs:

- `device`: Device reporting validation errors.
- `texture_impl`: Texture whose subresources are cleared.
- `range`: Requested mip, layer and aspect range.
- `loc`: Caller location attached to validation errors.

Returns:

- The resolved mip and layer counts and whether the range is valid.
*/
@(require_results)
_texture_clear_range_validate :: proc(
    device: Device,
    texture_impl: ^_Texture_Impl,
    range: Image_Subresource_Range,
    loc := #caller_location,
) -> (
    mip_count: u32,
    layer_count: u32,
    ok: bool,
) {
    desc := texture_impl.desc
    valid := true
    if texture_impl.destroyed {
        gpu_report_validation_error(device, "clear texture has been destroyed", loc)
        return 0, 0, false
    }

    // Resolve mip counts only after validating the base index, so an
    // out-of-bounds base cannot wrap the subtraction.
    if range.base_mip_level >= desc.mip_level_count {
        gpu_report_validation_error(device, "clear texture base mip is out of range", loc)
        valid = false
    } else {
        mip_count = range.mip_level_count
        if mip_count == 0 {
            mip_count = desc.mip_level_count - range.base_mip_level
        } else if mip_count > desc.mip_level_count - range.base_mip_level {
            gpu_report_validation_error(device, "clear texture mip range is out of range", loc)
            valid = false
        }
    }

    // Resolve 3D or array-layer ranges and validate their bounds.
    if desc.dimension == .D3 {
        layer_count = 1
        if range.base_array_layer != 0 {
            gpu_report_validation_error(
                device,
                "clear texture 3D layer range must start at zero",
                loc,
            )
            valid = false
        }
        if range.array_layer_count != 0 && range.array_layer_count != 1 {
            gpu_report_validation_error(
                device,
                "clear texture 3D layer count must be one",
                loc,
            )
            valid = false
        }
    } else if range.base_array_layer >= desc.size.depth_or_array_layers {
        gpu_report_validation_error(device, "clear texture base layer is out of range", loc)
        valid = false
    } else {
        layer_count = range.array_layer_count
        if layer_count == 0 {
            layer_count = desc.size.depth_or_array_layers - range.base_array_layer
        } else if layer_count >
           desc.size.depth_or_array_layers - range.base_array_layer {
            gpu_report_validation_error(device, "clear texture layer range is out of range", loc)
            valid = false
        }
    }

    // `.All` covers every aspect; a specific selector must name an aspect the
    // format actually owns.
    aspects := texture_format_aspects_from(desc.format)
    aspect_ok := true
    switch range.aspect {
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
    if !aspect_ok {
        gpu_report_validation_error(
            device,
            "clear texture aspect is not valid for the texture format",
            loc,
        )
        valid = false
    }

    if !valid {
        return 0, 0, false
    }
    return mip_count, layer_count, true
}
