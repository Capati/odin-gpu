#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"
import gl "lib/gl"

Gles_Command_Encoder_Impl :: struct {
    using base:        _Command_Encoder_Impl,
    handle:            Gles_Command_Encoder_Handle,
    cmdbuf:            ^Gles_Command_Buffer_Impl,
    label:             string,
    debug_group_depth: u32,
    invalid:           bool,
}

@(require_results)
gles_command_encoder_get_impl :: #force_inline proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^Gles_Command_Encoder_Impl {
    device_impl := gles_device_get_impl(command_encoder.device, loc)
    return get_handle_impl(&device_impl.command_encoders, command_encoder.handle, loc)
}

@(require_results)
gles_command_encoder_get_internal_impl :: proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^_Command_Encoder_Impl {
    return &gles_command_encoder_get_impl(command_encoder, loc).base
}

@(require_results)
gles_command_encoder_arena_allocator :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> runtime.Allocator {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    return gles_command_buffer_arena_allocator(impl.command_buffer, loc)
}

gles_command_encoder_transition_buffers :: proc(
    command_encoder: Command_Encoder,
    barriers: []Buffer_State_Transition,
    loc := #caller_location,
) {
    _ = command_encoder
    _ = barriers
}

Gles_Encoder_Mode :: enum u8 {
    None,
    Compute,
    Render,
}

@(require_results)
gles_encoder_check :: proc(
    impl: ^Gles_Command_Encoder_Impl,
    mode: Gles_Encoder_Mode,
    loc := #caller_location,
) -> bool {
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return false
    }
    switch mode {
    case .None:
        if impl.is_rendering {
            gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
            return false
        }
        if impl.is_computing {
            gpu_report_validation_error(impl.device, "command encoder is computing", loc)
            return false
        }
    case .Compute:
        if impl.is_rendering {
            gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
            return false
        }
        if impl.is_computing {
            gpu_report_validation_error(impl.device, "command encoder is computing", loc)
            return false
        }
    case .Render:
        if impl.is_computing {
            gpu_report_validation_error(impl.device, "command encoder is computing", loc)
            return false
        }
        if impl.is_rendering {
            gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
            return false
        }
    }
    return true
}

gles_create_command_encoder :: proc(
    device: Device,
    descriptor: Command_Encoder_Descriptor,
    loc := #caller_location,
) -> Command_Encoder {
    device_impl := gles_device_get_impl(device, loc)

    cb_impl, cb_handle := add_impl(&device_impl.command_buffers, Gles_Command_Buffer_Impl {
        base = _Command_Buffer_Impl{device = device},
    })
    if cb_impl == nil {
        return {}
    }
    cb_impl.handle = cb_handle
    gles_command_buffer_init(cb_impl, device, device_impl.allocator, loc)
    command_buffer := new_handle(Command_Buffer, device, cb_handle)

    encoder_impl, encoder_handle := add_impl(
        &device_impl.command_encoders,
        Gles_Command_Encoder_Impl {
            base = _Command_Encoder_Impl {
                device         = device,
                command_buffer = command_buffer,
                is_encoding    = true,
            },
            cmdbuf = cb_impl,
        },
    )
    if encoder_impl == nil {
        gles_command_buffer_release(command_buffer, loc)
        return {}
    }
    encoder_impl.handle = encoder_handle
    if descriptor.label != "" {
        encoder_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Command_Encoder, device, encoder_handle)
}

gles_command_encoder_begin_compute_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Compute_Pass_Descriptor = {},
    loc := #caller_location,
) -> Compute_Pass {
    _ = descriptor
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    gpu_report_validation_error(
        impl.device,
        "compute passes are not supported by the WebGL2 backend",
        loc,
    )
    return {}
}

