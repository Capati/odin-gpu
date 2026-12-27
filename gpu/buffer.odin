#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "core:sync"

/*
Buffer creation, lifetime and mapping state.

Buffers are untyped GPU allocations shared by every backend. Core validates
descriptor limits and feature gates, normalizes internal usage and allocation
padding, and owns creation initialization and mapping state before dispatching
to the backend.
*/

/*
Handle to a GPU-accessible buffer.

A `Buffer` is a GPU memory allocation of untyped bytes. A single buffer can
hold multiple independent pieces of data at different offsets (for example
vertices and indices for one or more meshes).

Created with `device_create_buffer()` or `device_create_buffer_with_data()`.
Every buffer starts fully zeroed.

Data can be supplied by:

- creating the buffer with `mapped_at_creation`, then writing through
  `buffer_get_mapped_range()` and calling `buffer_unmap()`;
- mapping it later with `buffer_map_async()` (the buffer needs `Map_Read` or
  `Map_Write`) and accessing the mapped range;
- copying from another buffer or a texture with a `Command_Encoder`;
- `queue_write_buffer()` / `queue_write_texture()`.

# Mapping

At any time either the CPU or the GPU has access to a buffer's contents,
never both. While a buffer is mapped it may not be used by submitted GPU
work. Mapping a buffer at creation is the simplest way to initialize data
that never changes. `buffer_map_async()` maps a range later and completes
through the returned `Future`; `buffer_unmap()` makes the buffer available to
the GPU again and terminates any pending mapping.

A mapped range must be within the mapped region, start at a multiple of
`MAP_ALIGNMENT`, and have a length that is a multiple of 4. Only access
mapped memory while the buffer is mapped. Multiple ranges may overlap; the
API does not track views, so avoiding aliasing is the caller's
responsibility.

On the browser backend, mapping and unmapping involve copies between
WebAssembly memory and the browser's GPU buffers.

Corresponds to [WebGPU
`GPUBuffer`](https://gpuweb.github.io/gpuweb/#buffer-interface).
*/
Buffer :: distinct Handle

/*
Different ways that you can use a buffer.
*/
Buffer_Usage :: enum i32 {
    // Allow a buffer to be mapped for reading using `buffer_map_async` +
    // `buffer_get_mapped_range`. This does not include creating a buffer with
    // `Buffer_Descriptor.mapped_at_creation` set.
    //
    // If `Mappable_Primary_Buffers` feature isn't enabled, the only other usage
    // a buffer may have is `Copy_Dst`.
    Map_Read,
    // Allow a buffer to be mapped for writing using `buffer_map_async` +
    // `buffer_get_mapped_range`. This does not include creating a buffer with
    // `Buffer_Descriptor.mapped_at_creation` set.
    //
    // If `Mappable_Primary_Buffers` feature isn't enabled, the only other usage
    // a buffer may have is `Copy_Src`.
    Map_Write,
    // Allow a buffer to be the source buffer for a
    // `command_encoder_copy_buffer_to_buffer` or
    // `command_encoder_copy_buffer_to_texture` operation.
    Copy_Src,
    // Allow a buffer to be the destination buffer for a
    // `command_encoder_copy_buffer_to_buffer`,
    // `command_encoder_copy_texture_to_buffer`, `command_encoder_clear_buffer`
    // or `queue_write_buffer` operation.
    Copy_Dst,
    // Allow a buffer to be the index buffer in a draw operation.
    Index,
    // Allow a buffer to be the vertex buffer in a draw operation.
    Vertex,
    // Allow a buffer to be a `Buffer_Binding_Type.Uniform` inside a bind group.
    Uniform,
    // Allow a buffer to be a `Buffer_Binding_Type.Storage` inside a bind group.
    Storage,
    // Allow a buffer to be the indirect buffer in an indirect draw call.
    Indirect,
    // Allow a buffer to be the destination buffer for a
    // `command_encoder_resolve_query_set` operation.
    Query_Resolve,
    // Allows a buffer to be used as input for a bottom level acceleration
    // structure build.
    Blas_Input,
    // Allows a buffer to be used as input for a top level acceleration
    // structure build.
    Tlas_Input,
}

