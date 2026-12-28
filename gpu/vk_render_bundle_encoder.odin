#+build !js
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"

/*
Vulkan render bundle encoders.

An encoder records normalized draw, pipeline, bind group, vertex/index buffer
and immediate commands into a compact replay stream while tracking the usage
scope and retained resources. Finishing consumes the encoder state into an
immutable render bundle; the finished command stream is validated once for
draw state and replayed through the same interpreter as a render pass.
*/

// -----------------------------------------------------------------------------
// Procedures of Render_Bundle_Encoder
// -----------------------------------------------------------------------------

/*
Handle identifying a render bundle encoder in the device table.

The handle is distinct from other handle-map keys so it cannot be confused with
another Vulkan resource.
*/
VK_Render_Bundle_Encoder_Handle :: distinct hm.Handle64

/*
Recording state for one open Vulkan render bundle encoder.

The encoder owns a compact replay stream, a usage scope tallied as commands are
recorded, and retained resource arrays. Finishing transfers all of this state
to the created bundle and clears the encoder fields.
*/
VK_Render_Bundle_Encoder_Impl :: struct {
    // Shared encoder fields: device, allocator, flags, targets and refcount.
    using base:     _Render_Bundle_Encoder_Impl,
    // Key of this encoder in the device's render bundle encoder table.
    handle:         VK_Render_Bundle_Encoder_Handle,

    // The compact replay stream (see `vk_bundle_commands.odin`); transferred to
    // the bundle by `vk_render_bundle_encoder_finish`.
    commands: Bundle_Command_Allocator,

    // Usage of every command recorded so far, tallied at encode so
    // `execute_bundles` can merge the whole bundle into the pass scope in one
    // step instead of re-deriving it per replayed bind.
    scope: Render_Bundle_Scope,
}

/*
Creates a render bundle encoder for the given resolved render targets.

Inputs:

- `device`: Device that will own the encoder.
- `descriptor`: Render bundle descriptor with color formats, depth/stencil and
  label.
- `resolved`: Resolved target validity and sample count from the core path.

Returns:

- A new `Render_Bundle_Encoder` handle with recording enabled.

Note:

- An invalid resolved target marks the encoder failed, so later recording calls
  are no-ops and finishing returns `{}`.
- Command storage, usage scope and retained resource arrays use the device
  allocator; immediate storage grows on first use rather than reserving upfront.
*/
@(require_results)
vk_create_render_bundle_encoder :: proc(
    device: Device,
    descriptor: Render_Bundle_Encoder_Descriptor,
    resolved: _Render_Bundle_Encoder_Descriptor_Impl,
    loc := #caller_location,
) -> Render_Bundle_Encoder {
    device_impl := vk_device_get_impl(device, loc)

    multiview_mask := descriptor.multiview

    encoder_impl, encoder_handle := add_impl(
        &device_impl.render_bundle_encoders,
        VK_Render_Bundle_Encoder_Impl {
            device       = device,
            is_encoding  = true,
            failed       = !resolved.valid,
            sample_count = resolved.sample_count,
        },
    )
    // Cap target state to the WebGPU attachment limit and record multiview.
    encoder_impl.color_count = min(u32(len(descriptor.color_formats)), u32(MAX_COLOR_ATTACHMENTS))
    encoder_impl.multiview_mask = multiview_mask
    // Invalid targets keep the encoder in the failed state; valid targets copy
    // their formats and optional depth/stencil state for pipeline checks.
    if resolved.valid {
        for format, i in descriptor.color_formats[:encoder_impl.color_count] {
            encoder_impl.color_formats[i] = format
        }
        if descriptor.depth_stencil != nil {
            encoder_impl.depth_stencil = descriptor.depth_stencil^
            encoder_impl.has_depth_stencil = true
        }
    }
    // Initialize the replay stream and usage scope with the device allocator.
    bundle_command_allocator_init(&encoder_impl.commands, device_impl.allocator)
    render_bundle_scope_init(&encoder_impl.scope, device_impl.allocator)
    encoder_impl.immediate_data.allocator = device_impl.allocator
    // No pre-reserve: `set_immediates` grows to the high-water mark on first
    // use, so a bundle that never uses push constants allocates nothing here
    // instead of paying a fixed 4 KiB per bundle.
    encoder_impl.pipelines.allocator = device_impl.allocator
    encoder_impl.bind_groups.allocator = device_impl.allocator
    encoder_impl.buffers.allocator = device_impl.allocator

    // Store the descriptor label under the encoder handle.
    vk_label_set(
        &device_impl.labels,
        .Render_Bundle_Encoder,
        pack_handle(encoder_handle),
        descriptor.label,
    )

    return new_handle(Render_Bundle_Encoder, device, encoder_handle)
}

/*
Resolves a render bundle encoder handle to its Vulkan implementation.

Inputs:

- `render_bundle_encoder`: Encoder handle to look up in its device table.

Returns:

- Pointer to the live `VK_Render_Bundle_Encoder_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
vk_render_bundle_encoder_get_impl :: #force_inline proc "contextless" (
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> ^VK_Render_Bundle_Encoder_Impl {
    // Resolve through the owning device's render bundle encoder table.
    device_impl := vk_device_get_impl(render_bundle_encoder.device, loc)
    return get_handle_impl(&device_impl.render_bundle_encoders, render_bundle_encoder.handle, loc)
}

/*
Returns the generic `_Render_Bundle_Encoder_Impl` portion of an encoder.

Inputs:

- `render_bundle_encoder`: Encoder handle to resolve.

Returns:

- Pointer to the shared encoder header.

Note:

- Panics through `vk_render_bundle_encoder_get_impl` when the handle is invalid.
*/
@(require_results)
vk_render_bundle_encoder_get_internal_impl :: #force_inline proc "contextless" (
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> ^_Render_Bundle_Encoder_Impl {
    // The shared header is embedded in the Vulkan encoder implementation.
    return vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
}

