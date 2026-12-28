#+vet explicit-allocators
package gpu

/*
Render pass recording and render-pass descriptor validation.

A `Render_Pass` records draw and state commands between begin and end. Core
validates descriptor queries and executes render bundles, while backends resolve
attachments and record native commands.
*/

/*
In-progress recording of a render pass: a list of render commands in a
`Command_Encoder`.

It can be created with `command_encoder_begin_render_pass()`, whose
`Render_Pass_Descriptor` specifies the attachments (textures) that will be
rendered to.

Most of the methods on `Render_Pass` serve one of two purposes, identifiable by
their names:

- `draw_*()`: Drawing (that is, encoding a render command, which, when executed
  by the GPU, will rasterize something and execute shaders).
- `set_*()`: Setting part of the render state for future drawing commands.

A render pass may contain any number of drawing commands, and before/between
each command the render state may be updated however you wish; each drawing
command will be executed using the render state that has been set when the
`draw_*()` function is called.

Corresponds to [WebGPU `GPURenderPassEncoder`](
https://gpuweb.github.io/gpuweb/#render-pass-encoder).
*/
Render_Pass :: distinct Handle

/*
Dynamic list of color attachments for a render pass.
*/
Color_Attachments :: [dynamic; MAX_COLOR_ATTACHMENTS]Render_Pass_Color_Attachment

/*
Dynamic list of color attachment formats for a render pass.
*/
Color_Formats :: [dynamic; MAX_COLOR_ATTACHMENTS]Texture_Format

/*
Describes the timestamp writes of a render pass.

For use with `Render_Pass_Descriptor`. At least one of
`beginning_of_pass_write_index` and `end_of_pass_write_index` must be valid.

Corresponds to [WebGPU `GPURenderPassTimestampWrite`](
https://gpuweb.github.io/gpuweb/#dictdef-gpurenderpasstimestampwrites).
*/
Render_Pass_Timestamp_Writes :: struct {
    // Query set that receives the timestamp writes.
    query_set:                     Query_Set,
    // Slot written at pass start, or `QUERY_SET_INDEX_UNDEFINED` to skip it.
    beginning_of_pass_write_index: u32,
    // Slot written at pass end, or `QUERY_SET_INDEX_UNDEFINED` to skip it.
    end_of_pass_write_index:       u32,
}

/*
Default render pass timestamp writes with both indices undefined.
*/
DEFAULT_PASS_TIMESTAMP_WRITES :: Render_Pass_Timestamp_Writes {
    query_set                     = {},
    beginning_of_pass_write_index = QUERY_SET_INDEX_UNDEFINED,
    end_of_pass_write_index       = QUERY_SET_INDEX_UNDEFINED,
}

/*
Describes a color attachment to a `Render_Pass`.

For use with `Render_Pass_Descriptor`.

Corresponds to [WebGPU `GPURenderPassColorAttachment`](
https://gpuweb.github.io/gpuweb/#color-attachments).
*/
Render_Pass_Color_Attachment :: struct {
    // The view to use as an attachment.
    view:           Texture_View,
    // Depth slice of a 3D view, or `DEPTH_SLICE_UNDEFINED` for 2D views.
    depth_slice:    u32,
    // The view that receives the resolved output when multisampling is used.
    //
    // If set, it is always written to, regardless of how `ops` is configured.
    resolve_target: Texture_View,
    // What operations will be performed on this color attachment.
    ops:            Operations(Color),
}

/*
Default color attachment with no view or resolve target.
*/
DEFAULT_RENDER_PASS_COLOR_ATTACHMENT :: Render_Pass_Color_Attachment {
    view           = {},
    depth_slice    = DEPTH_SLICE_UNDEFINED,
    resolve_target = {},
}

/*
Describes a depth/stencil attachment to a `Render_Pass`.

For use with `Render_Pass_Descriptor`.

Corresponds to [WebGPU `GPURenderPassDepthStencilAttachment`](
https://gpuweb.github.io/gpuweb/#depth-stencil-attachments).
*/
Render_Pass_Depth_Stencil_Attachment :: struct {
    // The view to use as an attachment.
    view:              Texture_View,
    // What operations will be performed on the depth part of the attachment.
    depth_ops:         Operations(f32),
    // What operations will be performed on the stencil part of the attachment.
    stencil_ops:       Operations(u32),
    // If the depth aspect of the depth stencil attachment is read-only.
    //
    // If this is `false` (the depth aspect is writable), `depth_ops` must be
    // provided with valid load/store ops. If this is `true`, `depth_ops` is not
    // required, since the depth aspect will not be written to.
    depth_read_only:   bool,
    // If the stencil aspect of the depth stencil attachment is read-only.
    //
    // If this is `false` (the stencil aspect is writable), `stencil_ops` must
    // be provided with valid load/store ops. If this is `true`, `stencil_ops`
    // is not required, since the stencil aspect will not be written to.
    stencil_read_only: bool,
}

/*
Descriptor payload for render pass draw-count state.
*/
Render_Pass_Max_Draw_Count :: struct {
    max_draw_count: u64,
}

/*
WebXR compatibility options passed when requesting an adapter.
*/
Request_Adapter_WebXR_Options :: struct {
    xr_compatible: bool,
}

/*
Describes the attachments of a render pass.

For use with `command_encoder_begin_render_pass`.

Corresponds to [WebGPU `GPURenderPassDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpurenderpassdescriptor).
*/
Render_Pass_Descriptor :: struct {
    // Debug label of the render pass.
    label:                    string,
    // The color attachments of the render pass.
    color_attachments:        []Render_Pass_Color_Attachment,
    // The depth and stencil attachment of the render pass, if any.
    depth_stencil_attachment: ^Render_Pass_Depth_Stencil_Attachment,
    // Defines which timestamp values will be written for this pass, and where
    // to write them to.
    //
    // Requires the `Timestamp_Query` feature to be enabled.
    timestamp_writes:         ^Render_Pass_Timestamp_Writes,
    // Defines where the occlusion query results will be stored for this pass.
    occlusion_query_set:      Query_Set,
    // The mask of multiview image layers to use for this render pass. For
    // example, rendering to the first two layers uses `3 = 0b11`; rendering only
    // to the second layer uses `2 = 0b10`. Use `0` when not using multiview.
    //
    // Note that setting bits higher than the number of texture layers is a
    // validation error.
    //
    // This does not influence load/store/clear operations, since those are
    // defined for attachments and affect all attachments. It affects only
    // shaders executed on the `Render_Pass`.
    multiview_mask:           u32,
}

