#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"

/*
GLES/WebGL2 command encoders and recorded transfer commands.

An encoder records command-buffer work into a backing `GL_Command_Buffer_Impl`
through the typed command allocator. This file validates and records render-pass
boundaries, debug markers, buffer and texture clears, buffer/texel copies, query
resolves and timestamp writes, retaining a reference to every resource a recorded
command still names. Compute passes are unsupported on WebGL2 and are reported
through the validation callback.
*/

/*
Recorded state for one WebGL2 command encoder.

The shared base carries the device, command buffer, encoding/pass flags and the
reference count; the GLES encoder caches its command-buffer implementation and
tracks debug-group depth and invalidation state.
*/
GL_Command_Encoder_Impl :: struct {
    // Shared encoder fields: device, command buffer and encoding/pass flags.
    using base:        _Command_Encoder_Impl,
    // Key of this encoder in the device command-encoder table.
    handle:            GL_Command_Encoder_Handle,
    // Backing command buffer that stores the recorded commands.
    cmdbuf:            ^GL_Command_Buffer_Impl,
    // Owned debug label text.
    label:             string,
    // Current debug-group nesting depth; finish reports it when non-zero.
    debug_group_depth: u32,
    // Set when encoder recording failed validation.
    invalid:           bool,
}

/*
Resolves a command-encoder handle to its GLES implementation.

Inputs:

- `command_encoder`: Encoder handle to look up in its device table.

Returns:

- Pointer to the live `GL_Command_Encoder_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_command_encoder_get_impl :: #force_inline proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^GL_Command_Encoder_Impl {
    // Resolve through the owning device's command-encoder table.
    device_impl := gl_device_get_impl(command_encoder.device, loc)
    return get_handle_impl(&device_impl.command_encoders, command_encoder.handle, loc)
}

/*
Returns the shared `_Command_Encoder_Impl` portion of a command encoder.

Inputs:

- `command_encoder`: Encoder handle to resolve.

Returns:

- Pointer to the shared encoder header.
*/
@(require_results)
gl_command_encoder_get_internal_impl :: proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^_Command_Encoder_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gl_command_encoder_get_impl(command_encoder, loc).base
}

/*
Returns the encoder's command-buffer temporary arena allocator.

Inputs:

- `command_encoder`: Encoder whose arena is requested.

Returns:

- Allocator backed by the backing command buffer's temp arena.

Note:

- Recording code uses it for payloads that live as long as the command buffer.
*/
@(require_results)
gl_command_encoder_arena_allocator :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> runtime.Allocator {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    // The arena is owned by the command buffer the encoder records into.
    return gl_command_buffer_arena_allocator(impl.command_buffer, loc)
}

/*
Reports an explicit buffer state transition.

Inputs:

- `command_encoder`: Encoder that would receive the barriers.
- `barriers`: Requested transitions.

Note:

- WebGL2 has no explicit buffer barriers: replay uploads shadow copies and
  binds state on demand, so effective transitions are a no-op here.
*/
gl_command_encoder_transition_buffers :: proc(
    command_encoder: Command_Encoder,
    barriers: []Buffer_State_Transition,
    loc := #caller_location,
) {
    // Barriers are implicit in WebGL2, so the request is accepted and dropped.
    _ = command_encoder
    _ = barriers
}

/*
Pass state an encoder operation requires before it may be recorded.

Used by `gl_encoder_check` to reject recording that would conflict with an
active pass.
*/
GL_Encoder_Mode :: enum u8 {
    // No pass may be active.
    None,
    // A compute pass may be started; one may not already be active.
    Compute,
    // A render pass may be started; one may not already be active.
    Render,
}

