#+build !js
package gpu

// Core
import hm "core:container/handle_map"
import "core:strings"

// Vendor
import vk "vendor:vulkan"

VK_Blas_Handle :: distinct hm.Handle64

VK_Blas_Geometry_Signature :: struct {
    is_triangle:     bool,
    primitive_count: u32,
    index_count:     u32,
    stride:          u64,
}

VK_Blas_Impl :: struct {
    device:               Device,
    ref:                  Ref_Count_Type,
    handle:               VK_Blas_Handle,
    vk_acceleration:      vk.AccelerationStructureKHR,
    storage:              VK_Accel_Buffer,
    scratch:              VK_Accel_Buffer,
    scratch_address:      vk.DeviceAddress,
    device_address:       vk.DeviceAddress,
    flags:                Acceleration_Structure_Flags,
    update_mode:          Acceleration_Structure_Update_Mode,
    geometry_sizes:       []Blas_Geometry_Size,
    // Inputs of the last build that can be the source of a refit.
    last_build_signature: []VK_Blas_Geometry_Signature,
    has_last_build:       bool,
    label:                string,
    built:                bool,
    // True for destinations allocated by `device_create_blas_copy`; such
    // structures are populated only by copy commands and cannot be built.
    copy_target:          bool,
    destroyed:            bool,
}

@(require_results)
vk_blas_get_impl :: #force_inline proc "contextless" (
    blas: Blas,
    loc := #caller_location,
) -> ^VK_Blas_Impl {
    device_impl := vk_device_get_impl(blas.device, loc)
    return get_handle_impl(&device_impl.blas_s, blas.handle, loc)
}

@(require_results)
vk_blas_get_internal_impl :: #force_inline proc "contextless" (
    blas: Blas,
    loc := #caller_location,
) -> ^VK_Blas_Impl {
    return vk_blas_get_impl(blas, loc)
}

@(private = "file")
vk_blas_geometry_kind :: proc(geometry: Blas_Geometry_Size) -> (is_triangle: bool, ok: bool) {
    #partial switch _ in geometry {
    case Blas_Triangle_Geometry_Size:
        return true, true
    case Blas_Aabb_Geometry_Size:
        return false, true
    }
    return false, false
}

@(require_results)
vk_blas_triangle_size_valid :: proc(device: Device, size: Blas_Triangle_Geometry_Size) -> bool {
    if size.vertex_count == 0 {
        return false
    }
    if size.index_format == .Undefined {
        if size.index_count != 0 {
            return false
        }
    } else if size.index_format != .Uint16 && size.index_format != .Uint32 {
        return false
    } else if size.index_count == 0 || size.index_count % 3 != 0 {
        return false
    }
    if size.vertex_format != .Float32x3 &&
       !device_has_feature(device, .Extended_Acceleration_Structure_Vertex_Formats) {
        return false
    }
    if vertex_format_size(size.vertex_format) == 0 {
        return false
    }
    return true
}

@(private = "file")
vk_blas_fill_size_geometry :: proc(
    geometry: Blas_Geometry_Size,
    loc := #caller_location,
) -> (
    out: vk.AccelerationStructureGeometryKHR,
    primitive_count: u32,
    ok: bool,
) {
    #partial switch size in geometry {
    case Blas_Triangle_Geometry_Size:
        index_type: vk.IndexType = .NONE_KHR
        if size.index_format != .Undefined {
            index_type = vk_conv_to_index_type(size.index_format, loc)
        }
        stride := vk.DeviceSize(max(vertex_format_size(size.vertex_format), 4))
        triangles := vk.AccelerationStructureGeometryTrianglesDataKHR {
            sType        = .ACCELERATION_STRUCTURE_GEOMETRY_TRIANGLES_DATA_KHR,
            vertexFormat = vk_conv_to_vertex_format(size.vertex_format),
            vertexStride = stride,
            maxVertex    = size.vertex_count,
            indexType    = index_type,
        }
        primitive_count = size.vertex_count / 3
        if size.index_format != .Undefined {
            primitive_count = size.index_count / 3
        }
        return vk.AccelerationStructureGeometryKHR {
                sType = .ACCELERATION_STRUCTURE_GEOMETRY_KHR,
                geometryType = .TRIANGLES,
                geometry = {triangles = triangles},
                flags = vk_conv_acceleration_geometry_flags(size.flags),
            }, primitive_count, true
    case Blas_Aabb_Geometry_Size:
        aabbs := vk.AccelerationStructureGeometryAabbsDataKHR {
            sType  = .ACCELERATION_STRUCTURE_GEOMETRY_AABBS_DATA_KHR,
            stride = 24,
        }
        return vk.AccelerationStructureGeometryKHR {
                sType = .ACCELERATION_STRUCTURE_GEOMETRY_KHR,
                geometryType = .AABBS,
                geometry = {aabbs = aabbs},
                flags = vk_conv_acceleration_geometry_flags(size.flags),
            }, size.primitive_count, true
    }
    return {}, 0, false
}

