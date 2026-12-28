#+build !js
#+vet explicit-allocators
package gpu

// Vendor
import vk "vendor:vulkan"

/*
Vulkan command-transcript execution.

This file turns recorded command structures into native Vulkan calls: render
pass begin setup (render-pass and framebuffer cache keys, clear values, query
resets and initial transitions), pending-transition flushes and the main
command transcript loop.
*/

/*
What the begin-recording helper hands back to the pass object.
*/
VK_Render_Pass_Begin_State :: struct {
    // Cached Vulkan render pass selected for the command.
    vk_render_pass:   vk.RenderPass,
    // Cached framebuffer matching the command's attachments.
    vk_framebuffer:   vk.Framebuffer,
    // Swapchain textures touched by the pass that need present tracking.
    present_textures: [MAX_ATTACHMENT_COUNT]Texture,
    // Number of valid entries in `present_textures`.
    present_count:    u32,
}

/*
Converts a color clear to the union arm matching the attachment's sample type.

Integer formats read the union's int32/uint32 arm, floating-point formats the
float32 arm. Putting float bits into an integer attachment would clear it to
the bit pattern of the float instead of the requested value.

Inputs:

- `format`: Texture format of the attachment being cleared.
- `color`: Public color clear value.

Returns:

- A Vulkan clear value with the correctly typed arm populated.
*/
@(private)
vk_clear_color_value :: proc(format: Texture_Format, color: Color) -> vk.ClearValue {
    sample_type := texture_format_sample_type(format, .All, nil)
    #partial switch sample_type {
    case .Uint:
        // Unsigned integer attachments use the uint32 arm.
        return {
            color = {
                uint32 = {u32(color.r), u32(color.g), u32(color.b), u32(color.a)},
            },
        }
    case .Sint:
        // Signed integer attachments use the int32 arm.
        return {
            color = {
                int32 = {i32(color.r), i32(color.g), i32(color.b), i32(color.a)},
            },
        }
    }
    // Floating-point, depth-only clear values use the float32 arm.
    return {
        color = {
            float32 = {f32(color.r), f32(color.g), f32(color.b), f32(color.a)},
        },
    }
}