gles_command_encoder_begin_render_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> Render_Pass {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !gles_encoder_check(impl, .Render, loc) {
        return gles_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }
    if !gles_render_pass_descriptor_validate(impl.device, descriptor, loc) {
        return gles_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }

    desc := _resolve_render_pass_descriptor(impl.device, descriptor, loc)
    if effective_multiview := gles_render_pass_effective_multiview_mask(desc, loc);
       effective_multiview != 0 {
        desc.multiview_mask = effective_multiview
    }

    if tw, has_tw := desc.timestamp_writes.?; has_tw {
        if tw.beginning_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED {
            ts := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
            ts.query_set = tw.query_set
            ts.query_index = tw.beginning_of_pass_write_index
            gles_query_set_add_ref(tw.query_set, loc)
        }
    }

    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Begin_Render_Pass_Cmd, loc)
    cmd.color_attachments = desc.color_attachments
    cmd.depth_stencil_attachment = desc.depth_stencil_attachment
    cmd.multiview_mask = desc.multiview_mask
    cmd.timestamp_writes = desc.timestamp_writes
    cmd.occlusion_query_set = desc.occlusion_query_set
    cmd.width = desc.width
    cmd.height = desc.height

    return gles_render_pass_begin_impl(impl, command_encoder, desc, descriptor.label, loc)
}

gles_command_encoder_clear_buffer :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !gles_encoder_check(impl, .None, loc) {
        return
    }
    buffer_impl, ok := gles_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        return
    }
    if .Copy_Dst not_in buffer_impl.public_usage {
        gpu_report_validation_error(impl.device, "clear buffer requires the [Copy_Dst] usage", loc)
        return
    }
    valid := true
    if offset % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "clear buffer offset must be a multiple of 4",
            loc,
        )
        valid = false
    }
    if offset > buffer_impl.visible_size {
        gpu_report_validation_error(
            impl.device,
            "clear buffer offset exceeds the buffer size",
            loc,
        )
        valid = false
    }
    resolved_size: u64
    if valid {
        if size == WHOLE_SIZE {
            resolved_size = buffer_impl.visible_size - offset
        } else {
            resolved_size = size
            if resolved_size % 4 != 0 {
                gpu_report_validation_error(
                    impl.device,
                    "clear buffer size must be a multiple of 4",
                    loc,
                )
                valid = false
            }
            if resolved_size > buffer_impl.visible_size - offset {
                gpu_report_validation_error(
                    impl.device,
                    "clear buffer range exceeds the buffer size",
                    loc,
                )
                valid = false
            }
        }
    }
    if !valid || resolved_size == 0 {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Clear_Buffer_Cmd, loc)
    cmd.dst = buffer
    cmd.offset = offset
    cmd.size = resolved_size
    gles_buffer_add_ref(buffer, loc)
}

gles_command_encoder_clear_buffer_internal :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Clear_Buffer_Cmd, loc)
    cmd.dst = buffer
    cmd.offset = offset
    cmd.size = size
    if buffer != {} {
        gles_buffer_add_ref(buffer, loc)
    }
}

@(require_results)
gles_texture_copy_region_validate :: proc(
    device: Device,
    texture_impl: ^Gles_Texture_Impl,
    mip_level: u32,
    origin: Origin_3D,
    copy_size: Extent_3D,
    aspect: Texture_Aspect,
    loc := #caller_location,
) -> bool {
    valid := true
    desc := texture_impl.desc
    if mip_level >= desc.mip_level_count {
        gpu_report_validation_error(device, "copy mip level is out of range", loc)
        valid = false
    }
    if copy_size.width == 0 || copy_size.height == 0 || copy_size.depth_or_array_layers == 0 {
        gpu_report_validation_error(device, "copy extent must be non-zero", loc)
        valid = false
    }
    if !valid {
        return false
    }
    base_w := max(u32(1), desc.size.width >> mip_level)
    base_h := max(u32(1), desc.size.height >> mip_level)
    if origin.x > base_w ||
       origin.y > base_h ||
       copy_size.width > base_w - origin.x ||
       copy_size.height > base_h - origin.y {
        gpu_report_validation_error(device, "copy extent is out of texture bounds", loc)
        valid = false
    }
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
    if copy_size.depth_or_array_layers > 1 && desc.sample_count > 1 {
        gpu_report_validation_error(
            device,
            "cannot copy multiple layers of a multisampled texture",
            loc,
        )
        valid = false
    }
    is_ds := texture_format_is_depth_stencil_format(desc.format)
    if is_ds {
        #partial switch aspect {
        case .Depth_Only, .Stencil_Only, .All:
        case:
            gpu_report_validation_error(
                device,
                "copy aspect is invalid for a depth/stencil texture",
                loc,
            )
            valid = false
        }
    } else if aspect != .All {
        gpu_report_validation_error(device, "copy aspect must be All for a color texture", loc)
        valid = false
    }
    return valid
}