/*
Re-points recorded immediate and offset slices after storage growth moves the
backing allocation.

Inputs:

- `impl`: Encoder whose recorded commands are rebased.
- `old_base`: Previous base address of `impl.immediate_data`.
- `new_base`: New base address after reallocation.

Note:

- Both dynamic-offset slices and immediate bytes live in `immediate_data`, so
  the bundle's existing release path frees them together.
- The command iterator is reset on entry and exit so replay and validation see
  the full stream again.
- Private file helper.
*/
@(private = "file")
vk_render_bundle_encoder_rebase_storage :: proc(
    impl: ^VK_Render_Bundle_Encoder_Impl,
    old_base: rawptr,
    new_base: rawptr,
) {
    // Walk the full replay stream and re-point slices into the new storage.
    bundle_command_allocator_iterator_reset(&impl.commands)
    defer bundle_command_allocator_iterator_reset(&impl.commands)
    for curr in array_iterate_by_ptr(&impl.commands.iterator) {
        #partial switch &cmd in curr {
        case Bundle_Set_Bind_Group_Cmd:
            if len(cmd.dynamic_offsets) > 0 {
                offset := int(uintptr(raw_data(cmd.dynamic_offsets)) - uintptr(old_base))
                base := cast([^]u32)new_base
                first := offset / size_of(u32)
                cmd.dynamic_offsets = base[first:first + len(cmd.dynamic_offsets)]
            }
        case Bundle_Set_Immediates_Cmd:
            if len(cmd.data) > 0 {
                offset := int(uintptr(raw_data(cmd.data)) - uintptr(old_base))
                base := cast([^]u8)new_base
                cmd.data = base[offset:offset + len(cmd.data)]
            }
        }
    }
}

/*
Ensures the encoder's shared byte storage can hold `needed` bytes.

Inputs:

- `impl`: Encoder whose immediate-data storage is grown.
- `needed`: Required capacity in bytes.

Note:

- Returns without allocating when current capacity is sufficient.
- Growth doubles capacity (minimum 64 bytes), copies existing bytes and rebases
  recorded slices before freeing the old allocation.
- Private file helper.
*/
@(private = "file")
vk_render_bundle_encoder_storage_reserve :: proc(
    impl: ^VK_Render_Bundle_Encoder_Impl,
    needed: int,
) {
    // Existing capacity is enough; no relocation or rebasing is needed.
    if needed <= cap(impl.immediate_data) {
        return
    }
    old_base := raw_data(impl.immediate_data)
    old_len := len(impl.immediate_data)
    new_cap := max(needed, max(64, cap(impl.immediate_data) * 2))
    new_data := make([dynamic]u8, old_len, new_cap, impl.immediate_data.allocator)
    // Copy existing bytes and re-point recorded slices when the buffer moves.
    if old_len > 0 {
        copy(new_data[:], impl.immediate_data[:])
        vk_render_bundle_encoder_rebase_storage(impl, old_base, raw_data(new_data))
    }
    delete(impl.immediate_data)
    impl.immediate_data = new_data
}

/*
Copies `offsets` into the encoder's shared storage and returns the owned slice.

Inputs:

- `impl`: Encoder whose storage receives the offsets.
- `offsets`: Dynamic offset values to copy.

Returns:

- A slice into `impl.immediate_data` holding the copied offsets, or `nil` when
  `offsets` is empty.

Note:

- Pads storage to a 4-byte boundary before appending.
- The returned slice is invalidated by later storage growth; recorded commands
  are rebased when growth happens.
- Private file helper.
*/
@(private = "file")
vk_render_bundle_encoder_storage_append_offsets :: proc(
    impl: ^VK_Render_Bundle_Encoder_Impl,
    offsets: []u32,
) -> []u32 {
    if len(offsets) == 0 {
        return nil
    }
    // Align the new offset block to a u32 boundary before reserving.
    alignment := size_of(u32)
    padding := (alignment - len(impl.immediate_data) % alignment) % alignment
    needed := len(impl.immediate_data) + padding + len(offsets) * alignment
    vk_render_bundle_encoder_storage_reserve(impl, needed)
    for _ in 0 ..< padding {
        append(&impl.immediate_data, 0)
    }
    // Copy raw bytes, then return a typed slice into the shared storage.
    start := len(impl.immediate_data)
    src := cast([^]u8)raw_data(offsets)
    append(&impl.immediate_data, ..src[:len(offsets) * alignment])
    base := cast([^]u32)raw_data(impl.immediate_data)
    first := start / alignment
    return base[first:first + len(offsets)]
}

/*
Copies `size` bytes into the encoder's shared storage and returns the owned
slice.

Inputs:

- `impl`: Encoder whose storage receives the bytes.
- `data`: Source bytes; must be non-null when `size > 0`.
- `size`: Number of bytes to copy.

Returns:

- A slice into `impl.immediate_data` holding the copied bytes, or `nil` when
  `size == 0`.

Note:

- The returned slice is rebased into recorded commands when growth occurs.
- Private file helper.
*/
@(private = "file")
vk_render_bundle_encoder_storage_append_bytes :: proc(
    impl: ^VK_Render_Bundle_Encoder_Impl,
    data: rawptr,
    size: int,
) -> []u8 {
    if size == 0 {
        return nil
    }
    // Reserve first so the returned slice points into stable storage; later
    // growth rebases recorded commands.
    start := len(impl.immediate_data)
    vk_render_bundle_encoder_storage_reserve(impl, start + size)
    source := cast([^]u8)data
    append(&impl.immediate_data, ..source[:size])
    return impl.immediate_data[start:start + size]
}