/*
Records the native Vulkan commands that begin a render pass.

Builds the render-pass cache key and framebuffer attachment query from every
color, resolve and depth-stencil attachment, creates/reuses the cached render
pass and framebuffer, emits query resets and pre-pass transitions, then calls
`CmdBeginRenderPass` with default dynamic state.

Inputs:

- `device`: Public device that owns the command buffer.
- `cmdbuf`: Core command-buffer implementation being recorded into.
- `rpass`: Recorded render-pass begin descriptor.
- `state`: Receives the selected render pass, framebuffer and swapchain
  textures for the pass object.

Note:

- All attachments must agree on sample count and resolve targets must be
  single-sampled and match the framebuffer dimensions.
- Query slots used by the pass are reset before the pass begins because resets
  cannot be recorded inside a render pass.
- Pending transitions computed at `render_pass_end` are encoded just before the
  pass starts.
*/
vk_render_pass_begin_record :: proc(
    device: Device,
    cmdbuf: ^VK_Command_Buffer_Impl,
    rpass: ^Begin_Render_Pass_Cmd,
    state: ^VK_Render_Pass_Begin_State,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(device, loc)

    rp_key: VK_Render_Pass_Key
    fb_query: VK_Framebuffer_Cache
    // Multiview mask is part of the render-pass cache key only when present.
    if mask, has_multiview := rpass.multiview_mask.?; has_multiview {
        rp_key.multiview_mask = mask
    }

    vk_clear_values: [dynamic; MAX_ATTACHMENT_COUNT]vk.ClearValue
    present_textures: [dynamic; MAX_ATTACHMENT_COUNT]Texture

    // Iterate over a slice to avoid the dynamic-array range snapshot path,
    // which records the disabled `assert` call with `-disable-assert`
    // (odin-lang/Odin#8798).
    for &color, i in rpass.color_attachments[:] {
        assert(color.view != {}, "Invalid color attachment view", rpass.loc)

        view_impl := vk_texture_view_get_impl(color.view, rpass.loc)
        texture_impl := vk_texture_get_impl(view_impl.texture, rpass.loc)

        // Swapchain attachments must be tracked so the pass can present them.
        if texture_impl.is_swapchain {
            append(&present_textures, view_impl.texture)
        }

        // All attachments in a render pass must share a sample count.
        assert(
            i == 0 || rp_key.sample_count == texture_impl.sample_count,
            "All color attachments must have the same sample count",
            rpass.loc,
        )
        rp_key.sample_count = texture_impl.sample_count

        // A swapchain image must be left ready for presentation, and the render
        // pass is the only place that knows the pass has ended, so it performs
        // the transition itself.
        color_final_layout: vk.ImageLayout = .COLOR_ATTACHMENT_OPTIMAL

        // Record this color attachment in the render-pass cache key.
        rp_key.colors[i].base = {
            format       = texture_impl.vk_image_format,
            layout       = .COLOR_ATTACHMENT_OPTIMAL,
            final_layout = color_final_layout,
            load_op      = color.ops.load,
            store_op     = color.ops.store,
        }

        // Clear values mirror attachment order, including resolve entries below.
        append(&vk_clear_values, vk_clear_color_value(texture_impl.format, color.ops.clear_value))

        vk_framebuffer_query_add_attachment(&fb_query, color.view, view_impl.vk_image_view)

        // A resolve target adds a second attachment description and view.
        has_resolve := color.resolve_target != {}
        if has_resolve {
            resolve_view_impl := vk_texture_view_get_impl(color.resolve_target, rpass.loc)
            resolve_texture_impl := vk_texture_get_impl(resolve_view_impl.texture, rpass.loc)

            resolve_width := max(
                u32(1),
                u32(resolve_texture_impl.vk_extent.width) >> resolve_view_impl.selector.mip_start,
            )
            resolve_height := max(
                u32(1),
                u32(resolve_texture_impl.vk_extent.height) >> resolve_view_impl.selector.mip_start,
            )

            // Resolve targets must match the pass extent and be single-sampled.
            assert(
                resolve_width == rpass.width && resolve_height == rpass.height,
                "Resolve target must match framebuffer dimensions",
                rpass.loc,
            )
            assert(
                resolve_texture_impl.vk_samples == {._1},
                "Resolve target must be single-sampled",
                rpass.loc,
            )

            // A swapchain resolve target is also a presented texture.
            if resolve_texture_impl.is_swapchain {
                append(&present_textures, resolve_view_impl.texture)
            }

            // A resolve target is always written by the resolve and stored
            // afterwards, regardless of the color attachment's own ops.
            rp_key.colors[i].resolve = {
                format       = resolve_texture_impl.vk_image_format,
                layout       = .COLOR_ATTACHMENT_OPTIMAL,
                final_layout = .COLOR_ATTACHMENT_OPTIMAL,
                load_op      = .Clear,
                store_op     = .Store,
            }

            // Dummy clear value to match 1:1
            append(&vk_clear_values, vk.ClearValue{})

            vk_framebuffer_query_add_attachment(
                &fb_query,
                color.resolve_target,
                resolve_view_impl.vk_image_view,
            )
        }
    }

    // Depth-stencil attachment
    has_depth: bool
    has_stencil: bool
    depth_clear: vk.ClearValue

    if ds, has_ds := rpass.depth_stencil_attachment.?; has_ds {
        assert(ds.view != {}, "Invalid depth attachment view", rpass.loc)

        ds_view_impl := vk_texture_view_get_impl(ds.view, rpass.loc)
        ds_texture_impl := vk_texture_get_impl(ds_view_impl.texture, rpass.loc)
        has_depth = texture_format_has_depth_aspect(ds_texture_impl.format)
        has_stencil = texture_format_has_stencil_aspect(ds_texture_impl.format)

        depth_read_only := ds.depth_read_only
        stencil_read_only := ds.stencil_read_only

        aspect_mask: vk.ImageAspectFlags
        if has_depth {aspect_mask += {.DEPTH}}
        if has_stencil {aspect_mask += {.STENCIL}}

        // Pick the attachment layout from the read-only aspect flags.
        ds_layout: vk.ImageLayout
        switch {
        case depth_read_only && stencil_read_only:
            ds_layout = .DEPTH_STENCIL_READ_ONLY_OPTIMAL
        case depth_read_only:
            ds_layout = .DEPTH_READ_ONLY_STENCIL_ATTACHMENT_OPTIMAL
        case stencil_read_only:
            ds_layout = .DEPTH_ATTACHMENT_STENCIL_READ_ONLY_OPTIMAL
        case:
            ds_layout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL
        }

        if ds_texture_impl.is_swapchain {
            append(&present_textures, ds_view_impl.texture)
        }

        // Read-only aspects load and discard; writable aspects honor the attachment ops.
        depth_load_op := Load_Op.Dont_Care
        depth_store_op := Store_Op.Discard
        stencil_load_op := Load_Op.Dont_Care
        stencil_store_op := Store_Op.Discard

        if has_depth {
            depth_load_op = depth_read_only ? .Load : ds.depth_ops.load
            depth_store_op = depth_read_only ? .Discard : ds.depth_ops.store
        }
        if has_stencil {
            stencil_load_op = stencil_read_only ? .Load : ds.stencil_ops.load
            stencil_store_op = stencil_read_only ? .Discard : ds.stencil_ops.store
        }

        rp_key.depth_stencil = {
            base = {
                format       = ds_texture_impl.vk_image_format,
                layout       = ds_layout,
                final_layout = ds_layout,
                load_op      = depth_load_op,
                store_op     = depth_store_op,
            },
            stencil_load_op = stencil_load_op,
            stencil_store_op = stencil_store_op,
        }
        rp_key.depth_read_only = depth_read_only
        rp_key.stencil_read_only = stencil_read_only

        // If there are no color attachments, the sample count has to come from
        // the DS attachment.
        if len(rpass.color_attachments) == 0 {
            // Depth-stencil is the only attachment; adopt its sample count.
            rp_key.sample_count = ds_texture_impl.sample_count
        } else {
            assert(
                rp_key.sample_count == ds_texture_impl.sample_count,
                "Depth-stencil attachment sample count must match color attachments",
                rpass.loc,
            )
        }

        depth_clear.depthStencil = {
            depth   = has_depth && !ds.depth_read_only ? ds.depth_ops.clear_value : 0.0,
            stencil = has_stencil && !ds.stencil_read_only ? ds.stencil_ops.clear_value : 0,
        }
        append(&vk_clear_values, depth_clear)

        vk_framebuffer_query_add_attachment(&fb_query, ds.view, ds_view_impl.vk_image_view)
    }

    // Reuse or create the cached render pass matching the attachment key.
    vk_render_pass := vk_render_pass_cache_get_or_create(device_impl, &rp_key, rpass.loc)

    // Reuse or create the framebuffer for the attachment views and extent.
    vk_framebuffer_query_set_extent(&fb_query, rpass.width, rpass.height)

    vk_framebuffer := vk_framebuffer_cache_get_or_create(
        device_impl,
        cmdbuf,
        &fb_query,
        vk_render_pass,
        rpass.width,
        rpass.height,
        rpass.loc,
    )

    begin_info := vk.RenderPassBeginInfo {
        sType = .RENDER_PASS_BEGIN_INFO,
        renderPass = vk_render_pass,
        framebuffer = vk_framebuffer,
        renderArea = {offset = {0, 0}, extent = {rpass.width, rpass.height}},
        clearValueCount = u32(len(vk_clear_values)),
        pClearValues = raw_data(vk_clear_values[:]),
    }

    // Queries a pass uses have to be reset before it begins, and a reset cannot
    // be recorded inside a pass. The commands are all finalized by now, so scan
    // them once (stopping at the pass end) and reset each run of used slots.
    query_uses := &cmdbuf.scan_query_uses
    clear(query_uses)

    scan := cmdbuf.commands.iterator
    SCAN: for curr in array_iterate_by_ptr(&scan) {
        #partial switch &cmd in curr {
        case Write_Timestamp_Cmd:
            vk_query_use_append(query_uses, cmd.query_set, cmd.query_index)

        case Begin_Occlusion_Query_Cmd:
            vk_query_use_append(query_uses, rpass.occlusion_query_set, cmd.query_index)

        case Begin_Pipeline_Statistics_Query_Cmd:
            vk_query_use_append(query_uses, cmd.query_set, cmd.query_index)

        case Render_Pass_End_Cmd:
            break SCAN
        }
    }

    // Descriptor timestamp writes reset their own slots in the transit/pass
    // buffers right before each write, so they must not be reset here: this
    // buffer runs after transit and would wipe the beginning timestamp.
    vk_encode_query_resets(device_impl, cmdbuf.current_cmdbuf, query_uses^[:], rpass.loc)

    // Emit transitions computed at `render_pass_end` before recording the pass.
    // They cover its full usage scope and transition resources from the state
    // left by previous scopes to the state required by this pass.
    vk_encode_barriers(
        device_impl,
        cmdbuf,
        rpass.texture_transitions,
        rpass.buffer_transitions,
        rpass.loc,
    )

    device_impl.fp.CmdBeginRenderPass(cmdbuf.current_cmdbuf, &begin_info, .INLINE)

    // Call default commands for the dynamic state
    device_impl.fp.CmdSetStencilReference(cmdbuf.current_cmdbuf, {.FRONT, .BACK}, 0)
    device_impl.fp.CmdSetBlendConstants(cmdbuf.current_cmdbuf, &{0.0, 0.0, 0.0, 0.0})
    device_impl.fp.CmdSetViewport(cmdbuf.current_cmdbuf, 0, 1, &vk.Viewport {
            x        = 0.0,
            y        = f32(rpass.height),
            width    = f32(rpass.width),
            height   = -f32(rpass.height),
            minDepth = 0.0,
            maxDepth = 1.0,
        })
    device_impl.fp.CmdSetScissor(cmdbuf.current_cmdbuf, 0, 1, &vk.Rect2D {
            offset = {0, 0},
            extent = {rpass.width, rpass.height},
        })

    // Export the selected pass objects and presented textures to the pass state.
    state.vk_render_pass = vk_render_pass
    state.vk_framebuffer = vk_framebuffer
    state.present_count = u32(len(present_textures))
    for texture, i in present_textures {
        state.present_textures[i] = texture
    }
}

