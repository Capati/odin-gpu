#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"
import "core:sync"
import gl "lib/gl"

Gles_Buffer_Impl :: struct {
    using base:      _Buffer_Impl,
    handle:          Gles_Buffer_Handle,
    label:           string,
    gl_buffer:       gl.Buffer,
    target:          u32,
    public_usage:    Buffer_Usages,
    shadow:          []u8,
    mapped:          bool,
    mapped_start:    u64,
    mapped_size:     u64,
    mapped_mode:     Map_Mode,
    mapped_writable: bool,
    destroyed:       bool,
}

@(require_results)
gles_buffer_get_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^Gles_Buffer_Impl {
    device_impl := gles_device_get_impl(buffer.device, loc)
    return get_handle_impl(&device_impl.buffers, buffer.handle, loc)
}

@(require_results)
gles_buffer_get_internal_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    return &gles_buffer_get_impl(buffer, loc).base
}

gles_buffer_upload_range :: proc(impl: ^Gles_Buffer_Impl, offset: u64, size: u64) {
    if impl == nil || impl.destroyed || impl.gl_buffer == 0 || size == 0 {
        return
    }
    start := int(offset)
    end := int(offset + size)
    if start < 0 || end > len(impl.shadow) || start >= end {
        return
    }
    gl.bind_buffer(impl.target, impl.gl_buffer)
    gl.buffer_sub_data_u8_slice(impl.target, i32(offset), impl.shadow[start:end])
}

/*
Uploads the whole host shadow to the GL buffer.

Inputs:

- `impl`: Buffer whose shadow is uploaded.

Note:

- Ignores nil, destroyed, unallocated or empty buffers.
*/
gles_buffer_upload_all :: proc(impl: ^Gles_Buffer_Impl) {
    // Destroyed buffers and empty shadows have nothing to upload.
    if impl == nil || impl.destroyed || impl.gl_buffer == 0 {
        return
    }
    size := u64(len(impl.shadow))
    if size == 0 {
        return
    }
    gles_buffer_upload_range(impl, 0, size)
}

gles_buffer_flush_write :: proc(impl: ^Gles_Buffer_Impl, loc := #caller_location) {
    if impl == nil || impl.destroyed || impl.gl_buffer == 0 {
        return
    }
    gles_buffer_upload_all(impl)
    gl.bind_buffer(impl.target, {})
}

@(private = "file")
gles_buffer_descriptor_valid :: proc(
    device: Device,
    descriptor: Buffer_Descriptor,
    loc := #caller_location,
) -> bool {
    valid := true
    valid &= gpu_validate(device, descriptor.usage != {}, "buffer usage cannot be empty", loc)
    valid &= gpu_validate(
        device,
        !(.Map_Read in descriptor.usage && .Map_Write in descriptor.usage),
        "buffer cannot be both [Map_Read] and [Map_Write]",
        loc,
    )

    known: Buffer_Usages
    for usage in Buffer_Usage {
        known += {usage}
    }
    valid &= gpu_validate(
        device,
        descriptor.usage &~ known == {},
        "buffer usage contains a bit the API does not define",
        loc,
    )

    device_impl := gles_device_get_impl(device, loc)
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
    return valid
}