/*
Records a non-indexed draw command in the bundle.

Inputs:

- `render_bundle_encoder`: Open encoder receiving the command.
- `vertex_count`: Number of vertices to draw.
- `instance_count`: Number of instances to draw.
- `first_vertex`: First vertex index.
- `first_instance`: First instance index.

Note:

- Failed encoders ignore the call; finished encoders report a validation error.
- Draw state is validated against recorded bindings and the active pipeline
  when the bundle is finished.
*/
vk_render_bundle_encoder_draw :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }

    // Draw state is validated once when the bundle is finished.
    cmd := bundle_command_allocate(&impl.commands, Bundle_Draw_Cmd, loc)
    cmd.vertex_count = vertex_count
    cmd.instance_count = instance_count
    cmd.first_vertex = first_vertex
    cmd.first_instance = first_instance
}

/*
Records an indexed draw command in the bundle.

Inputs:

- `render_bundle_encoder`: Open encoder receiving the command.
- `index_count`: Number of indices to draw.
- `instance_count`: Number of instances to draw.
- `first_index`: First index offset.
- `base_vertex`: Signed vertex offset added to each index.
- `first_instance`: First instance index.

Note:

- Validates triangle-strip index state and, when an index buffer is bound, the
  requested index range before recording.
- Full draw state is validated once when the bundle is finished.
*/
vk_render_bundle_encoder_draw_indexed :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }
    if !vk_bundle_strip_index_ok(impl, loc) {
        return
    }
    // Validate the index range now when an index buffer is bound.
    if impl.has_index_buffer {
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
    }

    cmd := bundle_command_allocate(&impl.commands, Bundle_Draw_Indexed_Cmd, loc)
    cmd.index_count = index_count
    cmd.instance_count = instance_count
    cmd.first_index = first_index
    cmd.base_vertex = base_vertex
    cmd.first_instance = first_instance
}

/*
Checks triangle-strip index state for the encoder's active pipeline.

Inputs:

- `impl`: Encoder whose active pipeline and index state are checked.

Returns:

- `true` when there is no active pipeline or index buffer, or when the strip
  index state is valid.
- `false` when index state is incompatible and a validation error was reported.

Note:

- Used before recording indexed indirect draws so invalid strip state is caught
  during recording rather than at bundle finish.
*/
vk_bundle_strip_index_ok :: proc(
    impl: ^VK_Render_Bundle_Encoder_Impl,
    loc := #caller_location,
) -> bool {
    // Nothing to validate until both a pipeline and index buffer exist.
    if impl.active_pipeline == {} || !impl.has_index_buffer {
        return true
    }
    pipeline_impl := vk_render_pipeline_get_impl(impl.active_pipeline, loc)
    return _render_pass_strip_index_validate(
        impl.device,
        &pipeline_impl.base,
        impl.has_index_buffer,
        impl.index_format,
        loc,
    )
}

/*
Records an indexed indirect draw command in the bundle.

Inputs:

- `render_bundle_encoder`: Open encoder receiving the command.
- `indirect_buffer`: Buffer holding a `DrawIndexedIndirect` argument block.
- `indirect_offset`: Byte offset of the argument block in the buffer.

Note:

- Validates triangle-strip index state and the 20-byte indirect binding before
  recording.
- Retains the indirect buffer and adds `.Indirect` to the bundle usage scope.
- The draw is replayed without re-validation of its pipeline state.
*/
vk_render_bundle_encoder_draw_indexed_indirect :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }

    device_impl := vk_device_get_impl(impl.device, loc)
    if !vk_bundle_strip_index_ok(impl, loc) {
        return
    }
    // The indexed indirect argument block is 20 bytes.
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        indirect_buffer,
        indirect_offset,
        20,
        loc,
    ) {
        return
    }

    // Record the command, retain the buffer and fold its indirect usage in.
    cmd := bundle_command_allocate(&impl.commands, Bundle_Draw_Indirect_Cmd, loc)
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.family = .Draw_Indexed
    append(&impl.buffers, indirect_buffer)
    vk_buffer_add_ref(indirect_buffer, loc)
    vk_render_bundle_encoder_note_indirect(impl, indirect_buffer, loc)
}

/*
Records a non-indexed indirect draw command in the bundle.

Inputs:

- `render_bundle_encoder`: Open encoder receiving the command.
- `indirect_buffer`: Buffer holding a `DrawIndirect` argument block.
- `indirect_offset`: Byte offset of the argument block in the buffer.

Note:

- Validates the 16-byte indirect binding before recording.
- Retains the indirect buffer and adds `.Indirect` to the bundle usage scope.
*/
vk_render_bundle_encoder_draw_indirect :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }

    device_impl := vk_device_get_impl(impl.device, loc)
    // The non-indexed indirect argument block is 16 bytes.
    if !vk_indirect_binding_validate(
        impl.device,
        device_impl,
        indirect_buffer,
        indirect_offset,
        16,
        loc,
    ) {
        return
    }

    // Record the command, retain the buffer and fold its indirect usage in.
    cmd := bundle_command_allocate(&impl.commands, Bundle_Draw_Indirect_Cmd, loc)
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.family = .Draw
    append(&impl.buffers, indirect_buffer)
    vk_buffer_add_ref(indirect_buffer, loc)
    vk_render_bundle_encoder_note_indirect(impl, indirect_buffer, loc)
}

/*
Adds an indirect draw buffer to the bundle's usage scope.

Inputs:

- `impl`: Encoder whose usage scope receives the buffer.
- `buffer`: Indirect argument buffer read by the draw command.

Note:

- A conflict with earlier usage reports a validation error and marks the encoder
  failed.
- Internal helper used by the indirect draw paths.
*/
vk_render_bundle_encoder_note_indirect :: proc(
    impl: ^VK_Render_Bundle_Encoder_Impl,
    buffer: Buffer,
    loc := #caller_location,
) {
    buffer_impl := vk_buffer_get_impl(buffer, loc)
    conflict: Usage_Conflict
    // A conflict poisons the encoder; no bundle can be produced from it.
    if !usage_scope_add_buffer(
        &impl.scope,
        buffer_impl.tracker_index,
        buffer,
        {.Indirect},
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer usages in a render bundle",
            loc,
        )
        impl.failed = true
    }
}

