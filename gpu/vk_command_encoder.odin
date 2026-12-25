#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import hm "core:container/handle_map"
import "core:mem/virtual"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan command-encoder recording.

A `Command_Encoder` owns one acquired command-buffer slot and records its work
directly into Vulkan command buffers instead of building a command transcript.
Passes isolate their commands so the barriers derived from their usage scope can
be submitted just ahead of them, while transfer commands flush the transitions
for the command they are about to record. Debug labels live in the device label
store, and releasing an unfinished encoder cancels the unsubmitted recording
through the command-buffer wrapper.
*/

/*
Handle into the device's command-encoder table.

The generation-tagged handle maps a public `Command_Encoder` to its
`VK_Command_Encoder_Impl`. Stale or recycled handles are rejected when an
implementation is resolved through the table.
*/
VK_Command_Encoder_Handle :: distinct hm.Handle64

/*
Backend state for one live command encoder.

The embedded `base` holds the shared device, owning command-buffer handle,
reference count and pass-state flags. The Vulkan fields keep the acquired
command-buffer slot, the handle-table identity and the encoder-local debug
group depth and validity state.
*/
VK_Command_Encoder_Impl :: struct {
    // Shared device, command buffer and recording state.
    using base: _Command_Encoder_Impl,

    // Command-buffer slot this encoder records into.
    cmdbuf:            ^VK_Command_Buffer_Impl,
    // Handle identifying this entry in the device command-encoder table.
    handle:            VK_Command_Encoder_Handle,
    // Nesting depth of debug groups pushed on the encoder itself.
    debug_group_depth: u32,
    // A refused pass begin or an invalid pass end poisons the recording: every
    // later `finish` is refused, though a pass may still be opened and closed.
    invalid:           bool,
}

/*
Wrapper that owns one reference to an acquired command-buffer slot.

The public `Command_Encoder` holds one reference through the encoder's
`command_buffer`, and `finish` hands another reference to the caller. The
`encoder` field is a weak back-reference used only for lookups.
*/
VK_Command_Encoder_Wrapper :: struct {
    // Device whose submit context owns the slot.
    device:     Device,
    // Slot index in the submit context's buffer array.
    slot_index: u32,
    // Handle-table identity of this command buffer wrapper.
    handle:     VK_Command_Encoder_Handle,
    // Shared reference count owned by the encoder and returned command buffers.
    ref:        Ref_Count_Type,
}

/*
Creates a command encoder and starts recording into a freshly acquired slot.

The encoder starts in the encoding state with no pass open. Its command buffer
is created as an encoder-owned reference; `vk_command_encoder_finish` adds a
second reference for the caller that receives the finished buffer. The debug
label is stored on the encoder and later copied to the command buffer from the
finish descriptor.

Inputs:

- `device`: Device that owns the new encoder.
- `descriptor`: Public encoder description, including its debug label.
- `loc`: Caller location forwarded to validation and lookup helpers.

Returns:

- A live `Command_Encoder` handle.
*/
@(require_results)
vk_create_command_encoder :: proc(
    device: Device,
    descriptor: Command_Encoder_Descriptor,
    loc := #caller_location,
) -> Command_Encoder {
    impl := vk_device_get_impl(device, loc)

    // Acquire a slot and open its primary Vulkan command buffer for recording.
    cmdbuf := vk_submit_context_acquire(&impl.submitter, loc)
    vk_command_buffer_begin_recording(cmdbuf, loc)

    // Reserve the table entry and start with no pass active.
    encoder_impl, encoder_handle := add_impl(&impl.command_encoders, VK_Command_Encoder_Impl {
        device       = device,
        cmdbuf       = cmdbuf,
        is_encoding  = true,
        is_rendering = false,
        is_computing = false,
    })

    // Publish the public handle and store its debug label.
    command_encoder := new_handle(Command_Encoder, device, encoder_handle)
    vk_label_set(&impl.labels, .Command_Encoder, pack_handle(encoder_handle), descriptor.label)

    // The wrapper starts with one reference owned by this encoder. Its
    // `encoder` back-reference is weak and only used for lookups.
    _, cmdbuf_handle := add_impl(&impl.command_buffers, VK_Command_Buffer_Wrapper {
        device       = device,
        encoder      = command_encoder,
        buffer_index = cmdbuf.submit_handle.buffer_index,
        submit_id    = cmdbuf.submit_handle.submit_id,
    })

    // The encoder keeps the only strong command-buffer reference until finish
    // hands out another one.
    command_buffer := new_handle(Command_Buffer, device, cmdbuf_handle)
    encoder_impl.command_buffer = command_buffer

    return command_encoder
}

/*
Returns the shared `_Command_Encoder_Impl` fields of a command encoder.

This is the backend hook behind the generic command-encoder API, so generic
code can read the common device and recording state without knowing the
Vulkan-specific implementation type.
*/
@(require_results)
vk_command_encoder_get_internal_impl :: #force_inline proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^_Command_Encoder_Impl {
    return &vk_command_encoder_get_impl(command_encoder, loc).base
}

/*
Resolves a public command encoder to its Vulkan implementation.

Callers must hold a live reference to the encoder while using the returned
pointer; the lookup panics with `loc` for a null, stale or unknown handle.
*/
@(require_results)
vk_command_encoder_get_impl :: #force_inline proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^VK_Command_Encoder_Impl {
    device_impl := vk_device_get_impl(command_encoder.device, loc)
    return get_handle_impl(&device_impl.command_encoders, command_encoder.handle, loc)
}

/*
Records a buffer's usage for a command encoded outside any pass.

The use is merged into the command buffer's global usage scope, which callers
fold into the tracker and clear right after recording the command. A conflict
here means the same buffer is being used two incompatible ways within that one
command, which WebGPU rejects outright.

Inputs:

- `command_encoder`: Encoder whose global scope receives the use.
- `buffer`: Buffer being used; it must already be validated live.
- `uses`: Buffer uses the command performs on `buffer`.
- `conflict_message`: Assertion message used if the merge conflicts.
- `loc`: Caller location attached to the conflict assertion.
*/
vk_command_encoder_track_buffer :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    uses: Buffer_Uses,
    conflict_message: string,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    // Merge into the one-command global scope; the caller folds it after the
    // command is recorded.
    ok := buffer_usage_scope_merge_single(
        &impl.cmdbuf.global_scope.buffers,
        _buffer_tracker_index(buffer, loc),
        buffer,
        uses,
    )
    assert(ok, conflict_message, loc)
}

/*
Validates the timestamp writes of a render or compute pass descriptor.

The set must exist and belong to `device`, resolve to a live timestamp set with
enough slots for every write, and the beginning and end slots must differ when
both are provided. The caller checks any feature requirements that differ
between encoder and pass timestamp writes.

Inputs:

- `device`: Device the pass is being recorded on.
- `device_impl`: Vulkan implementation for `device`, used for the handle lookup.
- `writes`: Timestamp write description to validate.
- `loc`: Caller location reported when validation fails.

Returns:

- `true` when the writes are valid, or `false` after reporting an error.
*/
vk_timestamp_writes_validate :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    writes: Render_Pass_Timestamp_Writes,
    loc := #caller_location,
) -> bool {
    if writes.query_set == {} {
        gpu_report_validation_error(device, "timestamp writes must name a query set", loc)
        return false
    }
    // Check the owning device before probing this device's table so a stale
    // handle from another device cannot be resolved through the wrong table.
    if writes.query_set.device != device {
        gpu_report_validation_error(device, "query set belongs to another device", loc)
        return false
    }
    if !has_features(device_impl.features[:], {.Timestamp_Query}) {
        gpu_report_validation_error(
            device,
            "timestamp writes require the [Timestamp_Query] feature",
            loc,
        )
        return false
    }
    // Probe without panicking so stale handles are reported as validation
    // errors instead of aborting the recording.
    set_impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(VK_Query_Set_Handle, writes.query_set.handle),
    )
    if set_impl == nil || set_impl.device != device {
        gpu_report_validation_error(device, "query set is not a live query set", loc)
        return false
    }
    if set_impl.type != .Timestamp {
        gpu_report_validation_error(device, "query set has the wrong type for timestamps", loc)
        return false
    }
    // Undefined indices skip that write; the remaining slots must be in range
    // and distinct.
    begin := writes.beginning_of_pass_write_index
    end := writes.end_of_pass_write_index
    if begin != QUERY_SET_INDEX_UNDEFINED && begin >= set_impl.count {
        gpu_report_validation_error(device, "timestamp beginning index is past the query set", loc)
        return false
    }
    if end != QUERY_SET_INDEX_UNDEFINED && end >= set_impl.count {
        gpu_report_validation_error(device, "timestamp end index is past the query set", loc)
        return false
    }
    if begin != QUERY_SET_INDEX_UNDEFINED && end != QUERY_SET_INDEX_UNDEFINED && begin == end {
        gpu_report_validation_error(device, "timestamp writes must use different slots", loc)
        return false
    }
    return true
}

/*
Returns the invalid compute-pass tombstone for a refused pass begin.

WebGPU still hands back a pass encoder when `beginComputePass` is rejected. The
tombstone marks the encoder invalid for `finish` and records nothing of its
own; ending it reports the misuse, while releasing it simply drops its encoder
reference.

Inputs:

- `impl`: Encoder implementation that refused the begin.
- `command_encoder`: Public encoder the refused pass belongs to.
- `loc`: Caller location used for handle lookups.

Returns:

- An invalid `Compute_Pass` handle that owns one reference on the encoder.
*/
@(require_results)
vk_command_encoder_fail_compute_pass :: proc(
    impl: ^VK_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> Compute_Pass {
    impl.invalid = true
    device_impl := vk_device_get_impl(impl.device, loc)
    _, handle := add_impl(&device_impl.compute_passes, VK_Compute_Pass_Impl {
        base = _Compute_Pass_Impl{device = impl.device, encoder = command_encoder},
        cached_encoder = impl,
        cached_cmdbuf = impl.cmdbuf,
        is_invalid = true,
    })
    compute_pass := new_handle(Compute_Pass, impl.device, handle)
    // Every returned pass owns one reference on its encoder, refused ones
    // included: `vk_compute_pass_release` drops it unconditionally.
    vk_command_encoder_add_ref(command_encoder, loc)
    return compute_pass
}

/*
Returns the invalid ray-tracing-pass tombstone for a refused pass begin.

The tombstone behaves like the compute and render tombstones: the encoder is
poisoned for `finish`, ending the pass reports the refusal, and releasing it
drops the one encoder reference every returned pass owns.

Inputs:

- `impl`: Encoder implementation that refused the begin.
- `command_encoder`: Public encoder the refused pass belongs to.
- `loc`: Caller location used for handle lookups.

Returns:

- An invalid `Ray_Tracing_Pass` handle owning one encoder reference.
*/
@(require_results)
vk_command_encoder_fail_ray_tracing_pass :: proc(
    impl: ^VK_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> Ray_Tracing_Pass {
    impl.invalid = true
    device_impl := vk_device_get_impl(impl.device, loc)
    _, handle := add_impl(&device_impl.ray_tracing_passes, VK_Ray_Tracing_Pass_Impl {
        base = _Ray_Tracing_Pass_Impl{device = impl.device, encoder = command_encoder},
        cached_encoder = impl,
        cached_cmdbuf = impl.cmdbuf,
        is_invalid = true,
    })
    ray_tracing_pass := new_handle(Ray_Tracing_Pass, impl.device, handle)
    // Every returned pass owns one reference on its encoder, refused ones
    // included: `vk_ray_tracing_pass_release` drops it unconditionally.
    vk_command_encoder_add_ref(command_encoder, loc)
    return ray_tracing_pass
}

/*
Returns the invalid render-pass tombstone for a refused pass begin.

The tombstone marks the encoder invalid for `finish` and records nothing.
Ending it reports the refusal; releasing it drops its encoder reference like
any other returned pass.

Inputs:

- `impl`: Encoder implementation that refused the begin.
- `command_encoder`: Public encoder the refused pass belongs to.
- `loc`: Caller location used for handle lookups.

Returns:

- An invalid `Render_Pass` handle owning one encoder reference.
*/
@(require_results)
vk_command_encoder_fail_render_pass :: proc(
    impl: ^VK_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> Render_Pass {
    impl.invalid = true
    device_impl := vk_device_get_impl(impl.device, loc)
    _, handle := add_impl(&device_impl.render_passes, VK_Render_Pass_Impl {
        base = _Render_Pass_Impl{device = impl.device, encoder = command_encoder},
        cached_encoder = impl,
        cached_cmdbuf = impl.cmdbuf,
        is_invalid = true,
    })
    render_pass := new_handle(Render_Pass, impl.device, handle)
    // Every returned pass owns one reference on its encoder, refused ones
    // included: `vk_render_pass_release` drops it unconditionally.
    vk_command_encoder_add_ref(command_encoder, loc)
    return render_pass
}

/*
Begins a compute pass on `command_encoder`.

The encoder must be open and outside any other pass. A refused begin still
returns an invalid compute-pass tombstone and poisons `finish`. On success the
pass usage scope starts clean, the current recording is split into an isolated
buffer for the pass commands, and the pass owns one reference on the encoder.

Inputs:

- `command_encoder`: Encoder receiving the pass.
- `descriptor`: Optional compute-pass description and timestamp writes.
- `loc`: Caller location forwarded to validation and handle lookups.

Returns:

- A live `Compute_Pass`, or an invalid tombstone when the begin is refused.
*/
@(require_results)
vk_command_encoder_begin_compute_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Compute_Pass_Descriptor = {},
    loc := #caller_location,
) -> Compute_Pass {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    cmdbuf_impl := vk_command_buffer_get_impl(impl.command_buffer, loc)
    device_impl := vk_device_get_impl(impl.device, loc)

    // A pass can only begin on an open encoder that is not already inside one.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return vk_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }
    if impl.is_rendering {
        gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
        return vk_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }
    if impl.is_computing {
        gpu_report_validation_error(impl.device, "command encoder is computing", loc)
        return vk_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }
    if impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "command encoder is ray tracing", loc)
        return vk_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }

    // Descriptor timestamp writes need a timestamp set on this device.
    if descriptor.timestamp_writes != nil &&
       !vk_timestamp_writes_validate(impl.device, device_impl, descriptor.timestamp_writes^, loc) {
        return vk_command_encoder_fail_compute_pass(impl, command_encoder, loc)
    }

    // The pass's usage scope starts clean; its transitions are folded at end.
    usage_scope_clear(&cmdbuf_impl.pass_scope)

    // Initial device-to-start barriers are prepended at submit, ahead of every
    // buffer this recording produces. Splitting the pass buffer isolates the
    // pass from those barriers.
    vk_command_buffer_begin_isolated(cmdbuf_impl, loc)

    // Create the pass object with its recording caches and descriptor writes.
    _, compute_pass_handle := add_impl(&device_impl.compute_passes, VK_Compute_Pass_Impl {
        base = _Compute_Pass_Impl {
            device  = impl.device,
            encoder = command_encoder,
        },
        is_computing      = true,
        bind_groups_dirty = true,
        cached_encoder    = impl,
        cached_cmdbuf     = cmdbuf_impl,
        timestamp_writes  = (
            descriptor.timestamp_writes != nil ? descriptor.timestamp_writes^ : {}
        ),
    })

    // Mark the encoder as inside this pass.
    impl.is_computing = true

    // Publish the pass handle, take its encoder reference and store its label.
    compute_pass := new_handle(Compute_Pass, impl.device, compute_pass_handle)
    vk_command_encoder_add_ref(command_encoder, loc)
    vk_label_set(
        &device_impl.labels,
        .Compute_Pass,
        pack_handle(compute_pass_handle),
        descriptor.label,
    )

    return compute_pass
}