/*
Encode the transitions a scope fold left pending, then clear them.

Used by immediate verbs that need their barriers before their own command.

Inputs:

- `device_impl`: Vulkan device implementation used to encode barriers.
- `cmdbuf`: Command-buffer implementation holding pending tracker transitions.
*/
vk_flush_pending_transitions :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) {
    buffer_transitions := cmdbuf.tracker.buffers.temp[:]
    texture_transitions := cmdbuf.tracker.textures.temp[:]
    // Nothing pending means no barrier command is needed.
    if len(buffer_transitions) == 0 && len(texture_transitions) == 0 {
        return
    }

    // Encode both transition lists and then drop them from the tracker.
    vk_encode_barriers(device_impl, cmdbuf, texture_transitions, buffer_transitions, loc)

    buffer_tracker_clear_pending(&cmdbuf.tracker.buffers)
    texture_tracker_clear_pending(&cmdbuf.tracker.textures)
}

/*
Issue every command recorded since the last call, in order.

This is what makes recording immediate: verbs call it as they go instead of
leaving a transcript for submit.

Inputs:

- `device`: Public device that owns the command buffer.
- `cmdbuf`: Core command-buffer implementation to execute.
*/
vk_execute_pending :: proc(
    device: Device,
    cmdbuf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) {
    // The transcript interpreter is the single execution path.
    vk_record_commands_run(device, cmdbuf, loc)
}