gles_command_encoder_clear_texture :: proc(
    command_encoder: Command_Encoder,
    texture: Texture,
    range: Image_Subresource_Range,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !gles_encoder_check(impl, .None, loc) {
        return
    }
    tex_impl, ok := gles_lookup_texture(impl.device, texture, loc)
    if !ok {
        return
    }
    desc := tex_impl.desc
    valid := true
    mip_count := range.mip_level_count
    if mip_count == 0 {
        mip_count = desc.mip_level_count - range.base_mip_level
    }
    mips := desc.mip_level_count
    if range.base_mip_level >= mips {
        gpu_report_validation_error(impl.device, "clear texture base mip is out of range", loc)
        valid = false
    } else if mip_count == 0 || range.base_mip_level + mip_count > mips {
        gpu_report_validation_error(impl.device, "clear texture mip range is out of range", loc)
        valid = false
    }
    layer_count: u32
    if desc.dimension == .D3 {
        if range.base_array_layer != 0 {
            gpu_report_validation_error(
                impl.device,
                "clear texture 3D layer range must start at zero",
                loc,
            )
            valid = false
        }
        layer_count = 1
        if range.array_layer_count != 0 && range.array_layer_count != 1 {
            gpu_report_validation_error(
                impl.device,
                "clear texture 3D layer count must be one",
                loc,
            )
            valid = false
        }
    } else {
        layers := desc.size.depth_or_array_layers
        layer_count = range.array_layer_count
        if layer_count == 0 {
            layer_count = layers - range.base_array_layer
        }
        if range.base_array_layer >= layers {
            gpu_report_validation_error(
                impl.device,
                "clear texture base layer is out of range",
                loc,
            )
            valid = false
        } else if layer_count == 0 || range.base_array_layer + layer_count > layers {
            gpu_report_validation_error(
                impl.device,
                "clear texture layer range is out of range",
                loc,
            )
            valid = false
        }
    }
    aspect := range.aspect
    is_ds := texture_format_is_depth_stencil_format(desc.format)
    if is_ds {
        if aspect != .Depth_Only && aspect != .Stencil_Only && aspect != .All {
            gpu_report_validation_error(impl.device, "clear texture aspect is invalid", loc)
            valid = false
        }
    } else if aspect != .All {
        gpu_report_validation_error(
            impl.device,
            "clear texture aspect must be All for a color texture",
            loc,
        )
        valid = false
    }
    if !valid {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Clear_Texture_Cmd, loc)
    cmd.dst = texture
    cmd.subresource_range = range
    cmd.subresource_range.mip_level_count = mip_count
    if desc.dimension == .D3 {
        cmd.subresource_range.array_layer_count = 1
    } else {
        cmd.subresource_range.array_layer_count = layer_count
    }
    gles_texture_add_ref(texture, loc)
}

gles_command_encoder_copy_buffer_to_buffer :: proc(
    command_encoder: Command_Encoder,
    src: Buffer,
    src_offset: u64,
    dst: Buffer,
    dst_offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !gles_encoder_check(impl, .None, loc) {
        return
    }
    src_impl, ok := gles_lookup_buffer(impl.device, src, loc)
    if !ok {
        return
    }
    dst_impl, dst_ok := gles_lookup_buffer(impl.device, dst, loc)
    if !dst_ok {
        return
    }
    valid := true
    if .Copy_Src not_in src_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "copy source buffer is missing the [Copy_Src] usage",
            loc,
        )
        valid = false
    }
    if .Copy_Dst not_in dst_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "copy destination buffer is missing the [Copy_Dst] usage",
            loc,
        )
        valid = false
    }
    if src == dst {
        gpu_report_validation_error(
            impl.device,
            "copying between a buffer and itself is not allowed",
            loc,
        )
        valid = false
    }
    if src_offset % 4 != 0 {
        gpu_report_validation_error(impl.device, "copy source offset must be a multiple of 4", loc)
        valid = false
    }
    if dst_offset % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "copy destination offset must be a multiple of 4",
            loc,
        )
        valid = false
    }
    if size % 4 != 0 {
        gpu_report_validation_error(impl.device, "copy size must be a multiple of 4", loc)
        valid = false
    }
    if src_offset > src_impl.visible_size || size > src_impl.visible_size - src_offset {
        gpu_report_validation_error(impl.device, "copy source range exceeds the buffer size", loc)
        valid = false
    }
    if dst_offset > dst_impl.visible_size || size > dst_impl.visible_size - dst_offset {
        gpu_report_validation_error(
            impl.device,
            "copy destination range exceeds the buffer size",
            loc,
        )
        valid = false
    }
    if !valid || size == 0 {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Buffer_To_Buffer_Cmd, loc)
    cmd.src = src
    cmd.src_offset = src_offset
    cmd.dst = dst
    cmd.dst_offset = dst_offset
    cmd.size = size
    gles_buffer_add_ref(src, loc)
    gles_buffer_add_ref(dst, loc)
}

