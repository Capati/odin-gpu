#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:mem"
import "core:sync"

// Vendor
import gpua "allocator"
import "lib/vma"
import vk "vendor:vulkan"

/*
Opaque handle identifying one Vulkan buffer implementation.

The handle carries a generation, so releasing a buffer and recycling its table
slot cannot make an old handle refer to the new buffer.
*/
VK_Buffer_Handle :: distinct hm.Handle64

/*
Vulkan backend state for one `Buffer`.

The embedded `base` holds the backend-independent fields: sizes, tracker index,
mapping state, internal usage, mapped pointer and content-initialization
tracker. The fields here add the Vulkan buffer object, its memory allocation and
the bookkeeping needed to defer destruction until submissions stop using it.

Note:

- Only the allocator selected at compile time is populated: VMA owns both the
  buffer and its memory, while the internal allocator keeps the allocation in
  `gpu_allocation`.
*/
VK_Buffer_Impl :: struct {
    // Base
    using base:              _Buffer_Impl,
    // Vulkan buffer handle bound to the allocation below.
    vk_buffer:               vk.Buffer,
    // Padded allocation size used to clamp initialization fills.
    vk_size:                 vk.DeviceSize,
    // Handle-table key used for labels and removal.
    handle:                  VK_Buffer_Handle,
    // Usage mask the application requested, separate from the internal uses in
    // `base.usage` that add implicit initialization and query bits.
    public_usage:            Buffer_Usages,
    // Host-visibility preference derived from the requested usages; the queue
    // fast path uses it to decide whether a direct host write is allowed.
    vk_mem_flags:            vk.MemoryPropertyFlags,
    // Memory properties of the actual allocation, for diagnostics and tests.
    alloc_memory_properties: vk.MemoryPropertyFlags,
    destroyed:               bool,
    // A public release may leave only deferred-write holds. The handle must
    // stay alive until the flush resolves it, but the object is logically
    // destroyed for validation.
    deferred_holds:          Ref_Count_Type,
    // Set once a release leaves only deferred-write holds, so repeated public
    // releases are no-ops until those holds are discharged.
    public_released:         bool,
    destroy_enqueued:        bool,
    // Owner-specific allocation handle: VMA owns the buffer and its memory,
    // while the internal allocator keeps the buffer and memory separate.
    vma_allocation:          vma.Allocation,
    gpu_allocation:          gpua.VK_Allocation,
}

/*
Creates a Vulkan buffer and its memory allocation.

The descriptor is validated through `pre_device_create_buffer`, converted into
Vulkan buffer usage flags, and backed by either VMA or the internal allocator.
After binding, `post_device_create_buffer` zero-initializes the contents and
sets up the initial mapping and tracker state.

Inputs:

- `device`: Device that will own the buffer.
- `descriptor`: Application description of the buffer.
- `loc`: Caller location used for validation and error reports.

Returns:

- The new `Buffer`, or `{}` when validation or allocation failed.

Note:

- A staging allocation that runs out of memory is retried once with the wider
  fallback memory-type mask before reporting the failure.
*/
@(require_results)
vk_create_buffer :: proc(
    device: Device,
    descriptor: Buffer_Descriptor,
    loc := #caller_location,
) -> Buffer {
    impl := vk_device_get_impl(device, loc)

    // Validate the public descriptor and derive the internal usages and sizes.
    desc, ok := pre_device_create_buffer(device, descriptor, loc)
    if !ok {
        return {}
    }

    // Convert the internal usage set to Vulkan buffer usage flags. The extra
    // internal `Copy_Dst` bit covers backend clears and mapped-at-creation copies.
    vk_buffer_flags := vk_conv_to_buffer_usage_flags(desc.usage)
    if vk_buffer_flags == {} {
        // Map_* usages select host-visible memory rather than a Vulkan buffer
        // usage. A mapped-at-creation buffer with only Map_Write has no other
        // flag, but Vulkan requires usage to be non-zero.
        vk_buffer_flags = {.TRANSFER_DST}
    }
    if .Indirect in desc.usage && device_has_feature(device, .Ray_Tracing_Pipelines) {
        // `vkCmdTraceRaysIndirectKHR` reads the indirect arguments through a
        // device address.
        vk_buffer_flags |= {.SHADER_DEVICE_ADDRESS}
    }
    requested_usage := map_buffer_usage(descriptor.usage)
    mem_flags := vk_infer_memory_flags(desc.usage)

    vk_info := vk.BufferCreateInfo {
        sType                 = .BUFFER_CREATE_INFO,
        pNext                 = nil,
        flags                 = {},
        size                  = vk.DeviceSize(desc.size),
        usage                 = vk_buffer_flags,
        sharingMode           = .EXCLUSIVE,
        queueFamilyIndexCount = 0,
        pQueueFamilyIndices   = nil,
    }

    is_coherent_memory: bool
    alloc_memory_properties: vk.MemoryPropertyFlags
    mapped_ptr: rawptr
    vk_buffer: vk.Buffer

    should_map := .Map_Write in desc.usage || .Map_Read in desc.usage

    if res := impl.fp.CreateBuffer(impl.vk_device, &vk_info, nil, &vk_buffer); res != .SUCCESS {
        vk_try(device, res, "vkCreateBuffer", loc)
        return {}
    }

    // Memory requirements come from the created buffer; choose valid types from
    // that mask and the adapter's supported memory-type bits.
    requirements: vk.MemoryRequirements
    impl.fp.GetBufferMemoryRequirements(impl.vk_device, vk_buffer, &requirements)
    selection := vk_buffer_memory_selection(
        requested_usage,
        requirements.memoryTypeBits,
        impl.valid_memory_type_bits,
        impl.host_only_memory_types,
    )
    if selection.primary_bits == 0 {
        impl.fp.DestroyBuffer(impl.vk_device, vk_buffer, nil)
        gpu_report_error(device, .Out_Of_Memory, "Vulkan buffer has no valid memory type", loc)
        return {}
    }

    when USE_VMA {
        vma_alloc_info: vma.AllocationCreateInfo

        // `AllocateMemoryForBuffer` does not know the buffer's usage, so
        // VMA_MEMORY_USAGE_AUTO* cannot be used (it requires a known
        // VmaBufferImageUsage). Spell out the preferences instead;
        // `memoryTypeBits` enforces the host-only staging selection.
        vma_alloc_info = {
            usage          = .UNKNOWN,
            minAlignment   = 16,
            memoryTypeBits = selection.primary_bits,
        }
        if .HOST_VISIBLE in mem_flags {
            vma_alloc_info.flags = {.HOST_ACCESS_RANDOM}
            vma_alloc_info.requiredFlags = mem_flags
            vma_alloc_info.preferredFlags = {.HOST_COHERENT, .HOST_CACHED}

            // Persistent mapping, only when requested at creation
            if should_map {
                vma_alloc_info.flags += {.MAPPED}
            }
        } else {
            vma_alloc_info.preferredFlags = {.DEVICE_LOCAL}
        }

        vma_allocation: vma.Allocation
        alloc_res := vma.AllocateMemoryForBuffer(
            impl.vma_allocator,
            vk_buffer,
            vma_alloc_info,
            &vma_allocation,
            nil,
        )
        if alloc_res != .SUCCESS &&
           selection.has_fallback &&
           vk_result_to_error(alloc_res) == .Out_Of_Memory {
            // Retry with all valid memory types when host-only staging memory is
            // exhausted.
            vma_alloc_info.memoryTypeBits = selection.fallback_bits
            alloc_res = vma.AllocateMemoryForBuffer(
                impl.vma_allocator,
                vk_buffer,
                vma_alloc_info,
                &vma_allocation,
                nil,
            )
        }
        if alloc_res != .SUCCESS {
            vk_try(device, alloc_res, "vmaAllocateMemoryForBuffer", loc)
            impl.fp.DestroyBuffer(impl.vk_device, vk_buffer, nil)
            return {}
        }
        if bind_res := vma.BindBufferMemory(impl.vma_allocator, vma_allocation, vk_buffer);
           bind_res != .SUCCESS {
            vk_try(device, bind_res, "vmaBindBufferMemory", loc)
            vma.FreeMemory(impl.vma_allocator, vma_allocation)
            impl.fp.DestroyBuffer(impl.vk_device, vk_buffer, nil)
            return {}
        }

        vma.GetAllocationMemoryProperties(
            impl.vma_allocator,
            vma_allocation,
            &alloc_memory_properties,
        )
        is_coherent_memory = .HOST_COHERENT in alloc_memory_properties

        if should_map {
            if res := vma.MapMemory(impl.vma_allocator, vma_allocation, &mapped_ptr);
               res != .SUCCESS {
                vk_try(device, res, "vmaMapMemory", loc)
                vma.DestroyBuffer(impl.vma_allocator, vk_buffer, vma_allocation)
                return {}
            }
        }
    } else {
        masked_requirements := requirements
        masked_requirements.memoryTypeBits = selection.primary_bits

        alloc_desc := gpua.VK_Allocation_Create_Desc {
            name              = descriptor.label,
            requirements      = masked_requirements,
            location          = selection.location,
            linear            = true, // buffers are always linear
            allocation_scheme = gpua.VK_ALLOCATION_SCHEME_MANAGED,
        }

        gpu_allocation: gpua.VK_Allocation
        alloc_err := gpua.vk_allocator_allocate(
            &impl.gpu_allocator,
            alloc_desc,
            &gpu_allocation,
            loc,
        )
        if alloc_err == .Out_Of_Memory && selection.has_fallback {
            alloc_desc.requirements.memoryTypeBits = selection.fallback_bits
            alloc_err = gpua.vk_allocator_allocate(
                &impl.gpu_allocator,
                alloc_desc,
                &gpu_allocation,
                loc,
            )
        }
        if alloc_err != .None {
            impl.fp.DestroyBuffer(impl.vk_device, vk_buffer, nil)
            gpua.gpu_alloc_check(alloc_err, loc)
            return {}
        }

        alloc_memory_properties = gpu_allocation.memory_properties
        is_coherent_memory = .HOST_COHERENT in alloc_memory_properties

        if res := impl.fp.BindBufferMemory(
            impl.vk_device,
            vk_buffer,
            gpu_allocation.device_memory,
            vk.DeviceSize(gpu_allocation.offset),
        ); res != .SUCCESS {
            vk_try(device, res, "vkBindBufferMemory", loc)
            // Leave nothing behind: the buffer exists but is unusable.
            impl.fp.DestroyBuffer(impl.vk_device, vk_buffer, nil)
            gpua.vk_allocator_free(&impl.gpu_allocator, &gpu_allocation)
            return {}
        }

        if should_map {
            ensure(
                .HOST_VISIBLE in alloc_memory_properties,
                "mappable buffer did not receive host-visible memory",
                loc,
            )
            mapped_ptr = gpu_allocation.mapped_ptr
        }
    }

    // Publish the implementation under a fresh handle only after its memory is
    // bound and usable.
    buffer_impl, buffer_handle := add_impl(&impl.buffers, VK_Buffer_Impl {
            map_state               = Buffer_Map_State_Idle{},
            device                  = device,
            vk_buffer               = vk_buffer,
            size                    = desc.size,
            visible_size            = descriptor.size,
            public_usage            = descriptor.usage,
            vk_size                 = vk.DeviceSize(desc.size),
            mapped_ptr              = mapped_ptr,
            vk_mem_flags            = mem_flags,
            alloc_memory_properties = alloc_memory_properties,
            usage                   = desc.usage,
            is_coherent             = is_coherent_memory,
        })

    when USE_VMA {
        buffer_impl.vma_allocation = vma_allocation
    } else {
        buffer_impl.gpu_allocation = gpu_allocation
    }

    out := new_handle(Buffer, device, buffer_handle)
    vk_label_set(&impl.labels, .Buffer, pack_handle(buffer_handle), descriptor.label)

    buffer_init_tracker_init(&buffer_impl.init, impl.allocator, u64(desc.size))

    // Initialize contents, mapping state and tracker entries; on failure release
    // the partially built buffer before reporting an invalid handle.
    if !post_device_create_buffer(device, out, desc, loc) {
        vk_buffer_release(out, loc)
        return {}
    }

    return out
}

