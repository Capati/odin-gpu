#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"

/*
WebGL2 render-pass recording, validation and lifetime management.

Render passes record validated state and draw commands into the owning command
buffer, retain every referenced pipeline, bind group, buffer, query set and
render bundle, and track attachment usage for conflict detection. This file also
validates GLES-specific multiview restrictions and unsupported WebGL2 paths.
*/

/*
State for one WebGL2 render pass.

Wraps the shared render-pass header with cached draw state, attachment usage
tracking, active pipeline/bind-group references and query bookkeeping.
*/
GL_Render_Pass_Impl :: struct {
    // Shared render-pass metadata: device, encoder, formats, sample count and
    // rendering state.
    using base:             _Render_Pass_Impl,
    // Key of this pass in the device render-pass table.
    handle:                 GL_Render_Pass_Handle,
    // Owned debug label text.
    label:                  string,
    // Set when a failed begin or validation error invalidates the pass.
    is_invalid:             bool,
    // Nested debug-group push depth.
    debug_group_depth:      u32,
    // Command buffer receiving this pass's recorded commands.
    cmdbuf:                 ^GL_Command_Buffer_Impl,
    // Width of the render attachments in pixels.
    width:                  u32,
    // Height of the render attachments in pixels.
    height:                 u32,
    // Timestamp write configuration copied from the descriptor.
    timestamp_writes:       Render_Pass_Timestamp_Writes,
    // Whether `timestamp_writes` is present.
    has_timestamp_writes:   bool,
    // Occlusion query set used by this pass.
    occlusion_query_set:    Query_Set,
    // Backing texture of the depth/stencil attachment, or `{}` when absent.
    depth_texture:          Texture,
    // Subresource selector of the depth/stencil attachment.
    depth_selector:         Texture_Selector,
    // Tracked uses of the depth/stencil attachment.
    depth_uses:             Texture_Uses,
    // Most recently bound render pipeline handle.
    active_pipeline:        Render_Pipeline,
    // Resolved implementation of `active_pipeline`.
    active_pipeline_impl:   ^GL_Render_Pipeline_Impl,
    // Pipeline layout used to validate bound groups.
    active_layout_impl:     ^GL_Pipeline_Layout_Impl,
    // Currently bound bind groups indexed by group slot.
    bound_groups:           [MAX_BIND_GROUPS]Bind_Group,
    // Most recently bound index buffer handle.
    index_buffer:           Buffer,
    // Format of `index_buffer`.
    index_format:           Index_Format,
    // Whether an index buffer has been bound in this pass.
    has_index_buffer:       bool,
    // Resolved byte size of the index buffer binding.
    index_buffer_size:      u64,
    // Bound vertex buffer handles indexed by vertex slot.
    vertex_buffers:         [MAX_VERTEX_BUFFERS]Buffer,
    // Byte offset of each vertex buffer binding.
    vertex_offsets:         [MAX_VERTEX_BUFFERS]u64,
    // Resolved byte size of each vertex buffer binding.
    vertex_sizes:           [MAX_VERTEX_BUFFERS]u64,
    // Whether each vertex slot has a bound buffer.
    has_vertex_buffer:      [MAX_VERTEX_BUFFERS]bool,
    // Query slot of the active occlusion query.
    active_occlusion_index: u32,
    // Whether an occlusion query is currently active.
    has_occlusion_query:    bool,
    // Query slots already used by occlusion queries in this pass.
    occlusion_used_inline:   [16]u32,
    occlusion_used_count:    u32,
    occlusion_used_overflow: [dynamic]u32,
    // Whether a pipeline-statistics query is active (unsupported on WebGL2).
    has_statistics_query:   bool,
}

/*
Resolves a render-pass handle to its WebGL2 implementation.

Inputs:

- `render_pass`: Render-pass handle to look up.

Returns:

- Pointer to the live `GL_Render_Pass_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
gl_render_pass_get_impl :: #force_inline proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^GL_Render_Pass_Impl {
    // Resolve through the owning device's render-pass table.
    device_impl := gl_device_get_impl(render_pass.device, loc)
    return get_handle_impl(&device_impl.render_passes, render_pass.handle, loc)
}

/*
Returns the shared `_Render_Pass_Impl` portion of a render pass.

Inputs:

- `render_pass`: Render-pass handle to resolve.

Returns:

- Pointer to the shared render-pass header.
*/
@(require_results)
gl_render_pass_get_internal_impl :: proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^_Render_Pass_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gl_render_pass_get_impl(render_pass, loc).base
}

/*
Returns GLES render-pass metadata when the handle is still live.

Inputs:

- `render_pass`: Public render-pass handle.

Returns:

- Shared metadata header, or `nil` for a stale handle.
*/
@(require_results)
gl_render_pass_get_internal_impl_if_valid :: proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^_Render_Pass_Impl {
    // Empty or device-less handles cannot name a live render pass.
    if render_pass == {} || render_pass.device == nil {
        return nil
    }
    device_impl := gl_device_get_impl(render_pass.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.render_passes,
        unpack_handle(GL_Render_Pass_Handle, render_pass.handle),
    )
    // Stale, released and invalidated handles resolve to nil.
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Validates GLES-only render-pass restrictions after core attachment checks.

Inputs:

- `device`: Device recording the pass.
- `descriptor`: Public render-pass descriptor to validate.

Returns:

- `true` when multiview attachment layers and mask constraints pass.
*/
@(require_results)
gl_render_pass_descriptor_validate_backend :: proc(
    device: Device,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> bool {
    valid := true
    limits := _device_get_internal_impl(device, loc).limits
    caps := gl_device_get_impl(device, loc).caps
    have_layers := false
    first_layers: u32

    // Every attachment must agree on the layer count and respect multiview
    // support, view limits and the 2D-array view requirement.
    for color, color_index in descriptor.color_attachments {
        view_impl := _texture_view_lookup_internal_impl(color.view, loc)
        if view_impl == nil {
            continue
        }
        view_layers := view_impl.selector.layer_count
        if have_layers {
            if view_layers != first_layers {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "render pass attachments must have the same layer count",
                    loc,
                )
                valid = false
            }
        } else {
            have_layers = true
            first_layers = view_layers
        }
        if view_layers > 1 {
            if !device_has_feature(device, .Multiview) {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "multiview attachments require the [Multiview] feature",
                    loc,
                )
                valid = false
            }
            if view_impl.dimension != .D2_Array {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "multiview attachments must use a 2D array view",
                    loc,
                )
                valid = false
            }
            if view_layers > caps.max_multiview_views ||
               view_layers > limits.max_multiview_view_count {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "multiview attachment layer count exceeds the multiview view limit",
                    loc,
                )
                valid = false
            }
        }
    }

    // Apply the same layer and multiview rules to the depth/stencil attachment.
    if descriptor.depth_stencil_attachment != nil {
        view_impl := _texture_view_lookup_internal_impl(
            descriptor.depth_stencil_attachment.view,
            loc,
        )
        if view_impl != nil {
            ds_layers := view_impl.selector.layer_count
            if have_layers {
                if ds_layers != first_layers {
                    gpu_report_validation_error(
                        device,
                        "render pass attachments must have the same layer count",
                        loc,
                    )
                    valid = false
                }
            } else {
                have_layers = true
                first_layers = ds_layers
            }
            if ds_layers > 1 {
                if !device_has_feature(device, .Multiview) {
                    gpu_report_validation_error(
                        device,
                        "multiview attachments require the [Multiview] feature",
                        loc,
                    )
                    valid = false
                }
                if view_impl.dimension != .D2_Array {
                    gpu_report_validation_error(
                        device,
                        "multiview attachments must use a 2D array view",
                        loc,
                    )
                    valid = false
                }
                if ds_layers > caps.max_multiview_views ||
                   ds_layers > limits.max_multiview_view_count {
                    gpu_report_validation_error(
                        device,
                        "multiview attachment layer count exceeds the multiview view limit",
                        loc,
                    )
                    valid = false
                }
            }
        }
    }

    // A multiview mask requires multilayer attachments; WebGL2 only accepts
    // full, contiguous masks.
    multiview_views := have_layers ? first_layers : 1
    if descriptor.multiview_mask != 0 {
        if multiview_views < 2 {
            gpu_report_validation_error(
                device,
                "multiview mask requires attachments with multiple array layers",
                loc,
            )
            valid = false
        } else {
            full_mask := (u32(1) << multiview_views) - 1
            if descriptor.multiview_mask != full_mask {
                gpu_report_validation_error(
                    device,
                    "only full contiguous multiview masks are supported by the WebGL2 backend",
                    loc,
                )
                valid = false
            }
        }
    }

    return valid
}

