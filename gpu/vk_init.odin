#+build !js
#+vet explicit-allocators
package gpu

// Core
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Texture and buffer memory initialisation helpers for the Vulkan backend.

Commands record init actions instead of mutating resource init state while
encoding; submit applies those actions, emits repair clears into a separate
one-shot command buffer, and advances the device trackers to match.
*/

// -----------------------------------------------------------------------------
// Texture clear helpers
// -----------------------------------------------------------------------------

/*
Returns the public `Texture_Selector` naming the same subresources as a tracker
`Texture_Init_Range`.

The range uses half-open mip and layer bounds; the selector keeps the same
start and stores the counts, matching the rest of the backend's range helpers.

Inputs:

- `range`: Half-open init range to convert.

Returns:

- The equivalent count-based texture selector.
*/
vk_init_texture_selector :: #force_inline proc "contextless" (
    range: Texture_Init_Range,
) -> Texture_Selector {
    return texture_init_range_to_selector(range)
}

/*
Builds a Vulkan `vk.ImageSubresourceRange` from a texture range.

The aspect mask is resolved from `aspect` and `format` with
`vk_conv_to_image_aspect_flags`, so combined depth/stencil formats get the
requested aspect bits and color formats get the color bit. Mip and layer counts
are copied directly from `selector`; callers handle any 3D single-layer
adjustment needed by a clear command.

Inputs:

- `format`: Texture format used to resolve the aspect mask.
- `selector`: Mip and array-layer subresource range.
- `aspect`: Aspect selector for the range.

Returns:

- The Vulkan subresource range describing those mips, layers and aspects.
*/
vk_init_subresource_range :: proc(
    format: Texture_Format,
    selector: Texture_Selector,
    aspect: Texture_Aspect,
) -> vk.ImageSubresourceRange {
    // Resolve the aspect and copy the selector counts straight into the
    // Vulkan subresource range fields.
    return {
        aspectMask     = vk_conv_to_image_aspect_flags(aspect, format),
        baseMipLevel   = selector.mip_start,
        levelCount     = selector.mip_count,
        baseArrayLayer = selector.layer_start,
        layerCount     = selector.layer_count,
    }
}

/*
Copies a rectangular slice of the shared zero buffer into one image slice.

The source starts at offset zero of `zero_buffer`, whose bytes are all zero, and
is reused between row chunks. Each `vkCmdCopyBufferToImage` transfers at most
`max_rows` rows starting at the current `y`, using `buffer_row_length` as the
source row pitch and `width` as the row width. `x`, `y` and `z` select the
destination texel offset; one array layer of one mip level is written into the
transfer-destination layout.

Inputs:

- `device_impl`: Device supplying the Vulkan function table.
- `cmdbuf`: Command buffer receiving the copies.
- `zero_buffer`: Shared zero-filled transfer source.
- `texture_impl`: Destination texture and its Vulkan image.
- `aspect_mask`: Aspect of the destination image to fill.
- `mip`: Destination mip level.
- `layer`: Destination array layer; zero for 3D images.
- `x`: Destination x offset in texels.
- `z`: Destination z offset for 3D images.
- `width`: Width of each copy rectangle in texels.
- `height`: Total number of texel rows to fill.
- `max_rows`: Maximum texel rows a single copy may cover.
- `buffer_row_length`: Source row pitch in texels.
*/
@(private)
vk_init_zero_copy_slice :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: vk.CommandBuffer,
    zero_buffer: vk.Buffer,
    texture_impl: ^VK_Texture_Impl,
    aspect_mask: vk.ImageAspectFlags,
    mip, layer, x, z: u32,
    width, height, max_rows: u32,
    buffer_row_length: u32,
) {
    // Walk the slice in row batches that fit in the shared zero buffer.
    y: u32
    for y < height {
        // Cover as many remaining rows as one copy can read from the buffer.
        rows := min(height - y, max_rows)
        // Every batch starts at offset zero of the all-zero source buffer.
        region := vk.BufferImageCopy {
            bufferOffset      = 0,
            bufferRowLength   = buffer_row_length,
            // One tightly packed slice; depth is always one for this copy.
            bufferImageHeight = 0,
            imageSubresource  = vk.ImageSubresourceLayers {
                aspectMask     = aspect_mask,
                mipLevel       = mip,
                baseArrayLayer = layer,
                layerCount     = 1,
            },
            imageOffset       = vk.Offset3D {
                x = i32(x),
                y = i32(y),
                z = i32(z),
            },
            imageExtent       = vk.Extent3D {
                width  = width,
                height = rows,
                depth  = 1,
            },
        }
        // Blit the batch into the transfer-destination image.
        device_impl.fp.CmdCopyBufferToImage(
            commandBuffer  = cmdbuf,
            srcBuffer      = zero_buffer,
            dstImage       = texture_impl.vk_image,
            dstImageLayout = .TRANSFER_DST_OPTIMAL,
            // One region per row batch.
            regionCount    = 1,
            pRegions       = &region,
        )
        y += rows
    }
}