/*
Returns the generic `_Buffer_Impl` portion of `buffer`.

Callers that only need shared fields, such as the initialization tracker or
tracker index, can use this instead of depending on the full Vulkan struct.
*/
@(require_results)
vk_buffer_get_internal_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    return vk_buffer_get_impl(buffer, loc)
}

/*
Looks up the Vulkan buffer implementation behind `buffer`.

The handle is resolved against the device's buffer table; an unknown or stale
handle traps during debug builds because every internal caller must have a live
handle by this point.

Inputs:

- `buffer`: Public buffer handle to resolve.
- `loc`: Caller location attached to the assertion failure.
*/
@(require_results)
vk_buffer_get_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^VK_Buffer_Impl {
    assert_contextless(buffer != {}, "invalid buffer", loc)
    device_impl := vk_device_get_impl(buffer.device, loc)
    return get_handle_impl(&device_impl.buffers, buffer.handle, loc)
}

/*
Logically destroys `buffer` and schedules its Vulkan resources for deletion.

An active, pending or creation mapping is released first. The implementation
stays in the handle table until its references drop, but is marked destroyed so
validation rejects further use; the Vulkan buffer, allocation and tracker slots
are freed through the deferred resource queue once earlier submissions retire.

Inputs:

- `buffer`: Buffer to destroy; zero or already destroyed handles are ignored.
- `loc`: Caller location forwarded to unmapping and error reports.
*/
vk_buffer_destroy :: proc(buffer: Buffer, loc := #caller_location) {
    if buffer == {} {
        return
    }
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(&device_impl.buffers, unpack_handle(VK_Buffer_Handle, buffer.handle))
    if impl == nil {
        return
    }

    if impl.destroyed {
        return
    }

    // Unmap first so a creation mapping queues its deferred copy while the
    // buffer is still considered alive by validation.
    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Init, Buffer_Map_State_Active, Buffer_Pending_Mapping:
        vk_buffer_unmap(buffer, loc)
    case Buffer_Map_State_Idle:
    }

    impl.destroyed = true
    intr.atomic_add(&device_impl.destroyed_resources, 1)

    // The deferred deleter waits for the next submission before touching the
    // Vulkan object or the allocation.
    resource: VK_Deferred_Resource = VK_Deferred_Buffer {
        buffer         = impl.vk_buffer,
        tracker_index  = impl.tracker_index,
        vma_allocation = impl.vma_allocation,
        gpu_allocation = impl.gpu_allocation,
        init           = impl.init,
    }
    vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)
    impl.destroy_enqueued = true
}