/*
Records a texture-view usage in the render pass usage scope.

Inputs:

- `scope`: Usage scope of the pass being recorded.
- `device`: Device that reports conflicts.
- `view`: Texture view being used; `{}` is ignored.
- `uses`: Texture uses introduced by the attachment or binding.
- `loc`: Caller location.

Returns:

- `true` when the usage was recorded without a conflict.

Note:

- Reports a validation error for conflicting buffer or texture usages.
*/
@(private = "file")
gl_render_pass_usage_add_view :: proc(
    scope: ^Usage_Scope,
    device: Device,
    view: Texture_View,
    uses: Texture_Uses,
    loc := #caller_location,
) -> bool {
    if view == {} {
        return true
    }
    // Resolve the tracked texture behind the view and merge the usage.
    view_impl := gl_texture_view_get_impl(view, loc)
    tex_impl := gl_texture_get_impl(view_impl.texture, loc)
    conflict: Usage_Conflict
    if !usage_scope_add_texture(
        scope,
        gl_texture_tracked(view_impl.texture, tex_impl),
        view_impl.selector,
        uses,
        &conflict,
    ) {
        gpu_report_validation_error(
            device,
            "conflicting buffer or texture usages in a render pass",
            loc,
        )
        return false
    }
    return true
}

/*
Records a buffer usage in the render pass usage scope.

Inputs:

- `scope`: Usage scope of the pass being recorded.
- `device`: Device that reports conflicts.
- `buffer_impl`: Resolved buffer implementation owning the tracker index.
- `buffer`: Public buffer handle recorded in the usage scope.
- `uses`: Buffer uses introduced by the binding.
- `loc`: Caller location.

Returns:

- `true` when the usage was recorded without a conflict.

Note:

- Reports a validation error for conflicting buffer or texture usages.
*/
@(private = "file")
gl_render_pass_usage_add_buffer :: proc(
    scope: ^Usage_Scope,
    device: Device,
    buffer_impl: ^GL_Buffer_Impl,
    buffer: Buffer,
    uses: Buffer_Uses,
    loc := #caller_location,
) -> bool {
    // Merge the buffer usage into the pass scope and report conflicts.
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(scope, buffer_impl.tracker_index, buffer, uses, &conflict) {
        gpu_report_validation_error(
            device,
            "conflicting buffer or texture usages in a render pass",
            loc,
        )
        return false
    }
    return true
}

/*
Derives the effective multiview mask for a WebGL2 render pass.

Inputs:

- `desc`: Resolved render-pass descriptor.
- `loc`: Caller location.

Returns:

- The explicit mask when present, the full contiguous mask for multilayer
  attachments, or `0` when multiview is unused.

Note:

- WebGL2 only supports full contiguous masks over every attachment layer.
*/
gl_render_pass_effective_multiview_mask :: proc(
    desc: _Render_Pass_Descriptor_Impl,
    loc := #caller_location,
) -> u32 {
    // Prefer an explicit mask from the descriptor.
    if mask, ok := desc.multiview_mask.?; ok && mask != 0 {
        return mask
    }
    // Otherwise derive the full mask from the first multilayer color view.
    for color in desc.color_attachments {
        view_impl := gl_texture_view_get_impl(color.view, loc)
        if view_impl.selector.layer_count > 1 {
            return (u32(1) << view_impl.selector.layer_count) - 1
        }
    }
    // Fall back to the depth/stencil attachment layer count.
    if ds, has_ds := desc.depth_stencil_attachment.?; has_ds {
        view_impl := gl_texture_view_get_impl(ds.view, loc)
        if view_impl.selector.layer_count > 1 {
            return (u32(1) << view_impl.selector.layer_count) - 1
        }
    }
    return 0
}

/*
Creates and opens a WebGL2 render pass on `encoder_impl`.

Inputs:

- `encoder_impl`: Encoder implementation that owns the pass.
- `command_encoder`: Public encoder handle stored on the pass header.
- `desc`: Resolved render-pass descriptor.
- `label`: Optional pass debug label.
- `loc`: Caller location.

Returns:

- A new `Render_Pass` handle, or `{}` when the pass table allocation fails.

Note:

- Registers color, resolve and depth/stencil attachments in the pass usage
  scope, validates duplicate attachments, copies timestamp configuration and
  marks the encoder as rendering.
*/
gl_render_pass_begin_impl :: proc(
    encoder_impl: ^GL_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    desc: _Render_Pass_Descriptor_Impl,
    label: string,
    loc := #caller_location,
) -> Render_Pass {
    device_impl := gl_device_get_impl(encoder_impl.device, loc)
    // Mirror the descriptor's effective multiview mask for bundle validation.
    multiview_mask: u32
    if mask, ok := desc.multiview_mask.?; ok {
        multiview_mask = mask
    }
    // Publish the pass and seed shared metadata from the descriptor.
    pass_impl, pass_handle := add_impl(&device_impl.render_passes, GL_Render_Pass_Impl {
            base = _Render_Pass_Impl {
                device            = encoder_impl.device,
                encoder           = command_encoder,
                color_formats     = desc.color_formats,
                depth_stencil     = desc.depth_stencil,
                has_depth_stencil = desc.has_depth_stencil,
                sample_count      = desc.sample_count,
                multiview_mask    = multiview_mask,
                is_rendering      = true,
            },
            handle = {},
            cmdbuf = encoder_impl.cmdbuf,
            width = desc.width,
            height = desc.height,
            occlusion_query_set = desc.occlusion_query_set,
        })
    if pass_impl == nil {
        // Poison the encoder when no pass state can be allocated.
        encoder_impl.is_rendering = true
        return {}
    }
    // Publish the handle, allocator and optional cloned debug label.
    pass_impl.handle = pass_handle
    pass_impl.occlusion_used_overflow.allocator = device_impl.allocator
    if label != "" {
        pass_impl.label = strings.clone(label, device_impl.allocator)
    }
    // Reset the pass usage scope and record every attachment usage.
    {
        scope := &encoder_impl.cmdbuf.pass_scope
        usage_scope_clear(scope)
        attached: [MAX_COLOR_ATTACHMENTS * 2 + 1]Texture_View
        attached_count := 0
        // Report an attachment that overlaps a previously attached subresource.
        check_duplicate :: proc(
            device: Device,
            attached: []Texture_View,
            view: Texture_View,
            loc := #caller_location,
        ) {
            view_impl := gl_texture_view_get_impl(view, loc)
            for prev in attached {
                prev_impl := gl_texture_view_get_impl(prev, loc)
                if prev_impl.texture == view_impl.texture &&
                   texture_selector_overlaps(prev_impl.selector, view_impl.selector) {
                    gpu_report_validation_error(
                        device,
                        "one texture subresource is attached more than once",
                        loc,
                    )
                    return
                }
            }
        }
        // Append an attachment to the bounded duplicate-check list.
        add_attached    :: proc(attached: []Texture_View, count: ^int, view: Texture_View) {
            if count^ < len(attached) {
                attached[count^] = view
                count^ += 1
            }
        }
        // Record color attachments and their optional resolve targets.
        for color in desc.color_attachments {
            check_duplicate(encoder_impl.device, attached[:attached_count], color.view, loc)
            gl_render_pass_usage_add_view(
                scope,
                encoder_impl.device,
                color.view,
                {.Color_Target},
                loc,
            )
            add_attached(attached[:], &attached_count, color.view)
            if color.resolve_target != {} {
                check_duplicate(
                    encoder_impl.device,
                    attached[:attached_count],
                    color.resolve_target,
                    loc,
                )
                gl_render_pass_usage_add_view(
                    scope,
                    encoder_impl.device,
                    color.resolve_target,
                    {.Color_Target},
                    loc,
                )
                add_attached(attached[:], &attached_count, color.resolve_target)
            }
        }
        // Cache the depth/stencil attachment and record its usage.
        if ds, has_ds := desc.depth_stencil_attachment.?; has_ds {
            check_duplicate(encoder_impl.device, attached[:attached_count], ds.view, loc)
            ds_view_impl := gl_texture_view_get_impl(ds.view, loc)
            pass_impl.depth_texture = ds_view_impl.texture
            pass_impl.depth_selector = ds_view_impl.selector
            pass_impl.depth_uses = desc.ds_uses
            gl_render_pass_usage_add_view(scope, encoder_impl.device, ds.view, desc.ds_uses, loc)
        }
    }
    // Remember timestamp configuration so end-of-pass writes can be recorded.
    if tw, has_tw := desc.timestamp_writes.?; has_tw {
        pass_impl.timestamp_writes = tw
        pass_impl.has_timestamp_writes = true
    }
    // Mark the encoder as rendering and return the public pass handle.
    encoder_impl.is_rendering = true
    return new_handle(Render_Pass, encoder_impl.device, pass_handle)
}

