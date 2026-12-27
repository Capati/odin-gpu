#+build windows
#+vet explicit-allocators
package gpu

import "base:runtime"
import hm "core:container/handle_map"
import "core:strings"

/*
D3D11 command encoders and recorded transfer commands.

An encoder records command-buffer work into a backing `D3D11_Command_Buffer_Impl`
through a typed command allocator. This file validates and records compute/
render pass boundaries, debug markers, clears, buffer/texture copies, query
resolves and timestamps, while helpers validate resource liveness, copy
alignment and texture/buffer texel-copy layout rules.
*/

/*
Handle identifying a command encoder in the D3D11 device table.
*/
D3D11_Command_Encoder_Handle :: distinct hm.Handle64
/*
Handle-to-implementation table for D3D11 command encoders.
*/
D3D11_DHM_Command_Encoders   :: DHM_Resource(
    D3D11_Command_Encoder_Impl,
    D3D11_Command_Encoder_Handle,
)

/*
Recorded state for one D3D11 command encoder.

The shared base carries device, command-buffer, encoding flags and references;
the Vulkan-style backend caches its command-buffer implementation and tracks
debug-group depth and invalidation state.
*/
D3D11_Command_Encoder_Impl :: struct {
    // Shared encoder fields: device, command buffer, active encoding/pass state.
    using base:        _Command_Encoder_Impl,
    // Key of this encoder in the device command encoder table.
    handle:            D3D11_Command_Encoder_Handle,
    // Backing command buffer that stores the recorded commands.
    cmdbuf:            ^D3D11_Command_Buffer_Impl,
    // Owned debug label text.
    label:             string,
    // Current debug-group nesting depth; finish requires it to be zero.
    debug_group_depth: u32,
    // Set when encoder recording failed validation.
    invalid:           bool,
}

/*
Resolves a command encoder handle to its D3D11 implementation.

Inputs:

- `command_encoder`: Encoder handle to look up in its device table.

Returns:

- Pointer to the live `D3D11_Command_Encoder_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
d3d11_command_encoder_get_impl :: #force_inline proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^D3D11_Command_Encoder_Impl {
    // Resolve through the owning device's command encoder table.
    device_impl := d3d11_device_get_impl(command_encoder.device, loc)
    return get_handle_impl(&device_impl.command_encoders, command_encoder.handle, loc)
}

/*
Returns the shared `_Command_Encoder_Impl` portion of a command encoder.

Inputs:

- `command_encoder`: Encoder handle to resolve.

Returns:

- Pointer to the shared encoder header.

Note:

- Panics through `d3d11_command_encoder_get_impl` when invalid.
*/
@(require_results)
d3d11_command_encoder_get_internal_impl :: proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^_Command_Encoder_Impl {
    // The shared encoder header is embedded in the D3D11 implementation.
    return &d3d11_command_encoder_get_impl(command_encoder, loc).base
}

/*
Returns the command-buffer arena allocator used by the encoder.

Inputs:

- `command_encoder`: Encoder whose command-buffer arena is queried.

Returns:

- Allocator backed by the encoder's command-buffer temp arena.
*/
@(require_results)
d3d11_command_encoder_arena_allocator :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> runtime.Allocator {
    // Delegate to the backing command buffer's temp arena.
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    return d3d11_command_buffer_arena_allocator(impl.command_buffer, loc)
}

/*
Handles a backend transition request for recorded buffer barriers.

Inputs:

- `command_encoder`: Encoder receiving the transitions.
- `barriers`: Buffer state transitions requested by the caller.

Note:

- D3D11 has no explicit buffer-transition recordings, so this hook is a no-op.
*/
d3d11_command_encoder_transition_buffers :: proc(
    command_encoder: Command_Encoder,
    barriers: []Buffer_State_Transition,
    loc := #caller_location,
) {
    // D3D11 orders accesses through resource trackers, not explicit barriers.
    _ = barriers
}

/*
Command encoder recording-mode check passed to `d3d11_encoder_check`.

Selects which pass modes must currently be inactive before a call is allowed.
*/
enum_d3d11_encoder_mode :: enum u8 {
    // Command allowed only when neither a render nor compute pass is active.
    None,
    // Command belongs to a compute pass; rendering and nested compute fail.
    Compute,
    // Command belongs to a render pass; computing and nested render fail.
    Render,
}