/*
Flushes host writes in a mapped range when the allocation is not coherent.

Coherent memory and empty ranges need no cache maintenance. For non-coherent
memory the requested range is widened to `nonCoherentAtomSize` boundaries so
Vulkan accepts the flush; the start is rounded down and the end rounded up.

Inputs:

- `buffer`: Mapped buffer whose writes should be flushed.
- `offset`: Start offset within the buffer.
- `size`: Number of bytes written.
- `loc`: Caller location for assertions and error reports.
*/
vk_buffer_flush_mapped_ranges :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    loc := #caller_location,
) {
    if buffer == {} {
        return
    }
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(&device_impl.buffers, unpack_handle(VK_Buffer_Handle, buffer.handle))
    if impl == nil || impl.destroyed {
        return
    }

    if impl.is_coherent || size == 0 {
        return
    }

    mask := device_impl.non_coherent_atom_size_mask

    when USE_VMA {
        // VMA expects offsets relative to the allocation and rounds the range to
        // the atom size itself; the endpoint must be rounded from the end, not
        // from the length, so an unaligned offset still covers the full write.
        range_start := vk.DeviceSize(offset)
        range_end := range_start + vk.DeviceSize(size)
        aligned_offset := range_start & ~mask
        aligned_end := (range_end + mask) & ~mask
        aligned_size := aligned_end - aligned_offset

        vk_check(
            vma.FlushAllocation(
                device_impl.vma_allocator,
                impl.vma_allocation,
                aligned_offset,
                aligned_size,
            ),
        )
    } else {
        // The internal allocator exposes the device-memory allocation, so the
        // range is shifted by the suballocation's offset before alignment.
        range_start := vk.DeviceSize(impl.gpu_allocation.offset) + vk.DeviceSize(offset)
        range_end := range_start + vk.DeviceSize(size)
        aligned_offset := range_start & ~mask
        aligned_end := (range_end + mask) & ~mask
        aligned_size := aligned_end - aligned_offset

        range := vk.MappedMemoryRange {
            sType  = .MAPPED_MEMORY_RANGE,
            memory = impl.gpu_allocation.device_memory,
            offset = aligned_offset,
            size   = aligned_size,
        }
        vk_check(device_impl.fp.FlushMappedMemoryRanges(device_impl.vk_device, 1, &range))
    }
}

/*
Returns a read-only pointer into the currently mapped range.

This is the `writable = false` path of
`vk_buffer_get_mapped_range_checked`; it returns `nil` when the buffer is not
mapped or the range is invalid.

Inputs:

- `buffer`: Mapped buffer to read.
- `offset`: Byte offset into the buffer; defaults to the mapping start.
- `size`: Byte length; `WHOLE_MAP_SIZE` or zero means to the end of the buffer.
- `loc`: Caller location for validation reports.
*/
vk_buffer_get_const_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    ptr, ok := vk_buffer_get_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return nil
    }
    return ptr
}

/*
Validates a mapped-range request and returns its host pointer.

Creation mappings live in the staging buffer, a pending mapping is refused, and
an active mapping exposes the recorded range and mode. Alignment and bounds are
validated before the pointer is offset; an unspecified size extends to the end
of the buffer's application-visible size.

Inputs:

- `buffer`: Buffer to address.
- `offset`: Byte offset from the start of the buffer.
- `size`: Byte length, or `WHOLE_MAP_SIZE` / zero for the rest of the buffer.
- `writable`: Whether the caller needs write access; read-only mappings reject
  this.
- `loc`: Caller location for validation reports.

Returns:

- The pointer at `offset` and `true`, or `nil` and `false` when rejected.
*/
@(require_results)
vk_buffer_get_mapped_range_checked :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    writable: bool,
    loc := #caller_location,
) -> (
    rawptr,
    bool,
) {
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(&device_impl.buffers, unpack_handle(VK_Buffer_Handle, buffer.handle))
    if impl == nil {
        gpu_report_validation_error(buffer.device, "buffer is not a live handle", loc)
        return nil, false
    }

    if impl.destroyed {
        gpu_report_validation_error(buffer.device, "buffer has been destroyed", loc)
        return nil, false
    }

    // Record the region the mapping actually covers, then check requests
    // against it below.
    mapped_start, mapped_end: u64
    base: rawptr
    switch &state in impl.map_state {
    case Buffer_Map_State_Init:
        // A creation mapping without Map_Write exposes the staging buffer over
        // the application-visible range; it is always writable.
        mapped_start = 0
        mapped_end = impl.visible_size
        base = state.staging_buffer.ptr

    case Buffer_Map_State_Active:
        // A read-only mapping only exposes read-only ranges. Const ranges are
        // valid for either mapping mode.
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

    case Buffer_Pending_Mapping:
        gpu_report_validation_error(buffer.device, "buffer is waiting on a pending mapping", loc)
        return nil, false
    case Buffer_Map_State_Idle:
        gpu_report_validation_error(buffer.device, "buffer is not mapped", loc)
        return nil, false
    }

    // Alignment rules mirror WebGPU's mapped-range contract.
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
        // An unspecified size means "to the end of the buffer"; the mapped
        // region check below then rejects requests a partial mapping does not
        // cover.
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

    // Offset from the mapping's base pointer, which is recorded at the start of
    // the mapped range rather than at offset zero.
    return rawptr(uintptr(base) + uintptr(u64(offset) - mapped_start)), true
}

/*
Returns a read/write pointer into the currently mapped range.

This is the `writable = true` path of `vk_buffer_get_mapped_range_checked`; it
returns `nil` when the buffer is not mapped for writing, is not mapped at all,
or the requested range is invalid.

Inputs:

- `buffer`: Mapped buffer to write.
- `offset`: Byte offset into the buffer; defaults to the mapping start.
- `size`: Byte length; `WHOLE_MAP_SIZE` or zero means to the end of the buffer.
- `loc`: Caller location for validation reports.
*/
vk_buffer_get_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    ptr, ok := vk_buffer_get_mapped_range_checked(buffer, offset, size, true, loc)
    if !ok {
        return nil
    }
    return ptr
}

/*
Returns the public mapping state of `buffer`.

An `Init` staging mapping and an `Active` mapping both report `.Mapped`; a
pending `map_async` request reports `.Pending`; an unknown or idle handle
reports `.Unmapped`.
*/
vk_buffer_get_map_state :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Map_State {
    if buffer == {} {
        return .Unmapped
    }
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(&device_impl.buffers, unpack_handle(VK_Buffer_Handle, buffer.handle))
    if impl == nil {
        return .Unmapped
    }
    switch state in impl.map_state {
    case Buffer_Map_State_Active:
        return .Mapped
    case Buffer_Map_State_Init:
        return .Mapped
    case Buffer_Pending_Mapping:
        return .Pending
    case Buffer_Map_State_Idle:
        return .Unmapped
    }
    return .Unmapped
}

/*
Returns the application-visible size of `buffer` in bytes.

This is the size requested at creation, without the internal alignment padding
or the extra vertex-buffer byte.
*/
vk_buffer_get_size :: proc(buffer: Buffer, loc := #caller_location) -> u64 {
    impl := vk_buffer_get_impl(buffer, loc)
    return impl.visible_size
}

/*
Returns the usage flags the application requested for `buffer`.

The internal usage set also carries backend-only bits such as the implicit
`Copy_Dst` used for initialization, so the public mask is stored separately and
returned here unchanged.
*/
vk_buffer_get_usage :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Usages {
    impl := vk_buffer_get_impl(buffer, loc)
    return impl.public_usage
}

