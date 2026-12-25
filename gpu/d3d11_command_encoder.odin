#+build windows
#+vet explicit-allocators
package gpu

import "base:runtime"
import hm "core:container/handle_map"
import "core:strings"

D3D11_Command_Encoder_Handle :: distinct hm.Handle64
D3D11_DHM_Command_Encoders   :: DHM_Resource(
    D3D11_Command_Encoder_Impl,
    D3D11_Command_Encoder_Handle,
)

D3D11_Command_Encoder_Impl :: struct {
    using base:        _Command_Encoder_Impl,
    handle:            D3D11_Command_Encoder_Handle,
    cmdbuf:            ^D3D11_Command_Buffer_Impl,
    label:             string,
    debug_group_depth: u32,
    invalid:           bool,
}

d3d11_command_encoder_get_impl :: #force_inline proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^D3D11_Command_Encoder_Impl {
    device_impl := d3d11_device_get_impl(command_encoder.device, loc)
    return get_handle_impl(&device_impl.command_encoders, command_encoder.handle, loc)
}

@(require_results)
d3d11_command_encoder_get_internal_impl :: proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^_Command_Encoder_Impl {
    return &d3d11_command_encoder_get_impl(command_encoder, loc).base
}

@(require_results)
d3d11_command_encoder_arena_allocator :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> runtime.Allocator {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    return d3d11_command_buffer_arena_allocator(impl.command_buffer, loc)
}

d3d11_command_encoder_transition_buffers :: proc(
    command_encoder: Command_Encoder,
    barriers: []Buffer_State_Transition,
    loc := #caller_location,
) {
    _ = barriers
}

enum_d3d11_encoder_mode :: enum u8 {
    None,
    Compute,
    Render,
}

@(require_results)
d3d11_encoder_check :: proc(
    impl: ^D3D11_Command_Encoder_Impl,
    mode: enum_d3d11_encoder_mode,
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

@(require_results)
d3d11_lookup_buffer :: proc(
    device: Device,
    buffer: Buffer,
    loc := #caller_location,
) -> (
    impl: ^D3D11_Buffer_Impl,
    ok: bool,
) {
    if buffer == {} {
        gpu_report_validation_error(device, "buffer is not a live buffer", loc)
        return nil, false
    }
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    impl = dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(D3D11_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        gpu_report_validation_error(device, "buffer is not a live buffer", loc)
        return nil, false
    }
    if impl.device != device {
        gpu_report_validation_error(device, "buffer belongs to another device", loc)
        return nil, false
    }
    if impl.destroyed {
        gpu_report_validation_error(device, "buffer has been destroyed", loc)
        return nil, false
    }
    return impl, true
}

@(require_results)
d3d11_lookup_texture :: proc(
    device: Device,
    texture: Texture,
    loc := #caller_location,
) -> (
    impl: ^D3D11_Texture_Impl,
    ok: bool,
) {
    if texture == {} {
        gpu_report_validation_error(device, "texture is not a live texture", loc)
        return nil, false
    }
    device_impl := d3d11_device_get_impl(texture.device, loc)
    impl = dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(D3D11_Texture_Handle, texture.handle),
    )
    if impl == nil {
        gpu_report_validation_error(device, "texture is not a live texture", loc)
        return nil, false
    }
    if impl.device != device {
        gpu_report_validation_error(device, "texture belongs to another device", loc)
        return nil, false
    }
    if impl.destroyed {
        gpu_report_validation_error(device, "texture has been destroyed", loc)
        return nil, false
    }
    return impl, true
}

@(require_results)
d3d11_lookup_query_set :: proc(
    device: Device,
    query_set: Query_Set,
    expected_type: Query_Type,
    loc := #caller_location,
    check_type := true,
) -> (
    impl: ^D3D11_Query_Set_Impl,
    ok: bool,
) {
    if query_set == {} {
        gpu_report_validation_error(device, "query set is not a live query set", loc)
        return nil, false
    }
    device_impl := d3d11_device_get_impl(query_set.device, loc)
    impl = dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(D3D11_Query_Set_Handle, query_set.handle),
    )
    if impl == nil {
        gpu_report_validation_error(device, "query set is not a live query set", loc)
        return nil, false
    }
    if impl.device != device {
        gpu_report_validation_error(device, "query set belongs to another device", loc)
        return nil, false
    }
    if impl.destroyed {
        gpu_report_validation_error(device, "query set has been destroyed", loc)
        return nil, false
    }
    if check_type && impl.type != expected_type {
        gpu_report_validation_error(device, "query set has the wrong type", loc)
        return nil, false
    }
    return impl, true
}

