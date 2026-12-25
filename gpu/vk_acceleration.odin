#+build !js
#+vet explicit-allocators
package gpu

// Core
import "core:log"

// Vendor
import gpua "allocator"
import "lib/vma"
import vk "vendor:vulkan"

/*
Vulkan acceleration-structure helpers.

These are the shared pieces behind BLAS and TLAS creation and recording: the
internal acceleration buffer (storage, scratch, TLAS instance data and shader
binding tables), device-address lookups, the public-to-Vulkan flag
conversions, and the scratch alignment applied when a build address is handed
to Vulkan. `VK_Accel_Buffer` is private to the backend and never exposed as a
public `Buffer` handle.
*/

/*
Internal buffer used by acceleration structures (storage, scratch and TLAS
instance data). It is not exposed as a public `Buffer` handle.

The buffer records which allocator owns it so destruction goes through the
same path without re-probing the creation options. `mapped` is non-nil only
for host-visible buffers.
*/
VK_Accel_Buffer :: struct {
    // Raw Vulkan buffer handle; zero when the struct hold no allocation.
    buffer:         vk.Buffer,
    // Allocated size in bytes.
    size:           vk.DeviceSize,
    // Host mapping for host-visible buffers, or `nil`.
    mapped:         rawptr,
    // VMA allocation used when `USE_VMA` is enabled.
    vma_allocation: vma.Allocation,
    // Internal allocator allocation used when `USE_VMA` is disabled.
    gpu_allocation: gpua.VK_Allocation,
}

/*
Destroys an acceleration buffer and resets it to zero.

The allocation is released through the backend that created it: VMA unmaps
the host mapping when present and destroys the buffer, while the internal
allocator destroys the Vulkan buffer and frees the tracked memory range. Zero
handles are ignored, so repeated cleanup is harmless.
*/
vk_accel_buffer_destroy :: proc(
    device_impl: ^VK_Device_Impl,
    buffer: ^VK_Accel_Buffer,
    loc := #caller_location,
) {
    // Nothing to release when the buffer was never created.
    if buffer.buffer == {} {
        return
    }

    when USE_VMA {
        // Unmap the mapping made at creation before freeing the allocation.
        if buffer.mapped != nil {
            vma.UnmapMemory(device_impl.vma_allocator, buffer.vma_allocation)
        }
        vma.DestroyBuffer(device_impl.vma_allocator, buffer.buffer, buffer.vma_allocation)
    } else {
        // The internal allocator owns the memory range separately from the
        // Vulkan buffer.
        device_impl.fp.DestroyBuffer(device_impl.vk_device, buffer.buffer, nil)
        if err := gpua.vk_allocator_free(&device_impl.gpu_allocator, &buffer.gpu_allocation);
           err != .None {
            log.errorf(
                "VULKAN: failed to free acceleration buffer allocation: %v",
                err,
                location = loc,
            )
        }
    }
    buffer^ = {}
}