/*
Begins a ray-tracing pass on `command_encoder`.

The encoder must be open and outside any other pass, and the device must expose
the `[Ray_Tracing_Pipelines]` feature. A refused begin returns an invalid
tombstone and poisons `finish`; a successful begin isolates the pass recording
and gives the pass one reference on the encoder.

Inputs:

- `command_encoder`: Encoder receiving the pass.
- `descriptor`: Optional ray-tracing-pass description and label.
- `loc`: Caller location forwarded to validation and handle lookups.

Returns:

- A live `Ray_Tracing_Pass`, or an invalid tombstone on refusal.
*/
@(require_results)
vk_command_encoder_begin_ray_tracing_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Ray_Tracing_Pass_Descriptor = {},
    loc := #caller_location,
) -> Ray_Tracing_Pass {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    cmdbuf_impl := vk_command_buffer_get_impl(impl.command_buffer, loc)
    device_impl := vk_device_get_impl(impl.device, loc)

    // A pass can only begin on an open encoder that is not already inside one.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return vk_command_encoder_fail_ray_tracing_pass(impl, command_encoder, loc)
    }
    if impl.is_rendering {
        gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
        return vk_command_encoder_fail_ray_tracing_pass(impl, command_encoder, loc)
    }
    if impl.is_computing {
        gpu_report_validation_error(impl.device, "command encoder is computing", loc)
        return vk_command_encoder_fail_ray_tracing_pass(impl, command_encoder, loc)
    }
    if impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "command encoder is ray tracing", loc)
        return vk_command_encoder_fail_ray_tracing_pass(impl, command_encoder, loc)
    }
    // Ray-tracing passes are only meaningful when the device enabled the
    // corresponding pipeline feature.
    if !device_has_feature(impl.device, .Ray_Tracing_Pipelines) {
        gpu_report_validation_error(
            impl.device,
            "ray tracing pass requires the [Ray_Tracing_Pipelines] feature",
            loc,
        )
        return vk_command_encoder_fail_ray_tracing_pass(impl, command_encoder, loc)
    }

    // The pass usage scope starts clean and its recording is isolated from
    // barriers that have to run before it.
    usage_scope_clear(&cmdbuf_impl.pass_scope)
    vk_command_buffer_begin_isolated(cmdbuf_impl, loc)

    // Create the pass object with its recording caches.
    _, pass_handle := add_impl(&device_impl.ray_tracing_passes, VK_Ray_Tracing_Pass_Impl {
        base = _Ray_Tracing_Pass_Impl {
            device  = impl.device,
            encoder = command_encoder,
        },
        is_ray_tracing    = true,
        bind_groups_dirty = true,
        cached_encoder    = impl,
        cached_cmdbuf     = cmdbuf_impl,
    })

    // Mark the encoder as inside the pass, publish the handle and store the
    // pass label.
    impl.is_ray_tracing = true
    ray_tracing_pass := new_handle(Ray_Tracing_Pass, impl.device, pass_handle)
    vk_command_encoder_add_ref(command_encoder, loc)
    vk_label_set(
        &device_impl.labels,
        .Ray_Tracing_Pass,
        pack_handle(pass_handle),
        descriptor.label,
    )
    return ray_tracing_pass
}

/*
Reports a render-pass error tied to one color attachment index.

A negative `color_index` denotes the depth/stencil attachment (or a pass-wide
error), which is reported as a plain validation error instead of a color
attachment diagnostic.

Inputs:

- `device`: Device whose error path receives the report.
- `color_index`: Color attachment index, or a negative value for non-color.
- `message`: Diagnostic text.
- `loc`: Caller location attached to the report.
*/
@(private = "file")
vk_report_attachment_error :: proc(
    device: Device,
    color_index: int,
    message: string,
    loc := #caller_location,
) {
    if color_index >= 0 {
        gpu_report_color_attachment_error(device, color_index, message, loc)
    } else {
        gpu_report_validation_error(device, message, loc)
    }
}