/*
Records a barrier that makes prior device writes to `buffer` visible to a
following host read mapping.

A fence wait only orders execution; the HOST_READ dependency needs a submitted
barrier whose source access covers every write use the buffer can have
(`Copy_Dst`, `Storage_Read_Write`, query resolve and acceleration-structure
accesses). One empty command buffer is submitted for the barrier, so the next
wait covers it.

Inputs:

- `device_impl`: Device owning the buffer and submit context.
- `buffer`: Buffer that is about to be mapped for reading.
- `loc`: Caller location forwarded to encoder and barrier helpers.

Note:

- Does nothing when the submitter has never submitted work, since no device
  write can predate the host read.
*/
@(private = "file")
vk_buffer_record_host_read_barrier :: proc(
    device_impl: ^VK_Device_Impl,
    buffer: Buffer,
    loc := #caller_location,
) {
    if device_impl.submitter.last_submit_handle == {} {
        return
    }

    // Collect the source uses that can have written this buffer; Copy_Dst is
    // always present internally for buffers that can be read back.
    buffer_impl := vk_buffer_get_impl(buffer, loc)
    src_uses := Buffer_Uses{.Copy_Dst}
    if .Storage_Read_Write in buffer_impl.usage {
        src_uses += {.Storage_Read_Write}
    }
    if .Query_Resolve in buffer_impl.usage {
        src_uses += {.Query_Resolve}
    }
    if .Acceleration_Structure_Scratch in buffer_impl.usage {
        src_uses += {.Acceleration_Structure_Scratch}
    }
    if .Acceleration_Structure_Query in buffer_impl.usage {
        src_uses += {.Acceleration_Structure_Query}
    }

    // Encode the barrier into a throwaway encoder and submit it directly; the
    // mapping wait follows the resulting submission handle.
    device := Device(device_impl)
    encoder := vk_create_command_encoder(device, {}, loc)
    encoder_impl := vk_command_encoder_get_impl(encoder, loc)
    vk_command_buffer_barrier(
        device_impl,
        encoder_impl.cmdbuf.current_cmdbuf,
        buffer_impl.vk_buffer,
        src_uses,
        {.Map_Read},
        0,
        vk.DeviceSize(vk.WHOLE_SIZE),
    )
    command_buffer := vk_command_encoder_finish(encoder, loc = loc)
    cmdbuf_impl := vk_command_buffer_get_impl(command_buffer, loc)
    _ = vk_submit_context_submit(&device_impl.submitter, cmdbuf_impl, loc)
    vk_command_buffer_release(command_buffer, loc)
    vk_command_encoder_release(encoder, loc)
}

/*
Starts an asynchronous mapping of `buffer` and returns a future for it.

The request is validated against the buffer's usages, current mapping state,
alignment and bounds. Pending queue writes to the buffer are flushed first; a
read mapping also submits a host-read barrier so the wait observes device writes.
The buffer enters the pending state and resolves when the future is waited on,
at which point the requested range becomes host-visible.

Inputs:

- `buffer`: Buffer to map; must not be destroyed, mapped or pending.
- `mode`: `.Read` requires `Map_Read`; `.Write` requires `Map_Write`.
- `offset`: Byte offset, which must be a multiple of `MAP_ALIGNMENT`.
- `size`: Byte length, a multiple of 4, or zero/`WHOLE_MAP_SIZE` for the rest of
  the buffer.
- `callback_info`: Optional callback invoked when the mapping resolves.
- `loc`: Caller location for validation and diagnostics.

Returns:

- A future identifying the pending mapping, or `{}` when validation fails.

Note:

- A rejected request does not invoke the callback.
*/
@(require_results)
vk_buffer_map_async :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    callback_info: Buffer_Map_Callback_Info,
    loc := #caller_location,
) -> Future {
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(&device_impl.buffers, unpack_handle(VK_Buffer_Handle, buffer.handle))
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
            .Map_Read in impl.usage,
            "map_async(READ) requires the [Map_Read] usage",
            loc,
        )
    } else {
        valid &= gpu_validate(
            buffer.device,
            .Map_Write in impl.usage,
            "map_async(WRITE) requires the [Map_Write] usage",
            loc,
        )
    }

    // Only an unmapped buffer with no pending request can map again.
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

    // Match WebGPU's alignment and range rules before touching the queue.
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

    // Pending host writes are queue work: submit them before the mapping so the
    // copy is ordered ahead of the host read.
    _, _ = vk_queue_flush_writes_for_buffer(buffer.device, buffer, loc)
    if mode == .Read {
        vk_buffer_record_host_read_barrier(device_impl, buffer, loc)
    }

    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
    instance_impl := vk_instance_get_impl(adapter_impl.instance, loc)

    id := intr.atomic_add(&instance_impl.current_future_id, 1)

    // Publish the pending state before registering the future so a concurrent
    // state query or a second map request sees the reservation.
    impl.map_state = Buffer_Pending_Mapping {
        range         = {u64(offset), u64(offset) + resolved_size},
        op            = {mode = mode},
        future_id     = id,
        parent_buffer = buffer,
    }
    intr.atomic_add(&device_impl.mapped_buffers, 1)

    sync.guard(&instance_impl.future_mtx)
    instance_impl.pending_futures[id] = {
        resolve = vk_buffer_map_sync_resolve,
        wait = vk_buffer_map_wait,
        userdata = Future_Data_For_Map_Buffer_Async {
            buffer        = buffer,
            mode          = mode,
            offset        = offset,
            size          = uint(resolved_size),
            callback_info = callback_info,
            loc           = loc,
            future_id     = id,
        },
        poll = true,
        ready = false,
    }
    sync.cond_broadcast(&instance_impl.future_cond)

    return {id}
}

/*
Advances a pending asynchronous map future.

The wait covers pending queue work through the latest submission handle, so a
read mapping does not hand out memory before earlier GPU writes have completed.
On success the future is marked ready for
`vk_instance_wait_any` to resolve and run its callback.

Inputs:

- `userdata`: Future data; other future kinds return `false`.
- `timeout_ns`: Maximum time to wait for the queue work, in nanoseconds.

Returns:

- `true` when the queue work is complete and the future can resolve, or `false`
  on timeout or for an unrelated future kind.
*/
vk_buffer_map_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        device_impl := vk_device_get_impl(data.buffer.device)
        handle := device_impl.submitter.last_submit_handle
        if handle != {} &&
           !vk_submit_context_wait_timeout(&device_impl.submitter, handle, timeout_ns) {
            return false
        }
        vk_submit_context_purge(&device_impl.submitter)

        // Poll futures resolve only after their producer sets `ready`; the wait
        // callback is what advances this one, so publish readiness here.
        adapter_impl := vk_adapter_get_impl(device_impl.adapter)
        instance_impl := vk_instance_get_impl(adapter_impl.instance)
        sync.guard(&instance_impl.future_mtx)
        if pending, ok := instance_impl.pending_futures[data.future_id]; ok {
            pending.ready = true
            instance_impl.pending_futures[data.future_id] = pending
        }
        sync.cond_broadcast(&instance_impl.future_cond)
        return true
    }
    return false
}

/*
Resolves a ready asynchronous buffer-map future.

The queue ordering was already established by the wait path, so this only maps
the requested range and invokes the user callback with `.Success`.

Inputs:

- `userdata`: Future data carrying the buffer, map arguments and callback.
*/
vk_buffer_map_sync_resolve :: proc(userdata: Future_Data) {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        // The mapping's ordering was already established by
        // `vk_buffer_map_wait`, so only the memory needs to be handed out.
        #force_inline vk_buffer_map_range(data.buffer, data.mode, data.offset, data.size, data.loc)
        if data.callback_info.callback != nil {
            data.callback_info.callback(
                .Success,
                "",
                data.callback_info.userdata1,
                data.callback_info.userdata2,
            )
        }
    case:
        unreachable()
    }
}