/*
Different ways that you can use a buffer.

The usages determine what kind of memory the buffer is allocated from and
what actions the buffer can partake in.

Specifying only usages the application will actually perform may increase
performance. Additionally, some backends restrict `Index` buffers that also
have other usages; see `Unrestricted_Index_Buffer`.

Corresponds to [WebGPU `GPUBufferUsageFlags`](
https://gpuweb.github.io/gpuweb/#typedefdef-gpubufferusageflags).
*/
Buffer_Usages :: bit_set[Buffer_Usage;Flags]

/*
Whether any usages in `mask` are also set in `self`.

Inputs:

- `self`: Usage set to inspect.
- `mask`: Usage bits to test.

Returns:

- `true` when at least one bit is present in both sets.
*/
buffer_usage_intersects :: #force_inline proc "contextless" (self, mask: Buffer_Usages) -> bool {
    return (self & mask) != {}
}

/*
Whether all usages in `other` are also set in `self`.

Inputs:

- `self`: Usage set to inspect.
- `other`: Usage bits that must all be present.

Returns:

- `true` when `self` contains every bit in `other`.
*/
buffer_usage_contains :: #force_inline proc "contextless" (self, other: Buffer_Usages) -> bool {
    return (self & other) == other
}

/*
Specific state of a buffer.
*/
Buffer_Map_State :: enum i32 {
    // The buffer is not mapped.
    Unmapped,
    // A mapping of the buffer has been requested, but is pending. It may
    // succeed, or fail validation in `buffer_map_async`.
    Pending,
    // The buffer is mapped.
    Mapped,
}

/*
Type of buffer mapping.
*/
Map_Mode :: enum i32 {
    // Map only for reading.
    Read,
    // Map only for writing.
    Write,
}

/*
Types of buffer mapping.
*/
Map_Modes :: bit_set[Map_Mode;Flags]

/*
Describes a `Buffer`.

For use with `device_create_buffer`.

Corresponds to [WebGPU `GPUBufferDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpubufferdescriptor).
*/
Buffer_Descriptor :: struct {
    // Debug label of a buffer. This will show up in graphics debuggers for easy
    // identification.
    label:              string,
    // Usages of a buffer. If the buffer is used in any way that isn’t specified
    // here, the operation will panic.
    //
    // Specifying only usages the application will actually perform may increase
    // performance. Additionally, some backends restrict `Index` buffers that
    // also have other usages; see `Unrestricted_Index_Buffer`.
    usage:              Buffer_Usages,
    // Size of a buffer, in bytes.
    size:               u64,
    // Allows a buffer to be mapped immediately after creation. It does not have
    // to be `Map_Read` or `Map_Write`; all buffers are allowed to be mapped at
    // creation.
    //
    // If this is true, `size` must be a multiple of `COPY_BUFFER_ALIGNMENT`.
    mapped_at_creation: bool,
}