/*
Checks the pipeline, bind group and draw-slot state a draw runs under.

Inputs:

- `device`: Device used to report validation errors.
- `active_pipeline`: Pipeline bound when the draw was recorded.
- `pipeline_impl`: Implementation of `active_pipeline`, or `nil`.
- `layout_impl`: Pipeline layout implementation, or `nil`.
- `slots`: Bind group slots recorded so far.
- `vertex_bound`: Which vertex buffer slots are bound.
- `index_format`: Format of the bound index buffer, when present.
- `has_index_buffer`: Whether an index buffer is bound.
- `indexed`: Whether the draw is indexed.
- `require_index`: Whether an index buffer is required for this draw.
- `mesh_error`: Error message used when the pipeline is a mesh pipeline.

Returns:

- `true` when the draw state is valid; `false` after reporting the first
  validation error.

Note:

- Rejects an empty pipeline and mesh pipelines, validates bind groups and
  delegates draw-slot requirements to `_render_pass_draw_slots_validate`.
- Private file helper.
*/
@(private = "file")
@(require_results)
vk_render_bundle_draw_state_ready :: proc(
    device: Device,
    active_pipeline: Render_Pipeline,
    pipeline_impl: ^VK_Render_Pipeline_Impl,
    layout_impl: ^VK_Pipeline_Layout_Impl,
    slots: ^[MAX_BIND_GROUPS]VK_Bind_Group_Slot,
    vertex_bound: ^[MAX_VERTEX_BUFFERS]bool,
    slot_limit_exceeded: bool,
    index_format: Index_Format,
    has_index_buffer: bool,
    indexed: bool,
    require_index: bool,
    mesh_error: string,
    loc := #caller_location,
) -> bool {
    // Draws require a non-mesh pipeline and compatible bind group slots.
    if active_pipeline == {} || pipeline_impl == nil {
        gpu_report_validation_error(device, "No render pipeline bound", loc)
        return false
    }
    if pipeline_impl.is_mesh {
        gpu_report_validation_error(device, mesh_error, loc)
        return false
    }
    if !vk_pipeline_bind_groups_validate(
        device,
        pipeline_impl.layout,
        layout_impl,
        slots[:],
        loc,
    ) {
        return false
    }
    // Verify required vertex slots and indexed state for this draw family.
    return _render_pass_draw_slots_validate(
        device,
        &pipeline_impl.base,
        vertex_bound[:],
        slot_limit_exceeded,
        has_index_buffer,
        index_format,
        indexed,
        require_index,
        loc,
    )
}

/*
Checks vertex ranges against the bundle's recorded per-slot binding sizes.

Inputs:

- `device`: Device used to report validation errors.
- `pipeline_impl`: Pipeline whose vertex bindings are checked.
- `vertex_sizes`: Recorded byte sizes for each vertex buffer slot.
- `first_vertex`: First vertex index or zero for indexed draws.
- `vertex_count`: Vertex count or zero for indexed draws.
- `first_instance`: First instance index.
- `instance_count`: Instance count.
- `check_vertex`: Whether to validate the vertex range as well as instances.
- `loc`: Caller location forwarded to the shared validator.

Returns:

- `true` when every required vertex range fits its recording buffer size.
- `false` after reporting a validation error.

Note:

- Forwards to `_render_pass_vertex_ranges_validate` so passes and bundles share
  the same range rules.
- Private file helper.
*/
@(private = "file")
@(require_results)
vk_render_bundle_vertex_ranges_ok :: proc(
    device: Device,
    pipeline_impl: ^VK_Render_Pipeline_Impl,
    vertex_sizes: ^[MAX_VERTEX_BUFFERS]u64,
    first_vertex, vertex_count, first_instance, instance_count: u32,
    check_vertex: bool,
    loc := #caller_location,
) -> bool {
    // Share the pass range rules with the bundle path.
    return _render_pass_vertex_ranges_validate(
        device,
        &pipeline_impl.base,
        vertex_sizes[:],
        first_vertex,
        vertex_count,
        first_instance,
        instance_count,
        check_vertex,
        loc,
    )
}