/*
Clears a compressed or multi-planar subresource range through zero-buffer
copies.

`vkCmdClearColorImage` and `vkCmdClearDepthStencilImage` cannot clear compressed
formats or individual planes of a multi-planar image, so this path copies zeros
from `vk_device_zero_buffer` into each tracked aspect of the range. The range
is walked per mip, array layer (or 3D slice) and aspect. Image dimensions are
rounded up to whole texel blocks, wide rows are split into column chunks whose
padded row fits the zero buffer, and tall chunks are split into row batches; any
failure to obtain the shared zero buffer is reported as `.Out_Of_Memory` and
returns `false` without emitting clear copies.

Inputs:

- `device_impl`: Device supplying the function table and shared zero buffer.
- `cmdbuf`: Command buffer receiving the zero-buffer copies.
- `texture_impl`: Texture to clear.
- `selector`: Mip and array-layer range to clear.
- `aspect`: Aspect selector; multi-planar formats clear every plane slot it
  selects.
- `loc`: Caller location used by helper lookups and the error report.

Returns:

- `true` when the copies were recorded, or `false` after an allocation failure.

Note:

- The caller is responsible for transitioning the affected subresources to
  `.TRANSFER_DST_OPTIMAL` before this helper records copies.
*/
@(private)
vk_init_clear_texture_via_zero_buffer :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: vk.CommandBuffer,
    texture_impl: ^VK_Texture_Impl,
    selector: Texture_Selector,
    aspect: Texture_Aspect,
    loc := #caller_location,
) -> (
    ok: bool,
) {
    // Make sure the shared zero buffer exists before recording any copy.
    zero_buffer, zero_size, zero_ok := vk_device_zero_buffer(device_impl, loc)
    if !zero_ok {
        // Allocation failure leaves the range uncleared; report it and bail out.
        gpu_report_error(
            device     = Device(device_impl),
            error_type = .Out_Of_Memory,
            message    = "failed to allocate the Vulkan zero buffer for texture clear",
            loc        = loc,
        )
        return false
    }

    // Snapshot the descriptor and classify the format once for every mip.
    desc := texture_impl.desc
    is_compressed := texture_format_is_compressed(texture_impl.format)
    is_multi_planar := texture_format_is_multi_planar(texture_impl.format)
    // Expand the aspect into the tracker's one-slot-per-plane/aspect list.
    aspects := init_tracked_aspects(texture_impl.format, aspect)

    // Compressed formats need block dimensions; other formats use 1x1 blocks.
    block_width, block_height: u32 = 1, 1
    if is_compressed {
        block_width, block_height = texture_format_block_dimensions(texture_impl.format)
    }

    // Clear each tracked aspect separately so plane views and compressed
    // blocks use the correct aspect mask and block size.
    for ai in 0 ..< aspects.count {
        // Resolve this tracker slot back to the aspect named by Vulkan calls.
        clear_aspect := init_aspect_for_slot(texture_impl.format, aspects.slots[ai])
        block_size := texture_format_block_copy_size(texture_impl.format, clear_aspect, loc)
        if block_size == 0 {
            // The aspect has no copyable block layout; skip it.
            continue
        }
        aspect_mask := vk_conv_to_image_aspect_flags(clear_aspect, texture_impl.format)

        for mip in selector.mip_start ..< selector.mip_start + selector.mip_count {
            mip_width, mip_height, slice_count: u32
            if is_multi_planar {
                // Multi-planar planes have their own subsampled extent per mip.
                plane_size, plane_ok :=
                    texture_descriptor_plane_mip_level_size(desc, mip, clear_aspect)
                if !plane_ok {
                    // The aspect does not name a plane of this image.
                    continue
                }
                mip_width = max(u32(1), plane_size.width)
                mip_height = max(u32(1), plane_size.height)
                slice_count = 1
            } else {
                // Compressed mip extents round up to whole texel blocks.
                mip_size, size_ok := texture_descriptor_mip_level_size(desc, mip)
                if !size_ok {
                    // The mip level lies outside the texture.
                    continue
                }
                mip_width = (mip_size.width + block_width - 1) / block_width * block_width
                mip_height = (mip_size.height + block_height - 1) / block_height * block_height
                mip_width = max(block_width, mip_width)
                mip_height = max(block_height, mip_height)
                // A 3D image clears each depth slice as a separate copy.
                if texture_impl.dimension == .D3 {
                    slice_count = max(u32(1), mip_size.depth_or_array_layers)
                } else {
                    slice_count = 1
                }
            }

            // Keep both extents aligned to whole blocks for the copy regions.
            width_blocks := (mip_width + block_width - 1) / block_width
            aligned_height := ((mip_height + block_height - 1) / block_height) * block_height
            if width_blocks == 0 || aligned_height == 0 {
                continue
            }

            // Keep each column chunk's padded row within the shared zero
            // buffer; wide images are split across x.
            // Block sizes divide 256, so the buffer size bounds blocks per row.
            max_row_blocks := max(u32(1), u32(zero_size / u64(block_size)))
            layer_end := selector.layer_start + selector.layer_count
            x_block: u32
            for x_block < width_blocks {
                chunk_blocks := min(max_row_blocks, width_blocks - x_block)
                chunk_width := chunk_blocks * block_width
                bytes_in_row := u64(chunk_blocks) * u64(block_size)
                // Pad the chunk row to 256 bytes so its texel pitch is a whole
                // block multiple and the row still fits the zero buffer.
                bytes_per_row := (bytes_in_row + 255) & ~u64(255)
                if bytes_per_row == 0 || bytes_per_row > zero_size {
                    // Guard against a row larger than the shared zero buffer.
                    x_block += chunk_blocks
                    continue
                }
                // One buffer row of blocks spans `block_height` texel rows, so
                // scale the block-row count into texel rows.
                max_texel_rows := u32(zero_size / bytes_per_row) * block_height
                if max_texel_rows == 0 {
                    // Defensive guard for an empty row budget.
                    x_block += chunk_blocks
                    continue
                }
                // Vulkan expresses the source row pitch in texels, not bytes.
                buffer_row_length := u32(bytes_per_row / u64(block_size)) * block_width
                x := x_block * block_width

                if texture_impl.dimension == .D3 {
                    // 3D images address each depth slice by z with layer zero.
                    for z in 0 ..< slice_count {
                        vk_init_zero_copy_slice(
                            device_impl       = device_impl,
                            cmdbuf            = cmdbuf,
                            zero_buffer       = zero_buffer,
                            texture_impl      = texture_impl,
                            aspect_mask       = aspect_mask,
                            mip               = mip,
                            layer             = 0,
                            x                 = x,
                            z                 = z,
                            width             = chunk_width,
                            height            = aligned_height,
                            max_rows          = max_texel_rows,
                            buffer_row_length = buffer_row_length,
                        )
                    }
                } else {
                    // 1D/2D images address each array layer separately.
                    for layer in selector.layer_start ..< layer_end {
                        vk_init_zero_copy_slice(
                            device_impl       = device_impl,
                            cmdbuf            = cmdbuf,
                            zero_buffer       = zero_buffer,
                            texture_impl      = texture_impl,
                            aspect_mask       = aspect_mask,
                            mip               = mip,
                            layer             = layer,
                            x                 = x,
                            z                 = 0,
                            width             = chunk_width,
                            height            = aligned_height,
                            max_rows          = max_texel_rows,
                            buffer_row_length = buffer_row_length,
                        )
                    }
                }
                x_block += chunk_blocks
            }
        }
    }

    return true
}