/*
Maps host-visible memory for `buffer` and returns the pointer to the range.

The caller is responsible for having waited for queue work whose results must
be visible: this runs inside the mapping future resolve path, where waiting again
would re-enter the submitter. The function resolves an unspecified size, maps the
allocation through VMA or the internal allocator, invalidates non-coherent reads,
and records the active mapping state.

Inputs:

- `buffer`: Live, unmapped buffer.
- `mode`: Access mode recorded on the active mapping.
- `offset`: Byte offset of the range inside the buffer.
- `size`: Requested length, or zero/`WHOLE_MAP_SIZE` for the rest of the buffer.
- `loc`: Caller location for invariant checks.

Returns:

- The pointer at the start of the mapped range.
*/
@(private)
vk_buffer_map_range :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    loc := #caller_location,
) -> rawptr {
    impl := vk_buffer_get_impl(buffer, loc)
    assert(!impl.destroyed, "buffer has been destroyed", loc)

    device_impl := vk_device_get_impl(impl.device, loc)

    #partial switch state in impl.map_state {
    case Buffer_Map_State_Active:
        return impl.mapped_ptr
    }

    // resolve an unspecified size sentinel to an actual size
    resolved_size := size
    if resolved_size == WHOLE_MAP_SIZE || resolved_size == 0 {
        ensure(u64(offset) <= impl.visible_size, "offset out of bounds", loc)
        resolved_size = uint(impl.visible_size - u64(offset))
    }

    // Map the allocation and point `mapped_ptr` at the requested byte offset.
    // The Active state's `ptr` is the start of the mapped range, so every
    // getter and the synchronous map helper offset from the same base.
    base: rawptr
    when USE_VMA {
        vk_check(vma.MapMemory(device_impl.vma_allocator, impl.vma_allocation, &base))
    } else {
        ensure(
            impl.gpu_allocation.mapped_ptr != nil,
            "buffer's memory is not host-visible/mapped",
            loc,
        )
        base = impl.gpu_allocation.mapped_ptr
    }
    impl.mapped_ptr = rawptr(uintptr(base) + uintptr(offset))

    if mode == .Read && !impl.is_coherent && resolved_size > 0 {
        when USE_VMA {
            // The whole allocation is invalidated; VMA clips to its size.
            vk_check(
                vma.InvalidateAllocation(
                    device_impl.vma_allocator,
                    impl.vma_allocation,
                    0,
                    vk.DeviceSize(vk.WHOLE_SIZE),
                ),
            )
        } else {
            // Align the start down and the end up so the range covers the
            // mapping even when the offset is not atom-aligned.
            mask := device_impl.non_coherent_atom_size_mask
            range_start := vk.DeviceSize(impl.gpu_allocation.offset) + vk.DeviceSize(offset)
            range_end := range_start + vk.DeviceSize(resolved_size)
            aligned_offset := range_start & ~mask
            aligned_end := (range_end + mask) & ~mask
            aligned_size := aligned_end - aligned_offset

            range := vk.MappedMemoryRange {
                sType  = .MAPPED_MEMORY_RANGE,
                memory = impl.gpu_allocation.device_memory,
                offset = aligned_offset,
                size   = aligned_size,
            }
            vk_check(device_impl.fp.InvalidateMappedMemoryRanges(device_impl.vk_device, 1, &range))
        }
    }

    // The counter tracks buffers that are not `Idle`, so only the `Idle` ->
    // `Active` edge adds. Resolving a pending mapping, and re-mapping a
    // created-with-mapping buffer, are already counted; adding again would
    // leave the count permanently high and silently disable the per-submit
    // fast path for the rest of the device's life.
    was_idle := vk_buffer_is_unmapped(impl)
    impl.map_state = Buffer_Map_State_Active {
        mapping = {ptr = impl.mapped_ptr, is_coherent = impl.is_coherent},
        range = {u64(offset), u64(offset) + u64(resolved_size)},
        mode = mode,
    }
    if was_idle {
        intr.atomic_add(&device_impl.mapped_buffers, 1)
    }

    return impl.mapped_ptr
}

/*
Blocks until the mapping is ready, then hands out the pointer.

A read mapping must observe earlier device writes and pending staged host writes.
It flushes staged writes for this buffer, submits a full-buffer device-to-host
barrier, waits for that submission, and purges completed submission state;
`buffer_map_async` gets the same ordering through `vk_buffer_map_wait`.

A write mapping skips that GPU readback ordering: it only flushes and waits on
staged writes targeting this buffer so they cannot overwrite the new mapping
later. Active or creation mappings return their existing pointer, while pending
mappings are rejected.

Inputs:

- `buffer`: Buffer to map; must not be destroyed or pending.
- `mode`: Access mode for the new mapping.
- `offset`: Byte offset of the range inside the buffer.
- `size`: Requested length, or zero/`WHOLE_MAP_SIZE` for the rest of the buffer.
- `loc`: Caller location for validation reports.

Returns:

- The pointer to the mapped range, or `nil` when rejected.
*/
vk_buffer_map_sync :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    loc := #caller_location,
) -> rawptr {
    if buffer == {} {
        return nil
    }
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(&device_impl.buffers, unpack_handle(VK_Buffer_Handle, buffer.handle))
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
    case Buffer_Map_State_Init:
        // A creation mapping in the staging state is already mapped for writes.
        return state.staging_buffer.ptr
    case Buffer_Pending_Mapping:
        gpu_report_validation_error(buffer.device, "buffer is waiting on a pending mapping", loc)
        return nil
    case Buffer_Map_State_Idle:
    }

    if mode == .Read {
        // Flush pending staged host writes first so the barrier wait below
        // covers them too.
        _, _ = vk_queue_flush_writes_for_buffer(buffer.device, buffer, loc)

        // Make earlier device writes visible to the host. The helper updates
        // `last_submit_handle` to the barrier submission when there is work.
        vk_buffer_record_host_read_barrier(device_impl, buffer, loc)

        // An empty handle means the queue never had work to wait for.
        if handle := device_impl.submitter.last_submit_handle; handle != {} {
            _ = vk_submit_context_wait_timeout(&device_impl.submitter, handle, max(u64), loc)
            vk_submit_context_purge(&device_impl.submitter, loc)
        }
    } else {
        // Pending staged writes to this buffer must finish before the host
        // overwrites its contents; unrelated GPU work does not need waiting.
        handle, flushed := vk_queue_flush_writes_for_buffer(buffer.device, buffer, loc)
        if flushed && handle != {} {
            _ = vk_submit_context_wait_timeout(&device_impl.submitter, handle, max(u64), loc)
            vk_submit_context_purge(&device_impl.submitter, loc)
        }
    }

    return vk_buffer_map_range(buffer, mode, offset, size, loc)
}

/*
Copies bytes out of a mapped buffer range into `data`.

The source range is validated through `vk_buffer_get_mapped_range_checked`, so
read-only mappings and creation mappings are both accepted.

Inputs:

- `buffer`: Mapped buffer to read from.
- `offset`: Start offset of the source range.
- `data`: Destination host pointer.
- `size`: Number of bytes to copy.
- `loc`: Caller location for validation reports.

Returns:

- `.Success` after copying, or `.Error` when the range is not accessible.
*/
@(require_results)
vk_buffer_read_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    src, ok := vk_buffer_get_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return .Error
    }
    copy(([^]u8)(data)[:size], ([^]u8)(src)[:size])
    return .Success
}