/*
Creates an invalid render-pass tombstone for a failed begin.

Inputs:

- `impl`: Encoder implementation that failed to begin a pass.
- `command_encoder`: Public encoder handle stored on the tombstone.
- `loc`: Caller location.

Returns:

- A `Render_Pass` handle marked invalid, or `{}` when allocation fails.

Note:

- Marks the encoder invalid so later recording and finish fail validation.
*/
@(require_results)
gl_command_encoder_fail_render_pass :: proc(
    impl: ^GL_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> Render_Pass {
    // Invalidate the encoder and publish an invalid pass tombstone.
    impl.invalid = true
    device_impl := gl_device_get_impl(impl.device, loc)
    pass_impl, pass_handle := add_impl(&device_impl.render_passes, GL_Render_Pass_Impl {
        base = _Render_Pass_Impl{device = impl.device, encoder = command_encoder},
        handle = {},
        is_invalid = true,
        cmdbuf = impl.cmdbuf,
    })
    if pass_impl == nil {
        return {}
    }
    // Publish the handle once the tombstone entry exists.
    pass_impl.handle = pass_handle
    return new_handle(Render_Pass, impl.device, pass_handle)
}

/*
Reports whether a render pass is open and valid.

Inputs:

- `impl`: Render-pass implementation.
- `loc`: Caller location.

Returns:

- `true` when rendering and not invalid; `false` after reporting a validation
  error.
*/
@(require_results)
gl_render_pass_check_open :: proc(
    impl: ^GL_Render_Pass_Impl,
    loc := #caller_location,
) -> bool {
    // Finished or invalidated passes reject further recording.
    if !impl.is_rendering || impl.is_invalid {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return false
    }
    return true
}

/*
Validates, retains and records a render pipeline for the pass.

Inputs:

- `render_pass`: Open render pass.
- `pipeline`: Render pipeline to bind.
- `loc`: Caller location.

Note:

- Retains the pipeline for the recorded command and caches the implementation
  and layout for later draw validation.
*/
gl_render_pass_set_pipeline :: proc(
    render_pass: Render_Pass,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Resolve and validate the pipeline handle and device ownership.
    pipeline_impl, ok := gl_lookup_render_pipeline(impl.device, pipeline, loc)
    if !ok {
        return
    }
    // Retain the pipeline for the recorded command and cache draw state.
    gl_render_pipeline_add_ref(pipeline, loc)
    impl.active_pipeline = pipeline
    impl.active_pipeline_impl = pipeline_impl
    impl.active_layout_impl = pipeline_impl.layout_impl
    // Record the pipeline change in the command list.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Render_Pipeline_Cmd, loc)
    cmd.pipeline = pipeline
}

/*
Validates, retains and records a bind group for a group index.

Inputs:

- `render_pass`: Open render pass.
- `group_index`: Bind group slot to update.
- `group`: Bind group handle to bind, or `{}` to clear the slot.
- `dynamic_offsets`: Dynamic offsets for the group's dynamic bindings.
- `loc`: Caller location.

Note:

- Rejects groups sampling a depth/stencil aspect written by the pass and
  conflicting buffer or texture usages before recording.
- Copies `dynamic_offsets` into the command-buffer arena and retains the group
  for the recorded command.
*/
gl_render_pass_set_bind_group :: proc(
    render_pass: Render_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Validate the bind group handle, layout compatibility and offsets.
    device_impl := gl_device_get_impl(impl.device, loc)
    group_impl, ok := gl_validate_bind_group_set(
        impl.device,
        device_impl,
        group,
        group_index,
        dynamic_offsets,
        loc,
    )
    if !ok {
        return
    }
    // Reject groups sampling a written depth/stencil aspect of this pass.
    if group_impl != nil && impl.depth_texture != {} {
        for entry in group_impl.entries {
            if entry.kind != .Texture {
                continue
            }
            raw := entry.raw.(GL_Raw_Texture_Binding)
            view_impl := raw.view_impl
            if view_impl == nil {
                continue
            }
            if view_impl.texture != impl.depth_texture ||
               !texture_selector_overlaps(view_impl.selector, impl.depth_selector) {
                continue
            }
            view_depth := view_impl.aspect == .All || view_impl.aspect == .Depth_Only
            view_stencil := view_impl.aspect == .All || view_impl.aspect == .Stencil_Only
            if (.Depth_Write in impl.depth_uses && view_depth) ||
               (.Stencil_Write in impl.depth_uses && view_stencil) {
                gpu_report_validation_error(
                    impl.device,
                    "a written depth/stencil aspect is bound in this render pass",
                    loc,
                )
                return
            }
        }
    }
    // Merge the bind group's recorded usages into the pass usage scope.
    if group_impl != nil {
        conflict: Usage_Conflict
        if !usage_scope_merge_bind_group(&impl.cmdbuf.pass_scope, &group_impl.used, &conflict) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages in a render pass",
                loc,
            )
            return
        }
    }
    // Retain the group for the command and cache the active slot binding.
    if group != {} {
        gl_bind_group_add_ref(group, loc)
    }
    if group_index < MAX_BIND_GROUPS {
        impl.bound_groups[group_index] = group
    }
    // Record the bind group change with arena-copied dynamic offsets.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Bind_Group_Cmd, loc)
    cmd.index = group_index
    cmd.bind_group = group
    cmd.dynamic_offsets = gl_cmdbuf_dup_u32(impl.cmdbuf, dynamic_offsets)
}