/*
Clears a texture subresource range whose layout is transfer-destination.

Compressed and multi-planar formats go through
`vk_init_clear_texture_via_zero_buffer` because image clear commands cannot
address them. For ordinary color formats the range is cleared to zero with
`vkCmdClearColorImage`; depth/stencil formats are cleared to zero with
`vkCmdClearDepthStencilImage`. A 3D image uses one array-layer span (`0..1`)
for the clear because depth is addressed by the mip extent rather than
`baseArrayLayer`.

Inputs:

- `device_impl`: Device supplying the Vulkan function table.
- `cmdbuf`: Command buffer receiving the clear.
- `texture_impl`: Texture to clear and its Vulkan image.
- `selector`: Mip and array-layer range to clear.
- `aspect`: Aspect selector for the clear; combined depth/stencil formats may
  name one aspect.
- `loc`: Caller location forwarded to the format and zero-buffer checks.

Returns:

- `true` when the clear was recorded, or `false` when the zero-buffer path
  failed to allocate its source buffer.

Note:

- The caller must transition the cleared subresources to
  `.TRANSFER_DST_OPTIMAL` first.
*/
@(private)
vk_init_clear_texture_range :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: vk.CommandBuffer,
    texture_impl: ^VK_Texture_Impl,
    selector: Texture_Selector,
    aspect: Texture_Aspect,
    loc := #caller_location,
) -> (
    ok: bool,
) {
    // Image clear commands cannot address compressed or multi-planar formats.
    if texture_format_is_compressed(texture_impl.format) ||
       texture_format_is_multi_planar(texture_impl.format) {
        return vk_init_clear_texture_via_zero_buffer(
            device_impl,
            cmdbuf,
            texture_impl,
            selector,
            aspect,
            loc,
        )
    }

    // Build the Vulkan subresource range from the tracker selector.
    range := vk_init_subresource_range(texture_impl.format, selector, aspect)
    if texture_impl.dimension == .D3 {
        // Clear commands clear whole 3D images; depth comes from the mip extent.
        range.baseArrayLayer = 0
        range.layerCount = 1
    }

    // Depth/stencil formats need the depth/stencil clear command and value.
    if texture_format_has_depth_aspect(texture_impl.format) ||
       texture_format_has_stencil_aspect(texture_impl.format) {
        // Depth and stencil both clear to zero; the aspect mask selects which.
        value := vk.ClearDepthStencilValue {
            depth   = 0,
            stencil = 0,
        }
        device_impl.fp.CmdClearDepthStencilImage(
            commandBuffer = cmdbuf,
            image         = texture_impl.vk_image,
            imageLayout   = .TRANSFER_DST_OPTIMAL,
            pDepthStencil = &value,
            // One range covers the requested mips and layers.
            rangeCount    = 1,
            pRanges       = &range,
        )
        return true
    }

    // Odin zero-initializes the local clear value to zero on every channel.
    value: vk.ClearColorValue
    // Clear the requested color range to zero.
    device_impl.fp.CmdClearColorImage(
        commandBuffer = cmdbuf,
        image         = texture_impl.vk_image,
        imageLayout   = .TRANSFER_DST_OPTIMAL,
        pColor        = &value,
        // One range covers the requested mips and layers.
        rangeCount    = 1,
        pRanges       = &range,
    )
    return true
}