/*
Records `count` indirect draws from `buffer` starting at `offset`.

Inputs:

- `encoder`: Render pass receiving the draws.
- `buffer`: Buffer holding the indirect draw arguments.
- `offset`: Byte offset of the first argument struct.
- `count`: Number of argument structs to consume.
*/
render_pass_multi_draw_indirect :: proc(
    encoder: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(encoder.device, loc)
    // Forward the multi-draw command to the owning backend.
    api.render_pass_multi_draw_indirect(encoder, buffer, offset, count, loc)
}

/*
Records `count` indexed indirect draws from `buffer` starting at `offset`.

Inputs:

- `encoder`: Render pass receiving the draws.
- `buffer`: Buffer holding the indexed indirect draw arguments.
- `offset`: Byte offset of the first argument struct.
- `count`: Number of argument structs to consume.
*/
render_pass_multi_draw_indexed_indirect :: proc(
    encoder: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(encoder.device, loc)
    // Forward the indexed multi-draw command to the owning backend.
    api.render_pass_multi_draw_indexed_indirect(encoder, buffer, offset, count, loc)
}

/*
Records a GPU-driven indirect draw whose count is read from `count_buffer`.

Inputs:

- `encoder`: Render pass receiving the draws.
- `buffer`: Buffer holding indirect draw arguments.
- `offset`: Byte offset of the first argument struct in `buffer`.
- `count_buffer`: Buffer holding the draw count.
- `count_buffer_offset`: Byte offset of the count value.
- `max_count`: Upper bound applied to the count read from the buffer.
*/
render_pass_multi_draw_indirect_count :: proc(
    encoder: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(encoder.device, loc)
    // Forward the count-buffer multi-draw to the owning backend.
    api.render_pass_multi_draw_indirect_count(
        encoder,
        buffer,
        offset,
        count_buffer,
        count_buffer_offset,
        max_count,
        loc,
    )
}

/*
Records a GPU-driven indexed indirect draw whose count is read from
`count_buffer`.

Inputs:

- `encoder`: Render pass receiving the draws.
- `buffer`: Buffer holding indexed indirect draw arguments.
- `offset`: Byte offset of the first argument struct in `buffer`.
- `count_buffer`: Buffer holding the draw count.
- `count_buffer_offset`: Byte offset of the count value.
- `max_count`: Upper bound applied to the count read from the buffer.
*/
render_pass_multi_draw_indexed_indirect_count :: proc(
    encoder: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(encoder.device, loc)
    // Forward the count-buffer indexed multi-draw to the owning backend.
    api.render_pass_multi_draw_indexed_indirect_count(
        encoder,
        buffer,
        offset,
        count_buffer,
        count_buffer_offset,
        max_count,
        loc,
    )
}

/*
Begins a pipeline-statistics query at `query_index`.

Inputs:

- `render_pass`: Render pass receiving the query.
- `query_set`: Pipeline-statistics query set to write.
- `query_index`: Slot within `query_set`.
*/
render_pass_begin_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the query begin to the owning backend.
    api.render_pass_begin_pipeline_statistics_query(render_pass, query_set, query_index, loc)
}

/*
Ends the active pipeline-statistics query.

Inputs:

- `render_pass`: Render pass whose active statistics query is ended.
*/
render_pass_end_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the query end to the owning backend.
    api.render_pass_end_pipeline_statistics_query(render_pass, loc)
}

/*
Writes a timestamp into `query_set` at `query_index`.

Inputs:

- `render_pass`: Render pass writing the timestamp.
- `query_set`: Timestamp query set to write.
- `query_index`: Slot within `query_set`.
*/
render_pass_write_timestamp :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the timestamp write to the owning backend.
    api.render_pass_write_timestamp(render_pass, query_set, query_index, loc)
}

/*
Begins an occlusion query at `query_index`.

Inputs:

- `render_pass`: Render pass receiving the occlusion query.
- `query_index`: Slot within the pass's occlusion query set.
*/
render_pass_begin_occlusion_query :: proc(
    render_pass: Render_Pass,
    query_index: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the occlusion-query begin to the owning backend.
    api.render_pass_begin_occlusion_query(render_pass, query_index, loc)
}

/*
Draws `vertex_count` vertices and `instance_count` instances.

Inputs:

- `render_pass`: Render pass receiving the draw command.
- `vertex_count`: Number of vertices per instance.
- `instance_count`: Number of instances to draw.
- `first_vertex`: First vertex index in the bound vertex buffers.
- `first_instance`: First instance index.
*/
render_pass_draw :: proc(
    render_pass: Render_Pass,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the draw command to the owning backend.
    api.render_pass_draw(
        render_pass,
        vertex_count,
        instance_count,
        first_vertex,
        first_instance,
        loc,
    )
}

/*
Draws indexed geometry using the currently bound index buffer.

Inputs:

- `render_pass`: Render pass receiving the draw command.
- `index_count`: Number of indices to draw.
- `instance_count`: Number of instances to draw.
- `first_index`: First index in the bound index buffer.
- `base_vertex`: Value added to every fetched vertex index.
- `first_instance`: First instance index.
*/
render_pass_draw_indexed :: proc(
    render_pass: Render_Pass,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the indexed draw command to the owning backend.
    api.render_pass_draw_indexed(
        render_pass,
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

- `render_pass`: Render pass receiving the draw command.
- `indirect_buffer`: Buffer holding the indexed indirect draw arguments.
- `indirect_offset`: Byte offset of the argument struct.
*/
render_pass_draw_indexed_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the indexed indirect draw to the owning backend.
    api.render_pass_draw_indexed_indirect(render_pass, indirect_buffer, indirect_offset, loc)
}

/*
Draws geometry using arguments read from `indirect_buffer`.

Inputs:

- `render_pass`: Render pass receiving the draw command.
- `indirect_buffer`: Buffer holding the indirect draw arguments.
- `indirect_offset`: Byte offset of the argument struct.
*/
render_pass_draw_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the indirect draw to the owning backend.
    api.render_pass_draw_indirect(render_pass, indirect_buffer, indirect_offset, loc)
}