/*
Validates a render-pass descriptor before the backend resolves or records it.

Every attachment and resolve view, query set and timestamp set must belong to
`device` and be live. The check also enforces attachment compatibility rules:
size, sample count, layer count and multiview limits, format support, transient
operations, resolve constraints, attachment overlap, depth/stencil operations
and multiview masks. A refused descriptor poisons the encoder through the
invalid pass returned by `begin_render_pass`.

Inputs:

- `device`: Device the pass is being recorded on.
- `device_impl`: Vulkan implementation for `device`, used for safe lookups.
- `descriptor`: Public render-pass description to validate.
- `loc`: Caller location reported through validation errors.

Returns:

- `true` when the descriptor can be resolved and recorded, or `false` after
  reporting every validation failure found.
*/
@(require_results)
vk_render_pass_descriptor_validate :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> bool {
    valid := true

    // Probes a view on this device without panicking on null, stale or
    // cross-device handles.
    view_valid :: proc(
        device: Device,
        device_impl: ^VK_Device_Impl,
        view: Texture_View,
        color_index: int,
        loc := #caller_location,
    ) -> bool {
        if view == {} {
            vk_report_attachment_error(
                device,
                color_index,
                "attachment view is not a live view",
                loc,
            )
            return false
        }
        // Reject another device's handle before probing this device's table so
        // a matching slot index cannot resolve an unrelated local view.
        if view.device != device {
            vk_report_attachment_error(
                device,
                color_index,
                "attachment view belongs to another device",
                loc,
            )
            return false
        }
        view_impl := vk_texture_view_get_if_valid(device_impl, view)
        if view_impl == nil || view_impl.device != device {
            vk_report_attachment_error(
                device,
                color_index,
                "attachment view is not a live view",
                loc,
            )
            return false
        }
        if vk_texture_get_impl(view_impl.texture, loc).destroyed {
            vk_report_attachment_error(
                device,
                color_index,
                "attachment texture has been destroyed",
                loc,
            )
            return false
        }
        if .Render_Attachment not_in view_impl.public_usage {
            vk_report_attachment_error(
                device,
                color_index,
                "attachment view is missing the [Render_Attachment] usage",
                loc,
            )
            return false
        }
        features, ok := device_describe_format_features(device, view_impl.format, loc)
        if !ok || .Render_Attachment not_in features.allowed_usages {
            vk_report_attachment_error(
                device,
                color_index,
                "attachment format cannot be used as a render attachment",
                loc,
            )
            return false
        }
        return true
    }

    // First pass: every view must resolve to a live, renderable view before
    // later checks dereference it.
    views_ok := true
    for color, color_index in descriptor.color_attachments {
        color_view_ok := view_valid(device, device_impl, color.view, color_index, loc)
        views_ok &= color_view_ok
        if color_view_ok {
            view_impl := vk_texture_view_get_if_valid(device_impl, color.view)
            #partial switch view_impl.dimension {
            case .D3:
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "3D render attachments are not supported on the Vulkan backend",
                    loc,
                )
                valid = false
            case .Cube, .Cube_Array:
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "cube views cannot be used as render attachments",
                    loc,
                )
                valid = false
            }
            // A non-zero depth slice only makes sense on a 3D view, and those
            // are refused above on this backend.
            if view_impl.dimension != .D3 &&
               color.depth_slice != DEPTH_SLICE_UNDEFINED &&
               color.depth_slice != 0 {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "a depth slice can only be provided for a 3D attachment",
                    loc,
                )
                valid = false
            }
        }
        if color.resolve_target != {} {
            resolve_view_ok := view_valid(
                device,
                device_impl,
                color.resolve_target,
                color_index,
                loc,
            )
            views_ok &= resolve_view_ok
            if resolve_view_ok {
                resolve_impl := vk_texture_view_get_if_valid(device_impl, color.resolve_target)
                #partial switch resolve_impl.dimension {
                case .D3:
                    gpu_report_color_attachment_error(
                        device,
                        color_index,
                        "3D resolve targets are not supported on the Vulkan backend",
                        loc,
                    )
                    valid = false
                case .Cube, .Cube_Array:
                    gpu_report_color_attachment_error(
                        device,
                        color_index,
                        "cube views cannot be used as resolve targets",
                        loc,
                    )
                    valid = false
                }
            }
        }
    }
    if descriptor.depth_stencil_attachment != nil {
        depth_view := descriptor.depth_stencil_attachment.view
        depth_view_ok := view_valid(device, device_impl, depth_view, -1, loc)
        views_ok &= depth_view_ok
        if depth_view_ok {
            ds_impl := vk_texture_view_get_if_valid(device_impl, depth_view)
            #partial switch ds_impl.dimension {
            case .D3:
                gpu_report_validation_error(
                    device,
                    "3D depth/stencil attachments are not supported on the Vulkan backend",
                    loc,
                )
                valid = false
            case .Cube, .Cube_Array:
                gpu_report_validation_error(
                    device,
                    "cube views cannot be used as depth/stencil attachments",
                    loc,
                )
                valid = false
            }
        }
    }
    if !views_ok {
        return false
    }

    // Occlusion and timestamp query sets must be live sets of the right type
    // on this device.
    query_valid :: proc(
        device: Device,
        device_impl: ^VK_Device_Impl,
        set: Query_Set,
        kind: Query_Type,
        check_type: bool,
        loc := #caller_location,
    ) -> bool {
        if set == {} {
            return true
        }
        // Check the device field before probing this device's query-set table.
        if set.device != device {
            gpu_report_validation_error(device, "query set belongs to another device", loc)
            return false
        }
        set_impl := dhm_get_if_valid(
            &device_impl.query_sets,
            unpack_handle(VK_Query_Set_Handle, set.handle),
        )
        if set_impl == nil || set_impl.device != device {
            gpu_report_validation_error(device, "query set is not a live query set", loc)
            return false
        }
        if check_type && set_impl.type != kind {
            gpu_report_validation_error(device, "query set has the wrong type for the pass", loc)
            return false
        }
        return true
    }

    valid &= query_valid(
        device,
        device_impl,
        descriptor.occlusion_query_set,
        .Occlusion,
        true,
        loc,
    )
    // A non-null timestamp descriptor always names a set, even if its indices
    // are undefined.
    if descriptor.timestamp_writes != nil {
        valid &= vk_timestamp_writes_validate(
            device,
            device_impl,
            descriptor.timestamp_writes^,
            loc,
        )
    }

    // WebGPU requires at least one attachment; an empty non-nil slice still
    // counts as no attachments.
    if len(descriptor.color_attachments) == 0 && descriptor.depth_stencil_attachment == nil {
        gpu_report_validation_error(device, "render pass has no attachments", loc)
        valid = false
    }

    // Cap the attachment count by both the backend's fixed arrays and the
    // device limit before any fixed-size bookkeeping indexes the slice.
    limits := _device_get_internal_impl(device, loc).limits
    max_color_attachments := min(u32(MAX_COLOR_ATTACHMENTS), limits.max_color_attachments)
    if u32(len(descriptor.color_attachments)) > max_color_attachments {
        gpu_report_validation_error(device, "render pass declares too many color attachments", loc)
        return false
    }

    width, height: u32
    have_size := false
    color_samples: u32
    color_attachment_bytes: u32
    have_layers := false
    first_layers: u32

    // Track attached views so overlapping color and resolve subresources are
    // reported with the attachment index that introduced the duplicate.
    attached: [MAX_COLOR_ATTACHMENTS * 2]Texture_View
    attached_count: int
    check_duplicate :: proc(
        device: Device,
        attached: []Texture_View,
        view: Texture_View,
        color_index: int,
        loc := #caller_location,
    ) -> bool {
        view_impl := vk_texture_view_get_impl(view, loc)
        for prior in attached {
            prior_impl := vk_texture_view_get_impl(prior, loc)
            if prior_impl.texture == view_impl.texture &&
               texture_selector_overlaps(prior_impl.selector, view_impl.selector) {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "one texture subresource is attached more than once",
                    loc,
                )
                return false
            }
        }
        return true
    }

    // Every view resolved in the first pass, so the panicking lookups below
    // are safe here.
    for color, color_index in descriptor.color_attachments {
        if !check_duplicate(device, attached[:attached_count], color.view, color_index, loc) {
            valid = false
        }
        if attached_count < len(attached) {
            attached[attached_count] = color.view
            attached_count += 1
        }
        view_impl := vk_texture_view_get_impl(color.view, loc)
        texture_impl := vk_texture_get_impl(view_impl.texture, loc)
        if color.ops.load == .Undefined || color.ops.store == .Undefined {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "color attachment requires load and store ops",
                loc,
            )
            valid = false
        }
        if .Transient_Attachment in texture_impl.public_usage &&
           (color.ops.load != .Clear || color.ops.store != .Discard) {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "a transient color attachment must clear on load and discard on store",
                loc,
            )
            valid = false
        }
        // Accumulate the attachment cost with each format's component
        // alignment against the per-sample byte budget.
        alignment := texture_format_target_component_alignment(view_impl.format, loc)
        cost := texture_format_target_pixel_byte_cost(view_impl.format, loc)
        if alignment > 0 {
            color_attachment_bytes =
                (color_attachment_bytes + alignment - 1) / alignment * alignment + cost
        }
        if texture_format_is_depth_stencil_format(view_impl.format) {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "depth/stencil format cannot be a color attachment",
                loc,
            )
            valid = false
        }
        if view_impl.selector.mip_count != 1 {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "color attachment view must cover one mip level",
                loc,
            )
            valid = false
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
        // More than one layer turns the attachment into a multiview target.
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
            if view_layers > limits.max_multiview_view_count || view_layers > 32 {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "multiview attachment layer count exceeds the multiview view limit",
                    loc,
                )
                valid = false
            }
        }
        attachment_width := max(
            u32(1),
            u32(texture_impl.vk_extent.width) >> view_impl.selector.mip_start,
        )
        attachment_height := max(
            u32(1),
            u32(texture_impl.vk_extent.height) >> view_impl.selector.mip_start,
        )
        if !have_size {
            width, height, have_size = attachment_width, attachment_height, true
        } else if attachment_width != width || attachment_height != height {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "render pass attachments must have the same size",
                loc,
            )
            valid = false
        }

        if color_samples == 0 {
            color_samples = texture_impl.sample_count
        } else if texture_impl.sample_count != color_samples {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "render pass color attachments must have the same sample count",
                loc,
            )
            valid = false
        }

        if color.resolve_target != {} {
            if !check_duplicate(
                device,
                attached[:attached_count],
                color.resolve_target,
                color_index,
                loc,
            ) {
                valid = false
            }
            if attached_count < len(attached) {
                attached[attached_count] = color.resolve_target
                attached_count += 1
            }
            resolve_impl := vk_texture_view_get_impl(color.resolve_target, loc)
            resolve_texture := vk_texture_get_impl(resolve_impl.texture, loc)
            if texture_impl.sample_count == 1 {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "a single-sampled attachment cannot have a resolve target",
                    loc,
                )
                valid = false
            }
            if resolve_texture.sample_count != 1 {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target must be single-sampled",
                    loc,
                )
                valid = false
            }
            if resolve_impl.selector.mip_count != 1 {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target must cover one mip level",
                    loc,
                )
                valid = false
            }
            if resolve_impl.selector.layer_count != view_layers {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target must cover the same layers as the attachment",
                    loc,
                )
                valid = false
            }
            if resolve_impl.selector.layer_count > 1 && resolve_impl.dimension != .D2_Array {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "multiview resolve targets must use a 2D array view",
                    loc,
                )
                valid = false
            }
            // Resolve dimensions use the target's selected mip extent,
            // clamped to at least 1x1.
            resolve_width := max(
                u32(1),
                u32(resolve_texture.vk_extent.width) >> resolve_impl.selector.mip_start,
            )
            resolve_height := max(
                u32(1),
                u32(resolve_texture.vk_extent.height) >> resolve_impl.selector.mip_start,
            )
            if resolve_width != attachment_width || resolve_height != attachment_height {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target must match the attachment size",
                    loc,
                )
                valid = false
            }
            if resolve_impl.format != view_impl.format {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target format must match the attachment format",
                    loc,
                )
                valid = false
            }
            if .Render_Attachment not_in resolve_texture.public_usage {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target requires the [Render_Attachment] usage",
                    loc,
                )
                valid = false
            }
            if .Transient_Attachment in resolve_texture.public_usage {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target cannot have the [Transient_Attachment] usage",
                    loc,
                )
                valid = false
            }
        }
    }

    valid &= gpu_validate(
        device,
        color_attachment_bytes <= limits.max_color_attachment_bytes_per_sample,
        "render pass color attachments exceed the bytes-per-sample budget",
        loc,
    )

    // Depth/stencil attachment checks mirror the color rules for format, mip
    // and layer count, size, sample count and transient usage, then validate
    // the per-aspect load/store operations.
    if descriptor.depth_stencil_attachment != nil {
        depth_view := descriptor.depth_stencil_attachment.view
        view_impl := vk_texture_view_get_impl(depth_view, loc)
        texture_impl := vk_texture_get_impl(view_impl.texture, loc)
        ds_aspects := vk_texture_view_depth_stencil_aspects(view_impl)
        depth_present := .Depth in ds_aspects
        stencil_present := .Stencil in ds_aspects
        if .Transient_Attachment in texture_impl.public_usage {
            if depth_present &&
               (descriptor.depth_stencil_attachment.depth_ops.load != .Clear ||
                       descriptor.depth_stencil_attachment.depth_ops.store != .Discard) {
                gpu_report_validation_error(
                    device,
                    "a transient depth attachment must clear and discard",
                    loc,
                )
                valid = false
            }
            if stencil_present &&
               (descriptor.depth_stencil_attachment.stencil_ops.load != .Clear ||
                       descriptor.depth_stencil_attachment.stencil_ops.store != .Discard) {
                gpu_report_validation_error(
                    device,
                    "a transient stencil attachment must clear and discard",
                    loc,
                )
                valid = false
            }
        }
        if !texture_format_is_depth_stencil_format(view_impl.format) {
            gpu_report_validation_error(
                device,
                "depth/stencil attachment must use a depth/stencil format",
                loc,
            )
            valid = false
        }
        if view_impl.selector.mip_count != 1 {
            gpu_report_validation_error(
                device,
                "depth/stencil attachment view must cover one mip level",
                loc,
            )
            valid = false
        }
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
            if ds_layers > limits.max_multiview_view_count || ds_layers > 32 {
                gpu_report_validation_error(
                    device,
                    "multiview attachment layer count exceeds the multiview view limit",
                    loc,
                )
                valid = false
            }
        }
        depth_width := max(
            u32(1),
            u32(texture_impl.vk_extent.width) >> view_impl.selector.mip_start,
        )
        depth_height := max(
            u32(1),
            u32(texture_impl.vk_extent.height) >> view_impl.selector.mip_start,
        )
        if have_size {
            if depth_width != width || depth_height != height {
                gpu_report_validation_error(
                    device,
                    "depth/stencil attachment must match the color attachment size",
                    loc,
                )
                valid = false
            }
            if color_samples != 0 && texture_impl.sample_count != color_samples {
                gpu_report_validation_error(
                    device,
                    "depth/stencil attachment must match the color sample count",
                    loc,
                )
                valid = false
            }
        }

        depth_ops := descriptor.depth_stencil_attachment.depth_ops
        stencil_ops := descriptor.depth_stencil_attachment.stencil_ops

        // Only the aspects the view selects take part in the load/store rules;
        // ops on an unselected aspect are ignored, matching the local CTS
        // contract that lets a combined-format helper fill both op sets for a
        // depth-only or stencil-only view.
        // A writable aspect needs explicit ops; a read-only aspect must not
        // provide any.
        if depth_present {
            if descriptor.depth_stencil_attachment.depth_read_only {
                if depth_ops.load != .Undefined || depth_ops.store != .Undefined {
                    gpu_report_validation_error(
                        device,
                        "read-only depth aspect must not provide load/store ops",
                        loc,
                    )
                    valid = false
                }
            } else if depth_ops.load == .Undefined || depth_ops.store == .Undefined {
                gpu_report_validation_error(
                    device,
                    "writable depth aspect requires load and store ops",
                    loc,
                )
                valid = false
            }
            // Invert the range test so NaN also fails validation.
            if depth_ops.load == .Clear &&
               !(depth_ops.clear_value >= 0 && depth_ops.clear_value <= 1) {
                gpu_report_validation_error(
                    device,
                    "depth clear value must be between 0 and 1",
                    loc,
                )
                valid = false
            }
        }

        if stencil_present {
            if descriptor.depth_stencil_attachment.stencil_read_only {
                if stencil_ops.load != .Undefined || stencil_ops.store != .Undefined {
                    gpu_report_validation_error(
                        device,
                        "read-only stencil aspect must not provide load/store ops",
                        loc,
                    )
                    valid = false
                }
            } else if stencil_ops.load == .Undefined || stencil_ops.store == .Undefined {
                gpu_report_validation_error(
                    device,
                    "writable stencil aspect requires load and store ops",
                    loc,
                )
                valid = false
            }
            if stencil_ops.load == .Clear && stencil_ops.clear_value > 255 {
                gpu_report_validation_error(
                    device,
                    "stencil clear value must be between 0 and 255",
                    loc,
                )
                valid = false
            }
        }
    }

    // A multiview mask must only reference attached layers; any mask other
    // than the full contiguous one requires the selective-multiview feature.
    multiview_views := have_layers ? first_layers : 1
    if descriptor.multiview_mask != 0 {
        if !device_has_feature(device, .Multiview) {
            gpu_report_validation_error(
                device,
                "multiview render passes require the [Multiview] feature",
                loc,
            )
            valid = false
        }
        highest_bit: u32
        for i in 0 ..< 32 {
            if (descriptor.multiview_mask & (u32(1) << u32(i))) != 0 {
                highest_bit = u32(i)
            }
        }
        if highest_bit >= multiview_views {
            gpu_report_validation_error(
                device,
                "multiview mask references layers outside the attachments",
                loc,
            )
            valid = false
        }
        full_mask := u32(0xFFFF_FFFF)
        if multiview_views < 32 {
            full_mask = (u32(1) << multiview_views) - 1
        }
        if descriptor.multiview_mask != full_mask &&
           !device_has_feature(device, .Selective_Multiview) {
            gpu_report_validation_error(
                device,
                "sparse multiview masks require the [Selective_Multiview] feature",
                loc,
            )
            valid = false
        }
    }

    return valid
}

