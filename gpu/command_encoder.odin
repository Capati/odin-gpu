#+vet explicit-allocators
package gpu

// Core
import "base:runtime"

/*
Command encoder creation and pass/copy entry points.

A `Command_Encoder` records render passes, compute passes and transfer commands
into a `Command_Buffer`. Core validates descriptors and shared resource state
before backends record native commands.
*/

/*
Encodes a series of GPU operations.

A command encoder can record `Render_Pass`es, `Compute_Pass`es, and transfer
operations between driver-managed resources like `Buffer`s and `Texture`s.

When finished recording, call `command_encoder_finish` to obtain a
`Command_Buffer` which may be submitted for execution.

Corresponds to [WebGPU
`GPUCommandEncoder`](https://gpuweb.github.io/gpuweb/#command-encoder).
*/
Command_Encoder :: distinct Handle

/*
Describes a `Command_Encoder`.

For use with `device_create_command_encoder`.

Corresponds to [WebGPU `GPUCommandEncoderDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpucommandencoderdescriptor).
*/
Command_Encoder_Descriptor :: struct {
    // Debug label of this command encoder.
    label: string,
}

/*
View of a buffer which can be used to copy to/from a texture.

Corresponds to [WebGPU `GPUTexelCopyBufferInfo`](
https://gpuweb.github.io/gpuweb/#dictdef-gpuimagecopybuffer).
*/
Texel_Copy_Buffer_Info :: struct {
    // The buffer to be copied to/from.
    buffer: Buffer,
    // The layout of the texture data in this buffer.
    layout: Texel_Copy_Buffer_Layout,
}

/*
Default texel copy buffer info with no bound buffer.
*/
DEFAULT_TEXEL_COPY_BUFFER_INFO :: Texel_Copy_Buffer_Info {
    layout = DEFAULT_TEXEL_COPY_BUFFER_LAYOUT,
    buffer = {},
}

/*
View of a texture which can be used to copy to/from a buffer/texture.

Corresponds to [WebGPU `GPUTexelCopyTextureInfo`](
https://gpuweb.github.io/gpuweb/#dictdef-gpuimagecopytexture).
*/
Texel_Copy_Texture_Info :: struct {
    // The texture to be copied to/from.
    texture:   Texture,
    // The target mip level of the texture.
    mip_level: u32,
    // The base texel of the texture in the selected `mip_level`. Together with
    // the `copy_size` argument to copy functions, defines the sub-region of the
    // texture to copy.
    origin:    Origin_3D,
    // The copy aspect.
    aspect:    Texture_Aspect,
}

/*
Validates that a copy between two ranges of the same texture does not share a
subresource.

Each 3D mip level and each 1D mip level is a single subresource across all of
its slices; only 2D array layers can be disjoint.

Inputs:

- `device`: Device reporting an overlap error.
- `source`: Source texture subresource and origin.
- `destination`: Destination texture subresource and origin.
- `copy_size`: Extent copied by the operation.
- `dimension`: Texture dimension selecting the disjoint-layer rule.

Returns:

- `true` when the source and destination ranges do not overlap.
*/
@(private = "package")
_validate_copy_texture_to_texture_overlap :: proc(
    device: Device,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    dimension: Texture_Dimension,
    loc := #caller_location,
) -> bool {
    // Different textures, mip levels or disjoint aspects can never share a
    // subresource.
    if source.texture != destination.texture ||
       source.mip_level != destination.mip_level ||
       !texture_init_aspects_overlap(source.aspect, destination.aspect) {
        return true
    }

    // Only 2D array layers are individually addressable; non-overlapping
    // layer ranges are legal.
    if dimension == .D2 {
        src_z_end := u64(source.origin.z) + u64(copy_size.depth_or_array_layers)
        dst_z_end := u64(destination.origin.z) + u64(copy_size.depth_or_array_layers)
        if u64(source.origin.z) >= dst_z_end || u64(destination.origin.z) >= src_z_end {
            return true
        }
    }

    // Any remaining same-subresource copy is rejected.
    gpu_report_validation_error(
        device,
        "copy source and destination share a subresource of the same texture",
        loc,
    )
    return false
}

