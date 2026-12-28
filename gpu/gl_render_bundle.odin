#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"

/*
WebGL2 render-bundle implementation: encoder recording, bundle creation and
bundle lifetime management.

A bundle encoder records the same command stream the render-pass path uses
and validates pipeline compatibility, bind groups, vertex/index buffers and
usage conflicts while recording. `gl_render_bundle_encoder_finish` moves
the recorded commands and the accumulated usage scope into a new bundle,
which a render pass replays through `Execute_Bundle_Cmd`. Both objects use
the device allocator and retire their handle table entry on the last
release.
*/

/*
State for one WebGL2 render bundle.

Wraps the shared bundle metadata with the table handle, the owned label,
and the recorded command stream plus usage scope moved in by the encoder.
*/
GL_Render_Bundle_Impl :: struct {
    // Shared bundle metadata: device, target formats, depth/stencil state,
    // sample count and multiview mask.
    using base: _Render_Bundle_Impl,
    // Key of this bundle in the device render-bundle table.
    handle:     GL_Render_Bundle_Handle,
    // Owned debug label text.
    label:      string,
    // Recorded command stream retained for resource ownership.
    commands:   Command_Allocator,
    // Pre-resolved replay operations built at finish.
    ops:        [dynamic]GL_Bundle_Op,
    // Usage scope accumulated while recording the bundle.
    scope:      Render_Bundle_Scope,
}

/*
State for one WebGL2 render-bundle encoder.

Wraps the shared encoder metadata with the table handle, the recorded
commands, the recording state used for draw validation and the usage scope
that every bound resource is merged into.
*/
GL_Render_Bundle_Encoder_Impl :: struct {
    // Shared encoder fields: device, encoding/failed flags, color/depth state,
    // sample count and multiview mask.
    using base:     _Render_Bundle_Encoder_Impl,
    // Key of this encoder in the device render-bundle-encoder table.
    handle:         GL_Render_Bundle_Encoder_Handle,
    // Owned debug label text.
    label:          string,
    // Allocator holding recorded commands and retained resources.
    commands:       Command_Allocator,
    // Layout of the active render pipeline, or `nil` for the empty layout.
    active_layout:  ^GL_Pipeline_Layout_Impl,
    // Which vertex-buffer slots currently have a bound buffer.
    vertex_buffers: [MAX_VERTEX_BUFFERS]bool,
    // Resolved byte size of each bound vertex buffer slot.
    vertex_sizes:   [MAX_VERTEX_BUFFERS]u64,
    // Bound bind groups by slot for validation and usage merging.
    bound_groups:   [MAX_BIND_GROUPS]Bind_Group,
    // Accumulated bundle usage scope for resources used while recording.
    scope:          Render_Bundle_Scope,
    // Whether finishing moved `scope` ownership into the new bundle.
    scope_moved:    bool,
}

/*
Resolves a render-bundle handle to its WebGL2 implementation.

Inputs:

- `render_bundle`: Render-bundle handle to look up.

Returns:

- Pointer to the live `GL_Render_Bundle_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
gl_render_bundle_get_impl :: #force_inline proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^GL_Render_Bundle_Impl {
    // Resolve through the owning device's render-bundle table.
    device_impl := gl_device_get_impl(render_bundle.device, loc)
    return get_handle_impl(&device_impl.render_bundles, render_bundle.handle, loc)
}

/*
Returns the shared `_Render_Bundle_Impl` portion of a bundle.

Inputs:

- `render_bundle`: Render-bundle handle to resolve.

Returns:

- Pointer to the shared render-bundle header.

Note:

- Panics through `gl_render_bundle_get_impl` when invalid.
*/
@(require_results)
gl_render_bundle_get_internal_impl :: proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // The shared header is embedded in the WebGL2 implementation.
    return &gl_render_bundle_get_impl(render_bundle, loc).base
}

/*
Returns GLES render-bundle metadata when the handle is still live.

Inputs:

- `render_bundle`: Public render-bundle handle.

Returns:

- Shared metadata header, or `nil` for a stale handle.
*/
@(require_results)
gl_render_bundle_get_internal_impl_if_valid :: proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // Empty or device-less handles cannot name a live bundle.
    if render_bundle == {} || render_bundle.device == nil {
        return nil
    }
    device_impl := gl_device_get_impl(render_bundle.device, loc)
    // Probe the table without panicking so stale handles return `nil`.
    impl := dhm_get_if_valid(
        &device_impl.render_bundles,
        unpack_handle(GL_Render_Bundle_Handle, render_bundle.handle),
    )
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Resolves a render-bundle encoder handle to its WebGL2 implementation.

Inputs:

- `encoder`: Encoder handle to look up.

Returns:

- Pointer to the live `GL_Render_Bundle_Encoder_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
gl_render_bundle_encoder_get_impl :: #force_inline proc "contextless" (
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> ^GL_Render_Bundle_Encoder_Impl {
    // Resolve through the owning device's encoder table.
    device_impl := gl_device_get_impl(encoder.device, loc)
    return get_handle_impl(&device_impl.render_bundle_encoders, encoder.handle, loc)
}

/*
Returns the shared `_Render_Bundle_Encoder_Impl` portion of an encoder.

Inputs:

- `encoder`: Encoder handle to resolve.

Returns:

- Pointer to the shared encoder header.

Note:

- Panics through `gl_render_bundle_encoder_get_impl` when invalid.
*/
@(require_results)
gl_render_bundle_encoder_get_internal_impl :: proc "contextless" (
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> ^_Render_Bundle_Encoder_Impl {
    // The shared encoder header is embedded in the implementation.
    return &gl_render_bundle_encoder_get_impl(encoder, loc).base
}

/*
Clones an optional label string for a recorded bundle command.

Inputs:

- `src`: Label text to copy; an empty string is stored as `""`.
- `allocator`: Allocator that owns the copy.

Returns:

- The cloned label, or `""` when `src` is empty.
*/
@(private = "file")
gl_rb_dup_string :: proc(src: string, allocator: runtime.Allocator) -> string {
    // Empty labels stay empty so no allocation is needed.
    if src == "" {
        return ""
    }
    return strings.clone(src, allocator)
}

/*
Copies dynamic-offset values for a recorded bundle command.

Inputs:

- `src`: Offsets to copy; an empty slice yields `nil`.
- `allocator`: Allocator that owns the copy.

Returns:

- A newly allocated copy of `src`, or `nil` when there is nothing to copy.
*/
@(private = "file")
gl_rb_dup_u32 :: proc(src: []u32, allocator: runtime.Allocator) -> []u32 {
    // Nothing to copy for an empty offset list.
    if len(src) == 0 {
        return nil
    }
    // Allocate and copy the offsets into device-owned memory.
    dst := make([]u32, len(src), allocator)
    copy(dst, src)
    return dst
}

/*
Creates a WebGL2 render-bundle encoder from a resolved descriptor.

Inputs:

- `device`: Device that will own the encoder.
- `descriptor`: Encoder descriptor with color formats, depth/stencil,
  multiview and label.
- `resolved`: Resolved descriptor validation and sample count from core.

Returns:

- A new `Render_Bundle_Encoder` handle, or `{}` when the encoder table
  cannot allocate.

Note:

- WebGL2 accepts only single-sample bundles, or 4x MSAA when the context
  supports it, and at most one multiview view; a rejected descriptor still
  publishes a failed encoder whose recording calls are no-ops.
*/
gl_create_render_bundle_encoder :: proc(
    device: Device,
    descriptor: Render_Bundle_Encoder_Descriptor,
    resolved: _Render_Bundle_Encoder_Descriptor_Impl,
    loc := #caller_location,
) -> Render_Bundle_Encoder {
    device_impl := gl_device_get_impl(device, loc)

    // WebGL2 has backend-specific MSAA and multiview restrictions; generic
    // attachment and format checks already ran in core.
    backend_valid := true
    backend_valid &= gpu_validate(
        device,
        resolved.sample_count == 1 ||
        (resolved.sample_count == 4 && device_impl.caps.max_samples >= 4),
        "multisampled render bundles require 4x MSAA support on the WebGL2 backend",
        loc,
    )
    backend_valid &= gpu_validate(
        device,
        descriptor.multiview == 0 || descriptor.multiview == 1,
        "multiview render bundles are not supported by the WebGL2 backend",
        loc,
    )
    // Track validity locally; the encoder is published either way.
    valid := resolved.valid && backend_valid

    // Publish the encoder with resolved sample/multiview metadata.
    enc_impl, enc_handle := add_impl(
        &device_impl.render_bundle_encoders,
        GL_Render_Bundle_Encoder_Impl {
            base = _Render_Bundle_Encoder_Impl {
                device         = device,
                is_encoding    = true,
                failed         = !valid,
                sample_count   = resolved.sample_count,
                multiview_mask = descriptor.multiview,
            },
            handle = {},
        },
    )
    if enc_impl == nil {
        return {}
    }
    // Clone the label and copy target state only for valid descriptors.
    enc_impl.handle = enc_handle
    if descriptor.label != "" {
        enc_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    // Target formats and depth/stencil state drive set_pipeline checks.
    if valid {
        enc_impl.color_count = min(u32(len(descriptor.color_formats)), u32(MAX_COLOR_ATTACHMENTS))
        for format, i in descriptor.color_formats[:enc_impl.color_count] {
            enc_impl.color_formats[i] = format
        }
        if descriptor.depth_stencil != nil {
            enc_impl.has_depth_stencil = true
            enc_impl.depth_stencil = descriptor.depth_stencil^
        }
    }
    // Initialize command storage and the bundle usage scope.
    command_allocator_init(&enc_impl.commands, device_impl.allocator, loc)
    render_bundle_scope_init(&enc_impl.scope, device_impl.allocator)
    return new_handle(Render_Bundle_Encoder, device, enc_handle)
}

/*
Reports whether a render-bundle encoder can record another command.

Inputs:

- `impl`: Render-bundle encoder implementation.

Returns:

- `true` when the encoder is encoding and not failed; `false` otherwise.

Note:

- Reports a validation error when recording after finish; failed encoders
  stay silent.
*/
@(require_results)
gl_rel_bundle_check_open :: proc(
    impl: ^GL_Render_Bundle_Encoder_Impl,
    loc := #caller_location,
) -> bool {
    // Failed encoders stay tombstoned; finished encoders report validation.
    if impl.failed {
        return false
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return false
    }
    return true
}

/*
Validates, retains and records the render pipeline for the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `pipeline`: Render pipeline to bind.

Note:

- Validates pipeline liveness/device and compatibility with the bundle's
  sample count, color formats and depth/stencil state, including the
  read-only depth/stencil rules; retains the pipeline and records a
  `Set_Render_Pipeline_Cmd`.
*/
gl_render_bundle_encoder_set_pipeline :: proc(
    encoder: Render_Bundle_Encoder,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    // Resolve the encoder and reject closed or failed encoders.
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    if !gl_rel_bundle_check_open(impl, loc) {
        return
    }
    // Resolve the pipeline, reporting stale or foreign handles.
    pipeline_impl, ok := gl_lookup_render_pipeline(impl.device, pipeline, loc)
    if !ok {
        impl.failed = true
        return
    }
    // Check target compatibility: sample count, color formats, depth/stencil.
    compat_ok := true
    if pipeline_impl.sample_count != impl.sample_count {
        gpu_report_validation_error(
            impl.device,
            "pipeline sample count does not match the bundle",
            loc,
        )
        compat_ok = false
    }
    if pipeline_impl.color_count != impl.color_count {
        gpu_report_validation_error(
            impl.device,
            "pipeline color target count does not match the bundle",
            loc,
        )
        compat_ok = false
    } else {
        for i in 0 ..< pipeline_impl.color_count {
            if pipeline_impl.color_formats[i] != impl.color_formats[i] {
                gpu_report_validation_error(
                    impl.device,
                    "pipeline color target format does not match the bundle",
                    loc,
                )
                compat_ok = false
                break
            }
        }
    }
    if pipeline_impl.has_depth_stencil != impl.has_depth_stencil {
        gpu_report_validation_error(
            impl.device,
            "pipeline depth/stencil compatibility does not match the bundle",
            loc,
        )
        compat_ok = false
    } else if pipeline_impl.has_depth_stencil {
        if pipeline_impl.depth_format != impl.depth_stencil.depth_stencil_format {
            gpu_report_validation_error(
                impl.device,
                "pipeline depth/stencil format does not match the bundle",
                loc,
            )
            compat_ok = false
        }
        if impl.depth_stencil.depth_read_only {
            if d, has_d := pipeline_impl.depth.?; has_d && d.mask {
                gpu_report_validation_error(
                    impl.device,
                    "pipeline writes depth while the bundle is read-only",
                    loc,
                )
                compat_ok = false
            }
        }
        if impl.depth_stencil.stencil_read_only {
            if s, has_s := pipeline_impl.stencil.?;
               has_s && (s.front.mask_write != 0 || s.back.mask_write != 0) {
                gpu_report_validation_error(
                    impl.device,
                    "pipeline writes stencil while the bundle is read-only",
                    loc,
                )
                compat_ok = false
            }
        }
    }
    // Any incompatibility fails the whole bundle encoder.
    if !compat_ok {
        impl.failed = true
        return
    }
    // Retain the pipeline, cache its layout and record the bind command.
    gl_render_pipeline_add_ref(pipeline, loc)
    impl.active_pipeline = pipeline
    impl.active_layout = pipeline_impl.layout_impl
    cmd := command_allocator_allocate(&impl.commands, Set_Render_Pipeline_Cmd, loc)
    cmd.pipeline = pipeline
}

/*
Validates, retains and records a bind group for the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `group_index`: Bind-group slot index.
- `group`: Bind group handle, or `{}` to clear.
- `dynamic_offsets`: Dynamic offsets for the group.

Note:

- Validates the slot, group liveness and dynamic offsets, merges the
  group's usage into the bundle scope, retains the group and copies the
  offsets into a `Set_Bind_Group_Cmd`.
*/
gl_render_bundle_encoder_set_bind_group :: proc(
    encoder: Render_Bundle_Encoder,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    if !gl_rel_bundle_check_open(impl, loc) {
        return
    }
    // Validate the bind-group slot, group liveness and dynamic offsets.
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
        impl.failed = true
        return
    }
    // Merge the group's usage into the bundle scope and reject conflicts.
    if group_impl != nil {
        conflict: Usage_Conflict
        if !render_bundle_scope_merge_bind_group(&impl.scope, &group_impl.used, &conflict) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages in a render bundle",
                loc,
            )
            impl.failed = true
            return
        }
    }
    // Retain the group for the command and copy its dynamic offsets.
    if group != {} {
        gl_bind_group_add_ref(group, loc)
    }
    if group_index < MAX_BIND_GROUPS {
        impl.bound_groups[group_index] = group
    }
    cmd := command_allocator_allocate(&impl.commands, Set_Bind_Group_Cmd, loc)
    cmd.index = group_index
    cmd.bind_group = group
    cmd.dynamic_offsets = gl_rb_dup_u32(dynamic_offsets, device_impl.allocator)
}

/*
Validates, retains and records a vertex-buffer binding.

Inputs:

- `encoder`: Open render-bundle encoder.
- `slot`: Vertex-buffer slot.
- `buffer`: Buffer with `Vertex` usage.
- `offset`: Byte offset into the buffer.
- `size`: Binding size or `WHOLE_SIZE`.

Note:

- Validates the slot limit, buffer liveness/usage, 4-byte offset alignment
  and range, records `Vertex` usage, retains the buffer and records a
  `Set_Vertex_Buffer_Cmd`.
*/
gl_render_bundle_encoder_set_vertex_buffer :: proc(
    encoder: Render_Bundle_Encoder,
    slot: u32,
    buffer: Buffer,
    offset: u64 = 0,
    size: u64 = WHOLE_SIZE,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    if !gl_rel_bundle_check_open(impl, loc) {
        return
    }
    // Validate the vertex slot against fixed and device limits.
    if slot >= MAX_VERTEX_BUFFERS ||
       slot >= _device_get_internal_impl(impl.device, loc).limits.max_vertex_buffers {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer slot exceeds the vertex buffer limit",
            loc,
        )
        impl.failed = true
        return
    }
    // Resolve the buffer and validate usage, alignment and range.
    buffer_impl, ok := gl_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        impl.failed = true
        return
    }
    if .Vertex not_in buffer_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer is missing the [Vertex] usage",
            loc,
        )
        impl.failed = true
        return
    }
    if offset % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer offset must be a multiple of 4",
            loc,
        )
        impl.failed = true
        return
    }
    visible := buffer_impl.visible_size
    if offset > visible {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer offset exceeds the buffer size",
            loc,
        )
        impl.failed = true
        return
    }
    resolved_size := visible - offset
    if size != WHOLE_SIZE {
        if size > visible - offset {
            gpu_report_validation_error(
                impl.device,
                "vertex buffer range exceeds the buffer size",
                loc,
            )
            impl.failed = true
            return
        }
        resolved_size = size
    }
    // Record vertex usage, retain the buffer and record the binding.
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(
        &impl.scope.usage,
        buffer_impl.tracker_index,
        buffer,
        {.Vertex},
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer or texture usages in a render bundle",
            loc,
        )
        impl.failed = true
        return
    }
    gl_buffer_add_ref(buffer, loc)
    impl.vertex_buffers[slot] = true
    impl.vertex_sizes[slot] = resolved_size
    cmd := command_allocator_allocate(&impl.commands, Set_Vertex_Buffer_Cmd, loc)
    cmd.slot = slot
    cmd.buffer = buffer
    cmd.offset = offset
    cmd.size = resolved_size
}

/*
Validates, retains and records an index-buffer binding.

Inputs:

- `encoder`: Open render-bundle encoder.
- `buffer`: Buffer with `Index` usage.
- `format`: Index format (`Uint16` or `Uint32`).
- `offset`: Byte offset into the buffer.
- `size`: Binding size or `WHOLE_SIZE`.

Note:

- Validates the format, buffer liveness/usage, index-size alignment and
  range, records `Index` usage, retains the buffer and records a
  `Set_Index_Buffer_Cmd`.
*/
gl_render_bundle_encoder_set_index_buffer :: proc(
    encoder: Render_Bundle_Encoder,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    if !gl_rel_bundle_check_open(impl, loc) {
        return
    }
    // Validate the index format before resolving the buffer.
    if format != .Uint16 && format != .Uint32 {
        gpu_report_validation_error(impl.device, "index format must be Uint16 or Uint32", loc)
        impl.failed = true
        return
    }
    // Resolve the buffer and validate usage, alignment and range.
    buffer_impl, ok := gl_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        impl.failed = true
        return
    }
    if .Index not_in buffer_impl.public_usage {
        gpu_report_validation_error(impl.device, "index buffer is missing the [Index] usage", loc)
        impl.failed = true
        return
    }
    index_size := u64(format == .Uint16 ? 2 : 4)
    if offset % index_size != 0 {
        gpu_report_validation_error(impl.device, "index buffer offset is misaligned", loc)
        impl.failed = true
        return
    }
    visible := buffer_impl.visible_size
    if offset > visible {
        gpu_report_validation_error(
            impl.device,
            "index buffer offset exceeds the buffer size",
            loc,
        )
        impl.failed = true
        return
    }
    resolved_size := visible - offset
    if size != WHOLE_SIZE {
        if size > visible - offset {
            gpu_report_validation_error(
                impl.device,
                "index buffer range exceeds the buffer size",
                loc,
            )
            impl.failed = true
            return
        }
        resolved_size = size
    }
    // Record index usage, retain the buffer and record the binding.
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(
        &impl.scope.usage,
        buffer_impl.tracker_index,
        buffer,
        {.Index},
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer or texture usages in a render bundle",
            loc,
        )
        impl.failed = true
        return
    }
    gl_buffer_add_ref(buffer, loc)
    impl.has_index_buffer = true
    impl.index_format = format
    impl.index_buffer_size = resolved_size
    cmd := command_allocator_allocate(&impl.commands, Set_Index_Buffer_Cmd, loc)
    cmd.buffer = buffer
    cmd.index_format = format
    cmd.offset = offset
    cmd.size = resolved_size
}

/*
Validates and records immediate data in a render bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `offset`: Destination offset in immediate data.
- `data`: Source immediate bytes.
- `size`: Byte size.

Note:

- Requires an active pipeline and layout, 4-byte aligned offset and size, and a
  range within the layout's immediate size; bytes are copied into encoder-owned
  storage.
*/
gl_render_bundle_encoder_set_immediates :: proc(
    encoder: Render_Bundle_Encoder,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    if !gl_rel_bundle_check_open(impl, loc) {
        return
    }
    if impl.active_pipeline == {} || impl.active_layout == nil {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        impl.failed = true
        return
    }
    if offset % 4 != 0 || size % 4 != 0 {
        gpu_report_validation_error(impl.device, "immediate data must be 4-byte aligned", loc)
        impl.failed = true
        return
    }
    if u64(offset) + u64(size) > u64(impl.active_layout.immediate_size) {
        gpu_report_validation_error(
            impl.device,
            "immediate data exceeds the pipeline layout size",
            loc,
        )
        impl.failed = true
        return
    }
    cmd := command_allocator_allocate(&impl.commands, Set_Immediate_Cmd, loc)
    cmd.offset = offset
    if size > 0 && data != nil {
        device_impl := gl_device_get_impl(impl.device, loc)
        src := cast([^]u8)data
        dst := make([]u8, int(size), device_impl.allocator)
        copy(dst, src[:int(size)])
        cmd.data = dst
    }
}

/*
Records a debug marker in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `marker_label`: Marker label to copy.

Note:

- The label is cloned with the device allocator and freed when the bundle
  releases its retained commands.
*/
gl_render_bundle_encoder_insert_debug_marker :: proc(
    encoder: Render_Bundle_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    if !gl_rel_bundle_check_open(impl, loc) {
        return
    }
    // Clone the marker label and record the marker command.
    device_impl := gl_device_get_impl(impl.device, loc)
    cmd := command_allocator_allocate(&impl.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = gl_rb_dup_string(marker_label, device_impl.allocator)
}

/*
Records a debug-group push in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `group_label`: Group label to copy.

Note:

- Increments the debug-group depth that is checked when the bundle is
  finished.
*/
gl_render_bundle_encoder_push_debug_group :: proc(
    encoder: Render_Bundle_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    if !gl_rel_bundle_check_open(impl, loc) {
        return
    }
    // Track nesting, clone the group label and record the push.
    impl.debug_group_depth += 1
    device_impl := gl_device_get_impl(impl.device, loc)
    cmd := command_allocator_allocate(&impl.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = gl_rb_dup_string(group_label, device_impl.allocator)
}

/*
Records a debug-group pop in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.

Note:

- Popping an empty debug-group stack reports a validation error and fails
  the encoder.
*/
gl_render_bundle_encoder_pop_debug_group :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    if !gl_rel_bundle_check_open(impl, loc) {
        return
    }
    // Popping an empty debug group fails the bundle encoder.
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.failed = true
        return
    }
    impl.debug_group_depth -= 1
    _ = command_allocator_allocate(&impl.commands, Pop_Debug_Group_Cmd, loc)
}

/*
Validates draw readiness for the current bundle encoder state.

Inputs:

- `impl`: Render-bundle encoder implementation.
- `indexed`: Whether the draw is indexed.
- `require_index`: Whether an index buffer must already be bound.

Returns:

- `true` when a pipeline is bound and the draw slots and bind groups
  validate; `false` after marking the encoder failed.
*/
@(require_results)
gl_rel_bundle_validate_draw :: proc(
    impl: ^GL_Render_Bundle_Encoder_Impl,
    indexed: bool,
    require_index: bool,
    loc := #caller_location,
) -> bool {
    // Require a pipeline, then validate draw slots and bind groups.
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        impl.failed = true
        return false
    }
    pipeline_impl := gl_render_pipeline_get_impl(impl.active_pipeline, loc)
    // Vertex/index slot requirements come from the shared draw validator.
    if !_render_pass_draw_slots_validate(
        impl.device,
        &pipeline_impl.base,
        impl.vertex_buffers[:],
        _render_pass_bind_groups_plus_vertex_buffers_exceeded(
            impl.device,
            _render_pass_bind_group_space_used(impl.bound_groups[:]),
            _render_pass_vertex_buffer_space_used(impl.vertex_buffers[:]),
        ),
        impl.has_index_buffer,
        impl.index_format,
        indexed,
        require_index,
        loc,
    ) {
        impl.failed = true
        return false
    }
    // Bind groups must satisfy the layout the pipeline was built for.
    if pipeline_impl.layout_impl != nil {
        if !gl_pipeline_bind_groups_validate(
            impl.device,
            pipeline_impl.layout_impl,
            impl.bound_groups,
            loc,
        ) {
            impl.failed = true
            return false
        }
        if !gl_bound_groups_texture_selectors_valid(
            impl.device,
            pipeline_impl.layout_impl,
            impl.bound_groups,
            loc,
        ) {
            impl.failed = true
            return false
        }
    }
    return true
}

/*
Validates vertex/instance ranges against the bound vertex buffers.

Inputs:

- `impl`: Render-bundle encoder implementation.
- `pipeline_impl`: Active render pipeline implementation.
- `first_vertex`, `vertex_count`: Vertex range.
- `first_instance`, `instance_count`: Instance range.
- `check_vertex`: Whether to validate the vertex range.

Returns:

- `true` when the ranges are valid; `false` after marking the encoder
  failed.
*/
@(require_results)
gl_render_bundle_vertex_ranges_ok :: proc(
    impl: ^GL_Render_Bundle_Encoder_Impl,
    pipeline_impl: ^GL_Render_Pipeline_Impl,
    first_vertex, vertex_count, first_instance, instance_count: u32,
    check_vertex: bool,
    loc := #caller_location,
) -> bool {
    // Delegate vertex/instance range validation to the shared helper.
    if !_render_pass_vertex_ranges_validate(
        impl.device,
        &pipeline_impl.base,
        impl.vertex_sizes[:],
        first_vertex,
        vertex_count,
        first_instance,
        instance_count,
        check_vertex,
        loc,
    ) {
        impl.failed = true
        return false
    }
    return true
}

/*
Validates and records a non-indexed draw in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `vertex_count`: Number of vertices per instance.
- `instance_count`: Number of instances.
- `first_vertex`: First vertex index.
- `first_instance`: First instance index.

Note:

- Validates draw state and vertex/instance ranges before recording a
  `Draw_Cmd`.
*/
gl_render_bundle_encoder_draw :: proc(
    encoder: Render_Bundle_Encoder,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    // Reject closed/failed encoders and require valid draw state.
    if !gl_rel_bundle_check_open(impl, loc) ||
       !gl_rel_bundle_validate_draw(impl, false, false, loc) {
        return
    }
    // Vertex and instance ranges must fit the bound vertex buffers.
    pipeline_impl := gl_render_pipeline_get_impl(impl.active_pipeline, loc)
    if !gl_render_bundle_vertex_ranges_ok(
        impl,
        pipeline_impl,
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
    cmd := command_allocator_allocate(&impl.commands, Draw_Cmd, loc)
    cmd.vertex_count = vertex_count
    cmd.instance_count = instance_count
    cmd.first_vertex = first_vertex
    cmd.first_instance = first_instance
}

/*
Validates and records an indexed draw in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `index_count`: Number of indices.
- `instance_count`: Number of instances.
- `first_index`: First index offset.
- `base_vertex`: Signed vertex base added to indices.
- `first_instance`: First instance index.

Note:

- A non-zero `base_vertex` requires desktop OpenGL 3.2+ or OpenGL ES 3.2+ and
  otherwise fails the encoder; instance ranges and the index range are
  validated before recording a `Draw_Indexed_Cmd`.
*/
gl_render_bundle_encoder_draw_indexed :: proc(
    encoder: Render_Bundle_Encoder,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    // Reject closed/failed encoders and require valid draw state.
    if !gl_rel_bundle_check_open(impl, loc) ||
       !gl_rel_bundle_validate_draw(impl, true, true, loc) {
        return
    }
    // Contexts without base-vertex draws cannot add a vertex offset.
    if base_vertex != 0 {
        device_impl := gl_device_get_impl(impl.device, loc)
        if !gl_indexed_base_vertex_supported(&device_impl.caps) {
            gpu_report_validation_error(
                impl.device,
                "non-zero base_vertex requires OpenGL 3.2 or OpenGL ES 3.2",
                loc,
            )
            impl.failed = true
            return
        }
    }
    // Instance ranges are validated before the index range.
    pipeline_impl := gl_render_pipeline_get_impl(impl.active_pipeline, loc)
    if !gl_render_bundle_vertex_ranges_ok(
        impl,
        pipeline_impl,
        0,
        0,
        first_instance,
        instance_count,
        false,
        loc,
    ) {
        return
    }
    // The index range must fit the bound index buffer, when present.
    if impl.has_index_buffer {
        if !_render_pass_index_range_validate(
            impl.device,
            impl.index_format,
            impl.index_buffer_size,
            index_count,
            first_index,
            loc,
        ) {
            impl.failed = true
            return
        }
    }
    // Record the validated indexed draw.
    cmd := command_allocator_allocate(&impl.commands, Draw_Indexed_Cmd, loc)
    cmd.index_count = index_count
    cmd.instance_count = instance_count
    cmd.first_index = first_index
    cmd.base_vertex = base_vertex
    cmd.first_instance = first_instance
}

/*
Validates and records an indirect draw in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `indirect_buffer`: Buffer with `[Indirect]` usage.
- `indirect_offset`: Byte offset of the indirect arguments.
- `indexed`: Whether the draw is indexed (20-byte vs 16-byte arguments).

Note:

- Requires desktop OpenGL 4.0+ or OpenGL ES 3.1+, validates draw state, buffer
  liveness/usage and argument range, records `Indirect` usage and allocates a
  `Draw_Indirect_Cmd`.
*/
@(private = "file")
gl_render_bundle_encoder_draw_indirect :: proc(
    encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    indexed: bool,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    if !gl_rel_bundle_check_open(impl, loc) ||
       !gl_rel_bundle_validate_draw(impl, indexed, false, loc) {
        return
    }
    device_impl := gl_device_get_impl(impl.device, loc)
    if !gl_indirect_draw_supported(&device_impl.caps) {
        gpu_report_validation_error(
            impl.device,
            "indirect draw calls require OpenGL 4.0 or OpenGL ES 3.1",
            loc,
        )
        impl.failed = true
        return
    }
    buffer_impl, ok := gl_lookup_buffer(impl.device, indirect_buffer, loc)
    if !ok {
        impl.failed = true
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
        impl.failed = true
        return
    }
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(
        &impl.scope.usage,
        buffer_impl.tracker_index,
        indirect_buffer,
        {.Indirect},
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer or texture usages in a render bundle",
            loc,
        )
        impl.failed = true
        return
    }
    gl_buffer_add_ref(indirect_buffer, loc)
    cmd := command_allocator_allocate(&impl.commands, Draw_Indirect_Cmd, loc)
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.count = 1
    cmd.family = .Draw_Indexed if indexed else .Draw
}

/*
Records a non-indexed indirect draw in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `indirect_buffer`: Indirect-argument buffer.
- `indirect_offset`: Byte offset of the arguments.

Note:

- Delegates to `gl_render_bundle_encoder_draw_indirect` as a non-indexed draw.
*/
gl_render_bundle_encoder_draw_indirect_wrapper :: proc(
    encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Delegate as a non-indexed indirect draw.
    gl_render_bundle_encoder_draw_indirect(encoder, indirect_buffer, indirect_offset, false, loc)
}

/*
Records an indexed indirect draw in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `indirect_buffer`: Indirect-argument buffer.
- `indirect_offset`: Byte offset of the arguments.

Note:

- Delegates to `gl_render_bundle_encoder_draw_indirect` as an indexed draw.
*/
gl_render_bundle_encoder_draw_indexed_indirect_wrapper :: proc(
    encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Delegate as an indexed indirect draw.
    gl_render_bundle_encoder_draw_indirect(encoder, indirect_buffer, indirect_offset, true, loc)
}

/*
Returns the encoder's debug label.

Inputs:

- `encoder`: Encoder whose label is queried.

Returns:

- The stored label string.
*/
gl_render_bundle_encoder_get_label :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the encoder implementation.
    return gl_render_bundle_encoder_get_impl(encoder, loc).label
}

/*
Replaces the encoder's debug label.

Inputs:

- `encoder`: Encoder whose label is replaced.
- `label`: New label text.

Note:

- The previous label is freed before the new one is cloned, so `label`
  must not alias the encoder's current label.
*/
gl_render_bundle_encoder_set_label :: proc(
    encoder: Render_Bundle_Encoder,
    label: string,
    loc := #caller_location,
) {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    // Resolve the allocator that owns the label text.
    device_impl := gl_device_get_impl(impl.device, loc)
    // Free the old label and clone the replacement.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the render-bundle encoder's reference count.

Inputs:

- `encoder`: Encoder to retain.
*/
gl_render_bundle_encoder_add_ref :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    // Retain the render-bundle encoder implementation.
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 render-bundle encoder.

Inputs:

- `encoder`: Encoder handle whose reference is dropped.

Note:

- Empty and stale handles are ignored; the last reference frees unmoved
  scope state, releases retained command resources, destroys the command
  allocator, frees the label and retires the table entry.
*/
gl_render_bundle_encoder_release :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    // Empty handles name no live encoder.
    if encoder == {} {
        return
    }
    device_impl := gl_device_get_impl(encoder.device, loc)
    // Probe without panicking so stale handles are ignored.
    impl := dhm_get_if_valid(
        &device_impl.render_bundle_encoders,
        unpack_handle(GL_Render_Bundle_Encoder_Handle, encoder.handle),
    )
    if impl == nil {
        return
    }
    // Last reference: close encoding, release resources and retire the entry.
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        // Free the usage scope unless finishing moved it into a bundle.
        impl.is_encoding = false
        if !impl.scope_moved {
            render_bundle_scope_free(&impl.scope)
        }
        // Release command-retained resources and the command storage itself.
        gl_command_allocator_release_retained(device_impl, &impl.commands, true, loc)
        command_allocator_destroy(&impl.commands, loc)
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.render_bundle_encoders, impl.handle)
    }
}

/*
Builds the pre-resolved replay operation list for a finished bundle.

Every command handle is resolved once here while the bundle retains its
resources, so per-frame replay never probes public handle tables.
*/
@(private = "file")
gl_render_bundle_build_ops :: proc(
    device_impl: ^GL_Device_Impl,
    commands: ^Command_Allocator,
    loc := #caller_location,
) -> [dynamic]GL_Bundle_Op {
    ops := make([dynamic]GL_Bundle_Op, 0, 16, device_impl.allocator)
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        #partial switch cmd in raw_cmd^ {
        case Set_Render_Pipeline_Cmd:
            if cmd.pipeline != {} {
                append(
                    &ops,
                    GL_Bundle_Set_Pipeline_Op {
                        pipeline = gl_render_pipeline_get_impl(cmd.pipeline, loc),
                    },
                )
            }
        case Set_Bind_Group_Cmd:
            if cmd.bind_group != {} {
                append(
                    &ops,
                    GL_Bundle_Set_Bind_Group_Op {
                        index = cmd.index,
                        group = gl_bind_group_get_impl(cmd.bind_group, loc),
                        offsets = cmd.dynamic_offsets,
                    },
                )
            } else {
                append(&ops, GL_Bundle_Set_Bind_Group_Op{index = cmd.index})
            }
        case Set_Vertex_Buffer_Cmd:
            if cmd.buffer != {} {
                impl := gl_buffer_get_impl(cmd.buffer, loc)
                append(
                    &ops,
                    GL_Bundle_Set_Vertex_Buffer_Op {
                        slot = cmd.slot,
                        gl_buffer = impl.gl_buffer,
                        offset = cmd.offset,
                        size = cmd.size,
                    },
                )
            }
        case Set_Index_Buffer_Cmd:
            if cmd.buffer != {} {
                impl := gl_buffer_get_impl(cmd.buffer, loc)
                append(
                    &ops,
                    GL_Bundle_Set_Index_Buffer_Op {
                        gl_buffer = impl.gl_buffer,
                        offset = cmd.offset,
                        size = cmd.size,
                        format = cmd.index_format,
                    },
                )
            }
        case Set_Immediate_Cmd:
            if len(cmd.data) > 0 {
                append(
                    &ops,
                    GL_Bundle_Set_Immediate_Op {
                        offset = cmd.offset,
                        data = cmd.data,
                    },
                )
            }
        case Draw_Cmd:
            append(
                &ops,
                GL_Bundle_Draw_Op {
                    vertex_count = cmd.vertex_count,
                    instance_count = cmd.instance_count,
                    first_vertex = cmd.first_vertex,
                    first_instance = cmd.first_instance,
                },
            )
        case Draw_Indexed_Cmd:
            append(
                &ops,
                GL_Bundle_Draw_Indexed_Op {
                    index_count = cmd.index_count,
                    instance_count = cmd.instance_count,
                    first_index = cmd.first_index,
                    base_vertex = cmd.base_vertex,
                    first_instance = cmd.first_instance,
                },
            )
        case Draw_Indirect_Cmd:
            if cmd.buffer != {} {
                impl := gl_buffer_get_impl(cmd.buffer, loc)
                append(
                    &ops,
                    GL_Bundle_Draw_Indirect_Op {
                        buffer_impl = impl,
                        gl_buffer = impl.gl_buffer,
                        offset = cmd.offset,
                        family = cmd.family,
                    },
                )
            }
        }
    }
    return ops
}

/*
Finishes recording and creates a render bundle.

Inputs:

- `encoder`: Encoder to finish.
- `descriptor`: Bundle descriptor providing the label.

Returns:

- A new `Render_Bundle` handle, or `{}` when the encoder already finished,
  failed, or still has unclosed debug groups.

Note:

- Moves the recorded commands and the usage scope into the bundle and
  marks the encoder finished; the label falls back to the encoder's own
  label when the descriptor does not provide one.
*/
gl_render_bundle_encoder_finish :: proc(
    encoder: Render_Bundle_Encoder,
    descriptor: Render_Bundle_Descriptor = {},
    loc := #caller_location,
) -> Render_Bundle {
    impl := gl_render_bundle_encoder_get_impl(encoder, loc)
    // Reject encoders that are not open for recording.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return {}
    }
    // Failed encoders close without producing a bundle.
    if impl.failed {
        impl.is_encoding = false
        return {}
    }
    // Unclosed debug groups fail and finish the encoder.
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the bundle ended",
            loc,
        )
        impl.debug_group_depth = 0
        impl.failed = true
        impl.is_encoding = false
        return {}
    }
    device_impl := gl_device_get_impl(impl.device, loc)
    // Publish the bundle and move command/scope ownership into it.
    bundle_impl, bundle_handle := add_impl(&device_impl.render_bundles, GL_Render_Bundle_Impl {
            base = _Render_Bundle_Impl {
                device            = impl.device,
                color_formats     = impl.color_formats,
                color_count       = impl.color_count,
                depth_stencil     = impl.depth_stencil,
                has_depth_stencil = impl.has_depth_stencil,
                sample_count      = impl.sample_count,
                multiview_mask    = impl.multiview_mask,
            },
            handle = {},
        })
    // Allocation failure leaves the encoder closed with its resources.
    if bundle_impl == nil {
        impl.is_encoding = false
        return {}
    }
    bundle_impl.handle = bundle_handle
    // Prefer the descriptor label, falling back to the encoder's label.
    label := descriptor.label
    if label == "" {
        label = impl.label
    }
    if label != "" {
        bundle_impl.label = strings.clone(label, device_impl.allocator)
    }
    // Transfer the recorded commands and the usage scope.
    bundle_impl.commands = impl.commands
    impl.commands = {}
    bundle_impl.scope = impl.scope
    impl.scope = {}
    // Resolve handles once for the hot replay path.
    bundle_impl.ops = gl_render_bundle_build_ops(device_impl, &bundle_impl.commands, loc)
    // Mark scope ownership as transferred and close the encoder.
    impl.scope_moved = true
    impl.is_encoding = false
    return new_handle(Render_Bundle, impl.device, bundle_handle)
}

/*
Checks whether a bundle is compatible with a render pass's formats and
multiview state.

Inputs:

- `pass_impl`: Render-pass implementation to compare against.
- `bundle`: Render-bundle handle to validate.

Returns:

- `true` when the bundle is live, belongs to the pass's device and is
  compatible with the pass; `false` after reporting a validation error.
*/
@(require_results)
gl_render_bundle_compatible_with_pass :: proc(
    pass_impl: ^GL_Render_Pass_Impl,
    bundle: Render_Bundle,
    loc := #caller_location,
) -> bool {
    // Reject empty and foreign bundles before compatibility checks.
    if bundle == {} {
        gpu_report_validation_error(pass_impl.device, "render bundle is not live", loc)
        return false
    }
    // Bundles must belong to the same device as the pass.
    if bundle.device != pass_impl.device {
        gpu_report_validation_error(
            pass_impl.device,
            "render bundle belongs to another device",
            loc,
        )
        return false
    }
    // Resolve the live bundle, reporting stale handles.
    bundle_impl, ok := gl_render_bundle_lookup(pass_impl.device, bundle, loc)
    if !ok {
        return false
    }
    return _render_bundle_compatible_with_pass(
        pass_impl.device,
        &pass_impl.base,
        &bundle_impl.base,
        pass_impl.multiview_mask,
        bundle_impl.multiview_mask,
        loc,
    )
}

/*
Resolves a live render bundle, reporting validation errors for bad handles.

Inputs:

- `device`: Device used to report validation errors.
- `bundle`: Render-bundle handle to resolve.

Returns:

- The live implementation and `true`, or `nil` and `false` when the handle
  is empty, stale or owned by another device.
*/
@(require_results)
gl_render_bundle_lookup :: proc(
    device: Device,
    bundle: Render_Bundle,
    loc := #caller_location,
) -> (
    ^GL_Render_Bundle_Impl,
    bool,
) {
    // Empty handles cannot name a live bundle.
    if bundle == {} {
        gpu_report_validation_error(device, "render bundle is not live", loc)
        return nil, false
    }
    device_impl := gl_device_get_impl(device, loc)
    // Probe the table without panicking so stale handles fail cleanly.
    impl := dhm_get_if_valid(
        &device_impl.render_bundles,
        unpack_handle(GL_Render_Bundle_Handle, bundle.handle),
    )
    if impl == nil {
        gpu_report_validation_error(device, "render bundle is not live", loc)
        return nil, false
    }
    // A bundle from another device is never usable here.
    if impl.device != device {
        gpu_report_validation_error(device, "render bundle belongs to another device", loc)
        return nil, false
    }
    return impl, true
}

/*
Returns the render bundle's debug label.

Inputs:

- `render_bundle`: Bundle whose label is queried.

Returns:

- The stored label string.
*/
gl_render_bundle_get_label :: proc(
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the bundle implementation.
    return gl_render_bundle_get_impl(render_bundle, loc).label
}

/*
Replaces the render bundle's debug label.

Inputs:

- `render_bundle`: Bundle whose label is replaced.
- `label`: New label text.

Note:

- The previous label is freed before the new one is cloned, so `label`
  must not alias the bundle's current label.
*/
gl_render_bundle_set_label :: proc(
    render_bundle: Render_Bundle,
    label: string,
    loc := #caller_location,
) {
    impl := gl_render_bundle_get_impl(render_bundle, loc)
    // Resolve the allocator that owns the label text.
    device_impl := gl_device_get_impl(impl.device, loc)
    // Free the old label and clone the replacement.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the render bundle's reference count.

Inputs:

- `render_bundle`: Bundle to retain.
*/
gl_render_bundle_add_ref :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    impl := gl_render_bundle_get_impl(render_bundle, loc)
    // Retain the render-bundle implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 render bundle.

Inputs:

- `render_bundle`: Bundle handle whose reference is dropped.

Note:

- Empty and stale handles are ignored; the last reference releases
  retained command resources, destroys the command allocator and usage
  scope, frees the label and retires the device table entry.
*/
gl_render_bundle_release :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    // Empty handles name no live bundle.
    if render_bundle == {} {
        return
    }
    device_impl := gl_device_get_impl(render_bundle.device, loc)
    // Probe without panicking so stale handles are ignored.
    impl := dhm_get_if_valid(
        &device_impl.render_bundles,
        unpack_handle(GL_Render_Bundle_Handle, render_bundle.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Last reference: release commands, scope, label and table entry.
        context.allocator = device_impl.allocator
        render_bundle_scope_free(&impl.scope)
        delete(impl.ops)
        gl_command_allocator_release_retained(device_impl, &impl.commands, true, loc)
        command_allocator_destroy(&impl.commands, loc)
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.render_bundles, impl.handle)
    }
}