/*
Creates an internal acceleration buffer of `size` bytes for `usage`.

Host-visible buffers are requested with a coherent mapping and exposed through
`out.mapped`, while device-only buffers stay in device-local memory. A zero
size is bumped to 16 bytes because Vulkan requires a non-zero buffer size.
The allocation goes through VMA or the internal Vulkan allocator depending on
`USE_VMA`.

Inputs:

- `device`: Device reporting validation errors.
- `device_impl`: Resolved impl of `device` that owns the allocators.
- `size`: Requested size in bytes; zero is treated as 16.
- `usage`: Vulkan buffer usage flags for the buffer.
- `host_visible`: Whether the buffer should be mapped for host access.
- `label`: Name stored on the allocation for memory reports.
- `loc`: Caller location forwarded to error reports.

Returns:

- The created buffer and `true`, or a zero value and `false` on failure.
*/
vk_accel_buffer_create :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    size: vk.DeviceSize,
    usage: vk.BufferUsageFlags,
    host_visible: bool,
    label: string,
    loc := #caller_location,
) -> (
    out: VK_Accel_Buffer,
    ok: bool,
) {
    // Vulkan rejects zero-sized buffers; keep the minimum allocation size.
    buffer_size := size
    if buffer_size == 0 {
        buffer_size = 16
    }
    vk_info := vk.BufferCreateInfo {
        sType       = .BUFFER_CREATE_INFO,
        size        = buffer_size,
        usage       = usage,
        sharingMode = .EXCLUSIVE,
    }

    // Host-visible buffers need coherent host memory; everything else stays in
    // device-local memory.
    mem_flags: vk.MemoryPropertyFlags
    if host_visible {
        mem_flags = {.HOST_VISIBLE, .HOST_COHERENT}
    } else {
        mem_flags = {.DEVICE_LOCAL}
    }

    vk_buffer: vk.Buffer
    when USE_VMA {
        // Create through VMA with the device's valid memory type mask; host
        // buffers ask for random access and a persistent mapping.
        alloc_info: vma.AllocationCreateInfo
        alloc_info.usage = .AUTO
        alloc_info.requiredFlags = mem_flags
        alloc_info.memoryTypeBits = device_impl.valid_memory_type_bits
        if host_visible {
            alloc_info.flags = {.HOST_ACCESS_RANDOM, .MAPPED}
        }
        alloc_info.minAlignment = 16
        vma_allocation: vma.Allocation
        vma_alloc_info: vma.AllocationInfo
        if res := vma.CreateBuffer(
            device_impl.vma_allocator,
            vk_info,
            alloc_info,
            &vk_buffer,
            &vma_allocation,
            &vma_alloc_info,
        ); res != .SUCCESS {
            vk_try(device, res, "vmaCreateBuffer", loc)
            return {}, false
        }
        out.buffer = vk_buffer
        out.size = buffer_size
        out.vma_allocation = vma_allocation

        // Map host-visible memory; a failed mapping destroys the buffer that
        // was just created.
        if host_visible {
            mapped: rawptr
            if res := vma.MapMemory(device_impl.vma_allocator, vma_allocation, &mapped);
               res != .SUCCESS {
                vk_try(device, res, "vmaMapMemory", loc)
                vma.DestroyBuffer(device_impl.vma_allocator, vk_buffer, vma_allocation)
                return {}, false
            }
            out.mapped = mapped
        }
        return out, true
    } else {
        // Create the raw buffer first, then allocate memory for its
        // requirements from the internal allocator.
        if res := device_impl.fp.CreateBuffer(device_impl.vk_device, &vk_info, nil, &vk_buffer);
           res != .SUCCESS {
            vk_try(device, res, "vkCreateBuffer", loc)
            return {}, false
        }

        requirements: vk.MemoryRequirements
        device_impl.fp.GetBufferMemoryRequirements(device_impl.vk_device, vk_buffer, &requirements)
        masked := requirements
        masked.memoryTypeBits &= device_impl.valid_memory_type_bits
        if masked.memoryTypeBits == 0 {
            device_impl.fp.DestroyBuffer(device_impl.vk_device, vk_buffer, nil)
            gpu_report_validation_error(
                device,
                "no valid memory type for acceleration buffer",
                loc,
            )
            return {}, false
        }

        // Host-visible buffers prefer CPU-to-GPU memory; the allocator maps
        // the range for host access.
        alloc_desc := gpua.VK_Allocation_Create_Desc {
            name              = label,
            requirements      = masked,
            location          = host_visible ? .Cpu_To_Gpu : .Gpu_Only,
            linear            = true,
            allocation_scheme = gpua.VK_ALLOCATION_SCHEME_MANAGED,
        }
        allocation: gpua.VK_Allocation
        gpua.gpu_alloc_check(
            gpua.vk_allocator_allocate(&device_impl.gpu_allocator, alloc_desc, &allocation, loc),
        )

        // Bind the memory at the allocation's offset; a failure rolls back
        // both the Vulkan buffer and the memory allocation.
        if res := device_impl.fp.BindBufferMemory(
            device_impl.vk_device,
            vk_buffer,
            allocation.device_memory,
            vk.DeviceSize(allocation.offset),
        ); res != .SUCCESS {
            vk_try(device, res, "vkBindBufferMemory", loc)
            device_impl.fp.DestroyBuffer(device_impl.vk_device, vk_buffer, nil)
            _ = gpua.vk_allocator_free(&device_impl.gpu_allocator, &allocation)
            return {}, false
        }
        out.buffer = vk_buffer
        out.size = buffer_size
        out.gpu_allocation = allocation

        // Host-visible memory must have been mapped by the allocator.
        if host_visible {
            out.mapped = allocation.mapped_ptr
            if out.mapped == nil {
                gpu_report_validation_error(
                    device,
                    "host-visible acceleration buffer was not mapped",
                    loc,
                )
                vk_accel_buffer_destroy(device_impl, &out, loc)
                return {}, false
            }
        }
        return out, true
    }
}

/*
Returns the device address of a Vulkan buffer.

Prefers the `VK_KHR_buffer_device_address` entry point and falls back to the
Vulkan 1.2 core `vkGetBufferDeviceAddress`. A missing entry point logs an
error and returns zero so callers never build with a null address by accident.
*/
vk_accel_buffer_device_address :: proc(
    device_impl: ^VK_Device_Impl,
    raw_buffer: vk.Buffer,
    loc := #caller_location,
) -> vk.DeviceAddress {
    info := vk.BufferDeviceAddressInfo {
        sType  = .BUFFER_DEVICE_ADDRESS_INFO,
        buffer = raw_buffer,
    }

    // Prefer the extension entry point; fall back to the core 1.2 function.
    if device_impl.fp.GetBufferDeviceAddressKHR != nil {
        return device_impl.fp.GetBufferDeviceAddressKHR(device_impl.vk_device, &info)
    }
    if device_impl.fp.GetBufferDeviceAddress != nil {
        return device_impl.fp.GetBufferDeviceAddress(device_impl.vk_device, &info)
    }
    log.error("VULKAN: vkGetBufferDeviceAddress is unavailable", location = loc)
    return 0
}