/*
Walks the finished command stream and validates every draw's state.

Inputs:

- `device`: Device used to report validation errors.
- `commands`: Recorded command allocator to inspect.

Returns:

- `true` when every recorded draw has a valid pipeline, bind groups, vertex
  buffers and index state.
- `false` when any draw fails validation.

Note:

- Tracks the pipeline, bind group slots, vertex bindings and index buffer across
  the stream, then calls `vk_render_bundle_draw_state_ready` and the range
  validators for each draw command.
- The iterator is rewound on entry and exit so replay sees the whole stream.
- Private file helper.
*/
@(private = "file")
@(require_results)
vk_render_bundle_validate_draw_state :: proc(
    device: Device,
    commands: ^Bundle_Command_Allocator,
    loc := #caller_location,
) -> bool {
    slots: [MAX_BIND_GROUPS]VK_Bind_Group_Slot
    vertex_bound: [MAX_VERTEX_BUFFERS]bool
    vertex_sizes: [MAX_VERTEX_BUFFERS]u64
    bind_group_assigned_mask: u32
    vertex_bound_mask: u32
    slot_limit_exceeded: bool
    active_pipeline: Render_Pipeline
    pipeline_impl: ^VK_Render_Pipeline_Impl
    layout_impl: ^VK_Pipeline_Layout_Impl
    index_format: Index_Format
    has_index_buffer: bool
    index_buffer_size: u64
    valid := true

    // Rewind the stream so replay sees every command again after validation.
    bundle_command_allocator_iterator_reset(commands)
    defer bundle_command_allocator_iterator_reset(commands)

    // Track pipeline, bind group, vertex and index state across the stream.
    for curr in array_iterate_by_ptr(&commands.iterator) {
        #partial switch &cmd in curr {
        case Bundle_Set_Pipeline_Cmd:
            active_pipeline = cmd.pipeline
            pipeline_impl = cmd.pipeline_impl
            layout_impl = cmd.layout_impl
        case Bundle_Set_Bind_Group_Cmd:
            if cmd.index < MAX_BIND_GROUPS {
                if cmd.bind_group == {} {
                    slots[cmd.index] = {}
                    new_mask := bind_group_assigned_mask &~ (u32(1) << cmd.index)
                    if new_mask != bind_group_assigned_mask {
                        bind_group_assigned_mask = new_mask
                        slot_limit_exceeded =
                            _render_pass_bind_groups_plus_vertex_buffers_exceeded(
                                device,
                                _render_pass_slot_mask_space_used(bind_group_assigned_mask),
                                _render_pass_slot_mask_space_used(vertex_bound_mask),
                            )
                    }
                } else {
                    slots[cmd.index] = VK_Bind_Group_Slot {
                        group      = cmd.bind_group,
                        group_impl = cmd.group_impl,
                        assigned   = true,
                    }
                    new_mask := bind_group_assigned_mask | (u32(1) << cmd.index)
                    if new_mask != bind_group_assigned_mask {
                        bind_group_assigned_mask = new_mask
                        slot_limit_exceeded =
                            _render_pass_bind_groups_plus_vertex_buffers_exceeded(
                                device,
                                _render_pass_slot_mask_space_used(bind_group_assigned_mask),
                                _render_pass_slot_mask_space_used(vertex_bound_mask),
                            )
                    }
                }
            }
        case Bundle_Set_Vertex_Buffer_Cmd:
            if cmd.slot < MAX_VERTEX_BUFFERS {
                vertex_bound[cmd.slot] = true
                vertex_sizes[cmd.slot] = cmd.size
                new_mask := vertex_bound_mask | (u32(1) << cmd.slot)
                if new_mask != vertex_bound_mask {
                    vertex_bound_mask = new_mask
                    slot_limit_exceeded =
                        _render_pass_bind_groups_plus_vertex_buffers_exceeded(
                            device,
                            _render_pass_slot_mask_space_used(bind_group_assigned_mask),
                            _render_pass_slot_mask_space_used(vertex_bound_mask),
                        )
                }
            }
        case Bundle_Set_Index_Buffer_Cmd:
            has_index_buffer = true
            index_format = cmd.index_format
            index_buffer_size = cmd.size
        case Bundle_Draw_Cmd:
            cmd_loc := bundle_command_location(commands, cmd.loc)
            if !vk_render_bundle_draw_state_ready(
                device,
                active_pipeline,
                pipeline_impl,
                layout_impl,
                &slots,
                &vertex_bound,
                slot_limit_exceeded,
                index_format,
                has_index_buffer,
                false,
                false,
                "draw requires a non-mesh render pipeline",
                cmd_loc,
            ) {
                valid = false
                continue
            }
            if !vk_render_bundle_vertex_ranges_ok(
                device,
                pipeline_impl,
                &vertex_sizes,
                cmd.first_vertex,
                cmd.vertex_count,
                cmd.first_instance,
                cmd.instance_count,
                true,
                cmd_loc,
            ) {
                valid = false
            }
        case Bundle_Draw_Indexed_Cmd:
            cmd_loc := bundle_command_location(commands, cmd.loc)
            if !vk_render_bundle_draw_state_ready(
                device,
                active_pipeline,
                pipeline_impl,
                layout_impl,
                &slots,
                &vertex_bound,
                slot_limit_exceeded,
                index_format,
                has_index_buffer,
                true,
                true,
                "draw_indexed requires a non-mesh render pipeline",
                cmd_loc,
            ) {
                valid = false
                continue
            }
            if !vk_render_bundle_vertex_ranges_ok(
                device,
                pipeline_impl,
                &vertex_sizes,
                0,
                0,
                cmd.first_instance,
                cmd.instance_count,
                false,
                cmd_loc,
            ) {
                valid = false
                continue
            }
            if !_render_pass_index_range_validate(
                device,
                index_format,
                index_buffer_size,
                cmd.index_count,
                cmd.first_index,
                cmd_loc,
            ) {
                valid = false
            }
        case Bundle_Draw_Indirect_Cmd:
            cmd_loc := bundle_command_location(commands, cmd.loc)
            if cmd.family == .Draw_Indexed {
                if !vk_render_bundle_draw_state_ready(
                    device,
                    active_pipeline,
                    pipeline_impl,
                    layout_impl,
                    &slots,
                    &vertex_bound,
                    slot_limit_exceeded,
                    index_format,
                    has_index_buffer,
                    true,
                    false,
                    "draw_indexed_indirect requires a non-mesh render pipeline",
                    cmd_loc,
                ) {
                    valid = false
                }
            } else if cmd.family == .Draw {
                if !vk_render_bundle_draw_state_ready(
                    device,
                    active_pipeline,
                    pipeline_impl,
                    layout_impl,
                    &slots,
                    &vertex_bound,
                    slot_limit_exceeded,
                    index_format,
                    has_index_buffer,
                    false,
                    false,
                    "draw_indirect requires a non-mesh render pipeline",
                    cmd_loc,
                ) {
                    valid = false
                }
            }
        }
    }
    return valid
}