// -----------------------------------------------------------------------------
// Init action recording
// -----------------------------------------------------------------------------

/*
Repairs a surface whose earlier discard was canceled by a later read.

The tracker transcript is first moved to `.Copy_Dst` for the overlap, which
emits the required transition, and the transition is flushed into
`cmdbuf.current_cmdbuf`. The clear is then recorded in that same buffer so the
range holds defined zeros before the reading command runs. Subsequent commands
in the recording see `.Copy_Dst` as their source state and emit their own
transition after the clear.

Inputs:

- `device_impl`: Device supplying the function table and barriers.
- `cmdbuf`: Recording command buffer whose transcript and current buffer are
  updated.
- `texture`: Texture whose discarded range is repaired.
- `range`: Half-open subresource range to clear.
- `aspect`: Aspect covered by the canceled discard.
- `loc`: Caller location used for texture lookup and barrier emission.

Returns:

- `true` when the repair clear was recorded, or `false` when it failed.
*/
@(private)
vk_init_fixup_discarded_surface :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    texture: Texture,
    range: Texture_Init_Range,
    aspect: Texture_Aspect,
    loc := #caller_location,
) -> (
    ok: bool,
) {
    // Resolve the texture and its tracker range for the repair.
    texture_impl := vk_texture_get_impl(texture, loc)
    selector := vk_init_texture_selector(range)

    // Move the transcript to COPY_DST for the overlap, emitting its transition.
    texture_tracker_set_single(
        t        = &cmdbuf.tracker.textures,
        texture  = vk_tracked_texture(texture, texture_impl),
        selector = selector,
        uses     = TEXTURE_USES_COPY_DST,
    )
    // Record that transition into the current buffer before the clear.
    vk_flush_pending_transitions(device_impl, cmdbuf, loc)

    // Clear the overlap so the later read observes defined zeros.
    return vk_init_clear_texture_range(
        device_impl,
        cmdbuf.current_cmdbuf,
        texture_impl,
        selector,
        aspect,
        loc,
    )
}