/*
Dispatches mesh shader workgroups using the currently bound mesh pipeline.

Inputs:

- `render_pass`: Render pass receiving the mesh dispatch.
- `group_count_x`: Number of workgroups along X.
- `group_count_y`: Number of workgroups along Y.
- `group_count_z`: Number of workgroups along Z.
*/
render_pass_draw_mesh_tasks :: proc(
    render_pass: Render_Pass,
    group_count_x: u32,
    group_count_y: u32,
    group_count_z: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the mesh-task dispatch to the owning backend.
    api.render_pass_draw_mesh_tasks(render_pass, group_count_x, group_count_y, group_count_z, loc)
}

/*
Dispatches mesh shader workgroups using arguments read from
`indirect_buffer`.

Inputs:

- `render_pass`: Render pass receiving the mesh dispatch.
- `indirect_buffer`: Buffer holding the indirect dispatch arguments.
- `indirect_offset`: Byte offset of the argument struct.
*/
render_pass_draw_mesh_tasks_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the indirect mesh-task dispatch to the owning backend.
    api.render_pass_draw_mesh_tasks_indirect(render_pass, indirect_buffer, indirect_offset, loc)
}

/*
Ends the render pass and resumes recording on the command encoder.

Inputs:

- `render_pass`: Render pass to close.

Note:

- The pass handle remains valid until released, but recording commands into it
  after this call is invalid.
*/
render_pass_end :: proc(render_pass: Render_Pass, loc := #caller_location) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Flush pass state and let the backend end native recording.
    api.render_pass_end(render_pass, loc)
}

/*
Ends the active occlusion query.

Inputs:

- `render_pass`: Render pass whose active occlusion query is ended.
*/
render_pass_end_occlusion_query :: proc(render_pass: Render_Pass, loc := #caller_location) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the occlusion-query end to the owning backend.
    api.render_pass_end_occlusion_query(render_pass, loc)
}

/*
Executes the given render bundles in order.

Core validates bundle liveness and attachment compatibility before dispatching
to the backend.

Inputs:

- `render_pass`: Active render pass receiving the bundles.
- `bundles`: Render bundles to execute in order.

Note:

- A bundle from another device or with incompatible attachment state is refused
  before replay.
*/
render_pass_execute_bundles :: proc(
    render_pass: Render_Pass,
    bundles: []Render_Bundle,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    device := render_pass.device

    // Resolve the pass metadata once so every bundle is checked against it.
    pass_impl := _render_pass_lookup_internal_impl(render_pass, loc)
    if pass_impl == nil {
        gpu_report_validation_error(device, "render pass is not a live pass", loc)
        return
    }

    // Validate each bundle before replay; invalid entries are reported and
    // skipped while remaining bundles still go to the backend.
    for bundle in bundles {
        if bundle == {} {
            gpu_report_validation_error(device, "render bundle is not live", loc)
            continue
        }
        if bundle.device == nil || bundle.device != device {
            gpu_report_validation_error(device, "render bundle belongs to another device", loc)
            continue
        }
        bundle_impl := _render_bundle_lookup_internal_impl(bundle, loc)
        if bundle_impl == nil {
            gpu_report_validation_error(device, "render bundle is not live", loc)
            continue
        }
        _ = _render_bundle_compatible_with_pass(
            device,
            pass_impl,
            bundle_impl,
            pass_impl.multiview_mask,
            bundle_impl.multiview_mask,
            loc,
        )
    }
    api.render_pass_execute_bundles(render_pass, bundles, loc)
}

/*
Inserts a debug marker at this point in the pass.

Inputs:

- `render_pass`: Render pass receiving the marker.
- `marker_label`: Label attached to the marker.
*/
render_pass_insert_debug_marker :: proc(
    render_pass: Render_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the debug marker to the owning backend.
    api.render_pass_insert_debug_marker(render_pass, marker_label, loc)
}

/*
Ends the most recent debug group.

Inputs:

- `render_pass`: Render pass whose debug group is closed.

Note:

- The debug group stack must have a matching push.
*/
render_pass_pop_debug_group :: proc(render_pass: Render_Pass, loc := #caller_location) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the debug-group pop to the owning backend.
    api.render_pass_pop_debug_group(render_pass, loc)
}

/*
Starts a debug group.

Inputs:

- `render_pass`: Render pass receiving the debug group.
- `group_label`: Label attached to the group.
*/
render_pass_push_debug_group :: proc(
    render_pass: Render_Pass,
    group_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the debug-group push to the owning backend.
    api.render_pass_push_debug_group(render_pass, group_label, loc)
}

/*
Binds `group` at `group_index`.

Inputs:

- `render_pass`: Render pass receiving the binding.
- `group_index`: Bind group slot to update.
- `group`: Bind group to bind.
- `dynamic_offsets`: One offset per dynamic binding in `group`.

Note:

- `dynamic_offsets` may be empty when the group has no dynamic bindings.
*/
render_pass_set_bind_group :: proc(
    render_pass: Render_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Save or validate the group binding in the backend pass state.
    api.render_pass_set_bind_group(render_pass, group_index, group, dynamic_offsets, loc)
}

/*
Sets the blend constant color.

Inputs:

- `render_pass`: Render pass receiving the blend constant.
- `color`: Constant color used by blend factors that reference it.
*/
render_pass_set_blend_constant :: proc(
    render_pass: Render_Pass,
    color: Color,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the blend constant to the owning backend.
    api.render_pass_set_blend_constant(render_pass, color, loc)
}