/*
Validates that the encoder may record an operation for the requested mode.

Inputs:

- `impl`: Encoder implementation being validated.
- `mode`: Pass mode the operation requires.

Returns:

- `true` when the encoder is still recording and the requested pass state is
  compatible with the current encoder state.

Note:

- Reports a validation error describing the first conflict found.
*/
@(require_results)
gl_encoder_check :: proc(
    impl: ^GL_Command_Encoder_Impl,
    mode: GL_Encoder_Mode,
    loc := #caller_location,
) -> bool {
    // A finished encoder accepts no further recording.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return false
    }
    switch mode {
    case .None:
        // Commands outside a pass need an idle encoder.
        if impl.is_rendering {
            gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
            return false
        }
        if impl.is_computing {
            gpu_report_validation_error(impl.device, "command encoder is computing", loc)
            return false
        }
    case .Compute:
        // A compute pass requires an idle encoder.
        if impl.is_rendering {
            gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
            return false
        }
        if impl.is_computing {
            gpu_report_validation_error(impl.device, "command encoder is computing", loc)
            return false
        }
    case .Render:
        // A render pass requires an idle encoder.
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

/*
Creates a command encoder together with its backing command buffer.

Inputs:

- `device`: Device that owns the encoder and command buffer.
- `descriptor`: Encoder descriptor providing the label.

Returns:

- A new `Command_Encoder` handle with recording enabled, or `{}` when the
  allocator cannot publish the encoder.

Note:

- The encoder owns the command buffer's initial reference; finishing hands a new
  reference to the caller and releasing the encoder drops the owned one.
*/
gl_create_command_encoder :: proc(
    device: Device,
    descriptor: Command_Encoder_Descriptor,
    loc := #caller_location,
) -> Command_Encoder {
    device_impl := gl_device_get_impl(device, loc)

    // Publish and initialize the command buffer that stores recorded commands.
    cb_impl, cb_handle := add_impl(&device_impl.command_buffers, GL_Command_Buffer_Impl {
        base = _Command_Buffer_Impl{device = device},
    })
    if cb_impl == nil {
        return {}
    }
    cb_impl.handle = cb_handle
    gl_command_buffer_init(cb_impl, device, device_impl.allocator, loc)
    command_buffer := new_handle(Command_Buffer, device, cb_handle)

    // Publish the encoder with its shared header and backing command buffer.
    encoder_impl, encoder_handle := add_impl(
        &device_impl.command_encoders,
        GL_Command_Encoder_Impl {
            base = _Command_Encoder_Impl {
                device         = device,
                command_buffer = command_buffer,
                is_encoding    = true,
            },
            cmdbuf = cb_impl,
        },
    )
    if encoder_impl == nil {
        // Drop the command buffer again so the failed creation retains nothing.
        gl_command_buffer_release(command_buffer, loc)
        return {}
    }
    // Attach the table key and clone the optional label.
    encoder_impl.handle = encoder_handle
    if descriptor.label != "" {
        encoder_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Command_Encoder, device, encoder_handle)
}

/*
Records the start of a compute pass and opens a compute-pass handle.

Inputs:

- `command_encoder`: Encoder receiving the pass.
- `descriptor`: Compute-pass descriptor with optional timestamp writes and label.
- `resolved`: Resolved core validation state.

Returns:

- A new `Compute_Pass` handle, or a failed-pass tombstone when encoder state,
  descriptor validation or context capability fails.

Note:

- Records `Begin_Compute_Pass_Cmd` and the beginning-of-pass timestamp write
  before opening the pass handle.
*/
gl_command_encoder_begin_compute_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Compute_Pass_Descriptor = {},
    resolved: _Compute_Pass_Descriptor_Impl,
    loc := #caller_location,
) -> Compute_Pass {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !gl_encoder_check(impl, .Compute, loc) {
        return gl_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }
    device_impl := gl_device_get_impl(impl.device, loc)
    if !gl_caps_supports_compute(&device_impl.caps) {
        gpu_report_validation_error(
            impl.device,
            "compute passes are not supported by this GL context",
            loc,
        )
        return gl_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }
    if !resolved.valid {
        return gl_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }
    timestamp_writes: Render_Pass_Timestamp_Writes
    if descriptor.timestamp_writes != nil {
        timestamp_writes = descriptor.timestamp_writes^
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Begin_Compute_Pass_Cmd, loc)
    cmd.timestamp_writes = timestamp_writes
    if timestamp_writes.query_set != {} &&
       timestamp_writes.beginning_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED {
        ts := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
        ts.query_set = timestamp_writes.query_set
        ts.query_index = timestamp_writes.beginning_of_pass_write_index
        gl_query_set_add_ref(timestamp_writes.query_set, loc)
    }
    return gl_compute_pass_begin_impl(impl, command_encoder, descriptor, loc)
}

