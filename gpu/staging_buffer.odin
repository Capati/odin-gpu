#+vet explicit-allocators
// #+build !js
package gpu

// Core
import "core:mem"

/*
Staging buffer allocation, writing and flush.

A `Staging_Buffer` is a temporary mapped buffer consumed by the command that
uses it. It is always created mapped, and the command that uses it destroys the
buffer when it is done.

`Staging_Buffer`s can be created with `queue_create_staging_buffer` and used with
`queue_write_staging_buffer`. They are also used internally by operations like
`queue_write_texture` that need to upload data to the GPU, but that do not
belong to any particular command buffer.
*/

/*
A temporary buffer, consumed by the command that uses it.

The buffer is created mapped for one-shot uploads as a `Map_Write`/`Copy_Src`
buffer.
*/
Staging_Buffer :: struct {
    // Owned staging buffer handle.
    buffer: Buffer,
    // Device that owns the staging buffer.
    device: Device,
    // Allocation size in bytes.
    size:   u64,
    // Mapped host pointer, cleared after flush.
    ptr:    rawptr,
}

/*
Initializes a staging buffer, returning `false` on allocation/map failure.

Inputs:

- `self`: Staging buffer state to initialize.
- `device`: Device that will own the staging buffer.
- `size`: Allocation size in bytes.

Returns:

- `true` when the buffer was created and mapped.
*/
@(require_results)
staging_buffer_init_or_error :: proc(
    self: ^Staging_Buffer,
    device: Device,
    size: u64,
    loc := #caller_location,
) -> bool {
    // The output object must be empty and ready for initialization.
    assert(self != nil, "[Staging_Buffer]: [out]object is invalid", loc)
    assert(self.buffer == {} && self.device == nil && self.ptr == nil,
        "[Staging_Buffer]: already initialized", loc)
    assert(device != nil, "[Staging_Buffer]: Invalid device", loc)
    assert(size > 0, "[Staging_Buffer]: size must be > 0", loc)

    // Staging buffers are always mapped write-only and usable as copy sources.
    stage_desc := Buffer_Descriptor {
        label = "Internal stage buffer",
        size  = size,
        usage = {.Map_Write, .Copy_Src},
    }

    buffer := device_create_buffer(device, stage_desc, loc)
    if buffer == {} {
        return false
    }

    // A failed synchronous map releases the freshly created buffer.
    ptr := buffer_map_sync(buffer, .Write, 0, WHOLE_MAP_SIZE, loc)
    if ptr == nil {
        buffer_destroy(buffer, loc)
        return false
    }

    self.buffer = buffer
    self.device = device
    self.size   = size
    self.ptr    = ptr
    return true
}

/*
Initializes a staging buffer and aborts when allocation fails.

Inputs:

- `self`: Staging buffer state to initialize.
- `device`: Device that will own the staging buffer.
- `size`: Allocation size in bytes.
*/
staging_buffer_init :: proc(
    self: ^Staging_Buffer,
    device: Device,
    size: u64,
    loc := #caller_location,
) {
    ok := staging_buffer_init_or_error(self, device, size, loc)
    assert(ok, "[Staging_Buffer]: failed to initialize", loc)
}

/*
Destroys the staging buffer and clears its state.

Inputs:

- `self`: Initialized staging buffer to tear down.

Note:

- The buffer must be flushed before uninit.
*/
staging_buffer_uninit :: proc(self: ^Staging_Buffer, loc := #caller_location) {
    assert(self != nil, "Invalid staging buffer object", loc)
    assert(self.buffer != {}, "Staging buffer not initialized", loc)
    assert(self.device != nil, "Staging buffer has no device", loc)
    // Flushing clears `ptr`; refuse to destroy a still-mapped buffer.
    assert(self.ptr == nil, "Staging buffer must be flushed before uninit", loc)

    buffer_destroy(self.buffer, loc)
    self^ = {}
}

/*
Returns the mapped host pointer of an initialized staging buffer.

Inputs:

- `self`: Mapped staging buffer.

Returns:

- The mapped host pointer.
*/
staging_buffer_ptr :: #force_inline proc "contextless" (
    self: ^Staging_Buffer,
    loc := #caller_location,
) -> rawptr {
    assert_contextless(self != nil, "Invalid staging buffer object", loc)
    assert_contextless(self.ptr != nil, "Staging buffer pointer is nil", loc)

    return self.ptr
}