/*
Validates, retains and records a vertex-buffer binding.

Inputs:

- `render_pass`: Open render pass.
- `slot`: Vertex slot to bind.
- `buffer`: Buffer with `Vertex` usage.
- `offset`: Byte offset into the buffer.
- `size`: Binding size or `WHOLE_SIZE`.
- `loc`: Caller location.

Note:

- Validates liveness, slot, usage, alignment and range, records `Vertex` usage,
  retains the buffer and caches the binding for draw validation.
*/
gl_render_pass_set_vertex_buffer :: proc(
    render_pass: Render_Pass,
    slot: u32,
    buffer: Buffer,
    offset: u64 = 0,
    size: u64 = WHOLE_SIZE,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Resolve the buffer and validate slot, usage, alignment and range.
    buffer_impl, ok := gl_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        return
    }
    if !_render_pass_vertex_slot_validate(impl.device, slot, loc) {
        return
    }
    resolved_size, valid := _render_pass_vertex_binding_validate(
        impl.device,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        offset,
        size,
        loc,
    )
    if !valid {
        return
    }
    // Record the vertex usage in the pass usage scope.
    if !gl_render_pass_usage_add_buffer(
        &impl.cmdbuf.pass_scope,
        impl.device,
        buffer_impl,
        buffer,
        {.Vertex},
        loc,
    ) {
        return
    }
    // Retain the buffer and cache state for draw validation.
    gl_buffer_add_ref(buffer, loc)
    impl.vertex_buffers[slot] = buffer
    impl.vertex_offsets[slot] = offset
    impl.vertex_sizes[slot] = resolved_size
    impl.has_vertex_buffer[slot] = true
    // Record the vertex-buffer binding in the command list.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Vertex_Buffer_Cmd, loc)
    cmd.slot = slot
    cmd.buffer = buffer
    cmd.offset = offset
    cmd.size = resolved_size
}

/*
Validates, retains and records an index-buffer binding.

Inputs:

- `render_pass`: Open render pass.
- `buffer`: Buffer with `Index` usage.
- `format`: Index format.
- `offset`: Byte offset into the buffer.
- `size`: Binding size or `WHOLE_SIZE`.
- `loc`: Caller location.

Note:

- Validates liveness, format, usage, alignment and range, records `Index` usage,
  retains the buffer and caches index state for draw validation.
*/
gl_render_pass_set_index_buffer :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Resolve the buffer and validate format, usage, alignment and range.
    buffer_impl, ok := gl_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        return
    }
    resolved_size, valid := _render_pass_index_binding_validate(
        impl.device,
        format,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        offset,
        size,
        loc,
    )
    if !valid {
        return
    }
    // Record the index usage in the pass usage scope.
    if !gl_render_pass_usage_add_buffer(
        &impl.cmdbuf.pass_scope,
        impl.device,
        buffer_impl,
        buffer,
        {.Index},
        loc,
    ) {
        return
    }
    // Retain the buffer and cache index state for draw validation.
    gl_buffer_add_ref(buffer, loc)
    impl.index_buffer = buffer
    impl.index_format = format
    impl.has_index_buffer = true
    impl.index_buffer_size = resolved_size
    // Record the index-buffer binding in the command list.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Index_Buffer_Cmd, loc)
    cmd.buffer = buffer
    cmd.index_format = format
    cmd.offset = offset
    cmd.size = resolved_size
}

/*
Validates and records the render viewport.

Inputs:

- `render_pass`: Open render pass.
- `x`, `y`, `width`, `height`: Viewport rectangle.
- `min_depth`, `max_depth`: Depth range in [0, 1].
- `loc`: Caller location.

Note:

- Rejects negative sizes, invalid depth ranges and rectangles outside the
  WebGPU/GLES allowed bounds.
*/
gl_render_pass_set_viewport :: proc(
    render_pass: Render_Pass,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Validate viewport size, depth range and allowed coordinate bounds.
    valid := true
    if width < 0 || height < 0 {
        gpu_report_validation_error(
            impl.device,
            "viewport width and height must be non-negative",
            loc,
        )
        valid = false
    }
    if min_depth < 0 || min_depth > 1 || max_depth < 0 || max_depth > 1 || min_depth > max_depth {
        gpu_report_validation_error(impl.device, "viewport depth range is invalid", loc)
        valid = false
    }
    // Only check coordinate bounds once the depth range is known valid.
    if valid {
        limits := _device_get_internal_impl(impl.device, loc).limits
        bound := f32(limits.max_texture_dimension_2d)
        if x < -2 * bound ||
           y < -2 * bound ||
           width > bound ||
           height > bound ||
           x + width > 2 * bound - 1 ||
           y + height > 2 * bound - 1 {
            gpu_report_validation_error(
                impl.device,
                "viewport rectangle is outside the allowed bounds",
                loc,
            )
            valid = false
        }
    }
    if !valid {
        return
    }
    // Record the validated viewport and depth range.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Viewport_Cmd, loc)
    cmd.x = x
    cmd.y = y
    cmd.width = width
    cmd.height = height
    cmd.min_depth = min_depth
    cmd.max_depth = max_depth
}

/*
Validates and records the scissor rectangle.

Inputs:

- `render_pass`: Open render pass.
- `x`, `y`, `width`, `height`: Scissor rectangle.
- `loc`: Caller location.

Note:

- Rejects rectangles extending outside the render-pass attachment dimensions.
*/
gl_render_pass_set_scissor_rect :: proc(
    render_pass: Render_Pass,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Scissor must stay inside the render target bounds.
    if u64(x) + u64(width) > u64(impl.width) || u64(y) + u64(height) > u64(impl.height) {
        gpu_report_validation_error(
            impl.device,
            "scissor rectangle is outside the attachment",
            loc,
        )
        return
    }
    // Record the validated scissor rectangle.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Scissor_Cmd, loc)
    cmd.x = x
    cmd.y = y
    cmd.width = width
    cmd.height = height
}

/*
Records the blend constant for the render pass.

Inputs:

- `render_pass`: Open render pass.
- `color`: Blend constant color.
- `loc`: Caller location.
*/
gl_render_pass_set_blend_constant :: proc(
    render_pass: Render_Pass,
    color: Color,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Record the blend constant value.
    impl.blend_constant_set = true
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Blend_Constant_Cmd, loc)
    cmd.color = color
}

/*
Records the stencil reference value for the render pass.

Inputs:

- `render_pass`: Open render pass.
- `reference`: Stencil comparison reference value.
- `loc`: Caller location.
*/
gl_render_pass_set_stencil_reference :: proc(
    render_pass: Render_Pass,
    reference: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Record the stencil reference value.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Stencil_Reference_Cmd, loc)
    cmd.reference = reference
}