/*
Creates a new `Buffer`.

The descriptor is validated in core against the device limits and features.
The allocation is padded to a non-zero copy-alignment multiple, mapped-at-
creation state is initialized, and the buffer tracker entry is installed before
the handle is returned.

Inputs:

- `device`: Device that will own the buffer.
- `descriptor`: Label, public usage, size and creation-mapping flag.

Returns:

- The new `Buffer`, or `{}` when validation or allocation fails.

Note:

- `usage` must be non-empty and must not combine `Map_Read` with `Map_Write`.
- `Map_Read` and `Map_Write` combinations with other usages require the
  `Mappable_Primary_Buffers` feature.
*/
device_create_buffer :: proc(
    device: Device,
    descriptor: Buffer_Descriptor,
    loc := #caller_location,
) -> Buffer {
    api := _device_get_device_api_impl(device, loc)
    assert(device != {}, "invalid device", loc)

    // Reject empty, conflicting or undefined usage masks before touching the
    // device limits and capabilities.
    valid := true
    valid &= gpu_validate(device, descriptor.usage != {}, "buffer usage cannot be empty", loc)
    valid &= gpu_validate(
        device,
        !(.Map_Read in descriptor.usage && .Map_Write in descriptor.usage),
        "buffer cannot be both [Map_Read] and [Map_Write]",
        loc,
    )

    known_usages: Buffer_Usages
    for usage in Buffer_Usage {
        known_usages += {usage}
    }
    valid &= gpu_validate(
        device,
        descriptor.usage &~ known_usages == {},
        "buffer usage contains a bit the API does not define",
        loc,
    )

    // Device limits and optional feature gates for the requested usages.
    device_impl := _device_get_internal_impl(device, loc)
    valid &= gpu_validate(
        device,
        descriptor.size <= device_impl.limits.max_buffer_size,
        "buffer size exceeds the device limit",
        loc,
    )

    if buffer_usage_intersects(descriptor.usage, {.Blas_Input, .Tlas_Input}) {
        valid &= gpu_validate(
            device,
            has_any_features(device_impl.features[:], {.Ray_Query, .Ray_Tracing_Pipelines}),
            "ray tracing buffer usage requires the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
            loc,
        )
    }

    if .Index in descriptor.usage &&
       buffer_usage_intersects(descriptor.usage, {.Vertex, .Uniform, .Indirect, .Storage}) {
        valid &= gpu_validate(
            device,
            .Unrestricted_Index_Buffer in device_impl.dl_features,
            "index buffers with other usages require [Unrestricted_Index_Buffer]",
            loc,
        )
    }

    if !has_features(device_impl.features[:], {.Mappable_Primary_Buffers}) {
        write_mismatch :=
            .Map_Write in descriptor.usage && descriptor.usage &~ {.Map_Write, .Copy_Src} != {}
        valid &= gpu_validate(
            device,
            !write_mismatch,
            "[Map_Write] used with something other than [Copy_Src]",
            loc,
        )
        read_mismatch :=
            .Map_Read in descriptor.usage && descriptor.usage &~ {.Map_Read, .Copy_Dst} != {}
        valid &= gpu_validate(
            device,
            !read_mismatch,
            "[Map_Read] used with something other than [Copy_Dst]",
            loc,
        )
    }

    if descriptor.mapped_at_creation {
        valid &= gpu_validate(
            device,
            is_multiple_of(descriptor.size, COPY_BUFFER_ALIGNMENT),
            "Unaligned size",
            loc,
        )
    }

    if !valid {
        return {}
    }

    // Derive the internal usage set that drives backend initialization and
    // clears without changing the application-visible usage mask.
    usage := map_buffer_usage(descriptor.usage)
    if .Indirect in descriptor.usage {
        usage |= {.Storage_Read_Only, .Storage_Read_Write}
    }
    if .Query_Resolve in descriptor.usage {
        usage |= BUFFER_USES_TIMESTAMP_NORMALIZATION
    }
    if descriptor.mapped_at_creation {
        if .Map_Write not_in descriptor.usage {
            usage |= {.Copy_Dst}
        }
    } else {
        usage |= {.Copy_Dst}
    }

    // Pad the allocation to a non-zero copy-alignment multiple and reserve the
    // vertex tail byte needed for empty vertex ranges.
    actual_size: u64
    if descriptor.size == 0 {
        actual_size = COPY_BUFFER_ALIGNMENT
    } else if .Vertex in descriptor.usage {
        actual_size = descriptor.size + 1
    } else {
        actual_size = descriptor.size
    }
    actual_size = align_size(actual_size, COPY_BUFFER_ALIGNMENT)
    tail_start := descriptor.size &~ (COPY_BUFFER_ALIGNMENT - 1)
    assert(actual_size - 4 <= tail_start)

    resolved := Buffer_Descriptor_Impl {
        label              = descriptor.label,
        size               = actual_size,
        visible_size       = descriptor.size,
        tail_start         = tail_start,
        usage              = usage,
        public_usage       = descriptor.usage,
        mapped_at_creation = descriptor.mapped_at_creation,
    }

    buffer := api.create_buffer(device, resolved, loc)
    if buffer == {} {
        return {}
    }
    if device_impl.backend == .WebGPU {
        // Browser WebGPU owns buffer initialization and mapping at creation.
        return buffer
    }

    // Core owns post-creation buffer setup: tracker index, initialization
    // state, contents, creation mapping and initial tracker usage.
    buffer_impl := _buffer_get_internal_impl(buffer, loc)
    buffer_impl.tracker_index = shared_tracker_index_allocator_alloc(
        &device_impl.tracker_indices.buffers,
    )
    buffer_init_tracker_init(&buffer_impl.init, device_impl.allocator, resolved.size)

    buffer_use: Buffer_Uses
    zero_allocation := false
    map_visible_at_end := false
    if resolved.mapped_at_creation {
        if .Map_Write in resolved.usage {
            // Map-write creation buffers are zeroed and then left mapped over
            // the application-visible range.
            zero_allocation = true
            map_visible_at_end = true
            buffer_use = {.Map_Write}
        } else {
            // A creation mapping without Map_Write uses a staging buffer that
            // is copied into the GPU buffer when the application unmaps.
            staging_buffer: Staging_Buffer
            if !staging_buffer_init_or_error(&staging_buffer, device, resolved.size, loc) {
                gpu_report_error(
                    device,
                    .Out_Of_Memory,
                    "failed to allocate buffer initialization staging buffer",
                    loc,
                )
                api.buffer_release(buffer, loc)
                return {}
            }
            staging_buffer_write_zeros(&staging_buffer)
            buffer_impl.map_state = Buffer_Map_State_Init {
                staging_buffer = staging_buffer,
            }
            intr.atomic_add(&device_impl.mapped_buffers, 1)
            buffer_use = {.Copy_Dst}
        }
    } else if .Map_Write in resolved.usage || .Map_Read in resolved.usage {
        // Host-mappable buffers start zero-filled and initialized.
        zero_allocation = true
        buffer_use = {.Map_Write}
    } else if resolved.tail_start != resolved.size {
        // A non-visible buffer with allocation padding schedules the padding
        // clear through the backend, when it has a raw primitive for it.
        if clear := api.buffer_clear_initialization_range; clear != nil {
            if device_impl.tracks_resources {
                sync.guard(&device_impl.trackers_mtx)
                device_buffer_tracker_insert_single(
                    &device_impl.trackers.buffers,
                    buffer_impl.tracker_index,
                    buffer,
                    {.Copy_Dst},
                )
            }
            clear(buffer, resolved.tail_start, resolved.size - resolved.tail_start, loc)
            return buffer
        }
    }

    if zero_allocation {
        zero := api.buffer_zero_initialization
        if zero == nil || !zero(buffer, 0, resolved.size, loc) {
            api.buffer_release(buffer, loc)
            return {}
        }
        buffer_init_tracker_mark_initialized(&buffer_impl.init, 0, resolved.size)
    }

    if map_visible_at_end {
        if resolved.visible_size > 0 {
            mapped_ptr := api.buffer_map_sync(
                buffer,
                .Write,
                0,
                uint(resolved.visible_size),
                loc,
            )
            if mapped_ptr == nil {
                api.buffer_release(buffer, loc)
                return {}
            }
        } else {
            buffer_impl.map_state = Buffer_Map_State_Active {
                ptr         = nil,
                is_coherent = true,
                range       = {0, 0},
                mode        = .Write,
            }
            intr.atomic_add(&device_impl.mapped_buffers, 1)
        }
    }

    if device_impl.tracks_resources {
        sync.guard(&device_impl.trackers_mtx)
        device_buffer_tracker_insert_single(
            &device_impl.trackers.buffers,
            buffer_impl.tracker_index,
            buffer,
            buffer_use,
        )
    }
    return buffer
}