/*
Sets push-constant data at `offset`.

Inputs:

- `render_pass`: Render pass receiving the immediate data.
- `offset`: Byte offset within the immediate-data range.
- `data`: Pointer to the data bytes to write.
- `size`: Number of bytes to write.
*/
render_pass_set_immediates :: proc(
    render_pass: Render_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the immediate-data write to the owning backend.
    api.render_pass_set_immediates(render_pass, offset, data, size, loc)
}

/*
Binds an index buffer range.

Inputs:

- `render_pass`: Render pass receiving the index-buffer binding.
- `buffer`: Buffer containing index data.
- `format`: Width and signedness of each index.
- `offset`: Byte offset of the first index in `buffer`.
- `size`: Byte length of the bound range.

Note:

- `offset` and `size` must satisfy the index format's alignment; `WHOLE_SIZE`
  means "rest of the buffer".
*/
render_pass_set_index_buffer :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the index-buffer binding to the owning backend.
    api.render_pass_set_index_buffer(render_pass, buffer, format, offset, size, loc)
}

/*
Sets the active render pipeline.

Inputs:

- `render_pass`: Render pass receiving the pipeline.
- `pipeline`: Pipeline to use for later draws.
*/
render_pass_set_pipeline :: proc(
    render_pass: Render_Pass,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the pipeline change to the owning backend.
    api.render_pass_set_pipeline(render_pass, pipeline, loc)
}

/*
Sets the scissor rectangle.

Inputs:

- `render_pass`: Render pass receiving the scissor state.
- `x`: Left edge in framebuffer pixels.
- `y`: Top edge in framebuffer pixels.
- `width`: Scissor width in pixels.
- `height`: Scissor height in pixels.
*/
render_pass_set_scissor_rect :: proc(
    render_pass: Render_Pass,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the scissor rectangle to the owning backend.
    api.render_pass_set_scissor_rect(render_pass, x, y, width, height, loc)
}

/*
Sets the stencil reference value.

Inputs:

- `render_pass`: Render pass receiving the stencil reference.
- `reference`: Stencil comparison reference value.
*/
render_pass_set_stencil_reference :: proc(
    render_pass: Render_Pass,
    reference: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the stencil reference to the owning backend.
    api.render_pass_set_stencil_reference(render_pass, reference, loc)
}

/*
Binds a vertex buffer range to `slot`.

Inputs:

- `render_pass`: Render pass receiving the vertex-buffer binding.
- `slot`: Vertex buffer slot to update.
- `buffer`: Buffer supplying vertex data.
- `offset`: Byte offset of the first vertex in `buffer`.
- `size`: Byte length of the bound range.
*/
render_pass_set_vertex_buffer :: proc(
    render_pass: Render_Pass,
    slot: u32,
    buffer: Buffer,
    offset: u64 = 0,
    size: u64 = WHOLE_SIZE,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the vertex-buffer binding to the owning backend.
    api.render_pass_set_vertex_buffer(render_pass, slot, buffer, offset, size, loc)
}

/*
Sets the viewport and depth range.

Inputs:

- `render_pass`: Render pass receiving the viewport state.
- `x`: Left edge of the viewport in framebuffer pixels.
- `y`: Top edge of the viewport in framebuffer pixels.
- `width`: Viewport width in pixels.
- `height`: Viewport height in pixels.
- `min_depth`: Minimum depth written to the depth range.
- `max_depth`: Maximum depth written to the depth range.
*/
render_pass_set_viewport :: proc(
    render_pass: Render_Pass,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Forward the viewport state to the owning backend.
    api.render_pass_set_viewport(render_pass, x, y, width, height, min_depth, max_depth, loc)
}

/*
Returns the render pass's debug label.

The string is owned by the render pass and stays valid until the next
`render_pass_set_label()` or until the render pass is released.

Inputs:

- `render_pass`: Render pass whose label is queried.

Returns:

- The pass's current debug label.
*/
render_pass_get_label :: proc(render_pass: Render_Pass, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // The backend owns the label storage for the pass.
    return api.render_pass_get_label(render_pass, loc)
}

/*
Sets the render pass's debug label.

The render pass keeps its own copy of `label`, so the caller may release its
copy immediately after this call.

Inputs:

- `render_pass`: Render pass whose label is updated.
- `label`: New debug label.
*/
render_pass_set_label :: proc(render_pass: Render_Pass, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Let the backend copy the label into pass-owned storage.
    api.render_pass_set_label(render_pass, label, loc)
}

/*
Increments the render pass's reference count.

Inputs:

- `render_pass`: Render pass receiving another reference.

Note:

- Every `render_pass_add_ref()` call must be balanced by `render_pass_release()`.
*/
render_pass_add_ref :: proc(render_pass: Render_Pass, loc := #caller_location) {
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.render_pass_add_ref(render_pass, loc)
}

/*
Decrements the render pass's reference count, destroying it at zero.

Inputs:

- `render_pass`: Render pass whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
render_pass_release :: proc(render_pass: Render_Pass, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if render_pass == {} {
        return
    }
    api := _device_get_device_api_impl(render_pass.device, loc)
    // Let the backend drop its reference and free at zero.
    api.render_pass_release(render_pass, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared render-pass state embedded at the start of every native implementation.
*/
_Render_Pass_Impl :: struct {
    // Device and encoder that own the recording pass.
    device:            Device,
    encoder:           Command_Encoder,
    ref:               Ref_Count_Type,
    // The attachments of this pass, recorded so that the render bundles
    // executed within it can be checked for compatibility. A format of
    // `Undefined` means there is no attachment in that slot.
    color_formats:     [dynamic; MAX_COLOR_ATTACHMENTS]Texture_Format,
    depth_stencil:     Render_Bundle_Depth_Stencil,
    has_depth_stencil: bool,
    sample_count:      u32,
    // Effective multiview mask of the pass, or `0` when multiview is unused.
    multiview_mask:    u32,
    // Set once the blend constant has been supplied in this pass.
    blend_constant_set: bool,
    is_rendering:      bool,
}

