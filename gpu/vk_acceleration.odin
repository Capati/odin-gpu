#+build !js
package gpu

// Core
import "core:log"

// Vendor
import gpua "allocator"
import "lib/vma"
import vk "vendor:vulkan"

// Internal buffer used by acceleration structures (storage, scratch and TLAS
// instance data). It is not exposed as a public `Buffer` handle.
VK_Accel_Buffer :: struct {
    buffer:         vk.Buffer,
    size:           vk.DeviceSize,
    mapped:         rawptr,
    vma_allocation: vma.Allocation,
    gpu_allocation: gpua.VK_Allocation,
}

vk_accel_buffer_destroy :: proc(
    device_impl: ^VK_Device_Impl,
    buffer: ^VK_Accel_Buffer,
    loc := #caller_location,
) {
    if buffer.buffer == {} {
        return
    }
    when USE_VMA {
        if buffer.mapped != nil {
            vma.UnmapMemory(device_impl.vma_allocator, buffer.vma_allocation)
        }
        vma.DestroyBuffer(device_impl.vma_allocator, buffer.buffer, buffer.vma_allocation)
    } else {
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

    mem_flags: vk.MemoryPropertyFlags
    if host_visible {
        mem_flags = {.HOST_VISIBLE, .HOST_COHERENT}
    } else {
        mem_flags = {.DEVICE_LOCAL}
    }

    vk_buffer: vk.Buffer
    when USE_VMA {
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

vk_accel_buffer_device_address :: proc(
    device_impl: ^VK_Device_Impl,
    raw_buffer: vk.Buffer,
    loc := #caller_location,
) -> vk.DeviceAddress {
    info := vk.BufferDeviceAddressInfo {
        sType  = .BUFFER_DEVICE_ADDRESS_INFO,
        buffer = raw_buffer,
    }
    if device_impl.fp.GetBufferDeviceAddressKHR != nil {
        return device_impl.fp.GetBufferDeviceAddressKHR(device_impl.vk_device, &info)
    }
    if device_impl.fp.GetBufferDeviceAddress != nil {
        return device_impl.fp.GetBufferDeviceAddress(device_impl.vk_device, &info)
    }
    log.error("VULKAN: vkGetBufferDeviceAddress is unavailable", location = loc)
    return 0
}

vk_accel_structure_device_address :: proc(
    device_impl: ^VK_Device_Impl,
    acceleration_structure: vk.AccelerationStructureKHR,
) -> vk.DeviceAddress {
    info := vk.AccelerationStructureDeviceAddressInfoKHR {
        sType                 = .ACCELERATION_STRUCTURE_DEVICE_ADDRESS_INFO_KHR,
        accelerationStructure = acceleration_structure,
    }
    if device_impl.fp.GetAccelerationStructureDeviceAddressKHR == nil {
        return 0
    }
    return device_impl.fp.GetAccelerationStructureDeviceAddressKHR(device_impl.vk_device, &info)
}

vk_conv_acceleration_structure_flags :: proc(
    flags: Acceleration_Structure_Flags,
) -> vk.BuildAccelerationStructureFlagsKHR {
    out: vk.BuildAccelerationStructureFlagsKHR
    if .Allow_Update in flags {
        out += {.ALLOW_UPDATE}
    }
    if .Allow_Compaction in flags {
        out += {.ALLOW_COMPACTION}
    }
    if .Prefer_Fast_Trace in flags {
        out += {.PREFER_FAST_TRACE}
    }
    if .Prefer_Fast_Build in flags {
        out += {.PREFER_FAST_BUILD}
    }
    if .Low_Memory in flags {
        out += {.LOW_MEMORY}
    }
    return out
}

vk_conv_acceleration_geometry_flags :: proc(
    flags: Acceleration_Structure_Geometry_Flags,
) -> vk.GeometryFlagsKHR {
    out: vk.GeometryFlagsKHR
    if .Opaque in flags {
        out += {.OPAQUE}
    }
    if .No_Duplicate_Any_Hit_Invocation in flags {
        out += {.NO_DUPLICATE_ANY_HIT_INVOCATION}
    }
    return out
}

vk_conv_acceleration_instance_flags :: proc(
    flags: Acceleration_Structure_Instance_Flags,
) -> vk.GeometryInstanceFlagsKHR {
    out: vk.GeometryInstanceFlagsKHR
    if .Front_Face_CCW in flags {
        out += {.TRIANGLE_FLIP_FACING}
    }
    if .Force_Opaque in flags {
        out += {.FORCE_OPAQUE}
    }
    if .Force_No_Opaque in flags {
        out += {.FORCE_NO_OPAQUE}
    }
    return out
}

vk_accel_scratch_alignment :: proc(device_impl: ^VK_Device_Impl) -> u32 {
    adapter_impl := vk_adapter_get_impl(device_impl.adapter)
    if props, ok := adapter_impl.vk_properties.acceleration_structure.?; ok {
        return max(props.minAccelerationStructureScratchOffsetAlignment, 1)
    }
    return 1
}

vk_accel_scratch_device_address :: proc(
    device_impl: ^VK_Device_Impl,
    scratch: VK_Accel_Buffer,
) -> vk.DeviceAddress {
    base := vk_accel_buffer_device_address(device_impl, scratch.buffer)
    alignment := u64(vk_accel_scratch_alignment(device_impl))
    return vk.DeviceAddress((u64(base) + alignment - 1) & ~(alignment - 1))
}

// Allocates the storage buffer and acceleration structure handle for `size`
// bytes. Used by copy/compaction destinations, which bypass the build-size
// query and take their size from an explicit descriptor or query result.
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
        vk_accel_buffer_destroy(device_impl, &allocated, loc)
        vk_try(device, res, "vkCreateAccelerationStructureKHR", loc)
        return {}, {}, false
    }
    storage = allocated
    return acceleration, storage, true
}