/*
Begins a render pass on `command_encoder`.

The encoder must be open and outside any other pass, and the descriptor must
pass `vk_render_pass_descriptor_validate`. A refused begin returns an invalid
tombstone and poisons `finish`. A successful begin records the Vulkan render
pass in an isolated command buffer, tracks the attachment views for the
recording's lifetime, and gives the pass one encoder reference.

Inputs:

- `command_encoder`: Encoder receiving the pass.
- `descriptor`: Public render-pass description with attachments and queries.
- `loc`: Caller location forwarded to validation and handle lookups.

Returns:

- A live `Render_Pass`, or an invalid tombstone on refusal.
*/
@(require_results)
vk_command_encoder_begin_render_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> Render_Pass {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    cmdbuf_impl := vk_command_buffer_get_impl(impl.command_buffer, loc)
    device_impl := vk_device_get_impl(impl.device, loc)

    // A pass can only begin on an open encoder that is not already inside one.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return vk_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }
    if impl.is_computing {
        gpu_report_validation_error(impl.device, "command encoder is computing", loc)
        return vk_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }
    if impl.is_rendering {
        gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
        return vk_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }
    if impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "command encoder is ray tracing", loc)
        return vk_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }

    // Reject malformed descriptors before resolving them: resolution asserts
    // on several of the conditions validated above.
    if !vk_render_pass_descriptor_validate(impl.device, device_impl, descriptor, loc) {
        return vk_command_encoder_fail_render_pass(impl, command_encoder, loc)
    }

    // Resolve the public description into the concrete attachment lists and
    // dimensions, and fill in the implicit full multiview mask when layers
    // imply one. The shared resolver works from the texture format and asserts
    // full-format ops; mark an unselected depth/stencil aspect read-only in the
    // copy it sees, then narrow the tracker uses below.
    resolve_descriptor := descriptor
    normalized_ds: Render_Pass_Depth_Stencil_Attachment
    if ds_ptr := descriptor.depth_stencil_attachment; ds_ptr != nil {
        ds_view_impl := vk_texture_view_get_impl(ds_ptr.view, loc)
        selected := vk_texture_view_depth_stencil_aspects(ds_view_impl)
        normalized_ds = ds_ptr^
        if .Depth not_in selected {
            normalized_ds.depth_read_only = true
            normalized_ds.depth_ops = {}
        }
        if .Stencil not_in selected {
            normalized_ds.stencil_read_only = true
            normalized_ds.stencil_ops = {}
        }
        resolve_descriptor.depth_stencil_attachment = &normalized_ds
    }
    desc := _resolve_render_pass_descriptor(impl.device, resolve_descriptor, loc)
    if ds, ds_ok := desc.depth_stencil_attachment.?; ds_ok {
        // Work out the uses from the aspects this view actually selects.
        ds_view_impl := vk_texture_view_get_impl(ds.view, loc)
        selected := vk_texture_view_depth_stencil_aspects(ds_view_impl)
        public_ds := descriptor.depth_stencil_attachment^
        uses: Texture_Uses
        if .Depth in selected {
            if public_ds.depth_read_only {
                uses |= {.Depth_Read}
            } else {
                uses |= {.Depth_Write}
            }
        }
        if .Stencil in selected {
            if public_ds.stencil_read_only {
                uses |= {.Stencil_Read}
            } else {
                uses |= {.Stencil_Write}
            }
        }
        desc.ds_uses = uses
    }
    if effective_multiview := vk_render_pass_effective_multiview_mask(&desc, loc);
       effective_multiview != 0 {
        desc.multiview_mask = effective_multiview
    }

    // Merge one view's use into the pass scope and report a conflicting use
    // right away. All views were validated as live on this device.
    scope_merge :: proc(
        device: Device,
        scope: ^Usage_Scope,
        view: Texture_View,
        uses: Texture_Uses,
        loc := #caller_location,
    ) {
        view_impl := vk_texture_view_get_impl(view, loc)
        at: Texture_Selector
        current: Texture_Uses
        added: Texture_Uses
        tracked := vk_tracked_texture(
            view_impl.texture,
            vk_texture_get_impl(view_impl.texture, loc),
        )
        ok := texture_usage_scope_merge_single(
            s            = &scope.textures,
            texture      = tracked,
            has_selector = true,
            selector     = view_impl.selector,
            uses         = uses,
            out_selector = &at,
            out_current  = &current,
            out_new      = &added,
        )
        if !ok {
            gpu_report_validation_error(device, "texture usage conflict in render pass", loc)
        }
    }

    scope := &cmdbuf_impl.pass_scope

    // Hold one reference per distinct attachment view for the recording. The
    // tracker set deduplicates repeated views across attachments and resolve
    // targets.
    for &color in desc.color_attachments[:] {
        if _, inserted := stateless_tracker_insert_single(&cmdbuf_impl.tracker.views, color.view);
           inserted {
            vk_texture_view_add_ref(color.view, loc)
        }
        scope_merge(impl.device, scope, color.view, {.Color_Target}, loc)
        if color.resolve_target != {} {
            if _, inserted := stateless_tracker_insert_single(
                &cmdbuf_impl.tracker.views,
                color.resolve_target,
            ); inserted {
                vk_texture_view_add_ref(color.resolve_target, loc)
            }
            scope_merge(impl.device, scope, color.resolve_target, {.Color_Target}, loc)
        }
    }

    if ds, ds_ok := desc.depth_stencil_attachment.?; ds_ok {
        if _, inserted := stateless_tracker_insert_single(&cmdbuf_impl.tracker.views, ds.view);
           inserted {
            vk_texture_view_add_ref(ds.view, loc)
        }
        scope_merge(impl.device, scope, ds.view, desc.ds_uses, loc)
    }

    // Snapshot the pass description for the shared begin helper.
    cmd := Begin_Render_Pass_Cmd {
        color_attachments        = desc.color_attachments,
        depth_stencil_attachment = desc.depth_stencil_attachment,
        multiview_mask           = desc.multiview_mask,
        timestamp_writes         = desc.timestamp_writes,
        occlusion_query_set      = desc.occlusion_query_set,
        width                    = desc.width,
        height                   = desc.height,
    }

    // Initial device-to-start barriers are prepended at submit, ahead of every
    // buffer this recording produces. Discard repair clears cannot be recorded
    // inside a render pass, so they are queued on the pass.
    vk_command_buffer_begin_isolated(cmdbuf_impl, loc)

    // Acquired swapchain images have undefined contents; re-enter the
    // attachment layout in this buffer, immediately before the pass begins.
    for &color in desc.color_attachments[:] {
        if color.view == {} {
            continue
        }
        view_impl := vk_texture_view_get_impl(color.view, loc)
        texture_impl := vk_texture_get_impl(view_impl.texture, loc)
        if texture_impl.is_swapchain {
            vk_record_transition_texture(
                device_impl   = device_impl,
                vk_cmdbuf     = cmdbuf_impl.current_cmdbuf,
                texture       = view_impl.texture,
                selector      = nil,
                state_from    = TEXTURE_USES_UNINITIALIZED,
                state_to      = {.Color_Target},
                force_barrier = false,
                loc           = loc,
            )
        }
    }

    // Create the Vulkan render pass/framebuffer, begin it and set default
    // dynamic state.
    begin_state: VK_Render_Pass_Begin_State
    vk_render_pass_begin_record(impl.device, cmdbuf_impl, &cmd, &begin_state, loc)

    // Resolve the effective multiview mask (explicit mask or implicit full
    // mask) for the pass object.
    multiview_mask: u32
    if mask, has_mask := desc.multiview_mask.?; has_mask {
        multiview_mask = mask
    }
    rpass_impl, rpass_handle := add_impl(&device_impl.render_passes, VK_Render_Pass_Impl {
            base = _Render_Pass_Impl {
                device            = impl.device,
                encoder           = command_encoder,
                color_formats     = desc.color_formats,
                depth_stencil     = desc.depth_stencil,
                has_depth_stencil = desc.has_depth_stencil,
                sample_count      = desc.sample_count,
                is_rendering      = true,
            },
            cached_encoder      = impl,
            cached_cmdbuf       = cmdbuf_impl,
            bind_groups_dirty   = true,
            occlusion_query_set = cmd.occlusion_query_set,
            multiview_mask      = multiview_mask,
        })
    if timestamp_writes, has_timestamps := cmd.timestamp_writes.?; has_timestamps {
        rpass_impl.timestamp_writes = timestamp_writes
    }
    // Borrow the listed swapchain textures so `render_pass_end` can transition
    // them to present.
    rpass_impl.present_count = begin_state.present_count
    for i in 0 ..< begin_state.present_count {
        rpass_impl.present_textures[i] = begin_state.present_textures[i]
    }
    rpass_impl.pending_discard_fixups.allocator = device_impl.allocator

    // Keep the color attachments so `render_pass_end` can record what the pass
    // defined or discarded.
    rpass_impl.color_count = min(u32(len(desc.color_attachments)), u32(MAX_ATTACHMENT_COUNT))
    for &color, i in desc.color_attachments[:] {
        if u32(i) >= rpass_impl.color_count {
            break
        }
        rpass_impl.color_attachments[i] = color
    }
    if ds, ds_ok := desc.depth_stencil_attachment.?; ds_ok {
        ds_view_impl := vk_texture_view_get_impl(ds.view, loc)
        rpass_impl.depth_texture = ds_view_impl.texture
        rpass_impl.depth_selector = ds_view_impl.selector
        rpass_impl.depth_uses = desc.ds_uses

        // Resolve the load/store ops only for the aspects the view selects;
        // an unselected aspect keeps an undefined load so render_pass_end does
        // not record initialization for it.
        selected := vk_texture_view_depth_stencil_aspects(ds_view_impl)
        if .Depth in selected {
            if ds.depth_read_only {
                rpass_impl.depth_load_op = .Load
            } else {
                rpass_impl.depth_load_op = ds.depth_ops.load
                rpass_impl.depth_store_op = ds.depth_ops.store
            }
        }
        if .Stencil in selected {
            if ds.stencil_read_only {
                rpass_impl.stencil_load_op = .Load
            } else {
                rpass_impl.stencil_load_op = ds.stencil_ops.load
                rpass_impl.stencil_store_op = ds.stencil_ops.store
            }
        }
    }
    rpass_impl.width = desc.width
    rpass_impl.height = desc.height

    // Mark the encoder as inside the render pass and publish the pass handle
    // with its debug label and encoder reference.
    impl.is_rendering = true
    rpass := new_handle(Render_Pass, impl.device, rpass_handle)
    vk_command_encoder_add_ref(command_encoder, loc)
    vk_label_set(
        &device_impl.labels, .Render_Pass, pack_handle(rpass_handle), descriptor.label)

    return rpass
}

/*
Reports whether an encoder can record a command outside any pass.

Transfers, clears, query resolves and encoder timestamp writes are only valid
on an encoder that is still encoding and not locked by an open render, compute
or ray-tracing pass. A failed check reports the matching validation error so
callers can return without touching pass recording state.

Inputs:

- `impl`: Encoder implementation to inspect.
- `loc`: Caller location attached to the validation error.

Returns:

- `true` when the encoder is open and idle, `false` after reporting an error.
*/
@(private = "file")
vk_command_encoder_require_idle :: proc(
    impl: ^VK_Command_Encoder_Impl,
    loc := #caller_location,
) -> bool {
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return false
    }
    if impl.is_rendering {
        gpu_report_validation_error(impl.device, "command encoder is rendering", loc)
        return false
    }
    if impl.is_computing {
        gpu_report_validation_error(impl.device, "command encoder is computing", loc)
        return false
    }
    if impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "command encoder is ray tracing", loc)
        return false
    }
    return true
}

/*
Expands a public texture aspect against a format into the format aspects it
selects.

`.All` selects every aspect a format owns, while a specific selector only
selects that aspect when the format actually exposes it. An empty result means
the aspect is not valid for the format.

Inputs:

- `format`: Texture format to resolve the aspect against.
- `aspect`: Public aspect selector.

Returns:

- The `Format_Aspects` selected by `aspect`, or an empty set when invalid.
*/
@(private = "file")
vk_texture_copy_aspects :: proc(format: Texture_Format, aspect: Texture_Aspect) -> Format_Aspects {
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
Clears a range of a buffer to zero.

The buffer must be live on this encoder's device and expose `[Copy_Dst]`;
`offset` and `size` must be 4-byte aligned and stay within the visible buffer,
with `WHOLE_SIZE` selecting from `offset` to the end. A zero-sized range is a
validated no-op, and the destination is marked initialized over the cleared
bytes.

Inputs:

- `command_encoder`: Encoder receiving the clear.
- `buffer`: Buffer to clear.
- `offset`: Byte offset of the first byte to clear.
- `size`: Number of bytes to clear, or `WHOLE_SIZE` for the rest.
- `loc`: Caller location forwarded to validation and barrier helpers.
*/
vk_command_encoder_clear_buffer :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !vk_command_encoder_require_idle(impl, loc) {
        return
    }

    // Probe the buffer without panicking so stale and cross-device handles are
    // reported through validation.
    device_impl := vk_device_get_impl(impl.device, loc)
    buffer_impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(VK_Buffer_Handle, buffer.handle),
    )
    if buffer_impl == nil {
        gpu_report_validation_error(impl.device, "buffer is not a live handle", loc)
        return
    }
    if buffer_impl.destroyed {
        gpu_report_validation_error(impl.device, "buffer has been destroyed", loc)
        return
    }
    if buffer.device != impl.device {
        gpu_report_validation_error(impl.device, "buffer belongs to another device", loc)
        return
    }

    valid := gpu_validate(
        impl.device,
        .Copy_Dst in buffer_impl.public_usage,
        "clear_buffer requires the [Copy_Dst] usage",
        loc,
    )

    // Resolve `WHOLE_SIZE` only when the offset itself is in bounds; otherwise
    // leave the sentinel alone so the alignment/bounds checks reject it.
    resolved_size := size
    if resolved_size == WHOLE_SIZE && offset <= buffer_impl.visible_size {
        resolved_size = buffer_impl.visible_size - offset
    }
    valid &= gpu_validate(
        impl.device,
        offset % 4 == 0,
        "clear_buffer offset must be a multiple of 4",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        resolved_size % 4 == 0,
        "clear_buffer size must be a multiple of 4",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        offset <= buffer_impl.visible_size && resolved_size <= buffer_impl.visible_size - offset,
        "clear_buffer range is out of bounds",
        loc,
    )
    if !valid || resolved_size == 0 {
        return
    }

    // A clear writes the destination, exactly as a copy into it would.
    vk_command_encoder_track_buffer(
        command_encoder  = command_encoder,
        buffer           = buffer,
        uses             = {.Copy_Dst},
        conflict_message = "buffer usage conflict in clear_buffer",
        loc              = loc,
    )
    vk_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
    vk_flush_pending_transitions(device_impl, impl.cmdbuf, loc)

    // Record the fill and mark the cleared range defined so later reads do not
    // zero-fill it again.
    vk_record_clear_buffer(
        device_impl = device_impl,
        vk_cmdbuf   = impl.cmdbuf.current_cmdbuf,
        cmd         = Clear_Buffer_Cmd{dst = buffer, offset = offset, size = resolved_size},
        loc         = loc,
    )
    tracker_record_buffer_init(
        t      = &impl.cmdbuf.tracker,
        buffer = buffer,
        range  = {start = offset, end = offset + resolved_size},
        kind   = .Implicitly_Initialized,
    )
}

/*
Records a clear without the public range or usage validation.

This is the internal zero-fill used for allocation padding: the caller has
already validated the range, owns the tracker transitions and initialization
bookkeeping, and only needs the Vulkan fill command recorded into the active
encoder.

Inputs:

- `command_encoder`: Active encoder receiving the fill.
- `buffer`: Live buffer whose range is cleared.
- `offset`: 4-byte aligned start offset.
- `size`: 4-byte aligned byte count.
- `loc`: Caller location forwarded to the fill helper.
*/
vk_command_encoder_clear_buffer_internal :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding || impl.is_rendering || impl.is_computing || impl.is_ray_tracing {
        return
    }
    device_impl := vk_device_get_impl(impl.device, loc)
    vk_record_clear_buffer(
        device_impl,
        impl.cmdbuf.current_cmdbuf,
        Clear_Buffer_Cmd{dst = buffer, offset = offset, size = size},
        loc,
    )
}

/*
Records a buffer copy for the internal queue-write path.

The caller has already validated the ranges and ensured both buffers are live.
Destination usage stays in the command buffer transcript so submit still emits
the device-to-copy transition in submission order; the regular public path's
usage scope is not used because folding a growing scope per copy is O(n^2) for
large batches.

Inputs:

- `command_encoder`: Active encoder receiving the copy.
- `source`: Live source buffer.
- `source_offset`: Byte offset in `source`.
- `destination`: Live destination buffer.
- `destination_offset`: Byte offset in `destination`.
- `size`: Byte count to copy.
- `loc`: Caller location forwarded to buffer lookups.
*/
vk_command_encoder_copy_buffer_internal :: proc(
    command_encoder: Command_Encoder,
    source: Buffer,
    source_offset: u64,
    destination: Buffer,
    destination_offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding || impl.is_rendering || impl.is_computing || impl.is_ray_tracing {
        return
    }
    device_impl := vk_device_get_impl(impl.device, loc)
    dst_impl := vk_buffer_get_impl(destination, loc)
    src_impl := vk_buffer_get_impl(source, loc)

    // Move the destination to Copy_Dst and flush its barrier before the copy.
    buffer_tracker_set_single(
        &impl.cmdbuf.tracker.buffers,
        dst_impl.tracker_index,
        destination,
        {.Copy_Dst},
    )
    vk_flush_pending_transitions(device_impl, impl.cmdbuf, loc)

    // The copy defines the destination range once it runs.
    if size > 0 {
        tracker_record_buffer_init(
            &impl.cmdbuf.tracker,
            destination,
            {start = destination_offset, end = destination_offset + size},
            .Implicitly_Initialized,
        )
    }

    // Record the copy itself into the active command buffer.
    region := vk.BufferCopy {
        srcOffset = vk.DeviceSize(source_offset),
        dstOffset = vk.DeviceSize(destination_offset),
        size      = vk.DeviceSize(size),
    }
    device_impl.fp.CmdCopyBuffer(
        impl.cmdbuf.current_cmdbuf,
        src_impl.vk_buffer,
        dst_impl.vk_buffer,
        1,
        &region,
    )
}