/*
Walks the recorded command transcript and issues native Vulkan commands.

Maintains per-pass compute state (pipeline layout, bind-group slots and active
query), translates each recorded command to its `vkCmd*` call and updates the
command buffer's tracker for copies that define texture or buffer contents.

Inputs:

- `device`: Public device that owns the command buffer.
- `cmdbuf`: Core command-buffer implementation whose transcript is executed.

Note:

- Commands are executed in recording order; unimplemented record kinds abort
  through `unimplemented`.
*/
vk_record_commands_run :: proc(
    device: Device,
    cmdbuf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) {
    ensure(cmdbuf != nil, "invalid command buffer", loc)

    device_impl := vk_device_get_impl(device, loc)

    // Compute pass state: the bound pipeline's layout and the bind groups
    // assigned to it, flushed before each dispatch.
    compute_layout: Pipeline_Layout
    compute_bind_group_slots: [MAX_BIND_GROUPS]VK_Bind_Group_Slot
    active_compute_query_set: Query_Set
    active_compute_query_index: u32

    LOOP: for curr in array_iterate_by_ptr(&cmdbuf.commands.iterator) {
        #partial switch &cmd in curr {
        case Begin_Compute_Pass_Cmd:
            // Encode pass-start barriers, then reset compute state and timestamps.
            vk_encode_barriers(
                device_impl,
                cmdbuf,
                cmd.texture_transitions,
                cmd.buffer_transitions,
                cmd.loc,
            )

            compute_layout = {}
            compute_bind_group_slots = {}

            if cmd.timestamp_writes.query_set != {} {
                vk_record_write_timestamp(
                    device_impl,
                    cmdbuf,
                    cmd.timestamp_writes.query_set,
                    cmd.timestamp_writes.beginning_of_pass_write_index,
                    {.TOP_OF_PIPE},
                    cmd.loc,
                )
            }

        case End_Compute_Pass_Cmd:
            // Drop per-pass compute state when the pass ends.
            compute_layout = {}
            compute_bind_group_slots = {}

        case Set_Compute_Pipeline_Cmd:
            // Bind the pipeline and remember its layout for later descriptor flushes.
            pipeline_impl := vk_compute_pipeline_get_impl(cmd.pipeline, cmd.loc)
            device_impl.fp.CmdBindPipeline(
                cmdbuf.current_cmdbuf,
                .COMPUTE,
                pipeline_impl.vk_pipeline,
            )
            compute_layout = pipeline_impl.layout

        case Set_Bind_Group_Cmd:
            assert(cmd.index < MAX_BIND_GROUPS, "Bind group index out of range", cmd.loc)

            // Sticky assignment: the descriptor set is flushed at dispatch time.
            slot := &compute_bind_group_slots[cmd.index]
            if cmd.bind_group == {} {
                slot^ = {}
            } else {
                slot.group = cmd.bind_group
                slot.dynamic_offsets = cmd.dynamic_offsets
                slot.assigned = true
                slot.bound_layout = {}
                // The flush reads the cached set rather than probing per dispatch.
                slot.descriptor_set =
                    vk_bind_group_get_impl(cmd.bind_group, cmd.loc).descriptor_set.raw
            }

        case Dispatch_Workgroups_Cmd:
            // Flush assigned bind groups against the active compute layout first.
            vk_flush_bind_groups(
                device_impl,
                cmdbuf,
                &compute_bind_group_slots,
                compute_layout,
                compute_layout != {} ? vk_pipeline_layout_get_impl(compute_layout, cmd.loc) : nil,
                .COMPUTE,
                cmd.loc,
            )
            device_impl.fp.CmdDispatch(
                cmdbuf.current_cmdbuf,
                cmd.workgroup_count_x,
                cmd.workgroup_count_y,
                cmd.workgroup_count_z,
            )

        case Dispatch_Workgroups_Indirect_Cmd:
            // Flush assigned bind groups, then read dispatch dimensions from the buffer.
            vk_flush_bind_groups(
                device_impl,
                cmdbuf,
                &compute_bind_group_slots,
                compute_layout,
                compute_layout != {} ? vk_pipeline_layout_get_impl(compute_layout, cmd.loc) : nil,
                .COMPUTE,
                cmd.loc,
            )
            buffer_impl := vk_buffer_get_impl(cmd.indirect_buffer, cmd.loc)
            if _device_validation_indirect_call_enabled(device) {
                args_bytes, known := vk_buffer_indirect_shadow_read(
                    buffer_impl,
                    cmd.indirect_offset,
                    size_of(vk.DispatchIndirectCommand),
                )
                if known {
                    args: [3]u32
                    if !_indirect_decode_args(args_bytes, args[:]) {
                        continue
                    }
                    limits := _device_get_internal_impl(device, loc).limits
                    if !_indirect_dispatch_args_valid(
                        args[:],
                        limits.max_compute_workgroups_per_dimension,
                    ) {
                        continue
                    }
                }
            }
            device_impl.fp.CmdDispatchIndirect(
                cmdbuf.current_cmdbuf,
                buffer_impl.vk_buffer,
                vk.DeviceSize(cmd.indirect_offset),
            )

        case Set_Immediate_Cmd:
            // Push constants are only meaningful once a compute pipeline is bound.
            if compute_layout != {} {
                layout_impl := vk_pipeline_layout_get_impl(compute_layout, cmd.loc)
                device_impl.fp.CmdPushConstants(
                    cmdbuf.current_cmdbuf,
                    layout_impl.raw,
                    {.COMPUTE},
                    cmd.offset,
                    u32(len(cmd.data)),
                    raw_data(cmd.data) if len(cmd.data) > 0 else nil,
                )
            }

        case Push_Debug_Group_Cmd:
            unimplemented(loc = cmd.loc)

        case Pop_Debug_Group_Cmd:
            unimplemented(loc = cmd.loc)

        case Insert_Debug_Marker_Cmd:
            unimplemented(loc = cmd.loc)

        case Write_Timestamp_Cmd:
            // Write the timestamp into its query slot with default stage ordering.
            vk_record_write_timestamp(
                device_impl,
                cmdbuf,
                cmd.query_set,
                cmd.query_index,
                loc = cmd.loc,
            )

        case Begin_Occlusion_Query_Cmd:
            unimplemented(loc = cmd.loc)

        case End_Occlusion_Query_Cmd:
            unimplemented(loc = cmd.loc)

        case Begin_Pipeline_Statistics_Query_Cmd:
            // Close any previous statistics query before opening the new one.
            if active_compute_query_set != {} {
                vk_record_end_query(
                    device_impl,
                    cmdbuf,
                    active_compute_query_set,
                    active_compute_query_index,
                    cmd.loc,
                )
            }
            active_compute_query_set = cmd.query_set
            active_compute_query_index = cmd.query_index
            vk_record_begin_query(
                device_impl,
                cmdbuf,
                active_compute_query_set,
                active_compute_query_index,
                cmd.loc,
            )

        case End_Pipeline_Statistics_Query_Cmd:
            // End the active statistics query and clear its tracked slot.
            if active_compute_query_set != {} {
                vk_record_end_query(
                    device_impl,
                    cmdbuf,
                    active_compute_query_set,
                    active_compute_query_index,
                    cmd.loc,
                )
                active_compute_query_set = {}
            }

        case Execute_Bundle_Cmd:
            unimplemented(loc = cmd.loc)

        case Copy_Buffer_To_Buffer_Cmd:
            src_impl := vk_buffer_get_impl(cmd.src, cmd.loc)
            dst_impl := vk_buffer_get_impl(cmd.dst, cmd.loc)

            // Record the single copy region and mark the destination range defined.
            copy_region := vk.BufferCopy {
                srcOffset = vk.DeviceSize(cmd.src_offset),
                dstOffset = vk.DeviceSize(cmd.dst_offset),
                size      = vk.DeviceSize(cmd.size),
            }

            device_impl.fp.CmdCopyBuffer(
                cmdbuf.current_cmdbuf,
                src_impl.vk_buffer,
                dst_impl.vk_buffer,
                1,
                &copy_region,
            )
            if cmd.size > 0 {
                tracker_record_buffer_init(
                    &cmdbuf.tracker,
                    cmd.dst,
                    {start = cmd.dst_offset, end = cmd.dst_offset + cmd.size},
                    .Implicitly_Initialized,
                )
            }

        case Copy_Buffer_To_Texture_Cmd:
            src_impl := vk_buffer_get_impl(cmd.src.buffer, cmd.loc)
            dst_impl := vk_texture_get_impl(cmd.dst.texture, cmd.loc)

            // Convert row pitch from bytes to texels using the format block dimensions.
            block_width, block_height := texture_format_block_dimensions(dst_impl.format)
            block_size := texture_format_block_copy_size(dst_impl.format, cmd.dst.aspect)

            is_3d := dst_impl.dimension == .D3

            copy_region := vk.BufferImageCopy {
                bufferOffset = vk.DeviceSize(cmd.src.layout.offset),
                bufferRowLength = (cmd.src.layout.bytes_per_row / block_size) * block_width,
                bufferImageHeight = cmd.src.layout.rows_per_image * block_height,
                imageSubresource = vk.ImageSubresourceLayers {
                    aspectMask     = vk_conv_to_image_aspect_flags(
                        cmd.dst.aspect,
                        dst_impl.format,
                    ),
                    mipLevel       = cmd.dst.mip_level,
                    baseArrayLayer = is_3d ? 0 : cmd.dst.origin.z,
                    layerCount     = is_3d ? 1 : cmd.size.depth_or_array_layers,
                },
                imageOffset = vk.Offset3D {
                    x = i32(cmd.dst.origin.x),
                    y = i32(cmd.dst.origin.y),
                    z = is_3d ? i32(cmd.dst.origin.z) : 0,
                },
                imageExtent = vk.Extent3D {
                    width  = cmd.size.width,
                    height = cmd.size.height,
                    depth  = is_3d ? cmd.size.depth_or_array_layers : 1,
                },
            }

            dst_layers := u32(1) if is_3d else cmd.size.depth_or_array_layers
            dst_base_layer := u32(0) if is_3d else cmd.dst.origin.z
            init_range := Texture_Init_Range {
                mip_start   = cmd.dst.mip_level,
                mip_end     = cmd.dst.mip_level + 1,
                layer_start = dst_base_layer,
                layer_end   = dst_base_layer + dst_layers,
            }

            // Whatever init the destination needs must run at submit, before the
            // copy fills it, otherwise the clear would wipe what the copy just
            // wrote. A partial copy leaves the rest of the subresource undefined,
            // so it asks for a clear instead of claiming the whole range is defined.
            switch copy_destination_init_kind(&dst_impl.desc, &cmd.dst, cmd.size) {
            case .Implicitly_Initialized:
                vk_command_buffer_record_texture_init(
                    cmdbuf,
                    cmd.dst.texture,
                    init_range,
                    .Implicitly_Initialized,
                    cmd.dst.aspect,
                    loc,
                )
            case .Needs_Initialized_Memory:
                vk_command_buffer_record_texture_init(
                    cmdbuf,
                    cmd.dst.texture,
                    init_range,
                    .Needs_Initialized_Memory,
                    cmd.dst.aspect,
                    loc,
                )
            case .Discarded:
                unreachable()
            }

            device_impl.fp.CmdCopyBufferToImage(
                cmdbuf.current_cmdbuf,
                src_impl.vk_buffer,
                dst_impl.vk_image,
                .TRANSFER_DST_OPTIMAL,
                1,
                &copy_region,
            )

        case Copy_Texture_To_Buffer_Cmd:
            src_impl := vk_texture_get_impl(cmd.src.texture, cmd.loc)
            dst_impl := vk_buffer_get_impl(cmd.dst.buffer, cmd.loc)

            // Mirror the upload layout conversion when packing image data into the buffer.
            block_width, block_height := texture_format_block_dimensions(src_impl.format)
            block_size := texture_format_block_copy_size(src_impl.format, cmd.src.aspect)

            is_3d := src_impl.dimension == .D3

            copy_region := vk.BufferImageCopy {
                bufferOffset = vk.DeviceSize(cmd.dst.layout.offset),
                bufferRowLength = (cmd.dst.layout.bytes_per_row / block_size) * block_width,
                bufferImageHeight = cmd.dst.layout.rows_per_image * block_height,
                imageSubresource = vk.ImageSubresourceLayers {
                    aspectMask     = vk_conv_to_image_aspect_flags(
                        cmd.src.aspect,
                        src_impl.format,
                    ),
                    mipLevel       = cmd.src.mip_level,
                    baseArrayLayer = is_3d ? 0 : cmd.src.origin.z,
                    layerCount     = is_3d ? 1 : cmd.size.depth_or_array_layers,
                },
                imageOffset = vk.Offset3D {
                    x = i32(cmd.src.origin.x),
                    y = i32(cmd.src.origin.y),
                    z = is_3d ? i32(cmd.src.origin.z) : 0,
                },
                imageExtent = vk.Extent3D {
                    width  = cmd.size.width,
                    height = cmd.size.height,
                    depth  = is_3d ? cmd.size.depth_or_array_layers : 1,
                },
            }

            device_impl.fp.CmdCopyImageToBuffer(
                cmdbuf.current_cmdbuf,
                src_impl.vk_image,
                .TRANSFER_SRC_OPTIMAL,
                dst_impl.vk_buffer,
                1,
                &copy_region,
            )

        case Copy_Texture_To_Texture_Cmd:
            src_impl := vk_texture_get_impl(cmd.src.texture, cmd.loc)
            dst_impl := vk_texture_get_impl(cmd.dst.texture, cmd.loc)

            // 3D copies use depth slices instead of array layers.
            is_3d := dst_impl.dimension == .D3

            copy_region := vk.ImageCopy {
                srcSubresource = vk.ImageSubresourceLayers {
                    aspectMask     = vk_conv_to_image_aspect_flags(
                        cmd.src.aspect,
                        src_impl.format,
                    ),
                    mipLevel       = cmd.src.mip_level,
                    baseArrayLayer = is_3d ? 0 : cmd.src.origin.z,
                    layerCount     = 1,
                },
                srcOffset = vk.Offset3D {
                    x = i32(cmd.src.origin.x),
                    y = i32(cmd.src.origin.y),
                    z = is_3d ? i32(cmd.src.origin.z) : 0,
                },
                dstSubresource = vk.ImageSubresourceLayers {
                    aspectMask     = vk_conv_to_image_aspect_flags(
                        cmd.dst.aspect,
                        dst_impl.format,
                    ),
                    mipLevel       = cmd.dst.mip_level,
                    baseArrayLayer = is_3d ? 0 : cmd.dst.origin.z,
                    layerCount     = 1,
                },
                dstOffset = vk.Offset3D {
                    x = i32(cmd.dst.origin.x),
                    y = i32(cmd.dst.origin.y),
                    z = is_3d ? i32(cmd.dst.origin.z) : 0,
                },
                extent = vk.Extent3D {
                    width  = cmd.size.width,
                    height = cmd.size.height,
                    depth  = is_3d ? cmd.size.depth_or_array_layers : 1,
                },
            }

            // Layouts are guaranteed by our own transitions: the encoder
            // records Copy_Src/Copy_Dst transitions ahead of this command.
            device_impl.fp.CmdCopyImage(
                cmdbuf.current_cmdbuf,
                src_impl.vk_image,
                .TRANSFER_SRC_OPTIMAL,
                dst_impl.vk_image,
                .TRANSFER_DST_OPTIMAL,
                1,
                &copy_region,
            )

        case Clear_Buffer_Cmd:
            // Fill the validated range with zeros.
            vk_record_clear_buffer(device_impl, cmdbuf.current_cmdbuf, cmd, cmd.loc)

        case Clear_Texture_Cmd:
            // Texture clears go through the transfer commands, not this record kind.
            unimplemented(loc = cmd.loc)

        case Resolve_Query_Set_Cmd:
            // Resolve query results into the destination buffer.
            vk_record_resolve_query_set(device_impl, cmdbuf, cmd, cmd.loc)

        case Transition_Buffer_Cmd:
            // Record explicit buffer-state transitions captured at encode time.
            vk_record_transition_buffer(
                device_impl,
                cmdbuf.current_cmdbuf,
                cmd.buffer,
                cmd.state_from,
                cmd.state_to,
                cmd.loc,
            )

        case Transition_Texture_Cmd:
            // Both states were captured at encode time; the device tracker is
            // not read or written here because the initial drain already
            // advanced it to the end state.
            vk_record_transition_texture(
                device_impl,
                cmdbuf.current_cmdbuf,
                cmd.texture,
                cmd.selector,
                cmd.state_from,
                cmd.state_to,
                cmd.force_barrier,
                cmd.loc,
            )
        }
    }
}
