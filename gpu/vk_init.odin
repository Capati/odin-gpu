#+build !js
package gpu

// Core
import "core:sync"

// Vendor
import vk "vendor:vulkan"

// The public selector naming the same subresources as a tracker range.
vk_init_texture_selector :: #force_inline proc "contextless" (
    range: Texture_Init_Range,
) -> Texture_Selector {
    return texture_init_range_to_selector(range)
}

vk_init_subresource_range :: proc(
    format: Texture_Format,
    selector: Texture_Selector,
    aspect: Texture_Aspect,
) -> vk.ImageSubresourceRange {
    return {
        aspectMask     = vk_conv_to_image_aspect_flags(aspect, format),
        baseMipLevel   = selector.mip_start,
        levelCount     = selector.mip_count,
        baseArrayLayer = selector.layer_start,
        layerCount     = selector.layer_count,
    }
}

@(private)
vk_init_zero_copy_slice :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: vk.CommandBuffer,
    zero_buffer: vk.Buffer,
    texture_impl: ^VK_Texture_Impl,
    aspect_mask: vk.ImageAspectFlags,
    mip, layer, z: u32,
    width, height, max_rows: u32,
    buffer_row_length: u32,
) {
    y: u32
    for y < height {
        rows := min(height - y, max_rows)
        region := vk.BufferImageCopy {
            bufferOffset = 0,
            bufferRowLength = buffer_row_length,
            bufferImageHeight = 0,
            imageSubresource = vk.ImageSubresourceLayers {
                aspectMask     = aspect_mask,
                mipLevel       = mip,
                baseArrayLayer = layer,
                layerCount     = 1,
            },
            imageOffset = vk.Offset3D {
                x = 0,
                y = i32(y),
                z = i32(z),
            },
            imageExtent = vk.Extent3D {
                width  = width,
                height = rows,
                depth  = 1,
            },
        }
        device_impl.fp.CmdCopyBufferToImage(
            cmdbuf,
            zero_buffer,
            texture_impl.vk_image,
            .TRANSFER_DST_OPTIMAL,
            1,
            &region,
        )
        y += rows
    }
}

// Clears a compressed or multi-planar range with zero buffer copies. Image
// clear commands cannot address those formats, so without this the range would
// be marked initialized while still holding undefined memory.
@(private)
vk_init_clear_texture_via_zero_buffer :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: vk.CommandBuffer,
    texture_impl: ^VK_Texture_Impl,
    selector: Texture_Selector,
    aspect: Texture_Aspect,
    loc := #caller_location,
) {
    zero_buffer, zero_size, ok := vk_device_zero_buffer(device_impl, loc)
    if !ok {
        gpu_report_error(
            Device(device_impl),
            .Out_Of_Memory,
            "failed to allocate the Vulkan zero buffer for texture clear",
            loc,
        )
        return
    }

    desc := texture_impl.desc
    is_compressed := texture_format_is_compressed(texture_impl.format)
    is_multi_planar := texture_format_is_multi_planar(texture_impl.format)
    aspects := init_tracked_aspects(texture_impl.format, aspect)

    block_width, block_height: u32 = 1, 1
    if is_compressed {
        block_width, block_height = texture_format_block_dimensions(texture_impl.format)
    }

    for ai in 0 ..< aspects.count {
        clear_aspect := init_aspect_for_slot(texture_impl.format, aspects.slots[ai])
        block_size := texture_format_block_copy_size(texture_impl.format, clear_aspect, loc)
        if block_size == 0 {
            continue
        }
        aspect_mask := vk_conv_to_image_aspect_flags(clear_aspect, texture_impl.format)

        for mip in selector.mip_start ..< selector.mip_start + selector.mip_count {
            mip_width, mip_height, slice_count: u32
            if is_multi_planar {
                plane_size, plane_ok := texture_descriptor_plane_mip_level_size(
                    desc,
                    mip,
                    clear_aspect,
                )
                if !plane_ok {
                    continue
                }
                mip_width = max(u32(1), plane_size.width)
                mip_height = max(u32(1), plane_size.height)
                slice_count = 1
            } else {
                mip_size, size_ok := texture_descriptor_mip_level_size(desc, mip)
                if !size_ok {
                    continue
                }
                mip_width = (mip_size.width + block_width - 1) / block_width * block_width
                mip_height = (mip_size.height + block_height - 1) / block_height * block_height
                mip_width = max(block_width, mip_width)
                mip_height = max(block_height, mip_height)
                if texture_impl.dimension == .D3 {
                    slice_count = max(u32(1), mip_size.depth_or_array_layers)
                } else {
                    slice_count = 1
                }
            }

            width_blocks := (mip_width + block_width - 1) / block_width
            height_blocks := (mip_height + block_height - 1) / block_height
            aligned_width := width_blocks * block_width
            aligned_height := height_blocks * block_height
            bytes_in_row := u64(width_blocks) * u64(block_size)
            bytes_per_row := (bytes_in_row + 255) & ~u64(255)
            if bytes_per_row == 0 || bytes_per_row > zero_size {
                continue
            }
            max_texel_rows := u32(zero_size / bytes_per_row / u64(block_height)) * block_height
            if max_texel_rows == 0 {
                continue
            }
            buffer_row_length := u32(bytes_per_row / u64(block_size)) * block_width

            if texture_impl.dimension == .D3 {
                for z in 0 ..< slice_count {
                    vk_init_zero_copy_slice(
                        device_impl,
                        cmdbuf,
                        zero_buffer,
                        texture_impl,
                        aspect_mask,
                        mip,
                        0,
                        z,
                        aligned_width,
                        aligned_height,
                        max_texel_rows,
                        buffer_row_length,
                    )
                }
            } else {
                for layer in selector.layer_start ..< selector.layer_start + selector.layer_count {
                    vk_init_zero_copy_slice(
                        device_impl,
                        cmdbuf,
                        zero_buffer,
                        texture_impl,
                        aspect_mask,
                        mip,
                        layer,
                        0,
                        aligned_width,
                        aligned_height,
                        max_texel_rows,
                        buffer_row_length,
                    )
                }
            }
        }
    }
}