/*
Clears every texel in a texture subresource range to zero.

The texture must be live on this encoder's device. Mip and array-layer counts
of zero mean "all remaining" from the base index, and the range must stay in
bounds. Unlike `command_encoder_clear_buffer`, the texture does not need the
`[Copy_Dst]` usage; the clear is an internal write. The subresources are
transitioned to transfer-destination, cleared, and marked initialized over the
whole cleared range.

Inputs:

- `command_encoder`: Encoder receiving the clear.
- `texture`: Texture to clear.
- `range`: Mip, layer and aspect range to clear.
- `loc`: Caller location forwarded to validation and clear helpers.
*/
vk_command_encoder_clear_texture :: proc(
    command_encoder: Command_Encoder,
    texture: Texture,
    range: Image_Subresource_Range,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !vk_command_encoder_require_idle(impl, loc) {
        return
    }

    // Probe the texture without panicking on stale or cross-device handles.
    device_impl := vk_device_get_impl(impl.device, loc)
    texture_impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(VK_Texture_Handle, texture.handle),
    )
    if texture_impl == nil {
        gpu_report_validation_error(impl.device, "texture is not a live handle", loc)
        return
    }
    if texture_impl.destroyed {
        gpu_report_validation_error(impl.device, "texture has been destroyed", loc)
        return
    }
    if texture.device != impl.device {
        gpu_report_validation_error(impl.device, "texture belongs to another device", loc)
        return
    }

    valid := gpu_validate(
        impl.device,
        range.base_mip_level < texture_impl.num_levels,
        "clear texture base mip level is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        range.base_array_layer < texture_impl.num_layers,
        "clear texture base array layer is out of bounds",
        loc,
    )

    // Resolve omitted counts only when the base index is in range, so an
    // out-of-bounds base cannot wrap the subtraction.
    mip_count := range.mip_level_count
    if range.base_mip_level >= texture_impl.num_levels {
        return
    }
    if mip_count == 0 {
        mip_count = texture_impl.num_levels - range.base_mip_level
    } else {
        valid &= gpu_validate(
            impl.device,
            mip_count <= texture_impl.num_levels - range.base_mip_level,
            "clear texture mip range is out of bounds",
            loc,
        )
    }

    layer_count := range.array_layer_count
    if range.base_array_layer >= texture_impl.num_layers {
        return
    }
    if layer_count == 0 {
        layer_count = texture_impl.num_layers - range.base_array_layer
    } else {
        valid &= gpu_validate(
            impl.device,
            layer_count <= texture_impl.num_layers - range.base_array_layer,
            "clear texture layer range is out of bounds",
            loc,
        )
    }

    // `.All` covers every aspect the format owns; a single-aspect selector
    // must name an aspect actually present in the format.
    aspect_ok := true
    format_aspects := texture_format_aspects_from(texture_impl.format)
    switch range.aspect {
    case .All:
    case .Depth_Only:
        aspect_ok = .Depth in format_aspects
    case .Stencil_Only:
        aspect_ok = .Stencil in format_aspects
    case .Plane0:
        aspect_ok = .Plane0 in format_aspects
    case .Plane1:
        aspect_ok = .Plane1 in format_aspects
    case .Plane2:
        aspect_ok = .Plane2 in format_aspects
    }
    valid &= gpu_validate(
        impl.device,
        aspect_ok,
        "clear texture aspect is not valid for the texture format",
        loc,
    )
    if !valid {
        return
    }

    selector := Texture_Selector {
        mip_start   = range.base_mip_level,
        mip_count   = mip_count,
        layer_start = range.base_array_layer,
        layer_count = layer_count,
    }

    // Move the whole range to transfer-destination before clearing every mip
    // and layer it covers.
    vk_command_encoder_record_texture_transition(
        impl,
        texture,
        range.base_mip_level,
        mip_count,
        range.base_array_layer,
        layer_count,
        range.aspect,
        {.Copy_Dst},
        loc,
    )
    cleared := vk_init_clear_texture_range(
        device_impl,
        impl.cmdbuf.current_cmdbuf,
        texture_impl,
        selector,
        range.aspect,
        loc,
    )
    if !cleared {
        // The clear helper already reported the allocation failure; leave the
        // range uninitialized so a later request retries the clear instead of
        // treating it as defined.
        return
    }

    // The clear defines every byte in the range, so record it as initialized.
    init_range := Texture_Init_Range {
        mip_start   = range.base_mip_level,
        mip_end     = range.base_mip_level + mip_count,
        layer_start = range.base_array_layer,
        layer_end   = range.base_array_layer + layer_count,
    }
    vk_command_buffer_record_texture_init(
        impl.cmdbuf,
        texture,
        init_range,
        .Implicitly_Initialized,
        range.aspect,
        loc,
    )
}

/*
Copies a byte range from one buffer into another.

Both buffers must be live on this encoder's device, expose `[Copy_Src]` and
`[Copy_Dst]` respectively, and be distinct handles. Offsets and size must be
4-byte aligned and within bounds; a zero-sized copy is a validated no-op. The
copy is ordered after earlier uses through the tracker transitions, records the
source range as read and the destination range as initialized.

Inputs:

- `command_encoder`: Encoder receiving the copy.
- `source`: Buffer to read from.
- `source_offset`: 4-byte aligned byte offset in `source`.
- `destination`: Buffer to write to.
- `destination_offset`: 4-byte aligned byte offset in `destination`.
- `size`: 4-byte aligned byte count.
- `loc`: Caller location forwarded to validation and barrier helpers.
*/
vk_command_encoder_copy_buffer_to_buffer :: proc(
    command_encoder: Command_Encoder,
    source: Buffer,
    source_offset: u64,
    destination: Buffer,
    destination_offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !vk_command_encoder_require_idle(impl, loc) {
        return
    }

    // Probe both buffers in this device's table without panicking on stale
    // handles, then validate their state and capabilities.
    device_impl := vk_device_get_impl(impl.device, loc)
    valid := true

    src_impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(VK_Buffer_Handle, source.handle),
    )
    dst_impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(VK_Buffer_Handle, destination.handle),
    )
    valid &= gpu_validate(impl.device, src_impl != nil, "copy source is not a live buffer", loc)
    valid &= gpu_validate(
        impl.device,
        dst_impl != nil,
        "copy destination is not a live buffer",
        loc,
    )
    if !valid {
        return
    }

    valid = true
    valid &= gpu_validate(impl.device, !src_impl.destroyed, "copy source has been destroyed", loc)
    valid &= gpu_validate(
        impl.device,
        !dst_impl.destroyed,
        "copy destination has been destroyed",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        source.device == impl.device,
        "copy source belongs to another device",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        destination.device == impl.device,
        "copy destination belongs to another device",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        source != destination,
        "copying between a buffer and itself is not allowed",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        .Copy_Src in src_impl.public_usage,
        "copy source requires the [Copy_Src] usage",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        .Copy_Dst in dst_impl.public_usage,
        "copy destination requires the [Copy_Dst] usage",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        source_offset % 4 == 0,
        "copy source offset must be a multiple of 4",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        destination_offset % 4 == 0,
        "copy destination offset must be a multiple of 4",
        loc,
    )
    valid &= gpu_validate(impl.device, size % 4 == 0, "copy size must be a multiple of 4", loc)
    // Check ranges with subtraction so an overflowing offset cannot pass.
    valid &= gpu_validate(
        impl.device,
        source_offset <= src_impl.visible_size && size <= src_impl.visible_size - source_offset,
        "copy source range is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        destination_offset <= dst_impl.visible_size &&
        size <= dst_impl.visible_size - destination_offset,
        "copy destination range is out of bounds",
        loc,
    )
    if !valid || size == 0 {
        return
    }

    // Recorded outside any pass, so these uses land in the command buffer's
    // one-command global scope; source and destination are ordered, not
    // concurrent.
    vk_command_encoder_track_buffer(
        command_encoder,
        source,
        {.Copy_Src},
        "buffer usage conflict in copy_buffer_to_buffer",
        loc,
    )
    vk_command_encoder_track_buffer(
        command_encoder,
        destination,
        {.Copy_Dst},
        "buffer usage conflict in copy_buffer_to_buffer",
        loc,
    )
    vk_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
    vk_flush_pending_transitions(device_impl, impl.cmdbuf, loc)

    // The source bytes must be initialized; the destination range becomes
    // defined once the copy has written it.
    tracker := &impl.cmdbuf.tracker
    vk_tracker_record_buffer_needs(tracker, source, source_offset, source_offset + size)
    tracker_record_buffer_init(
        tracker,
        destination,
        {start = destination_offset, end = destination_offset + size},
        .Implicitly_Initialized,
    )

    // Record the copy after its barrier has been emitted.
    region := vk.BufferCopy {
        srcOffset = vk.DeviceSize(source_offset),
        dstOffset = vk.DeviceSize(destination_offset),
        size      = vk.DeviceSize(size),
    }
    device_impl.fp.CmdCopyBuffer(
        impl.cmdbuf.current_cmdbuf,
        src_impl.vk_buffer,
        dst_impl.vk_buffer,
        1,
        &region,
    )
}

/*
Moves a texture subresource range to `uses` and emits its pending transitions.

The update is recorded directly in the command buffer's texture tracker; the
tracker's pending transitions are encoded immediately so the copy or clear that
follows runs after them. The whole `mip_count` span is covered so multi-mip
clears and copies transition every subresource they touch.

Inputs:

- `encoder_impl`: Encoder whose command buffer receives the transitions.
- `texture`: Texture being transitioned.
- `mip_level`: First mip level in the range.
- `mip_count`: Number of mip levels in the range.
- `base_layer`: First array layer in the range.
- `layer_count`: Number of array layers in the range.
- `aspect`: Aspect mask used for the emitted image barriers.
- `uses`: Usage state to move the range to.
- `loc`: Caller location forwarded to handle and barrier helpers.
*/
vk_command_encoder_record_texture_transition :: proc(
    encoder_impl: ^VK_Command_Encoder_Impl,
    texture: Texture,
    mip_level: u32,
    mip_count: u32,
    base_layer: u32,
    layer_count: u32,
    aspect: Texture_Aspect,
    uses: Texture_Uses,
    loc := #caller_location,
) {
    selector := Texture_Selector {
        mip_start   = mip_level,
        mip_count   = mip_count,
        layer_start = base_layer,
        layer_count = layer_count,
    }
    texture_impl := vk_texture_get_impl(texture, loc)
    device_impl := vk_device_get_impl(encoder_impl.device, loc)

    // Update the tracker and collect the transitions this move needs.
    texture_tracker_set_single(
        &encoder_impl.cmdbuf.tracker.textures,
        vk_tracked_texture(texture, texture_impl),
        selector,
        uses,
    )

    // Emit the pending transitions directly; the command that needs the new
    // state follows them. Iterate the slice to avoid the dynamic-array range
    // snapshot path under `-disable-assert`.
    for &transition in encoder_impl.cmdbuf.tracker.textures.temp[:] {
        vk_record_transition_texture(
            device_impl,
            encoder_impl.cmdbuf.current_cmdbuf,
            transition.texture,
            Image_Subresource_Range {
                aspect            = aspect,
                base_mip_level    = transition.selector.mip_start,
                mip_level_count   = transition.selector.mip_count,
                base_array_layer  = transition.selector.layer_start,
                array_layer_count = transition.selector.layer_count,
            },
            transition.from,
            transition.to,
            transition.from != TEXTURE_USES_UNKNOWN,
            loc,
        )
    }
    texture_tracker_clear_pending(&encoder_impl.cmdbuf.tracker.textures)
}

/*
Returns the number of buffer bytes a linear texture copy layout touches.

This mirrors the arithmetic `vk_texture_buffer_copy_check` validates and is
used to tell the memory-initialization tracker exactly which source bytes a
transfer reads or which destination bytes it writes. Both `0` and
`COPY_STRIDE_UNDEFINED` mean an unspecified stride, matching the public layout
contract.

Inputs:

- `format`: Texture format whose block layout describes the transfer.
- `aspect`: Single aspect being copied.
- `layout`: Caller-provided buffer layout.
- `size`: Copy extent in texels or blocks.

Returns:

- Byte span of the transfer data without `layout.offset`; the caller adds the
  offset to get the buffer range.
*/
@(private)
vk_copy_required_buffer_bytes :: proc(
    format: Texture_Format,
    aspect: Texture_Aspect,
    layout: Texel_Copy_Buffer_Layout,
    size: Extent_3D,
) -> u64 {
    block_width, block_height := texture_format_block_dimensions(format)
    block_size := texture_format_block_copy_size(format, aspect)
    width_blocks := u64((size.width + block_width - 1) / block_width)
    height_blocks := u64((size.height + block_height - 1) / block_height)
    layers := u64(size.depth_or_array_layers)
    bytes_in_last_row := width_blocks * u64(block_size)

    // Default to tightly packed rows padded to 256 bytes when no pitch is set.
    bytes_per_row := u64(layout.bytes_per_row)
    if layout.bytes_per_row == COPY_STRIDE_UNDEFINED || layout.bytes_per_row == 0 {
        bytes_per_row = align_size(bytes_in_last_row, 256)
    }
    // Default to the copy's block height when no image height is set.
    rows_per_image := u64(layout.rows_per_image)
    if layout.rows_per_image == COPY_STRIDE_UNDEFINED || layout.rows_per_image == 0 {
        rows_per_image = height_blocks
    }

    // Sum in 128 bits so huge caller strides cannot wrap the size check.
    required: u128
    if layers > 1 {
        required += u128(bytes_per_row) * u128(rows_per_image) * u128(layers - 1)
    }
    if height_blocks > 1 {
        required += u128(bytes_per_row) * u128(height_blocks - 1)
    }
    required += u128(bytes_in_last_row)
    return u64(required)
}