@(require_results)
d3d11_validate_timestamp_writes :: proc(
    device: Device,
    writes: Render_Pass_Timestamp_Writes,
    loc := #caller_location,
) -> bool {
    if writes.query_set == {} {
        gpu_report_validation_error(device, "timestamp writes require a live query set", loc)
        return false
    }
    if !device_has_feature(device, .Timestamp_Query) {
        gpu_report_validation_error(
            device,
            "timestamp writes require the [Timestamp_Query] feature",
            loc,
        )
        return false
    }
    set_impl, ok := d3d11_lookup_query_set(device, writes.query_set, .Timestamp, loc)
    if !ok {
        return false
    }
    valid := true
    if writes.beginning_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED &&
       writes.beginning_of_pass_write_index >= set_impl.count {
        gpu_report_validation_error(device, "timestamp write index is out of range", loc)
        valid = false
    }
    if writes.end_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED &&
       writes.end_of_pass_write_index >= set_impl.count {
        gpu_report_validation_error(device, "timestamp write index is out of range", loc)
        valid = false
    }
    if writes.beginning_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED &&
       writes.end_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED &&
       writes.beginning_of_pass_write_index == writes.end_of_pass_write_index {
        gpu_report_validation_error(device, "timestamp writes must use different slots", loc)
        valid = false
    }
    return valid
}

d3d11_create_command_encoder :: proc(
    device: Device,
    descriptor: Command_Encoder_Descriptor,
    loc := #caller_location,
) -> Command_Encoder {
    device_impl := d3d11_device_get_impl(device, loc)

    cb_impl, cb_handle := add_impl(&device_impl.command_buffers, D3D11_Command_Buffer_Impl {
        base = _Command_Buffer_Impl{device = device},
    })
    d3d11_command_buffer_init(cb_impl, device, device_impl.allocator, loc)
    command_buffer := new_handle(Command_Buffer, device, cb_handle)

    encoder_impl, encoder_handle := add_impl(
        &device_impl.command_encoders,
        D3D11_Command_Encoder_Impl {
            base = _Command_Encoder_Impl {
                device         = device,
                command_buffer = command_buffer,
                is_encoding    = true,
            },
            cmdbuf = cb_impl,
        },
    )
    encoder_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    return new_handle(Command_Encoder, device, encoder_handle)
}

d3d11_command_encoder_begin_compute_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Compute_Pass_Descriptor = {},
    loc := #caller_location,
) -> Compute_Pass {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .Compute, loc) {
        return d3d11_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }
    if descriptor.timestamp_writes != nil {
        if !d3d11_validate_timestamp_writes(impl.device, descriptor.timestamp_writes^, loc) {
            return d3d11_command_encoder_fail_compute_pass(impl, command_encoder, loc)
        }
    }
    timestamp_writes: Render_Pass_Timestamp_Writes
    if descriptor.timestamp_writes != nil {
        timestamp_writes = descriptor.timestamp_writes^
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Begin_Compute_Pass_Cmd, loc)
    cmd.timestamp_writes = timestamp_writes
    return d3d11_compute_pass_begin_impl(impl, command_encoder, descriptor, loc)
}

d3d11_command_encoder_begin_render_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> Render_Pass {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .Render, loc) {
        return d3d11_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }
    if !d3d11_render_pass_descriptor_validate(impl.device, descriptor, loc) {
        return d3d11_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }

    desc := _resolve_render_pass_descriptor(impl.device, descriptor, loc)

    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Begin_Render_Pass_Cmd, loc)
    cmd.color_attachments = desc.color_attachments
    cmd.depth_stencil_attachment = desc.depth_stencil_attachment
    cmd.multiview_mask = desc.multiview_mask
    cmd.timestamp_writes = desc.timestamp_writes
    cmd.occlusion_query_set = desc.occlusion_query_set
    cmd.width = desc.width
    cmd.height = desc.height

    return d3d11_render_pass_begin_impl(impl, command_encoder, desc, descriptor.label, loc)
}