/*
Returns the debug label stored for `buffer`.

The label is owned by the device's label store and stays valid until it is
changed or the buffer is released.
*/
vk_buffer_get_label :: proc(buffer: Buffer, loc := #caller_location) -> string {
    impl := vk_buffer_get_impl(buffer, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    return vk_label_get(&device_impl.labels, .Buffer, pack_handle(impl.handle))
}

/*
Sets `buffer`'s debug label and updates its Vulkan debug object name.

The label table keeps its own copy, so the caller may release `label` right
after this call. Validation layers and debuggers receive the name through
`VK_EXT_debug_utils` when available.
*/
vk_buffer_set_label :: proc(buffer: Buffer, label: string, loc := #caller_location) {
    impl := vk_buffer_get_impl(buffer, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    vk_label_set(&device_impl.labels, .Buffer, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .BUFFER, impl.vk_buffer, label, loc)
}

/*
Ends the current mapping of `buffer`.

An active mapping is flushed and unmapped; a creation mapping flushes its
staging buffer and queues an internal copy into the buffer; a pending mapping
is abandoned and its pending future is removed. In every non-idle case the
mapped-buffer count is decremented and the map state becomes idle.

Inputs:

- `buffer`: Buffer to unmap; zero, stale or destroyed handles are ignored.
- `loc`: Caller location forwarded to deferred-write helpers.
*/
vk_buffer_unmap :: proc(buffer: Buffer, loc := #caller_location) {
    if buffer == {} {
        return
    }
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(&device_impl.buffers, unpack_handle(VK_Buffer_Handle, buffer.handle))
    if impl == nil {
        return
    }

    if impl.destroyed {
        return
    }

    mapping := impl.map_state
    impl.map_state = Buffer_Map_State_Idle{}
    impl.mapped_ptr = nil

    // One decrement for the one buffer leaving a non-idle state, whichever it
    // was. Every add site is an `Idle` -> non-idle transition, so keeping the
    // decrement in one place keeps the counts balanced.
    #partial switch _ in mapping {
    case Buffer_Map_State_Idle:
    case:
        assert(
            intr.atomic_load_explicit(&device_impl.mapped_buffers, .Relaxed) > 0,
            "mapped_buffers underflow",
            loc,
        )
        intr.atomic_sub(&device_impl.mapped_buffers, 1)
    }

    switch &state in mapping {
    case Buffer_Map_State_Idle:
        return
    case Buffer_Map_State_Init:
        staging_buffer := staging_buffer_flush(&state.staging_buffer, loc)

        transition_src := Buffer_State_Transition {
            buffer = staging_buffer.buffer,
            from   = {.Map_Write},
            to     = {.Copy_Src},
        }

        deferred_writes := &device_impl.queue.deferred_writes

        // Held across the whole record: there is a single scratch encoder, so this
        // is what keeps a concurrent unmap or queue write from recording into it
        // at the same time.
        sync.guard(&deferred_writes.mtx)

        encoder := vk_deferred_writes_activate_locked(deferred_writes, loc)
        encoder_impl := vk_command_encoder_get_impl(encoder, loc)

        // The staging buffer is outside the transcript, so its Map_Write ->
        // Copy_Src transition is encoded directly. The destination's Copy_Dst
        // usage stays in the transcript and its transit barrier is prepended at
        // submit, ahead of this raw copy.
        _command_encoder_transition_buffers(encoder, {transition_src})
        buffer_tracker_set_single(
            &encoder_impl.cmdbuf.tracker.buffers,
            impl.tracker_index,
            buffer,
            {.Copy_Dst},
        )
        vk_flush_pending_transitions(device_impl, encoder_impl.cmdbuf, loc)
        // Internal copy of the whole allocation (including padding), so it
        // cannot go through the public copy validation.
        region := vk.BufferCopy {
            srcOffset = 0,
            dstOffset = 0,
            size      = vk.DeviceSize(staging_buffer.size),
        }
        staging_impl := vk_buffer_get_impl(state.staging_buffer.buffer, loc)
        device_impl.fp.CmdCopyBuffer(
            encoder_impl.cmdbuf.current_cmdbuf,
            staging_impl.vk_buffer,
            impl.vk_buffer,
            1,
            &region,
        )
        tracker_record_buffer_init(
            &encoder_impl.cmdbuf.tracker,
            buffer,
            {start = 0, end = staging_buffer.size},
            .Implicitly_Initialized,
        )

        vk_deferred_writes_insert_buffer_locked(deferred_writes, buffer)
        vk_deferred_writes_consume_locked(deferred_writes, staging_buffer)

    case Buffer_Pending_Mapping:
        // Mapping was requested but never resolved: abandon it and drop its
        // pending future so it is not reported as leaked at instance teardown.
        if state.future_id != 0 {
            adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
            instance_impl := vk_instance_get_impl(adapter_impl.instance, loc)
            sync.guard(&instance_impl.future_mtx)
            delete_key(&instance_impl.pending_futures, state.future_id)
            state.future_id = 0
        }
        return

    case Buffer_Map_State_Active:
        vk_buffer_flush_mapped_ranges(buffer, 0, uint(impl.size))
        when USE_VMA {
            vma.UnmapMemory(device_impl.vma_allocator, impl.vma_allocation)
        } else {
            // no-op: the memory block stays persistently mapped for its lifetime;
            // vk_memory_block_destroy is the only thing that unmaps it.
        }
        if state.mode == .Write {
            // Host writes become visible to later GPU work only through a
            // HOST_WRITE dependency. Leave the device tracker in the write-map
            // state so the next submission using the buffer emits that barrier.
            sync.guard(&device_impl.trackers_mtx)
            device_buffer_tracker_insert_single(
                t      = &device_impl.trackers.buffers,
                index  = impl.tracker_index,
                buffer = buffer,
                uses   = {.Map_Write},
            )
        }
    }
}

/*
Copies bytes from `data` into a mapped buffer range and flushes the write.

The destination range is validated as writable, so a read-only mapping or an
invalid range returns `.Error`. Non-coherent writes are flushed over the
affected atom-aligned range.

Inputs:

- `buffer`: Mapped buffer to write to.
- `offset`: Start offset of the destination range.
- `data`: Source host pointer.
- `size`: Number of bytes to copy.
- `loc`: Caller location for validation reports.

Returns:

- `.Success` after copying and flushing, or `.Error` when not writable.
*/
vk_buffer_write_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    dst, ok := vk_buffer_get_mapped_range_checked(buffer, offset, size, true, loc)
    if !ok {
        return .Error
    }
    copy(([^]u8)(dst)[:size], ([^]u8)(data)[:size])
    vk_buffer_flush_mapped_ranges(buffer, offset, size, loc)
    return .Success
}

/*
Increments the reference count of `buffer`.
*/
vk_buffer_add_ref :: proc(buffer: Buffer, loc := #caller_location) {
    impl := vk_buffer_get_impl(buffer, loc)
    add_ref(impl, loc)
}

/*
Reports whether `buffer_impl` is in the idle, unmapped state.

A buffer is usable by a submission or a queue write only when no map is active,
pending or created-with-mapping.
*/
vk_buffer_is_unmapped :: proc(impl: ^VK_Buffer_Impl) -> bool {
    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Idle:
        return true
    case:
        return false
    }
}

/*
Drops one reference from `buffer` and tears it down when none remain.

Before dropping the last application reference the buffer is unmapped so a
creation mapping can queue its deferred copy while a reference is still alive.
A release that leaves only deferred-write holds marks the buffer logically
destroyed while keeping the handle until the flush drops those holds. Once the
last reference is gone, the Vulkan resources are queued for deferred destruction
and the label and handle entry are removed.

Inputs:

- `buffer`: Buffer to release; a zero handle is ignored.
- `loc`: Caller location forwarded to unmapping and deletion.
*/
vk_buffer_release :: proc(buffer: Buffer, loc := #caller_location) {
    if buffer == {} {
        return
    }
    vk_buffer_release_impl(buffer, {}, false, loc)
}