/*
Finishes the encoder and produces an immutable render bundle.

Inputs:

- `render_bundle_encoder`: Encoder to finish.
- `descriptor`: Bundle descriptor supplying the label.

Returns:

- The new `Render_Bundle` handle, or `{}` when the encoder failed or is no
  longer encoding.

Note:

- Unpopped debug groups report a validation error and reset the depth before
  finishing.
- The encoder's command stream, immediate storage, retained resources and usage
  scope move into the bundle; the encoder fields are cleared.
- Draw state is validated once over the finished stream and stored in
  `bind_groups_valid` so replay does not re-walk commands every frame.
*/
vk_render_bundle_encoder_finish :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    descriptor: Render_Bundle_Descriptor,
    loc := #caller_location,
) -> Render_Bundle {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    // A failed encoder or an already-finished encoder cannot produce a bundle.
    if impl.failed {
        return {}
    }
    if !impl.is_encoding {
        gpu_report_validation_error(
            impl.device,
            "finishing a render bundle encoder that is not encoding",
            loc,
        )
        return {}
    }

    // Unpopped debug groups are reported and reset before the bundle is built.
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the bundle ended",
            loc,
        )
        impl.debug_group_depth = 0
    }

    // Mark the encoder finished before transferring its state.
    impl.is_encoding = false
    device_impl := vk_device_get_impl(impl.device, loc)

    // The encoder is consumed by finishing: its command list and its usage tally
    // become the bundle's, so no copy and no per-command refs.
    bundle_impl, bundle_handle := add_impl(&device_impl.render_bundles, VK_Render_Bundle_Impl {
            device            = impl.device,
            commands          = impl.commands,
            immediate_data    = impl.immediate_data,
            color_formats     = impl.color_formats,
            color_count       = impl.color_count,
            depth_stencil     = impl.depth_stencil,
            has_depth_stencil = impl.has_depth_stencil,
            sample_count      = impl.sample_count,
            multiview_mask    = impl.multiview_mask,
            pipelines         = impl.pipelines,
            bind_groups       = impl.bind_groups,
            buffers           = impl.buffers,
            scope             = impl.scope,
        })
    impl.commands = {}
    impl.immediate_data = {}
    impl.pipelines = nil
    impl.bind_groups = nil
    impl.buffers = nil
    impl.scope = {}

    // The command list and its pipelines/groups are immutable from here, so the
    // verdict holds for the bundle's life; `execute_bundles` reads the flag
    // instead of walking thousands of commands per frame.
    bundle_impl.bind_groups_valid = vk_render_bundle_validate_draw_state(
        impl.device,
        &bundle_impl.commands,
        loc,
    )

    vk_label_set(&device_impl.labels, .Render_Bundle, pack_handle(bundle_handle), descriptor.label)

    return new_handle(Render_Bundle, impl.device, bundle_handle)
}

/*
Validates an insert-debug-marker call on an open encoder.

Inputs:

- `render_bundle_encoder`: Encoder receiving the marker.
- `marker_label`: Marker label requested by the caller.

Note:

- Debug markers are accepted but not emitted by this backend; finished encoders
  report a validation error.
*/
vk_render_bundle_encoder_insert_debug_marker :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    // Markers are not emitted, but calling after finish is still an error.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
    }
}

/*
Pops one debug group from the encoder's stack.

Inputs:

- `render_bundle_encoder`: Encoder whose debug group stack is popped.

Note:

- Debug groups are tracked for finish-time validation and are not emitted.
- Popping an empty stack reports a validation error.
*/
vk_render_bundle_encoder_pop_debug_group :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        return
    }
    // Pop one tracked debug group.
    impl.debug_group_depth -= 1
}

/*
Pushes one debug group onto the encoder's stack.

Inputs:

- `render_bundle_encoder`: Encoder receiving the debug group.
- `group_label`: Label requested for the debug group.

Note:

- Only increments the tracked nesting depth; no Vulkan debug marker is emitted.
*/
vk_render_bundle_encoder_push_debug_group :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }
    // Track nesting so finish can reject an unpopped stack.
    impl.debug_group_depth += 1
}

/*
Assigns a bind group slot in the bundle command stream.

Inputs:

- `render_bundle_encoder`: Open encoder receiving the binding.
- `group_index`: Bind group slot index.
- `group`: Bind group to bind, or `{}` to clear the slot.
- `dynamic_offsets`: Caller dynamic offsets to copy into bundle storage.

Note:

- Dynamic offsets are validated before recording and copied into shared
  immediate storage.
- A non-empty group is retained and its usage is merged into the bundle scope;
  a usage conflict reports an error and marks the encoder failed.
- An empty group clears the slot without adding usage or a resource reference.
*/
vk_render_bundle_encoder_set_bind_group :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }

    device_impl := vk_device_get_impl(impl.device, loc)
    // Validate the slot index, group handle and dynamic offset count.
    bind_group_impl, offsets_ok := vk_bind_group_offsets_validate(
        impl.device,
        device_impl,
        group,
        group_index,
        dynamic_offsets,
        loc,
    )
    if !offsets_ok {
        return
    }

    cmd := bundle_command_allocate(&impl.commands, Bundle_Set_Bind_Group_Cmd, loc)
    cmd.index = group_index
    cmd.dynamic_offsets = nil
    // Copy offsets only for a non-empty binding so storage stays untouched for clears.
    if group != {} {
        cmd.dynamic_offsets = vk_render_bundle_encoder_storage_append_offsets(
            impl,
            dynamic_offsets,
        )
    }
    cmd.bind_group = group
    if group != {} {
        // Retain the group and fold its usage into the bundle transcript.
        append(&impl.bind_groups, group)
        vk_bind_group_add_ref(group, loc)

        // Fold this group's resources into the bundle's usage tally. Conflicts are
        // reported here, at record time, so executing the bundle never has to
        // re-check them.
        cmd.group_impl = bind_group_impl
        conflict: Usage_Conflict
        if !render_bundle_scope_merge_bind_group(&impl.scope, &bind_group_impl.used, &conflict) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages in a render bundle",
                loc,
            )
            impl.failed = true
            return
        }
    }
}

