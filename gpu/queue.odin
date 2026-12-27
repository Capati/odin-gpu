#+vet explicit-allocators
package gpu

/*
Handle to a command queue on a device.

A `Queue` executes recorded `Command_Buffer` objects and provides host-side
copies into buffers and textures. It can be created by calling
`device_get_queue()`.

Host writes (`queue_write_buffer`, `queue_write_texture`) are staged
immediately, but they are not submitted to the GPU until the next
`queue_submit()`. Submitting an empty command list is a valid way to flush
them.

Corresponds to [WebGPU
`GPUQueue`](https://gpuweb.github.io/gpuweb/#gpu-queue).
*/
Queue :: distinct Handle

/*
Describes the default `Queue`.

Supplied through `Device_Descriptor.default_queue`.
*/
Queue_Descriptor :: struct {
    // Debug label for the queue. Used by graphics debuggers and validation.
    label: string,
}

/*
Layout of a texture in a buffer's memory.

Corresponds to [WebGPU `GPUTexelCopyBufferLayout`](
https://gpuweb.github.io/gpuweb/#dictdef-gpuimagedatalayout).
*/
Texel_Copy_Buffer_Layout :: struct {
    // Offset into the buffer that is the start of the texture. Must be a
    // multiple of texture block size. For non-compressed textures, this is 1.
    //
    // `queue_write_texture` does not require this alignment.
    offset:         u64,
    // Bytes per "row" in an image.
    //
    // A row is one row of pixels or of compressed blocks in the x direction.
    //
    // This value is required if there are multiple rows or layers (i.e. height
    // is more than one pixel or pixel block, or depth is more than one).
    // `0` and `COPY_STRIDE_UNDEFINED` mean "unspecified".
    //
    // Must be a multiple of 256 for `command_encoder_copy_buffer_to_texture`
    // and `command_encoder_copy_texture_to_buffer`. You must manually pad the
    // buffer as if the image width is a multiple of 256. An image of size (500,
    // 500) can be written to a buffer of size (512, 500) with `bytes_per_row`
    // of 512,
    //
    // `queue_write_texture` does not have this requirement.
    //
    // Must be a multiple of the texture block size. For non-compressed
    // textures, this is 1.
    bytes_per_row:  u32,
    // "Rows" that make up a single "image".
    //
    // A row is one row of pixels or of compressed blocks in the x direction.
    //
    // An image is one layer in the z direction of a 3D image or 2D_Array texture.
    //
    // The amount of rows per image may be larger than the actual amount of rows of data.
    //
    // Required if there are multiple images (i.e. the depth is more than one).
    // `0` and `COPY_STRIDE_UNDEFINED` mean "unspecified"; when specified, the
    // value must be at least the copy height in blocks.
    rows_per_image: u32,
}

/*
Default texel copy layout: no offset and unspecified row/image strides.
*/
DEFAULT_TEXEL_COPY_BUFFER_LAYOUT :: Texel_Copy_Buffer_Layout {
    offset         = 0,
    bytes_per_row  = COPY_STRIDE_UNDEFINED,
    rows_per_image = COPY_STRIDE_UNDEFINED,
}

/*
Submits `commands` and returns an identifier for the submission.

Inputs:

- `queue`: Queue receiving the command buffers.
- `commands`: Command buffers to submit in order.

Returns:

- An opaque `Submission_Index`, or `0` on backends without submission indices.

Note:

- This behaves like `queue_submit()`, but also returns the submission index.
*/
queue_submit_for_index :: proc(
    queue: Queue,
    commands: []Command_Buffer,
    loc := #caller_location,
) -> Submission_Index {
    api := _queue_get_queue_api_impl(queue, loc)
    // Backend performs the submit and returns its tracked index.
    return api.submit_for_index(queue, commands, loc)
}

/*
Returns the number of nanoseconds represented by one timestamp query tick.

Inputs:

- `queue`: Queue whose timestamp period is queried.

Returns:

- Nanoseconds per timestamp tick, or `0` when timestamp queries are unsupported.

Note:

- The browser backend reports timestamps in nanoseconds already, so it returns
  `1.0`.
*/
queue_get_timestamp_period :: proc(queue: Queue, loc := #caller_location) -> f32 {
    api := _queue_get_queue_api_impl(queue, loc)
    return api.get_timestamp_period(queue, loc)
}

/*
Returns the underlying Metal command queue.

Inputs:

- `queue`: Queue whose native handle is queried.

Returns:

- The native Metal command queue, or `nil` on other backends.
*/
queue_get_native_metal_command_queue :: proc(queue: Queue, loc := #caller_location) -> rawptr {
    api := _queue_get_queue_api_impl(queue, loc)
    return api.get_native_metal_command_queue(queue, loc)
}

/*
Registers a callback for when the most recent `queue_submit()` completes.

Inputs:

- `queue`: Queue whose submitted work is observed.
- `callback_info`: Callback and userdata notified on completion.

Returns:

- A `Future` that resolves alongside the callback.

Note:

- Completion requires another `queue_submit()` or a wait through
  `instance_wait_any()`.
*/
queue_on_submitted_work_done :: proc(
    queue: Queue,
    callback_info: Queue_Work_Done_Callback_Info,
    loc := #caller_location,
) -> Future {
    api := _queue_get_queue_api_impl(queue, loc)
    return api.on_submitted_work_done(queue, callback_info, loc)
}