// Clears a range whose layout is already `TRANSFER_DST_OPTIMAL`.
@(private)
vk_init_clear_texture_range :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: vk.CommandBuffer,
    texture_impl: ^VK_Texture_Impl,
    selector: Texture_Selector,
    aspect: Texture_Aspect,
    loc := #caller_location,
) {
    if texture_format_is_compressed(texture_impl.format) ||
       texture_format_is_multi_planar(texture_impl.format) {
        vk_init_clear_texture_via_zero_buffer(
            device_impl,
            cmdbuf,
            texture_impl,
            selector,
            aspect,
            loc,
        )
        return
    }

    range := vk_init_subresource_range(texture_impl.format, selector, aspect)
    if texture_impl.dimension == .D3 {
        range.baseArrayLayer = 0
        range.layerCount = 1
    }

    if texture_format_has_depth_aspect(texture_impl.format) ||
       texture_format_has_stencil_aspect(texture_impl.format) {
        value := vk.ClearDepthStencilValue {
            depth   = 0,
            stencil = 0,
        }
        device_impl.fp.CmdClearDepthStencilImage(
            cmdbuf,
            texture_impl.vk_image,
            .TRANSFER_DST_OPTIMAL,
            &value,
            1,
            &range,
        )
        return
    }

    value: vk.ClearColorValue
    device_impl.fp.CmdClearColorImage(
        cmdbuf,
        texture_impl.vk_image,
        .TRANSFER_DST_OPTIMAL,
        &value,
        1,
        &range,
    )
}

// Emit an immediate clear for a surface whose discard was canceled by a later
// read in the same command buffer. The texture's transcript state is first moved
// to COPY_DST and the transition encoded ahead of the clear; the subsequent use
// records its own transition from COPY_DST.
@(private)
vk_init_fixup_discarded_surface :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    texture: Texture,
    range: Texture_Init_Range,
    aspect: Texture_Aspect,
    loc := #caller_location,
) {
    texture_impl := vk_texture_get_impl(texture, loc)
    selector := vk_init_texture_selector(range)
    texture_tracker_set_single(
        &cmdbuf.tracker.textures,
        vk_tracked_texture(texture, texture_impl),
        selector,
        TEXTURE_USES_COPY_DST,
    )
    vk_flush_pending_transitions(device_impl, cmdbuf, loc)
    vk_init_clear_texture_range(
        device_impl,
        cmdbuf.current_cmdbuf,
        texture_impl,
        selector,
        aspect,
        loc,
    )
}