// Timestamp writes are recorded as explicit commands so replay can emit them.
d3d11_command_encoder_finish :: proc(
    command_encoder: Command_Encoder,
    descriptor: Command_Buffer_Descriptor = {},
    loc := #caller_location,
) -> Command_Buffer {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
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
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
    d3d11_command_buffer_add_ref(impl.command_buffer, loc)
    return impl.command_buffer
}

d3d11_command_encoder_insert_debug_marker :: proc(
    command_encoder: Command_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = d3d11_cmdbuf_dup_string(impl.cmdbuf, marker_label)
}

d3d11_command_encoder_pop_debug_group :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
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

d3d11_command_encoder_push_debug_group :: proc(
    command_encoder: Command_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    impl.debug_group_depth += 1
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = d3d11_cmdbuf_dup_string(impl.cmdbuf, group_label)
}

d3d11_command_encoder_clear_buffer :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .None, loc) {
        return
    }
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, buffer, loc)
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
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

d3d11_command_encoder_clear_buffer_internal :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Clear_Buffer_Cmd, loc)
    cmd.dst = buffer
    cmd.offset = offset
    cmd.size = size
}

@(require_results)
d3d11_texture_copy_region_validate :: proc(
    device: Device,
    texture_impl: ^D3D11_Texture_Impl,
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
        case .Depth_Only, .Stencil_Only:
        case .All:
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

d3d11_command_encoder_clear_texture :: proc(
    command_encoder: Command_Encoder,
    texture: Texture,
    range: Image_Subresource_Range,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .None, loc) {
        return
    }
    tex_impl, ok := d3d11_lookup_texture(impl.device, texture, loc)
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
        if .Depth in texture_format_aspects_from(desc.format) &&
           .Stencil in texture_format_aspects_from(desc.format) {
            if aspect == .All {
                // Both aspects clear together.
            }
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
    if cmd.subresource_range.array_layer_count == 0 {
        cmd.subresource_range.mip_level_count = mip_count
    }
    if desc.dimension == .D3 {
        cmd.subresource_range.array_layer_count = 1
    } else {
        cmd.subresource_range.array_layer_count = layer_count
    }
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

d3d11_command_encoder_copy_buffer_to_buffer :: proc(
    command_encoder: Command_Encoder,
    src: Buffer,
    src_offset: u64,
    dst: Buffer,
    dst_offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .None, loc) {
        return
    }
    src_impl, ok := d3d11_lookup_buffer(impl.device, src, loc)
    if !ok {
        return
    }
    dst_impl, dst_ok := d3d11_lookup_buffer(impl.device, dst, loc)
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
    if cursor := src_offset % 4; cursor != 0 {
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
    if !valid {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Buffer_To_Buffer_Cmd, loc)
    cmd.src = src
    cmd.src_offset = src_offset
    cmd.dst = dst
    cmd.dst_offset = dst_offset
    cmd.size = size
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

@(require_results)
d3d11_validate_texel_buffer_info :: proc(
    device: Device,
    info: Texel_Copy_Buffer_Info,
    required_use: Buffer_Usages,
    loc := #caller_location,
) -> (
    impl: ^D3D11_Buffer_Impl,
    ok: bool,
) {
    buffer_impl, buffer_ok := d3d11_lookup_buffer(device, info.buffer, loc)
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
d3d11_copy_aspect_valid :: proc(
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
d3d11_texture_buffer_copy_validate :: proc(
    device: Device,
    texture_impl: ^D3D11_Texture_Impl,
    buffer_impl: ^D3D11_Buffer_Impl,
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
    aspects := texture_format_aspects_from(desc.format)
    aspect_ok := d3d11_copy_aspect_valid(desc.format, texture_info.aspect, loc)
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
    if .Depth in aspects || .Stencil in aspects {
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

d3d11_command_encoder_copy_buffer_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Buffer_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .None, loc) {
        return
    }
    buffer_impl, buf_ok := d3d11_validate_texel_buffer_info(impl.device, source, {.Copy_Src}, loc)
    if !buf_ok {
        return
    }
    tex_impl, tex_ok := d3d11_lookup_texture(impl.device, destination.texture, loc)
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
    if !d3d11_texture_buffer_copy_validate(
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
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

d3d11_command_encoder_copy_texture_to_buffer :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Buffer_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .None, loc) {
        return
    }
    tex_impl, tex_ok := d3d11_lookup_texture(impl.device, source.texture, loc)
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
    buffer_impl, buf_ok := d3d11_validate_texel_buffer_info(
        impl.device,
        destination,
        {.Copy_Dst},
        loc,
    )
    if !buf_ok {
        return
    }
    if !d3d11_texture_buffer_copy_validate(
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
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

d3d11_command_encoder_copy_texture_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .None, loc) {
        return
    }
    src_impl, src_ok := d3d11_lookup_texture(impl.device, source.texture, loc)
    if !src_ok {
        return
    }
    dst_impl, dst_ok := d3d11_lookup_texture(impl.device, destination.texture, loc)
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
        d3d11_copy_aspect_valid(src_impl.desc.format, source.aspect, loc),
        "copy source aspect is invalid for the format",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        d3d11_copy_aspect_valid(dst_impl.desc.format, destination.aspect, loc),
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
    if !valid {
        return
    }

    src_mip_width := max(u32(1), src_impl.desc.size.width >> source.mip_level)
    src_mip_height := max(u32(1), src_impl.desc.size.height >> source.mip_level)
    src_mip_depth := max(u32(1), src_impl.desc.size.depth_or_array_layers >> source.mip_level)
    dst_mip_width := max(u32(1), dst_impl.desc.size.width >> destination.mip_level)
    dst_mip_height := max(u32(1), dst_impl.desc.size.height >> destination.mip_level)
    dst_mip_depth := max(u32(1), dst_impl.desc.size.depth_or_array_layers >> destination.mip_level)
    block_width, block_height := texture_format_block_dimensions(src_impl.desc.format)
    if texture_format_is_compressed(src_impl.desc.format) {
        src_mip_width = (src_mip_width + block_width - 1) / block_width * block_width
        src_mip_height = (src_mip_height + block_height - 1) / block_height * block_height
        dst_mip_width = (dst_mip_width + block_width - 1) / block_width * block_width
        dst_mip_height = (dst_mip_height + block_height - 1) / block_height * block_height
    }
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
    if texture_format_is_compressed(src_impl.desc.format) {
        valid &= gpu_validate(
            impl.device,
            source.origin.x % block_width == 0 &&
            source.origin.y % block_height == 0 &&
            destination.origin.x % block_width == 0 &&
            destination.origin.y % block_height == 0,
            "compressed copy origins must be block aligned",
            loc,
        )
        valid &= gpu_validate(
            impl.device,
            copy_size.width % block_width == 0 && copy_size.height % block_height == 0,
            "compressed copy extents must be block aligned",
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
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

d3d11_command_encoder_resolve_query_set :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    query_count: u32,
    destination: Buffer,
    destination_offset: u64,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .None, loc) {
        return
    }
    set_impl, set_ok := d3d11_lookup_query_set(impl.device, query_set, .Occlusion, loc, false)
    if !set_ok {
        return
    }
    if set_impl.type != .Occlusion &&
       set_impl.type != .Timestamp &&
       set_impl.type != .Pipeline_Statistics {
        gpu_report_validation_error(impl.device, "query set type cannot be resolved", loc)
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
    buffer_impl, buf_ok := d3d11_lookup_buffer(impl.device, destination, loc)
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
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

d3d11_command_encoder_write_timestamp :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .None, loc) {
        return
    }
    set_impl, ok := d3d11_lookup_query_set(impl.device, query_set, .Timestamp, loc)
    if !ok {
        return
    }
    if query_index >= set_impl.count {
        gpu_report_validation_error(impl.device, "timestamp query index is out of range", loc)
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
    cmd.query_set = query_set
    cmd.query_index = query_index
}

d3d11_command_encoder_get_label :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> string {
    return d3d11_command_encoder_get_impl(command_encoder, loc).label
}

d3d11_command_encoder_set_label :: proc(
    command_encoder: Command_Encoder,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

d3d11_command_encoder_add_ref :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    add_ref(impl, loc)
}

d3d11_command_encoder_release :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    if command_encoder == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(command_encoder.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.command_encoders,
        unpack_handle(D3D11_Command_Encoder_Handle, command_encoder.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        impl.is_encoding = false
        if impl.command_buffer != {} {
            d3d11_command_buffer_release(impl.command_buffer, loc)
        }
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.command_encoders, impl.handle)
    }
}