@(require_results)
gles_validate_texel_buffer_info :: proc(
    device: Device,
    info: Texel_Copy_Buffer_Info,
    required_use: Buffer_Usages,
    loc := #caller_location,
) -> (
    impl: ^Gles_Buffer_Impl,
    ok: bool,
) {
    buffer_impl, buffer_ok := gles_lookup_buffer(device, info.buffer, loc)
    if !buffer_ok {
        return nil, false
    }
    if (required_use & buffer_impl.public_usage) != required_use {
        gpu_report_validation_error(device, "buffer is missing the required copy usage", loc)
        return nil, false
    }
    return buffer_impl, true
}

@(require_results)
gles_copy_aspect_valid :: proc(
    format: Texture_Format,
    aspect: Texture_Aspect,
    loc := #caller_location,
) -> bool {
    if aspect == .All {
        return true
    }
    return texture_format_aspect_specific_format(format, aspect, loc) != .Undefined
}

@(require_results)
gles_texture_buffer_copy_validate :: proc(
    device: Device,
    texture_impl: ^Gles_Texture_Impl,
    buffer_impl: ^Gles_Buffer_Impl,
    texture_info: Texel_Copy_Texture_Info,
    buffer_info: Texel_Copy_Buffer_Info,
    size: Extent_3D,
    buffer_to_texture: bool,
    loc := #caller_location,
) -> bool {
    valid := true
    desc := texture_impl.desc
    valid &= gpu_validate(device, !texture_impl.destroyed, "copy texture has been destroyed", loc)
    valid &= gpu_validate(device, !buffer_impl.destroyed, "copy buffer has been destroyed", loc)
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
    aspect_ok := gles_copy_aspect_valid(desc.format, texture_info.aspect, loc)
    if aspect_ok &&
       !texture_format_depth_stencil_copy_supported(
               desc.format,
               texture_info.aspect,
               buffer_to_texture,
           ) {
        aspect_ok = false
    }
    valid &= gpu_validate(
        device,
        aspect_ok,
        "copy aspect is not valid for the texture format",
        loc,
    )
    if !valid {
        return false
    }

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

    layout := buffer_info.layout
    block_width, block_height := texture_format_block_dimensions(desc.format)
    block_size := texture_format_block_copy_size(desc.format, texture_info.aspect)
    width_blocks := u64((size.width + block_width - 1) / block_width)
    height_blocks := u64((size.height + block_height - 1) / block_height)
    layers := u64(size.depth_or_array_layers)
    bytes_in_last_row := width_blocks * u64(block_size)

    offset_alignment := u64(block_size)
    if texture_format_is_depth_stencil_format(desc.format) {
        offset_alignment = max(offset_alignment, 4)
    }
    valid &= gpu_validate(
        device,
        layout.offset % offset_alignment == 0,
        "copy buffer offset is not block aligned",
        loc,
    )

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

    bytes_per_row := u64(layout.bytes_per_row)
    rows_per_image := u64(layout.rows_per_image)
    defined_pitch := layout.bytes_per_row != COPY_STRIDE_UNDEFINED
    defined_rows := layout.rows_per_image != COPY_STRIDE_UNDEFINED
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
        valid &= gpu_validate(
            device,
            bytes_per_row != 0 || height_blocks <= 1,
            "copy bytesPerRow is required for a multi-row copy",
            loc,
        )
    } else {
        valid &= gpu_validate(
            device,
            height_blocks <= 1,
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
    } else if rows_per_image == 0 {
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
    if valid {
        required := u64(layout.offset)
        if layers > 1 {
            required += bytes_per_row * rows_per_image * (layers - 1)
        }
        if height_blocks > 1 {
            required += bytes_per_row * (height_blocks - 1)
        }
        required += bytes_in_last_row
        valid &= gpu_validate(
            device,
            required <= buffer_impl.visible_size,
            "copy buffer is too small for the layout",
            loc,
        )
    }
    return valid
}

gles_command_encoder_copy_buffer_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Buffer_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !gles_encoder_check(impl, .None, loc) {
        return
    }
    buffer_impl, buf_ok := gles_validate_texel_buffer_info(impl.device, source, {.Copy_Src}, loc)
    if !buf_ok {
        return
    }
    tex_impl, tex_ok := gles_lookup_texture(impl.device, destination.texture, loc)
    if !tex_ok {
        return
    }
    if .Copy_Dst not_in tex_impl.desc.usage {
        gpu_report_validation_error(
            impl.device,
            "copy destination texture is missing the [Copy_Dst] usage",
            loc,
        )
        return
    }
    if !gles_texture_buffer_copy_validate(
        impl.device,
        tex_impl,
        buffer_impl,
        destination,
        source,
        copy_size,
        true,
        loc,
    ) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Buffer_To_Texture_Cmd, loc)
    cmd.src = source
    cmd.dst = destination
    cmd.size = copy_size
    gles_buffer_add_ref(source.buffer, loc)
    gles_texture_add_ref(destination.texture, loc)
}

