#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "core:log"
import "core:mem"
import "core:strings"
import gl "lib/gl"

/*
WebGL2 buffer creation, host shadow mirroring and mapping.

Every GLES buffer keeps a host shadow that mirrors the GL buffer contents, so
mapped ranges are plain pointers into that shadow. Writes are uploaded to the GL
buffer on unmap or on an explicit flush, and the map state machine follows the
shared buffer-map states (idle, active, pending and creation-mapped).
*/

/*
State for one WebGL2 buffer.

Wraps the shared buffer metadata with the GL buffer name, its bind target, the
host shadow mirror and the cached mapping bookkeeping.
*/
GL_Buffer_Impl :: struct {
    // Shared buffer fields: device, sizes, tracker slot, usage and map state.
    using base:      _Buffer_Impl,
    // Key of this buffer in the device buffer table.
    handle:          GL_Buffer_Handle,
    // Owned debug label text.
    label:           string,
    // Native WebGL2 buffer object; zero once destroyed.
    gl_buffer:       gl.Buffer,
    // GL bind target (`ARRAY_BUFFER` or `ELEMENT_ARRAY_BUFFER`).
    target:          u32,
    // Host mirror of the GL buffer contents.
    shadow:          []u8,
    // Whether the host shadow is currently mapped for the application.
    mapped:          bool,
    // Byte offset of the active mapping inside the shadow.
    mapped_start:    u64,
    // Byte length of the active mapping.
    mapped_size:     u64,
    // Direction of the active mapping.
    mapped_mode:     Map_Mode,
    // Whether the active mapping accepts host writes and flushes.
    mapped_writable: bool,
    // Whether GPU writes may have left the host shadow stale.
    gpu_written:     bool,
}

/*
Resolves a buffer handle to its WebGL2 implementation.

Inputs:

- `buffer`: Buffer handle to look up.

Returns:

- Pointer to the live `GL_Buffer_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_buffer_get_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^GL_Buffer_Impl {
    // Resolve through the owning device's buffer table.
    device_impl := gl_device_get_impl(buffer.device, loc)
    return get_handle_impl(&device_impl.buffers, buffer.handle, loc)
}

/*
Returns the shared `_Buffer_Impl` portion of a buffer.

Inputs:

- `buffer`: Buffer handle to resolve.

Returns:

- Pointer to the shared buffer header.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_buffer_get_internal_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gl_buffer_get_impl(buffer, loc).base
}

/*
Returns shared buffer metadata when `buffer` is live, or nil for a stale handle.

Inputs:

- `buffer`: Public buffer handle to resolve.

Returns:

- The shared buffer header, or `nil` when the handle is empty, device-less or
  stale.

Note:

- Probes the device table without panicking.
*/
@(require_results)
gl_buffer_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    // Empty or device-less handles cannot name a live buffer.
    if buffer == {} || buffer.device == nil {
        return nil
    }
    device_impl := gl_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(GL_Buffer_Handle, buffer.handle),
    )
    // Stale handles resolve to nil.
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Zeroes an initialization range of a GLES buffer's host shadow and GPU copy.

Inputs:

- `buffer`: Buffer whose range is zeroed.
- `offset`: Byte offset of the range start.
- `size`: Byte length of the range.

Returns:

- `true` when the range was zeroed (or `size == 0`); `false` when the range
  falls outside the host shadow.

Note:

- The shadow is zeroed first so later uploads of the same range stay consistent.
- Panics when the handle is stale; core only calls this during buffer creation.
*/
gl_buffer_zero_initialization :: proc(
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> bool {
    device_impl := gl_device_get_impl(buffer.device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    impl := gl_buffer_get_impl(buffer, loc)
    // Reject ranges outside the host shadow mirror.
    start := int(offset)
    end := start + int(size)
    if start < 0 || end > len(impl.shadow) {
        return false
    }
    if size > 0 {
        // Zero the shadow slice, then push the same range to the GL buffer.
        mem.zero(raw_data(impl.shadow[start:end]), int(size))
        gl_buffer_upload_range(impl, offset, size)
    }
    return true
}

/*
Uploads one byte range of the host shadow to the GL buffer.

Inputs:

- `impl`: Buffer whose shadow range is uploaded.
- `offset`: Byte offset of the range start.
- `size`: Byte length of the range.

Note:

- Ignores nil, destroyed or unallocated buffers and out-of-bounds ranges.
- Leaves the buffer bound to `impl.target`; callers unbind when they are done.
*/
gl_buffer_upload_range :: proc(impl: ^GL_Buffer_Impl, offset: u64, size: u64) {
    // Destroyed buffers and empty ranges have nothing to upload.
    if impl == nil || impl.destroyed || impl.gl_buffer == 0 || size == 0 {
        return
    }
    start := int(offset)
    end := int(offset + size)
    // Skip ranges that fall outside the host shadow mirror.
    if start < 0 || end > len(impl.shadow) || start >= end {
        return
    }
    gl.bind_buffer(impl.target, impl.gl_buffer)
    gl.buffer_sub_data_u8_slice(impl.target, i32(offset), impl.shadow[start:end])
}

/*
Reads a GL buffer range through `glMapBufferRange`.

Inputs:

- `impl`: Buffer implementation whose GL range is read.
- `dst`: Destination slice receiving the bytes.

Returns:

- `true` when the range was mapped and copied; `false` when mapping failed or
  the buffer has no GL storage.

Note:

- `glMapBufferRange` needs a non-zero length and a bound buffer; the previous
  binding is restored on both success and failure.
- Used when `glGetBufferSubData` is unavailable, such as GLES 3.0/3.1.
*/
@(require_results)
gl_buffer_readback_via_map_impl :: proc(
    impl: ^GL_Buffer_Impl,
    dst: []u8,
    loc := #caller_location,
) -> bool {
    if impl == nil || impl.destroyed || impl.gl_buffer == 0 {
        return false
    }
    if len(dst) == 0 {
        return true
    }
    if len(dst) > int(max(i32)) {
        log.errorf("GLES: mapped buffer readback exceeds the i32 map length", location = loc)
        return false
    }
    target := impl.target
    if target == u32(gl.ELEMENT_ARRAY_BUFFER) {
        target = gl.ARRAY_BUFFER
    }
    previous := gl.get_buffer_binding(target)
    gl.bind_buffer(target, impl.gl_buffer)
    ptr := gl.map_buffer_range(target, 0, i32(len(dst)), gl.MAP_READ_BIT)
    if ptr == nil {
        gl.bind_buffer(target, previous)
        log.errorf(
            "GLES: glMapBufferRange readback failed for %d bytes",
            len(dst),
            location = loc,
        )
        return false
    }
    copy(dst, (cast([^]u8)ptr)[:len(dst)])
    gl.unmap_buffer(target)
    gl.bind_buffer(target, previous)
    return true
}

/*
Reads bytes from a buffer through the `glMapBufferRange` fallback path.

Inputs:

- `buffer`: Public buffer handle to read.
- `dst`: Destination slice receiving the GL buffer contents starting at offset 0.

Returns:

- `true` when the GL buffer was mapped and read into `dst`.
*/
@(require_results)
gl_buffer_readback_via_map :: proc(
    buffer: Buffer,
    dst: []u8,
    loc := #caller_location,
) -> bool {
    device_impl := gl_device_get_impl(buffer.device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    impl := gl_buffer_get_impl(buffer, loc)
    return gl_buffer_readback_via_map_impl(impl, dst, loc)
}

/*
Refreshes the host shadow from the GL buffer after GPU-side writes.
*/
gl_buffer_sync_from_gpu :: proc(impl: ^GL_Buffer_Impl, loc := #caller_location) {
    if impl == nil || impl.destroyed || impl.gl_buffer == 0 || !impl.gpu_written {
        return
    }
    if len(impl.shadow) == 0 || impl.mapped {
        impl.gpu_written = false
        return
    }
    device_impl := gl_device_get_impl(impl.device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    if gl.has_get_buffer_sub_data() {
        target := impl.target
        if target == u32(gl.ELEMENT_ARRAY_BUFFER) {
            target = gl.ARRAY_BUFFER
        }
        gl.bind_buffer(target, impl.gl_buffer)
        gl.get_buffer_sub_data(target, 0, impl.shadow)
        gl.bind_buffer(target, {})
        impl.gpu_written = false
    } else if gl_buffer_readback_via_map_impl(impl, impl.shadow, loc) {
        impl.gpu_written = false
    }
}

/*
Uploads the whole host shadow to the GL buffer.

Inputs:

- `impl`: Buffer whose shadow is uploaded.

Note:

- Ignores nil, destroyed, unallocated or empty buffers.
*/
gl_buffer_upload_all :: proc(impl: ^GL_Buffer_Impl) {
    // Destroyed buffers and empty shadows have nothing to upload.
    if impl == nil || impl.destroyed || impl.gl_buffer == 0 {
        return
    }
    size := u64(len(impl.shadow))
    if size == 0 {
        return
    }
    gl_buffer_upload_range(impl, 0, size)
}

/*
Uploads the whole host shadow and releases the GL buffer binding.

Inputs:

- `impl`: Buffer whose writes are flushed.

Note:

- Used when a write mapping ends so the GL copy matches the shadow again.
*/
gl_buffer_flush_write :: proc(impl: ^GL_Buffer_Impl, loc := #caller_location) {
    // Destroyed buffers have no GL object left to update.
    if impl == nil || impl.destroyed || impl.gl_buffer == 0 {
        return
    }
    gl_buffer_upload_all(impl)
    // Do not leave the buffer bound to the shared bind point.
    gl.bind_buffer(impl.target, {})
}

/*
Creates a WebGL2 buffer and its host shadow mirror.

Inputs:

- `device`: Device that will own the buffer.
- `descriptor`: Resolved buffer descriptor with alignment-padded size, visible
  size, usage sets and optional label.

Returns:

- A new `Buffer` handle, or `{}` when GL buffer creation or allocation fails.

Note:

- Buffers with the `.Index` public usage bind to `ELEMENT_ARRAY_BUFFER`, all
  others bind to `ARRAY_BUFFER`.
- The GL buffer is allocated with `DYNAMIC_DRAW` and never left bound.
- Core assigns the tracker index after this proc returns.
*/
@(require_results)
gl_create_buffer :: proc(
    device: Device,
    descriptor: Buffer_Descriptor_Impl,
    loc := #caller_location,
) -> Buffer {
    device_impl := gl_device_get_impl(device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    actual_size := descriptor.size
    // Index buffers need the element-array target, everything else uses arrays.
    target := u32(gl.ARRAY_BUFFER)
    if .Index in descriptor.public_usage {
        target = gl.ELEMENT_ARRAY_BUFFER
    }

    // Create and size the native GL buffer.
    gl_buffer := gl.create_buffer()
    if gl_buffer == 0 {
        gpu_report_validation_error(device, "failed to create GL buffer", loc)
        return {}
    }
    gl.bind_buffer(target, gl_buffer)
    gl.buffer_data_size(target, i32(actual_size), gl.DYNAMIC_DRAW)
    gl.bind_buffer(target, {})

    // Allocate the host shadow that mirrors the GL buffer contents.
    shadow := make([]u8, int(actual_size), device_impl.allocator)
    impl, handle := add_impl(&device_impl.buffers, GL_Buffer_Impl {
        base = _Buffer_Impl {
            device       = device,
            size         = actual_size,
            visible_size = descriptor.visible_size,
            map_state    = Buffer_Map_State_Idle{},
            usage        = descriptor.usage,
            public_usage = descriptor.public_usage,
            is_coherent  = true,
        },
        handle = {},
        gl_buffer = gl_buffer,
        target = target,
        shadow = shadow,
    })
    // Roll back the GL object and shadow when the table insert fails.
    if impl == nil {
        gl.delete_buffer(gl_buffer)
        delete(shadow, device_impl.allocator)
        return {}
    }
    impl.handle = handle
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Buffer, device, handle)
}

/*
Releases the native GL buffer early while keeping the handle valid.

Inputs:

- `buffer`: Buffer whose native storage is destroyed.

Note:

- Empty, stale and already-destroyed handles are ignored without panicking.
- A live or pending mapping is completed first so the shadow stays coherent.
- The shadow, label, tracker index and table entry stay alive until the last
  `gl_buffer_release`.
*/
gl_buffer_destroy :: proc(buffer: Buffer, loc := #caller_location) {
    // Empty handles name no live buffer.
    if buffer == {} {
        return
    }
    device_impl := gl_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(GL_Buffer_Handle, buffer.handle),
    )
    // Probe without panicking; repeated destroys are harmless.
    if impl == nil || impl.destroyed {
        return
    }
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Finish any live or pending mapping before dropping the GL object.
    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Idle:
    case:
        gl_buffer_unmap_internal(buffer, loc)
    }
    impl.mapped = false
    impl.mapped_ptr = nil
    impl.map_state = Buffer_Map_State_Idle{}
    impl.destroyed = true
    // Delete the native buffer and clear the cached name.
    if impl.gl_buffer != 0 {
        gl.delete_buffer(impl.gl_buffer)
        impl.gl_buffer = 0
    }
}

/*
Resolves a validated pointer into the buffer's current mapping.

Inputs:

- `buffer`: Buffer whose mapping is accessed.
- `offset`: Byte offset inside the mapped region.
- `size`: Byte length, `0` or `WHOLE_MAP_SIZE` for the rest of the mapping.
- `writable`: Whether the caller may write through the returned pointer.

Returns:

- The mapped pointer and `true`, or nil and `false` when validation fails.

Note:

- Reports validation errors for stale, destroyed, unmapped, pending or
  read-only-mapped buffers instead of returning a pointer.
- Offsets must be a multiple of 8 and sizes a multiple of 4.
*/
@(private = "file")
gl_buffer_mapped_range_checked :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    writable: bool,
    loc := #caller_location,
) -> (
    rawptr,
    bool,
) {
    device_impl := gl_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(GL_Buffer_Handle, buffer.handle),
    )
    // Stale and destroyed handles cannot serve a mapped range.
    if impl == nil {
        gpu_report_validation_error(buffer.device, "buffer is not a live handle", loc)
        return nil, false
    }
    if impl.destroyed {
        gpu_report_validation_error(buffer.device, "buffer has been destroyed", loc)
        return nil, false
    }

    // Derive the mapped region and base pointer from the current map state.
    mapped_start, mapped_end: u64
    base: rawptr
    switch state in impl.map_state {
    case Buffer_Map_State_Active:
        // A read-only mapping cannot satisfy a writable range request.
        if writable && state.mode == .Read {
            gpu_report_validation_error(
                buffer.device,
                "buffer is mapped for reading only; use buffer_get_const_mapped_range",
                loc,
            )
            return nil, false
        }
        mapped_start = state.range.start
        mapped_end = state.range.end
        base = state.ptr
    case Buffer_Map_State_Waiting:
        gpu_report_validation_error(buffer.device, "buffer is waiting on a pending mapping", loc)
        return nil, false
    case Buffer_Map_State_Init:
        // A creation mapping without Map_Write exposes the staging buffer over
        // the application-visible range.
        mapped_start = 0
        mapped_end = impl.visible_size
        base = state.staging_buffer.ptr
    case Buffer_Map_State_Idle:
        gpu_report_validation_error(buffer.device, "buffer is not mapped", loc)
        return nil, false
    }

    // Validate alignment, WHOLE_MAP_SIZE resolution and mapped-region bounds.
    valid := true
    valid &= gpu_validate(
        buffer.device,
        offset % 8 == 0,
        "mapped range offset must be a multiple of 8",
        loc,
    )
    valid &= gpu_validate(
        buffer.device,
        size == WHOLE_MAP_SIZE || size % 4 == 0,
        "mapped range size must be a multiple of 4",
        loc,
    )

    resolved_size := u64(size)
    if (size == 0 || size == WHOLE_MAP_SIZE) && u64(offset) <= impl.visible_size {
        resolved_size = impl.visible_size - u64(offset)
    }
    valid &= gpu_validate(
        buffer.device,
        u64(offset) >= mapped_start &&
        u64(offset) <= mapped_end &&
        resolved_size <= mapped_end - u64(offset),
        "mapped range is outside the mapped region",
        loc,
    )
    if !valid {
        return nil, false
    }
    // A mapping without a backing pointer is valid but has nothing to expose.
    if base == nil {
        return nil, true
    }
    return rawptr(uintptr(base) + uintptr(u64(offset) - mapped_start)), true
}