/*
Describes a `Buffer` with data.
*/
Buffer_Data_Descriptor :: struct {
    // Debug label of a buffer.
    label: string,
    // Usages of a buffer. If the buffer is used in any way that isn't specified
    // here, the operation will panic.
    //
    // Specifying only usages the application will actually perform may increase
    // performance. Additionally, some backends restrict `Index` buffers that
    // also have other usages; see `Unrestricted_Index_Buffer`.
    usage: Buffer_Usages,
}

/*
Creates a new `Buffer` with data from a slice.

Inputs:

- `device`: Device that will own the buffer.
- `descriptor`: Optional label and usage for the new buffer.
- `data`: Slice copied into the buffer.

Returns:

- The new mapped-and-unmapped `Buffer`, or `{}` when creation fails.
*/
device_create_buffer_with_data_slice :: proc(
    device: Device,
    descriptor: Buffer_Data_Descriptor,
    data: []$T,
    loc := #caller_location,
) -> (
    buf: Buffer,
) {
    size := u64(size_of(T) * len(data))
    // Create the buffer mapped so the copy can go through host memory.
    buf = device_create_buffer(device, {
        label              = descriptor.label,
        usage              = descriptor.usage,
        size               = size,
        mapped_at_creation = true,
    })
    if buf == {} {
        return
    }
    // Zero-length data still needs to release the mapped state.
    if len(data) == 0 {
        buffer_unmap(buf)
        return
    }

    mapping := buffer_get_mapped_range_slice(buf, 0, T, len(data))
    copy(mapping, data)

    buffer_unmap(buf)
    return
}

