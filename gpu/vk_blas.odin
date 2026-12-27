#+build !js
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"
import "core:strings"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan bottom-level acceleration structure creation, build signatures and
lifetime.

`vk_create_blas` validates the public geometry sizes against the device's
vertex formats and limits, queries Vulkan for the storage and scratch sizes,
and allocates the storage buffer, scratch buffer and acceleration structure
handle. The build signature helpers track the layout of the last submitted
build so refits and `Prefer_Update` builds can tell whether an update is
legal, and release retires the structure and its internal buffers through the
deferred queue.
*/

/*
Generation-tagged handle identifying one entry in a device's BLAS table.
*/
VK_Blas_Handle :: distinct hm.Handle64

/*
Layout summary of one geometry in the last submitted BLAS build.

Only the values that must stay constant for a refit are recorded: a rebuild
may move buffers or change offsets, but the geometry kind, primitive/index
counts and stride must match the previous build.
*/
VK_Blas_Geometry_Signature :: struct {
    // Whether the geometry was a triangle group (otherwise AABBs).
    is_triangle:     bool,
    // Triangle vertex count, or AABB primitive count.
    primitive_count: u32,
    // Triangle index count; zero for non-indexed triangles.
    index_count:     u32,
    // Triangle vertex stride in bytes, or AABB stride in bytes.
    stride:          u64,
}

/*
Backend state for one live public `Blas`.

Besides the public handle and the Vulkan objects, the impl keeps the creation
geometry sizes (used to validate later builds), the last build signature (used
to decide whether an update is legal) and the label owned by the structure.
*/
VK_Blas_Impl :: struct {
    // Device that owns the acceleration structure and its buffers.
    device:               Device,
    // Shared reference count managed by add_ref/release.
    ref:                  Ref_Count_Type,
    // Handle-table key for this entry.
    handle:               VK_Blas_Handle,
    // Raw Vulkan acceleration structure handle.
    vk_acceleration:      vk.AccelerationStructureKHR,
    // Storage buffer backing the acceleration structure.
    storage:              VK_Accel_Buffer,
    // Scratch buffer reused by every build and update of this structure.
    scratch:              VK_Accel_Buffer,
    // Device address of the scratch range, aligned for Vulkan builds.
    scratch_address:      vk.DeviceAddress,
    // Device address of the acceleration structure, used by TLAS instances.
    device_address:       vk.DeviceAddress,
    // Build flags recorded at creation.
    flags:                Acceleration_Structure_Flags,
    // Whether builds may refit when their inputs match the previous build.
    update_mode:          Acceleration_Structure_Update_Mode,
    // Creation geometry sizes copied on the device allocator; every build is
    // checked against them.
    geometry_sizes:       []Blas_Geometry_Size,
    // Inputs of the last build that can be the source of a refit.
    last_build_signature: []VK_Blas_Geometry_Signature,
    // Whether `last_build_signature` describes a submitted build.
    has_last_build:       bool,
    // Label owned by the structure.
    label:                string,
    // Whether a build or copy has marked the structure as populated.
    built:                bool,
    // True for destinations allocated by `device_create_blas_copy`; such
    // structures are populated only by copy commands and cannot be built.
    copy_target:          bool,
    // Whether the structure was destroyed through public release.
    destroyed:            bool,
}

/*
Resolves a public `Blas` handle to its backend implementation.

The handle table lookup panics with `loc` for an unknown or released handle;
callers must hold a live reference to the BLAS.
*/
@(require_results)
vk_blas_get_impl :: #force_inline proc "contextless" (
    blas: Blas,
    loc := #caller_location,
) -> ^VK_Blas_Impl {
    device_impl := vk_device_get_impl(blas.device, loc)
    return get_handle_impl(&device_impl.blas_s, blas.handle, loc)
}

/*
Returns the backend impl for `vk_blas_get_impl`.

The BLAS has no separate shared-base struct, so this hook simply forwards to
the impl lookup.
*/
@(require_results)
vk_blas_get_internal_impl :: #force_inline proc "contextless" (
    blas: Blas,
    loc := #caller_location,
) -> ^VK_Blas_Impl {
    return vk_blas_get_impl(blas, loc)
}

/*
Reports whether a geometry-size entry describes triangles or AABBs.

Returns `false` for a union value that matches neither variant.
*/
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

