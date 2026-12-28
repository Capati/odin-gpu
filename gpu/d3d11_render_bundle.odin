#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

/*
D3D11 render-bundle recording, replay storage and lifetime management.

Render-bundle encoders validate pipeline/bind-group/vertex/index/immediate state
and record draw commands into a command allocator with a render-bundle usage
scope. Finishing moves commands and scope into a Render_Bundle; release drains
retained resource references and frees command/scope storage.
*/

/*
Handle identifying a render bundle in the D3D11 device table.
*/
D3D11_Render_Bundle_Handle :: distinct hm.Handle64
/*
Handle-to-implementation table for D3D11 render bundles.
*/
D3D11_DHM_Render_Bundles   :: DHM_Resource(D3D11_Render_Bundle_Impl, D3D11_Render_Bundle_Handle)

/*
State for one finished D3D11 render bundle.

Stores shared bundle metadata, the owned label, recorded commands and merged
bundle usage scope.
*/
D3D11_Render_Bundle_Impl :: struct {
    // Shared render-bundle metadata: device, formats, depth/stencil, samples,
    // multiview and validity.
    using base: _Render_Bundle_Impl,
    // Key of this bundle in the device render-bundle table.
    handle:     D3D11_Render_Bundle_Handle,
    // Owned debug label text.
    label:      string,
    // Allocator holding recorded bundle commands and retained resources.
    commands:   Command_Allocator,
    // Merged buffer/texture/bind-group/pipeline usage for the bundle.
    scope:      Render_Bundle_Scope,
}

/*
Handle identifying a render-bundle encoder in the D3D11 device table.
*/
D3D11_Render_Bundle_Encoder_Handle :: distinct hm.Handle64
/*
Handle-to-implementation table for D3D11 render-bundle encoders.
*/
D3D11_DHM_Render_Bundle_Encoders   :: DHM_Resource(
    D3D11_Render_Bundle_Encoder_Impl,
    D3D11_Render_Bundle_Encoder_Handle,
)