// Record a texture init action outside a render pass and repair any earlier
// discard it overlaps by encoding the clear immediately. With no pending
// discards this is just the action append.
@(private)
vk_command_buffer_record_texture_init :: proc(
    cmdbuf: ^VK_Command_Buffer_Impl,
    texture: Texture,
    range: Texture_Init_Range,
    kind: Memory_Init_Kind,
    aspect: Texture_Aspect = .All,
    loc := #caller_location,
) {
    if len(cmdbuf.tracker.texture_discards) == 0 {
        tracker_record_init(&cmdbuf.tracker, texture, range, kind, aspect)
        return
    }
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    fixups := make([dynamic]Texture_Discard, 0, 4, ta)
    tracker_record_init(&cmdbuf.tracker, texture, range, kind, aspect, &fixups)
    if len(fixups) == 0 {
        return
    }
    device_impl := vk_device_get_impl(cmdbuf.device, loc)
    for fixup in fixups {
        vk_init_fixup_discarded_surface(
            device_impl,
            cmdbuf,
            fixup.texture,
            fixup.range,
            fixup.aspect,
            loc,
        )
    }
}

// Record a texture init action inside a render pass. Repair clears cannot be
// encoded until the pass buffer is closed, so canceled discards are queued on
// the pass for its transit buffer.
@(private)
vk_render_pass_record_texture_init :: proc(
    impl: ^VK_Render_Pass_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    texture: Texture,
    range: Texture_Init_Range,
    kind: Memory_Init_Kind,
    aspect: Texture_Aspect = .All,
    loc := #caller_location,
) {
    tracker_record_init(
        &cmdbuf.tracker,
        texture,
        range,
        kind,
        aspect,
        &impl.pending_discard_fixups,
    )
}

@(private)
vk_render_pass_flush_discard_fixups :: proc(
    impl: ^VK_Render_Pass_Impl,
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) {
    for fixup in impl.pending_discard_fixups {
        vk_init_fixup_discarded_surface(
            device_impl,
            cmdbuf,
            fixup.texture,
            fixup.range,
            fixup.aspect,
            loc,
        )
    }
    clear(&impl.pending_discard_fixups)
}