/*
Reports whether `size` describes a valid triangle geometry for `device`.

The vertex count must be non-zero, indexed geometry needs `.Uint16` or
`.Uint32` indices with a non-zero multiple-of-three count, and the vertex
format must be one Vulkan supports for BLAS triangles: `.Float32x3` always,
or the extended formats `.Float32x2`, `.Float16x2`, `.Float16x4`,
`.Snorm16x2` and `.Snorm16x4` when `Extended_Acceleration_Structure_Vertex_Formats`
is enabled.
*/
@(require_results)
vk_blas_triangle_size_valid :: proc(device: Device, size: Blas_Triangle_Geometry_Size) -> bool {
    if size.vertex_count == 0 {
        return false
    }

    // Indexed geometries need a supported index type and a whole triangle
    // count; non-indexed geometries must not set index count or format.
    if size.index_format == .Undefined {
        if size.index_count != 0 {
            return false
        }
    } else if size.index_format != .Uint16 && size.index_format != .Uint32 {
        return false
    } else if size.index_count == 0 || size.index_count % 3 != 0 {
        return false
    }

    // Float32x3 is always allowed; the other valid BLAS formats need the
    // extended vertex format feature.
    if size.vertex_format != .Float32x3 {
        if !device_has_feature(device, .Extended_Acceleration_Structure_Vertex_Formats) {
            return false
        }
        #partial switch size.vertex_format {
        case .Float32x2, .Float16x2, .Float16x4, .Snorm16x2, .Snorm16x4:
        case:
            return false
        }
    }
    return true
}

/*
Fills one Vulkan geometry description for a size query.

The geometry carries the vertex format, stride, index type and primitive count
needed by `vkGetAccelerationStructureBuildSizesKHR`, but no data addresses
because the size only depends on the shape of the geometry.
*/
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
        // Only the index type is needed for the size query.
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

        // Fill the geometry description with the triangle data.
        out = vk.AccelerationStructureGeometryKHR {
            sType        = .ACCELERATION_STRUCTURE_GEOMETRY_KHR,
            geometryType = .TRIANGLES,
            geometry     = {triangles = triangles},
            flags        = vk_conv_acceleration_geometry_flags(size.flags),
        }
        ok = true
        return

    case Blas_Aabb_Geometry_Size:
        // AABBs are always 24 bytes.
        aabbs := vk.AccelerationStructureGeometryAabbsDataKHR {
            sType  = .ACCELERATION_STRUCTURE_GEOMETRY_AABBS_DATA_KHR,
            stride = 24,
        }

        // Fill the geometry description with the AABB data.
        out = vk.AccelerationStructureGeometryKHR {
            sType        = .ACCELERATION_STRUCTURE_GEOMETRY_KHR,
            geometryType = .AABBS,
            geometry     = {aabbs = aabbs},
            flags        = vk_conv_acceleration_geometry_flags(size.flags),
        }
        primitive_count = size.primitive_count
        ok = true
        return
    }
    return
}

