#+vet explicit-allocators
package gpu

/*
Render bundle encoder command recording and lifetime.

The encoder records a subset of render commands and produces a reusable
`Render_Bundle`. Core validates the descriptor's attachment state, sample count
and multiview mask before the backend allocates native encoder state.
*/

/*
Encodes a series of GPU operations into a reusable render bundle.

It only supports a handful of render commands, but it makes them reusable. It
can be created with `device_create_render_bundle_encoder` and executed onto a
`Command_Encoder` using `render_pass_execute_bundles`.

Executing a `Render_Bundle` is often more efficient than issuing the underlying
commands manually.

Corresponds to [WebGPU `GPURenderBundleEncoder`](
https://gpuweb.github.io/gpuweb/#gpurenderbundleencoder).
*/
Render_Bundle_Encoder :: distinct Handle

/*
Describes the depth/stencil attachment for render bundles.

Corresponds to a portion of [WebGPU `GPURenderBundleEncoderDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpurenderbundleencoderdescriptor).
*/
Render_Bundle_Depth_Stencil :: struct {
    // Format of the attachment.
    depth_stencil_format: Texture_Format,
    // Whether the depth aspect will be written to.
    //
    // This must match the `Render_Pass_Depth_Stencil_Attachment.depth_ops` of the
    // render pass this bundle executes in. When depth ops are present this must
    // be false; when they are absent this must be true.
    depth_read_only:      bool,
    // Whether the stencil aspect will be written to.
    //
    // This must match the `Render_Pass_Depth_Stencil_Attachment.stencil_ops` of
    // the render pass this bundle executes in. When stencil ops are present this
    // must be false; when they are absent this must be true.
    stencil_read_only:    bool,
}

/*
Describes a `Render_Bundle_Encoder`.

For use with `device_create_render_bundle_encoder`.

Corresponds to [WebGPU `GPURenderBundleEncoderDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpurenderbundleencoderdescriptor).
*/
Render_Bundle_Encoder_Descriptor :: struct {
    // Debug label of the render bundle encoder.
    label:         string,
    // Color attachment formats the bundle is capable of rendering to. These must
    // match the color attachments of the render pass it executes in.
    color_formats: []Texture_Format,
    // Optional depth/stencil attachment state the bundle is recorded against.
    depth_stencil: ^Render_Bundle_Depth_Stencil,
    // Sample count the bundle renders at. This must match the pipelines and
    // render passes it is used with.
    sample_count:  u32,
    // Multiview mask describing the array layers rendered to at once.
    multiview:     u32,
}

/*
Draws vertices into the bundle.

Inputs:

- `render_bundle_encoder`: Encoder receiving the draw command.
- `vertex_count`: Number of vertices to draw.
- `instance_count`: Number of instances to draw.
- `first_vertex`: First vertex index in the bound vertex buffers.
- `first_instance`: First instance index.

Note:

- A render pipeline and any required vertex buffers must be bound first.
*/
render_bundle_encoder_draw :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the draw command to the owning backend.
    api.render_bundle_encoder_draw(
        render_bundle_encoder,
        vertex_count,
        instance_count,
        first_vertex,
        first_instance,
        loc,
    )
}

/*
Draws indexed geometry into the bundle.

Inputs:

- `render_bundle_encoder`: Encoder receiving the draw command.
- `index_count`: Number of indices to draw.
- `instance_count`: Number of instances to draw.
- `first_index`: First index in the bound index buffer.
- `base_vertex`: Value added to every fetched vertex index.
- `first_instance`: First instance index.

Note:

- A pipeline and an index buffer must be bound first.
*/
render_bundle_encoder_draw_indexed :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the indexed draw command to the owning backend.
    api.render_bundle_encoder_draw_indexed(
        render_bundle_encoder,
        index_count,
        instance_count,
        first_index,
        base_vertex,
        first_instance,
        loc,
    )
}

/*
Draws indexed geometry using arguments read from `indirect_buffer`.

Inputs:

- `render_bundle_encoder`: Encoder receiving the draw command.
- `indirect_buffer`: Buffer holding the indirect draw arguments.
- `indirect_offset`: Byte offset of the argument struct in the buffer.

Note:

- A pipeline and an index buffer must be bound first.
*/
render_bundle_encoder_draw_indexed_indirect :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the indexed indirect draw command to the owning backend.
    api.render_bundle_encoder_draw_indexed_indirect(
        render_bundle_encoder,
        indirect_buffer,
        indirect_offset,
        loc,
    )
}

