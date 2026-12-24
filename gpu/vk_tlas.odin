#+build !js
package gpu

// Core
import hm "core:container/handle_map"
import "core:strings"

// Vendor
import vk "vendor:vulkan"

VK_Tlas_Handle :: distinct hm.Handle64

VK_Tlas_Impl :: struct {
    device:              Device,
    ref:                 Ref_Count_Type,
    handle:              VK_Tlas_Handle,
    vk_acceleration:     vk.AccelerationStructureKHR,
    storage:             VK_Accel_Buffer,
    scratch:             VK_Accel_Buffer,
    instances:           VK_Accel_Buffer,
    scratch_address:     vk.DeviceAddress,
    device_address:      vk.DeviceAddress,
    instances_address:   vk.DeviceAddress,
    max_instances:       u32,
    flags:               Acceleration_Structure_Flags,
    update_mode:         Acceleration_Structure_Update_Mode,
    // Number of instances of the last build that can be the source of a refit.
    last_instance_count: u32,
    has_last_build:      bool,
    label:               string,
    built:               bool,
    // True for destinations allocated by `device_create_tlas_copy`; such
    // structures are populated only by copy commands and cannot be built.
    copy_target:         bool,
    destroyed:           bool,
}

@(require_results)
vk_tlas_get_impl :: #force_inline proc "contextless" (
    tlas: Tlas,
    loc := #caller_location,
) -> ^VK_Tlas_Impl {
    device_impl := vk_device_get_impl(tlas.device, loc)
    return get_handle_impl(&device_impl.tlas_s, tlas.handle, loc)
}

@(require_results)
vk_tlas_get_internal_impl :: #force_inline proc "contextless" (
    tlas: Tlas,
    loc := #caller_location,
) -> ^VK_Tlas_Impl {
    return vk_tlas_get_impl(tlas, loc)
}

// The Odin API exposes dense instance slices, so the active-slot pattern of
// the last build is fully described by its instance count.
@(require_results)
vk_tlas_build_signature_matches :: proc(tlas_impl: ^VK_Tlas_Impl, instance_count: int) -> bool {
    if !tlas_impl.has_last_build || instance_count < 0 {
        return false
    }
    return u64(tlas_impl.last_instance_count) == u64(instance_count)
}

vk_tlas_record_build_signature :: proc(tlas_impl: ^VK_Tlas_Impl, instance_count: int) {
    if instance_count < 0 {
        return
    }
    tlas_impl.last_instance_count = u32(instance_count)
    tlas_impl.has_last_build = true
}

