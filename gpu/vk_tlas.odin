#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan top-level acceleration structure creation, build signatures and
lifetime.

`vk_create_tlas` validates the public descriptor against the device limit,
queries Vulkan for the storage and scratch sizes for the instance count, and
allocates the storage, scratch and mapped instance buffers plus the
acceleration structure handle. Compared with a BLAS, the TLAS additionally
owns the host-mapped instance buffer that builds fill before recording.
*/

/*
Generation-tagged handle identifying one entry in a device's TLAS table.
*/
VK_Tlas_Handle :: distinct hm.Handle64

/*
Backend state for one live public `Tlas`.

The impl owns the acceleration structure handle and its three internal buffers
(storage, scratch and the mapped instance buffer) together with the resolved
device addresses builds reference. Copy destinations leave the scratch and
instance buffers empty because they are populated only by copy commands.
*/
VK_Tlas_Impl :: struct {
    // Shared device, reference count and torn-down state.
    using base:          _Tlas_Impl,
    // Handle-table key for this entry.
    handle:              VK_Tlas_Handle,
    // Raw Vulkan acceleration structure handle.
    vk_acceleration:     vk.AccelerationStructureKHR,
    // Storage buffer backing the acceleration structure.
    storage:             VK_Accel_Buffer,
    // Scratch buffer reused by every build and update of this structure.
    scratch:             VK_Accel_Buffer,
    // Host-mapped instance buffer written by every build.
    instances:           VK_Accel_Buffer,
    // Device address of the scratch range, aligned for Vulkan builds.
    scratch_address:     vk.DeviceAddress,
    // Device address of the acceleration structure.
    device_address:      vk.DeviceAddress,
    // Device address of the mapped instance buffer.
    instances_address:   vk.DeviceAddress,
    // Maximum number of instances the structure and instance buffer hold.
    max_instances:       u32,
    // Build flags recorded at creation.
    flags:               Acceleration_Structure_Flags,
    // Whether builds may refit when their inputs match the previous build.
    update_mode:         Acceleration_Structure_Update_Mode,
    // Number of instances of the last build that can be the source of a refit.
    last_instance_count: u32,
    // Whether the last build is submitted and can be the source of a refit.
    has_last_build:      bool,
    // Label owned by the structure.
    label:               string,
    // Whether a build or copy has marked the structure as populated.
    built:               bool,
    // True for destinations allocated by `device_create_tlas_copy`; such
    // structures are populated only by copy commands and cannot be built.
    copy_target:         bool,
}

/*
Resolves a public `Tlas` handle to its backend implementation.

The handle table lookup panics with `loc` for an unknown or released handle;
callers must hold a live reference to the TLAS.
*/
@(require_results)
vk_tlas_get_impl :: #force_inline proc "contextless" (
    tlas: Tlas,
    loc := #caller_location,
) -> ^VK_Tlas_Impl {
    device_impl := vk_device_get_impl(tlas.device, loc)
    return get_handle_impl(&device_impl.tlas_s, tlas.handle, loc)
}

/*
Returns the shared `_Tlas_Impl` portion of a TLAS.

Kept as a forwarding hook for callers that resolve the backend type through the
generic table.
*/
@(require_results)
vk_tlas_get_internal_impl :: #force_inline proc "contextless" (
    tlas: Tlas,
    loc := #caller_location,
) -> ^VK_Tlas_Impl {
    return vk_tlas_get_impl(tlas, loc)
}