/*
Subresource range within an image.
*/
Image_Subresource_Range :: struct {
    // Aspect of the texture. Color textures must be `Texture_Aspect.All`.
    aspect:            Texture_Aspect,
    // Base mip level.
    base_mip_level:    u32,
    // Mip level count.
    //
    // A value of `0` includes the remaining mip levels, but at least one.
    // Otherwise, `base_mip_level + mip_level_count` must be less than or equal
    // to the underlying texture mip count.
    mip_level_count:   u32,
    // Base array layer.
    base_array_layer:  u32,
    // Layer count.
    //
    // A value of `0` includes the remaining array layers, but at least one.
    // Otherwise, `base_array_layer + array_layer_count` must be less than or
    // equal to the underlying array layer count.
    array_layer_count: u32,
}

/*
Creates a command encoder.

Inputs:

- `device`: Device that will own the encoder.
- `descriptor`: Optional descriptor supplying the encoder label.

Returns:

- The new `Command_Encoder`, or `{}` if the backend cannot create one.
*/
device_create_command_encoder :: proc(
    device: Device,
    descriptor: Command_Encoder_Descriptor = {},
    loc := #caller_location,
) -> Command_Encoder {
    api := _device_get_device_api_impl(device, loc)
    // Backend allocation creates the native encoder and any parent reference.
    return api.create_command_encoder(device, descriptor, loc)
}

/*
Clears every texel in `range` to zero.

Inputs:

- `command_encoder`: Encoder receiving the clear command.
- `texture`: Texture whose subresource range is cleared.
- `range`: Subresource range to clear.

Note:

- Unlike `command_encoder_clear_buffer`, the texture does not need the
  `Copy_Dst` usage. The subresource range must be in bounds.
*/
command_encoder_clear_texture :: proc(
    command_encoder: Command_Encoder,
    texture: Texture,
    range: Image_Subresource_Range,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the clear command to the owning backend.
    api.command_encoder_clear_texture(command_encoder, texture, range, loc)
}

/*
Begins a compute pass.

Only one pass may be recording at a time; mutating the encoder while the pass
is active is invalid. Core validates timestamp writes before the backend builds
native state.

Inputs:

- `command_encoder`: Encoder receiving the compute pass.
- `descriptor`: Optional compute-pass label and timestamp writes.

Returns:

- The new `Compute_Pass`; a validation failure still returns an invalid native
  tombstone pass whose commands record nothing.
*/
command_encoder_begin_compute_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Compute_Pass_Descriptor = {},
    loc := #caller_location,
) -> Compute_Pass {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    device := command_encoder.device

    // Timestamp writes must name a live timestamp query set with distinct,
    // in-range slots.
    valid := true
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

    resolved := _Compute_Pass_Descriptor_Impl {
        valid = valid,
    }
    return api.command_encoder_begin_compute_pass(command_encoder, descriptor, resolved, loc)
}

/*
Begins a render pass.

Only one pass may be recording at a time; mutating the encoder while the pass
is active is invalid. Core validates the pass attachments and query sets before
the backend resolves attachment state and begins native recording.

Inputs:

- `command_encoder`: Encoder receiving the render pass.
- `descriptor`: Attachments, optional depth/stencil attachment, query sets and
  timestamp writes.

Returns:

- The new `Render_Pass`; a validation failure still returns an invalid native
  tombstone pass whose commands record nothing.
*/
command_encoder_begin_render_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> Render_Pass {
    api := _device_get_device_api_impl(command_encoder.device, loc)

    // Validate shared pass attachment and query rules before the backend
    // resolves attachments and begins native recording.
    valid := _validate_render_pass_queries(command_encoder.device, descriptor, loc)
    valid &= _validate_render_pass_descriptor(command_encoder.device, descriptor, loc)
    resolved := _Render_Pass_Query_Validation {
        valid = valid,
    }
    return api.command_encoder_begin_render_pass(command_encoder, descriptor, resolved, loc)
}

/*
Clears a buffer range to zero.

Inputs:

- `command_encoder`: Encoder receiving the clear command.
- `buffer`: Buffer to clear.
- `offset`: Byte offset of the range start.
- `size`: Byte length to clear, or `WHOLE_SIZE` for the rest of the buffer.

Note:

- The buffer must have the `Copy_Dst` usage. `offset` and `size` must be
  multiples of 4 and the range must lie within the buffer.
*/
command_encoder_clear_buffer :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the clear command to the owning backend.
    api.command_encoder_clear_buffer(command_encoder, buffer, offset, size, loc)
}