/*
Recording state for one D3D11 render-bundle encoder.

Tracks the shared encoder header, owned label, command allocator, active layout,
vertex-buffer slots/sizes, bound groups, usage scope and scope-moved state.
*/
D3D11_Render_Bundle_Encoder_Impl :: struct {
    // Shared encoder fields: device, encoding/failed flags, color/depth state,
    // sample count and multiview mask.
    using base:     _Render_Bundle_Encoder_Impl,
    // Key of this encoder in the device render-bundle-encoder table.
    handle:         D3D11_Render_Bundle_Encoder_Handle,
    // Owned debug label text.
    label:          string,
    // Allocator holding recorded commands and retained resources.
    commands:       Command_Allocator,
    // Layout of the active render pipeline, or nil for the empty layout.
    active_layout:  ^D3D11_Pipeline_Layout_Impl,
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
Resolves a render-bundle handle to its D3D11 implementation.

Inputs:

- `render_bundle`: Render-bundle handle to look up.

Returns:

- Pointer to the live `D3D11_Render_Bundle_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
d3d11_render_bundle_get_impl :: #force_inline proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^D3D11_Render_Bundle_Impl {
    // Resolve through the owning device's render-bundle table.
    device_impl := d3d11_device_get_impl(render_bundle.device, loc)
    return get_handle_impl(&device_impl.render_bundles, render_bundle.handle, loc)
}

/*
Returns the shared `_Render_Bundle_Impl` portion of a bundle.

Inputs:

- `render_bundle`: Render-bundle handle to resolve.

Returns:

- Pointer to the shared render-bundle header.

Note:

- Panics through `d3d11_render_bundle_get_impl` when invalid.
*/
d3d11_render_bundle_get_internal_impl :: proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // The shared bundle header is embedded in the D3D11 implementation.
    return &d3d11_render_bundle_get_impl(render_bundle, loc).base
}

/*
Returns D3D11 render-bundle metadata when the handle is still live.

Inputs:

- `render_bundle`: Public render-bundle handle.

Returns:

- Shared metadata header, or `nil` for a stale handle.
*/
@(require_results)
d3d11_render_bundle_get_internal_impl_if_valid :: proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // Empty or device-less handles cannot name a live bundle.
    if render_bundle == {} || render_bundle.device == nil {
        return nil
    }
    device_impl := d3d11_device_get_impl(render_bundle.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.render_bundles,
        unpack_handle(D3D11_Render_Bundle_Handle, render_bundle.handle),
    )
    // Stale handles resolve to nil.
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Resolves a render-bundle encoder handle to its D3D11 implementation.

Inputs:

- `encoder`: Encoder handle to look up.

Returns:

- Pointer to the live `D3D11_Render_Bundle_Encoder_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
d3d11_render_bundle_encoder_get_impl :: #force_inline proc "contextless" (
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> ^D3D11_Render_Bundle_Encoder_Impl {
    // Resolve through the owning device's render-bundle-encoder table.
    device_impl := d3d11_device_get_impl(encoder.device, loc)
    return get_handle_impl(&device_impl.render_bundle_encoders, encoder.handle, loc)
}

/*
Returns the shared `_Render_Bundle_Encoder_Impl` portion of an encoder.

Inputs:

- `encoder`: Encoder handle to resolve.

Returns:

- Pointer to the shared render-bundle-encoder header.

Note:

- Panics through `d3d11_render_bundle_encoder_get_impl` when invalid.
*/
d3d11_render_bundle_encoder_get_internal_impl :: proc "contextless" (
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> ^_Render_Bundle_Encoder_Impl {
    // The shared encoder header is embedded in the D3D11 implementation.
    return &d3d11_render_bundle_encoder_get_impl(encoder, loc).base
}

/*
Creates a D3D11 render-bundle encoder from a resolved descriptor.

Inputs:

- `device`: Device that will own the encoder.
- `descriptor`: Encoder descriptor with color formats, depth/stencil and label.
- `resolved`: Resolved sample count and descriptor-validation state.

Returns:

- A new `Render_Bundle_Encoder` handle.

Note:

- Invalid descriptors create a failed encoder tombstone; valid encoders copy
  color formats/depth-stencil state, clone the label and initialize commands
  and the bundle usage scope.
*/
d3d11_create_render_bundle_encoder :: proc(
    device: Device,
    descriptor: Render_Bundle_Encoder_Descriptor,
    resolved: _Render_Bundle_Encoder_Descriptor_Impl,
    loc := #caller_location,
) -> Render_Bundle_Encoder {
    device_impl := d3d11_device_get_impl(device, loc)

    // Publish the encoder with resolved validation/sample metadata.
    impl_ptr, encoder_handle := add_impl(
        &device_impl.render_bundle_encoders,
        D3D11_Render_Bundle_Encoder_Impl {
            base = _Render_Bundle_Encoder_Impl {
                device         = device,
                is_encoding    = true,
                failed         = !resolved.valid,
                sample_count   = resolved.sample_count,
                multiview_mask = descriptor.multiview,
            },
        },
    )
    // Clone the label and copy color/depth metadata only for valid descriptors.
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    impl_ptr.base.color_count = min(
        u32(len(descriptor.color_formats)),
        u32(MAX_COLOR_ATTACHMENTS),
    )
    if resolved.valid {
        for format, i in descriptor.color_formats[:impl_ptr.base.color_count] {
            impl_ptr.base.color_formats[i] = format
        }
        if descriptor.depth_stencil != nil {
            impl_ptr.base.has_depth_stencil = true
            impl_ptr.base.depth_stencil = descriptor.depth_stencil^
        }
    }
    // Initialize command storage and the bundle usage scope.
    command_allocator_init(&impl_ptr.commands, device_impl.allocator, loc)
    render_bundle_scope_init(&impl_ptr.scope, device_impl.allocator)
    return new_handle(Render_Bundle_Encoder, device, encoder_handle)
}

/*
Reports whether a render-bundle encoder can record another command.

Inputs:

- `impl`: Render-bundle encoder implementation.

Returns:

- `true` when the encoder is encoding and not failed; `false` otherwise.

Note:

- Reports a validation error when recording after finish; failed encoders stay
  silent.
*/
@(require_results)
d3d11_rel_bundle_check_open :: proc(
    impl: ^D3D11_Render_Bundle_Encoder_Impl,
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

- Validates pipeline liveness/device and compatibility with the bundle's sample
  count, color formats and depth/stencil state; retains the pipeline and records
  a `Set_Render_Pipeline_Cmd`.
*/
d3d11_render_bundle_encoder_set_pipeline :: proc(
    encoder: Render_Bundle_Encoder,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    // Resolve and validate the pipeline handle and device ownership.
    if pipeline == {} {
        gpu_report_validation_error(impl.device, "render pipeline is not live", loc)
        impl.failed = true
        return
    }
    if pipeline.device != impl.device {
        gpu_report_validation_error(impl.device, "render pipeline belongs to another device", loc)
        impl.failed = true
        return
    }
    pipeline_impl := dhm_get_if_valid(
        &d3d11_device_get_impl(pipeline.device, loc).render_pipelines,
        unpack_handle(D3D11_Render_Pipeline_Handle, pipeline.handle),
    )
    if pipeline_impl == nil {
        gpu_report_validation_error(impl.device, "render pipeline is not live", loc)
        impl.failed = true
        return
    }
    if pipeline_impl.device != impl.device {
        gpu_report_validation_error(impl.device, "render pipeline belongs to another device", loc)
        impl.failed = true
        return
    }
    // Validate sample count, color formats, depth/stencil and read-only rules.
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
        if impl.depth_stencil.depth_read_only && pipeline_impl.depth_write_enabled {
            gpu_report_validation_error(
                impl.device,
                "pipeline writes depth while the bundle is read-only",
                loc,
            )
            compat_ok = false
        }
        if impl.depth_stencil.stencil_read_only && pipeline_impl.stencil_write_enabled {
            gpu_report_validation_error(
                impl.device,
                "pipeline writes stencil while the bundle is read-only",
                loc,
            )
            compat_ok = false
        }
    }
    if !compat_ok {
        impl.failed = true
        return
    }
    // Retain the pipeline, cache its layout and record the bind command.
    d3d11_render_pipeline_add_ref(pipeline, loc)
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

- Validates group/resources/dynamic offsets and merges the group's usage into
  the bundle scope; retains the group, copies dynamic offsets and records a
  `Set_Bind_Group_Cmd`.
*/
d3d11_render_bundle_encoder_set_bind_group :: proc(
    encoder: Render_Bundle_Encoder,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    // Validate the bind-group slot, liveness and dynamic offsets.
    device_impl := d3d11_device_get_impl(impl.device, loc)
    group_impl, ok := d3d11_validate_bind_group_set(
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
    // Merge bound-group usage into the bundle scope and reject conflicts.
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
    // Retain the group for the command and copy dynamic offsets.
    if group != {} {
        d3d11_bind_group_add_ref(group, loc)
    }
    if group_index < MAX_BIND_GROUPS {
        impl.bound_groups[group_index] = group
    }
    cmd := command_allocator_allocate(&impl.commands, Set_Bind_Group_Cmd, loc)
    cmd.index = group_index
    cmd.bind_group = group
    cmd.dynamic_offsets = d3d11_cmdbuf_dup_u32(cast(^D3D11_Command_Buffer_Impl)nil, nil)
    if len(dynamic_offsets) > 0 {
        dst := make([]u32, len(dynamic_offsets), device_impl.allocator)
        copy(dst, dynamic_offsets)
        cmd.dynamic_offsets = dst
    }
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

- Validates slot limits, buffer liveness/usage, alignment and range, records
  `Vertex` usage, retains the buffer and records a `Set_Vertex_Buffer_Cmd`.
*/
d3d11_render_bundle_encoder_set_vertex_buffer :: proc(
    encoder: Render_Bundle_Encoder,
    slot: u32,
    buffer: Buffer,
    offset: u64 = 0,
    size: u64 = WHOLE_SIZE,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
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
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, buffer, loc)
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
    // Record vertex usage, retain the buffer and record the binding command.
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
    d3d11_buffer_add_ref(buffer, loc)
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

- Validates format, liveness/usage, index alignment and range, records `Index`
  usage, retains the buffer and records a `Set_Index_Buffer_Cmd`.
*/
d3d11_render_bundle_encoder_set_index_buffer :: proc(
    encoder: Render_Bundle_Encoder,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    // Validate the index format before resolving the buffer.
    if format != .Uint16 && format != .Uint32 {
        gpu_report_validation_error(impl.device, "index format must be Uint16 or Uint32", loc)
        impl.failed = true
        return
    }
    // Resolve the buffer and validate usage, alignment and range.
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, buffer, loc)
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
    // Record index usage, retain the buffer and record the binding command.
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
    d3d11_buffer_add_ref(buffer, loc)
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
Validates and records immediate data for the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `offset`: Destination offset in the immediate data.
- `data`: Source immediate bytes.
- `size`: Byte size of the immediate data.

Note:

- Requires an active pipeline/layout, 4-byte alignment and a range within the
  layout's immediate size; copies bytes into encoder-owned storage.
*/
d3d11_render_bundle_encoder_set_immediates :: proc(
    encoder: Render_Bundle_Encoder,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    // Immediates require an active layout and aligned in-range data.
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
    // Record the offset and copy provided bytes into encoder-owned storage.
    cmd := command_allocator_allocate(&impl.commands, Set_Immediate_Cmd, loc)
    cmd.offset = offset
    if size > 0 && data != nil {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        src := cast([^]u8)data
        dst := make([]u8, int(size), device_impl.allocator)
        copy(dst, src[:size])
        cmd.data = dst
    }
}

/*
Records a debug marker in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `marker_label`: Marker label to copy.

Note:

- Reports a validation error when the encoder is finished.
*/
d3d11_render_bundle_encoder_insert_debug_marker :: proc(
    encoder: Render_Bundle_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    // Clone the marker label and record the marker command.
    device_impl := d3d11_device_get_impl(impl.device, loc)
    cmd := command_allocator_allocate(&impl.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = strings.clone(marker_label, device_impl.allocator)
}

/*
Records a debug-group push in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `group_label`: Group label to copy.

Note:

- Increments the bundle debug-group depth for finish-time validation.
*/
d3d11_render_bundle_encoder_push_debug_group :: proc(
    encoder: Render_Bundle_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    // Track nesting, clone the group label and record the push.
    impl.debug_group_depth += 1
    device_impl := d3d11_device_get_impl(impl.device, loc)
    cmd := command_allocator_allocate(&impl.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = strings.clone(group_label, device_impl.allocator)
}

/*
Records a debug-group pop in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.

Note:

- Underflow reports a validation error and marks the encoder failed.
*/
d3d11_render_bundle_encoder_pop_debug_group :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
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

Returns:

- `true` when a pipeline is bound and draw slots/bind groups validate; `false`
  after marking the encoder failed.

Note:

- Validates required vertex/index slots and pipeline bind groups before draws.
*/
@(require_results)
d3d11_rel_bundle_validate_draw :: proc(
    impl: ^D3D11_Render_Bundle_Encoder_Impl,
    indexed: bool,
    loc := #caller_location,
) -> bool {
    // Require a pipeline, then validate draw slots and bind groups.
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        impl.failed = true
        return false
    }
    pipeline_impl := d3d11_render_pipeline_get_impl(impl.active_pipeline, loc)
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
        indexed,
        loc,
    ) {
        impl.failed = true
        return false
    }
    if pipeline_impl.layout_impl != nil {
        if !d3d11_pipeline_bind_groups_validate(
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

- `true` when ranges are valid; `false` after marking the encoder failed.
*/
d3d11_render_bundle_vertex_ranges_ok :: proc(
    impl: ^D3D11_Render_Bundle_Encoder_Impl,
    pipeline_impl: ^D3D11_Render_Pipeline_Impl,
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

- Validates draw state and vertex/instance ranges before recording `Draw_Cmd`.
*/
d3d11_render_bundle_encoder_draw :: proc(
    encoder: Render_Bundle_Encoder,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) ||
       !d3d11_rel_bundle_validate_draw(impl, false, loc) {
        return
    }
    // Validate vertex and instance ranges before recording the draw.
    pipeline_impl := d3d11_render_pipeline_get_impl(impl.active_pipeline, loc)
    if !d3d11_render_bundle_vertex_ranges_ok(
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

- Validates draw state, instance ranges and the index range before recording
  `Draw_Indexed_Cmd`.
*/
d3d11_render_bundle_encoder_draw_indexed :: proc(
    encoder: Render_Bundle_Encoder,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) ||
       !d3d11_rel_bundle_validate_draw(impl, true, loc) {
        return
    }
    // Validate instance ranges and the bound index range before drawing.
    pipeline_impl := d3d11_render_pipeline_get_impl(impl.active_pipeline, loc)
    if !d3d11_render_bundle_vertex_ranges_ok(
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
- `indirect_buffer`: Buffer with `Indirect` usage.
- `indirect_offset`: Byte offset of the indirect arguments.
- `indexed`: Whether the draw is indexed (20-byte vs 16-byte arguments).

Note:

- Validates draw state, buffer liveness/usage and argument range, records
  `Indirect` usage and allocates a `Draw_Indirect_Cmd`.
*/
d3d11_render_bundle_encoder_draw_indirect :: proc(
    encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    indexed: bool,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) ||
       !d3d11_rel_bundle_validate_draw(impl, indexed, loc) {
        return
    }
    // Resolve the indirect buffer and validate its usage and argument range.
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, indirect_buffer, loc)
    if !ok {
        impl.failed = true
        return
    }
    arg_size := u64(indexed ? 20 : 16)
    if !_render_pass_indirect_binding_validate(
        impl.device,
        buffer_impl.visible_size,
        buffer_impl.public_usage,
        indirect_offset,
        arg_size,
        loc,
    ) {
        impl.failed = true
        return
    }
    // Record indirect usage and allocate the indirect draw command.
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
    cmd := command_allocator_allocate(&impl.commands, Draw_Indirect_Cmd, loc)
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.count = 1
    cmd.family = indexed ? .Draw_Indexed : .Draw
}

/*
Returns the encoder's debug label.

Inputs:

- `encoder`: Encoder whose label is queried.

Returns:

- The stored label string.
*/
d3d11_render_bundle_encoder_get_label :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the encoder implementation.
    return d3d11_render_bundle_encoder_get_impl(encoder, loc).label
}

/*
Replaces the encoder's debug label.

Inputs:

- `encoder`: Encoder whose label is replaced.
- `label`: New label text.

Note:

- Clones the replacement before freeing the old label.
*/
d3d11_render_bundle_encoder_set_label :: proc(
    encoder: Render_Bundle_Encoder,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the render-bundle encoder's reference count.

Inputs:

- `encoder`: Encoder to retain.
*/
d3d11_render_bundle_encoder_add_ref :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    // Retain the render-bundle encoder implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 render-bundle encoder.

Inputs:

- `encoder`: Encoder handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference frees unmoved scope state, releases retained command
  resources, destroys the command allocator, frees the label and retires the
  table entry.
*/
d3d11_render_bundle_encoder_release :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    // Empty handles name no live encoder.
    if encoder == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(encoder.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.render_bundle_encoders,
        unpack_handle(D3D11_Render_Bundle_Encoder_Handle, encoder.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Close encoding, release scope/commands, label and table entry.
        impl.is_encoding = false
        if !impl.scope_moved {
            render_bundle_scope_free(&impl.scope)
        }
        d3d11_command_allocator_release_retained(impl.device, &impl.commands, true, loc)
        command_allocator_destroy(&impl.commands, loc)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.render_bundle_encoders, impl.handle)
    }
}

/*
Finishes recording and creates a render bundle.

Inputs:

- `encoder`: Encoder to finish.
- `descriptor`: Bundle descriptor providing the label.

Returns:

- A new `Render_Bundle` handle, or `{}` when the encoder is finished, failed or
  has unclosed debug groups.

Note:

- Moves the command allocator and usage scope into the new bundle and marks the
  encoder finished.
*/
d3d11_render_bundle_encoder_finish :: proc(
    encoder: Render_Bundle_Encoder,
    descriptor: Render_Bundle_Descriptor = {},
    loc := #caller_location,
) -> Render_Bundle {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    // Reject finished or failed encoders.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return {}
    }
    if impl.failed {
        impl.is_encoding = false
        return {}
    }
    // Unclosed debug groups fail and finish the encoder without a bundle.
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
    // Publish the bundle and move command/scope ownership into it.
    device_impl := d3d11_device_get_impl(impl.device, loc)
    bundle_impl, bundle_handle := add_impl(&device_impl.render_bundles, D3D11_Render_Bundle_Impl {
            base = _Render_Bundle_Impl {
                device            = impl.device,
                color_formats     = impl.color_formats,
                color_count       = impl.color_count,
                depth_stencil     = impl.depth_stencil,
                has_depth_stencil = impl.has_depth_stencil,
                sample_count      = impl.sample_count,
                multiview_mask    = impl.multiview_mask,
            },
        })
    bundle_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    bundle_impl.commands = impl.commands
    impl.commands = {}
    bundle_impl.scope = impl.scope
    impl.scope = {}
    // Mark scope ownership transferred and close the encoder.
    impl.scope_moved = true
    impl.is_encoding = false
    return new_handle(Render_Bundle, impl.device, bundle_handle)
}

/*
Checks whether a bundle is compatible with a render pass's formats/multiview.

Inputs:

- `pass_impl`: Render-pass implementation to compare against.
- `bundle`: Render-bundle handle to validate.

Returns:

- `true` when the bundle is live and compatible with the pass; `false` after
  reporting a validation error.
*/
@(require_results)
d3d11_render_bundle_compatible_with_pass :: proc(
    pass_impl: ^D3D11_Render_Pass_Impl,
    bundle: Render_Bundle,
    loc := #caller_location,
) -> bool {
    // Reject empty or stale bundles before compatibility checks.
    if bundle == {} {
        gpu_report_validation_error(pass_impl.device, "render bundle is not live", loc)
        return false
    }
    bundle_impl := dhm_get_if_valid(
        &d3d11_device_get_impl(bundle.device, loc).render_bundles,
        unpack_handle(D3D11_Render_Bundle_Handle, bundle.handle),
    )
    if bundle_impl == nil {
        gpu_report_validation_error(pass_impl.device, "render bundle is not live", loc)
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
Returns the render bundle's debug label.

Inputs:

- `render_bundle`: Bundle whose label is queried.

Returns:

- The stored label string.
*/
d3d11_render_bundle_get_label :: proc(
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the bundle implementation.
    return d3d11_render_bundle_get_impl(render_bundle, loc).label
}

/*
Replaces the render bundle's debug label.

Inputs:

- `render_bundle`: Bundle whose label is replaced.
- `label`: New label text.

Note:

- Clones the replacement before freeing the old label.
*/
d3d11_render_bundle_set_label :: proc(
    render_bundle: Render_Bundle,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_get_impl(render_bundle, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the render bundle's reference count.

Inputs:

- `render_bundle`: Bundle to retain.
*/
d3d11_render_bundle_add_ref :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    impl := d3d11_render_bundle_get_impl(render_bundle, loc)
    // Retain the render-bundle implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 render bundle.

Inputs:

- `render_bundle`: Bundle handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference releases retained command resources, destroys the command
  allocator and scope, frees the label and retires the device table entry.
*/
d3d11_render_bundle_release :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    // Empty handles name no live bundle.
    if render_bundle == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(render_bundle.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.render_bundles,
        unpack_handle(D3D11_Render_Bundle_Handle, render_bundle.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Release retained commands, allocator, scope, label and table entry.
        d3d11_command_allocator_release_retained(impl.device, &impl.commands, true, loc)
        command_allocator_destroy(&impl.commands, loc)
        render_bundle_scope_free(&impl.scope)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.render_bundles, impl.handle)
    }
}

/*
Records a non-indexed indirect draw in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `indirect_buffer`: Indirect-argument buffer.
- `indirect_offset`: Byte offset of the arguments.

Note:

- Wrapper delegating to `d3d11_render_bundle_encoder_draw_indirect`.
*/
d3d11_render_bundle_encoder_draw_indirect_wrapper         :: proc(
    encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Delegate as a non-indexed indirect draw.
    d3d11_render_bundle_encoder_draw_indirect(
        encoder,
        indirect_buffer,
        indirect_offset,
        false,
        loc,
    )
}
/*
Records an indexed indirect draw in the bundle.

Inputs:

- `encoder`: Open render-bundle encoder.
- `indirect_buffer`: Indirect-argument buffer.
- `indirect_offset`: Byte offset of the arguments.

Note:

- Wrapper delegating to `d3d11_render_bundle_encoder_draw_indirect`.
*/
d3d11_render_bundle_encoder_draw_indirect_indexed_wrapper :: proc(
    encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Delegate as an indexed indirect draw.
    d3d11_render_bundle_encoder_draw_indirect(encoder, indirect_buffer, indirect_offset, true, loc)
}