/*
Validates the encoder's live recording state for a new command.

Inputs:

- `impl`: Encoder implementation to check.
- `mode`: Required recording mode (none, compute or render).

Returns:

- `true` when the encoder is encoding and no conflicting pass is active;
  `false` after reporting a validation error.

Note:

- Finished encoders, active rendering/compute passes and repeated pass modes are
  rejected through device validation errors.
*/
@(require_results)
d3d11_encoder_check :: proc(
    impl: ^D3D11_Command_Encoder_Impl,
    mode: enum_d3d11_encoder_mode,
    loc := #caller_location,
) -> bool {
    // A finished encoder rejects every recorded command.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return false
    }
    switch mode {
    case .None:
        // General commands require both pass modes to be inactive.
        if impl.is_rendering {
            gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
            return false
        }
        if impl.is_computing {
            gpu_report_validation_error(impl.device, "command encoder is computing", loc)
            return false
        }
    case .Compute:
        // Compute work cannot nest or cross into a render pass.
        if impl.is_rendering {
            gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
            return false
        }
        if impl.is_computing {
            gpu_report_validation_error(impl.device, "command encoder is computing", loc)
            return false
        }
    case .Render:
        // Render work cannot nest or cross into a compute pass.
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
Resolves and validates a buffer for encoder use.

Inputs:

- `device`: Encoder device that must own the buffer.
- `buffer`: Buffer handle to resolve.

Returns:

- `impl`: Live D3D11 buffer implementation, or `nil` when invalid.
- `ok`: `true` when the buffer is live, owned by `device` and not destroyed.

Note:

- Empty, stale, cross-device and destroyed buffers report validation errors.
*/
@(require_results)
d3d11_lookup_buffer :: proc(
    device: Device,
    buffer: Buffer,
    loc := #caller_location,
) -> (
    impl: ^D3D11_Buffer_Impl,
    ok: bool,
) {
    // Empty handles cannot name a live buffer.
    if buffer == {} {
        gpu_report_validation_error(device, "buffer is not a live buffer", loc)
        return nil, false
    }
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    impl = dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(D3D11_Buffer_Handle, buffer.handle),
    )
    // Stale, foreign-device and destroyed buffers fail lookup.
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

/*
Resolves and validates a texture for encoder use.

Inputs:

- `device`: Encoder device that must own the texture.
- `texture`: Texture handle to resolve.

Returns:

- `impl`: Live D3D11 texture implementation, or `nil` when invalid.
- `ok`: `true` when the texture is live, owned by `device` and not destroyed.

Note:

- Empty, stale, cross-device and destroyed textures report validation errors.
*/
@(require_results)
d3d11_lookup_texture :: proc(
    device: Device,
    texture: Texture,
    loc := #caller_location,
) -> (
    impl: ^D3D11_Texture_Impl,
    ok: bool,
) {
    // Empty handles cannot name a live texture.
    if texture == {} {
        gpu_report_validation_error(device, "texture is not a live texture", loc)
        return nil, false
    }
    device_impl := d3d11_device_get_impl(texture.device, loc)
    impl = dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(D3D11_Texture_Handle, texture.handle),
    )
    // Stale, foreign-device and destroyed textures fail lookup.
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

/*
Resolves and validates a query set for encoder use.

Inputs:

- `device`: Encoder device that must own the query set.
- `query_set`: Query-set handle to resolve.
- `expected_type`: Query type required when `check_type` is true.
- `check_type`: Whether to enforce `expected_type`.

Returns:

- `impl`: Live D3D11 query-set implementation, or `nil` when invalid.
- `ok`: `true` when the set is live, owned by `device`, not destroyed and (if
  checked) has the expected type.

Note:

- Empty, stale, cross-device, destroyed and wrong-type sets report validation
  errors.
*/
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
    // Empty handles cannot name a live query set.
    if query_set == {} {
        gpu_report_validation_error(device, "query set is not a live query set", loc)
        return nil, false
    }
    device_impl := d3d11_device_get_impl(query_set.device, loc)
    impl = dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(D3D11_Query_Set_Handle, query_set.handle),
    )
    // Stale, foreign-device, destroyed and mismatched-type sets fail lookup.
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