gles_command_encoder_copy_texture_to_buffer :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Buffer_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !gles_encoder_check(impl, .None, loc) {
        return
    }
    tex_impl, tex_ok := gles_lookup_texture(impl.device, source.texture, loc)
    if !tex_ok {
        return
    }
    if .Copy_Src not_in tex_impl.desc.usage {
        gpu_report_validation_error(
            impl.device,
            "copy source texture is missing the [Copy_Src] usage",
            loc,
        )
        return
    }
    buffer_impl, buf_ok := gles_validate_texel_buffer_info(
        impl.device,
        destination,
        {.Copy_Dst},
        loc,
    )
    if !buf_ok {
        return
    }
    if !gles_texture_buffer_copy_validate(
        impl.device,
        tex_impl,
        buffer_impl,
        source,
        destination,
        copy_size,
        false,
        loc,
    ) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Texture_To_Buffer_Cmd, loc)
    cmd.src = source
    cmd.dst = destination
    cmd.size = copy_size
    gles_texture_add_ref(source.texture, loc)
    gles_buffer_add_ref(destination.buffer, loc)
}

gles_command_encoder_copy_texture_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !gles_encoder_check(impl, .None, loc) {
        return
    }
    src_impl, src_ok := gles_lookup_texture(impl.device, source.texture, loc)
    if !src_ok {
        return
    }
    dst_impl, dst_ok := gles_lookup_texture(impl.device, destination.texture, loc)
    if !dst_ok {
        return
    }
    valid := true
    valid &= gpu_validate(
        impl.device,
        .Copy_Src in src_impl.desc.usage,
        "copy source requires the [Copy_Src] usage",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        .Copy_Dst in dst_impl.desc.usage,
        "copy destination requires the [Copy_Dst] usage",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        src_impl.desc.sample_count == dst_impl.desc.sample_count,
        "copy textures must have the same sample count",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        texture_format_remove_srgb_suffix(src_impl.desc.format, loc) ==
        texture_format_remove_srgb_suffix(dst_impl.desc.format, loc),
        "copy textures must have compatible formats",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        source.aspect == destination.aspect,
        "copy source and destination aspects must match",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        gles_copy_aspect_valid(src_impl.desc.format, source.aspect, loc),
        "copy source aspect is invalid for the format",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        gles_copy_aspect_valid(dst_impl.desc.format, destination.aspect, loc),
        "copy destination aspect is invalid for the format",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        copy_size.width > 0 && copy_size.height > 0 && copy_size.depth_or_array_layers > 0,
        "copy extent must be non-zero",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        source.mip_level < src_impl.desc.mip_level_count,
        "copy source mip level is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        destination.mip_level < dst_impl.desc.mip_level_count,
        "copy destination mip level is out of bounds",
        loc,
    )
    if texture_format_is_compressed(src_impl.desc.format) ||
       texture_format_is_compressed(dst_impl.desc.format) {
        block_w, block_h := texture_format_block_dimensions(src_impl.desc.format, loc)
        valid &= gpu_validate(
            impl.device,
            source.origin.x % block_w == 0 &&
            source.origin.y % block_h == 0 &&
            destination.origin.x % block_w == 0 &&
            destination.origin.y % block_h == 0 &&
            copy_size.width % block_w == 0 &&
            copy_size.height % block_h == 0,
            "compressed texture copy rectangle must be block aligned",
            loc,
        )
    }
    if !valid {
        return
    }

    src_mip_width := max(u32(1), src_impl.desc.size.width >> source.mip_level)
    src_mip_height := max(u32(1), src_impl.desc.size.height >> source.mip_level)
    src_mip_depth := max(u32(1), src_impl.desc.size.depth_or_array_layers >> source.mip_level)
    dst_mip_width := max(u32(1), dst_impl.desc.size.width >> destination.mip_level)
    dst_mip_height := max(u32(1), dst_impl.desc.size.height >> destination.mip_level)
    dst_mip_depth := max(u32(1), dst_impl.desc.size.depth_or_array_layers >> destination.mip_level)

    if src_impl.desc.sample_count > 1 {
        valid &= gpu_validate(
            impl.device,
            source.origin.x == 0 &&
            source.origin.y == 0 &&
            destination.origin.x == 0 &&
            destination.origin.y == 0 &&
            copy_size.width == src_mip_width &&
            copy_size.height == src_mip_height,
            "a multisampled copy must cover the whole subresource",
            loc,
        )
    }
    if !_validate_copy_texture_to_texture_overlap(
        impl.device,
        source,
        destination,
        copy_size,
        src_impl.desc.dimension,
        loc,
    ) {
        valid = false
    }
    if texture_format_is_depth_stencil_format(src_impl.desc.format) {
        valid &= gpu_validate(
            impl.device,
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
    valid &= gpu_validate(
        impl.device,
        u64(source.origin.x) + u64(copy_size.width) <= u64(src_mip_width) &&
        u64(source.origin.y) + u64(copy_size.height) <= u64(src_mip_height),
        "copy source rectangle is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        u64(destination.origin.x) + u64(copy_size.width) <= u64(dst_mip_width) &&
        u64(destination.origin.y) + u64(copy_size.height) <= u64(dst_mip_height),
        "copy destination rectangle is out of bounds",
        loc,
    )
    if src_impl.desc.dimension == .D3 {
        valid &= gpu_validate(
            impl.device,
            u64(source.origin.z) + u64(copy_size.depth_or_array_layers) <= u64(src_mip_depth),
            "copy source depth is out of bounds",
            loc,
        )
    } else {
        valid &= gpu_validate(
            impl.device,
            u64(source.origin.z) + u64(copy_size.depth_or_array_layers) <=
            u64(src_impl.desc.size.depth_or_array_layers),
            "copy source layers are out of bounds",
            loc,
        )
    }
    if dst_impl.desc.dimension == .D3 {
        valid &= gpu_validate(
            impl.device,
            u64(destination.origin.z) + u64(copy_size.depth_or_array_layers) <= u64(dst_mip_depth),
            "copy destination depth is out of bounds",
            loc,
        )
    } else {
        valid &= gpu_validate(
            impl.device,
            u64(destination.origin.z) + u64(copy_size.depth_or_array_layers) <=
            u64(dst_impl.desc.size.depth_or_array_layers),
            "copy destination layers are out of bounds",
            loc,
        )
    }
    if !valid {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Texture_To_Texture_Cmd, loc)
    cmd.src = source
    cmd.dst = destination
    cmd.size = copy_size
    gles_texture_add_ref(source.texture, loc)
    gles_texture_add_ref(destination.texture, loc)
}

gles_command_encoder_resolve_query_set :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    query_count: u32,
    destination: Buffer,
    destination_offset: u64,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !gles_encoder_check(impl, .None, loc) {
        return
    }
    set_impl, set_ok := gles_lookup_query_set(impl.device, query_set, loc)
    if !set_ok {
        return
    }
    if set_impl.type != .Occlusion && set_impl.type != .Timestamp {
        gpu_report_validation_error(
            impl.device,
            "WebGL2 can only resolve occlusion and timestamp queries",
            loc,
        )
        return
    }
    if query_count == 0 {
        gpu_report_validation_error(
            impl.device,
            "query resolve count must be greater than zero",
            loc,
        )
        return
    }
    if first_query >= set_impl.count || query_count > set_impl.count - first_query {
        gpu_report_validation_error(impl.device, "query resolve range is out of range", loc)
        return
    }
    buffer_impl, buf_ok := gles_lookup_buffer(impl.device, destination, loc)
    if !buf_ok {
        return
    }
    if .Query_Resolve not_in buffer_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "query resolve buffer is missing the [Query_Resolve] usage",
            loc,
        )
        return
    }
    if destination_offset % 256 != 0 {
        gpu_report_validation_error(
            impl.device,
            "query resolve destination offset must be a multiple of 256",
            loc,
        )
        return
    }
    total := u64(query_count) * u64(set_impl.results_per_query) * 8
    if destination_offset > buffer_impl.visible_size ||
       total > buffer_impl.visible_size - destination_offset {
        gpu_report_validation_error(
            impl.device,
            "query resolve range exceeds the buffer size",
            loc,
        )
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Resolve_Query_Set_Cmd, loc)
    cmd.query_set = query_set
    cmd.start_query = first_query
    cmd.query_count = query_count
    cmd.destination = destination
    cmd.destination_offset = destination_offset
    gles_query_set_add_ref(query_set, loc)
    gles_buffer_add_ref(destination, loc)
}