/*
Creates a new `Buffer` with data from any type that is not sliceable.

Inputs:

- `device`: Device that will own the buffer.
- `descriptor`: Optional label and usage for the new buffer.
- `data`: Value copied into the buffer.

Returns:

- The new mapped-and-unmapped `Buffer`, or `{}` when creation fails.
*/
device_create_buffer_with_data_typed :: proc(
    device: Device,
    descriptor: Buffer_Data_Descriptor,
    data: $T,
    loc := #caller_location,
) -> (
    buf: Buffer,
) where !intr.type_is_sliceable(T) {
    // Create the buffer mapped so the value can be written directly.
    buf = device_create_buffer(device, Buffer_Descriptor {
        label              = descriptor.label,
        usage              = descriptor.usage,
        size               = size_of(T),
        mapped_at_creation = true,
    })
    if buf == {} {
        return
    }
    // Zero-sized values still need to release the mapped state.
    if size_of(T) == 0 {
        buffer_unmap(buf)
        return
    }

    mapping := buffer_get_mapped_range_typed(buf, 0, T)
    mapping^ = data

    buffer_unmap(buf)
    return
}

/*
Creates a `Buffer` with data.

The buffer is created mapped, filled from `data`, and then unmapped.

Inputs:

- `device`: Device that will own the buffer.
- `descriptor`: Optional label and usage for the new buffer.
- `data`: Slice or value copied into the buffer.

Returns:

- The new `Buffer`, or `{}` when creation fails.
*/
device_create_buffer_with_data :: proc {
    device_create_buffer_with_data_slice,
    device_create_buffer_with_data_typed,
}

/*
Destroys the associated native resources as soon as possible.

Inputs:

- `buffer`: Buffer whose native allocation is destroyed.

Note:

- Destroying `{}` is a no-op.
*/
buffer_destroy :: proc(buffer: Buffer, loc := #caller_location) {
    // Empty handles carry no native resources to destroy.
    if buffer == {} {
        return
    }
    api := _device_get_device_api_impl(buffer.device, loc)
    // Let the backend release native memory early.
    api.buffer_destroy(buffer, loc)
}

/*
Flushes host writes in the given range to the GPU.

Only meaningful for mapped buffers backed by non-coherent memory.

Inputs:

- `buffer`: Mapped buffer receiving the flush.
- `offset`: Byte offset of the range start.
- `size`: Byte length of the flushed range.
*/
buffer_flush_mapped_ranges :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    loc := #caller_location,
) {
    // Empty handles carry no mapping state.
    if buffer == {} {
        return
    }
    api := _device_get_device_api_impl(buffer.device, loc)
    // Backend flushes the requested mapped range.
    api.buffer_flush_mapped_ranges(buffer, offset, size, loc)
}

/*
Gain read-only access to the pointer of a mapped `Buffer`.

`offset` must be a multiple of `MAP_ALIGNMENT`, `size` must be a multiple of
4, and `size == 0` means "until the end of the mapped range". The range must
lie within the currently mapped region. This works for both read and write
mappings, and for buffers mapped at creation. Returns `nil` when the buffer
is not mapped or the range is invalid.

Overlapping mapped ranges are not tracked; the caller must avoid aliasing
them.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset into the mapped range.
- `size`: Byte length, or `0` for the rest of the mapped range.

Returns:

- Pointer to the mapped bytes, or `nil` when unavailable.
*/
buffer_get_const_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = 0,
    loc := #caller_location,
) -> rawptr {
    api := _device_get_device_api_impl(buffer.device, loc)
    return api.buffer_get_const_mapped_range(buffer, offset, size, loc)
}