/*
Validates timestamp-write configuration against the encoder device.

Inputs:

- `device`: Device used for lookup and validation.
- `writes`: Timestamp-writes structure from a pass descriptor.

Returns:

- `true` when the configuration is valid; `false` after reporting a validation
  error.

Note:

- Empty or foreign-device query sets are forwarded to the shared validator with
  no implementation; live local sets pass their destroyed flag and query count.
*/
@(require_results)
d3d11_validate_timestamp_writes :: proc(
    device: Device,
    writes: Render_Pass_Timestamp_Writes,
    loc := #caller_location,
) -> bool {
    // Invalid or foreign sets fall through to the shared tombstone validator.
    if writes.query_set == {} || writes.query_set.device != device {
        return _query_set_timestamp_writes_validate(device, writes, nil, false, 0, loc)
    }
    device_impl := d3d11_device_get_impl(device, loc)
    set_impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(D3D11_Query_Set_Handle, writes.query_set.handle),
    )
    if set_impl == nil {
        return _query_set_timestamp_writes_validate(device, writes, nil, false, 0, loc)
    }
    // Live local sets pass their destroyed state and query count.
    return _query_set_timestamp_writes_validate(
        device,
        writes,
        &set_impl.base,
        !set_impl.destroyed,
        set_impl.count,
        loc,
    )
}

/*
Creates a command encoder and its backing command buffer.

Inputs:

- `device`: Device that will own the encoder.
- `descriptor`: Encoder descriptor providing the label.

Returns:

- A new `Command_Encoder` handle with recording enabled.

Note:

- Allocates and initializes a command buffer, publishes the encoder table entry,
  clones the label and returns a handle wrapping the encoder.
*/
d3d11_create_command_encoder :: proc(
    device: Device,
    descriptor: Command_Encoder_Descriptor,
    loc := #caller_location,
) -> Command_Encoder {
    device_impl := d3d11_device_get_impl(device, loc)

    // Allocate and initialize the command buffer that stores recorded commands.
    cb_impl, cb_handle := add_impl(&device_impl.command_buffers, D3D11_Command_Buffer_Impl {
        base = _Command_Buffer_Impl{device = device},
    })
    d3d11_command_buffer_init(cb_impl, device, device_impl.allocator, loc)
    command_buffer := new_handle(Command_Buffer, device, cb_handle)

    // Publish the encoder with its shared header and backing command buffer.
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
    // Clone the label onto the encoder and return the public handle.
    encoder_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    return new_handle(Command_Encoder, device, encoder_handle)
}

/*
Records the start of a compute pass and opens a compute-pass handle.

Inputs:

- `command_encoder`: Encoder receiving the pass.
- `descriptor`: Compute pass descriptor (optional timestamp writes).
- `resolved`: Resolved compute-pass validation state from the core path.

Returns:

- A new `Compute_Pass` handle, or a failed-pass tombstone when encoder state or
  descriptor validation fails.

Note:

- Records a `Begin_Compute_Pass_Cmd` carrying timestamp writes before delegating
  to the compute-pass begin implementation.
*/
d3d11_command_encoder_begin_compute_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Compute_Pass_Descriptor = {},
    resolved: _Compute_Pass_Descriptor_Impl,
    loc := #caller_location,
) -> Compute_Pass {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .Compute, loc) {
        return d3d11_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }
    // Timestamp writes were already validated in core; keep the failed-pass
    // tombstone when the shared validator rejected them.
    if !resolved.valid {
        return d3d11_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }
    // Read optional timestamp writes and record the begin command.
    timestamp_writes: Render_Pass_Timestamp_Writes
    if descriptor.timestamp_writes != nil {
        timestamp_writes = descriptor.timestamp_writes^
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Begin_Compute_Pass_Cmd, loc)
    cmd.timestamp_writes = timestamp_writes
    // Open the compute pass handle over the encoder.
    return d3d11_compute_pass_begin_impl(impl, command_encoder, descriptor, loc)
}

/*
Records the start of a render pass and opens a render-pass handle.

Inputs:

- `command_encoder`: Encoder receiving the pass.
- `descriptor`: Render pass descriptor with attachments and labels.
- `resolved`: Resolved query-validation state from the core path.

Returns:

- A new `Render_Pass` handle, or a failed-pass tombstone when encoder/pass state
  is invalid.

Note:

- Resolves the descriptor, records a `Begin_Render_Pass_Cmd` with resolved
  attachment/query/timestamp state and delegates to the render-pass begin
  implementation.
*/
d3d11_command_encoder_begin_render_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Render_Pass_Descriptor,
    resolved: _Render_Pass_Query_Validation,
    loc := #caller_location,
) -> Render_Pass {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    if !d3d11_encoder_check(impl, .Render, loc) {
        return d3d11_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }
    if !resolved.valid {
        return d3d11_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }

    // Resolve attachment/query state and record the begin command.
    desc := _resolve_render_pass_descriptor(impl.device, descriptor, loc)

    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Begin_Render_Pass_Cmd, loc)
    cmd.color_attachments = desc.color_attachments
    cmd.depth_stencil_attachment = desc.depth_stencil_attachment
    cmd.multiview_mask = desc.multiview_mask
    cmd.timestamp_writes = desc.timestamp_writes
    cmd.occlusion_query_set = desc.occlusion_query_set
    cmd.width = desc.width
    cmd.height = desc.height

    // Open the render pass handle over the encoder.
    return d3d11_render_pass_begin_impl(impl, command_encoder, desc, descriptor.label, loc)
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
- Folds the global usage scope, retains a command-buffer reference and marks the
  encoder finished.