/*
Returns a read-only pointer into the buffer's current mapping.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset within the mapped range.
- `size`: Requested byte size or `WHOLE_MAP_SIZE`/zero.

Returns:

- Pointer into the mapped range, or `nil` when unavailable.
*/
gl_buffer_get_const_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    // Read-only access is legal for both read and write mappings.
    ptr, ok := gl_buffer_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return nil
    }
    return ptr
}

/*
Returns a writable pointer into the buffer's current mapping.

Inputs:

- `buffer`: Mapped buffer to access.
- `offset`: Byte offset within the mapped range.
- `size`: Requested byte size or `WHOLE_MAP_SIZE`/zero.

Returns:

- Pointer into the mapped range, or `nil` when unavailable.
*/
gl_buffer_get_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    // Writable access requires a write mapping or a creation mapping.
    ptr, ok := gl_buffer_mapped_range_checked(buffer, offset, size, true, loc)
    if !ok {
        return nil
    }
    return ptr
}

/*
Returns the public map state of a buffer.

Inputs:

- `buffer`: Buffer handle to inspect.

Returns:

- `.Mapped` for initial or active mappings, `.Pending` for a pending async
  mapping, or `.Unmapped` for idle and stale handles.

Note:

- Stale and destroyed handles read as unmapped without panicking.
*/
gl_buffer_get_map_state :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Map_State {
    device_impl := gl_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(GL_Buffer_Handle, buffer.handle),
    )
    // Stale or destroyed buffers report as unmapped.
    if impl == nil || impl.destroyed {
        return .Unmapped
    }
    // Translate the internal map state to the public enumeration.
    switch _ in impl.map_state {
    case Buffer_Map_State_Active, Buffer_Map_State_Init:
        return .Mapped
    case Buffer_Map_State_Waiting:
        return .Pending
    case Buffer_Map_State_Idle:
        return .Unmapped
    }
    return .Unmapped
}