/*
Records the start of a render pass and opens a render-pass handle.

Inputs:

- `command_encoder`: Encoder receiving the pass.
- `descriptor`: Render pass descriptor with attachments and label.
- `resolved`: Resolved query-validation state from the core path.

Returns:

- A new `Render_Pass` handle, or a failed-pass tombstone when encoder or
  descriptor validation fails.

Note:

- Records a `Begin_Render_Pass_Cmd` with the resolved attachment/query state,
  then the beginning-of-pass timestamp write, and delegates to the render-pass
  begin implementation.
- A rejected pass marks the encoder invalid through the failed-pass tombstone.
*/
gl_command_encoder_begin_render_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Render_Pass_Descriptor,
    resolved: _Render_Pass_Query_Validation,
    loc := #caller_location,
) -> Render_Pass {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    // Reject encoders that are finished or already inside a pass.
    if !gl_encoder_check(impl, .Render, loc) {
        return gl_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }
    if !resolved.valid {
        return gl_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }
    // Backends with extra attachment restrictions validate them before recording.
    if !gl_render_pass_descriptor_validate_backend(impl.device, descriptor, loc) {
        return gl_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }

    // Resolve attachment, query and timestamp state into the recorded form.
    desc := _resolve_render_pass_descriptor(impl.device, descriptor, loc)
    if effective_multiview := gl_render_pass_effective_multiview_mask(desc, loc);
       effective_multiview != 0 {
        desc.multiview_mask = effective_multiview
    }

    // Record the pass begin before its timestamps so replay enters the pass
    // first, matching the Vulkan and D3D11 backends.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Begin_Render_Pass_Cmd, loc)
    cmd.color_attachments = desc.color_attachments
    cmd.depth_stencil_attachment = desc.depth_stencil_attachment
    cmd.multiview_mask = desc.multiview_mask
    cmd.timestamp_writes = desc.timestamp_writes
    cmd.occlusion_query_set = desc.occlusion_query_set
    cmd.width = desc.width
    cmd.height = desc.height

    // Write the beginning-of-pass timestamp, retaining the query set it names.
    if tw, has_tw := desc.timestamp_writes.?; has_tw {
        if tw.beginning_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED {
            ts := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
            ts.query_set = tw.query_set
            ts.query_index = tw.beginning_of_pass_write_index
            gl_query_set_add_ref(tw.query_set, loc)
        }
    }

    return gl_render_pass_begin_impl(impl, command_encoder, desc, descriptor.label, loc)
}

/*
Validates and records a buffer clear command.

Inputs:

- `command_encoder`: Open encoder receiving the clear.
- `buffer`: Destination buffer; must have `Copy_Dst` usage.
- `offset`: Byte offset of the clear range.
- `size`: Clear size or `WHOLE_SIZE`.

Note:

- Requires no active pass, a live destination and 4-byte-aligned offset/size
  within the visible buffer range.
- Records a `Clear_Buffer_Cmd` and retains the destination buffer.
*/
gl_command_encoder_clear_buffer :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !gl_encoder_check(impl, .None, loc) {
        return
    }
    // Resolve the destination and require clear usage.
    buffer_impl, ok := gl_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        return
    }
    if .Copy_Dst not_in buffer_impl.public_usage {
        gpu_report_validation_error(impl.device, "clear buffer requires the [Copy_Dst] usage", loc)
        return
    }
    valid := true
    // The clear range must be 4-byte aligned and start inside the buffer.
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
    // Resolve WHOLE_SIZE and validate the size bounds and alignment.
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
    // Record the cleared range and retain the buffer for replay.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Clear_Buffer_Cmd, loc)
    cmd.dst = buffer
    cmd.offset = offset
    cmd.size = resolved_size
    gl_buffer_add_ref(buffer, loc)
}