/*
Returns the shared implementation header behind a render pass handle.

Inputs:

- `render_pass`: Non-empty render-pass handle.

Returns:

- The backend-specific implementation header.
*/
_render_pass_get_internal_impl :: proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^_Render_Pass_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(render_pass != {}, "invalid render pass", loc)
    api := _device_get_device_api_impl(render_pass.device, loc)
    return api.render_pass_get_internal_impl(render_pass, loc)
}

/*
Returns shared render-pass metadata when `render_pass` is live, or `nil` for a
stale or released handle.

Inputs:

- `render_pass`: Public render-pass handle to resolve.

Returns:

- The shared render-pass header, or `nil` when the handle is not live.
*/
_render_pass_lookup_internal_impl :: proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^_Render_Pass_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if render_pass == {} || render_pass.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(render_pass.device, loc)
    lookup := api.render_pass_get_internal_impl_if_valid
    // Backends without metadata parity cannot answer the safe lookup.
    if lookup == nil {
        return nil
    }
    return lookup(render_pass, loc)
}

/*
Resolved render-pass query validation passed from core to backends.

`valid` carries the result of core occlusion/timestamp validation so native
backends can keep a failed tombstone render pass without rechecking queries.
*/
_Render_Pass_Query_Validation :: struct {
    // Shared validation result for the pass descriptor.
    valid: bool,
}