/*
Records a texture initialisation action for a command buffer.

When no texture discard is pending the action is appended directly. Otherwise
`tracker_record_init` cancels overlapping discards; if the new action is a read
(`.Needs_Initialized_Memory`), each canceled overlap is returned as a fixup and
repaired immediately in the current buffer by
`vk_init_fixup_discarded_surface`. A write (`.Implicitly_Initialized`) simply
cancels the discard, and a new discard is appended to the pending list.

Inputs:

- `cmdbuf`: Command buffer whose tracker records the action.
- `texture`: Texture the action applies to.
- `range`: Half-open subresource range affected by the action.
- `kind`: Action kind describing whether the range is written, read or
  discarded.
- `aspect`: Aspect of the texture affected by the action.
- `loc`: Caller location forwarded to repair clears.
*/
@(private)
vk_command_buffer_record_texture_init :: proc(
    cmdbuf: ^VK_Command_Buffer_Impl,
    texture: Texture,
    range: Texture_Init_Range,
    kind: Memory_Init_Kind,
    aspect: Texture_Aspect = .All,
    loc := #caller_location,
) {
    // Common case: no earlier discard overlaps this action, so append it.
    if len(cmdbuf.tracker.texture_discards) == 0 {
        tracker_record_init(&cmdbuf.tracker, texture, range, kind, aspect)
        return
    }

    // Discards are pending; track only the overlaps this action cancels.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    fixups := make([dynamic]Texture_Discard, 0, 4, ta)
    tracker_record_init(&cmdbuf.tracker, texture, range, kind, aspect, &fixups)
    if len(fixups) == 0 {
        return
    }

    // A read canceled a discard; encode the repair clears in recording order.
    device_impl := vk_device_get_impl(cmdbuf.device, loc)
    for fixup in fixups {
        _ = vk_init_fixup_discarded_surface(
            device_impl,
            cmdbuf,
            fixup.texture,
            fixup.range,
            fixup.aspect,
            loc,
        )
    }
}

/*
Queues a texture initialisation action recorded inside a render pass.

The pass buffer cannot accept repair clears while it is being recorded, so the
same cancellation logic as the command-buffer path is used but any canceled
discard overlaps are appended to `impl.pending_discard_fixups` instead of being
cleared immediately. `vk_render_pass_flush_discard_fixups` drains that list into
the transit buffer when the pass ends.

Inputs:

- `impl`: Render pass collecting queued repair clears.
- `cmdbuf`: Command buffer whose tracker records the action.
- `texture`: Texture the action applies to.
- `range`: Half-open subresource range affected by the action.
- `kind`: Action kind describing whether the range is written, read or
  discarded.
- `aspect`: Aspect of the texture affected by the action.
*/
@(private)
vk_render_pass_record_texture_init :: proc(
    impl: ^VK_Render_Pass_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    texture: Texture,
    range: Texture_Init_Range,
    kind: Memory_Init_Kind,
    aspect: Texture_Aspect = .All,
) {
    // Queue canceled discard overlaps on the pass; they are emitted into the
    // transit buffer once the pass ends.
    tracker_record_init(&cmdbuf.tracker, texture, range, kind, aspect, &impl.pending_discard_fixups)
}