@(require_results)
gles_create_buffer :: proc(
    device: Device,
    descriptor: Buffer_Descriptor,
    loc := #caller_location,
) -> Buffer {
    device_impl := gles_device_get_impl(device, loc)
    if !gles_buffer_descriptor_valid(device, descriptor, loc) {
        return {}
    }

    actual_size := align_size(max(descriptor.size, u64(4)), COPY_BUFFER_ALIGNMENT)
    target := u32(gl.ARRAY_BUFFER)
    if .Index in descriptor.usage {
        target = gl.ELEMENT_ARRAY_BUFFER
    }

    gl_buffer := gl.create_buffer()
    if gl_buffer == 0 {
        gpu_report_validation_error(device, "failed to create GL buffer", loc)
        return {}
    }
    gl.bind_buffer(target, gl_buffer)
    gl.buffer_data_size(target, i32(actual_size), gl.DYNAMIC_DRAW)
    gl.bind_buffer(target, {})

    shadow := make([]u8, int(actual_size), device_impl.allocator)
    tracker_index := shared_tracker_index_allocator_alloc(&device_impl.tracker_indices.buffers)
    impl, handle := add_impl(&device_impl.buffers, Gles_Buffer_Impl {
        base = _Buffer_Impl {
            device        = device,
            size          = actual_size,
            visible_size  = descriptor.size,
            tracker_index = tracker_index,
            map_state     = Buffer_Map_State_Idle{},
            usage         = map_buffer_usage(descriptor.usage),
            is_coherent   = true,
        },
        handle = {},
        gl_buffer = gl_buffer,
        target = target,
        public_usage = descriptor.usage,
        shadow = shadow,
    })
    if impl == nil {
        shared_tracker_index_allocator_free(&device_impl.tracker_indices.buffers, tracker_index)
        gl.delete_buffer(gl_buffer)
        delete(shadow, device_impl.allocator)
        return {}
    }
    impl.handle = handle
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }

    out := new_handle(Buffer, device, handle)
    if descriptor.mapped_at_creation {
        impl.mapped = true
        impl.mapped_start = 0
        impl.mapped_size = descriptor.size
        impl.mapped_mode = .Write
        impl.mapped_writable = true
        impl.mapped_ptr = rawptr(raw_data(impl.shadow))
        impl.map_state = Buffer_Map_State_Active {
            ptr         = impl.mapped_ptr,
            is_coherent = true,
            range       = {0, descriptor.size},
            mode        = .Write,
        }
    }
    return out
}