/*
Records a buffer clear without public validation.

Inputs:

- `command_encoder`: Open encoder receiving the clear.
- `buffer`: Destination buffer handle.
- `offset`: Byte offset of the clear range.
- `size`: Number of bytes to clear.

Note:

- Intended for internal initialization/clear paths that have already validated
  bounds and usages; no-op when the encoder is not encoding.
- The buffer reference is retained only for a non-empty handle, matching the
  release performed by the retained-command sweep.
*/
gl_command_encoder_clear_buffer_internal :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    // A finished encoder records nothing.
    if !impl.is_encoding {
        return
    }
    // Internal path skips public validation and records directly.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Clear_Buffer_Cmd, loc)
    cmd.dst = buffer
    cmd.offset = offset
    cmd.size = size
    if buffer != {} {
        gl_buffer_add_ref(buffer, loc)
    }
}

/*
Validates and records a texture clear command.

Inputs:

- `command_encoder`: Open encoder receiving the clear.
- `texture`: Destination texture handle.
- `range`: Subresource range to clear.

Note:

- Validates mip/layer ranges, 3D layer constraints and depth/stencil or color
  aspect rules before recording.
- Resolves zero mip/layer counts to the remaining range, records a
  `Clear_Texture_Cmd` and retains the destination texture.
*/
gl_command_encoder_clear_texture :: proc(
    command_encoder: Command_Encoder,
    texture: Texture,
    range: Image_Subresource_Range,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !gl_encoder_check(impl, .None, loc) {
        return
    }
    // Resolve the destination texture and its descriptor.
    tex_impl, ok := gl_lookup_texture(impl.device, texture, loc)
    if !ok {
        return
    }
    desc := tex_impl.desc
    mip_count, layer_count, range_ok := _texture_clear_range_validate(
        impl.device,
        &tex_impl.base,
        range,
        loc,
    )
    if !range_ok {
        return
    }

    // Store the resolved subresource range on the clear command.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Clear_Texture_Cmd, loc)
    cmd.dst = texture
    cmd.subresource_range = range
    cmd.subresource_range.mip_level_count = mip_count
    if desc.dimension == .D3 {
        cmd.subresource_range.array_layer_count = 1
    } else {
        cmd.subresource_range.array_layer_count = layer_count
    }
    gl_texture_add_ref(texture, loc)
}

/*
Validates and records a buffer-to-buffer copy command.

Inputs:

- `command_encoder`: Open encoder receiving the copy.
- `src`: Source buffer with `Copy_Src` usage.
- `src_offset`: Source byte offset.
- `dst`: Destination buffer with `Copy_Dst` usage.
- `dst_offset`: Destination byte offset.
- `size`: Copy byte size.

Note:

- Rejects same-buffer copies, unaligned offsets/sizes, missing usages and
  out-of-bounds source/destination ranges.
- Records `Copy_Buffer_To_Buffer_Cmd` and retains both buffers.
*/
gl_command_encoder_copy_buffer_to_buffer :: proc(
    command_encoder: Command_Encoder,
    src: Buffer,
    src_offset: u64,
    dst: Buffer,
    dst_offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !gl_encoder_check(impl, .None, loc) {
        return
    }
    // Resolve both buffers so their usages and ranges can be validated.
    src_impl, ok := gl_lookup_buffer(impl.device, src, loc)
    if !ok {
        return
    }
    dst_impl, dst_ok := gl_lookup_buffer(impl.device, dst, loc)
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
    // A buffer cannot be copied onto itself, even with disjoint ranges.
    if src == dst {
        gpu_report_validation_error(
            impl.device,
            "copying between a buffer and itself is not allowed",
            loc,
        )
        valid = false
    }
    // Offsets and size must be 4-byte aligned.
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
    // Both ranges must stay inside the visible buffer sizes.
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
    // Record the validated copy and retain both buffers for replay.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Buffer_To_Buffer_Cmd, loc)
    cmd.src = src
    cmd.src_offset = src_offset
    cmd.dst = dst
    cmd.dst_offset = dst_offset
    cmd.size = size
    gl_buffer_add_ref(src, loc)
    gl_buffer_add_ref(dst, loc)
}