/*
Copies a buffer range into another buffer.

Inputs:

- `command_encoder`: Encoder receiving the copy command.
- `source`: Source buffer.
- `source_offset`: Byte offset of the source range start.
- `destination`: Destination buffer.
- `destination_offset`: Byte offset of the destination range start.
- `size`: Byte length to copy.

Note:

- Both offsets and `size` must be multiples of 4 and the ranges must stay in
  bounds. Source needs `Copy_Src`, destination needs `Copy_Dst`; copying a buffer
  onto itself is invalid.
*/
command_encoder_copy_buffer_to_buffer :: proc(
    command_encoder: Command_Encoder,
    source: Buffer,
    source_offset: u64,
    destination: Buffer,
    destination_offset: u64,
    size: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the copy command to the owning backend.
    api.command_encoder_copy_buffer_to_buffer(
        command_encoder,
        source,
        source_offset,
        destination,
        destination_offset,
        size,
        loc,
    )
}

/*
Copies a buffer region into a texture.

Inputs:

- `command_encoder`: Encoder receiving the copy command.
- `source`: Source buffer and row layout.
- `destination`: Destination texture subresource and origin.
- `copy_size`: Extent of the copied texel region.

Note:

- `source.layout` describes the buffer rows; `bytes_per_row` must be a multiple
  of 256 and the buffer range must contain the described data.
*/
command_encoder_copy_buffer_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Buffer_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the upload copy to the owning backend.
    api.command_encoder_copy_buffer_to_texture(
        command_encoder,
        source,
        destination,
        copy_size,
        loc,
    )
}

/*
Copies a texture region into a buffer.

Inputs:

- `command_encoder`: Encoder receiving the copy command.
- `source`: Source texture subresource and origin.
- `destination`: Destination buffer and row layout.
- `copy_size`: Extent of the copied texel region.

Note:

- `destination.layout` describes the buffer rows; `bytes_per_row` must be a
  multiple of 256 and the buffer range must fit the described data.
*/
command_encoder_copy_texture_to_buffer :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Buffer_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the readback copy to the owning backend.
    api.command_encoder_copy_texture_to_buffer(
        command_encoder,
        source,
        destination,
        copy_size,
        loc,
    )
}

/*
Copies one texture region into another.

Inputs:

- `command_encoder`: Encoder receiving the copy command.
- `source`: Source texture subresource and origin.
- `destination`: Destination texture subresource and origin.
- `copy_size`: Extent of the copied texel region.

Note:

- The textures must be copy-compatible; depth and multisampled textures must be
  copied in full, and both ranges must stay in bounds.
*/
command_encoder_copy_texture_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the texture copy to the owning backend.
    api.command_encoder_copy_texture_to_texture(
        command_encoder,
        source,
        destination,
        copy_size,
        loc,
    )
}

/*
Records bottom-level and top-level acceleration-structure builds.

Inputs:

- `command_encoder`: Encoder receiving the build commands.
- `blas_builds`: BLAS build entries to record.
- `tlas_builds`: TLAS build entries to record.

Note:

- All BLAS builds are recorded before TLAS builds so a TLAS may reference
  BLASes built in the same call. Invalid handles, missing buffer usages or
  geometry mismatches are reported through the device's validation path and the
  invalid entries are skipped. `Prefer_Update` structures are refit in place
  when their inputs match the previous build and rebuilt otherwise.
*/
command_encoder_build_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_builds: []Blas_Build_Entry = {},
    tlas_builds: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the build batches to the owning backend.
    api.command_encoder_build_acceleration_structures(
        command_encoder,
        blas_builds,
        tlas_builds,
        loc,
    )
}

/*
Records incremental updates for previously built acceleration structures.

Inputs:

- `command_encoder`: Encoder receiving the update commands.
- `blas_updates`: BLAS update entries to record.
- `tlas_updates`: TLAS update entries to record.

Note:

- Every BLAS and TLAS named here must have been built earlier and created with
  `Allow_Update`; geometry and instance layouts must match the previous build.
  For a BLAS that means the same geometry count, vertex/index counts and strides
  (or AABB primitive counts and strides); buffers and offsets may differ. For a
  TLAS the instance count must match, while transforms and the BLASes referenced
  by each instance may differ.
*/
command_encoder_update_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_updates: []Blas_Build_Entry = {},
    tlas_updates: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the update batches to the owning backend.
    api.command_encoder_update_acceleration_structures(
        command_encoder,
        blas_updates,
        tlas_updates,
        loc,
    )
}