/*
Records immediate parameter data for the render pass.

Inputs:

- `render_pass`: Open render pass.
- `offset`: Destination offset in immediate data.
- `data`: Source immediate bytes.
- `size`: Byte size.

Note:

- Requires an active pipeline and pipeline layout, a 4-byte aligned offset and
  size, and a range within the layout's immediate size. Bytes are copied into
  command-buffer arena storage.
*/
gl_render_pass_set_immediates :: proc(
    render_pass: Render_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    if impl.active_pipeline == {} || impl.active_layout_impl == nil {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        return
    }
    if offset % 4 != 0 || size % 4 != 0 {
        gpu_report_validation_error(impl.device, "immediate data must be 4-byte aligned", loc)
        return
    }
    if u64(offset) + u64(size) > u64(impl.active_layout_impl.immediate_size) {
        gpu_report_validation_error(
            impl.device,
            "immediate data exceeds the pipeline layout size",
            loc,
        )
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Immediate_Cmd, loc)
    cmd.offset = offset
    if size > 0 && data != nil {
        src := cast([^]u8)data
        cmd.data = gl_cmdbuf_dup_bytes(impl.cmdbuf, src[:int(size)])
    }
}

/*
Validates draw state shared by direct and indexed draws.

Inputs:

- `impl`: Open render-pass implementation.
- `indexed`: Whether the draw uses the index buffer.
- `require_index`: Whether an index buffer must already be bound.

Returns:

- The active pipeline implementation and `true` on success, or the pipeline and
  `false` after reporting a validation error.

Note:

- Checks the active pipeline, pass/pipeline multiview match, attachment target
  compatibility, vertex/index slots and bound bind groups.
*/
@(require_results)
gl_render_pass_validate_draw_state :: proc(
    impl: ^GL_Render_Pass_Impl,
    indexed: bool,
    require_index: bool,
    loc := #caller_location,
) -> (
    pipeline: ^GL_Render_Pipeline_Impl,
    ok: bool,
) {
    // A pipeline must be bound before any draw.
    if impl.active_pipeline == {} || impl.active_pipeline_impl == nil {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        return nil, false
    }
    pipeline = impl.active_pipeline_impl
    // The pipeline's multiview mask must match the pass configuration.
    if pipeline.multiview_mask != impl.multiview_mask {
        gpu_report_validation_error(
            impl.device,
            "pipeline multiview mask does not match the render pass",
            loc,
        )
        return pipeline, false
    }
    // Attachment formats and sample counts must match the pipeline targets.
    if !_render_pass_pipeline_targets_validate(
        impl.device,
        &impl.base,
        &pipeline.base,
        loc,
    ) {
        return pipeline, false
    }
    if !_render_pass_blend_constant_validate(
        impl.device,
        &pipeline.base,
        impl.blend_constant_set,
        loc,
    ) {
        return pipeline, false
    }
    // Required vertex slots and index buffer state must be bound.
    if !_render_pass_draw_slots_validate(
        impl.device,
        &pipeline.base,
        impl.has_vertex_buffer[:],
        _render_pass_bind_groups_plus_vertex_buffers_exceeded(
            impl.device,
            _render_pass_bind_group_space_used(impl.bound_groups[:]),
            _render_pass_vertex_buffer_space_used(impl.has_vertex_buffer[:]),
        ),
        impl.has_index_buffer,
        impl.index_format,
        indexed,
        require_index,
        loc,
    ) {
        return pipeline, false
    }
    // Validate that bound groups satisfy the pipeline layout.
    if pipeline.layout_impl != nil {
        if !gl_pipeline_bind_groups_validate(
            pipeline.device,
            pipeline.layout_impl,
            impl.bound_groups,
            loc,
        ) {
            return pipeline, false
        }
        if !gl_bound_groups_texture_selectors_valid(
            pipeline.device,
            pipeline.layout_impl,
            impl.bound_groups,
            loc,
        ) {
            return pipeline, false
        }
    }
    return pipeline, true
}





/*
Validates and records a non-indexed draw in the pass.

Inputs:

- `render_pass`: Open render pass.
- `vertex_count`: Vertices per instance.
- `instance_count`: Instance count.
- `first_vertex`: First vertex index.
- `first_instance`: First instance index.
- `loc`: Caller location.

Note:

- Validates draw state and vertex/instance ranges before recording `Draw_Cmd`.
*/
gl_render_pass_draw :: proc(
    render_pass: Render_Pass,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Validate draw state and vertex/instance ranges before drawing.
    pipeline, ok := gl_render_pass_validate_draw_state(impl, false, false, loc)
    if !ok {
        return
    }
    if !_render_pass_vertex_ranges_validate(
        impl.device,
        &pipeline.base,
        impl.vertex_sizes[:],
        first_vertex,
        vertex_count,
        first_instance,
        instance_count,
        true,
        loc,
    ) {
        return
    }
    // Record the validated direct draw.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Draw_Cmd, loc)
    cmd.vertex_count = vertex_count
    cmd.instance_count = instance_count
    cmd.first_vertex = first_vertex
    cmd.first_instance = first_instance
}

/*
Validates and records an indexed draw in the pass.

Inputs:

- `render_pass`: Open render pass.
- `index_count`: Index count.
- `instance_count`: Instance count.
- `first_index`: First index offset.
- `base_vertex`: Signed vertex base; non-zero requires desktop OpenGL 3.2+ or
  OpenGL ES 3.2+.
- `first_instance`: First instance index.
- `loc`: Caller location.

Note:

- Rejects a non-zero `base_vertex` when the context lacks base-vertex draws,
  then validates draw state, instance ranges and the index range before
  recording `Draw_Indexed_Cmd`.
*/
gl_render_pass_draw_indexed :: proc(
    render_pass: Render_Pass,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Contexts without base-vertex draws cannot apply a vertex offset.
    if base_vertex != 0 {
        device_impl := gl_device_get_impl(impl.device, loc)
        if !gl_indexed_base_vertex_supported(&device_impl.caps) {
            gpu_report_validation_error(
                impl.device,
                "non-zero base_vertex requires OpenGL 3.2 or OpenGL ES 3.2",
                loc,
            )
            return
        }
    }
    // Validate draw state, instance ranges and index range before drawing.
    pipeline, ok := gl_render_pass_validate_draw_state(impl, true, true, loc)
    if !ok {
        return
    }
    if !_render_pass_vertex_ranges_validate(
        impl.device,
        &pipeline.base,
        impl.vertex_sizes[:],
        0,
        0,
        first_instance,
        instance_count,
        false,
        loc,
    ) {
        return
    }
    if !_render_pass_index_range_validate(
        impl.device,
        impl.index_format,
        impl.index_buffer_size,
        index_count,
        first_index,
        loc,
    ) {
        return
    }
    // Record the validated indexed draw.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Draw_Indexed_Cmd, loc)
    cmd.index_count = index_count
    cmd.instance_count = instance_count
    cmd.first_index = first_index
    cmd.base_vertex = base_vertex
    cmd.first_instance = first_instance
}