/*
Resolves a texel-copy buffer info record and validates its required usage.

Inputs:

- `device`: Device used for lookup and validation.
- `info`: Buffer copy info containing handle and layout.
- `required_use`: Buffer usages that must be present.

Returns:

- `impl`: Live buffer implementation, or `nil` on failure.
- `ok`: `true` when the buffer is live and contains every required usage.

Note:

- Missing usage reports a validation error.
*/
@(require_results)
gl_validate_texel_buffer_info :: proc(
    device: Device,
    info: Texel_Copy_Buffer_Info,
    required_use: Buffer_Usages,
    loc := #caller_location,
) -> (
    impl: ^GL_Buffer_Impl,
    ok: bool,
) {
    // Resolve the buffer and require every bit of the requested usage.
    buffer_impl, buffer_ok := gl_lookup_buffer(device, info.buffer, loc)
    if !buffer_ok {
        return nil, false
    }
    if (required_use & buffer_impl.public_usage) != required_use {
        gpu_report_validation_error(device, "buffer is missing the required copy usage", loc)
        return nil, false
    }
    return buffer_impl, true
}

/*
Validates and records a buffer-to-texture texel copy command.

Inputs:

- `command_encoder`: Open encoder receiving the copy.
- `source`: Source buffer info; requires `Copy_Src` usage.
- `destination`: Destination texture info; requires `Copy_Dst` usage.
- `copy_size`: Copy extent in texels.

Note:

- Validates handle liveness and layout through shared core validation,
  records `Copy_Buffer_To_Texture_Cmd` and retains the buffer and texture.
*/
gl_command_encoder_copy_buffer_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Buffer_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !gl_encoder_check(impl, .None, loc) {
        return
    }
    // Resolve the source buffer and destination texture with usage checks.
    buffer_impl, buf_ok := gl_validate_texel_buffer_info(impl.device, source, {.Copy_Src}, loc)
    if !buf_ok {
        return
    }
    tex_impl, tex_ok := gl_lookup_texture(impl.device, destination.texture, loc)
    if !tex_ok {
        return
    }
    if !_texture_buffer_copy_validate(
        impl.device,
        destination.texture,
        &tex_impl.base,
        source.buffer,
        &buffer_impl.base,
        destination,
        source,
        copy_size,
        true,
        loc,
    ) {
        return
    }
    // Record the validated copy and retain both resources for replay.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Buffer_To_Texture_Cmd, loc)
    cmd.src = source
    cmd.dst = destination
    cmd.size = copy_size
    gl_buffer_add_ref(source.buffer, loc)
    gl_texture_add_ref(destination.texture, loc)
}

/*
Validates and records a texture-to-buffer texel copy command.

Inputs:

- `command_encoder`: Open encoder receiving the copy.
- `source`: Source texture info; requires `Copy_Src` usage.
- `destination`: Destination buffer info; requires `Copy_Dst` usage.
- `copy_size`: Copy extent in texels.

Note:

- Validates handle liveness and layout through shared core validation,
  records `Copy_Texture_To_Buffer_Cmd` and retains the texture and buffer.
*/
gl_command_encoder_copy_texture_to_buffer :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Buffer_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !gl_encoder_check(impl, .None, loc) {
        return
    }
    // Resolve the source texture and destination buffer with usage checks.
    tex_impl, tex_ok := gl_lookup_texture(impl.device, source.texture, loc)
    if !tex_ok {
        return
    }
    buffer_impl, buf_ok := gl_validate_texel_buffer_info(
        impl.device,
        destination,
        {.Copy_Dst},
        loc,
    )
    if !buf_ok {
        return
    }
    if !_texture_buffer_copy_validate(
        impl.device,
        source.texture,
        &tex_impl.base,
        destination.buffer,
        &buffer_impl.base,
        source,
        destination,
        copy_size,
        false,
        loc,
    ) {
        return
    }
    // Record the validated copy and retain both resources for replay.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Texture_To_Buffer_Cmd, loc)
    cmd.src = source
    cmd.dst = destination
    cmd.size = copy_size
    gl_texture_add_ref(source.texture, loc)
    gl_buffer_add_ref(destination.buffer, loc)
}