/*
Draws geometry using arguments read from `indirect_buffer`.

Inputs:

- `render_bundle_encoder`: Encoder receiving the draw command.
- `indirect_buffer`: Buffer holding the indirect draw arguments.
- `indirect_offset`: Byte offset of the argument struct in the buffer.

Note:

- A pipeline and any required vertex buffers must be bound first.
*/
render_bundle_encoder_draw_indirect :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the indirect draw command to the owning backend.
    api.render_bundle_encoder_draw_indirect(
        render_bundle_encoder,
        indirect_buffer,
        indirect_offset,
        loc,
    )
}

/*
Finishes recording and returns the reusable render bundle.

Inputs:

- `render_bundle_encoder`: Encoder to finish.
- `descriptor`: Optional descriptor supplying the bundle label.

Returns:

- The finished `Render_Bundle`, or `{}` when the encoder failed validation.

Note:

- Finishing consumes the encoder's recording state; it cannot record more
  commands and should be released when no longer needed.
*/
render_bundle_encoder_finish :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    descriptor: Render_Bundle_Descriptor = {},
    loc := #caller_location,
) -> Render_Bundle {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Let the backend seal the command stream and create the bundle handle.
    return api.render_bundle_encoder_finish(render_bundle_encoder, descriptor, loc)
}

/*
Inserts a debug marker at this point in the bundle.

Inputs:

- `render_bundle_encoder`: Encoder receiving the marker.
- `marker_label`: Label attached to the marker.
*/
render_bundle_encoder_insert_debug_marker :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the debug marker to the owning backend.
    api.render_bundle_encoder_insert_debug_marker(render_bundle_encoder, marker_label, loc)
}

/*
Ends the most recent debug group.

Inputs:

- `render_bundle_encoder`: Encoder whose debug group is closed.

Note:

- The debug group stack must have a matching push.
*/
render_bundle_encoder_pop_debug_group :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the debug-group pop to the owning backend.
    api.render_bundle_encoder_pop_debug_group(render_bundle_encoder, loc)
}

/*
Starts a debug group.

Inputs:

- `render_bundle_encoder`: Encoder receiving the debug group.
- `group_label`: Label attached to the group.
*/
render_bundle_encoder_push_debug_group :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the debug-group push to the owning backend.
    api.render_bundle_encoder_push_debug_group(render_bundle_encoder, group_label, loc)
}

/*
Binds `group` at `group_index`.

Inputs:

- `render_bundle_encoder`: Encoder receiving the binding.
- `group_index`: Bind group slot to update.
- `group`: Bind group to bind.
- `dynamic_offsets`: One offset per dynamic binding in `group`.

Note:

- `dynamic_offsets` may be empty when the group has no dynamic bindings.
*/
render_bundle_encoder_set_bind_group :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the bind-group update to the owning backend.
    api.render_bundle_encoder_set_bind_group(
        render_bundle_encoder,
        group_index,
        group,
        dynamic_offsets,
        loc,
    )
}

/*
Sets push-constant data at `offset`.

Inputs:

- `render_bundle_encoder`: Encoder receiving the immediate data.
- `offset`: Byte offset within the immediate-data range.
- `data`: Pointer to the data bytes to write.
- `size`: Number of bytes to write.
*/
render_bundle_encoder_set_immediates :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the immediate-data write to the owning backend.
    api.render_bundle_encoder_set_immediates(render_bundle_encoder, offset, data, size, loc)
}

/*
Binds an index buffer range.

Inputs:

- `render_bundle_encoder`: Encoder receiving the index-buffer binding.
- `buffer`: Buffer containing index data.
- `format`: Width and signedness of each index.
- `offset`: Byte offset of the first index in `buffer`.
- `size`: Byte length of the bound range.
*/
render_bundle_encoder_set_index_buffer :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the index-buffer binding to the owning backend.
    api.render_bundle_encoder_set_index_buffer(
        render_bundle_encoder,
        buffer,
        format,
        offset,
        size,
        loc,
    )
}

/*
Sets the active render pipeline.

Inputs:

- `render_bundle_encoder`: Encoder receiving the pipeline.
- `pipeline`: Pipeline to use for later draws.
*/
render_bundle_encoder_set_pipeline :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the pipeline change to the owning backend.
    api.render_bundle_encoder_set_pipeline(render_bundle_encoder, pipeline, loc)
}