/*
Creates a bottom-level acceleration structure from `descriptor`.

The descriptor is validated first: acceleration structures must be supported,
at least one geometry is required with every geometry the same kind, triangle
sizes and AABB counts must be valid, and the geometry and primitive totals
must fit the device limits. The build sizes for the declared geometry are then
queried and used to allocate the storage buffer, scratch buffer and Vulkan
acceleration structure handle.

Inputs:

- `device`: Device that owns the new BLAS.
- `descriptor`: Public BLAS description to validate and allocate.
- `loc`: Caller location forwarded to validation errors and Vulkan calls.

Returns:

- A new `Blas` handle, or `{}` when validation or allocation fails.
*/
@(require_results)
vk_create_blas :: proc(
    device: Device,
    descriptor: Blas_Descriptor,
    loc := #caller_location,
) -> Blas {
    impl := vk_device_get_impl(device, loc)

    // The device must support acceleration structures with the loaded entry
    // points, and the descriptor needs geometry.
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

    // Vertex-return requests need the ray-hit vertex return feature enabled.
    if .Allow_Ray_Hit_Vertex_Return in descriptor.flags {
        if !gpu_validate(
            device,
            device_has_feature(device, .Ray_Hit_Vertex_Return),
            "BLAS Allow_Ray_Hit_Vertex_Return requires the [Ray_Hit_Vertex_Return] feature",
            loc,
        ) {
            return {}
        }
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // All geometries in one BLAS must be the same kind.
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

    // Build the Vulkan size-query geometries and the per-geometry primitive
    // counts while validating every entry.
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

    // Geometry and primitive totals must fit the device limits.
    limits := _device_get_internal_impl(device, loc).limits
    if !gpu_validate(
        device,
        u64(len(descriptor.geometry)) <= u64(limits.max_blas_geometry_count),
        "BLAS geometry count exceeds max_blas_geometry_count",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        total_primitives <= u64(limits.max_blas_primitive_count),
        "BLAS primitive count exceeds max_blas_primitive_count",
        loc,
    ) {
        return {}
    }

    // Query the storage and scratch sizes Vulkan needs for this geometry.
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
    if !gpu_validate(device, storage_ok, "failed to allocate BLAS storage buffer", loc) {
        return {}
    }

    // Wrap the storage buffer in a Vulkan acceleration structure handle.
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
    if !gpu_validate(device, scratch_ok, "failed to allocate BLAS scratch buffer", loc) {
        impl.fp.DestroyAccelerationStructureKHR(impl.vk_device, vk_acceleration, nil)
        vk_accel_buffer_destroy(impl, &storage, loc)
        return {}
    }

    // Copy the creation geometry sizes and allocate the build signature array
    // on the device allocator.
    sizes_copy := make([]Blas_Geometry_Size, len(descriptor.geometry), impl.allocator)
    copy(sizes_copy, descriptor.geometry)
    signature_copy := make([]VK_Blas_Geometry_Signature, len(descriptor.geometry), impl.allocator)

    // Publish the BLAS with its resolved device addresses.
    _, handle := add_impl(&impl.blas_s, VK_Blas_Impl {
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
        label                =
            descriptor.label != "" ? strings.clone(descriptor.label, impl.allocator) : "",
    })
    return new_handle(Blas, device, handle)
}

/*
Reports whether `geometry` matches the layout of the last submitted build.

Used before a refit to ensure the update cannot change the structure's layout.
Geometry count, kind, primitive/index counts and strides must match; a false
result means the build has to run as a full rebuild instead.
*/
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

/*
Records the layout of `geometry` as the last submitted build of `blas_impl`.

Called after a build command is encoded when the BLAS allows updates, so a
later refit can compare against it. The build is only considered submitted once
the command buffer is submitted; cancellation clears `has_last_build` and
`built` via `vk_command_buffer_invalidate_acceleration_builds`.
*/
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

/*
Returns the BLAS storage size in bytes.
*/
@(require_results)
vk_blas_get_storage_size :: proc(blas: Blas, loc := #caller_location) -> u64 {
    impl := vk_blas_get_impl(blas, loc)
    return u64(impl.storage.size)
}

/*
Creates a copy destination BLAS for `source`.

The destination is sized from `descriptor.storage_size`, or from the source's
storage size when the descriptor leaves it zero. It has no storage for scratch
or build data because copy destinations are populated only by copy commands.

Inputs:

- `device`: Device that owns the new destination.
- `source`: Live source BLAS; its flags and update mode are inherited.
- `descriptor`: Copy destination description with an optional storage size.
- `loc`: Caller location forwarded to validation errors and Vulkan calls.

Returns:

- A new copy destination `Blas` handle, or `{}` on failure.
*/
@(require_results)
vk_create_blas_copy :: proc(
    device: Device,
    source: Blas,
    descriptor: Blas_Copy_Descriptor,
    loc := #caller_location,
) -> Blas {
    impl := vk_device_get_impl(device, loc)

    // The device must support acceleration structures and the source must be
    // live on this device.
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

    // Default to the source's storage size for cloning; compaction passes the
    // smaller size returned by the compacted-size query.
    storage_size := descriptor.storage_size
    if storage_size == 0 {
        storage_size = u64(source_impl.storage.size)
    }
    if !gpu_validate(device, storage_size > 0, "BLAS copy storage size must be non-zero", loc) {
        return {}
    }

    // Allocate the destination handle and its storage buffer.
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

    // Copy the source's creation geometry so later build validation still has
    // a reference even though copy destinations cannot be built.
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
        label           =
            descriptor.label != "" ? strings.clone(descriptor.label, impl.allocator) : "",
        copy_target     = true,
    })
    return new_handle(Blas, device, handle)
}

/*
Returns the BLAS's debug label.
*/
vk_blas_get_label :: proc(blas: Blas, loc := #caller_location) -> string {
    impl := vk_blas_get_impl(blas, loc)
    return impl.label
}

/*
Replaces the BLAS's debug label.

The label is stored on the impl, and the same name is mirrored onto the
Vulkan acceleration structure for debug utils when the extension is available.
*/
vk_blas_set_label :: proc(blas: Blas, label: string, loc := #caller_location) {
    impl := vk_blas_get_impl(blas, loc)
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
Increments the BLAS's shared reference count.
*/
vk_blas_add_ref :: proc(blas: Blas, loc := #caller_location) {
    impl := vk_blas_get_impl(blas, loc)

    // The shared refcount keeps the handle table entry alive.
    add_ref(impl, loc)
}

/*
Drops one reference to the BLAS, deferring teardown at zero.

At zero the owned label, geometry sizes and signature array are freed, the
acceleration structure and its storage/scratch buffers are queued for deferred
destruction, and the handle table entry is removed.
*/
vk_blas_release :: proc(blas: Blas, loc := #caller_location) {
    impl := vk_blas_get_impl(blas, loc)

    // Only the last reference tears the BLAS down.
    if release_ref(impl, loc) {
        device_impl := vk_device_get_impl(impl.device, loc)

        // Free the arrays and label owned by the BLAS.
        delete(impl.geometry_sizes, device_impl.allocator)
        delete(impl.last_build_signature, device_impl.allocator)
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }

        // Queue the structure and its internal buffers for deferred
        // destruction; zero buffers are ignored by the destroy helper.
        buffers: [3]VK_Accel_Buffer
        buffers[0] = impl.storage
        buffers[1] = impl.scratch
        resource: VK_Deferred_Resource = VK_Deferred_Acceleration_Structure {
            acceleration_structure = impl.vk_acceleration,
            buffers                = buffers,
            buffer_count           = 2,
        }
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)
        remove_handle_impl(&device_impl.blas_s, impl.handle)
    }
}