/*
Records that a byte range must contain initialized memory.

Vulkan buffer fills work in 4-byte units, so the range is widened outward to
4-byte alignment before draining uninitialized holes. Shared by encoder
transfers, pass bindings and acceleration-structure builds.

Inputs:

- `tracker`: Command-buffer tracker receiving the initialization request.
- `buffer`: Buffer whose range is read.
- `start`: First byte read.
- `end`: One-past-the-last byte read.
*/
@(private)
vk_tracker_record_buffer_needs :: proc(tracker: ^Tracker, buffer: Buffer, start, end: u64) {
    if start >= end {
        return
    }
    // Fill operations cannot address sub-4-byte pieces.
    aligned_start := start & ~u64(3)
    aligned_end := (end + 3) & ~u64(3)
    tracker_record_buffer_init(
        tracker,
        buffer,
        {start = aligned_start, end = aligned_end},
        .Needs_Initialized_Memory,
    )
}

/*
Validates a buffer<->texture copy shared by both transfer directions.

The check covers live handles on this device, copy usages, single-sampled
textures, mip bounds, aspect validity, rectangle bounds, compressed block
alignment and the linear buffer layout, including its 256-byte row pitch rule
and the buffer size needed for the described data.

Inputs:

- `device_impl`: Device owning both resources and its function table.
- `texture`: Public texture handle named by the copy.
- `texture_impl`: Resolved implementation of `texture`.
- `buffer`: Public buffer handle named by the copy.
- `buffer_impl`: Resolved implementation of `buffer`.
- `texture_info`: Texture side, including mip, origin and aspect.
- `buffer_info`: Buffer side, including its layout.
- `size`: Copy extent.
- `buffer_to_texture`: `true` for buffer-to-texture, `false` for the reverse.
- `loc`: Caller location reported with validation errors.

Returns:

- `true` when the copy can be recorded, `false` after reporting errors.
*/
vk_texture_buffer_copy_check :: proc(
    device_impl: ^VK_Device_Impl,
    texture: Texture,
    texture_impl: ^VK_Texture_Impl,
    buffer: Buffer,
    buffer_impl: ^VK_Buffer_Impl,
    texture_info: Texel_Copy_Texture_Info,
    buffer_info: Texel_Copy_Buffer_Info,
    size: Extent_3D,
    buffer_to_texture: bool,
    loc := #caller_location,
) -> bool {
    device := Device(device_impl)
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

    if buffer_to_texture {
        valid &= gpu_validate(
            device,
            .Copy_Dst in texture_impl.public_usage,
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
            .Copy_Src in texture_impl.public_usage,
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
        texture_impl.sample_count == 1,
        "multisampled textures cannot be copied to or from a buffer",
        loc,
    )
    valid &= gpu_validate(
        device,
        texture_info.mip_level < texture_impl.num_levels,
        "copy mip level is out of bounds",
        loc,
    )

    // The copy must select exactly one aspect the format owns; depth/stencil
    // formats also enforce their direction-specific copy support rules.
    aspects := texture_format_aspects_from(texture_impl.format)
    selected_aspects := vk_texture_copy_aspects(texture_impl.format, texture_info.aspect)
    aspect_ok := card(selected_aspects) == 1 &&
        texture_format_depth_stencil_copy_supported(
            texture_impl.format,
            texture_info.aspect,
            buffer_to_texture,
        )
    valid &= gpu_validate(
        device,
        aspect_ok,
        "copy aspect is not valid for the texture format",
        loc,
    )
    if !valid {
        return false
    }

    // Compute the selected mip extents and check the copy rectangle in 64 bits
    // so huge origins and sizes cannot wrap past the bounds test.
    mip_width := max(u32(1), u32(texture_impl.vk_extent.width) >> texture_info.mip_level)
    mip_height := max(u32(1), u32(texture_impl.vk_extent.height) >> texture_info.mip_level)
    mip_depth := max(u32(1), u32(texture_impl.vk_extent.depth) >> texture_info.mip_level)

    valid &= gpu_validate(
        device,
        u64(texture_info.origin.x) + u64(size.width) <= u64(mip_width) &&
        u64(texture_info.origin.y) + u64(size.height) <= u64(mip_height),
        "copy rectangle is out of bounds",
        loc,
    )
    if texture_impl.dimension == .D3 {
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
            u64(texture_impl.num_layers),
            "copy layers are out of bounds",
            loc,
        )
    }

    layout := buffer_info.layout

    // The aspect check above guarantees a non-zero block size.
    block_width, block_height := texture_format_block_dimensions(texture_impl.format)
    block_size := texture_format_block_copy_size(texture_impl.format, texture_info.aspect)
    width_blocks := u64((size.width + block_width - 1) / block_width)
    height_blocks := u64((size.height + block_height - 1) / block_height)
    layers := u64(size.depth_or_array_layers)
    bytes_in_last_row := width_blocks * u64(block_size)

    // Depth/stencil copies require four-byte alignment even for one-byte
    // stencil blocks; other formats align to their texel block size.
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

    // Compressed copies must start and end on whole texel blocks.
    if texture_format_is_compressed(texture_impl.format) {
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

    // Both zero and `COPY_STRIDE_UNDEFINED` mean the stride was omitted.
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
        // A row pitch is required as soon as there is more than one row or
        // more than one array-layer image to place.
        valid &= gpu_validate(
            device,
            height_blocks <= 1 && layers <= 1,
            "copy bytesPerRow is required for a multi-row copy",
            loc,
        )
        bytes_per_row = align_size(bytes_in_last_row, 256)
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
Copies a linear buffer region into a texture subresource region.

Validation checks the buffer and texture state, usages, aspect, bounds,
compressed block alignment and the buffer layout through
`vk_texture_buffer_copy_check`. Source bytes are marked as read and the
destination range is initialized according to whether the copy covers the whole
subresource. Both sides transition before the Vulkan copy is recorded.

Inputs:

- `command_encoder`: Encoder receiving the copy.
- `source`: Buffer side with its linear layout.
- `destination`: Texture side with mip, origin and aspect.
- `copy_size`: Copy extent.
- `loc`: Caller location forwarded to validation and barrier helpers.
*/
vk_command_encoder_copy_buffer_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Buffer_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !vk_command_encoder_require_idle(impl, loc) {
        return
    }

    // Probe both handles in this device's tables before validating the copy.
    impl_device := vk_device_get_impl(impl.device, loc)
    src := source
    dst := destination
    size := copy_size

    src_impl := dhm_get_if_valid(
        &impl_device.buffers,
        unpack_handle(VK_Buffer_Handle, src.buffer.handle),
    )
    if src_impl == nil {
        gpu_report_validation_error(impl.device, "copy source is not a live buffer", loc)
        return
    }
    dst_impl := dhm_get_if_valid(
        &impl_device.textures,
        unpack_handle(VK_Texture_Handle, dst.texture.handle),
    )
    if dst_impl == nil {
        gpu_report_validation_error(impl.device, "copy destination is not a live texture", loc)
        return
    }

    if !vk_texture_buffer_copy_check(
        impl_device,
        dst.texture,
        dst_impl,
        src.buffer,
        src_impl,
        dst,
        src,
        size,
        true,
        loc,
    ) {
        return
    }
    if size.width == 0 || size.height == 0 || size.depth_or_array_layers == 0 {
        return
    }

    // Mark the source bytes that this copy reads as needing defined contents.
    tracker := &impl.cmdbuf.tracker
    required := vk_copy_required_buffer_bytes(dst_impl.format, dst.aspect, src.layout, size)
    vk_tracker_record_buffer_needs(
        tracker,
        src.buffer,
        src.layout.offset,
        src.layout.offset + required,
    )

    // Track the source buffer use and flush its barrier before the copy.
    vk_command_encoder_track_buffer(
        command_encoder,
        src.buffer,
        {.Copy_Src},
        "buffer usage conflict in copy_buffer_to_texture",
        loc,
    )
    vk_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
    vk_flush_pending_transitions(impl_device, impl.cmdbuf, loc)

    // Initialize the destination range: a full copy defines it outright,
    // while a partial copy clears the holes at submit before writing.
    is_3d := dst_impl.dimension == .D3
    dst_layers := u32(1) if is_3d else size.depth_or_array_layers
    dst_base_layer := u32(0) if is_3d else dst.origin.z
    dst_init_range := Texture_Init_Range {
        mip_start   = dst.mip_level,
        mip_end     = dst.mip_level + 1,
        layer_start = dst_base_layer,
        layer_end   = dst_base_layer + dst_layers,
    }
    switch copy_destination_init_kind(&dst_impl.desc, &dst, size) {
    case .Implicitly_Initialized:
        vk_command_buffer_record_texture_init(
            impl.cmdbuf,
            dst.texture,
            dst_init_range,
            .Implicitly_Initialized,
            dst.aspect,
            loc,
        )
    case .Needs_Initialized_Memory:
        vk_command_buffer_record_texture_init(
            impl.cmdbuf,
            dst.texture,
            dst_init_range,
            .Needs_Initialized_Memory,
            dst.aspect,
            loc,
        )
    case .Discarded:
        unreachable()
    }

    // Transition the destination into transfer-destination before copying.
    vk_command_encoder_record_texture_transition(
        encoder_impl = impl,
        texture      = dst.texture,
        mip_level    = dst.mip_level,
        mip_count    = 1,
        base_layer   = dst_base_layer,
        layer_count  = dst_layers,
        aspect       = dst.aspect,
        uses         = {.Copy_Dst},
        loc          = loc,
    )

    // Build the Vulkan copy region. Zero and the sentinel both mean the
    // layout stride was omitted, which Vulkan expresses as zero.
    block_width, block_height := texture_format_block_dimensions(dst_impl.format)
    block_size := texture_format_block_copy_size(dst_impl.format, dst.aspect)
    defined_pitch :=
        src.layout.bytes_per_row != COPY_STRIDE_UNDEFINED && src.layout.bytes_per_row != 0
    defined_rows :=
        src.layout.rows_per_image != COPY_STRIDE_UNDEFINED && src.layout.rows_per_image != 0
    buffer_row_length :=
        u32((src.layout.bytes_per_row / block_size) * block_width) if defined_pitch else 0
    buffer_image_height :=
        u32(src.layout.rows_per_image * block_height) if defined_rows else 0

    copy_region := vk.BufferImageCopy {
        bufferOffset      = vk.DeviceSize(src.layout.offset),
        bufferRowLength   = buffer_row_length,
        bufferImageHeight = buffer_image_height,
        imageSubresource  = vk.ImageSubresourceLayers {
            aspectMask     = vk_conv_to_image_aspect_flags(dst.aspect, dst_impl.format),
            mipLevel       = dst.mip_level,
            baseArrayLayer = is_3d ? 0 : dst.origin.z,
            layerCount     = is_3d ? 1 : size.depth_or_array_layers,
        },
        imageOffset       = vk.Offset3D {
            x = i32(dst.origin.x),
            y = i32(dst.origin.y),
            z = is_3d ? i32(dst.origin.z) : 0,
        },
        imageExtent       = vk.Extent3D {
            width  = size.width,
            height = size.height,
            depth  = is_3d ? size.depth_or_array_layers : 1,
        },
    }

    impl_device.fp.CmdCopyBufferToImage(
        impl.cmdbuf.current_cmdbuf,
        src_impl.vk_buffer,
        dst_impl.vk_image,
        .TRANSFER_DST_OPTIMAL,
        1,
        &copy_region,
    )
}

/*
Copies a texture subresource region into a linear buffer.

Validation checks the texture and buffer state, usages, aspect, bounds,
compressed block alignment and the destination layout through
`vk_texture_buffer_copy_check`. The source subresource is initialized if still
undefined and transitioned to copy-source, the destination buffer range is
marked as needing initialized contents, and its copy-destination barrier is
flushed before the Vulkan copy is recorded.

Inputs:

- `command_encoder`: Encoder receiving the copy.
- `source`: Texture side with mip, origin and aspect.
- `destination`: Buffer side with its linear layout.
- `copy_size`: Copy extent.
- `loc`: Caller location forwarded to validation and barrier helpers.
*/
vk_command_encoder_copy_texture_to_buffer :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Buffer_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !vk_command_encoder_require_idle(impl, loc) {
        return
    }

    // Probe both handles in this device's tables before validating the copy.
    impl_device := vk_device_get_impl(impl.device, loc)
    src := source
    dst := destination
    size := copy_size

    src_impl := dhm_get_if_valid(
        &impl_device.textures,
        unpack_handle(VK_Texture_Handle, src.texture.handle),
    )
    if src_impl == nil {
        gpu_report_validation_error(impl.device, "copy source is not a live texture", loc)
        return
    }
    dst_impl := dhm_get_if_valid(
        &impl_device.buffers,
        unpack_handle(VK_Buffer_Handle, dst.buffer.handle),
    )
    if dst_impl == nil {
        gpu_report_validation_error(impl.device, "copy destination is not a live buffer", loc)
        return
    }

    if !vk_texture_buffer_copy_check(
        impl_device,
        src.texture,
        src_impl,
        dst.buffer,
        dst_impl,
        src,
        dst,
        size,
        false,
        loc,
    ) {
        return
    }
    if size.width == 0 || size.height == 0 || size.depth_or_array_layers == 0 {
        return
    }

    // A source read needs defined texels; the destination buffer range needs
    // defined bytes for the whole layout span the copy touches.
    is_3d := src_impl.dimension == .D3
    src_layers := u32(1) if is_3d else size.depth_or_array_layers
    src_base_layer := u32(0) if is_3d else src.origin.z
    src_init_range := Texture_Init_Range {
        mip_start   = src.mip_level,
        mip_end     = src.mip_level + 1,
        layer_start = src_base_layer,
        layer_end   = src_base_layer + src_layers,
    }
    vk_command_buffer_record_texture_init(
        impl.cmdbuf,
        src.texture,
        src_init_range,
        .Needs_Initialized_Memory,
        src.aspect,
        loc,
    )
    required := vk_copy_required_buffer_bytes(src_impl.format, src.aspect, dst.layout, size)
    vk_tracker_record_buffer_needs(
        &impl.cmdbuf.tracker,
        dst.buffer,
        dst.layout.offset,
        dst.layout.offset + required,
    )

    // Transition the source texture before the destination buffer barrier and
    // the copy.
    vk_command_encoder_record_texture_transition(
        encoder_impl = impl,
        texture      = src.texture,
        mip_level    = src.mip_level,
        mip_count    = 1,
        base_layer   = src_base_layer,
        layer_count  = src_layers,
        aspect       = src.aspect,
        uses         = {.Copy_Src},
        loc          = loc,
    )

    vk_command_encoder_track_buffer(
        command_encoder,
        dst.buffer,
        {.Copy_Dst},
        "buffer usage conflict in copy_texture_to_buffer",
        loc,
    )
    vk_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
    vk_flush_pending_transitions(impl_device, impl.cmdbuf, loc)

    // Build the Vulkan copy region. Zero and the sentinel both mean the
    // layout stride was omitted, which Vulkan expresses as zero.
    block_width, block_height := texture_format_block_dimensions(src_impl.format)
    block_size := texture_format_block_copy_size(src_impl.format, src.aspect)
    defined_pitch :=
        dst.layout.bytes_per_row != COPY_STRIDE_UNDEFINED && dst.layout.bytes_per_row != 0
    defined_rows :=
        dst.layout.rows_per_image != COPY_STRIDE_UNDEFINED && dst.layout.rows_per_image != 0
    buffer_row_length :=
        u32((dst.layout.bytes_per_row / block_size) * block_width) if defined_pitch else 0
    buffer_image_height :=
        u32(dst.layout.rows_per_image * block_height) if defined_rows else 0

    copy_region := vk.BufferImageCopy {
        bufferOffset      = vk.DeviceSize(dst.layout.offset),
        bufferRowLength   = buffer_row_length,
        bufferImageHeight = buffer_image_height,
        imageSubresource  = vk.ImageSubresourceLayers {
            aspectMask     = vk_conv_to_image_aspect_flags(src.aspect, src_impl.format),
            mipLevel       = src.mip_level,
            baseArrayLayer = is_3d ? 0 : src.origin.z,
            layerCount     = is_3d ? 1 : size.depth_or_array_layers,
        },
        imageOffset       = vk.Offset3D {
            x = i32(src.origin.x),
            y = i32(src.origin.y),
            z = is_3d ? i32(src.origin.z) : 0,
        },
        imageExtent       = vk.Extent3D {
            width  = size.width,
            height = size.height,
            depth  = is_3d ? size.depth_or_array_layers : 1,
        },
    }

    impl_device.fp.CmdCopyImageToBuffer(
        impl.cmdbuf.current_cmdbuf,
        src_impl.vk_image,
        .TRANSFER_SRC_OPTIMAL,
        dst_impl.vk_buffer,
        1,
        &copy_region,
    )
}