/*
Returns the mapped host bytes of an initialized staging buffer.

Inputs:

- `self`: Mapped staging buffer.

Returns:

- Mutable byte slice covering the whole staging allocation.
*/
staging_buffer_get_data :: #force_inline proc "contextless" (
    self: ^Staging_Buffer,
    loc := #caller_location,
) -> []u8 {
    assert_contextless(self != nil, "Invalid staging buffer object", loc)

    return ([^]u8)(staging_buffer_ptr(self, loc))[:self.size]
}

/*
Zeroes the mapped contents of the staging buffer.

Inputs:

- `self`: Mapped staging buffer to zero.
*/
staging_buffer_write_zeros :: proc "contextless" (self: ^Staging_Buffer, loc := #caller_location) {
    assert_contextless(self != nil, "Invalid staging buffer object", loc)

    mapping := staging_buffer_get_data(self, loc)
    mem.zero_slice(mapping)
}

/*
Copies `data` into the start of the staging buffer.

Inputs:

- `self`: Mapped staging buffer to write.
- `data`: Source bytes; writes at most `self.size` bytes.

Note:

- `data` must be non-nil for a non-empty staging buffer.
*/
staging_buffer_write :: proc "contextless" (
    self: ^Staging_Buffer,
    data: []u8,
    loc := #caller_location,
) {
    assert_contextless(self != nil, "Invalid staging buffer object", loc)
    assert_contextless(self.size == 0 || data != nil, "data is nil for non-empty write", loc)

    n := min(int(self.size), len(data))
    assert_contextless(n > 0 || self.size == 0, "nothing to write", loc)

    mem.copy_non_overlapping(staging_buffer_ptr(self, loc), raw_data(data), n)
}

/*
Copies a subrange of `data` into a staging-buffer offset.

Inputs:

- `self`: Mapped staging buffer to write.
- `data`: Source byte slice.
- `src_offset`: Byte offset within `data`.
- `dst_offset`: Byte offset within the staging buffer.
- `size`: Number of bytes to copy.
*/
staging_buffer_write_with_offset :: proc "contextless" (
    self: ^Staging_Buffer,
    data: []u8,
    src_offset, dst_offset: int,
    size: uint,
    loc := #caller_location,
) {
    assert_contextless(self != nil, "Invalid staging buffer object", loc)
    assert_contextless(src_offset + int(size) <= len(data),
        "src_offset + size must be in-bounds", loc)

    mem.copy_non_overlapping(
        rawptr(uintptr(self.ptr) + uintptr(dst_offset)),
        rawptr(uintptr(raw_data(data)) + uintptr(src_offset)),
        int(size),
    )
}

/*
Flushed staging buffer handed to a queue command for consumption.

The queue command owns and destroys the underlying buffer.
*/
Flushed_Staging_Buffer :: struct {
    // Buffer to submit with the upload command.
    buffer: Buffer,
    // Device that owns the buffer.
    device: Device,
    // Byte size of the staged upload.
    size:   u64,
}

/*
Flushes and unmaps a staging buffer, transferring ownership to the result.

Inputs:

- `self`: Mapped staging buffer to flush.

Returns:

- The flushed buffer/device/size triple for the consuming command.
*/
@(require_results)
staging_buffer_flush :: proc(
    self: ^Staging_Buffer,
    loc := #caller_location,
) -> Flushed_Staging_Buffer {
    assert(self != nil, "Invalid staging buffer object", loc)
    assert(self.buffer != {}, "[Staging_Buffer] not initialized", loc)
    assert(self.ptr != nil, "[Staging_Buffer] pointer is nil (already unmapped?)", loc)

    // Make host writes visible before unmapping and clearing the mapped pointer.
    buffer_flush_mapped_ranges(self.buffer, 0, uint(self.size), loc)
    buffer_unmap(self.buffer, loc)
    self.ptr = nil

    return { self.buffer, self.device, self.size }
}