/*
Emits repair clears queued by a render pass and clears its fixup list.

Each queued `Texture_Discard` is passed to `vk_init_fixup_discarded_surface` in
recording order, which updates the transcript state and records the clear into
`cmdbuf.current_cmdbuf` (the pass's transit buffer). The queue is emptied
afterwards so the pass impl can be released without retaining stale ranges.

Inputs:

- `impl`: Render pass whose `pending_discard_fixups` list is drained.
- `device_impl`: Device used to record barriers and clears.
- `cmdbuf`: Command buffer whose current buffer is the transit recording.
- `loc`: Caller location forwarded to the repair clears.
*/
@(private)
vk_render_pass_flush_discard_fixups :: proc(
    impl: ^VK_Render_Pass_Impl,
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) {
    // Encode each queued repair clear into the transit recording ahead of the pass.
    for fixup in impl.pending_discard_fixups {
        _ = vk_init_fixup_discarded_surface(
            device_impl,
            cmdbuf,
            fixup.texture,
            fixup.range,
            fixup.aspect,
            loc,
        )
    }

    // The queue has been consumed; do not retain stale ranges on the pass.
    clear(&impl.pending_discard_fixups)
}

// -----------------------------------------------------------------------------
// Submit-time application
// -----------------------------------------------------------------------------