/*
Binds a vertex buffer range to `slot`.

Inputs:

- `render_bundle_encoder`: Encoder receiving the vertex-buffer binding.
- `slot`: Vertex buffer slot to update.
- `buffer`: Buffer supplying vertex data.
- `offset`: Byte offset of the first vertex in `buffer`.
- `size`: Byte length of the bound range.
*/
render_bundle_encoder_set_vertex_buffer :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    slot: u32,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Forward the vertex-buffer binding to the owning backend.
    api.render_bundle_encoder_set_vertex_buffer(
        render_bundle_encoder,
        slot,
        buffer,
        offset,
        size,
        loc,
    )
}

/*
Returns the render bundle encoder's debug label.

The string is owned by the encoder and stays valid until the next
`render_bundle_encoder_set_label()` or until the encoder is released.

Inputs:

- `render_bundle_encoder`: Encoder whose label is queried.

Returns:

- The encoder's current debug label.
*/
render_bundle_encoder_get_label :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> string {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // The backend owns the label storage for the encoder.
    return api.render_bundle_encoder_get_label(render_bundle_encoder, loc)
}

/*
Sets the render bundle encoder's debug label.

The encoder keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `render_bundle_encoder`: Encoder whose label is updated.
- `label`: New debug label.
*/
render_bundle_encoder_set_label :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Let the backend copy the label into encoder-owned storage.
    api.render_bundle_encoder_set_label(render_bundle_encoder, label, loc)
}

/*
Increments the encoder's reference count.

Inputs:

- `render_bundle_encoder`: Encoder receiving another reference.

Note:

- Every `render_bundle_encoder_add_ref()` must be paired with a release.
*/
render_bundle_encoder_add_ref :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.render_bundle_encoder_add_ref(render_bundle_encoder, loc)
}

/*
Decrements the encoder's reference count, destroying it at zero.

Inputs:

- `render_bundle_encoder`: Encoder whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
render_bundle_encoder_release :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    // Empty handles carry no backend state to release.
    if render_bundle_encoder == {} {
        return
    }
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    // Let the backend drop its reference and free at zero.
    api.render_bundle_encoder_release(render_bundle_encoder, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Resolved render-bundle-encoder descriptor passed from core to backends.

`valid` carries the core validation result so native backends can create a
failed tombstone encoder without re-running descriptor checks.
*/
_Render_Bundle_Encoder_Descriptor_Impl :: struct {
    // Normalized sample count used by backend encoder creation.
    sample_count: u32,
    // Shared descriptor validation result.
    valid:        bool,
}

/*
Shared render-bundle-encoder state embedded at the start of every native implementation.
*/
_Render_Bundle_Encoder_Impl :: struct {
    // Backend device that owns the encoder.
    device:            Device,
    ref:               Ref_Count_Type,
    immediate_data:    [dynamic]u8,
    // Whether the encoder is still open for recording commands.
    is_encoding:       bool,
    // Set once validation or a recording error invalidates the encoder.
    failed:             bool,
    // Nesting depth of debug groups pushed but not yet popped.
    debug_group_depth: u32,
    // Attachment state mirrored from the encoder descriptor.
    color_formats:     [MAX_COLOR_ATTACHMENTS]Texture_Format,
    color_count:       u32,
    depth_stencil:     Render_Bundle_Depth_Stencil,
    has_depth_stencil: bool,
    sample_count:      u32,
    // Multiview mask declared by the encoder descriptor.
    multiview_mask:    u32,
    // Resources referenced while recording stay alive until the encoder ends.
    pipelines:         [dynamic]Render_Pipeline,
    bind_groups:       [dynamic]Bind_Group,
    buffers:           [dynamic]Buffer,
    // Current recording state validated at draw time.
    active_pipeline:   Render_Pipeline,
    index_format:      Index_Format,
    has_index_buffer:  bool,
    index_buffer_size: u64,
}

/*
Returns the concrete implementation behind a render bundle encoder handle.

Inputs:

- `render_bundle_encoder`: Non-empty render-bundle-encoder handle.

Returns:

- The backend-specific implementation header.
*/
_render_bundle_encoder_get_internal_impl :: proc "contextless" (
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> ^_Render_Bundle_Encoder_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(render_bundle_encoder != {}, "invalid render bundle encoder", loc)
    api := _device_get_device_api_impl(render_bundle_encoder.device, loc)
    return api.render_bundle_encoder_get_internal_impl(render_bundle_encoder, loc)
}