/*
Returns shared TLAS metadata when `tlas` is live, or `nil` for a stale, foreign
or released handle.

Inputs:

- `tlas`: Public top-level acceleration structure handle to resolve.

Returns:

- The shared TLAS header, or `nil` when the handle is not live.
*/
@(require_results)
vk_tlas_get_internal_impl_if_valid :: proc "contextless" (
    tlas: Tlas,
    loc := #caller_location,
) -> ^_Tlas_Impl {
    if tlas == {} || tlas.device == nil {
        return nil
    }
    device_impl := vk_device_get_impl(tlas.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.tlas_s,
        unpack_handle(VK_Tlas_Handle, tlas.handle),
    )
    if impl == nil || impl.destroyed || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Reports whether an update with `instance_count` instances can refit `tlas_impl`.

The Odin API exposes dense instance slices, so the active-slot pattern of the
last build is fully described by its instance count. A missing last build or a
different count forces a full rebuild instead.
*/
@(require_results)
vk_tlas_build_signature_matches :: proc(tlas_impl: ^VK_Tlas_Impl, instance_count: int) -> bool {
    if !tlas_impl.has_last_build || instance_count < 0 {
        return false
    }
    return u64(tlas_impl.last_instance_count) == u64(instance_count)
}

/*
Records `instance_count` as the last submitted build of `tlas_impl`.

Called after a build command is encoded when the TLAS allows updates, so a
later refit can compare against it. Cancellation clears `has_last_build` and
`built` via `vk_command_buffer_invalidate_acceleration_builds`.
*/
vk_tlas_record_build_signature :: proc(tlas_impl: ^VK_Tlas_Impl, instance_count: int) {
    if instance_count < 0 {
        return
    }
    tlas_impl.last_instance_count = u32(instance_count)
    tlas_impl.has_last_build = true
}

/*
Creates a top-level acceleration structure from `descriptor`.

The descriptor is validated first: acceleration structures must be supported,
`max_instances` must be non-zero and within the device's
`max_tlas_instance_count` limit, `Use_Transform` is not valid on a TLAS, and
a vertex-return request needs the `Ray_Hit_Vertex_Return` feature. Vulkan is
then asked for the storage and scratch sizes, and the storage buffer, scratch
buffer, mapped instance buffer and acceleration structure handle are created.

Inputs:

- `device`: Device that owns the new TLAS.
- `descriptor`: Public TLAS description to validate and allocate.
- `loc`: Caller location forwarded to validation errors and Vulkan calls.

Returns:

- A new `Tlas` handle, or `{}` when validation or allocation fails.
*/
@(require_results)
vk_create_tlas :: proc(
    device: Device,
    descriptor: Tlas_Descriptor,
    loc := #caller_location,
) -> Tlas {
    impl := vk_device_get_impl(device, loc)

    // The device must support acceleration structures with the loaded entry
    // points.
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

    // Vertex-return requests need the ray-hit vertex return feature enabled.
    if .Allow_Ray_Hit_Vertex_Return in descriptor.flags {
        if !gpu_validate(
            device,
            device_has_feature(device, .Ray_Hit_Vertex_Return),
            "TLAS Allow_Ray_Hit_Vertex_Return requires the [Ray_Hit_Vertex_Return] feature",
            loc,
        ) {
            return {}
        }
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

    // The requested instance capacity must fit the device limit.
    limits := _device_get_internal_impl(device, loc).limits
    if !gpu_validate(
        device,
        u64(descriptor.max_instances) <= u64(limits.max_tlas_instance_count),
        "TLAS instance count exceeds max_tlas_instance_count",
        loc,
    ) {
        return {}
    }

    // Query the storage and scratch sizes for a TLAS of this instance count.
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

    // Allocate the storage buffer for the acceleration structure data.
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

    // Wrap the storage buffer in a Vulkan acceleration structure handle.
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

    // Allocate one scratch buffer with extra alignment padding so the
    // aligned scratch address still has a full scratch range available.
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

    // The instance buffer is host-mapped so builds can fill it directly.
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

    // Publish the TLAS with its resolved device addresses.
    _, handle := add_impl(&impl.tlas_s, VK_Tlas_Impl {
        base              = _Tlas_Impl{device = device},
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
        label             =
            descriptor.label != "" ? strings.clone(descriptor.label, impl.allocator) : "",
    })
    return new_handle(Tlas, device, handle)
}

/*
Creates a copy destination TLAS for `source`.

The destination is sized from `descriptor.storage_size`, or from the source's
storage size when the descriptor leaves it zero. It has no scratch or instance
buffer because copy destinations are populated only by copy commands.

Inputs:

- `device`: Device that owns the new destination.
- `source`: Live source TLAS; its instance limit, flags and update mode are
  inherited.
- `descriptor`: Copy destination description with an optional storage size.
- `loc`: Caller location forwarded to validation errors and Vulkan calls.

Returns:

- A new copy destination `Tlas` handle, or `{}` on failure.
*/
@(require_results)
vk_create_tlas_copy :: proc(
    device: Device,
    source: Tlas,
    descriptor: Tlas_Copy_Descriptor,
    loc := #caller_location,
) -> Tlas {
    impl := vk_device_get_impl(device, loc)

    // The device must support acceleration structures and the source must be
    // live on this device.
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

    // Default to the source's storage size for cloning; compaction passes the
    // smaller size returned by the compacted-size query.
    storage_size := descriptor.storage_size
    if storage_size == 0 {
        storage_size = u64(source_impl.storage.size)
    }
    if !gpu_validate(device, storage_size > 0, "TLAS copy storage size must be non-zero", loc) {
        return {}
    }

    // Allocate the destination handle and its storage buffer.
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
        base            = _Tlas_Impl{device = device},
        vk_acceleration = vk_acceleration,
        storage         = storage,
        device_address  = vk_accel_structure_device_address(impl, vk_acceleration),
        max_instances   = source_impl.max_instances,
        flags           = source_impl.flags,
        update_mode     = source_impl.update_mode,
        label           =
            descriptor.label != "" ? strings.clone(descriptor.label, impl.allocator) : "",
        copy_target     = true,
    })
    return new_handle(Tlas, device, handle)
}