/*
Returns the device address of an acceleration structure.

The entry point is only loaded with the ray tracing extensions; when it is
missing the function returns zero.
*/
vk_accel_structure_device_address :: proc(
    device_impl: ^VK_Device_Impl,
    acceleration_structure: vk.AccelerationStructureKHR,
) -> vk.DeviceAddress {
    info := vk.AccelerationStructureDeviceAddressInfoKHR {
        sType                 = .ACCELERATION_STRUCTURE_DEVICE_ADDRESS_INFO_KHR,
        accelerationStructure = acceleration_structure,
    }

    // Without the extension there is no address to query.
    if device_impl.fp.GetAccelerationStructureDeviceAddressKHR == nil {
        return 0
    }
    return device_impl.fp.GetAccelerationStructureDeviceAddressKHR(device_impl.vk_device, &info)
}

/*
Returns the device's required scratch-buffer offset alignment.

The adapter property is read from the acceleration-structure properties; a
missing property or a zero value falls back to 1 so aligned addresses still
work.
*/
vk_accel_scratch_alignment :: proc(device_impl: ^VK_Device_Impl) -> u32 {
    adapter_impl := vk_adapter_get_impl(device_impl.adapter)

    // Use the device's reported alignment when the properties are available.
    if props, ok := adapter_impl.vk_properties.acceleration_structure.?; ok {
        return max(props.minAccelerationStructureScratchOffsetAlignment, 1)
    }
    return 1
}

/*
Returns the aligned device address of a scratch buffer.

Scratch buffers are allocated with extra `alignment - 1` bytes so rounding the
buffer's base address up to the device's scratch alignment still leaves a full
scratch range.
*/
vk_accel_scratch_device_address :: proc(
    device_impl: ^VK_Device_Impl,
    scratch: VK_Accel_Buffer,
) -> vk.DeviceAddress {
    base := vk_accel_buffer_device_address(device_impl, scratch.buffer)
    alignment := u64(vk_accel_scratch_alignment(device_impl))

    // Round the base address up to the scratch offset alignment.
    return vk.DeviceAddress(align_size(u64(base), alignment))
}

/*
Allocates the storage buffer and acceleration structure handle for `size`
bytes. Used by copy/compaction destinations, which bypass the build-size
query and take their size from an explicit descriptor or query result.

Inputs:

- `device`: Device reporting validation errors.
- `device_impl`: Resolved impl of `device` that owns the Vulkan calls.
- `type`: Whether the structure is a bottom-level or top-level structure.
- `size`: Storage size in bytes, from the descriptor or a compaction query.
- `label`: Name stored on the storage allocation for memory reports.
- `loc`: Caller location forwarded to error reports and Vulkan calls.

Returns:

- The created acceleration structure handle, its storage buffer, and `true`,
  or zero values and `false` on failure.
*/
vk_accel_create_structure :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    type: vk.AccelerationStructureTypeKHR,
    size: vk.DeviceSize,
    label: string,
    loc := #caller_location,
) -> (
    acceleration: vk.AccelerationStructureKHR,
    storage: VK_Accel_Buffer,
    ok: bool,
) {
    // The storage buffer needs both acceleration-structure and device-address
    // usage.
    allocated, allocated_ok := vk_accel_buffer_create(
        device,
        device_impl,
        size,
        {.ACCELERATION_STRUCTURE_STORAGE_KHR, .SHADER_DEVICE_ADDRESS},
        false,
        label,
        loc,
    )
    if !gpu_validate(
        device,
        allocated_ok,
        "failed to allocate acceleration structure storage buffer",
        loc,
    ) {
        return {}, {}, false
    }

    // Wrap the storage buffer in an acceleration structure handle.
    create_info := vk.AccelerationStructureCreateInfoKHR {
        sType  = .ACCELERATION_STRUCTURE_CREATE_INFO_KHR,
        buffer = allocated.buffer,
        offset = 0,
        size   = size,
        type   = type,
    }
    if res := device_impl.fp.CreateAccelerationStructureKHR(
        device_impl.vk_device,
        &create_info,
        nil,
        &acceleration,
    ); res != .SUCCESS {
        // Free the storage buffer when the handle cannot be created.
        vk_accel_buffer_destroy(device_impl, &allocated, loc)
        vk_try(device, res, "vkCreateAccelerationStructureKHR", loc)
        return {}, {}, false
    }
    storage = allocated
    return acceleration, storage, true
}