gles_buffer_destroy :: proc(buffer: Buffer, loc := #caller_location) {
    if buffer == {} {
        return
    }
    device_impl := gles_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(Gles_Buffer_Handle, buffer.handle),
    )
    // Probe without panicking; repeated destroys are harmless.
    if impl == nil || impl.destroyed {
        return
    }
    // Finish any live or pending mapping before dropping the GL object.
    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Idle:
    case:
        gles_buffer_unmap(buffer, loc)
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
gles_buffer_mapped_range_checked :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    writable: bool,
    loc := #caller_location,
) -> (
    rawptr,
    bool,
) {
    device_impl := gles_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(Gles_Buffer_Handle, buffer.handle),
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
        gpu_report_validation_error(buffer.device, "buffer is not mapped", loc)
        return nil, false
    case Buffer_Map_State_Idle:
        gpu_report_validation_error(buffer.device, "buffer is not mapped", loc)
        return nil, false
    }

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
gles_buffer_get_const_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    // Read-only access is legal for both read and write mappings.
    ptr, ok := gles_buffer_mapped_range_checked(buffer, offset, size, false, loc)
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
gles_buffer_get_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    // Writable access requires a write mapping or a creation mapping.
    ptr, ok := gles_buffer_mapped_range_checked(buffer, offset, size, true, loc)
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
gles_buffer_get_map_state :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Map_State {
    device_impl := gles_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(Gles_Buffer_Handle, buffer.handle),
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
gles_buffer_get_size :: proc(buffer: Buffer, loc := #caller_location) -> u64 {
    // The visible size excludes allocation padding and the vertex tail byte.
    impl := gles_buffer_get_impl(buffer, loc)
    return impl.visible_size
}

/*
Returns the buffer's public usage set.

Inputs:

- `buffer`: Buffer handle to inspect.

Returns:

- The public `Buffer_Usages`.
*/
gles_buffer_get_usage :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Usages {
    // Report the application-requested usage, not the internal usage set.
    impl := gles_buffer_get_impl(buffer, loc)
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
gles_buffer_begin_map :: proc(
    impl: ^Gles_Buffer_Impl,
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
gles_buffer_map_async_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        // WebGL2 submissions are synchronous, so earlier work has already
        // finished when the future is polled.
        device_impl := gles_device_get_impl(data.buffer.device)
        instance_impl := gles_device_instance_impl(device_impl)
        sync.mutex_lock(&instance_impl.future_mtx)
        // Publish readiness for the wait loop; unknown ids are left alone.
        if pending, ok := instance_impl.pending_futures[data.future_id]; ok {
            pending.ready = true
            instance_impl.pending_futures[data.future_id] = pending
        }
        sync.mutex_unlock(&instance_impl.future_mtx)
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
gles_buffer_map_async_resolve :: proc(userdata: Future_Data) {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        device_impl := gles_device_get_impl(data.buffer.device)
        impl := dhm_get_if_valid(
            &device_impl.buffers,
            unpack_handle(Gles_Buffer_Handle, data.buffer.handle),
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
        gles_buffer_begin_map(impl, data.mode, data.offset, data.size, data.mode == .Write)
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
gles_buffer_map_async :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    callback_info: Buffer_Map_Callback_Info,
    loc := #caller_location,
) -> Future {
    device_impl := gles_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(Gles_Buffer_Handle, buffer.handle),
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
    future_id := gles_instance_alloc_future_id(instance)
    impl.map_state = Buffer_Map_State_Waiting {
        range = {u64(offset), u64(offset) + resolved_size},
        op = {mode = mode},
        future_id = future_id,
        parent_buffer = buffer,
    }
    impl.mapped = false
    impl.mapped_ptr = nil
    gles_instance_register_future_with_id(instance, future_id, Future_Impl {
        resolve = gles_buffer_map_async_resolve,
        wait = gles_buffer_map_async_wait,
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
gles_buffer_map_sync :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    loc := #caller_location,
) -> rawptr {
    device_impl := gles_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(Gles_Buffer_Handle, buffer.handle),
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
    gles_buffer_begin_map(impl, mode, offset, uint(resolved_size), mode == .Write)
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
gles_buffer_unmap :: proc(buffer: Buffer, loc := #caller_location) {
    // Empty handles carry no mapping state.
    if buffer == {} {
        return
    }
    device_impl := gles_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(Gles_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        return
    }
    mapping := impl.map_state
    impl.map_state = Buffer_Map_State_Idle{}
    impl.mapped = false
    impl.mapped_writable = false
    impl.mapped_ptr = nil
    impl.mapped_start = 0
    impl.mapped_size = 0
    switch state in mapping {
    case Buffer_Map_State_Idle:
        return
    case Buffer_Map_State_Waiting:
        if state.future_id != 0 {
            instance_impl := gles_device_instance_impl(device_impl, loc)
            sync.guard(&instance_impl.future_mtx)
            delete_key(&instance_impl.pending_futures, state.future_id)
        }
    case Buffer_Map_State_Init:
    case Buffer_Map_State_Active:
        if state.mode == .Write && !impl.destroyed {
            gles_buffer_flush_write(impl, loc)
        }
    }
}

gles_buffer_flush_mapped_ranges :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    loc := #caller_location,
) {
    device_impl := gles_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(Gles_Buffer_Handle, buffer.handle),
    )
    // Only writable mappings have host writes worth flushing.
    if impl == nil || impl.destroyed || !impl.mapped || !impl.mapped_writable {
        return
    }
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
    gles_buffer_upload_range(impl, start, end - start)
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
gles_buffer_read_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    // Resolve and validate the source range inside the current mapping.
    src, ok := gles_buffer_mapped_range_checked(buffer, offset, size, false, loc)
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
gles_buffer_write_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    // Resolve and validate the destination range inside the current mapping.
    dst, ok := gles_buffer_mapped_range_checked(buffer, offset, size, true, loc)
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
gles_buffer_get_label :: proc(buffer: Buffer, loc := #caller_location) -> string {
    // Return the owned label text stored on the implementation.
    return gles_buffer_get_impl(buffer, loc).label
}

/*
Replaces the buffer's debug label.

Inputs:

- `buffer`: Buffer whose label is replaced.
- `label`: New label text.
*/
gles_buffer_set_label :: proc(buffer: Buffer, label: string, loc := #caller_location) {
    impl := gles_buffer_get_impl(buffer, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the buffer's reference count.

Inputs:

- `buffer`: Buffer to retain.
*/
gles_buffer_add_ref :: proc(buffer: Buffer, loc := #caller_location) {
    impl := gles_buffer_get_impl(buffer, loc)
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
gles_buffer_release :: proc(buffer: Buffer, loc := #caller_location) {
    // Empty handles name no live buffer.
    if buffer == {} {
        return
    }
    device_impl := gles_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(Gles_Buffer_Handle, buffer.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    // Finish any live mapping while the handle can still resolve.
    if !impl.destroyed {
        #partial switch _ in impl.map_state {
        case Buffer_Map_State_Idle:
        case Buffer_Map_State_Init, Buffer_Map_State_Active, Buffer_Map_State_Waiting:
            gles_buffer_unmap(buffer, loc)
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
        remove_handle_impl(&device_impl.buffers, impl.handle)
    }
}