@(require_results)
vk_create_tlas :: proc(
    device: Device,
    descriptor: Tlas_Descriptor,
    loc := #caller_location,
) -> Tlas {
    impl := vk_device_get_impl(device, loc)

    if !gpu_validate(
        device,
        device_supports_acceleration_structures(device),
        "TLAS creation requires the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        descriptor.max_instances > 0,
        "TLAS descriptor max_instances must be non-zero",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        .Use_Transform not_in descriptor.flags,
        "Use_Transform is not valid on a TLAS",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        impl.fp.CreateAccelerationStructureKHR != nil,
        "Vulkan acceleration structures are unavailable",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        impl.fp.GetAccelerationStructureBuildSizesKHR != nil,
        "Vulkan acceleration structure build sizes are unavailable",
        loc,
    ) {
        return {}
    }

    adapter_impl := vk_adapter_get_impl(impl.adapter, loc)
    if props, props_ok := adapter_impl.vk_properties.acceleration_structure.?; props_ok {
        if !gpu_validate(
            device,
            u64(descriptor.max_instances) <= props.maxInstanceCount,
            "TLAS instance count exceeds device limit",
            loc,
        ) {
            return {}
        }
    }

    instances_data := vk.AccelerationStructureGeometryInstancesDataKHR {
        sType           = .ACCELERATION_STRUCTURE_GEOMETRY_INSTANCES_DATA_KHR,
        arrayOfPointers = false,
    }
    geometry := vk.AccelerationStructureGeometryKHR {
        sType = .ACCELERATION_STRUCTURE_GEOMETRY_KHR,
        geometryType = .INSTANCES,
        geometry = {instances = instances_data},
    }
    primitive_counts := [1]u32{descriptor.max_instances}
    build_info := vk.AccelerationStructureBuildGeometryInfoKHR {
        sType         = .ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR,
        type          = .TOP_LEVEL,
        flags         = vk_conv_acceleration_structure_flags(descriptor.flags),
        mode          = .BUILD,
        geometryCount = 1,
        pGeometries   = &geometry,
    }
    sizes: vk.AccelerationStructureBuildSizesInfoKHR
    sizes.sType = .ACCELERATION_STRUCTURE_BUILD_SIZES_INFO_KHR
    impl.fp.GetAccelerationStructureBuildSizesKHR(
        impl.vk_device,
        .DEVICE,
        &build_info,
        &primitive_counts[0],
        &sizes,
    )
    if !gpu_validate(
        device,
        sizes.accelerationStructureSize > 0,
        "TLAS build size query returned zero",
        loc,
    ) {
        return {}
    }

    storage, storage_ok := vk_accel_buffer_create(
        device,
        impl,
        sizes.accelerationStructureSize,
        {.ACCELERATION_STRUCTURE_STORAGE_KHR, .SHADER_DEVICE_ADDRESS},
        false,
        descriptor.label,
        loc,
    )
    if !gpu_validate(device, storage_ok, "failed to allocate TLAS storage buffer", loc) {
        return {}
    }

    create_info := vk.AccelerationStructureCreateInfoKHR {
        sType  = .ACCELERATION_STRUCTURE_CREATE_INFO_KHR,
        buffer = storage.buffer,
        offset = 0,
        size   = sizes.accelerationStructureSize,
        type   = .TOP_LEVEL,
    }
    vk_acceleration: vk.AccelerationStructureKHR
    if res := impl.fp.CreateAccelerationStructureKHR(
        impl.vk_device,
        &create_info,
        nil,
        &vk_acceleration,
    ); res != .SUCCESS {
        vk_accel_buffer_destroy(impl, &storage, loc)
        vk_try(device, res, "vkCreateAccelerationStructureKHR", loc)
        return {}
    }

    scratch_size := max(sizes.buildScratchSize, sizes.updateScratchSize)
    scratch_alignment := vk_accel_scratch_alignment(impl)
    scratch, scratch_ok := vk_accel_buffer_create(
        device,
        impl,
        vk.DeviceSize(u64(scratch_size) + u64(scratch_alignment)),
        {.STORAGE_BUFFER, .SHADER_DEVICE_ADDRESS},
        false,
        descriptor.label,
        loc,
    )
    if !gpu_validate(device, scratch_ok, "failed to allocate TLAS scratch buffer", loc) {
        impl.fp.DestroyAccelerationStructureKHR(impl.vk_device, vk_acceleration, nil)
        vk_accel_buffer_destroy(impl, &storage, loc)
        return {}
    }

    instance_size := vk.DeviceSize(
        u64(descriptor.max_instances) * u64(size_of(vk.AccelerationStructureInstanceKHR)),
    )
    instance_buffer, instances_ok := vk_accel_buffer_create(
        device,
        impl,
        instance_size,
        {.ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_KHR, .SHADER_DEVICE_ADDRESS},
        true,
        descriptor.label,
        loc,
    )
    if !gpu_validate(device, instances_ok, "failed to allocate TLAS instance buffer", loc) {
        impl.fp.DestroyAccelerationStructureKHR(impl.vk_device, vk_acceleration, nil)
        vk_accel_buffer_destroy(impl, &scratch, loc)
        vk_accel_buffer_destroy(impl, &storage, loc)
        return {}
    }

    _, handle := add_impl(&impl.tlas_s, VK_Tlas_Impl {
        device            = device,
        vk_acceleration   = vk_acceleration,
        storage           = storage,
        scratch           = scratch,
        instances         = instance_buffer,
        scratch_address   = vk_accel_scratch_device_address(impl, scratch),
        device_address    = vk_accel_structure_device_address(impl, vk_acceleration),
        instances_address = vk_accel_buffer_device_address(impl, instance_buffer.buffer),
        max_instances     = descriptor.max_instances,
        flags             = descriptor.flags,
        update_mode       = descriptor.update_mode,
        label             = descriptor.label != "" ? strings.clone(descriptor.label, impl.allocator) : "",
    })
    return new_handle(Tlas, device, handle)
}