/*
Validates and records a texture-to-texture copy command.

Inputs:

- `command_encoder`: Open encoder receiving the copy.
- `source`: Source texture subresource info.
- `destination`: Destination texture subresource info.
- `copy_size`: Copy extent in texels.

Note:

- Validates usages, sample-count/format/aspect compatibility, mip and layer
  bounds, compressed block alignment and subresource coverage rules.
- Records `Copy_Texture_To_Texture_Cmd` and retains both textures.
*/
gl_command_encoder_copy_texture_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !gl_encoder_check(impl, .None, loc) {
        return
    }
    // Resolve both textures; every compatibility check below uses their
    // descriptors.
    src_impl, src_ok := gl_lookup_texture(impl.device, source.texture, loc)
    if !src_ok {
        return
    }
    dst_impl, dst_ok := gl_lookup_texture(impl.device, destination.texture, loc)
    if !dst_ok {
        return
    }
    if !_texture_copy_texture_validate(
        impl.device,
        source.texture,
        &src_impl.base,
        destination.texture,
        &dst_impl.base,
        source,
        destination,
        copy_size,
        loc,
    ) {
        return
    }
    // Record the validated copy and retain both textures for replay.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Texture_To_Texture_Cmd, loc)
    cmd.src = source
    cmd.dst = destination
    cmd.size = copy_size
    gl_texture_add_ref(source.texture, loc)
    gl_texture_add_ref(destination.texture, loc)
}

/*
Validates and records a query-set resolve command.

Inputs:

- `command_encoder`: Open encoder receiving the resolve.
- `query_set`: Query set to resolve; occlusion or timestamp on WebGL2.
- `first_query`: First query index to resolve.
- `query_count`: Number of queries to resolve.
- `destination`: Destination buffer.
- `destination_offset`: Byte offset in the destination buffer.

Note:

- Validates query type/range, `Query_Resolve` usage, 256-byte destination
  alignment and buffer bounds before recording `Resolve_Query_Set_Cmd`.
- Retains the query set and destination buffer for replay.
*/
gl_command_encoder_resolve_query_set :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    query_count: u32,
    destination: Buffer,
    destination_offset: u64,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !gl_encoder_check(impl, .None, loc) {
        return
    }
    // WebGL2 resolves occlusion and timestamp results only.
    set_impl, set_ok := gl_lookup_query_set(impl.device, query_set, loc)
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
    // Validate the query range before checking destination alignment and size.
    if first_query >= set_impl.count || query_count > set_impl.count - first_query {
        gpu_report_validation_error(impl.device, "query resolve range is out of range", loc)
        return
    }
    buffer_impl, buf_ok := gl_lookup_buffer(impl.device, destination, loc)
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
    // Each result occupies eight bytes; check the total destination range.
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
    // Record the validated resolve and retain both resources for replay.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Resolve_Query_Set_Cmd, loc)
    cmd.query_set = query_set
    cmd.start_query = first_query
    cmd.query_count = query_count
    cmd.destination = destination
    cmd.destination_offset = destination_offset
    gl_query_set_add_ref(query_set, loc)
    gl_buffer_add_ref(destination, loc)
}

/*
Validates and records a timestamp write command.

Inputs:

- `command_encoder`: Open encoder receiving the write.
- `query_set`: Timestamp query set.
- `query_index`: Query index to write.

Note:

- Requires no active pass, the `Timestamp_Query_Inside_Encoders` feature, a live
  timestamp query set and a valid query index.
- Retains the query set for replay.
*/
gl_command_encoder_write_timestamp :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !gl_encoder_check(impl, .None, loc) {
        return
    }
    // Timestamp writes outside a pass are an optional encoder capability.
    if !device_has_feature(impl.device, .Timestamp_Query_Inside_Encoders) {
        gpu_report_validation_error(
            impl.device,
            "command encoder timestamp writes require the " +
            "[Timestamp_Query_Inside_Encoders] feature",
            loc,
        )
        return
    }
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
    // Record the timestamp write and retain the query set for replay.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
    cmd.query_set = query_set
    cmd.query_index = query_index
    gl_query_set_add_ref(query_set, loc)
}