@(require_results)
vk_create_blas :: proc(
    device: Device,
    descriptor: Blas_Descriptor,
    loc := #caller_location,
) -> Blas {
    impl := vk_device_get_impl(device, loc)

    if !gpu_validate(
        device,
        device_supports_acceleration_structures(device),
        "BLAS creation requires the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        len(descriptor.geometry) > 0,
        "BLAS descriptor must contain geometry",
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

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    first_is_triangle, first_ok := vk_blas_geometry_kind(descriptor.geometry[0])
    if !gpu_validate(device, first_ok, "BLAS contains an invalid geometry descriptor", loc) {
        return {}
    }
    for geometry in descriptor.geometry[1:] {
        is_triangle, ok := vk_blas_geometry_kind(geometry)
        if !gpu_validate(
            device,
            ok && is_triangle == first_is_triangle,
            "all BLAS geometries must have the same kind",
            loc,
        ) {
            return {}
        }
    }

    vk_geometries := make([]vk.AccelerationStructureGeometryKHR, len(descriptor.geometry), ta)
    primitive_counts := make([]u32, len(descriptor.geometry), ta)
    total_primitives: u64
    for geometry, i in descriptor.geometry {
        #partial switch size in geometry {
        case Blas_Triangle_Geometry_Size:
            if !gpu_validate(
                device,
                vk_blas_triangle_size_valid(device, size),
                "invalid BLAS triangle geometry size",
                loc,
            ) {
                return {}
            }
        case Blas_Aabb_Geometry_Size:
            if !gpu_validate(
                device,
                size.primitive_count > 0,
                "BLAS AABB geometry has no primitives",
                loc,
            ) {
                return {}
            }
        }
        geom, count, ok := vk_blas_fill_size_geometry(geometry, loc)
        if !gpu_validate(device, ok, "invalid BLAS geometry", loc) {
            return {}
        }
        vk_geometries[i] = geom
        primitive_counts[i] = count
        total_primitives += u64(count)
    }

    limits := _device_get_internal_impl(device, loc).limits
    if !gpu_validate(
           device,
           u64(len(descriptor.geometry)) <= u64(limits.max_blas_geometry_count),
           "BLAS geometry count exceeds max_blas_geometry_count",
           loc,
       ) ||
       !gpu_validate(
               device,
               total_primitives <= u64(limits.max_blas_primitive_count),
               "BLAS primitive count exceeds max_blas_primitive_count",
               loc,
           ) {
        return {}
    }

    build_info := vk.AccelerationStructureBuildGeometryInfoKHR {
        sType         = .ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR,
        type          = .BOTTOM_LEVEL,
        flags         = vk_conv_acceleration_structure_flags(descriptor.flags),
        mode          = .BUILD,
        geometryCount = u32(len(vk_geometries)),
        pGeometries   = raw_data(vk_geometries),
    }
    sizes: vk.AccelerationStructureBuildSizesInfoKHR
    sizes.sType = .ACCELERATION_STRUCTURE_BUILD_SIZES_INFO_KHR
    impl.fp.GetAccelerationStructureBuildSizesKHR(
        impl.vk_device,
        .DEVICE,
        &build_info,
        raw_data(primitive_counts),
        &sizes,
    )
    if !gpu_validate(
        device,
        sizes.accelerationStructureSize > 0,
        "acceleration structure build size query returned zero",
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
    if !gpu_validate(device, storage_ok, "failed to allocate BLAS storage buffer", loc) {
        return {}
    }

    create_info := vk.AccelerationStructureCreateInfoKHR {
        sType  = .ACCELERATION_STRUCTURE_CREATE_INFO_KHR,
        buffer = storage.buffer,
        offset = 0,
        size   = sizes.accelerationStructureSize,
        type   = .BOTTOM_LEVEL,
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
    if !gpu_validate(device, scratch_ok, "failed to allocate BLAS scratch buffer", loc) {
        impl.fp.DestroyAccelerationStructureKHR(impl.vk_device, vk_acceleration, nil)
        vk_accel_buffer_destroy(impl, &storage, loc)
        return {}
    }

    sizes_copy := make([]Blas_Geometry_Size, len(descriptor.geometry), impl.allocator)
    copy(sizes_copy, descriptor.geometry)
    signature_copy := make([]VK_Blas_Geometry_Signature, len(descriptor.geometry), impl.allocator)

    impl_handle, handle := add_impl(&impl.blas_s, VK_Blas_Impl {
        device               = device,
        vk_acceleration      = vk_acceleration,
        storage              = storage,
        scratch              = scratch,
        scratch_address      = vk_accel_scratch_device_address(impl, scratch),
        device_address       = vk_accel_structure_device_address(impl, vk_acceleration),
        flags                = descriptor.flags,
        update_mode          = descriptor.update_mode,
        geometry_sizes       = sizes_copy,
        last_build_signature = signature_copy,
        label                = descriptor.label != "" ? strings.clone(descriptor.label, impl.allocator) : "",
    })
    _ = impl_handle
    return new_handle(Blas, device, handle)
}

@(require_results)
vk_blas_build_signature_matches :: proc(
    blas_impl: ^VK_Blas_Impl,
    geometry: []Blas_Geometry,
) -> bool {
    if !blas_impl.has_last_build || len(blas_impl.last_build_signature) != len(geometry) {
        return false
    }
    for build_geometry, i in geometry {
        expected := blas_impl.last_build_signature[i]
        #partial switch size in build_geometry {
        case Blas_Triangle_Geometry:
            if !expected.is_triangle ||
               expected.primitive_count != size.vertex_count ||
               expected.index_count != size.index_count ||
               expected.stride != size.vertex_stride {
                return false
            }
        case Blas_Aabb_Geometry:
            if expected.is_triangle ||
               expected.primitive_count != size.primitive_count ||
               expected.stride != size.stride {
                return false
            }
        case:
            return false
        }
    }
    return true
}

vk_blas_record_build_signature :: proc(blas_impl: ^VK_Blas_Impl, geometry: []Blas_Geometry) {
    if len(blas_impl.last_build_signature) != len(geometry) {
        return
    }
    for build_geometry, i in geometry {
        #partial switch size in build_geometry {
        case Blas_Triangle_Geometry:
            blas_impl.last_build_signature[i] = {
                is_triangle     = true,
                primitive_count = size.vertex_count,
                index_count     = size.index_count,
                stride          = size.vertex_stride,
            }
        case Blas_Aabb_Geometry:
            blas_impl.last_build_signature[i] = {
                primitive_count = size.primitive_count,
                stride          = size.stride,
            }
        }
    }
    blas_impl.has_last_build = true
}