@(require_results)
vk_create_tlas_copy :: proc(
    device: Device,
    source: Tlas,
    descriptor: Tlas_Copy_Descriptor,
    loc := #caller_location,
) -> Tlas {
    impl := vk_device_get_impl(device, loc)
    if !gpu_validate(
        device,
        device_supports_acceleration_structures(device),
        "TLAS creation requires the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
        loc,
    ) {
        return {}
    }
    source_impl: ^VK_Tlas_Impl
    if source != {} && source.device == device {
        source_impl = dhm_get_if_valid(&impl.tlas_s, unpack_handle(VK_Tlas_Handle, source.handle))
    }
    if !gpu_validate(
        device,
        source_impl != nil && source_impl.device == device && !source_impl.destroyed,
        "TLAS copy source is not a live TLAS",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        impl.fp.CreateAccelerationStructureKHR != nil,
        "Vulkan acceleration structures are unavailable",
        loc,
    ) {
        return {}
    }

    storage_size := descriptor.storage_size
    if storage_size == 0 {
        storage_size = u64(source_impl.storage.size)
    }
    if !gpu_validate(device, storage_size > 0, "TLAS copy storage size must be non-zero", loc) {
        return {}
    }

    vk_acceleration, storage, storage_ok := vk_accel_create_structure(
        device,
        impl,
        .TOP_LEVEL,
        vk.DeviceSize(storage_size),
        descriptor.label,
        loc,
    )
    if !storage_ok {
        return {}
    }

    _, handle := add_impl(&impl.tlas_s, VK_Tlas_Impl {
            device          = device,
            vk_acceleration = vk_acceleration,
            storage         = storage,
            device_address  = vk_accel_structure_device_address(impl, vk_acceleration),
            max_instances   = source_impl.max_instances,
            flags           = source_impl.flags,
            update_mode     = source_impl.update_mode,
            label           = descriptor.label != "" ? strings.clone(descriptor.label, impl.allocator) : "",
            copy_target     = true,
        })
    return new_handle(Tlas, device, handle)
}

vk_tlas_get_storage_size :: proc(tlas: Tlas, loc := #caller_location) -> u64 {
    impl := vk_tlas_get_impl(tlas, loc)
    return u64(impl.storage.size)
}

vk_tlas_get_label :: proc(tlas: Tlas, loc := #caller_location) -> string {
    impl := vk_tlas_get_impl(tlas, loc)
    return impl.label
}

vk_tlas_set_label :: proc(tlas: Tlas, label: string, loc := #caller_location) {
    impl := vk_tlas_get_impl(tlas, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    if impl.label != "" {
        delete(impl.label, device_impl.allocator)
    }
    impl.label = label != "" ? strings.clone(label, device_impl.allocator) : ""
    vk_utils_set_debug_object_name(
        &device_impl.fp,
        .ACCELERATION_STRUCTURE_KHR,
        impl.vk_acceleration,
        label,
        loc,
    )
}

vk_tlas_add_ref :: proc(tlas: Tlas, loc := #caller_location) {
    impl := vk_tlas_get_impl(tlas, loc)
    add_ref(impl, loc)
}

vk_tlas_release :: proc(tlas: Tlas, loc := #caller_location) {
    impl := vk_tlas_get_impl(tlas, loc)
    if release_ref(impl, loc) {
        device_impl := vk_device_get_impl(impl.device, loc)
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        buffers: [3]VK_Accel_Buffer
        buffers[0] = impl.instances
        buffers[1] = impl.scratch
        buffers[2] = impl.storage
        vk_deferred_add_resource(
            &device_impl.deferred,
            &device_impl.submitter,
            VK_Deferred_Acceleration_Structure {
                acceleration_structure = impl.vk_acceleration,
                buffers                = buffers,
                buffer_count           = 3,
            },
        )
        remove_handle_impl(&device_impl.tlas_s, impl.handle)
    }
}