/*
Validates and records a multi-draw indirect call.

Inputs:

- `impl`: Open render-pass implementation.
- `indirect_buffer`: Buffer holding packed indirect draw arguments.
- `indirect_offset`: Byte offset of the argument array.
- `count`: Number of argument records to execute.
- `indexed`: Whether each record is a 20-byte indexed or 16-byte array record.
- `loc`: Caller location.
*/
@(private = "file")
gl_render_pass_record_multi_draw :: proc(
    impl: ^GL_Render_Pass_Impl,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    count: u32,
    indexed: bool,
    loc := #caller_location,
) {
    device_impl := gl_device_get_impl(impl.device, loc)
    if !gl_multi_draw_indirect_supported(&device_impl.caps) {
        gpu_report_validation_error(
            impl.device,
            "multi-draw indirect calls require desktop OpenGL 4.3 or GL_ARB_multi_draw_indirect",
            loc,
        )
        return
    }
    // GL's drawcount is a signed GLsizei.
    if count > u32(0x7FFF_FFFF) {
        gpu_report_validation_error(
            impl.device,
            "multi-draw indirect count exceeds the GL draw-count limit",
            loc,
        )
        return
    }
    if _, state_ok := gl_render_pass_validate_draw_state(impl, indexed, false, loc); !state_ok {
        return
    }
    buffer_impl, buffer_ok := gl_lookup_buffer(impl.device, indirect_buffer, loc)
    if !buffer_ok {
        return
    }
    args_size := u64(20 if indexed else 16)
    if !_render_pass_indirect_binding_validate(
        impl.device,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        indirect_offset,
        u64(count) * args_size,
        loc,
    ) {
        return
    }
    if !gl_render_pass_usage_add_buffer(
        &impl.cmdbuf.pass_scope,
        impl.device,
        buffer_impl,
        indirect_buffer,
        {.Indirect},
        loc,
    ) {
        return
    }
    gl_buffer_add_ref(indirect_buffer, loc)
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Draw_Indirect_Cmd, loc)
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.count = count
    cmd.family = .Draw_Indexed if indexed else .Draw
}

/*
Validates and records a counted multi-draw indirect call.

Inputs:

- `impl`: Open render-pass implementation.
- `indirect_buffer`: Buffer holding packed indirect draw arguments.
- `indirect_offset`: Byte offset of the argument array.
- `count_buffer`: Buffer holding the draw count.
- `count_buffer_offset`: Byte offset of the count value.
- `max_count`: Maximum argument records to consider.
- `indexed`: Whether each record is a 20-byte indexed or 16-byte array record.
- `loc`: Caller location.
*/
@(private = "file")
gl_render_pass_record_multi_draw_count :: proc(
    impl: ^GL_Render_Pass_Impl,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    indexed: bool,
    loc := #caller_location,
) {
    device_impl := gl_device_get_impl(impl.device, loc)
    if !device_has_feature(impl.device, .Multi_Draw_Indirect_Count) {
        gpu_report_validation_error(
            impl.device,
            "multi-draw indirect count requires the [Multi_Draw_Indirect_Count] feature",
            loc,
        )
        return
    }
    if !gl_multi_draw_indirect_count_supported(&device_impl.caps) {
        gpu_report_validation_error(
            impl.device,
            "multi-draw indirect count requires desktop OpenGL 4.6 or GL_ARB_indirect_parameters",
            loc,
        )
        return
    }
    if max_count > u32(0x7FFF_FFFF) {
        gpu_report_validation_error(
            impl.device,
            "multi-draw indirect max_count exceeds the GL draw-count limit",
            loc,
        )
        return
    }
    if _, state_ok := gl_render_pass_validate_draw_state(impl, indexed, false, loc); !state_ok {
        return
    }
    buffer_impl, buffer_ok := gl_lookup_buffer(impl.device, indirect_buffer, loc)
    if !buffer_ok {
        return
    }
    count_impl, count_ok := gl_lookup_buffer(impl.device, count_buffer, loc)
    if !count_ok {
        return
    }
    args_size := u64(20 if indexed else 16)
    if !_render_pass_indirect_binding_validate(
        impl.device,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        indirect_offset,
        u64(max_count) * args_size,
        loc,
    ) {
        return
    }
    if !_render_pass_indirect_binding_validate(
        impl.device,
        count_impl.visible_size,
        count_impl.public_usage,
        count_buffer_offset,
        4,
        loc,
    ) {
        return
    }
    if !gl_render_pass_usage_add_buffer(
        &impl.cmdbuf.pass_scope,
        impl.device,
        buffer_impl,
        indirect_buffer,
        {.Indirect},
        loc,
    ) {
        return
    }
    if !gl_render_pass_usage_add_buffer(
        &impl.cmdbuf.pass_scope,
        impl.device,
        count_impl,
        count_buffer,
        {.Indirect},
        loc,
    ) {
        return
    }
    gl_buffer_add_ref(indirect_buffer, loc)
    gl_buffer_add_ref(count_buffer, loc)
    cmd := command_allocator_allocate(
        &impl.cmdbuf.commands,
        Multi_Draw_Indirect_Count_Cmd,
        loc,
    )
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.count_buffer = count_buffer
    cmd.count_buffer_offset = count_buffer_offset
    cmd.max_count = max_count
    cmd.family = .Draw_Indexed if indexed else .Draw
}

/*
Validates and records a single indirect draw in the pass.

Inputs:

- `impl`: Open render-pass implementation.
- `indirect_buffer`: Buffer holding 16-byte (or 20-byte indexed) arguments.
- `indirect_offset`: Byte offset of the arguments.
- `indexed`: Whether the draw reads indices and a 20-byte argument struct.
- `loc`: Caller location.

Note:

- Requires desktop OpenGL 4.0+ or OpenGL ES 3.1+, valid draw state, an
  `[Indirect]` buffer whose argument struct fits, and records `.Indirect`
  usage before allocating `Draw_Indirect_Cmd`.
*/
@(private = "file")
gl_render_pass_record_indirect :: proc(
    impl: ^GL_Render_Pass_Impl,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    indexed: bool,
    loc := #caller_location,
) {
    device_impl := gl_device_get_impl(impl.device, loc)
    if !gl_indirect_draw_supported(&device_impl.caps) {
        gpu_report_validation_error(
            impl.device,
            "indirect draw calls require OpenGL 4.0 or OpenGL ES 3.1",
            loc,
        )
        return
    }
    if _, state_ok := gl_render_pass_validate_draw_state(impl, indexed, false, loc); !state_ok {
        return
    }
    buffer_impl, buffer_ok := gl_lookup_buffer(impl.device, indirect_buffer, loc)
    if !buffer_ok {
        return
    }
    args_size := u64(20 if indexed else 16)
    if !_render_pass_indirect_binding_validate(
        impl.device,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        indirect_offset,
        args_size,
        loc,
    ) {
        return
    }
    if !gl_render_pass_usage_add_buffer(
        &impl.cmdbuf.pass_scope,
        impl.device,
        buffer_impl,
        indirect_buffer,
        {.Indirect},
        loc,
    ) {
        return
    }
    gl_buffer_add_ref(indirect_buffer, loc)
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Draw_Indirect_Cmd, loc)
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.count = 1
    cmd.family = .Draw_Indexed if indexed else .Draw
}

/*
Validates and records a non-indexed indirect draw.

Inputs:

- `render_pass`: Open render pass.
- `indirect_buffer`: Buffer holding 16-byte draw arguments.
- `indirect_offset`: Byte offset of arguments.
- `loc`: Caller location.
*/
gl_render_pass_draw_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    gl_render_pass_record_indirect(impl, indirect_buffer, indirect_offset, false, loc)
}

/*
Validates and records an indexed indirect draw.

Inputs:

- `render_pass`: Open render pass.
- `indirect_buffer`: Buffer holding 20-byte draw arguments.
- `indirect_offset`: Byte offset of arguments.
- `loc`: Caller location.
*/
gl_render_pass_draw_indexed_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    gl_render_pass_record_indirect(impl, indirect_buffer, indirect_offset, true, loc)
}