/*
Returns the buffer's application-visible size in bytes.

Inputs:

- `buffer`: Buffer handle to inspect.

Returns:

- Size requested when the buffer was created.
*/
gl_buffer_get_size :: proc(buffer: Buffer, loc := #caller_location) -> u64 {
    // The visible size excludes allocation padding and the vertex tail byte.
    impl := gl_buffer_get_impl(buffer, loc)
    return impl.visible_size
}

/*
Returns the buffer's public usage set.

Inputs:

- `buffer`: Buffer handle to inspect.

Returns:

- The public `Buffer_Usages`.
*/
gl_buffer_get_usage :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Usages {
    // Report the application-requested usage, not the internal usage set.
    impl := gl_buffer_get_impl(buffer, loc)
    return impl.public_usage
}

/*
Starts a host mapping of a byte range inside the host shadow.

Inputs:

- `impl`: Buffer whose shadow is mapped.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset of the mapped range.
- `size`: Byte length of the mapped range.
- `writable`: Whether host writes are allowed for this mapping.

Returns:

- `true`; the caller has already validated the range.

Note:

- The shadow is host memory, so the mapping is immediately coherent.
- Callers must have validated the range against the buffer size first.
*/
@(private = "file")
gl_buffer_begin_map :: proc(
    impl: ^GL_Buffer_Impl,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    writable: bool,
) -> bool {
    // Record the mapping window and expose the matching shadow pointer.
    impl.mapped = true
    impl.mapped_start = u64(offset)
    impl.mapped_size = u64(size)
    impl.mapped_mode = mode
    impl.mapped_writable = writable
    ptr := rawptr(uintptr(raw_data(impl.shadow)) + uintptr(offset))
    impl.mapped_ptr = ptr
    impl.map_state = Buffer_Map_State_Active {
        ptr         = ptr,
        is_coherent = true,
        range       = {u64(offset), u64(offset) + u64(size)},
        mode        = mode,
    }
    return true
}