/*
Copies one texture region into another.

The textures must be live on this encoder's device, have matching sample counts
and copy-compatible formats, select the same valid aspect, and keep both copy
rectangles in bounds. Depth/stencil and multisampled copies must cover the
whole subresource, compressed copies must be block aligned, and two ranges of
the same texture must not overlap a subresource. The destination is initialized
as full or cleared when partial, and both textures transition before the copy.

Inputs:

- `command_encoder`: Encoder receiving the copy.
- `source`: Source texture side with mip, origin and aspect.
- `destination`: Destination texture side with mip, origin and aspect.
- `copy_size`: Copy extent.
- `loc`: Caller location forwarded to validation and handle lookups.
*/
vk_command_encoder_copy_texture_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !vk_command_encoder_require_idle(impl, loc) {
        return
    }

    // Probe both textures in this device's table without panicking on stale
    // handles.
    device_impl := vk_device_get_impl(impl.device, loc)
    src_impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(VK_Texture_Handle, source.texture.handle),
    )
    dst_impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(VK_Texture_Handle, destination.texture.handle),
    )
    valid := gpu_validate(impl.device, src_impl != nil, "copy source is not a live texture", loc)
    valid &= gpu_validate(
        impl.device,
        dst_impl != nil,
        "copy destination is not a live texture",
        loc,
    )
    if !valid {
        return
    }

    valid = true
    valid &= gpu_validate(impl.device, !src_impl.destroyed, "copy source has been destroyed", loc)
    valid &= gpu_validate(
        impl.device,
        !dst_impl.destroyed,
        "copy destination has been destroyed",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        source.texture.device == impl.device,
        "copy source belongs to another device",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        destination.texture.device == impl.device,
        "copy destination belongs to another device",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        .Copy_Src in src_impl.public_usage,
        "copy source requires the [Copy_Src] usage",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        .Copy_Dst in dst_impl.public_usage,
        "copy destination requires the [Copy_Dst] usage",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        src_impl.sample_count == dst_impl.sample_count,
        "copy textures must have the same sample count",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        texture_format_remove_srgb_suffix(src_impl.format) ==
        texture_format_remove_srgb_suffix(dst_impl.format),
        "copy textures must have compatible formats",
        loc,
    )

    // Both sides must select the same valid aspect; depth/stencil formats
    // require every aspect the format owns, and multi-planar copies this
    // backend records are single-plane.
    src_aspects := vk_texture_copy_aspects(src_impl.format, source.aspect)
    dst_aspects := vk_texture_copy_aspects(dst_impl.format, destination.aspect)
    src_aspect_ok := card(src_aspects) > 0
    dst_aspect_ok := card(dst_aspects) > 0
    if texture_format_is_depth_stencil_format(src_impl.format) {
        src_aspect_ok = src_aspects == texture_format_aspects_from(src_impl.format)
    }
    if texture_format_is_depth_stencil_format(dst_impl.format) {
        dst_aspect_ok = dst_aspects == texture_format_aspects_from(dst_impl.format)
    }
    if texture_format_is_multi_planar(src_impl.format) {
        src_aspect_ok = card(src_aspects) == 1
    }
    if texture_format_is_multi_planar(dst_impl.format) {
        dst_aspect_ok = card(dst_aspects) == 1
    }
    valid &= gpu_validate(
        impl.device,
        src_aspect_ok,
        "copy source aspect is not valid for the texture format",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        dst_aspect_ok,
        "copy destination aspect is not valid for the texture format",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        src_aspects == dst_aspects,
        "copy source and destination aspects must match",
        loc,
    )

    valid &= gpu_validate(
        impl.device,
        source.mip_level < src_impl.num_levels,
        "copy source mip level is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        destination.mip_level < dst_impl.num_levels,
        "copy destination mip level is out of bounds",
        loc,
    )

    if valid {
        // Selected mip extents are rounded up to whole blocks for compressed
        // formats, matching the physical copyable size.
        src_mip_width := max(u32(1), u32(src_impl.vk_extent.width) >> source.mip_level)
        src_mip_height := max(u32(1), u32(src_impl.vk_extent.height) >> source.mip_level)
        src_mip_depth := max(u32(1), u32(src_impl.vk_extent.depth) >> source.mip_level)
        dst_mip_width := max(u32(1), u32(dst_impl.vk_extent.width) >> destination.mip_level)
        dst_mip_height := max(u32(1), u32(dst_impl.vk_extent.height) >> destination.mip_level)
        dst_mip_depth := max(u32(1), u32(dst_impl.vk_extent.depth) >> destination.mip_level)

        if texture_format_is_compressed(src_impl.format) {
            block_width, block_height := texture_format_block_dimensions(src_impl.format)
            src_mip_width = (src_mip_width + block_width - 1) / block_width * block_width
            src_mip_height = (src_mip_height + block_height - 1) / block_height * block_height
            dst_mip_width = (dst_mip_width + block_width - 1) / block_width * block_width
            dst_mip_height = (dst_mip_height + block_height - 1) / block_height * block_height
        }

        // Multisampled copies must cover the entire source and destination
        // subresource, while individual layers may still be selected.
        if src_impl.sample_count > 1 {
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
                "a multisampled copy must cover the whole subresource",
                loc,
            )
        }

        // Two ranges of the same texture must not share a subresource.
        if !_validate_copy_texture_to_texture_overlap(
            impl.device,
            source,
            destination,
            copy_size,
            src_impl.dimension,
            loc,
        ) {
            valid = false
        }

        // Depth/stencil copies must cover the whole subresource on both sides.
        if texture_format_is_depth_stencil_format(src_impl.format) {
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

        // Check rectangles and depth/layer ranges in 64 bits so additions
        // cannot wrap past the bounds test.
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

        src_is_3d := src_impl.dimension == .D3
        dst_is_3d := dst_impl.dimension == .D3
        if src_is_3d {
            valid &= gpu_validate(
                impl.device,
                u64(source.origin.z) + u64(copy_size.depth_or_array_layers) <=
                u64(src_mip_depth),
                "copy source depth is out of bounds",
                loc,
            )
        } else {
            valid &= gpu_validate(
                impl.device,
                u64(source.origin.z) + u64(copy_size.depth_or_array_layers) <=
                u64(src_impl.num_layers),
                "copy source layers are out of bounds",
                loc,
            )
        }
        if dst_is_3d {
            valid &= gpu_validate(
                impl.device,
                u64(destination.origin.z) + u64(copy_size.depth_or_array_layers) <=
                u64(dst_mip_depth),
                "copy destination depth is out of bounds",
                loc,
            )
        } else {
            valid &= gpu_validate(
                impl.device,
                u64(destination.origin.z) + u64(copy_size.depth_or_array_layers) <=
                u64(dst_impl.num_layers),
                "copy destination layers are out of bounds",
                loc,
            )
        }

        if texture_format_is_compressed(src_impl.format) {
            block_width, block_height := texture_format_block_dimensions(src_impl.format)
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
    }

    if !valid {
        return
    }
    if copy_size.width == 0 || copy_size.height == 0 || copy_size.depth_or_array_layers == 0 {
        return
    }

    // Layer coverage: 3D packs depth slices into one layer, 2D arrays copy
    // base_layer..base_layer+count.
    src_is_3d := src_impl.dimension == .D3
    dst_is_3d := dst_impl.dimension == .D3
    src_layers := u32(1) if src_is_3d else copy_size.depth_or_array_layers
    dst_layers := u32(1) if dst_is_3d else copy_size.depth_or_array_layers
    src_base_layer := u32(0) if src_is_3d else source.origin.z
    dst_base_layer := u32(0) if dst_is_3d else destination.origin.z

    src_init_range := Texture_Init_Range {
        mip_start   = source.mip_level,
        mip_end     = source.mip_level + 1,
        layer_start = src_base_layer,
        layer_end   = src_base_layer + src_layers,
    }
    vk_command_buffer_record_texture_init(
        impl.cmdbuf,
        source.texture,
        src_init_range,
        .Needs_Initialized_Memory,
        source.aspect,
        loc,
    )

    dst_init_range := Texture_Init_Range {
        mip_start   = destination.mip_level,
        mip_end     = destination.mip_level + 1,
        layer_start = dst_base_layer,
        layer_end   = dst_base_layer + dst_layers,
    }
    // Same rule as the buffer copy: a partial destination leaves the rest of the
    // subresource undefined, so it has to be cleared rather than assumed written.
    dst_copy_info := destination
    switch copy_destination_init_kind(&dst_impl.desc, &dst_copy_info, copy_size) {
    case .Implicitly_Initialized:
        vk_command_buffer_record_texture_init(
            cmdbuf  = impl.cmdbuf,
            texture = destination.texture,
            range   = dst_init_range,
            kind    = .Implicitly_Initialized,
            aspect  = destination.aspect,
            loc     = loc,
        )
    case .Needs_Initialized_Memory:
        vk_command_buffer_record_texture_init(
            cmdbuf  = impl.cmdbuf,
            texture = destination.texture,
            range   = dst_init_range,
            kind    = .Needs_Initialized_Memory,
            aspect  = destination.aspect,
            loc     = loc,
        )
    case .Discarded:
        unreachable()
    }

    vk_command_encoder_record_texture_transition(
        encoder_impl = impl,
        texture      = source.texture,
        mip_level    = source.mip_level,
        mip_count    = 1,
        base_layer   = src_base_layer,
        layer_count  = src_layers,
        aspect       = source.aspect,
        uses         = {.Copy_Src},
        loc          = loc,
    )
    vk_command_encoder_record_texture_transition(
        encoder_impl = impl,
        texture      = destination.texture,
        mip_level    = destination.mip_level,
        mip_count    = 1,
        base_layer   = dst_base_layer,
        layer_count  = dst_layers,
        aspect       = destination.aspect,
        uses         = {.Copy_Dst},
        loc          = loc,
    )

    copy_region := vk.ImageCopy {
        srcSubresource = vk.ImageSubresourceLayers {
            aspectMask     = vk_conv_to_image_aspect_flags(source.aspect, src_impl.format),
            mipLevel       = source.mip_level,
            baseArrayLayer = src_base_layer,
            layerCount     = src_layers,
        },
        srcOffset      = vk.Offset3D {
            x = i32(source.origin.x),
            y = i32(source.origin.y),
            z = src_is_3d ? i32(source.origin.z) : 0,
        },
        dstSubresource = vk.ImageSubresourceLayers {
            aspectMask     = vk_conv_to_image_aspect_flags(destination.aspect, dst_impl.format),
            mipLevel       = destination.mip_level,
            baseArrayLayer = dst_base_layer,
            layerCount     = dst_layers,
        },
        dstOffset      = vk.Offset3D {
            x = i32(destination.origin.x),
            y = i32(destination.origin.y),
            z = dst_is_3d ? i32(destination.origin.z) : 0,
        },
        extent         = vk.Extent3D {
            width  = copy_size.width,
            height = copy_size.height,
            depth  = copy_size.depth_or_array_layers if (src_is_3d || dst_is_3d) else 1,
        },
    }

    device_impl.fp.CmdCopyImage(
        impl.cmdbuf.current_cmdbuf,
        src_impl.vk_image,
        .TRANSFER_SRC_OPTIMAL,
        dst_impl.vk_image,
        .TRANSFER_DST_OPTIMAL,
        1,
        &copy_region,
    )
}