/*
Validates and records a multi-draw indirect call.

Inputs:

- `render_pass`: Open render pass.
- `buffer`: Buffer holding draw arguments.
- `offset`: Byte offset of the arguments array.
- `count`: Number of indirect draws.
- `loc`: Caller location.

Note:

- Requires desktop OpenGL 4.3+ or `GL_ARB_multi_draw_indirect`; GLES and
  WebGL2 report a validation error and record no command.
*/
gl_render_pass_multi_draw_indirect :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    gl_render_pass_record_multi_draw(impl, buffer, offset, count, false, loc)
}

/*
Validates and records a multi-draw indexed indirect call.

Inputs:

- `render_pass`: Open render pass.
- `buffer`: Buffer holding indexed draw arguments.
- `offset`: Byte offset of the arguments array.
- `count`: Number of indirect draws.
- `loc`: Caller location.

Note:

- Requires desktop OpenGL 4.3+ or `GL_ARB_multi_draw_indirect`; GLES and
  WebGL2 report a validation error and record no command.
*/
gl_render_pass_multi_draw_indexed_indirect :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    gl_render_pass_record_multi_draw(impl, buffer, offset, count, true, loc)
}

/*
Validates and records a counted multi-draw indirect call.

Inputs:

- `render_pass`: Open render pass.
- `buffer`: Buffer holding draw arguments.
- `offset`: Byte offset of the arguments array.
- `count_buffer`: Buffer holding the draw count.
- `count_buffer_offset`: Byte offset of the count value.
- `max_count`: Maximum draws to execute.
- `loc`: Caller location.

Note:

- Requires the `Multi_Draw_Indirect_Count` feature and desktop OpenGL 4.6+ or
  `GL_ARB_indirect_parameters`; GLES and WebGL2 report a validation error and
  record no command.
*/
gl_render_pass_multi_draw_indirect_count :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    gl_render_pass_record_multi_draw_count(
        impl,
        buffer,
        offset,
        count_buffer,
        count_buffer_offset,
        max_count,
        false,
        loc,
    )
}

/*
Validates and records a counted multi-draw indexed indirect call.

Inputs:

- `render_pass`: Open render pass.
- `buffer`: Buffer holding indexed draw arguments.
- `offset`: Byte offset of the arguments array.
- `count_buffer`: Buffer holding the draw count.
- `count_buffer_offset`: Byte offset of the count value.
- `max_count`: Maximum draws to execute.
- `loc`: Caller location.

Note:

- Requires the `Multi_Draw_Indirect_Count` feature and desktop OpenGL 4.6+ or
  `GL_ARB_indirect_parameters`; GLES and WebGL2 report a validation error and
  record no command.
*/
gl_render_pass_multi_draw_indexed_indirect_count :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    gl_render_pass_record_multi_draw_count(
        impl,
        buffer,
        offset,
        count_buffer,
        count_buffer_offset,
        max_count,
        true,
        loc,
    )
}

/*
Validates and records a timestamp write inside the render pass.

Inputs:

- `render_pass`: Open render pass.
- `query_set`: Timestamp query set receiving the write.
- `query_index`: Query slot to write.
- `loc`: Caller location.

Note:

- Requires the [Timestamp_Query_Inside_Passes] feature, a live timestamp query
  set and an in-range slot; retains the query set for the recorded command.
*/
gl_render_pass_write_timestamp :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Timestamp writes inside passes need the dedicated device feature.
    if !device_has_feature(impl.device, .Timestamp_Query_Inside_Passes) {
        gpu_report_validation_error(
            impl.device,
            "timestamp writes inside passes require the [Timestamp_Query_Inside_Passes] feature",
            loc,
        )
        return
    }
    // Resolve the query set, require the timestamp type and an in-range slot.
    set_impl, ok := gl_lookup_query_set(impl.device, query_set, loc)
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
    if !_query_set_index_validate(impl.device, query_index, set_impl.count, loc) {
        return
    }
    // Record the write and retain the query set for the command.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
    cmd.query_set = query_set
    cmd.query_index = query_index
    gl_query_set_add_ref(query_set, loc)
}

/*
Validates and begins an occlusion query inside the render pass.

Inputs:

- `render_pass`: Open render pass.
- `query_index`: Query slot in the pass's occlusion query set.
- `loc`: Caller location.

Note:

- Requires a pass occlusion query set of type `.Occlusion`, no active query and
  an unused query slot; records `Begin_Occlusion_Query_Cmd`.
*/
gl_render_pass_begin_occlusion_query :: proc(
    render_pass: Render_Pass,
    query_index: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // The pass must carry an occlusion query set of the right type.
    if impl.occlusion_query_set == {} {
        gpu_report_validation_error(impl.device, "render pass has no occlusion query set", loc)
        return
    }
    set_impl, ok := gl_lookup_query_set(impl.device, impl.occlusion_query_set, loc)
    if !ok {
        return
    }
    if set_impl.type != .Occlusion {
        gpu_report_validation_error(impl.device, "occlusion query set has the wrong type", loc)
        return
    }
    if !_query_set_index_validate(impl.device, query_index, set_impl.count, loc) {
        return
    }
    // Only one active query and one use per slot are allowed per pass.
    if impl.has_occlusion_query {
        gpu_report_validation_error(impl.device, "an occlusion query is already active", loc)
        return
    }
    inline_count := min(impl.occlusion_used_count, u32(len(impl.occlusion_used_inline)))
    for i in 0 ..< inline_count {
        if impl.occlusion_used_inline[i] == query_index {
            gpu_report_validation_error(
                impl.device,
                "a query slot can only be used once per render pass",
                loc,
            )
            return
        }
    }
    for used in impl.occlusion_used_overflow {
        if used == query_index {
            gpu_report_validation_error(
                impl.device,
                "a query slot can only be used once per render pass",
                loc,
            )
            return
        }
    }
    // Mark the slot used, activate the query and record the begin command.
    if impl.occlusion_used_count < u32(len(impl.occlusion_used_inline)) {
        impl.occlusion_used_inline[impl.occlusion_used_count] = query_index
        impl.occlusion_used_count += 1
    } else {
        append(&impl.occlusion_used_overflow, query_index)
    }
    impl.has_occlusion_query = true
    impl.active_occlusion_index = query_index
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Begin_Occlusion_Query_Cmd, loc)
    cmd.query_index = query_index
}

/*
Ends the active occlusion query inside the render pass.

Inputs:

- `render_pass`: Open render pass.
- `loc`: Caller location.

Note:

- Reports an error when no occlusion query is active; otherwise records
  `End_Occlusion_Query_Cmd`.
*/
gl_render_pass_end_occlusion_query :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // An end without a matching begin is a validation error.
    if !impl.has_occlusion_query {
        gpu_report_validation_error(impl.device, "no occlusion query is active", loc)
        return
    }
    // Clear the active state and record the end command.
    impl.has_occlusion_query = false
    _ = command_allocator_allocate(&impl.cmdbuf.commands, End_Occlusion_Query_Cmd, loc)
}

/*
Validates and begins a pipeline-statistics query inside the render pass.

Inputs:

- `render_pass`: Open render pass.
- `query_set`: Pipeline-statistics query set (unused).
- `query_index`: Query slot (unused).
- `loc`: Caller location.

Note:

- Pipeline-statistics queries are unsupported by the WebGL2 backend; reports a
  validation error and records no command.
*/
gl_render_pass_begin_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    _ = query_set
    _ = query_index
    // Report the unsupported query type without recording a command.
    gpu_report_validation_error(
        impl.device,
        "pipeline-statistics queries are not supported by the WebGL2 backend",
        loc,
    )
}