/*
Marks a pending async buffer mapping as ready to resolve.

Inputs:

- `userdata`: Future payload; only map futures are handled.
- `timeout_ns`: Ignored wait budget in nanoseconds.

Returns:

- `true` when a map future was marked ready; `false` for other payloads.

Note:

- WebGL2 submissions are synchronous, so no queue wait is required.
- The future stays in the pending map until the wait loop resolves it.
*/
@(private = "file")
gl_buffer_map_async_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        // WebGL2 submissions are synchronous, so earlier work has already
        // finished when the future is polled.
        device_impl := gl_device_get_impl(data.buffer.device)
        // Publish readiness for the wait loop; unknown ids are left alone.
        _ = gl_instance_future_mark_ready(device_impl.instance, data.future_id)
        _ = timeout_ns
        return true
    }
    return false
}

/*
Completes a pending async buffer mapping and reports it to the callback.

Inputs:

- `userdata`: Future payload holding the map request.

Note:

- Ignores buffers that became stale, were destroyed or were unmapped while the
  request was pending.
- Maps the stored range and invokes the user callback with `.Success`.
*/
@(private = "file")
gl_buffer_map_async_resolve :: proc(userdata: Future_Data) {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        device_impl := gl_device_get_impl(data.buffer.device)
        impl := dhm_get_if_valid(
            &device_impl.buffers,
            unpack_handle(GL_Buffer_Handle, data.buffer.handle),
        )
        // A stale or destroyed buffer has no mapping left to complete.
        if impl == nil || impl.destroyed {
            return
        }
        // Only the mapping that still owns this future id may be resolved.
        state, is_waiting := impl.map_state.(Buffer_Map_State_Waiting)
        if !is_waiting || state.future_id != data.future_id {
            return
        }
        gl_buffer_sync_from_gpu(impl, data.loc)
        gl_buffer_begin_map(impl, data.mode, data.offset, data.size, data.mode == .Write)
        if data.callback_info.callback != nil {
            data.callback_info.callback(
                .Success,
                "",
                data.callback_info.userdata1,
                data.callback_info.userdata2,
            )
        }
    }
}