/*
Gain read/write access to the pointer of a mapped `Buffer`.

`offset` must be a multiple of `MAP_ALIGNMENT`, `size` must be a multiple of
4, and `size == 0` means "until the end of the mapped range". The range must
lie within the currently mapped region. The buffer must be mapped for
writing, or mapped at creation. Returns `nil` when the buffer is read-only
mapped or the range is invalid.

Overlapping mapped ranges are not tracked; the caller must avoid aliasing
them.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset into the mapped range.
- `size`: Byte length, or `0` for the rest of the mapped range.

Returns:

- Pointer to the writable mapped bytes, or `nil` when unavailable.
*/
buffer_get_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = 0,
    loc := #caller_location,
) -> rawptr {
    api := _device_get_device_api_impl(buffer.device, loc)
    return api.buffer_get_mapped_range(buffer, offset, size, loc)
}

/*
Returns the current mapping state of the buffer.

A buffer created with `mapped_at_creation` is `Mapped` until it is unmapped.
A buffer with a pending `buffer_map_async()` is `Pending`.

Inputs:

- `buffer`: Buffer whose map state is queried.

Returns:

- The current `Buffer_Map_State`.
*/
buffer_get_map_state :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Map_State {
    api := _device_get_device_api_impl(buffer.device, loc)
    // Query the backend-owned mapping state.
    return api.buffer_get_map_state(buffer, loc)
}

/*
Returns the size of the buffer in bytes, as requested when creating it.

Inputs:

- `buffer`: Buffer whose visible size is queried.

Returns:

- Requested buffer size in bytes.
*/
buffer_get_size :: proc(buffer: Buffer, loc := #caller_location) -> u64 {
    api := _device_get_device_api_impl(buffer.device, loc)
    return api.buffer_get_size(buffer, loc)
}

/*
Returns the allowed usages for this `Buffer`.

This is always equal to the `usage` specified when creating the buffer.

Inputs:

- `buffer`: Buffer whose public usage set is queried.

Returns:

- Public usage mask requested at creation.
*/
buffer_get_usage :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Usages {
    api := _device_get_device_api_impl(buffer.device, loc)
    return api.buffer_get_usage(buffer, loc)
}

/*
Asynchronously maps a range of the buffer for host access.

`mode` must be permitted by the buffer's usages (`Map_Read` for `.Read`,
`Map_Write` for `.Write`). `offset` must be a multiple of `MAP_ALIGNMENT`,
`size` must be a multiple of 4, and `size == 0` means "until the end of the
buffer". The range must lie within the buffer, and the buffer must not
already be mapped or have a pending mapping.

Pending host writes to the buffer are submitted first. The mapping completes
after that work and any earlier queue work has finished, when the returned
`Future` is resolved by `instance_wait_any()`; `callback_info` is invoked at
that point. No callback is invoked if the request fails validation.

Inputs:

- `buffer`: Buffer to map.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset of the range start.
- `size`: Byte length, or `0` for the rest of the buffer.
- `callback_info`: Callback and userdata notified on completion.

Returns:

- A `Future` that resolves with the mapping result.
*/
buffer_map_async :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    callback_info: Buffer_Map_Callback_Info,
    loc := #caller_location,
) -> Future {
    api := _device_get_device_api_impl(buffer.device, loc)
    // Backend starts the asynchronous mapping request.
    return api.buffer_map_async(buffer, mode, offset, size, callback_info, loc)
}

/*
Maps a range of the buffer synchronously and returns a pointer to it.

Blocks until the mapping is usable. For a read mapping that means work already
submitted against the buffer has completed, so the pointer sees its results. A
write mapping only needs host access and does not drain the queue.
`size == 0` means "until the end of the buffer".

Inputs:

- `buffer`: Buffer to map.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset of the range start.
- `size`: Byte length, or `0` for the rest of the buffer.

Returns:

- Pointer to the mapped range, or `nil` when mapping fails.
*/
buffer_map_sync :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    loc := #caller_location,
) -> rawptr {
    api := _device_get_device_api_impl(buffer.device, loc)
    // Backend performs or waits for the mapping.
    return api.buffer_map_sync(buffer, mode, offset, size, loc)
}

/*
Copies data out of a mapped buffer range into `data`.

Works with both read and write mappings, and with buffers mapped at creation.

Inputs:

- `buffer`: Mapped buffer to read.
- `offset`: Byte offset within the mapped range.
- `data`: Destination pointer for the copied bytes.
- `size`: Number of bytes to copy.

Returns:

- Status of the mapped-range read.
*/
buffer_read_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    api := _device_get_device_api_impl(buffer.device, loc)
    return api.buffer_read_mapped_range(buffer, offset, data, size, loc)
}