/*
Applies a command buffer's recorded memory-initialisation actions at submit.

Texture and buffer actions are processed in recording order. Bookkeeping actions
update the per-resource init tracker directly. `.Needs_Initialized_Memory` drains
the range's undefined holes, advances the device usage tracker to `.Copy_Dst`
under `device_impl.trackers_mtx`, and encodes each needed clear or zero fill
into a lazily allocated clear command buffer. Remaining texture discards mark
their ranges undefined after the recording finishes.

The clear buffer, when created, is ended and returned for the caller to insert
before the recording's buffers; the caller computes the initial
device-to-recording barriers afterwards so they transition from the post-clear
`.Copy_Dst` state into the first recorded use. The action lists are cleared
before returning. When no clear is needed, `{}` is returned and no command buffer
is allocated.

Inputs:

- `device_impl`: Device supplying the function table, trackers and allocator.
- `cmdbuf`: Closed recording whose pending init actions are applied.
- `loc`: Caller location forwarded to allocation, lookup and barrier helpers.

Returns:

- A finished clear command buffer to prepend to the submission, or `{}` when
  all actions were bookkeeping only.

Note:

- The command buffer's `current_cmdbuf` is temporarily replaced while the clear
  buffer is recorded and restored before returning.
*/
vk_apply_pending_init_actions_at_submit :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) -> (clear_buffer: vk.CommandBuffer) {
    // Nothing recorded means there is no state to apply and no clear buffer.
    if len(cmdbuf.tracker.init_actions) == 0 &&
       len(cmdbuf.tracker.buffer_init_actions) == 0 &&
       len(cmdbuf.tracker.texture_discards) == 0 {
        return
    }

    // Transitions are temporary; the trackers copy what they need from them.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    texture_transitions: [dynamic]Texture_State_Transition
    texture_transitions.allocator = ta
    buffer_transitions: [dynamic]Buffer_State_Transition
    buffer_transitions.allocator = ta

    // Only `.Needs_Initialized_Memory` records commands; the other kinds are
    // bookkeeping on the resource. Keep the caller's current buffer so the lazy
    // clear recording can be opened on the first clear and restored afterwards.
    saved_cmdbuf := cmdbuf.current_cmdbuf

    // Opens the one-shot clear recording on first use and appends to it after.
    begin_clear_recording :: proc(
        device_impl: ^VK_Device_Impl,
        cmdbuf: ^VK_Command_Buffer_Impl,
        clear_buffer: ^vk.CommandBuffer,
        loc := #caller_location,
    ) {
        if clear_buffer^ != {} {
            return
        }
        // First clear: allocate a buffer and make it the active recording.
        clear_buffer^ = vk_command_buffer_allocate_recording(device_impl, cmdbuf, loc)
        cmdbuf.current_cmdbuf = clear_buffer^
    }

    // Replay the actions in the order they were recorded. Trackers that were
    // populated directly through the per-kind lists (rather than the record
    // helpers) have no order log, so fall back to the old texture-first order.
    has_unordered_actions :=
        len(cmdbuf.tracker.init_actions) > 0 || len(cmdbuf.tracker.buffer_init_actions) > 0
    if len(cmdbuf.tracker.init_action_order) == 0 && has_unordered_actions {
        for i in 0 ..< len(cmdbuf.tracker.init_actions) {
            append(
                &cmdbuf.tracker.init_action_order,
                Init_Action_Ref{index = u32(i)},
            )
        }
        for i in 0 ..< len(cmdbuf.tracker.buffer_init_actions) {
            append(
                &cmdbuf.tracker.init_action_order,
                Init_Action_Ref{is_buffer = true, index = u32(i)},
            )
        }
    }

    // Texture and buffer actions are applied in recording order against each
    // resource's init tracker so later holes see the effect of earlier actions.
    for action_ref in cmdbuf.tracker.init_action_order {
        if action_ref.is_buffer {
            action := cmdbuf.tracker.buffer_init_actions[action_ref.index]
            buffer_impl := vk_buffer_get_impl(action.buffer, loc)

            #partial switch action.kind {
            case .Implicitly_Initialized:
                // A write defined the byte range; update bookkeeping only.
                buffer_init_tracker_mark_initialized(
                    &buffer_impl.init,
                    action.range.start,
                    action.range.end,
                )
            case .Discarded:
                // A discard made the byte range undefined again.
                buffer_init_tracker_mark_uninitialized(
                    &buffer_impl.init,
                    action.range.start,
                    action.range.end,
                )
            case .Needs_Initialized_Memory:
                // A read needs every undefined byte hole zero-filled first.
                clear(&cmdbuf.init_buffer_ranges)
                buffer_init_tracker_drain_uninitialized(
                    t     = &buffer_impl.init,
                    start = action.range.start,
                    end   = action.range.end,
                    out   = &cmdbuf.init_buffer_ranges,
                )
                if len(cmdbuf.init_buffer_ranges) == 0 {
                    // Every byte was already initialized; no fill is needed.
                    continue
                }

                // Advance the device tracker to COPY_DST and collect the barrier
                // that orders the fills after the range's previous use.
                clear(&buffer_transitions)
                {
                    sync.guard(&device_impl.trackers_mtx)
                    device_buffer_tracker_set_single(
                        t      = &device_impl.trackers.buffers,
                        index  = buffer_impl.tracker_index,
                        buffer = action.buffer,
                        uses   = BUFFER_USES_COPY_DST,
                        out    = &buffer_transitions,
                    )
                }
                // Ensure the clear recording exists before encoding the fill barrier.
                begin_clear_recording(device_impl, cmdbuf, &clear_buffer, loc)
                if len(buffer_transitions) > 0 {
                    // Encode only when the range's previous use changed.
                    vk_encode_barriers(device_impl, cmdbuf, nil, buffer_transitions[:], loc)
                }

                for hole in cmdbuf.init_buffer_ranges {
                    // CmdFillBuffer works in 4-byte units; widen the hole to that
                    // alignment and clamp the end to the allocation size.
                    fill_start := hole.start & ~u64(3)
                    fill_end := (hole.end + 3) & ~u64(3)
                    if fill_end > u64(buffer_impl.vk_size) {
                        fill_end = u64(buffer_impl.vk_size)
                    }
                    if fill_start >= fill_end {
                        // The aligned hole lies outside the allocation.
                        continue
                    }
                    // Zero the hole in the clear buffer.
                    device_impl.fp.CmdFillBuffer(
                        commandBuffer = cmdbuf.current_cmdbuf,
                        dstBuffer     = buffer_impl.vk_buffer,
                        dstOffset     = vk.DeviceSize(fill_start),
                        size          = vk.DeviceSize(fill_end - fill_start),
                        data          = 0,
                    )
                }
                clear(&cmdbuf.init_buffer_ranges)
            }
            continue
        }

        action := cmdbuf.tracker.init_actions[action_ref.index]
        texture_impl := vk_texture_get_impl(action.texture, loc)
        // Each combined depth/stencil or multi-planar format tracks aspects
        // separately; expand the action's aspect into those tracker slots.
        aspects := init_tracked_aspects(texture_impl.format, action.aspect)

        #partial switch action.kind {
        case .Implicitly_Initialized:
            // A write defined these ranges; update bookkeeping only.
            for i in 0 ..< aspects.count {
                texture_init_tracker_mark_initialized(
                    &texture_impl.init,
                    action.range,
                    aspects.slots[i],
                )
            }
        case .Discarded:
            // A discard left the range undefined; no clear runs for it.
            for i in 0 ..< aspects.count {
                texture_init_tracker_mark_uninitialized(
                    &texture_impl.init,
                    action.range,
                    aspects.slots[i],
                )
            }
        case .Needs_Initialized_Memory:
            // A read needs every sub-range the tracker still considers
            // undefined cleared before its command buffer can execute.
            for i in 0 ..< aspects.count {
                slot := aspects.slots[i]
                clear(&cmdbuf.init_texture_ranges)
                // Drain the undefined holes for this aspect; the tracker marks
                // them initialized immediately so later actions see them.
                texture_init_tracker_drain_uninitialized(
                    &texture_impl.init,
                    action.range,
                    &cmdbuf.init_texture_ranges,
                    slot,
                )
                // Resolve the slot back to the public aspect for the clear helper.
                clear_aspect := init_aspect_for_slot(texture_impl.format, slot)

                for missing in cmdbuf.init_texture_ranges {
                    selector := vk_init_texture_selector(missing)

                    // Advance the device tracker to COPY_DST for this hole and
                    // collect the barrier that must precede its clear.
                    clear(&texture_transitions)
                    {
                        sync.guard(&device_impl.trackers_mtx)
                        device_texture_tracker_set_single(
                            t        = &device_impl.trackers.textures,
                            texture  = vk_tracked_texture(action.texture, texture_impl),
                            selector = selector,
                            uses     = TEXTURE_USES_COPY_DST,
                            out      = &texture_transitions,
                        )
                    }

                    // The transition has to land in the clear buffer, so it
                    // exists before the barrier and clear are encoded.
                    begin_clear_recording(device_impl, cmdbuf, &clear_buffer, loc)
                    if len(texture_transitions) > 0 {
                        vk_encode_barriers(device_impl, cmdbuf, texture_transitions[:], nil, loc)
                    }

                    // Record the zero clear in the clear buffer. A failed clear
                    // leaves the hole undefined so a later submit retries it.
                    if !vk_init_clear_texture_range(
                        device_impl  = device_impl,
                        cmdbuf       = cmdbuf.current_cmdbuf,
                        texture_impl = texture_impl,
                        selector     = selector,
                        aspect       = clear_aspect,
                        loc          = loc,
                    ) {
                        texture_init_tracker_mark_uninitialized(
                            &texture_impl.init,
                            missing,
                            slot,
                        )
                    }
                }
            }
        }
    }

    // Discards that were not reinitialized or overwritten inside this recording
    // leave their ranges undefined once it finishes.
    for discard in cmdbuf.tracker.texture_discards {
        texture_impl := vk_texture_get_impl(discard.texture, loc)
        // Mark every tracked aspect covered by this discard undefined.
        aspects := init_tracked_aspects(texture_impl.format, discard.aspect)
        for i in 0 ..< aspects.count {
            texture_init_tracker_mark_uninitialized(
                &texture_impl.init, discard.range, aspects.slots[i])
        }
    }

    // Close the clear recording and restore the caller's current buffer.
    if clear_buffer != {} {
        vk_check(device_impl.fp.EndCommandBuffer(clear_buffer), loc = loc)
        cmdbuf.current_cmdbuf = saved_cmdbuf
    }

    // The action lists have been consumed and must not replay on the next submit.
    clear(&cmdbuf.tracker.init_actions)
    clear(&cmdbuf.tracker.buffer_init_actions)
    clear(&cmdbuf.tracker.init_action_order)
    clear(&cmdbuf.tracker.texture_discards)
    return
}