/*
Starts an asynchronous buffer mapping and returns its future.

Inputs:

- `buffer`: Buffer handle to map.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset of the range start.
- `size`: Byte length, or `0`/`WHOLE_MAP_SIZE` for the rest of the buffer.
- `callback_info`: Callback and userdata notified when the mapping resolves.

Returns:

- A `Future` that resolves with the mapping result, or `{}` when validation
  fails.

Note:

- Requires `[Map_Read]` for read mappings and `[Map_Write]` for write mappings.
- Rejects buffers that already have a mapping or a pending mapping, unaligned
  offsets/sizes and out-of-bounds ranges.
- The buffer is marked pending immediately; no callback runs on failure.
*/
gl_buffer_map_async :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    callback_info: Buffer_Map_Callback_Info,
    loc := #caller_location,
) -> Future {
    device_impl := gl_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(GL_Buffer_Handle, buffer.handle),
    )
    // Stale and destroyed handles cannot be mapped.
    if impl == nil {
        gpu_report_validation_error(buffer.device, "buffer is not a live handle", loc)
        return {}
    }
    if impl.destroyed {
        gpu_report_validation_error(buffer.device, "buffer has been destroyed", loc)
        return {}
    }
    // The mapping direction must be covered by the public usage set.
    valid := true
    if mode == .Read {
        valid &= gpu_validate(
            buffer.device,
            .Map_Read in impl.public_usage,
            "map_async(READ) requires the [Map_Read] usage",
            loc,
        )
    } else {
        valid &= gpu_validate(
            buffer.device,
            .Map_Write in impl.public_usage,
            "map_async(WRITE) requires the [Map_Write] usage",
            loc,
        )
    }
    // Only one mapping or pending mapping may exist at a time.
    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Idle:
    case:
        valid &= gpu_validate(
            buffer.device,
            false,
            "buffer already has a mapping or a pending mapping",
            loc,
        )
    }
    valid &= gpu_validate(
        buffer.device,
        offset % 8 == 0,
        "map_async offset must be a multiple of 8",
        loc,
    )
    valid &= gpu_validate(
        buffer.device,
        size == WHOLE_MAP_SIZE || size % 4 == 0,
        "map_async size must be a multiple of 4",
        loc,
    )
    // Resolve WHOLE_MAP_SIZE/zero from the remaining visible range.
    resolved_size := u64(size)
    if (size == 0 || size == WHOLE_MAP_SIZE) && u64(offset) <= impl.visible_size {
        resolved_size = impl.visible_size - u64(offset)
    }
    valid &= gpu_validate(
        buffer.device,
        u64(offset) <= impl.visible_size && resolved_size <= impl.visible_size - u64(offset),
        "map_async range is out of bounds",
        loc,
    )
    if !valid {
        return {}
    }
    // Mark the buffer pending and register the future that will resolve it.
    instance := device_impl.instance
    future_id := gl_instance_alloc_future_id(instance)
    impl.map_state = Buffer_Map_State_Waiting {
        range = {u64(offset), u64(offset) + resolved_size},
        op = {mode = mode},
        future_id = future_id,
        parent_buffer = buffer,
    }
    impl.mapped = false
    impl.mapped_ptr = nil
    gl_instance_register_future_with_id(instance, future_id, Future_Impl {
        resolve = gl_buffer_map_async_resolve,
        wait = gl_buffer_map_async_wait,
        userdata = Future_Data_For_Map_Buffer_Async {
            buffer        = buffer,
            mode          = mode,
            offset        = offset,
            size          = uint(resolved_size),
            callback_info = callback_info,
            loc           = loc,
            future_id     = future_id,
        },
        poll = true,
        ready = false,
    })
    return Future{id = future_id}
}