/*
Unmaps the buffer from host memory.

This terminates the effect of all previous `buffer_map_async()` operations
and makes the buffer available for use by the GPU again.

Inputs:

- `buffer`: Buffer to unmap.
*/
buffer_unmap :: proc(buffer: Buffer, loc := #caller_location) {
    // Empty handles carry no mapping state.
    if buffer == {} {
        return
    }
    api := _device_get_device_api_impl(buffer.device, loc)
    // Backend releases the host mapping and flushes deferred writes.
    api.buffer_unmap(buffer, loc)
}

/*
Copies `data` into a mapped buffer range.

The buffer must be mapped for writing, or mapped at creation.

Inputs:

- `buffer`: Mapped buffer to write.
- `offset`: Byte offset within the mapped range.
- `data`: Source pointer for the bytes to copy.
- `size`: Number of bytes to copy.

Returns:

- Status of the mapped-range write.
*/
buffer_write_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    api := _device_get_device_api_impl(buffer.device, loc)
    return api.buffer_write_mapped_range(buffer, offset, data, size, loc)
}

/*
Gain read-only access to the slice bytes of a mapped `Buffer`.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset into the mapped range.
- `size`: Byte length, or `0` for the rest of the mapped range.

Returns:

- Read-only byte slice over the mapped range.
*/
buffer_get_const_mapped_range_bytes :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = 0,
) -> []byte {
    resolved := resolve_mapped_range_size(buffer_get_size(buffer), size, offset)
    return ([^]byte)(buffer_get_const_mapped_range(buffer, offset, uint(resolved)))[:int(resolved)]
}

/*
Gain read-only access to the typed data of a mapped `Buffer`.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset into the mapped range.
- `T`: Value type to view at `offset`.

Returns:

- Read-only pointer to the typed data.
*/
buffer_get_const_mapped_range_typed :: proc(
    buffer: Buffer,
    offset: uint,
    $T: typeid,
) -> ^T where !intr.type_is_sliceable(T) {

    return (^T)(buffer_get_const_mapped_range(buffer, offset, size_of(T)))
}

/*
Gain read-only access to the slice data of a mapped `Buffer`.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset into the mapped range.
- `length`: Number of `T` elements in the slice.
- `T`: Element type of the slice.

Returns:

- Read-only slice over the mapped typed data.
*/
buffer_get_const_mapped_range_slice :: proc(
    buffer: Buffer,
    offset: uint,
    length: uint,
    $T: typeid,
) -> []T {
    return ([^]T)(buffer_get_const_mapped_range(buffer, offset, size_of(T) * length))[:length]
}

/*
Gain read/write access to the slice bytes of a mapped `Buffer`.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset into the mapped range.
- `size`: Byte length, or `0` for the rest of the mapped range.

Returns:

- Writable byte slice over the mapped range.
*/
buffer_get_mapped_range_bytes :: proc(buffer: Buffer, offset: uint = 0, size: uint = 0) -> []byte {
    resolved := resolve_mapped_range_size(buffer_get_size(buffer), size, offset)
    return ([^]byte)(buffer_get_mapped_range(buffer, offset, uint(resolved)))[:int(resolved)]
}

/*
Gain read/write access to the typed data of a mapped `Buffer`.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset into the mapped range.
- `T`: Value type to view at `offset`.

Returns:

- Writable pointer to the typed data.
*/
buffer_get_mapped_range_typed :: proc(
    buffer: Buffer,
    offset: uint,
    $T: typeid,
) -> ^T where !intr.type_is_sliceable(T) {

    return (^T)(buffer_get_mapped_range(buffer, offset, size_of(T)))
}

/*
Gain read/write access to the slice data of a mapped `Buffer`.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset into the mapped range.
- `T`: Element type of the slice.
- `length`: Number of `T` elements in the slice.

Returns:

- Writable slice over the mapped typed data.
*/
buffer_get_mapped_range_slice :: proc(
    buffer: Buffer,
    offset: uint,
    $T: typeid,
    length: uint,
) -> []T {
    return ([^]T)(buffer_get_mapped_range(buffer, offset, size_of(T) * length))[:length]
}