*/
d3d11_command_encoder_finish :: proc(
    command_encoder: Command_Encoder,
    descriptor: Command_Buffer_Descriptor = {},
    loc := #caller_location,
) -> Command_Buffer {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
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
    // Close recording, flush usage into the command buffer and retain it.
    impl.is_encoding = false
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
    d3d11_command_buffer_add_ref(impl.command_buffer, loc)
    return impl.command_buffer
}

/*
Records a debug marker command while the encoder is open.

Inputs:

- `command_encoder`: Encoder receiving the marker.
- `marker_label`: Marker label copied into command-buffer arena storage.

Note:

- A finished encoder reports a validation error.
*/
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
    // Copy the marker label into the command buffer's arena and record it.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = d3d11_cmdbuf_dup_string(impl.cmdbuf, marker_label)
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
d3d11_command_encoder_pop_debug_group :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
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
    // Track nesting and record the group label in command-buffer arena storage.
    impl.debug_group_depth += 1
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = d3d11_cmdbuf_dup_string(impl.cmdbuf, group_label)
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
- Records a `Clear_Buffer_Cmd` and folds the global usage scope.
*/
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
    // Resolve the destination and require clear usage.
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
    // Resolve WHOLE_SIZE and validate offset/size bounds and alignment.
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
    // Record the cleared range and flush pending usage state.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Clear_Buffer_Cmd, loc)
    cmd.dst = buffer
    cmd.offset = offset
    cmd.size = resolved_size
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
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
*/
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
    // Internal path skips public validation and records directly.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Clear_Buffer_Cmd, loc)
    cmd.dst = buffer
    cmd.offset = offset
    cmd.size = size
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
  `Clear_Texture_Cmd` and folds the global usage scope.