/*
Submits the given command buffers for execution.

Inputs:

- `queue`: Queue receiving the command buffers.
- `commands`: Command buffers to submit in order.

Note:

- Pending host writes (`queue_write_buffer`, `queue_write_texture`) are
  submitted first. Every command buffer must belong to the queue's device and
  may only be submitted once. A rejected submission is reported through the
  device's validation errors and submits nothing; the command buffers are still
  consumed. Submitting an empty list flushes pending host writes.
*/
queue_submit :: proc(queue: Queue, commands: []Command_Buffer, loc := #caller_location) {
    api := _queue_get_queue_api_impl(queue, loc)
    // Backend flushes host writes and submits the command buffers.
    api.submit(queue, commands, loc)
}

/*
Copies `size` bytes from `data` into `buffer` at `offset`.

Inputs:

- `queue`: Queue receiving the staged write.
- `buffer`: Destination buffer.
- `offset`: Byte offset of the destination range.
- `data`: Pointer to the source bytes.
- `size`: Number of bytes to copy.

Note:

- The buffer must have the `Copy_Dst` usage, must not be mapped, and both
  `offset` and `size` must be multiples of 4. The range must lie within the
  buffer.
- Data is copied into staging memory immediately, but is not submitted to the
  GPU until the next `queue_submit()`.
*/
queue_write_buffer_raw :: proc(
    queue: Queue,
    buffer: Buffer,
    offset: u64,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    api := _queue_get_queue_api_impl(queue, loc)
    // Backend stages a copy of the raw bytes.
    api.write_buffer_raw(queue, buffer, offset, data, size, loc)
}

/*
Copies `data` into `buffer` at `offset`.

Inputs:

- `queue`: Queue receiving the staged write.
- `buffer`: Destination buffer.
- `offset`: Byte offset of the destination range.
- `data`: Bytes to copy into the buffer.

Note:

- See `queue_write_buffer_raw` for the requirements and submission behavior.
*/
queue_write_buffer_bytes :: proc(
    queue: Queue,
    buffer: Buffer,
    offset: u64,
    data: []u8,
    loc := #caller_location,
) {
    // Forward the slice to the raw-pointer overload.
    #force_inline queue_write_buffer_raw(queue, buffer, offset, raw_data(data), len(data), loc)
}

/*
Overloaded buffer uploader for raw pointers and byte slices.
*/
queue_write_buffer :: proc {
    queue_write_buffer_raw,
    queue_write_buffer_bytes,
}

/*
Copies `data` into a texture.

Inputs:

- `queue`: Queue receiving the staged write.
- `destination`: Destination texture subresource and origin.
- `data`: Source bytes for the full described region.
- `data_layout`: Layout of the source bytes in `data`.
- `write_size`: Extent of the written texel region.

Note:

- The texture must have the `Copy_Dst` usage and must not be multisampled.
  `write_size` must fit inside the selected mip level.
- `bytes_per_row` is required when the copy spans multiple rows or layers, and
  `rows_per_image` is required when it spans multiple layers. Unlike
  command-buffer copies, `queue_write_texture` does not require a 256-byte row
  pitch.
- A zero-sized write is a no-op. Data is staged immediately and submitted on
  the next `queue_submit()`.
*/
queue_write_texture :: proc(
    queue: Queue,
    destination: Texel_Copy_Texture_Info,
    data: []u8,
    data_layout: Texel_Copy_Buffer_Layout,
    write_size: Extent_3D,
    loc := #caller_location,
) {
    api := _queue_get_queue_api_impl(queue, loc)
    // Backend stages the texture upload.
    api.write_texture(queue, destination, data, data_layout, write_size, loc)
}

/*
Returns the queue's debug label.

The string is owned by the queue and stays valid until the next
`queue_set_label()` or until the queue is released.

Inputs:

- `queue`: Queue whose label is queried.

Returns:

- The queue's current debug label.
*/
queue_get_label :: proc(queue: Queue, loc := #caller_location) -> string {
    api := _queue_get_queue_api_impl(queue, loc)
    // The backend owns the label storage for the queue.
    return api.get_label(queue, loc)
}

/*
Sets the queue's debug label.

The queue keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `queue`: Queue whose label is updated.
- `label`: New debug label.
*/
queue_set_label :: proc(queue: Queue, label: string, loc := #caller_location) {
    api := _queue_get_queue_api_impl(queue, loc)
    // Let the backend copy the label into queue-owned storage.
    api.set_label(queue, label, loc)
}

/*
Increments the queue's reference count.

Inputs:

- `queue`: Queue receiving another reference.

Note:

- Every `queue_add_ref()` call must be balanced by `queue_release()`.
*/
queue_add_ref :: proc(queue: Queue, loc := #caller_location) {
    api := _queue_get_queue_api_impl(queue, loc)
    // Reference accounting lives in the backend queue payload.
    api.add_ref(queue, loc)
}

/*
Decrements the queue's reference count, destroying it at zero.

Inputs:

- `queue`: Queue whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
queue_release :: proc(queue: Queue, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if queue == {} {
        return
    }
    api := _queue_get_queue_api_impl(queue, loc)
    // Let the backend drop its reference and free at zero.
    api.release(queue, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared reference-counted header embedded by queue implementations that own a
native queue payload; WebGPU queues keep the packed handle instead.
*/
_Queue_Impl :: struct {
    // Backend device that owns the queue.
    device: Device,
    ref:    Ref_Count_Type,
}