/*
Releases a buffer whose last use is the submission named by `wait_on`.

The caller has already added one deferred-write hold and reference to the
buffer; this drops the hold and releases that reference, pinning the deferred
destruction to the known submission instead of guessing the next one.

Inputs:

- `buffer`: Live buffer held by a deferred-write batch.
- `wait_on`: Submission that consumed the buffer's staged copy.
- `loc`: Caller location forwarded to the release path.
*/
@(private)
vk_buffer_release_after :: proc(
    buffer: Buffer,
    wait_on: VK_Submit_Handle,
    loc := #caller_location,
) {
    impl := vk_buffer_get_impl(buffer, loc)
    intr.atomic_sub(&impl.deferred_holds, 1)
    vk_buffer_release_impl(buffer, wait_on, true, loc)
}

/*
Shared reference-release body for `vk_buffer_release` and
`vk_buffer_release_after`.

Unmapping happens before the reference count is decremented because unmapping a
creation buffer may queue a deferred copy and take a new hold that needs a live
reference. The `have_wait_on` flag distinguishes the final hold release, which
already knows its submission, from an application release, which may mark the
buffer logically destroyed while holds remain.

Inputs:

- `buffer`: Buffer handle to release.
- `wait_on`: Submission to pin destruction to when `have_wait_on` is set.
- `have_wait_on`: Whether this call is completing a deferred-write hold.
- `loc`: Caller location for lookup assertions and deferred destruction.
*/
@(private = "file")
vk_buffer_release_impl :: proc(
    buffer: Buffer,
    wait_on: VK_Submit_Handle,
    have_wait_on: bool,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(&device_impl.buffers, unpack_handle(VK_Buffer_Handle, buffer.handle))
    if impl == nil {
        return
    }
    // Unmap before dropping the last app reference: vk_buffer_unmap may queue a
    // deferred copy and take a hold needing a live refcount. Holds aren't
    // owners, so test for "only non-hold reference", not ref == 1; otherwise we
    // skip the unmap, mark the buffer destroyed while still mapped, and leak
    // mapped_buffers.
    ref_count := intr.atomic_load_explicit(&impl.ref, .Acquire)
    holds := intr.atomic_load_explicit(&impl.deferred_holds, .Acquire)
    // Once only deferred-write holds remain, repeated public releases must not
    // consume one of their references. Hold discharge paths decrement
    // `deferred_holds` before entering, so they still pass this check.
    if !have_wait_on && impl.public_released && ref_count <= holds {
        return
    }
    last_owner := ref_count == holds + 1
    did_unmap := false
    if last_owner && !impl.destroyed {
        switch _ in impl.map_state {
        case Buffer_Map_State_Init, Buffer_Map_State_Active, Buffer_Pending_Mapping:
            vk_buffer_unmap(buffer, loc)
            did_unmap = true
        case Buffer_Map_State_Idle:
        // nothing mapped, nothing to do
        }
    }

    last := release_ref(impl, loc)

    // A public release that leaves only deferred-write holds still means the
    // application is done with the buffer. Mark it destroyed for validation
    // and record that only holds remain; the handle survives until the flush
    // drops those holds. A plain last release ends with both counters at zero
    // and is not a logical destroy.
    if !have_wait_on {
        remaining_holds := intr.atomic_load_explicit(&impl.deferred_holds, .Acquire)
        remaining_ref := intr.atomic_load_explicit(&impl.ref, .Acquire)
        if remaining_holds > 0 && remaining_ref == remaining_holds {
            impl.public_released = true
            if !impl.destroyed {
                impl.destroyed = true
                intr.atomic_add(&device_impl.destroyed_resources, 1)
            }
        }
    }

    if last {
        if !impl.destroy_enqueued {
            if !impl.destroyed {
                // Unmap here when the last owner did not unmap above, e.g. a
                // reference-counted path where the owner check did not match.
                if !did_unmap && intr.atomic_load_explicit(&impl.ref, .Acquire) > 0 {
                    switch _ in impl.map_state {
                    case Buffer_Map_State_Init, Buffer_Map_State_Active, Buffer_Pending_Mapping:
                        vk_buffer_unmap(buffer, loc)
                    case Buffer_Map_State_Idle:
                    // nothing mapped, nothing to do
                    }
                }
            }

            // Unmapping may have queued a deferred copy and taken a hold. That
            // hold owns the final release; removing the handle here would make
            // the flush unable to resolve it.
            if intr.atomic_load_explicit(&impl.ref, .Acquire) != 0 {
                return
            }

            deferred: VK_Deferred_Resource = VK_Deferred_Buffer {
                buffer         = impl.vk_buffer,
                tracker_index  = impl.tracker_index,
                vma_allocation = impl.vma_allocation,
                gpu_allocation = impl.gpu_allocation,
                init           = impl.init,
            }
            if have_wait_on {
                vk_deferred_add_resource_after(&device_impl.deferred, &deferred, wait_on, loc)
            } else {
                vk_deferred_add_resource(
                    &device_impl.deferred,
                    &device_impl.submitter,
                    &deferred,
                    loc,
                )
            }
            impl.destroy_enqueued = true
        }

        vk_label_remove(&device_impl.labels, .Buffer, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.buffers, impl.handle)
    }
}

/*
Validated, padded form of a `Buffer_Descriptor` shared by the buffer backends.

`size` is the allocation size after alignment and the optional vertex extra
byte, while `visible_size` is the requested application size. `tail_start` is
where padding past the visible range begins, and `usage` is the internal usage
set with implicit copy and query bits already included.
*/
Buffer_Descriptor_Impl :: struct {
    size:               u64,
    visible_size:       u64,
    tail_start:         u64,
    usage:              Buffer_Uses,
    mapped_at_creation: bool,
}