gles_command_encoder_write_timestamp :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !gles_encoder_check(impl, .None, loc) {
        return
    }
    if !device_has_feature(impl.device, .Timestamp_Query_Inside_Encoders) {
        gpu_report_validation_error(
            impl.device,
            "command encoder timestamp writes require the [Timestamp_Query_Inside_Encoders] feature",
            loc,
        )
        return
    }
    set_impl, ok := gles_lookup_query_set(impl.device, query_set, loc)
    if !ok {
        return
    }
    if set_impl.type != .Timestamp {
        gpu_report_validation_error(
            impl.device,
            "timestamp writes require a timestamp query set",
            loc,
        )
        return
    }
    if query_index >= set_impl.count {
        gpu_report_validation_error(impl.device, "timestamp write index is out of range", loc)
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
    cmd.query_set = query_set
    cmd.query_index = query_index
    gles_query_set_add_ref(query_set, loc)
}

gles_command_encoder_insert_debug_marker :: proc(
    command_encoder: Command_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = gles_cmdbuf_dup_string(impl.cmdbuf, marker_label)
}

gles_command_encoder_pop_debug_group :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.invalid = true
        return
    }
    impl.debug_group_depth -= 1
    _ = command_allocator_allocate(&impl.cmdbuf.commands, Pop_Debug_Group_Cmd, loc)
}