/*
Copies an acceleration structure into another one.

Inputs:

- `command_encoder`: Encoder receiving the copy command.
- `source`: Source BLAS or TLAS.
- `destination`: Destination BLAS or TLAS of the same kind.
- `mode`: `.Clone` to duplicate or `.Compact` to copy from a compactable structure.

Note:

- `.Clone` requires a destination at least as large as the source. `.Compact`
  requires a built source created with `Allow_Compaction` and a destination
  created with `device_create_blas_copy()`/`device_create_tlas_copy()` using the
  compacted size from an `Acceleration_Structure_Compacted_Size` query.
*/
command_encoder_copy_acceleration_structure :: proc(
    command_encoder: Command_Encoder,
    source: Acceleration_Structure,
    destination: Acceleration_Structure,
    mode: Acceleration_Structure_Copy_Mode = .Clone,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the acceleration-structure copy to the owning backend.
    api.command_encoder_copy_acceleration_structure(
        command_encoder,
        source,
        destination,
        mode,
        loc,
    )
}

/*
Records compacted-size property queries for `structures` into `query_set`.

Inputs:

- `command_encoder`: Encoder receiving the property queries.
- `query_set`: `Acceleration_Structure_Compacted_Size` query set.
- `first_query`: First query slot to write.
- `structures`: Acceleration structures whose properties are queried.

Note:

- `query_set` receives one result per structure starting at `first_query`. The
  structures must be live and built. Resolve the results with
  `command_encoder_resolve_query_set()` to read one `u64` size per query.
*/
command_encoder_write_acceleration_structure_properties :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    structures: []Acceleration_Structure,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the property-query recording to the owning backend.
    api.command_encoder_write_acceleration_structure_properties(
        command_encoder,
        query_set,
        first_query,
        structures,
        loc,
    )
}

/*
Finishes recording and returns a command buffer ready for submission.

Inputs:

- `command_encoder`: Encoder to finish.
- `descriptor`: Optional descriptor supplying the command-buffer label.

Returns:

- The finished `Command_Buffer`.

Note:

- The encoder is consumed; further recording calls are invalid.
*/
command_encoder_finish :: proc(
    command_encoder: Command_Encoder,
    descriptor: Command_Buffer_Descriptor = {},
    loc := #caller_location,
) -> Command_Buffer {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Let the backend seal recording and transfer commands to the buffer.
    return api.command_encoder_finish(command_encoder, descriptor, loc)
}

/*
Inserts a debug marker at this point in the command stream.

Inputs:

- `command_encoder`: Encoder receiving the marker.
- `marker_label`: Label attached to the marker.
*/
command_encoder_insert_debug_marker :: proc(
    command_encoder: Command_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the debug marker to the owning backend.
    api.command_encoder_insert_debug_marker(command_encoder, marker_label, loc)
}

/*
Ends the most recent debug group started by
`command_encoder_push_debug_group`.

Inputs:

- `command_encoder`: Encoder whose debug group is closed.

Note:

- The debug group stack must have a matching push.
*/
command_encoder_pop_debug_group :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the debug-group pop to the owning backend.
    api.command_encoder_pop_debug_group(command_encoder, loc)
}

/*
Starts a debug group with `group_label`.

Inputs:

- `command_encoder`: Encoder receiving the debug group.
- `group_label`: Label attached to the group.
*/
command_encoder_push_debug_group :: proc(
    command_encoder: Command_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the debug-group push to the owning backend.
    api.command_encoder_push_debug_group(command_encoder, group_label, loc)
}

/*
Copies `query_count` query results starting at `first_query` into
`destination`.

Inputs:

- `command_encoder`: Encoder receiving the resolve command.
- `query_set`: Query set to resolve.
- `first_query`: First query slot to read.
- `query_count`: Number of query results to copy.
- `destination`: Buffer receiving the results.
- `destination_offset`: Byte offset of the destination range start.

Note:

- `destination_offset` must be a multiple of 256 and the destination needs the
  `Query_Resolve` usage. Each result occupies 8 bytes.
*/
command_encoder_resolve_query_set :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    query_count: u32,
    destination: Buffer,
    destination_offset: u64,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the query resolve to the owning backend.
    api.command_encoder_resolve_query_set(
        command_encoder,
        query_set,
        first_query,
        query_count,
        destination,
        destination_offset,
        loc,
    )
}