/*
Finishes recording and returns the command buffer for submission.

The encoder must be open, outside every pass, and not poisoned by an invalid
pass begin or end. An imbalanced debug group is reported but does not prevent
the finish. The returned command buffer receives the descriptor label, takes a
new owning reference for the caller, and the encoder stays alive until
`vk_command_encoder_release` drops its own reference.

Inputs:

- `command_encoder`: Encoder to finish.
- `descriptor`: Optional command-buffer description with a debug label.
- `loc`: Caller location reported on validation failures.

Returns:

- The finished `Command_Buffer`, or `{}` when finish is refused.
*/
vk_command_encoder_finish :: proc(
    command_encoder: Command_Encoder,
    descriptor: Command_Buffer_Descriptor = {},
    loc := #caller_location,
) -> Command_Buffer {
    impl := vk_command_encoder_get_impl(command_encoder, loc)

    // The encoder must be open and no pass may still be recording.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "finishing an encoder that is not encoding", loc)
        return {}
    }
    if impl.is_computing {
        gpu_report_validation_error(impl.device, "finishing an encoder in a compute pass", loc)
        return {}
    }
    if impl.is_rendering {
        gpu_report_validation_error(impl.device, "finishing an encoder in a render pass", loc)
        return {}
    }
    if impl.is_ray_tracing {
        gpu_report_validation_error(impl.device, "finishing an encoder in a ray tracing pass", loc)
        return {}
    }
    // Any earlier invalid pass begin or end makes the recording unusable.
    if impl.invalid {
        gpu_report_validation_error(impl.device, "finishing an invalid command encoder", loc)
        return {}
    }

    // Report an unclosed debug group but still let the recording finish.
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(impl.device, "debug group stack was not popped", loc)
        impl.debug_group_depth = 0
    }

    // Mark the encoder consumed before handing out the command buffer.
    impl.is_encoding = false

    // Fold the non-pass commands' usage in now. Passes have already folded
    // theirs at pass end, and every scope is closed by the time the encoder is.
    vk_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)

    // Apply the command-buffer label from the finish descriptor.
    if descriptor.label != "" {
        vk_command_buffer_set_label(impl.command_buffer, descriptor.label, loc)
    }

    // New, independent owner: whoever receives this return value.
    vk_command_buffer_add_ref(impl.command_buffer, loc)

    return impl.command_buffer
}

/*
Inserts a debug marker at the encoder's current position.

Debug markers and groups are accepted but not emitted: the backend keeps the
nesting balance for validation without recording Vulkan debug labels. A marker
is valid only while the encoder is still encoding.

Inputs:

- `command_encoder`: Open encoder receiving the marker.
- `marker_label`: Marker text; currently not emitted.
- `loc`: Caller location reported if the encoder has finished.
*/
vk_command_encoder_insert_debug_marker :: proc(
    command_encoder: Command_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
}

/*
Ends the innermost debug group on `command_encoder`.

An empty stack is a validation error that poisons the encoder for `finish`,
matching the pass encoders' behavior. Groups are counted, not emitted as
Vulkan debug regions.

Inputs:

- `command_encoder`: Open encoder whose group is being popped.
- `loc`: Caller location reported on validation failures.
*/
vk_command_encoder_pop_debug_group :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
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
}

/*
Starts a debug group on `command_encoder`.

The group is only counted for balance checking and is not emitted as a Vulkan
debug region; its label has no validation restrictions.

Inputs:

- `command_encoder`: Open encoder receiving the group.
- `group_label`: Group text; currently not emitted.
- `loc`: Caller location reported if the encoder has finished.
*/
vk_command_encoder_push_debug_group :: proc(
    command_encoder: Command_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    impl.debug_group_depth += 1
}

/*
Resolves a run of query results into a destination buffer.

The query set and destination buffer must be live on this encoder's device;
`destination` must expose `[Query_Resolve]`, `destination_offset` must be
256-byte aligned, the query range must fit the set, and every result row of
`results_per_query * 8` bytes must fit the buffer. The destination's barrier is
flushed before the resolve and the written range is marked initialized.

Inputs:

- `command_encoder`: Encoder receiving the resolve.
- `query_set`: Live query set to resolve.
- `first_query`: First query slot to resolve.
- `query_count`: Number of queries to resolve.
- `destination`: Buffer receiving the result rows.
- `destination_offset`: 256-byte aligned destination byte offset.
- `loc`: Caller location forwarded to validation and query helpers.
*/
vk_command_encoder_resolve_query_set :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    query_count: u32,
    destination: Buffer,
    destination_offset: u64,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !vk_command_encoder_require_idle(impl, loc) {
        return
    }

    // Check the owning devices before probing this device's tables so stale
    // cross-device handles cannot resolve an unrelated local resource.
    device_impl := vk_device_get_impl(impl.device, loc)
    valid := true
    set_impl: ^VK_Query_Set_Impl
    dest_impl: ^VK_Buffer_Impl

    if query_set == {} {
        valid &= gpu_validate(impl.device, false, "resolve query set is not a live set", loc)
    } else if query_set.device != impl.device {
        valid &= gpu_validate(
            impl.device,
            false,
            "resolve query set belongs to another device",
            loc,
        )
    } else {
        set_impl = dhm_get_if_valid(
            &device_impl.query_sets,
            unpack_handle(VK_Query_Set_Handle, query_set.handle),
        )
        valid &= gpu_validate(
            impl.device,
            set_impl != nil,
            "resolve query set is not a live set",
            loc,
        )
    }

    if destination == {} {
        valid &= gpu_validate(impl.device, false, "resolve destination is not a live buffer", loc)
    } else if destination.device != impl.device {
        valid &= gpu_validate(
            impl.device,
            false,
            "resolve destination belongs to another device",
            loc,
        )
    } else {
        dest_impl = dhm_get_if_valid(
            &device_impl.buffers,
            unpack_handle(VK_Buffer_Handle, destination.handle),
        )
        valid &= gpu_validate(
            impl.device,
            dest_impl != nil,
            "resolve destination is not a live buffer",
            loc,
        )
    }
    if !valid {
        return
    }

    valid = true
    valid &= gpu_validate(
        impl.device,
        !dest_impl.destroyed,
        "resolve destination has been destroyed",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        first_query <= set_impl.count && query_count <= set_impl.count - first_query,
        "resolve query range is out of bounds",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        .Query_Resolve in dest_impl.public_usage,
        "resolve destination requires the [Query_Resolve] usage",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        destination_offset % 256 == 0,
        "resolve destination offset must be a multiple of 256",
        loc,
    )

    // Each query row is `results_per_query` 64-bit values.
    total := u64(query_count) * u64(set_impl.results_per_query) * VK_QUERY_RESULT_SIZE
    valid &= gpu_validate(
        impl.device,
        destination_offset <= dest_impl.visible_size &&
        total <= dest_impl.visible_size - destination_offset,
        "resolve destination range is out of bounds",
        loc,
    )
    if !valid {
        return
    }

    // A resolve writes the destination, exactly as a copy into it would.
    vk_command_encoder_track_buffer(
        command_encoder,
        destination,
        {.Query_Resolve},
        "buffer usage conflict in resolve_query_set",
        loc,
    )

    // Emit the transition this resolve needs. Without it the barrier that moves
    // the destination out of its previous state is left pending, and the
    // `vkCmdCopyQueryPoolResults` write races whatever wrote it before (and any
    // copy that follows races the resolve).
    vk_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.global_scope, loc)
    vk_flush_pending_transitions(device_impl, impl.cmdbuf, loc)

    cmd := Resolve_Query_Set_Cmd {
        query_set          = query_set,
        start_query        = first_query,
        query_count        = query_count,
        destination        = destination,
        destination_offset = destination_offset,
    }
    vk_record_resolve_query_set(device_impl, impl.cmdbuf, cmd, loc)

    // The resolve defines the destination rows it wrote.
    if total > 0 {
        tracker_record_buffer_init(
            &impl.cmdbuf.tracker,
            destination,
            {start = destination_offset, end = destination_offset + total},
            .Implicitly_Initialized,
        )
    }
}

/*
Returns the debug label stored for `command_encoder`.

The returned string is borrowed from the device label store and stays valid
until the next `vk_command_encoder_set_label` or until the encoder is released.

Inputs:

- `command_encoder`: Live command encoder to inspect.
- `loc`: Caller location forwarded to handle lookups.
*/
vk_command_encoder_get_label :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> string {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    return vk_label_get(&device_impl.labels, .Command_Encoder, pack_handle(impl.handle))
}

/*
Sets the debug label stored for `command_encoder`.

The label is cloned into the device label store, so the caller may release its
copy immediately. An encoder records into a command buffer it does not own, so
there is no Vulkan object of its own to name.

Inputs:

- `command_encoder`: Live command encoder to update.
- `label`: New label text, or `""` to clear it.
- `loc`: Caller location forwarded to handle lookups.
*/
vk_command_encoder_set_label :: proc(
    command_encoder: Command_Encoder,
    label: string,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Store the borrowed label in the device label table.
    vk_label_set(&device_impl.labels, .Command_Encoder, pack_handle(impl.handle), label)
}

/*
Writes a timestamp through the command encoder.

This requires `[Timestamp_Query_Inside_Encoders]` and a live timestamp query set
on this device with `query_index` in range. Unlike pass timestamp writes, the
slot is reset immediately before the timestamp is recorded, and the write is
tracked so a later resolve sees its result.

Inputs:

- `command_encoder`: Open encoder receiving the timestamp.
- `query_set`: Timestamp query set to write.
- `query_index`: Slot inside `query_set`.
- `loc`: Caller location forwarded to feature and query validation.
*/
vk_command_encoder_write_timestamp :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !vk_command_encoder_require_idle(impl, loc) {
        return
    }
    device_impl := vk_device_get_impl(impl.device, loc)
    if !device_has_feature(impl.device, .Timestamp_Query_Inside_Encoders) {
        gpu_report_validation_error(
            impl.device,
            "command encoder timestamp writes require the " +
            "[Timestamp_Query_Inside_Encoders] feature",
            loc,
        )
        return
    }
    if !vk_timestamp_write_validate(impl.device, device_impl, query_set, query_index, loc) {
        return
    }
    vk_record_write_timestamp(device_impl, impl.cmdbuf, query_set, query_index, loc = loc)
}

/*
Increments the command encoder's reference count.

Used by pass objects, which hold a reference on their encoder for as long as
the pass handle is alive.

Inputs:

- `command_encoder`: Live command encoder to retain.
- `loc`: Caller location forwarded to handle lookups.
*/
vk_command_encoder_add_ref :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    add_ref(impl)
}

/*
Decrements the command encoder's reference count and retires it at zero.

When the last reference drops, an unfinished encoder abandons its unsubmitted
command buffer by releasing the encoder-owned command-buffer handle, which
cancels and recycles the submit-context slot. The encoder's label and table
entry are removed after that release.

Inputs:

- `command_encoder`: Command encoder to release.
- `loc`: Caller location forwarded to lookups and lifetime assertions.
*/
vk_command_encoder_release :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)

    if release_ref(impl) {
        // A pass still being open would retain the encoder; reaching zero with
        // it open would leave the pass pointing at a retired encoder.
        ensure(!impl.is_computing, "Releasing encoder while in compute state", loc)
        ensure(!impl.is_rendering, "Releasing encoder while in render state", loc)
        ensure(!impl.is_ray_tracing, "Releasing encoder while in ray tracing state", loc)

        // Dropping an unfinished encoder abandons its unsubmitted command
        // buffer. Its final command-buffer release cancels and recycles the slot.
        impl.is_encoding = false

        device_impl := vk_device_get_impl(impl.device, loc)
        if dhm_is_valid(
            &device_impl.command_buffers,
            unpack_handle(VK_Command_Buffer_Handle, impl.command_buffer.handle),
        ) {
            vk_command_buffer_release(impl.command_buffer, loc)
        }

        vk_label_remove(&device_impl.labels, .Command_Encoder, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.command_encoders, impl.handle)
    }
}

// -----------------------------------------------------------------------------
// @private procedures
// -----------------------------------------------------------------------------

/*
Returns the temporary arena allocator bound to the encoder's command buffer.

The arena is reset when the recording's completion fence signals, so allocations
from it stay valid only for the recording lifetime. Passes and internal helpers
use it for per-frame scratch without per-call heap allocations.

Inputs:

- `command_encoder`: Live command encoder.
- `loc`: Caller location forwarded to handle lookups.
*/
vk_command_encoder_arena_allocator :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> runtime.Allocator {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    return virtual.arena_allocator(&impl.cmdbuf.temp_arena)
}

/*
Records explicit buffer transitions directly into the active command buffer.

Internal callers use this when a buffer's transition sits outside the normal
command transcript, such as a staging ring's map-write to copy-source barrier.
The caller owns any tracker updates for the barriers it passes.

Inputs:

- `command_encoder`: Open and idle encoder receiving the barriers.
- `barriers`: Buffer transitions to encode in order.
- `loc`: Caller location forwarded to barrier encoding.
*/
vk_command_encoder_transition_buffers :: proc(
    command_encoder: Command_Encoder,
    barriers: []Buffer_State_Transition,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)
    if !vk_command_encoder_require_idle(impl, loc) {
        return
    }
    device_impl := vk_device_get_impl(impl.device, loc)
    vk_encode_barriers(device_impl, impl.cmdbuf, nil, barriers, loc)
}