/*
Returns the TLAS storage size in bytes.
*/
vk_tlas_get_storage_size :: proc(tlas: Tlas, loc := #caller_location) -> u64 {
    impl := vk_tlas_get_impl(tlas, loc)
    return u64(impl.storage.size)
}

/*
Returns the TLAS's debug label.
*/
vk_tlas_get_label :: proc(tlas: Tlas, loc := #caller_location) -> string {
    impl := vk_tlas_get_impl(tlas, loc)
    return impl.label
}

/*
Replaces the TLAS's debug label.

The label is stored on the impl, and the same name is mirrored onto the
Vulkan acceleration structure for debug utils when the extension is available.
*/
vk_tlas_set_label :: proc(tlas: Tlas, label: string, loc := #caller_location) {
    impl := vk_tlas_get_impl(tlas, loc)
    device_impl := vk_device_get_impl(impl.device, loc)

    // Replace the owned label copy, then apply the Vulkan debug name.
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

/*
Increments the TLAS's shared reference count.
*/
vk_tlas_add_ref :: proc(tlas: Tlas, loc := #caller_location) {
    impl := vk_tlas_get_impl(tlas, loc)

    // The shared refcount keeps the handle table entry alive.
    add_ref(impl, loc)
}

/*
Drops one reference to the TLAS, deferring teardown at zero.

At zero the owned label is freed, the acceleration structure and its three
internal buffers are queued for deferred destruction, and the handle table
entry is removed. Copy destinations carry zeroed scratch and instance buffers,
which the destroy helper ignores.
*/
vk_tlas_release :: proc(tlas: Tlas, loc := #caller_location) {
    impl := vk_tlas_get_impl(tlas, loc)

    // Only the last reference tears the TLAS down.
    if release_ref(impl, loc) {
        impl.destroyed = true
        device_impl := vk_device_get_impl(impl.device, loc)

        // Free the label owned by the TLAS.
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }

        // Queue the structure and its internal buffers for deferred
        // destruction; zero buffers are ignored by the destroy helper.
        buffers: [3]VK_Accel_Buffer
        buffers[0] = impl.instances
        buffers[1] = impl.scratch
        buffers[2] = impl.storage
        resource: VK_Deferred_Resource = VK_Deferred_Acceleration_Structure {
            acceleration_structure = impl.vk_acceleration,
            buffers                = buffers,
            buffer_count           = 3,
        }
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)
        remove_handle_impl(&device_impl.tlas_s, impl.handle)
    }
}