/*
Writes a timestamp for `query_set` at `query_index`.

Inputs:

- `command_encoder`: Encoder receiving the timestamp write.
- `query_set`: Timestamp query set to write.
- `query_index`: Slot within `query_set`.

Note:

- Requires timestamp queries inside encoders on the device.
*/
command_encoder_write_timestamp :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Forward the timestamp write to the owning backend.
    api.command_encoder_write_timestamp(command_encoder, query_set, query_index, loc)
}

/*
Returns the `Command_Encoder`'s debug label.

The string is owned by the encoder and stays valid until the next
`command_encoder_set_label()` or until the encoder is released.

Inputs:

- `command_encoder`: Encoder whose label is queried.

Returns:

- The encoder's current debug label.
*/
command_encoder_get_label :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> string {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // The backend owns the label storage for the encoder.
    return api.command_encoder_get_label(command_encoder, loc)
}

/*
Sets the `Command_Encoder`'s debug label.

The encoder keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `command_encoder`: Encoder whose label is updated.
- `label`: New debug label.
*/
command_encoder_set_label :: proc(
    command_encoder: Command_Encoder,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Let the backend copy the label into encoder-owned storage.
    api.command_encoder_set_label(command_encoder, label, loc)
}

/*
Increments the command encoder's reference count.

Inputs:

- `command_encoder`: Encoder receiving another reference.

Note:

- Every `command_encoder_add_ref()` must be paired with a release.
*/
command_encoder_add_ref :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.command_encoder_add_ref(command_encoder, loc)
}

/*
Decrements the command encoder's reference count, destroying it at zero.

Inputs:

- `command_encoder`: Encoder whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
command_encoder_release :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if command_encoder == {} {
        return
    }
    api := _device_get_device_api_impl(command_encoder.device, loc)
    // Let the backend drop its reference and free at zero.
    api.command_encoder_release(command_encoder, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared command-encoder state embedded at the start of every native implementation.
*/
_Command_Encoder_Impl :: struct {
    // Backend device that owns the encoder.
    device:         Device,
    // Command buffer receiving recorded commands on finish.
    command_buffer: Command_Buffer,
    ref:            Ref_Count_Type,
    // Encoder state: recording is open and no pass is active.
    is_encoding:    bool,
    is_computing:   bool,
    is_rendering:   bool,
    is_ray_tracing: bool,
}

/*
Returns the shared implementation header behind a command encoder handle.

Inputs:

- `command_encoder`: Non-empty command-encoder handle.

Returns:

- The backend-specific implementation header.
*/
_command_encoder_get_internal_impl :: proc "contextless" (
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> ^_Command_Encoder_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(command_encoder != {}, "invalid command encoder", loc)
    api := _device_get_device_api_impl(command_encoder.device, loc)
    return api.command_encoder_get_internal_impl(command_encoder, loc)
}

/*
Returns the temporary allocator used during this encoder's recording.

The allocator is reset when the command buffer's completion fence signals.

Inputs:

- `command_encoder`: Non-empty command-encoder handle.

Returns:

- The encoder-lifetime arena allocator.
*/
_command_encoder_arena_allocator :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> runtime.Allocator {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(command_encoder != {}, "invalid command encoder", loc)
    api := _device_get_device_api_impl(command_encoder.device, loc)
    return api.command_encoder_arena_allocator(command_encoder, loc)
}

/*
Records explicit buffer state transitions on the active command encoder.

Inputs:

- `command_encoder`: Non-empty encoder receiving the barriers.
- `barriers`: Buffer state transitions to record.
*/
_command_encoder_transition_buffers :: proc(
    command_encoder: Command_Encoder,
    barriers: []Buffer_State_Transition,
    loc := #caller_location,
) {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(command_encoder != {}, "invalid command encoder", loc)
    api := _device_get_device_api_impl(command_encoder.device, loc)
    api.command_encoder_transition_buffers(command_encoder, barriers, loc)
}

/*
Internal zero-fill used for allocation padding.

Records the clear without public range/usage validation; the caller owns tracker
transitions and initialization bookkeeping.

Inputs:

- `command_encoder`: Non-empty encoder receiving the clear.
- `buffer`: Buffer whose range is cleared.
- `offset`: Byte offset of the range start.
- `size`: Byte length to clear.
*/
_command_encoder_clear_buffer :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(command_encoder != {}, "invalid command encoder", loc)
    api := _device_get_device_api_impl(command_encoder.device, loc)
    api.command_encoder_clear_buffer_internal(command_encoder, buffer, offset, size, loc)
}