@(require_results)
vk_blas_get_storage_size :: proc(blas: Blas, loc := #caller_location) -> u64 {
    impl := vk_blas_get_impl(blas, loc)
    return u64(impl.storage.size)
}

@(require_results)
vk_create_blas_copy :: proc(
    device: Device,
    source: Blas,
    descriptor: Blas_Copy_Descriptor,
    loc := #caller_location,
) -> Blas {
    impl := vk_device_get_impl(device, loc)
    if !gpu_validate(
        device,
        device_supports_acceleration_structures(device),
        "BLAS creation requires the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
        loc,
    ) {
        return {}
    }
    source_impl: ^VK_Blas_Impl
    if source != {} && source.device == device {
        source_impl = dhm_get_if_valid(&impl.blas_s, unpack_handle(VK_Blas_Handle, source.handle))
    }
    if !gpu_validate(
        device,
        source_impl != nil && source_impl.device == device && !source_impl.destroyed,
        "BLAS copy source is not a live BLAS",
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
    if !gpu_validate(device, storage_size > 0, "BLAS copy storage size must be non-zero", loc) {
        return {}
    }

    vk_acceleration, storage, storage_ok := vk_accel_create_structure(
        device,
        impl,
        .BOTTOM_LEVEL,
        vk.DeviceSize(storage_size),
        descriptor.label,
        loc,
    )
    if !storage_ok {
        return {}
    }

    sizes_copy := make([]Blas_Geometry_Size, len(source_impl.geometry_sizes), impl.allocator)
    copy(sizes_copy, source_impl.geometry_sizes)

    _, handle := add_impl(&impl.blas_s, VK_Blas_Impl {
        device          = device,
        vk_acceleration = vk_acceleration,
        storage         = storage,
        device_address  = vk_accel_structure_device_address(impl, vk_acceleration),
        flags           = source_impl.flags,
        update_mode     = source_impl.update_mode,
        geometry_sizes  = sizes_copy,
        label           = descriptor.label != "" ? strings.clone(descriptor.label, impl.allocator) : "",
        copy_target     = true,
    })
    return new_handle(Blas, device, handle)
}

vk_blas_get_label :: proc(blas: Blas, loc := #caller_location) -> string {
    impl := vk_blas_get_impl(blas, loc)
    return impl.label
}

vk_blas_set_label :: proc(blas: Blas, label: string, loc := #caller_location) {
    impl := vk_blas_get_impl(blas, loc)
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

vk_blas_add_ref :: proc(blas: Blas, loc := #caller_location) {
    impl := vk_blas_get_impl(blas, loc)
    add_ref(impl, loc)
}

vk_blas_release :: proc(blas: Blas, loc := #caller_location) {
    impl := vk_blas_get_impl(blas, loc)
    if release_ref(impl, loc) {
        device_impl := vk_device_get_impl(impl.device, loc)
        delete(impl.geometry_sizes, device_impl.allocator)
        delete(impl.last_build_signature, device_impl.allocator)
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        buffers: [3]VK_Accel_Buffer
        buffers[0] = impl.storage
        buffers[1] = impl.scratch
        vk_deferred_add_resource(
            &device_impl.deferred,
            &device_impl.submitter,
            VK_Deferred_Acceleration_Structure {
                acceleration_structure = impl.vk_acceleration,
                buffers                = buffers,
                buffer_count           = 2,
            },
        )
        remove_handle_impl(&device_impl.blas_s, impl.handle)
    }
}