*/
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
    // Resolve the destination texture and its descriptor.
    tex_impl, ok := d3d11_lookup_texture(impl.device, texture, loc)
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
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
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
- Records `Copy_Buffer_To_Buffer_Cmd` and folds the global usage scope.
*/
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
    // Resolve both buffers and validate their usages and ranges.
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
    // Record the validated copy and flush pending usage state.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Buffer_To_Buffer_Cmd, loc)
    cmd.src = src
    cmd.src_offset = src_offset
    cmd.dst = dst
    cmd.dst_offset = dst_offset
    cmd.size = size
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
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
d3d11_validate_texel_buffer_info :: proc(
    device: Device,
    info: Texel_Copy_Buffer_Info,
    required_use: Buffer_Usages,
    loc := #caller_location,
) -> (
    impl: ^D3D11_Buffer_Impl,
    ok: bool,
) {
    // Resolve the buffer and require every bit of the requested usage.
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

/*
Validates and records a buffer-to-texture copy command.

Inputs:

- `command_encoder`: Open encoder receiving the copy.
- `source`: Source buffer info; requires `Copy_Src` usage.
- `destination`: Destination texture info; requires `Copy_Dst` usage.
- `copy_size`: Copy extent in texels.

Note:

- Validates handle liveness and layout through shared core validation,
  records `Copy_Buffer_To_Texture_Cmd` and folds the global usage scope.
*/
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
    // Resolve source buffer and destination texture with usage checks.
    buffer_impl, buf_ok := d3d11_validate_texel_buffer_info(impl.device, source, {.Copy_Src}, loc)
    if !buf_ok {
        return
    }
    tex_impl, tex_ok := d3d11_lookup_texture(impl.device, destination.texture, loc)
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
    // Record the validated copy and flush pending usage state.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Buffer_To_Texture_Cmd, loc)
    cmd.src = source
    cmd.dst = destination
    cmd.size = copy_size
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

/*
Validates and records a texture-to-buffer copy command.

Inputs:

- `command_encoder`: Open encoder receiving the copy.
- `source`: Source texture info; requires `Copy_Src` usage.
- `destination`: Destination buffer info; requires `Copy_Dst` usage.
- `copy_size`: Copy extent in texels.

Note:

- Validates handle liveness and layout through shared core validation,
  records `Copy_Texture_To_Buffer_Cmd` and folds the global usage scope.
*/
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
    // Resolve source texture and destination buffer with usage checks.
    tex_impl, tex_ok := d3d11_lookup_texture(impl.device, source.texture, loc)
    if !tex_ok {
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
    // Record the validated copy and flush pending usage state.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Texture_To_Buffer_Cmd, loc)
    cmd.src = source
    cmd.dst = destination
    cmd.size = copy_size
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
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
  bounds, multisampled/depth-stencil whole-subresource rules, overlap and
  compressed block alignment.
- Records `Copy_Texture_To_Texture_Cmd` and folds the global usage scope.
*/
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
    // Resolve both textures; all compatibility checks below use their descriptors.
    src_impl, src_ok := d3d11_lookup_texture(impl.device, source.texture, loc)
    if !src_ok {
        return
    }
    dst_impl, dst_ok := d3d11_lookup_texture(impl.device, destination.texture, loc)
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
    // Record the validated copy and flush pending usage state.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Copy_Texture_To_Texture_Cmd, loc)
    cmd.src = source
    cmd.dst = destination
    cmd.size = copy_size
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

/*
Validates and records a query-set resolve command.

Inputs:

- `command_encoder`: Open encoder receiving the resolve.
- `query_set`: Query set to resolve; occlusion, timestamp or pipeline statistics.
- `first_query`: First query index to resolve.
- `query_count`: Number of queries to resolve.
- `destination`: Destination buffer.
- `destination_offset`: Byte offset in the destination buffer.

Note:

- Validates query type/range, `Query_Resolve` usage, 256-byte destination
  alignment and buffer bounds before recording `Resolve_Query_Set_Cmd`.
*/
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
    // Resolve the query set without a type check, then allow resolve types.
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
    // Validate the query range before checking destination alignment and size.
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
    // Record the validated query resolve and flush pending usage state.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Resolve_Query_Set_Cmd, loc)
    cmd.query_set = query_set
    cmd.start_query = first_query
    cmd.query_count = query_count
    cmd.destination = destination
    cmd.destination_offset = destination_offset
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
}

/*
Validates and records a timestamp write command.

Inputs:

- `command_encoder`: Open encoder receiving the write.
- `query_set`: Timestamp query set.
- `query_index`: Query index to write.

Note:

- Requires no active pass, a live timestamp query set and a valid query index.
*/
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
    if !_query_set_index_validate(impl.device, query_index, set_impl.count, loc) {
        return
    }
    // Record the timestamp write for replay.
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
    cmd.query_set = query_set
    cmd.query_index = query_index
}

/*
Returns the command encoder's debug label.

Inputs:

- `command_encoder`: Encoder whose label is queried.

Returns:

- The stored label string.
*/
d3d11_command_encoder_get_label :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the encoder implementation.
    return d3d11_command_encoder_get_impl(command_encoder, loc).label
}

/*
Replaces the command encoder's debug label.

Inputs:

- `command_encoder`: Encoder whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed, so passing the
  current label back in is safe.
*/
d3d11_command_encoder_set_label :: proc(
    command_encoder: Command_Encoder,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the command encoder's reference count.

Inputs:

- `command_encoder`: Encoder to retain.

Note:

- Balance with `d3d11_command_encoder_release`.
*/
d3d11_command_encoder_add_ref :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    impl := d3d11_command_encoder_get_impl(command_encoder, loc)
    // Retain the encoder implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 command encoder.

Inputs:

- `command_encoder`: Encoder handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference clears encoding state, releases the owned command buffer,
  frees the label and retires the device table entry.
*/
d3d11_command_encoder_release :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    // Empty handles name no live encoder.
    if command_encoder == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(command_encoder.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.command_encoders,
        unpack_handle(D3D11_Command_Encoder_Handle, command_encoder.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Stop recording, drop the command-buffer ref, label and table entry.
        impl.is_encoding = false
        if impl.command_buffer != {} {
            d3d11_command_buffer_release(impl.command_buffer, loc)
        }
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.command_encoders, impl.handle)
    }
}
