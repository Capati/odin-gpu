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

gles_buffer_upload_all :: proc(impl: ^Gles_Buffer_Impl) {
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
    if impl == nil || impl.destroyed {
        return
    }
    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Idle:
    case:
        gles_buffer_unmap(buffer, loc)
    }
    impl.mapped = false
    impl.mapped_ptr = nil
    impl.map_state = Buffer_Map_State_Idle{}
    impl.destroyed = true
    if impl.gl_buffer != 0 {
        gl.delete_buffer(impl.gl_buffer)
        impl.gl_buffer = 0
    }
}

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
    if impl == nil {
        gpu_report_validation_error(buffer.device, "buffer is not a live handle", loc)
        return nil, false
    }
    if impl.destroyed {
        gpu_report_validation_error(buffer.device, "buffer has been destroyed", loc)
        return nil, false
    }

    mapped_start, mapped_end: u64
    base: rawptr
    switch state in impl.map_state {
    case Buffer_Map_State_Active:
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
    if base == nil {
        return nil, true
    }
    return rawptr(uintptr(base) + uintptr(u64(offset) - mapped_start)), true
}

gles_buffer_get_const_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    ptr, ok := gles_buffer_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return nil
    }
    return ptr
}

gles_buffer_get_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    ptr, ok := gles_buffer_mapped_range_checked(buffer, offset, size, true, loc)
    if !ok {
        return nil
    }
    return ptr
}

gles_buffer_get_map_state :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Map_State {
    device_impl := gles_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(Gles_Buffer_Handle, buffer.handle),
    )
    if impl == nil || impl.destroyed {
        return .Unmapped
    }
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

gles_buffer_get_size :: proc(buffer: Buffer, loc := #caller_location) -> u64 {
    impl := gles_buffer_get_impl(buffer, loc)
    return impl.visible_size
}

gles_buffer_get_usage :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Usages {
    impl := gles_buffer_get_impl(buffer, loc)
    return impl.public_usage
}

@(private = "file")
gles_buffer_begin_map :: proc(
    impl: ^Gles_Buffer_Impl,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    writable: bool,
) -> bool {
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

@(private = "file")
gles_buffer_map_async_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        // WebGL2 submissions are synchronous, so earlier work has already
        // finished when the future is polled.
        device_impl := gles_device_get_impl(data.buffer.device)
        instance_impl := gles_device_instance_impl(device_impl)
        sync.mutex_lock(&instance_impl.future_mtx)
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

@(private = "file")
gles_buffer_map_async_resolve :: proc(userdata: Future_Data) {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        device_impl := gles_device_get_impl(data.buffer.device)
        impl := dhm_get_if_valid(
            &device_impl.buffers,
            unpack_handle(Gles_Buffer_Handle, data.buffer.handle),
        )
        if impl == nil || impl.destroyed {
            return
        }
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
    if impl == nil {
        gpu_report_validation_error(buffer.device, "buffer is not a live handle", loc)
        return {}
    }
    if impl.destroyed {
        gpu_report_validation_error(buffer.device, "buffer has been destroyed", loc)
        return {}
    }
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
    if impl == nil {
        gpu_report_validation_error(buffer.device, "buffer is not a live handle", loc)
        return nil
    }
    if impl.destroyed {
        gpu_report_validation_error(buffer.device, "buffer has been destroyed", loc)
        return nil
    }
    #partial switch state in impl.map_state {
    case Buffer_Map_State_Active:
        return state.ptr
    case Buffer_Map_State_Waiting:
        gpu_report_validation_error(buffer.device, "buffer is waiting on a pending mapping", loc)
        return nil
    case Buffer_Map_State_Init:
    case Buffer_Map_State_Idle:
    }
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

gles_buffer_unmap :: proc(buffer: Buffer, loc := #caller_location) {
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
    if impl == nil || impl.destroyed || !impl.mapped || !impl.mapped_writable {
        return
    }
    start := u64(offset)
    end := u64(offset) + u64(size)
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
    gl.bind_buffer(impl.target, {})
}

gles_buffer_read_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    src, ok := gles_buffer_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return .Error
    }
    if size > 0 {
        copy(([^]u8)(data)[:size], ([^]u8)(src)[:size])
    }
    return .Success
}

gles_buffer_write_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    dst, ok := gles_buffer_mapped_range_checked(buffer, offset, size, true, loc)
    if !ok {
        return .Error
    }
    if size > 0 {
        copy(([^]u8)(dst)[:size], ([^]u8)(data)[:size])
    }
    return .Success
}

gles_buffer_get_label :: proc(buffer: Buffer, loc := #caller_location) -> string {
    return gles_buffer_get_impl(buffer, loc).label
}

gles_buffer_set_label :: proc(buffer: Buffer, label: string, loc := #caller_location) {
    impl := gles_buffer_get_impl(buffer, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_buffer_add_ref :: proc(buffer: Buffer, loc := #caller_location) {
    impl := gles_buffer_get_impl(buffer, loc)
    add_ref(impl, loc)
}

gles_buffer_release :: proc(buffer: Buffer, loc := #caller_location) {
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
    if !impl.destroyed {
        #partial switch _ in impl.map_state {
        case Buffer_Map_State_Idle:
        case Buffer_Map_State_Init, Buffer_Map_State_Active, Buffer_Map_State_Waiting:
            gles_buffer_unmap(buffer, loc)
        }
    }
    if release_ref(impl, loc) {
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