/*
Records a debug marker command while the encoder is open.

Inputs:

- `command_encoder`: Encoder receiving the marker.
- `marker_label`: Marker label copied into command-buffer arena storage.

Note:

- A finished encoder reports a validation error.
*/
gl_command_encoder_insert_debug_marker :: proc(
    command_encoder: Command_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    // Copy the marker label into the command buffer's arena and record it.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = gl_cmdbuf_dup_string(impl.cmdbuf, marker_label)
}

/*
Records a debug-group pop command while the encoder is open.

Inputs:

- `command_encoder`: Encoder whose debug-group stack is popped.

Note:

- A finished encoder reports a validation error.
- Popping an empty stack reports a validation error and marks the encoder
  invalid.
*/
gl_command_encoder_pop_debug_group :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    // Popping an empty debug group invalidates the encoder.
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.invalid = true
        return
    }
    impl.debug_group_depth -= 1
    _ = command_allocator_allocate(&impl.cmdbuf.commands, Pop_Debug_Group_Cmd, loc)
}

/*
Records a debug-group push command while the encoder is open.

Inputs:

- `command_encoder`: Encoder receiving the group.
- `group_label`: Group label copied into command-buffer arena storage.

Note:

- A finished encoder reports a validation error; nesting depth is tracked for
  finish-time validation.
*/
gl_command_encoder_push_debug_group :: proc(
    command_encoder: Command_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    // Track nesting and record the group label in command-buffer arena storage.
    impl.debug_group_depth += 1
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = gl_cmdbuf_dup_string(impl.cmdbuf, group_label)
}

/*
Finishes recording and returns the underlying command buffer.

Inputs:

- `command_encoder`: Encoder to finish.
- `descriptor`: Optional command-buffer descriptor (currently unused).

Returns:

- The recorded `Command_Buffer`, or `{}` when the encoder is already finished,
  still has an active pass, or is invalid.

Note:

- An unclosed debug group reports a validation error.
- Retains a command-buffer reference for the caller and marks the encoder
  finished; the encoder keeps its own reference until it is released.
*/
gl_command_encoder_finish :: proc(
    command_encoder: Command_Encoder,
    descriptor: Command_Buffer_Descriptor = {},
    loc := #caller_location,
) -> Command_Buffer {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    _ = descriptor
    // Reject finished encoders and encoders with active passes.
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
    // Close recording and hand the caller its own command-buffer reference.
    impl.is_encoding = false
    gl_command_buffer_add_ref(impl.command_buffer, loc)
    return impl.command_buffer
}

/*
Returns the command encoder's debug label.

Inputs:

- `command_encoder`: Encoder whose label is queried.

Returns:

- The stored label string.
*/
gl_command_encoder_get_label :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the encoder implementation.
    return gl_command_encoder_get_impl(command_encoder, loc).label
}

/*
Replaces the command encoder's debug label.

Inputs:

- `command_encoder`: Encoder whose label is replaced.
- `label`: New label text; an empty string clears the stored label.

Note:

- The replacement is cloned before the old label is freed, so passing the
  current label back in is safe.
*/
gl_command_encoder_set_label :: proc(
    command_encoder: Command_Encoder,
    label: string,
    loc := #caller_location,
) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the command encoder's reference count.

Inputs:

- `command_encoder`: Encoder to retain.

Note:

- Balance with `gl_command_encoder_release`.
*/
gl_command_encoder_add_ref :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    impl := gl_command_encoder_get_impl(command_encoder, loc)
    // Retain the encoder implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 command encoder.

Inputs:

- `command_encoder`: Encoder handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference stops recording, releases the owned command buffer, frees
  the label and retires the device table entry.
*/
gl_command_encoder_release :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    // Empty handles name no live encoder.
    if command_encoder == {} {
        return
    }
    device_impl := gl_device_get_impl(command_encoder.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.command_encoders,
        unpack_handle(GL_Command_Encoder_Handle, command_encoder.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Stop recording, drop the command-buffer ref, label and table entry.
        context.allocator = device_impl.allocator
        impl.is_encoding = false
        if impl.command_buffer != {} {
            gl_command_buffer_release(impl.command_buffer, loc)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.command_encoders, impl.handle)
    }
}