/*
Maps a range of the buffer synchronously and returns its pointer.

Inputs:

- `buffer`: Buffer handle to map.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset of the range start.
- `size`: Byte length, or `0`/`WHOLE_MAP_SIZE` for the rest of the buffer.

Returns:

- Pointer into the host shadow, or `nil` when validation fails.

Note:

- An already-active mapping returns its existing pointer unchanged, matching the
  other backends.
- A pending async mapping is reported as a validation error.
- The shadow is host memory, so no queue wait precedes the pointer being usable.
*/
gl_buffer_map_sync :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    loc := #caller_location,
) -> rawptr {
    device_impl := gl_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(GL_Buffer_Handle, buffer.handle),
    )
    // Stale and destroyed handles cannot be mapped.
    if impl == nil {
        gpu_report_validation_error(buffer.device, "buffer is not a live handle", loc)
        return nil
    }
    if impl.destroyed {
        gpu_report_validation_error(buffer.device, "buffer has been destroyed", loc)
        return nil
    }
    // An already-active mapping hands back its existing pointer.
    #partial switch state in impl.map_state {
    case Buffer_Map_State_Active:
        return state.ptr
    case Buffer_Map_State_Waiting:
        gpu_report_validation_error(buffer.device, "buffer is waiting on a pending mapping", loc)
        return nil
    case Buffer_Map_State_Init:
    case Buffer_Map_State_Idle:
    }
    // Validate alignment and range against the visible size.
    valid := true
    valid &= gpu_validate(
        buffer.device,
        offset % 8 == 0,
        "map_sync offset must be a multiple of 8",
        loc,
    )
    valid &= gpu_validate(
        buffer.device,
        size == WHOLE_MAP_SIZE || size % 4 == 0,
        "map_sync size must be a multiple of 4",
        loc,
    )
    resolved_size := u64(size)
    if (size == 0 || size == WHOLE_MAP_SIZE) && u64(offset) <= impl.visible_size {
        resolved_size = impl.visible_size - u64(offset)
    }
    valid &= gpu_validate(
        buffer.device,
        u64(offset) <= impl.visible_size && resolved_size <= impl.visible_size - u64(offset),
        "map_sync range is out of bounds",
        loc,
    )
    if !valid {
        return nil
    }
    gl_buffer_sync_from_gpu(impl, loc)
    gl_buffer_begin_map(impl, mode, offset, uint(resolved_size), mode == .Write)
    return impl.mapped_ptr
}

/*
Ends the current mapping of a buffer.

Inputs:

- `buffer`: Buffer handle to unmap.

Note:

- Empty and stale handles are ignored without panicking.
- A pending async mapping is cancelled by removing its future.
- A creation mapping copies the staged contents into the host shadow and uploads
  the whole buffer.
- A write mapping flushes the shadow back to the GL buffer.
*/
gl_buffer_unmap :: proc(buffer: Buffer, loc := #caller_location) {
    // Empty handles carry no mapping state.
    if buffer == {} {
        return
    }
    device_impl := gl_device_get_impl(buffer.device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    gl_buffer_unmap_internal(buffer, loc)
}

/*
Ends the current mapping of a buffer without locking the GL context.

Note:

- Callers must already hold the instance's context guard.
*/
@(private = "file")
gl_buffer_unmap_internal :: proc(buffer: Buffer, loc := #caller_location) {
    // Empty handles carry no mapping state.
    if buffer == {} {
        return
    }
    device_impl := gl_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(GL_Buffer_Handle, buffer.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    mapping := impl.map_state
    // Reset the cached mapping bookkeeping before finishing the old mapping.
    impl.map_state = Buffer_Map_State_Idle{}
    impl.mapped = false
    impl.mapped_writable = false
    impl.mapped_ptr = nil
    impl.mapped_start = 0
    impl.mapped_size = 0
    switch &state in mapping {
    case Buffer_Map_State_Idle:
        return
    case Buffer_Map_State_Waiting:
        // Cancel the pending future so the wait loop stops tracking it.
        if state.future_id != 0 {
            gl_instance_remove_future(device_impl.instance, state.future_id)
        }
    case Buffer_Map_State_Init:
        // Copy the staged creation contents into the host shadow and upload the
        // whole buffer, then destroy the temporary staging buffer.
        data := staging_buffer_get_data(&state.staging_buffer, loc)
        n := min(len(impl.shadow), len(data))
        if n > 0 {
            copy(impl.shadow[:n], data[:n])
        }
        staging := state.staging_buffer.buffer
        _ = staging_buffer_flush(&state.staging_buffer, loc)
        staging_buffer_uninit(&state.staging_buffer, loc)
        // Uninit only destroys the staging buffer's native storage; drop its
        // handle reference so its shadow, label and table slot are freed too.
        if staging != {} {
            gl_buffer_release(staging, loc)
        }
        if !impl.destroyed {
            gl_buffer_upload_all(impl)
        }
    case Buffer_Map_State_Active:
        // Publish host writes through the shadow mirror.
        if state.mode == .Write && !impl.destroyed {
            gl_buffer_flush_write(impl, loc)
        }
    }
}

/*
Flushes host writes in a mapped range back to the GL buffer.

Inputs:

- `buffer`: Mapped buffer receiving the flush.
- `offset`: Byte offset of the range start.
- `size`: Byte length of the flush, or `0`/`WHOLE_MAP_SIZE` for the whole
  mapping.

Note:

- No-op for unmapped, read-only-mapped, destroyed or stale buffers, because the
  shadow is coherent for reads.
- The flush end is clamped to the host shadow size.
*/
gl_buffer_flush_mapped_ranges :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    loc := #caller_location,
) {
    device_impl := gl_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(GL_Buffer_Handle, buffer.handle),
    )
    // Only writable mappings have host writes worth flushing.
    if impl == nil || impl.destroyed || !impl.mapped || !impl.mapped_writable {
        return
    }
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    start := u64(offset)
    end := u64(offset) + u64(size)
    // A whole-mapping flush ends at the recorded mapping window.
    if size == 0 || size == WHOLE_MAP_SIZE {
        end = impl.mapped_start + impl.mapped_size
    }
    if end > u64(len(impl.shadow)) {
        end = u64(len(impl.shadow))
    }
    if start >= end {
        return
    }
    gl_buffer_upload_range(impl, start, end - start)
    // Do not leave the buffer bound to the shared bind point.
    gl.bind_buffer(impl.target, {})
}