/*
Ends a pipeline-statistics query inside the render pass.

Inputs:

- `render_pass`: Open render pass.
- `loc`: Caller location.

Note:

- Pipeline-statistics queries are unsupported by the WebGL2 backend; reports a
  validation error and records no command.
*/
gl_render_pass_end_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Report the unsupported query type without recording a command.
    gpu_report_validation_error(
        impl.device,
        "pipeline-statistics queries are not supported by the WebGL2 backend",
        loc,
    )
}

/*
Executes render bundles in order inside the render pass.

Inputs:

- `render_pass`: Open render pass.
- `bundles`: Render bundles to execute.
- `loc`: Caller location.

Note:

- Bundles that are stale, belong to another device, are incompatible with the
  pass attachments/multiview state or conflict with the pass usage are skipped
  with validation errors.
- Compatible bundles are retained for `Execute_Bundle_Cmd`.
*/
gl_render_pass_execute_bundles :: proc(
    render_pass: Render_Pass,
    bundles: []Render_Bundle,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Validate, usage-check, retain and record each compatible bundle.
    for bundle in bundles {
        if !gl_render_bundle_compatible_with_pass(impl, bundle, loc) {
            continue
        }
        bundle_impl, bundle_ok := gl_render_bundle_lookup(impl.device, bundle, loc)
        if !bundle_ok {
            continue
        }
        conflict: Usage_Conflict
        if !usage_scope_merge_render_bundle(
            &impl.cmdbuf.pass_scope,
            &bundle_impl.scope,
            &conflict,
        ) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages between a render bundle and the pass",
                loc,
            )
            continue
        }
        // Retain the bundle for the recorded replay command.
        gl_render_bundle_add_ref(bundle, loc)
        cmd := command_allocator_allocate(&impl.cmdbuf.commands, Execute_Bundle_Cmd, loc)
        cmd.bundle = bundle
    }
}

/*
Records a debug marker inside the render pass.

Inputs:

- `render_pass`: Open render pass.
- `marker_label`: Marker label text.
- `loc`: Caller location.

Note:

- The label is copied into the command-buffer arena; WebGL2 replay ignores the
  recorded marker.
*/
gl_render_pass_insert_debug_marker :: proc(
    render_pass: Render_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Copy the label into arena storage for the recorded marker command.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = gl_cmdbuf_dup_string(impl.cmdbuf, marker_label)
}

/*
Pushes a debug group inside the render pass.

Inputs:

- `render_pass`: Open render pass.
- `group_label`: Debug group label text.
- `loc`: Caller location.

Note:

- Tracks the push depth so unclosed groups are reported when the pass ends.
*/
gl_render_pass_push_debug_group :: proc(
    render_pass: Render_Pass,
    group_label: string,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Track nesting and record the push with an arena-copied label.
    impl.debug_group_depth += 1
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = gl_cmdbuf_dup_string(impl.cmdbuf, group_label)
}

/*
Pops a debug group inside the render pass.

Inputs:

- `render_pass`: Open render pass.
- `loc`: Caller location.

Note:

- A pop without a matching push reports an underflow error and invalidates the
  pass.
*/
gl_render_pass_pop_debug_group :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !gl_render_pass_check_open(impl, loc) {
        return
    }
    // Reject pops below the bottom of the debug group stack.
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.is_invalid = true
        return
    }
    // Close one nesting level and record the pop command.
    impl.debug_group_depth -= 1
    _ = command_allocator_allocate(&impl.cmdbuf.commands, Pop_Debug_Group_Cmd, loc)
}

/*
Ends the render pass and closes its recorded state.

Inputs:

- `render_pass`: Open render pass.
- `loc`: Caller location.

Note:

- Reports validation errors for active queries and unclosed debug groups.
- An active occlusion query is ended in the command stream so native GL query
  state stays consistent even though the pass is invalid.
- Records the end-of-pass timestamp when configured, clears encoder rendering
  state and drops the per-pass usage scope.
*/
gl_render_pass_end :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    if !impl.is_rendering || impl.is_invalid {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    // Active queries and unclosed debug groups report errors at end.
    if impl.has_occlusion_query || impl.has_statistics_query {
        gpu_report_validation_error(impl.device, "render pass has an active query", loc)
        // Close any still-active occlusion query so GL query state stays
        // consistent with the recorded pass.
        if impl.has_occlusion_query {
            _ = command_allocator_allocate(
                &impl.cmdbuf.commands,
                End_Occlusion_Query_Cmd,
                loc,
            )
            impl.has_occlusion_query = false
        }
    }
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the pass ended",
            loc,
        )
        impl.debug_group_depth = 0
        impl.is_invalid = true
    }
    // Record the pass end before the end-of-pass timestamp write.
    _ = command_allocator_allocate(&impl.cmdbuf.commands, Render_Pass_End_Cmd, loc)
    if impl.has_timestamp_writes &&
       impl.timestamp_writes.end_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED {
        ts := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
        ts.query_set = impl.timestamp_writes.query_set
        ts.query_index = impl.timestamp_writes.end_of_pass_write_index
        gl_query_set_add_ref(ts.query_set, loc)
    }
    // Clear pass/encoder rendering state and drop the pass usage scope.
    impl.is_rendering = false
    encoder_impl := gl_command_encoder_get_impl(impl.encoder, loc)
    encoder_impl.is_rendering = false
    usage_scope_clear(&impl.cmdbuf.pass_scope)
}

/*
Returns the render pass's debug label.

Inputs:

- `render_pass`: Pass whose label is queried.
- `loc`: Caller location.

Returns:

- The owned label string stored on the pass implementation.
*/
gl_render_pass_get_label :: proc(render_pass: Render_Pass, loc := #caller_location) -> string {
    // Return the owned label stored on the pass implementation.
    return gl_render_pass_get_impl(render_pass, loc).label
}

/*
Replaces the render pass's debug label.

Inputs:

- `render_pass`: Pass whose label is replaced.
- `label`: New label text.
- `loc`: Caller location.

Note:

- Clones the new label with the device allocator before freeing the old copy.
*/
gl_render_pass_set_label :: proc(
    render_pass: Render_Pass,
    label: string,
    loc := #caller_location,
) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the render pass's reference count.

Inputs:

- `render_pass`: Render pass to retain.
- `loc`: Caller location.
*/
gl_render_pass_add_ref :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := gl_render_pass_get_impl(render_pass, loc)
    // Retain the render-pass implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 render pass.

Inputs:

- `render_pass`: Render-pass handle whose reference is dropped.
- `loc`: Caller location.

Note:

- Empty/stale handles are ignored; the last reference clears active rendering
  and encoding state, frees query-slot storage and the label, and retires the
  device table entry.
*/
gl_render_pass_release :: proc(render_pass: Render_Pass, loc := #caller_location) {
    if render_pass == {} {
        return
    }
    device_impl := gl_device_get_impl(render_pass.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.render_passes,
        unpack_handle(GL_Render_Pass_Handle, render_pass.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Close active rendering/encoding state on the owning encoder.
        context.allocator = device_impl.allocator
        if impl.is_rendering {
            encoder_impl := gl_command_encoder_get_impl(impl.encoder, loc)
            impl.is_rendering = false
            encoder_impl.is_rendering = false
            encoder_impl.is_encoding = false
        }
        // Free pass-owned query storage and label, then retire the table entry.
        if impl.occlusion_used_overflow != nil {
            delete(impl.occlusion_used_overflow)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.render_passes, impl.handle)
    }
}