/*
Validates the occlusion query set and timestamp writes of a render-pass
descriptor.

Inputs:

- `device`: Device the render pass will be recorded on.
- `descriptor`: Render-pass descriptor whose query fields are checked.

Returns:

- `true` when the query sets and timestamp slots are valid.
*/
_validate_render_pass_queries :: proc(
    device: Device,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> bool {
    valid := true

    // Occlusion query sets must be live, owned by this device and of the
    // occlusion type.
    if descriptor.occlusion_query_set != {} {
        set := descriptor.occlusion_query_set
        if set.device == nil {
            gpu_report_validation_error(device, "query set is not a live query set", loc)
            valid = false
        } else if set.device != device {
            gpu_report_validation_error(device, "query set belongs to another device", loc)
            valid = false
        } else {
            set_impl := _query_set_lookup_internal_impl(set, loc)
            if set_impl == nil {
                gpu_report_validation_error(device, "query set is not a live query set", loc)
                valid = false
            } else if set_impl.type != .Occlusion {
                gpu_report_validation_error(
                    device,
                    "occlusion query set has the wrong type",
                    loc,
                )
                valid = false
            }
        }
    }

    // Timestamp writes follow the same live-set, type and slot rules as compute
    // passes.
    if descriptor.timestamp_writes != nil {
        writes := descriptor.timestamp_writes^
        set_impl := _query_set_lookup_internal_impl(writes.query_set, loc)
        valid &= _query_set_timestamp_writes_validate(
            device,
            writes,
            set_impl,
            set_impl != nil,
            set_impl != nil ? set_impl.count : 0,
            loc,
        )
    }
    return valid
}

/*
Reports a render-pass attachment validation error against a color attachment
index, or as a plain validation error when the attachment is depth/stencil.

Inputs:

- `device`: Device reporting the error.
- `color_index`: Color attachment index, or `-1` for depth/stencil.
- `message`: Validation message.
*/
_render_pass_report_attachment_error :: proc(
    device: Device,
    color_index: int,
    message: string,
    loc := #caller_location,
) {
    // Color attachment errors carry the offending index; depth/stencil errors
    // are reported pass-wide.
    if color_index >= 0 {
        gpu_report_color_attachment_error(device, color_index, message, loc)
    } else {
        gpu_report_validation_error(device, message, loc)
    }
}

/*
Validates that a render-pass attachment view is live, owned by `device`, has
render-attachment usage and uses a renderable format.

Inputs:

- `device`: Device recording the render pass.
- `view`: Attachment view handle.
- `color_index`: Color attachment index, or `-1` for depth/stencil.

Returns:

- The live view and texture metadata, and `true` when the view is usable.
*/
_render_pass_view_validate :: proc(
    device: Device,
    view: Texture_View,
    color_index: int,
    loc := #caller_location,
) -> (
    view_impl: ^_Texture_View_Impl,
    texture_impl: ^_Texture_Impl,
    valid: bool,
) {
    // Reject empty, foreign or stale views before looking up parent metadata.
    if view == {} || view.device == nil {
        _render_pass_report_attachment_error(
            device,
            color_index,
            "attachment view is not a live view",
            loc,
        )
        return nil, nil, false
    }
    if view.device != device {
        _render_pass_report_attachment_error(
            device,
            color_index,
            "attachment view belongs to another device",
            loc,
        )
        return nil, nil, false
    }
    view_impl = _texture_view_lookup_internal_impl(view, loc)
    if view_impl == nil || view_impl.device != device {
        _render_pass_report_attachment_error(
            device,
            color_index,
            "attachment view is not a live view",
            loc,
        )
        return nil, nil, false
    }

    // The resolved view must still point at a live, non-destroyed texture.
    texture_impl = _texture_lookup_internal_impl(view_impl.texture, loc)
    if texture_impl == nil || texture_impl.destroyed {
        _render_pass_report_attachment_error(
            device,
            color_index,
            "attachment texture has been destroyed",
            loc,
        )
        return nil, nil, false
    }

    // The view must opt into render attachment usage and use a renderable
    // format.
    if .Render_Attachment not_in view_impl.public_usage {
        _render_pass_report_attachment_error(
            device,
            color_index,
            "attachment view is missing the [Render_Attachment] usage",
            loc,
        )
        return nil, nil, false
    }
    features, ok := device_describe_format_features(device, view_impl.format, loc)
    if !ok || .Render_Attachment not_in features.allowed_usages {
        _render_pass_report_attachment_error(
            device,
            color_index,
            "attachment format cannot be used as a render attachment",
            loc,
        )
        return nil, nil, false
    }
    return view_impl, texture_impl, true
}

/*
Validates a render-pass descriptor's attachments, usage, size, sample count,
resolve targets and depth/stencil ops.

Inputs:

- `device`: Device recording the render pass.
- `descriptor`: Render-pass descriptor to validate.

Returns:

- `true` when the descriptor passes shared attachment validation.
*/
_validate_render_pass_descriptor :: proc(
    device: Device,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> bool {
    device_impl := _device_get_internal_impl(device, loc)
    limits := device_impl.limits
    valid := true

    // Resolve every view first so later checks never dereference a stale or
    // foreign handle.
    for color, color_index in descriptor.color_attachments {
        _, _, view_ok := _render_pass_view_validate(device, color.view, color_index, loc)
        valid &= view_ok
        if color.resolve_target != {} {
            _, _, resolve_ok := _render_pass_view_validate(
                device,
                color.resolve_target,
                color_index,
                loc,
            )
            valid &= resolve_ok
        }
    }
    if descriptor.depth_stencil_attachment != nil {
        _, _, view_ok := _render_pass_view_validate(
            device,
            descriptor.depth_stencil_attachment.view,
            -1,
            loc,
        )
        valid &= view_ok
    }

    // A render pass needs at least one color or depth/stencil attachment.
    if len(descriptor.color_attachments) == 0 && descriptor.depth_stencil_attachment == nil {
        gpu_report_validation_error(device, "render pass has no attachments", loc)
        return false
    }

    // The color attachment slice is bounded by both the fixed arrays and the
    // device limit.
    valid &= gpu_validate(
        device,
        u32(len(descriptor.color_attachments)) <= limits.max_color_attachments,
        "render pass declares too many color attachments",
        loc,
    )

    // A non-zero mask or a multi-layer attachment enables multiview. The
    // feature must be enabled before the backend records the pass.
    multiview := descriptor.multiview_mask != 0
    if !multiview {
        for color in descriptor.color_attachments {
            view_impl := _texture_view_lookup_internal_impl(color.view, loc)
            if view_impl != nil && view_impl.selector.layer_count > 1 {
                multiview = true
                break
            }
        }
        if !multiview && descriptor.depth_stencil_attachment != nil {
            view_impl := _texture_view_lookup_internal_impl(
                descriptor.depth_stencil_attachment.view,
                loc,
            )
            if view_impl != nil && view_impl.selector.layer_count > 1 {
                multiview = true
            }
        }
    }
    if multiview && !has_features(device_impl.features[:], {.Multiview}) {
        gpu_report_validation_error(device, "multiview is not enabled", loc)
        valid = false
    }

    width, height: u32
    have_size := false
    color_samples: u32
    color_attachment_bytes: u32

    for color, color_index in descriptor.color_attachments {
        view_impl, texture_impl, view_ok := _render_pass_view_validate(
            device,
            color.view,
            color_index,
            loc,
        )
        if !view_ok {
            continue
        }
        // Transient attachments must use clear-on-load and discard-on-store.
        if .Transient_Attachment in texture_impl.usage &&
           (color.ops.load != .Clear || color.ops.store != .Discard) {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "a transient color attachment must clear on load and discard on store",
                loc,
            )
            valid = false
        }
        // Accumulate aligned per-sample byte cost for the budget check below.
        alignment := texture_format_target_component_alignment(view_impl.format, loc)
        cost := texture_format_target_pixel_byte_cost(view_impl.format, loc)
        if alignment > 0 {
            color_attachment_bytes =
                (color_attachment_bytes + alignment - 1) / alignment * alignment + cost
        }
        // Color targets must be renderable non-depth formats.
        if texture_format_is_depth_stencil_format(view_impl.format) {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "depth/stencil format cannot be a color attachment",
                loc,
            )
            valid = false
        }
        // Attachments select one mip and, without multiview, one array layer.
        if view_impl.selector.mip_count != 1 {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "color attachment view must cover one mip level",
                loc,
            )
            valid = false
        }
        if !multiview && view_impl.selector.layer_count != 1 {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "color attachment view must cover one array layer",
                loc,
            )
            valid = false
        }
        // Every attachment must expose the same framebuffer size.
        attachment_width := max(
            u32(1),
            texture_impl.size.width >> view_impl.selector.mip_start,
        )
        attachment_height := max(
            u32(1),
            texture_impl.size.height >> view_impl.selector.mip_start,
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
        // Color attachments must also agree on sample count.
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
        // A resolve target must be single-sampled, sized and formatted to match.
        if color.resolve_target != {} {
            resolve_impl, resolve_texture, resolve_ok := _render_pass_view_validate(
                device,
                color.resolve_target,
                color_index,
                loc,
            )
            if resolve_ok {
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
                if resolve_impl.selector.mip_count != 1 ||
                   (!multiview && resolve_impl.selector.layer_count != 1) {
                    gpu_report_color_attachment_error(
                        device,
                        color_index,
                        "resolve target must cover one mip level and one layer",
                        loc,
                    )
                    valid = false
                }
                resolve_width := max(
                    u32(1),
                    resolve_texture.size.width >> resolve_impl.selector.mip_start,
                )
                resolve_height := max(
                    u32(1),
                    resolve_texture.size.height >> resolve_impl.selector.mip_start,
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
                if .Render_Attachment not_in resolve_texture.usage {
                    gpu_report_color_attachment_error(
                        device,
                        color_index,
                        "resolve target requires the [Render_Attachment] usage",
                        loc,
                    )
                    valid = false
                }
                if .Transient_Attachment in resolve_texture.usage {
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
    }

    // Enforce the device's total color bytes-per-sample budget.
    valid &= gpu_validate(
        device,
        color_attachment_bytes <= limits.max_color_attachment_bytes_per_sample,
        "render pass color attachments exceed the bytes-per-sample budget",
        loc,
    )

    if descriptor.depth_stencil_attachment != nil {
        ds := descriptor.depth_stencil_attachment^
        view_impl, texture_impl, view_ok := _render_pass_view_validate(
            device,
            ds.view,
            -1,
            loc,
        )
        if view_ok {
            // Transient depth/stencil attachments also require clear + discard.
            if .Transient_Attachment in texture_impl.usage {
                aspects := texture_format_aspects_from(view_impl.format)
                view_depth :=
                    view_impl.aspect == .All || view_impl.aspect == .Depth_Only
                view_stencil :=
                    view_impl.aspect == .All || view_impl.aspect == .Stencil_Only
                if .Depth in aspects &&
                   view_depth &&
                   (ds.depth_ops.load != .Clear || ds.depth_ops.store != .Discard) {
                    gpu_report_validation_error(
                        device,
                        "a transient depth attachment must clear and discard",
                        loc,
                    )
                    valid = false
                }
                if .Stencil in aspects &&
                   view_stencil &&
                   (ds.stencil_ops.load != .Clear || ds.stencil_ops.store != .Discard) {
                    gpu_report_validation_error(
                        device,
                        "a transient stencil attachment must clear and discard",
                        loc,
                    )
                    valid = false
                }
            }
            // The depth/stencil view must select one mip and the matching layer
            // count for non-multiview passes.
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
            if !multiview && view_impl.selector.layer_count != 1 {
                gpu_report_validation_error(
                    device,
                    "depth/stencil attachment view must cover one array layer",
                    loc,
                )
                valid = false
            }
            // Depth/stencil size and sample count must match color attachments.
            depth_width := max(
                u32(1),
                texture_impl.size.width >> view_impl.selector.mip_start,
            )
            depth_height := max(
                u32(1),
                texture_impl.size.height >> view_impl.selector.mip_start,
            )
            if have_size && (depth_width != width || depth_height != height) {
                gpu_report_validation_error(
                    device,
                    "depth/stencil attachment must match the color attachment size",
                    loc,
                )
                valid = false
            }
            if have_size && color_samples != 0 && texture_impl.sample_count != color_samples {
                gpu_report_validation_error(
                    device,
                    "depth/stencil attachment sample count must match the color attachments",
                    loc,
                )
                valid = false
            }
            // Only aspects selected by the format and view take part in op
            // validation; read-only aspects must omit ops entirely.
            aspects := texture_format_aspects_from(view_impl.format)
            view_depth := view_impl.aspect == .All || view_impl.aspect == .Depth_Only
            view_stencil := view_impl.aspect == .All || view_impl.aspect == .Stencil_Only
            if .Depth in aspects && view_depth {
                if ds.depth_read_only {
                    if ds.depth_ops.load != .Undefined || ds.depth_ops.store != .Undefined {
                        gpu_report_validation_error(
                            device,
                            "a read-only depth aspect cannot carry depth ops",
                            loc,
                        )
                        valid = false
                    }
                } else {
                    if ds.depth_ops.load == .Undefined || ds.depth_ops.store == .Undefined {
                        gpu_report_validation_error(
                            device,
                            "depth load and store ops are required for a writable depth aspect",
                            loc,
                        )
                        valid = false
                    }
                    if ds.depth_ops.load == .Clear &&
                       !(ds.depth_ops.clear_value >= 0 && ds.depth_ops.clear_value <= 1) {
                        gpu_report_validation_error(
                            device,
                            "depth clear value must be between 0 and 1",
                            loc,
                        )
                        valid = false
                    }
                }
            }
            if .Stencil in aspects && view_stencil {
                if ds.stencil_read_only {
                    if ds.stencil_ops.load != .Undefined || ds.stencil_ops.store != .Undefined {
                        gpu_report_validation_error(
                            device,
                            "a read-only stencil aspect cannot carry stencil ops",
                            loc,
                        )
                        valid = false
                    }
                } else if ds.stencil_ops.load == .Undefined ||
                          ds.stencil_ops.store == .Undefined {
                    gpu_report_validation_error(
                        device,
                        "stencil load and store ops are required for a writable stencil aspect",
                        loc,
                    )
                    valid = false
                }
            }
        }
    }

    return valid
}

/*
Resolved render-pass descriptor passed to backend render pass creation.
*/
_Render_Pass_Descriptor_Impl :: struct {
    // Debug label copied from the public descriptor.
    label:                    string,
    // Owned copies of the public attachment lists.
    color_attachments:        Color_Attachments,
    color_formats:            Color_Formats,
    depth_stencil_attachment: Maybe(Render_Pass_Depth_Stencil_Attachment),
    multiview_mask:           Maybe(u32),
    timestamp_writes:         Maybe(Render_Pass_Timestamp_Writes),
    // Tracked uses for the depth/stencil attachment.
    ds_uses:                  Texture_Uses,
    occlusion_query_set:      Query_Set,
    // Compatibility state shared with render bundles.
    depth_stencil:            Render_Bundle_Depth_Stencil,
    has_depth_stencil:        bool,
    sample_count:             u32,
    width:                    u32,
    height:                   u32,
}

/*
Resolves the tracked depth/stencil uses of a render pass attachment.

Without the [Read_Only_Depth_Stencil] feature, treat the attachment as fully
writable so every backend keeps safe combined layouts and conservative conflict
rules.

Inputs:

- `device_impl`: Device being recorded on.
- `ds`: Depth/stencil attachment descriptor.
- `has_depth`: Whether the selected format has a depth aspect.
- `has_stencil`: Whether the selected format has a stencil aspect.

Returns:

- The texture uses to record for the attachment.
*/
_render_pass_depth_stencil_uses :: proc(
    device_impl: ^_Device_Impl,
    ds: Render_Pass_Depth_Stencil_Attachment,
    has_depth, has_stencil: bool,
) -> (uses: Texture_Uses) {
    // Older backends cannot track per-aspect read-only layouts safely, so
    // conservatively mark every present aspect writable.
    if !(.Read_Only_Depth_Stencil in device_impl.dl_features) &&
       (has_depth || has_stencil) {
        return {.Depth_Write, .Stencil_Write}
    }

    // Otherwise map each present aspect's read-only flag to its tracked use.
    if has_depth {
        if ds.depth_read_only {
            uses |= {.Depth_Read}
        } else {
            uses |= {.Depth_Write}
        }
    }
    if has_stencil {
        if ds.stencil_read_only {
            uses |= {.Stencil_Read}
        } else {
            uses |= {.Stencil_Write}
        }
    }
    return
}

/*
Resolves render-pass attachment defaults and validates them against the device.

Inputs:

- `device`: Device recording the pass.
- `descriptor`: Public render-pass descriptor.

Returns:

- Resolved descriptor data passed to backend render-pass creation.

Note:

- Attachment shape and compatibility are validated in core before this runs, so
  these assertions only guard internal callers.
*/
_resolve_render_pass_descriptor :: proc(
    device: Device,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> _Render_Pass_Descriptor_Impl {
    device_impl := _device_get_internal_impl(device, loc)

    // Core validation already capped the slice against both fixed arrays and
    // the device limit.
    max_color_attachments := min(MAX_COLOR_ATTACHMENTS, device_impl.limits.max_color_attachments)
    assert(
        u32(len(descriptor.color_attachments)) <= max_color_attachments,
        "color attachment count exceeds device limit",
        loc,
    )

    fb_width, fb_height: u32
    rpass_data: _Render_Pass_Descriptor_Impl
    rpass_data.label = descriptor.label

    // Copy each color attachment and derive the shared framebuffer dimensions.
    for &color in descriptor.color_attachments {
        assert(color.view != {}, "Invalid color attachment view", loc)

        append(&rpass_data.color_attachments, color)

        view_impl := _texture_view_get_internal_impl(color.view, loc)
        size := texture_get_size(view_impl.texture, loc)

        // The framebuffer dimensions must match the attachment view's
        // subresource. A view selecting mip level N covers extent >> N, but
        // `texture_get_size` returns the whole texture's base extent.
        if base_mip := view_impl.selector.mip_start; base_mip > 0 {
            size.width >>= base_mip
            size.height >>= base_mip
        }

        texture_impl := _texture_get_internal_impl(view_impl.texture, loc)
        append(&rpass_data.color_formats, texture_impl.format)
        rpass_data.sample_count = texture_impl.sample_count

        // Every attachment must agree on framebuffer size.
        if fb_width > 0 {
            assert(size.width == fb_width, "All attachments should have the same width", loc)
        }
        if fb_height > 0 {
            assert(size.height == fb_height, "All attachments should have the same height", loc)
        }

        fb_width = size.width
        fb_height = size.height
    }

    // Fold in the optional depth/stencil attachment.
    if descriptor.depth_stencil_attachment != nil {
        ds := descriptor.depth_stencil_attachment^
        rpass_data.depth_stencil_attachment = ds

        ds_view_impl := _texture_view_get_internal_impl(ds.view, loc)
        ds_texture_impl := _texture_get_internal_impl(ds_view_impl.texture, loc)

        // Depth/stencil dimensions follow the same selected-mip rule as color.
        dim := ds_texture_impl.size
        if base_mip := ds_view_impl.selector.mip_start; base_mip > 0 {
            dim.width >>= base_mip
            dim.height >>= base_mip
        }
        if fb_width > 0 {
            assert(dim.width == fb_width, "All attachments should have the same width", loc)
        }
        if fb_height > 0 {
            assert(dim.height == fb_height, "All attachments should have the same height", loc)
        }
        fb_width = dim.width
        fb_height = dim.height

        has_depth := texture_format_has_depth_aspect(ds_texture_impl.format)
        has_stencil := texture_format_has_stencil_aspect(ds_texture_impl.format)

        // Copy bundle-compatibility state for the depth/stencil attachment.
        rpass_data.has_depth_stencil = true
        rpass_data.depth_stencil = Render_Bundle_Depth_Stencil {
            depth_stencil_format = ds_texture_impl.format,
            depth_read_only      = ds.depth_read_only,
            stencil_read_only    = ds.stencil_read_only,
        }
        if rpass_data.sample_count == 0 {
            rpass_data.sample_count = ds_texture_impl.sample_count
        }

        // Track which depth/stencil aspects should be treated as read or write.
        rpass_data.ds_uses =
            _render_pass_depth_stencil_uses(device_impl, ds, has_depth, has_stencil)

        // Writable depth aspects must supply explicit load and store ops.
        if has_depth && !ds.depth_read_only {
            assert(
                ds.depth_ops.load != .Undefined,
                "depth_load_op must be provided when format has a depth aspect " +
                "and depth_read_only is false",
                loc,
            )
            assert(
                ds.depth_ops.store != .Undefined,
                "depth_store_op must be provided when format has a depth aspect " +
                "and depth_read_only is false",
                loc,
            )
        }

        // Writable stencil aspects must supply explicit load and store ops.
        if has_stencil && !ds.stencil_read_only {
            assert(
                ds.stencil_ops.load != .Undefined,
                "stencil_load_op must be provided when format has a stencil aspect " +
                "and stencil_read_only is false",
                loc,
            )
            assert(
                ds.stencil_ops.store != .Undefined,
                "stencil_store_op must be provided when format has a stencil aspect " +
                "and stencil_read_only is false",
                loc,
            )
        }
    }

    // At least one attachment must have established framebuffer dimensions.
    assert(fb_width != 0, "Invalid framebuffer width", loc)
    assert(fb_height != 0, "Invalid framebuffer height", loc)

    rpass_data.width = fb_width
    rpass_data.height = fb_height
    rpass_data.occlusion_query_set = descriptor.occlusion_query_set

    // Copy optional timestamp and multiview state.
    if descriptor.timestamp_writes != nil {
        rpass_data.timestamp_writes = descriptor.timestamp_writes^
    }
    if descriptor.multiview_mask != 0 {
        rpass_data.multiview_mask = descriptor.multiview_mask
    }

    return rpass_data
}