// Applies the init actions recorded by a command buffer at submit time, after
// the pending writes have flushed, and returns a one-shot clear buffer to insert
// before the recording's own buffers.
//
// Clears advance the device tracker to COPY_DST, recording the transition into
// the clear buffer ahead of each clear command. The caller computes initial
// device-to-recording barriers afterwards, so they transition from the
// post-clear state into the recording's first use instead of being overwritten
// by the clear's own temporary layout.
vk_apply_pending_init_actions_at_submit :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) -> vk.CommandBuffer {
    if len(cmdbuf.tracker.init_actions) == 0 &&
       len(cmdbuf.tracker.buffer_init_actions) == 0 &&
       len(cmdbuf.tracker.texture_discards) == 0 {
        return {}
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    texture_transitions: [dynamic]Texture_State_Transition
    texture_transitions.allocator = ta
    buffer_transitions: [dynamic]Buffer_State_Transition
    buffer_transitions.allocator = ta

    // Only the `Needs_Initialized_Memory` arm records commands. The other two are
    // bookkeeping on the resource, so a recording made purely of those — which is
    // what a render pass produces now — must not pay for a command buffer it will
    // leave empty. It is allocated on the first clear that actually needs one.
    clear_buffer: vk.CommandBuffer
    saved_cmdbuf := cmdbuf.current_cmdbuf

    begin_clear_recording :: proc(
        device_impl: ^VK_Device_Impl,
        cmdbuf: ^VK_Command_Buffer_Impl,
        clear_buffer: ^vk.CommandBuffer,
        loc := #caller_location,
    ) {
        if clear_buffer^ != {} {
            return
        }
        clear_buffer^ = vk_command_buffer_allocate_recording(device_impl, cmdbuf, loc)
        cmdbuf.current_cmdbuf = clear_buffer^
    }

    for action in cmdbuf.tracker.init_actions {
        texture_impl := vk_texture_get_impl(action.texture, loc)
        aspects := init_tracked_aspects(texture_impl.format, action.aspect)

        #partial switch action.kind {
        case .Implicitly_Initialized:
            for i in 0 ..< aspects.count {
                texture_init_tracker_mark_initialized(
                    &texture_impl.init,
                    action.range,
                    aspects.slots[i],
                )
            }
        case .Discarded:
            for i in 0 ..< aspects.count {
                texture_init_tracker_mark_uninitialized(
                    &texture_impl.init,
                    action.range,
                    aspects.slots[i],
                )
            }
        case .Needs_Initialized_Memory:
            for i in 0 ..< aspects.count {
                clear(&cmdbuf.init_texture_ranges)
                texture_init_tracker_drain_uninitialized(
                    &texture_impl.init,
                    action.range,
                    &cmdbuf.init_texture_ranges,
                    aspects.slots[i],
                )
                clear_aspect := init_aspect_for_slot(texture_impl.format, aspects.slots[i])

                for missing in cmdbuf.init_texture_ranges {
                    selector := vk_init_texture_selector(missing)

                    clear(&texture_transitions)
                    {
                        sync.guard(&device_impl.trackers_mtx)
                        device_texture_tracker_set_single(
                            &device_impl.trackers.textures,
                            vk_tracked_texture(action.texture, texture_impl),
                            selector,
                            TEXTURE_USES_COPY_DST,
                            &texture_transitions,
                        )
                    }

                    // The transition has to land in the clear buffer, so it exists
                    // before the barrier is encoded.
                    begin_clear_recording(device_impl, cmdbuf, &clear_buffer, loc)
                    if len(texture_transitions) > 0 {
                        vk_encode_barriers(device_impl, cmdbuf, texture_transitions[:], nil, loc)
                    }

                    vk_init_clear_texture_range(
                        device_impl,
                        cmdbuf.current_cmdbuf,
                        texture_impl,
                        selector,
                        clear_aspect,
                        loc,
                    )
                }
            }
        }
    }

    for action in cmdbuf.tracker.buffer_init_actions {
        buffer_impl := vk_buffer_get_impl(action.buffer, loc)

        #partial switch action.kind {
        case .Implicitly_Initialized:
            buffer_init_tracker_mark_initialized(
                &buffer_impl.init,
                action.range.start,
                action.range.end,
            )
        case .Discarded:
            buffer_init_tracker_mark_uninitialized(
                &buffer_impl.init,
                action.range.start,
                action.range.end,
            )
        case .Needs_Initialized_Memory:
            clear(&cmdbuf.init_buffer_ranges)
            buffer_init_tracker_drain_uninitialized(
                &buffer_impl.init,
                action.range.start,
                action.range.end,
                &cmdbuf.init_buffer_ranges,
            )
            if len(cmdbuf.init_buffer_ranges) == 0 {
                continue
            }

            clear(&buffer_transitions)
            {
                sync.guard(&device_impl.trackers_mtx)
                device_buffer_tracker_set_single(
                    &device_impl.trackers.buffers,
                    buffer_impl.tracker_index,
                    action.buffer,
                    BUFFER_USES_COPY_DST,
                    &buffer_transitions,
                )
            }
            begin_clear_recording(device_impl, cmdbuf, &clear_buffer, loc)
            if len(buffer_transitions) > 0 {
                vk_encode_barriers(device_impl, cmdbuf, nil, buffer_transitions[:], loc)
            }

            for hole in cmdbuf.init_buffer_ranges {
                fill_start := hole.start & ~u64(3)
                fill_end := (hole.end + 3) & ~u64(3)
                if fill_end > u64(buffer_impl.vk_size) {
                    fill_end = u64(buffer_impl.vk_size)
                }
                if fill_start >= fill_end {
                    continue
                }
                device_impl.fp.CmdFillBuffer(
                    cmdbuf.current_cmdbuf,
                    buffer_impl.vk_buffer,
                    vk.DeviceSize(fill_start),
                    vk.DeviceSize(fill_end - fill_start),
                    0,
                )
            }
            clear(&cmdbuf.init_buffer_ranges)
        }
    }

    // Discards that were not reinitialized inside this recording become
    // undefined once it finishes.
    for discard in cmdbuf.tracker.texture_discards {
        texture_impl := vk_texture_get_impl(discard.texture, loc)
        aspects := init_tracked_aspects(texture_impl.format, discard.aspect)
        for i in 0 ..< aspects.count {
            texture_init_tracker_mark_uninitialized(
                &texture_impl.init,
                discard.range,
                aspects.slots[i],
            )
        }
    }

    if clear_buffer != {} {
        vk_check(device_impl.fp.EndCommandBuffer(clear_buffer), loc = loc)
        cmdbuf.current_cmdbuf = saved_cmdbuf
    }

    clear(&cmdbuf.tracker.init_actions)
    clear(&cmdbuf.tracker.buffer_init_actions)
    clear(&cmdbuf.tracker.texture_discards)
    return clear_buffer
}