/*
Records an immediate-data push in the bundle command stream.

Inputs:

- `render_bundle_encoder`: Open encoder receiving the command.
- `offset`: Byte offset inside the active pipeline layout's immediate range.
- `data`: Pointer to source bytes.
- `size`: Number of bytes to copy.

Note:

- Requires an active pipeline with a non-empty layout.
- Offset and size must be 4-byte aligned, the range must fit the layout's
  immediate size, and `data` must be non-null when `size > 0`.
- Bytes are copied into shared storage that is rebased when it grows.
*/
vk_render_bundle_encoder_set_immediates :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }
    // Immediates require an active pipeline with a non-empty layout.
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        return
    }
    pipeline_impl := vk_render_pipeline_get_impl(impl.active_pipeline, loc)
    if pipeline_impl.layout == {} {
        gpu_report_validation_error(
            impl.device,
            "render pipeline has no pipeline layout",
            loc,
        )
        return
    }
    layout_impl := vk_pipeline_layout_get_impl(pipeline_impl.layout, loc)
    // Vulkan requires 4-byte alignment and the range must fit the layout.
    if offset % IMMEDIATE_DATA_ALIGNMENT != 0 || size % IMMEDIATE_DATA_ALIGNMENT != 0 {
        gpu_report_validation_error(impl.device, "immediate data must be 4-byte aligned", loc)
        return
    }
    if u64(offset) + u64(size) > u64(layout_impl.immediate_size) {
        gpu_report_validation_error(
            impl.device,
            "immediate data exceeds the pipeline layout size",
            loc,
        )
        return
    }
    if size > 0 && data == nil {
        gpu_report_validation_error(impl.device, "immediate data is null", loc)
        return
    }

    // Store a copied slice into storage owned by the encoder/bundle; growth
    // relocates earlier recorded slices to keep them valid until replay.
    cmd := bundle_command_allocate(&impl.commands, Bundle_Set_Immediates_Cmd, loc)
    cmd.offset = offset
    cmd.data = vk_render_bundle_encoder_storage_append_bytes(impl, data, int(size))
}

/*
Records the bundle's index buffer binding.

Inputs:

- `render_bundle_encoder`: Open encoder receiving the binding.
- `buffer`: Index buffer handle.
- `format`: Index element format.
- `offset`: Byte offset into the buffer.
- `size`: Requested range size in bytes.

Note:

- Validates the binding and stores the resolved effective size so replay does
  not re-derive `WHOLE_SIZE`.
- Retains the buffer and merges `.Index` into the bundle usage scope; a usage
  conflict reports an error and marks the encoder failed.
*/
vk_render_bundle_encoder_set_index_buffer :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }

    device_impl := vk_device_get_impl(impl.device, loc)
    // Validate the binding and resolve any WHOLE_SIZE range once.
    effective_size, valid := vk_index_binding_validate(
        impl.device,
        device_impl,
        buffer,
        format,
        offset,
        size,
        loc,
    )
    if !valid {
        return
    }
    impl.index_format = format
    impl.has_index_buffer = true
    impl.index_buffer_size = effective_size

    cmd := bundle_command_allocate(&impl.commands, Bundle_Set_Index_Buffer_Cmd, loc)
    cmd.buffer = buffer
    cmd.index_format = format
    cmd.offset = offset
    // Store the validated size: replay does not re-run the validation, so it
    // must not have to re-derive `WHOLE_SIZE` either.
    cmd.size = effective_size
    // Retain the index buffer and fold its read usage into the bundle scope.
    append(&impl.buffers, buffer)
    vk_buffer_add_ref(buffer, loc)

    buffer_impl := vk_buffer_get_impl(buffer, loc)
    cmd.buffer_impl = buffer_impl
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(
        &impl.scope,
        buffer_impl.tracker_index,
        buffer,
        {.Index},
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer usages in a render bundle",
            loc,
        )
        impl.failed = true
    }
}

/*
Returns the encoder's debug label.

Inputs:

- `render_bundle_encoder`: Encoder whose label is queried.

Returns:

- The stored label string from the device label store.
*/
vk_render_bundle_encoder_get_label :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> string {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Labels live in the device label store keyed by the encoder handle.
    return vk_label_get(&device_impl.labels, .Render_Bundle_Encoder, pack_handle(impl.handle))
}

/*
Replaces the encoder's debug label.

Inputs:

- `render_bundle_encoder`: Encoder whose label is updated.
- `label`: New label text.

Note:

- The encoder is a recorded command list and has no Vulkan object name to
  update, so only the device label store changes.
*/
vk_render_bundle_encoder_set_label :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    label: string,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // A bundle encoder is a recorded command list; it has no Vulkan object to name.
    vk_label_set(&device_impl.labels, .Render_Bundle_Encoder, pack_handle(impl.handle), label)
}