/*
Returns the `Buffer`'s debug label.

The string is owned by the buffer and stays valid until the next
`buffer_set_label()` or until the buffer is released.

Inputs:

- `buffer`: Buffer whose label is queried.

Returns:

- The buffer's current debug label.
*/
buffer_get_label :: proc(buffer: Buffer, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(buffer.device, loc)
    // The backend owns the label storage for the buffer.
    return api.buffer_get_label(buffer, loc)
}

/*
Sets the `Buffer`'s debug label.

The buffer keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `buffer`: Buffer whose label is updated.
- `label`: New debug label.
*/
buffer_set_label :: proc(buffer: Buffer, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(buffer.device, loc)
    // Let the backend copy the label into buffer-owned storage.
    api.buffer_set_label(buffer, label, loc)
}

/*
Increments the `Buffer` reference counter.

Inputs:

- `buffer`: Buffer receiving another reference.
*/
buffer_add_ref :: proc(buffer: Buffer, loc := #caller_location) {
    api := _device_get_device_api_impl(buffer.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.buffer_add_ref(buffer, loc)
}

/*
Decrements the `Buffer` reference counter, destroying it at zero.

Inputs:

- `buffer`: Buffer whose reference is released.
*/
buffer_release :: proc(buffer: Buffer, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if buffer == {} {
        return
    }
    api := _device_get_device_api_impl(buffer.device, loc)
    // Let the backend drop its reference and free at zero.
    api.buffer_release(buffer, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Validated, padded form of a `Buffer_Descriptor` shared by the buffer backends.

`size` is the allocation size after alignment and the optional vertex extra
byte, while `visible_size` is the requested application size. `tail_start` is
where padding past the visible range begins, `usage` is the internal usage set
with implicit copy and query bits already included, and `public_usage` is the
caller-visible usage mask.
*/
Buffer_Descriptor_Impl :: struct {
    // Debug label copied from the public descriptor.
    label:              string,
    // Allocation size and requested application-visible size.
    size:               u64,
    visible_size:       u64,
    tail_start:         u64,
    // Internal usage set and caller-visible usage mask.
    usage:              Buffer_Uses,
    public_usage:       Buffer_Usages,
    mapped_at_creation: bool,
}

/*
Shared buffer state embedded at the start of every native buffer implementation.
*/
_Buffer_Impl :: struct {
    // Backend device that owns the buffer.
    device:        Device,
    size:          u64,
    visible_size:  u64,
    // Tracker slot and mapping state.
    tracker_index: Tracker_Index,
    map_state:     Buffer_Map_State_Impl,
    // Internal and public usage sets.
    usage:         Buffer_Uses,
    // Application-requested usage mask, separate from implicit internal uses.
    public_usage:  Buffer_Usages,
    // Mapping and allocation state.
    mapped_ptr:    rawptr,
    is_coherent:   bool,
    destroyed:     bool,
    // Memory-initialisation state: which byte ranges hold defined contents.
    init:          Buffer_Init_Tracker,
    ref:           Ref_Count_Type,
}

/*
Returns the concrete implementation behind a `Buffer` handle.

Inputs:

- `buffer`: Non-empty buffer handle.

Returns:

- The backend-specific implementation header.
*/
_buffer_get_internal_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(buffer != {}, "invalid buffer", loc)
    api := _device_get_device_api_impl(buffer.device, loc)
    return api.buffer_get_internal_impl(buffer, loc)
}

/*
Returns shared buffer metadata when `buffer` is live, or nil.

Inputs:

- `buffer`: Public buffer handle to resolve.

Returns:

- Shared buffer header, or `nil` when the handle is stale or foreign.
*/
_buffer_lookup_internal_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if buffer == {} || buffer.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(buffer.device, loc)
    lookup := api.buffer_get_internal_impl_if_valid
    // Backends without metadata parity cannot answer the safe lookup.
    if lookup == nil {
        return nil
    }
    return lookup(buffer, loc)
}

/*
Returns the shared tracker index assigned to `buffer`.

Inputs:

- `buffer`: Buffer whose tracker index is queried.

Returns:

- The resource tracker index for the buffer.
*/
_buffer_tracker_index :: proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> Tracker_Index {
    return _buffer_get_internal_impl(buffer, loc).tracker_index
}