/*
Copies bytes out of a mapped buffer range.

Inputs:

- `buffer`: Mapped buffer to read.
- `offset`: Byte offset within the mapped range.
- `data`: Destination pointer for the copied bytes.
- `size`: Number of bytes to copy.

Returns:

- `.Success` when the bytes were copied, `.Error` when the range is invalid.
*/
gl_buffer_read_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    // Resolve and validate the source range inside the current mapping.
    src, ok := gl_buffer_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return .Error
    }
    if size > 0 {
        copy(([^]u8)(data)[:size], ([^]u8)(src)[:size])
    }
    return .Success
}

/*
Copies bytes into a mapped buffer range.

Inputs:

- `buffer`: Mapped buffer to write.
- `offset`: Byte offset within the mapped range.
- `data`: Source pointer for the bytes to copy.
- `size`: Number of bytes to copy.

Returns:

- `.Success` when the bytes were copied, `.Error` when the range is invalid or
  the mapping is read-only.
*/
gl_buffer_write_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    // Resolve and validate the destination range inside the current mapping.
    dst, ok := gl_buffer_mapped_range_checked(buffer, offset, size, true, loc)
    if !ok {
        return .Error
    }
    if size > 0 {
        copy(([^]u8)(dst)[:size], ([^]u8)(data)[:size])
    }
    return .Success
}

/*
Returns the buffer's debug label.

Inputs:

- `buffer`: Buffer whose label is queried.

Returns:

- The stored label string.
*/
gl_buffer_get_label :: proc(buffer: Buffer, loc := #caller_location) -> string {
    // Return the owned label text stored on the implementation.
    return gl_buffer_get_impl(buffer, loc).label
}

/*
Replaces the buffer's debug label.

Inputs:

- `buffer`: Buffer whose label is replaced.
- `label`: New label text.
*/
gl_buffer_set_label :: proc(buffer: Buffer, label: string, loc := #caller_location) {
    impl := gl_buffer_get_impl(buffer, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the buffer's reference count.

Inputs:

- `buffer`: Buffer to retain.
*/
gl_buffer_add_ref :: proc(buffer: Buffer, loc := #caller_location) {
    impl := gl_buffer_get_impl(buffer, loc)
    // Retain the buffer implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 buffer.

Inputs:

- `buffer`: Buffer handle whose reference is dropped.

Note:

- Empty/stale handles are ignored; a live mapping is finished before the last
  reference is dropped.
- The last reference frees the tracker index, deletes the GL buffer, frees the
  label, shadow and initialization tracker and retires the table entry.
*/
gl_buffer_release :: proc(buffer: Buffer, loc := #caller_location) {
    // Empty handles name no live buffer.
    if buffer == {} {
        return
    }
    device_impl := gl_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(GL_Buffer_Handle, buffer.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Finish any live mapping while the handle can still resolve.
    if !impl.destroyed {
        #partial switch _ in impl.map_state {
        case Buffer_Map_State_Idle:
        case Buffer_Map_State_Init, Buffer_Map_State_Active, Buffer_Map_State_Waiting:
            gl_buffer_unmap_internal(buffer, loc)
        }
    }
    if release_ref(impl, loc) {
        // Free tracker metadata, the GL buffer and every owned allocation.
        context.allocator = device_impl.allocator
        shared_tracker_index_allocator_free(
            &device_impl.tracker_indices.buffers,
            impl.tracker_index,
        )
        if impl.gl_buffer != 0 {
            gl.delete_buffer(impl.gl_buffer)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        if impl.shadow != nil {
            delete(impl.shadow, device_impl.allocator)
        }
        buffer_init_tracker_free(&impl.init)
        remove_handle_impl(&device_impl.buffers, impl.handle)
    }
}