/*
Records a render pipeline binding in the bundle command stream.

Inputs:

- `render_bundle_encoder`: Open encoder receiving the pipeline.
- `pipeline`: Live render pipeline to bind.

Note:

- Rejects stale handles, pipelines from another device, and pipelines whose
  multiview mask, sample count, color targets or depth/stencil compatibility
  do not match the encoder's resolved targets.
- Caches the pipeline layout implementation on the command and retains the
  pipeline for the bundle lifetime.
*/
vk_render_bundle_encoder_set_pipeline :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }

    device_impl := vk_device_get_impl(impl.device, loc)
    // Probe the pipeline table before resolving so stale handles are rejected
    // without panicking.
    if !dhm_is_valid(
        &device_impl.render_pipelines,
        unpack_handle(VK_Render_Pipeline_Handle, pipeline.handle),
    ) {
        gpu_report_validation_error(impl.device, "set pipeline is not a live render pipeline", loc)
        return
    }
    pipeline_impl := vk_render_pipeline_get_impl(pipeline, loc)
    if pipeline_impl.device != impl.device {
        gpu_report_validation_error(impl.device, "set pipeline belongs to another device", loc)
        return
    }
    // The pipeline must target the same attachments and sample count as the
    // encoder's resolved render targets.
    if pipeline_impl.multiview_mask != impl.multiview_mask {
        gpu_report_validation_error(
            impl.device,
            "pipeline multiview mask does not match the render bundle",
            loc,
        )
        return
    }
    if pipeline_impl.sample_count != impl.sample_count ||
       pipeline_impl.color_count != impl.color_count {
        gpu_report_validation_error(
            impl.device,
            "render pipeline targets are not compatible with the render bundle",
            loc,
        )
        return
    }
    for i in 0 ..< impl.color_count {
        if pipeline_impl.color_formats[i] != impl.color_formats[i] {
            gpu_report_validation_error(
                impl.device,
                "render pipeline targets are not compatible with the render bundle",
                loc,
            )
            return
        }
    }
    if pipeline_impl.has_depth_stencil != impl.has_depth_stencil {
        gpu_report_validation_error(
            impl.device,
            "render pipeline targets are not compatible with the render bundle",
            loc,
        )
        return
    }
    if impl.has_depth_stencil {
        if pipeline_impl.depth_format != impl.depth_stencil.depth_stencil_format {
            gpu_report_validation_error(
                impl.device,
                "render pipeline targets are not compatible with the render bundle",
                loc,
            )
            return
        }
        aspects := texture_format_aspects_from(impl.depth_stencil.depth_stencil_format)
        if (.Depth in aspects &&
               impl.depth_stencil.depth_read_only &&
               !pipeline_impl.depth_read_only) ||
           (.Stencil in aspects &&
                   impl.depth_stencil.stencil_read_only &&
                   !pipeline_impl.stencil_read_only) {
            gpu_report_validation_error(
                impl.device,
                "render pipeline targets are not compatible with the render bundle",
                loc,
            )
            return
        }
    }
    impl.active_pipeline = pipeline

    // Record the pipeline and retain it for the bundle lifetime.
    cmd := bundle_command_allocate(&impl.commands, Bundle_Set_Pipeline_Cmd, loc)
    cmd.pipeline = pipeline
    cmd.pipeline_impl = pipeline_impl
    cmd.layout_impl =
        pipeline_impl.layout != {} ? vk_pipeline_layout_get_impl(pipeline_impl.layout, loc) : nil
    append(&impl.pipelines, pipeline)
    vk_render_pipeline_add_ref(pipeline, loc)
}

/*
Records a vertex buffer binding in the bundle command stream.

Inputs:

- `render_bundle_encoder`: Open encoder receiving the binding.
- `slot`: Vertex buffer slot index.
- `buffer`: Vertex buffer handle.
- `offset`: Byte offset into the buffer.
- `size`: Requested range size in bytes.

Note:

- Validates the binding and stores the effective range size for replay.
- Retains the buffer and merges `.Vertex` into the bundle usage scope; a usage
  conflict reports an error and marks the encoder failed.
*/
vk_render_bundle_encoder_set_vertex_buffer :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    slot: u32,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if impl.failed {
        return
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return
    }

    device_impl := vk_device_get_impl(impl.device, loc)
    // Validate the slot and resolve any WHOLE_SIZE range once.
    effective_size, valid := vk_vertex_binding_validate(
        impl.device,
        device_impl,
        slot,
        buffer,
        offset,
        size,
        loc,
    )
    if !valid {
        return
    }

    cmd := bundle_command_allocate(&impl.commands, Bundle_Set_Vertex_Buffer_Cmd, loc)
    cmd.slot = slot
    cmd.buffer = buffer
    cmd.offset = offset
    cmd.size = effective_size
    // Retain the vertex buffer and fold its read usage into the bundle scope.
    append(&impl.buffers, buffer)
    vk_buffer_add_ref(buffer, loc)

    buffer_impl := vk_buffer_get_impl(buffer, loc)
    cmd.buffer_impl = buffer_impl
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(
        &impl.scope,
        buffer_impl.tracker_index,
        buffer,
        {.Vertex},
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer usages in a render bundle",
            loc,
        )
        impl.failed = true
    }
}

/*
Increments the encoder's reference count.

Inputs:

- `render_bundle_encoder`: Encoder to retain.

Note:

- Balance with `vk_render_bundle_encoder_release`.
*/
vk_render_bundle_encoder_add_ref :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    // Retain the encoder implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a render bundle encoder.

Inputs:

- `render_bundle_encoder`: Encoder handle whose reference is dropped.

Note:

- The last reference releases retained pipelines, bind groups and buffers,
  frees their arrays and the usage scope, removes the label and retires the
  device table entry.
- If the encoder was never finished, its command stream and immediate storage
  are destroyed here; a finished encoder has already transferred them to the
  bundle.
*/
vk_render_bundle_encoder_release :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    impl := vk_render_bundle_encoder_get_impl(render_bundle_encoder, loc)
    if release_ref(impl, loc) {
        device_impl := vk_device_get_impl(impl.device, loc)
        // Drop every retained resource reference before freeing the arrays.
        for pipeline in impl.pipelines {
            vk_render_pipeline_release(pipeline, loc)
        }
        for bind_group in impl.bind_groups {
            vk_bind_group_release(bind_group, loc)
        }
        for buffer in impl.buffers {
            vk_buffer_release(buffer, loc)
        }
        delete(impl.pipelines)
        delete(impl.bind_groups)
        delete(impl.buffers)
        // Freed only if this encoder was never finished; finishing hands the
        // scope to the bundle and clears it here.
        render_bundle_scope_free(&impl.scope)
        // An unfinished encoder still owns its replay stream and immediate bytes.
        if impl.is_encoding {
            bundle_command_allocator_destroy(&impl.commands, loc)
            delete(impl.immediate_data)
        }
        // Retire the label and device table entry last.
        vk_label_remove(&device_impl.labels, .Render_Bundle_Encoder, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.render_bundle_encoders, impl.handle)
    }
}