/*
Validates a buffer descriptor and derives the backend creation parameters.

The checks cover empty or unknown usage bits, the Map_Read/Map_Write conflict,
the device size limit, feature gates for ray-tracing and unrestricted index
buffers, and the mapping-versus-copy restrictions when
`Mappable_Primary_Buffers` is unavailable. On success it adds implicit usages
and computes the aligned allocation size and padding tail.

Inputs:

- `device`: Device the buffer will be created on.
- `descriptor`: Application buffer descriptor.
- `loc`: Caller location for validation reports.

Returns:

- The derived `Buffer_Descriptor_Impl` and `true`, or a zero descriptor and
  `false` when validation failed.
*/
@(require_results)
pre_device_create_buffer :: proc(
    device: Device,
    descriptor: Buffer_Descriptor,
    loc := #caller_location,
) -> (
    Buffer_Descriptor_Impl,
    bool,
) {
    assert(device != {}, "invalid device", loc)

    // Basic usage validation: at least one bit, no conflicting map modes and no
    // bits outside the public enum.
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

    device_impl := _device_get_internal_impl(device, loc)

    valid &= gpu_validate(
        device,
        descriptor.size <= device_impl.limits.max_buffer_size,
        "buffer size exceeds the device limit",
        loc,
    )

    // Acceleration-structure input buffers need one of the ray-tracing features.
    if buffer_usage_intersects(descriptor.usage, {.Blas_Input, .Tlas_Input}) {
        valid &= gpu_validate(
            device,
            has_any_features(device_impl.features[:], {.Ray_Query, .Ray_Tracing_Pipelines}),
            "ray tracing buffer usage requires the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
            loc,
        )
    }

    // Attribute buffers that also act as index buffers need the relaxed feature.
    if .Index in descriptor.usage &&
       buffer_usage_intersects(descriptor.usage, {.Vertex, .Uniform, .Indirect, .Storage}) {
        valid &= gpu_validate(
            device,
            .Unrestricted_Index_Buffer in device_impl.dl_features,
            "index buffers with other usages require [Unrestricted_Index_Buffer]",
            loc,
        )
    }

    // Without the primary-mappable feature, mapping usages may only pair with
    // the copy usage that initialization and readback need.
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

    // Build the internal tracked usage set; extra bits drive initialization
    // clears and query formatting without changing the public usage mask.
    usage := map_buffer_usage(descriptor.usage)

    if .Indirect in descriptor.usage {
        usage |= {.Storage_Read_Only, .Storage_Read_Write}
    }

    if .Query_Resolve in descriptor.usage {
        usage |= BUFFER_USES_TIMESTAMP_NORMALIZATION
    }

    if descriptor.mapped_at_creation {
        // Mapped-at-creation sizes must be copy-aligned so the unmap copy and
        // initialization tracker work in complete units.
        valid &= gpu_validate(
            device,
            is_multiple_of(descriptor.size, COPY_BUFFER_ALIGNMENT),
            "Unaligned size",
            loc,
        )
        if .Map_Write not_in descriptor.usage {
            // we are going to be copying into it, internally
            usage |= {.Copy_Dst}
        }
    } else {
        // We are required to zero out (initialize) all memory. This is done
        // on demand using buffer_clear which requires write transfer usage
        usage |= {.Copy_Dst}
    }

    if !valid {
        return {}, false
    }

    // Buffer sizes are subject to a few constraints:
    //
    // - Applications may request any byte-aligned size.
    // - Vertex buffers get an extra byte to allow simulating an empty range at
    //   the end, which Vulkan does not natively support.
    // - The final size must be a non-zero multiple of 4.
    //
    // Since initialization operates in 4-byte units, we eagerly zero-initialize
    // any bytes beyond the application-visible range.
    actual_size: u64
    if descriptor.size == 0 {
        actual_size = COPY_BUFFER_ALIGNMENT
    } else if .Vertex in descriptor.usage {
        actual_size = descriptor.size + 1
    } else {
        actual_size = descriptor.size
    }

    // Round the allocation size up and derive where the padding tail starts from
    // the original requested size rounded down.
    actual_size = align_size(actual_size, COPY_BUFFER_ALIGNMENT)
    tail_start := descriptor.size &~ (COPY_BUFFER_ALIGNMENT - 1)
    assert(actual_size - 4 <= tail_start)

    return {
            size               = actual_size,
            visible_size       = descriptor.size,
            usage              = usage,
            tail_start         = tail_start,
            mapped_at_creation = descriptor.mapped_at_creation,
        }, true
}

/*
Finishes buffer creation by setting up contents, mapping state and tracking.

The allocation must already exist and be bound. A host-visible buffer is zeroed
immediately through a mapping and marked initialized. A non-visible buffer with
allocation padding queues a deferred zero-fill for the tail; the rest is cleared
on demand when first read. Mapped-at-creation buffers either zero and map their
visible range directly (`Map_Write`) or keep a staging buffer until unmap. The
device buffer tracker entry is installed with the initial usage state.

Inputs:

- `device`: Device owning the buffer.
- `buffer`: Newly created and bound buffer handle.
- `descriptor`: Validated descriptor from `pre_device_create_buffer`.
- `loc`: Caller location for reports and helper calls.

Returns:

- `true` on success, or `false` after reporting an out-of-memory error for the
  staging buffer.
*/
post_device_create_buffer :: proc(
    device: Device,
    buffer: Buffer,
    descriptor: Buffer_Descriptor_Impl,
    loc := #caller_location,
) -> bool {
    device_impl := _device_get_internal_impl(device, loc)
    buffer_impl := vk_buffer_get_impl(buffer, loc)

    buffer_impl.tracker_index = shared_tracker_index_allocator_alloc(
        &device_impl.tracker_indices.buffers,
    )

    // A CPU-visible buffer starts zero-filled and defined, matching WebGPU's
    // mapped-at-creation guarantee and the backend's eager initialisation. Mapping marks
    // the whole allocation initialized.
    zero_buffer_mapping :: proc(buffer: Buffer, buffer_impl: ^VK_Buffer_Impl, size: u64) {
        ptr := buffer_map_sync(buffer, .Write, 0, uint(size))
        assert(ptr != nil)
        mem.zero(ptr, int(size))
        // Unmapping flushes the writes on non-coherent memory and records the
        // host-write state for the next submission.
        buffer_unmap(buffer)
        buffer_init_tracker_mark_initialized(&buffer_impl.init, 0, size)
    }

    tail_start := descriptor.tail_start
    actual_size := descriptor.size

    buffer_use: Buffer_Uses
    if !descriptor.mapped_at_creation {
        if .Map_Write in descriptor.usage || .Map_Read in descriptor.usage {
            zero_buffer_mapping(buffer, buffer_impl, actual_size)
            // The allocation was zeroed through a host mapping; later GPU
            // work needs a HOST_WRITE dependency on these bytes.
            buffer_use = {.Map_Write}
        } else if tail_start != descriptor.size {
            queue := device_get_queue(device, loc)
            defer queue_release(queue)
            queue_impl := vk_queue_get_impl(queue, loc)

            // The buffer has padding past its application-visible size, and
            // can't be zeroed through a map. Schedule the fill into the next
            // queue submission, so the padding is defined before any aligned
            // copy can read it.
            {
                sync.guard(&device_impl.trackers_mtx)
                device_buffer_tracker_insert_single(
                    &device_impl.trackers.buffers,
                    buffer_impl.tracker_index,
                    buffer,
                    {.Copy_Dst},
                )
            }
            vk_deferred_writes_clear_buffer(
                &queue_impl.deferred_writes,
                buffer,
                tail_start,
                actual_size - tail_start,
                loc,
            )

            return true
        }
    } else if .Map_Write in descriptor.usage {
        // Mapped-at-creation with Map_Write. Zero the whole allocation so
        // unwritten bytes read as zeros, then map the application-visible
        // portion separately, don't expose the tail to the app.
        zero_buffer_mapping(buffer, buffer_impl, actual_size)
        map_size := descriptor.visible_size
        if map_size == 0 {
            // No mapping call below to count the transition, so count it here.
            buffer_impl.map_state = Buffer_Map_State_Active {
                ptr         = nil,
                is_coherent = true,
                range       = {0, 0},
                mode        = .Write,
            }
            intr.atomic_add(&vk_device_get_impl(device, loc).mapped_buffers, 1)
        } else {
            // `buffer_map_sync` builds the Active state and counts the
            // `Idle` -> `Active` transition.
            ptr := buffer_map_sync(buffer, .Write, 0, uint(map_size))
            ensure(ptr != nil, "failed to map the application-visible range", loc)
        }
        buffer_use = {.Map_Write}
    } else {
        // Mapped-at-creation without Map_Write. Zero-initialize a staging buffer
        // covering the entire buffer (including tail); a single mapping is fine
        // since get_mapped_range only exposes the application-visible range.
        // Unmapping copies it in and marks the range initialized.
        staging_buffer: Staging_Buffer
        if !staging_buffer_init_or_error(&staging_buffer, device, actual_size, loc) {
            gpu_report_error(
                device,
                .Out_Of_Memory,
                "failed to allocate buffer initialization staging buffer",
                loc,
            )
            return false
        }
        staging_buffer_write_zeros(&staging_buffer)

        buffer_impl.map_state = Buffer_Map_State_Init {
            staging_buffer = staging_buffer,
        }
        intr.atomic_add(&vk_device_get_impl(device, loc).mapped_buffers, 1)
        buffer_use = {.Copy_Dst}
    }

    {
        sync.guard(&device_impl.trackers_mtx)
        device_buffer_tracker_insert_single(
            &device_impl.trackers.buffers,
            buffer_impl.tracker_index,
            buffer,
            buffer_use,
        )
    }
    return true
}