gles_command_encoder_push_debug_group :: proc(
    command_encoder: Command_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    impl.debug_group_depth += 1
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = gles_cmdbuf_dup_string(impl.cmdbuf, group_label)
}

gles_command_encoder_finish :: proc(
    command_encoder: Command_Encoder,
    descriptor: Command_Buffer_Descriptor = {},
    loc := #caller_location,
) -> Command_Buffer {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    _ = descriptor
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return {}
    }
    if impl.is_rendering {
        gpu_report_validation_error(impl.device, "command encoder has an active render pass", loc)
        return {}
    }
    if impl.is_computing {
        gpu_report_validation_error(impl.device, "command encoder has an active compute pass", loc)
        return {}
    }
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "command encoder has an unclosed debug group",
            loc,
        )
    }
    if impl.invalid {
        gpu_report_validation_error(impl.device, "command encoder is invalid", loc)
        return {}
    }
    impl.is_encoding = false
    gles_command_buffer_add_ref(impl.command_buffer, loc)
    return impl.command_buffer
}

gles_command_encoder_get_label :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> string {
    return gles_command_encoder_get_impl(command_encoder, loc).label
}

gles_command_encoder_set_label :: proc(
    command_encoder: Command_Encoder,
    label: string,
    loc := #caller_location,
) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_command_encoder_add_ref :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    impl := gles_command_encoder_get_impl(command_encoder, loc)
    add_ref(impl, loc)
}

gles_command_encoder_release :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    if command_encoder == {} {
        return
    }
    device_impl := gles_device_get_impl(command_encoder.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.command_encoders,
        unpack_handle(Gles_Command_Encoder_Handle, command_encoder.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        impl.is_encoding = false
        if impl.command_buffer != {} {
            gles_command_buffer_release(impl.command_buffer, loc)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.command_encoders, impl.handle)
    }
}
