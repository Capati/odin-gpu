#+build !js
#+vet explicit-allocators
package gpu

// Vendor
import vk "vendor:vulkan"

/*
Vulkan acceleration-structure build, copy and property-query recording.

These commands record BLAS/TLAS builds (full builds, explicit updates and
prefer-update refits), acceleration-structure copies (clone and compaction) and
compacted-size property queries. The encoder state is checked before any
Vulkan call so the commands stay outside passes and on an open encoder, and
the shared validation in `vk_accel_resolve` and `vk_accel_lookup_buffer`
accepts only live handles on the encoding device.
*/

/*
Records a whole-command-buffer memory barrier for acceleration-structure work.

A single memory barrier orders every previous memory access against the next
stage; callers use it around builds, copies and property queries to order
acceleration-structure reads, writes and shader accesses.
*/
@(private = "file")
vk_accel_cmd_barrier :: proc(
    device_impl: ^VK_Device_Impl,
    cmd: vk.CommandBuffer,
    src_stage: vk.PipelineStageFlags,
    src_access: vk.AccessFlags,
    dst_stage: vk.PipelineStageFlags,
    dst_access: vk.AccessFlags,
) {
    barrier := vk.MemoryBarrier {
        sType         = .MEMORY_BARRIER,
        srcAccessMask = src_access,
        dstAccessMask = dst_access,
    }
    device_impl.fp.CmdPipelineBarrier(cmd, src_stage, dst_stage, {}, 1, &barrier, 0, nil, 0, nil)
}

/*
Resolved state for one `Blas` or `Tlas` handle used by an acceleration command.

The union is resolved once per command entry so the copy and property-query
paths can validate both the BLAS and TLAS cases through the same fields.
*/
VK_Accel_Resolved :: struct {
    // Raw Vulkan acceleration structure handle.
    vk_acceleration: vk.AccelerationStructureKHR,
    // Build flags recorded at creation.
    flags:           Acceleration_Structure_Flags,
    // Storage buffer size in bytes.
    storage_size:    vk.DeviceSize,
    // Whether a build or copy has marked the structure as populated.
    built:           bool,
    // Whether the handle was created as a copy destination.
    copy_target:     bool,
    // Whether the handle resolved to a BLAS (`blas` is set) or a TLAS.
    is_blas:         bool,
    // Resolved BLAS impl, or `nil` for a TLAS.
    blas:            ^VK_Blas_Impl,
    // Resolved TLAS impl, or `nil` for a BLAS.
    tlas:            ^VK_Tlas_Impl,
}

/*
Resolves one `Acceleration_Structure` handle on `device`.

The device ownership check runs before the table probe, and the single probe
rejects stale handles without panicking. A structure from another device,
destroyed, or released entry reports validation and returns `false`.

Inputs:

- `device`: Device the command is encoded on.
- `device_impl`: Resolved impl of `device`, used for its BLAS/TLAS tables.
- `structure`: Public BLAS or TLAS handle to resolve.
- `loc`: Caller location attached to validation errors.

Returns:

- The resolved state and `true`, or a zero value and `false` when the handle
  is not a live structure on `device`.
*/
@(private = "file")
vk_accel_resolve :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    structure: Acceleration_Structure,
    loc := #caller_location,
) -> (
    out: VK_Accel_Resolved,
    ok: bool,
) {
    switch s in structure {
    case Blas:
        // Reject foreign devices before probing this device's table.
        blas_impl: ^VK_Blas_Impl
        if s != {} && s.device == device {
            blas_impl = dhm_get_if_valid(
                &device_impl.blas_s,
                unpack_handle(VK_Blas_Handle, s.handle),
            )
        }
        if blas_impl == nil || blas_impl.destroyed || blas_impl.device != device {
            gpu_report_validation_error(device, "acceleration structure is not a live BLAS", loc)
            return {}, false
        }
        out = {
            vk_acceleration = blas_impl.vk_acceleration,
            flags           = blas_impl.flags,
            storage_size    = blas_impl.storage.size,
            built           = blas_impl.built,
            copy_target     = blas_impl.copy_target,
            is_blas         = true,
            blas            = blas_impl,
        }
        return out, true

    case Tlas:
        // Same single-probe, device-checked lookup for top-level structures.
        tlas_impl: ^VK_Tlas_Impl
        if s != {} && s.device == device {
            tlas_impl = dhm_get_if_valid(
                &device_impl.tlas_s,
                unpack_handle(VK_Tlas_Handle, s.handle),
            )
        }
        if tlas_impl == nil || tlas_impl.destroyed || tlas_impl.device != device {
            gpu_report_validation_error(device, "acceleration structure is not a live TLAS", loc)
            return {}, false
        }
        out = {
            vk_acceleration = tlas_impl.vk_acceleration,
            flags           = tlas_impl.flags,
            storage_size    = tlas_impl.storage.size,
            built           = tlas_impl.built,
            copy_target     = tlas_impl.copy_target,
            tlas            = tlas_impl,
        }
        return out, true
    }

    // The union has no other variant today.
    gpu_report_validation_error(device, "invalid acceleration structure", loc)
    return {}, false
}

/*
Resolves a public buffer used as acceleration-structure input or property data.

The buffer must be a live buffer on `device` whose public usage includes
`usage`. The null handle, stale handle, foreign device and missing usage each
report their own validation error and return `false`.

Inputs:

- `device_impl`: Resolved impl of `device`, used for its buffer table.
- `device`: Device the command is encoded on.
- `buffer`: Public buffer handle referenced by the geometry or instance data.
- `usage`: Public buffer usage the operation requires.
- `loc`: Caller location attached to validation errors.

Returns:

- The resolved buffer impl and `true`, or `nil` and `false` when the buffer
  cannot be used.
*/
@(private = "file")
vk_accel_lookup_buffer :: proc(
    device_impl: ^VK_Device_Impl,
    device: Device,
    buffer: Buffer,
    usage: Buffer_Usage,
    loc := #caller_location,
) -> (
    ^VK_Buffer_Impl,
    bool,
) {
    if buffer == {} {
        gpu_report_validation_error(device, "acceleration structure requires a buffer", loc)
        return nil, false
    }

    // Single probe so a released or stale handle reports validation instead of
    // panicking.
    buffer_impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(VK_Buffer_Handle, buffer.handle),
    )
    if buffer_impl == nil || buffer_impl.destroyed {
        gpu_report_validation_error(device, "acceleration structure buffer is not live", loc)
        return nil, false
    }
    if buffer_impl.device != device {
        gpu_report_validation_error(
            device,
            "acceleration structure buffer belongs to another device",
            loc,
        )
        return nil, false
    }
    if usage not_in buffer_impl.public_usage {
        gpu_report_validation_error(
            device,
            "acceleration structure buffer is missing the required usage",
            loc,
        )
        return nil, false
    }
    return buffer_impl, true
}

/*
Records that a BLAS build reads `buffer` and moves the command buffer transcript
to the BLAS-input usage.

The caller flushes pending transitions before the build command, so the buffer
is transitioned from its previous state (and a clear inserted at submit, if it
was undefined) before the build reads it.

Inputs:

- `tracker`: Command buffer tracker receiving the read range and usage.
- `buffer`: Public input buffer the build reads.
- `start`, `end`: Read byte range; an empty range records usage only.
- `loc`: Caller location forwarded to the buffer lookup.
*/
@(private = "file")
vk_accel_record_input_buffer :: proc(
    tracker: ^Tracker,
    buffer: Buffer,
    start, end: u64,
    loc := #caller_location,
) {
    // Record the read range that may still need initialization before the
    // build reads it.
    if end > start {
        vk_tracker_record_buffer_needs(tracker, buffer, start, end)
    }

    // Mark the transcript so the transition flush moves the buffer to the
    // BLAS-input usage.
    buffer_impl := vk_buffer_get_impl(buffer, loc)
    buffer_tracker_set_single(
        &tracker.buffers,
        buffer_impl.tracker_index,
        buffer,
        BUFFER_USES_BOTTOM_LEVEL_ACCELERATION_STRUCTURE_INPUT,
    )
}

/*
Builds the Vulkan geometry and range lists for one BLAS build entry.

Each build geometry is checked against the geometry sizes recorded at creation
so an update cannot change the structure's layout. Triangle geometries resolve
their vertex, optional index and optional transform buffers, validate stride
and offsets, and record their read ranges in `tracker`; AABB geometries resolve
their AABB buffer and record the primitive range. The returned slices are
allocated on the current temp allocator.

Inputs:

- `device`: Device reporting validation errors and required features.
- `device_impl`: Resolved impl of `device`, used for buffer lookups and device
  addresses.
- `tracker`: Command buffer tracker that receives the input buffer reads.
- `blas_impl`: Target BLAS whose creation geometry and flags are checked.
- `entry`: Build entry with the geometry to encode.
- `loc`: Caller location forwarded to validation and helper errors.

Returns:

- The Vulkan geometry list, the matching build range list, and `true`, or
  `nil` lists and `false` when a geometry is invalid.
*/
@(private = "file")
vk_accel_blas_build_geometry :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    tracker: ^Tracker,
    blas_impl: ^VK_Blas_Impl,
    entry: Blas_Build_Entry,
    loc := #caller_location,
) -> (
    geometries: []vk.AccelerationStructureGeometryKHR,
    ranges: []vk.AccelerationStructureBuildRangeInfoKHR,
    ok: bool,
) {
    ta := default_temp_allocator()

    // The build must describe the same geometry count that sized the BLAS.
    if len(entry.geometry) != len(blas_impl.geometry_sizes) {
        gpu_report_validation_error(
            device,
            "BLAS build geometry count does not match creation",
            loc,
        )
        return nil, nil, false
    }

    geometries = make([]vk.AccelerationStructureGeometryKHR, len(entry.geometry), ta)
    ranges = make([]vk.AccelerationStructureBuildRangeInfoKHR, len(entry.geometry), ta)

    for build_geometry, i in entry.geometry {
        creation_geometry := blas_impl.geometry_sizes[i]
        #partial switch size in build_geometry {
        case Blas_Triangle_Geometry:
            // The size-defining attributes must match what the BLAS was
            // created with; only buffers, offsets and ranges vary per build.
            creation, creation_ok := creation_geometry.(Blas_Triangle_Geometry_Size)
            if !creation_ok ||
               size.vertex_format != creation.vertex_format ||
               size.vertex_count != creation.vertex_count ||
               size.index_format != creation.index_format ||
               size.index_count != creation.index_count ||
               size.flags != creation.flags {
                gpu_report_validation_error(
                    device,
                    "BLAS triangle geometry does not match creation",
                    loc,
                )
                return nil, nil, false
            }
            if !vk_blas_triangle_size_valid(device, creation) {
                gpu_report_validation_error(device, "invalid BLAS triangle geometry", loc)
                return nil, nil, false
            }

            // Vertex data comes from a buffer with the BLAS-input usage and a
            // device address.
            vertex_buffer, vertex_ok := vk_accel_lookup_buffer(
                device_impl,
                device,
                size.vertex_buffer,
                .Blas_Input,
                loc,
            )
            if !vertex_ok {
                return nil, nil, false
            }

            // The stride must cover the vertex format and stay 4-byte aligned.
            stride := size.vertex_stride
            min_stride := u64(max(vertex_format_size(size.vertex_format), 4))
            if stride < min_stride || stride % 4 != 0 {
                gpu_report_validation_error(device, "BLAS vertex stride is invalid", loc)
                return nil, nil, false
            }
            vertex_addr := vk_accel_buffer_device_address(device_impl, vertex_buffer.vk_buffer)
            if vertex_addr == 0 {
                gpu_report_validation_error(
                    device,
                    "BLAS vertex buffer has no device address",
                    loc,
                )
                return nil, nil, false
            }
            vertex_byte_offset := u64(size.first_vertex) * stride
            vertex_addr += vk.DeviceAddress(vertex_byte_offset)

            triangles := vk.AccelerationStructureGeometryTrianglesDataKHR {
                sType = .ACCELERATION_STRUCTURE_GEOMETRY_TRIANGLES_DATA_KHR,
                vertexFormat = vk_conv_to_vertex_format(size.vertex_format),
                vertexData = {deviceAddress = vertex_addr},
                vertexStride = vk.DeviceSize(stride),
                maxVertex = size.vertex_count,
                indexType = .NONE_KHR,
            }
            range := vk.AccelerationStructureBuildRangeInfoKHR{}

            // Indexed geometry also resolves the index buffer and bounds the
            // index offset to the 32-bit build range field.
            if size.index_format != .Undefined {
                index_buffer, index_ok := vk_accel_lookup_buffer(
                    device_impl,
                    device,
                    size.index_buffer,
                    .Blas_Input,
                    loc,
                )
                if !index_ok {
                    return nil, nil, false
                }
                index_size := u64(size.index_format == .Uint16 ? 2 : 4)
                index_addr := vk_accel_buffer_device_address(device_impl, index_buffer.vk_buffer)
                if index_addr == 0 {
                    gpu_report_validation_error(
                        device,
                        "BLAS index buffer has no device address",
                        loc,
                    )
                    return nil, nil, false
                }
                triangles.indexData = {
                    deviceAddress = index_addr,
                }
                triangles.indexType = vk_conv_to_index_type(size.index_format, loc)
                index_byte_offset := u64(size.first_index) * index_size
                if index_byte_offset > u64(max(u32)) {
                    gpu_report_validation_error(
                        device,
                        "BLAS index offset exceeds 32-bit range",
                        loc,
                    )
                    return nil, nil, false
                }
                range.primitiveCount = size.index_count / 3
                range.primitiveOffset = u32(index_byte_offset)
            } else {
                range.primitiveCount = size.vertex_count / 3
            }

            // With `Use_Transform`, the geometry reads a 3x4 transform from
            // the transform buffer at a 16-byte aligned offset.
            if .Use_Transform in blas_impl.flags {
                transform_buffer, transform_ok := vk_accel_lookup_buffer(
                    device_impl,
                    device,
                    size.transform_buffer,
                    .Blas_Input,
                    loc,
                )
                if !transform_ok {
                    return nil, nil, false
                }
                if size.transform_buffer_offset % 16 != 0 {
                    gpu_report_validation_error(
                        device,
                        "BLAS transform offset must be 16-byte aligned",
                        loc,
                    )
                    return nil, nil, false
                }
                if size.transform_buffer_offset > u64(max(u32)) {
                    gpu_report_validation_error(
                        device,
                        "BLAS transform offset exceeds 32-bit range",
                        loc,
                    )
                    return nil, nil, false
                }
                transform_addr := vk_accel_buffer_device_address(
                    device_impl,
                    transform_buffer.vk_buffer,
                )
                if transform_addr == 0 {
                    gpu_report_validation_error(
                        device,
                        "BLAS transform buffer has no device address",
                        loc,
                    )
                    return nil, nil, false
                }
                triangles.transformData = {
                    deviceAddress = transform_addr,
                }
                range.transformOffset = u32(size.transform_buffer_offset)
            }

            // Record every input range the build reads in the tracker.
            vk_accel_record_input_buffer(
                tracker,
                size.vertex_buffer,
                vertex_byte_offset,
                vertex_byte_offset + u64(size.vertex_count) * stride,
                loc,
            )
            if size.index_format != .Undefined {
                index_size := u64(size.index_format == .Uint16 ? 2 : 4)
                index_byte_offset := u64(size.first_index) * index_size
                vk_accel_record_input_buffer(
                    tracker,
                    size.index_buffer,
                    index_byte_offset,
                    index_byte_offset + u64(size.index_count) * index_size,
                    loc,
                )
            }
            if .Use_Transform in blas_impl.flags {
                vk_accel_record_input_buffer(
                    tracker,
                    size.transform_buffer,
                    u64(size.transform_buffer_offset),
                    u64(size.transform_buffer_offset) + 48,
                    loc,
                )
            }

            geometries[i] = vk.AccelerationStructureGeometryKHR {
                sType = .ACCELERATION_STRUCTURE_GEOMETRY_KHR,
                geometryType = .TRIANGLES,
                geometry = {triangles = triangles},
                flags = vk_conv_acceleration_geometry_flags(size.flags),
            }
            ranges[i] = range

        case Blas_Aabb_Geometry:
            // AABB geometry must keep its creation primitive count and flags.
            creation, creation_ok := creation_geometry.(Blas_Aabb_Geometry_Size)
            if !creation_ok ||
               size.primitive_count != creation.primitive_count ||
               size.flags != creation.flags {
                gpu_report_validation_error(
                    device,
                    "BLAS AABB geometry does not match creation",
                    loc,
                )
                return nil, nil, false
            }

            // AABBs are 24 bytes; the stride and start offset must be 8-byte
            // aligned.
            if size.stride < 24 || size.stride % 8 != 0 || size.primitive_offset % 8 != 0 {
                gpu_report_validation_error(device, "BLAS AABB stride or offset is invalid", loc)
                return nil, nil, false
            }
            aabb_buffer, aabb_ok := vk_accel_lookup_buffer(
                device_impl,
                device,
                size.aabb_buffer,
                .Blas_Input,
                loc,
            )
            if !aabb_ok {
                return nil, nil, false
            }
            aabb_addr := vk_accel_buffer_device_address(device_impl, aabb_buffer.vk_buffer)
            if aabb_addr == 0 {
                gpu_report_validation_error(device, "BLAS AABB buffer has no device address", loc)
                return nil, nil, false
            }
            aabbs := vk.AccelerationStructureGeometryAabbsDataKHR {
                sType = .ACCELERATION_STRUCTURE_GEOMETRY_AABBS_DATA_KHR,
                data = {deviceAddress = aabb_addr},
                stride = vk.DeviceSize(size.stride),
            }
            vk_accel_record_input_buffer(
                tracker,
                size.aabb_buffer,
                u64(size.primitive_offset),
                u64(size.primitive_offset) + u64(size.primitive_count) * u64(size.stride),
                loc,
            )
            geometries[i] = vk.AccelerationStructureGeometryKHR {
                sType = .ACCELERATION_STRUCTURE_GEOMETRY_KHR,
                geometryType = .AABBS,
                geometry = {aabbs = aabbs},
                flags = vk_conv_acceleration_geometry_flags(size.flags),
            }
            ranges[i] = vk.AccelerationStructureBuildRangeInfoKHR {
                primitiveCount  = size.primitive_count,
                primitiveOffset = size.primitive_offset,
            }
        case:
            gpu_report_validation_error(device, "invalid BLAS build geometry", loc)
            return nil, nil, false
        }
    }
    return geometries, ranges, true
}

/*
Records BLAS and TLAS builds (or updates) into `command_encoder`.

Validation runs first for every entry and invalid entries are skipped with a
validation error, so one bad structure does not stop the rest of the batch.
The encoder must be open and outside any pass. Each accepted entry records its
input reads in the tracker, flushes pending transitions, and emits a build
command with the device's pre-allocated scratch buffer. When `require_update`
is true only updates are allowed and the inputs must match the previous build;
otherwise `Prefer_Update` structures refit when their signature matches and
rebuild from scratch when it does not.

Inputs:

- `command_encoder`: Encoder receiving the build commands.
- `blas_builds`: BLAS build or update entries.
- `tlas_builds`: TLAS build or update entries.
- `require_update`: Whether the call is an explicit update request.
- `loc`: Caller location forwarded to validation errors and barriers.
*/
@(private = "file")
vk_command_encoder_build_acceleration_structures_impl :: proc(
    command_encoder: Command_Encoder,
    blas_builds: []Blas_Build_Entry,
    tlas_builds: []Tlas_Build_Entry,
    require_update: bool,
    loc := #caller_location,
) {
    // Nothing to record when both lists are empty.
    if len(blas_builds) == 0 && len(tlas_builds) == 0 {
        return
    }

    // The temp guard covers the geometry scratch allocated by
    // `vk_accel_blas_build_geometry` below.
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    impl := vk_command_encoder_get_impl(command_encoder, loc)

    // Builds can only be recorded on an open encoder outside any pass.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    if impl.is_computing || impl.is_rendering || impl.is_ray_tracing {
        gpu_report_validation_error(
            impl.device,
            "acceleration structures can only be built or updated outside a pass",
            loc,
        )
        return
    }

    // The device must support acceleration structures and have the build
    // entry point loaded.
    device_impl := vk_device_get_impl(impl.device, loc)
    if !device_supports_acceleration_structures(impl.device) {
        gpu_report_validation_error(
            impl.device,
            "building acceleration structures requires the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
            loc,
        )
        return
    }
    if device_impl.fp.CmdBuildAccelerationStructuresKHR == nil {
        gpu_report_validation_error(
            impl.device,
            "Vulkan acceleration structure build is unavailable",
            loc,
        )
        return
    }

    // Order earlier GPU work before the build reads inputs or writes
    // acceleration structures.
    cmd := impl.cmdbuf.current_cmdbuf
    vk_accel_cmd_barrier(
        device_impl,
        cmd,
        {.ALL_COMMANDS},
        {.MEMORY_READ, .MEMORY_WRITE, .ACCELERATION_STRUCTURE_WRITE_KHR},
        {.ACCELERATION_STRUCTURE_BUILD_KHR},
        {.ACCELERATION_STRUCTURE_READ_KHR, .ACCELERATION_STRUCTURE_WRITE_KHR, .SHADER_READ},
    )

    for entry in blas_builds {
        // Resolve the target BLAS without panicking on stale handles.
        blas_impl: ^VK_Blas_Impl
        if entry.blas != {} && entry.blas.device == impl.device {
            blas_impl = dhm_get_if_valid(
                &device_impl.blas_s,
                unpack_handle(VK_Blas_Handle, entry.blas.handle),
            )
        }
        if blas_impl == nil || blas_impl.destroyed {
            gpu_report_validation_error(
                impl.device,
                "BLAS build targets a non-live acceleration structure",
                loc,
            )
            continue
        }

        // Copy destinations are filled only by copy commands.
        if blas_impl.copy_target {
            gpu_report_validation_error(
                impl.device,
                "BLAS copy destinations cannot be built directly",
                loc,
            )
            continue
        }

        // An explicit update requires a submitted build, the Allow_Update
        // flag and matching input layout.
        update_allowed := .Allow_Update in blas_impl.flags
        if require_update {
            if !blas_impl.built {
                gpu_report_validation_error(
                    impl.device,
                    "BLAS update requires a previously built BLAS",
                    loc,
                )
                continue
            }
            if !update_allowed {
                gpu_report_validation_error(
                    impl.device,
                    "BLAS update requires the Allow_Update flag",
                    loc,
                )
                continue
            }
            if !vk_blas_build_signature_matches(blas_impl, entry.geometry) {
                gpu_report_validation_error(
                    impl.device,
                    "BLAS update inputs do not match the previous build",
                    loc,
                )
                continue
            }
        }

        // Build the geometry and range lists, which also records the input
        // buffer reads in the tracker.
        geometries, ranges, ok := vk_accel_blas_build_geometry(
            impl.device, device_impl, &impl.cmdbuf.tracker, blas_impl, entry, loc)
        if !ok {
            continue
        }
        vk_flush_pending_transitions(device_impl, impl.cmdbuf, loc)

        // Explicit updates always use UPDATE; otherwise Prefer_Update refits
        // when the previous build is compatible and rebuilds otherwise.
        mode: vk.BuildAccelerationStructureModeKHR = .BUILD
        src_structure: vk.AccelerationStructureKHR
        if require_update {
            mode = .UPDATE
            src_structure = blas_impl.vk_acceleration
        } else if blas_impl.built &&
           blas_impl.update_mode == .Prefer_Update &&
           update_allowed &&
           vk_blas_build_signature_matches(blas_impl, entry.geometry) {
            mode = .UPDATE
            src_structure = blas_impl.vk_acceleration
        }
        build_info := vk.AccelerationStructureBuildGeometryInfoKHR {
            sType = .ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR,
            type = .BOTTOM_LEVEL,
            flags = vk_conv_acceleration_structure_flags(blas_impl.flags),
            mode = mode,
            srcAccelerationStructure = src_structure,
            dstAccelerationStructure = blas_impl.vk_acceleration,
            geometryCount = u32(len(geometries)),
            pGeometries = raw_data(geometries),
            scratchData = {deviceAddress = blas_impl.scratch_address},
        }
        range_ptrs := [1][^]vk.AccelerationStructureBuildRangeInfoKHR{raw_data(ranges)}
        device_impl.fp.CmdBuildAccelerationStructuresKHR(cmd, 1, &build_info, &range_ptrs[0])

        // Record the build for future refits and remember it for invalidation
        // if the command buffer is cancelled before submission. Every build is
        // tracked: even a non-updatable BLAS must lose its optimistic `built`
        // state when the recording never reaches the queue.
        blas_impl.built = true
        if update_allowed {
            vk_blas_record_build_signature(blas_impl, entry.geometry)
        }
        structure: Acceleration_Structure = entry.blas
        append(&impl.cmdbuf.accel_builds, structure)
    }

    // TLAS instance buffers are written by the host through coherent mapped
    // memory. Order those writes before the build reads them.
    if len(tlas_builds) > 0 {
        vk_accel_cmd_barrier(
            device_impl,
            cmd,
            {.ACCELERATION_STRUCTURE_BUILD_KHR, .HOST},
            {.ACCELERATION_STRUCTURE_WRITE_KHR, .HOST_WRITE},
            {.ACCELERATION_STRUCTURE_BUILD_KHR},
            {.ACCELERATION_STRUCTURE_READ_KHR, .ACCELERATION_STRUCTURE_WRITE_KHR, .SHADER_READ},
        )
    }

    for entry in tlas_builds {
        // Resolve the target TLAS without panicking on stale handles.
        tlas_impl: ^VK_Tlas_Impl
        if entry.tlas != {} && entry.tlas.device == impl.device {
            tlas_impl = dhm_get_if_valid(
                &device_impl.tlas_s,
                unpack_handle(VK_Tlas_Handle, entry.tlas.handle),
            )
        }
        if tlas_impl == nil || tlas_impl.destroyed {
            gpu_report_validation_error(
                impl.device,
                "TLAS build targets a non-live acceleration structure",
                loc,
            )
            continue
        }

        // Copy destinations are filled only by copy commands.
        if tlas_impl.copy_target {
            gpu_report_validation_error(
                impl.device,
                "TLAS copy destinations cannot be built directly",
                loc,
            )
            continue
        }

        // An explicit update requires a submitted build and Allow_Update.
        update_allowed := .Allow_Update in tlas_impl.flags
        if require_update {
            if !tlas_impl.built {
                gpu_report_validation_error(
                    impl.device,
                    "TLAS update requires a previously built TLAS",
                    loc,
                )
                continue
            }
            if !update_allowed {
                gpu_report_validation_error(
                    impl.device,
                    "TLAS update requires the Allow_Update flag",
                    loc,
                )
                continue
            }
        }

        // The instance buffer was sized at creation and updates must keep the
        // same instance count.
        if len(entry.instances) > int(tlas_impl.max_instances) {
            gpu_report_validation_error(
                impl.device,
                "TLAS build instance count exceeds max_instances",
                loc,
            )
            continue
        }
        if require_update && !vk_tlas_build_signature_matches(tlas_impl, len(entry.instances)) {
            gpu_report_validation_error(
                impl.device,
                "TLAS update instance count does not match the previous build",
                loc,
            )
            continue
        }
        if tlas_impl.instances.mapped == nil {
            gpu_report_validation_error(impl.device, "TLAS instance buffer is not mapped", loc)
            continue
        }

        // Translate every instance into the mapped instance buffer. Any invalid
        // instance skips the whole build so a partial TLAS is never submitted.
        instances := cast([^]vk.AccelerationStructureInstanceKHR)tlas_impl.instances.mapped
        valid := true
        for instance, i in entry.instances {
            if instance.blas == {} || instance.blas.device != impl.device {
                gpu_report_validation_error(
                    impl.device,
                    "TLAS instance references a non-live BLAS",
                    loc,
                )
                valid = false
                continue
            }
            blas_impl := dhm_get_if_valid(
                &device_impl.blas_s,
                unpack_handle(VK_Blas_Handle, instance.blas.handle),
            )
            if blas_impl == nil || blas_impl.destroyed || !blas_impl.built {
                gpu_report_validation_error(impl.device, "TLAS instance BLAS is not built", loc)
                valid = false
                continue
            }
            if instance.custom_data > 0x00FF_FFFF || instance.intersection_index > 0x00FF_FFFF {
                gpu_report_validation_error(
                    impl.device,
                    "TLAS instance fields exceed 24 bits",
                    loc,
                )
                valid = false
                continue
            }
            if (.Force_Opaque in instance.flags) && (.Force_No_Opaque in instance.flags) {
                gpu_report_validation_error(
                    impl.device,
                    "TLAS instance has conflicting opacity flags",
                    loc,
                )
                valid = false
                continue
            }

            // Copy the 3x4 row-major transform straight into Vulkan's layout
            // and fill the instance descriptor.
            vk_instance := &instances[i]
            vk_instance^ = {}
            vk_instance.transform.mat = [3][4]f32 {
                {
                    instance.transform[0],
                    instance.transform[1],
                    instance.transform[2],
                    instance.transform[3],
                },
                {
                    instance.transform[4],
                    instance.transform[5],
                    instance.transform[6],
                    instance.transform[7],
                },
                {
                    instance.transform[8],
                    instance.transform[9],
                    instance.transform[10],
                    instance.transform[11],
                },
            }
            vk_instance.instanceCustomIndex = instance.custom_data
            vk_instance.mask = u32(instance.mask)
            vk_instance.instanceShaderBindingTableRecordOffset = instance.intersection_index
            vk_instance.flags = vk.GeometryInstanceFlagKHR(
                transmute(u32)vk_conv_acceleration_instance_flags(instance.flags) & 0xFF,
            )
            vk_instance.accelerationStructureReference = u64(blas_impl.device_address)
        }
        if !valid {
            continue
        }

        // Explicit updates always use UPDATE; otherwise Prefer_Update refits
        // when the instance count matches the previous build.
        mode: vk.BuildAccelerationStructureModeKHR = .BUILD
        src_structure: vk.AccelerationStructureKHR
        if require_update {
            mode = .UPDATE
            src_structure = tlas_impl.vk_acceleration
        } else if tlas_impl.built &&
           tlas_impl.update_mode == .Prefer_Update &&
           update_allowed &&
           vk_tlas_build_signature_matches(tlas_impl, len(entry.instances)) {
            mode = .UPDATE
            src_structure = tlas_impl.vk_acceleration
        }

        // The TLAS has one instances geometry pointing at the mapped buffer.
        instance_data := vk.AccelerationStructureGeometryInstancesDataKHR {
            sType = .ACCELERATION_STRUCTURE_GEOMETRY_INSTANCES_DATA_KHR,
            arrayOfPointers = false,
            data = {deviceAddress = tlas_impl.instances_address},
        }
        geometry := vk.AccelerationStructureGeometryKHR {
            sType = .ACCELERATION_STRUCTURE_GEOMETRY_KHR,
            geometryType = .INSTANCES,
            geometry = {instances = instance_data},
        }
        range := vk.AccelerationStructureBuildRangeInfoKHR {
            primitiveCount = u32(len(entry.instances)),
        }
        build_info := vk.AccelerationStructureBuildGeometryInfoKHR {
            sType = .ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR,
            type = .TOP_LEVEL,
            flags = vk_conv_acceleration_structure_flags(tlas_impl.flags),
            mode = mode,
            srcAccelerationStructure = src_structure,
            dstAccelerationStructure = tlas_impl.vk_acceleration,
            geometryCount = 1,
            pGeometries = &geometry,
            scratchData = {deviceAddress = tlas_impl.scratch_address},
        }
        range_ptrs := [1][^]vk.AccelerationStructureBuildRangeInfoKHR{&range}
        device_impl.fp.CmdBuildAccelerationStructuresKHR(cmd, 1, &build_info, &range_ptrs[0])

        // Record the build for future refits and invalidation. Track every
        // build so cancellation rolls back the optimistic `built` state.
        tlas_impl.built = true
        if update_allowed {
            vk_tlas_record_build_signature(tlas_impl, len(entry.instances))
        }
        structure: Acceleration_Structure = entry.tlas
        append(&impl.cmdbuf.accel_builds, structure)
    }

    // Make the finished builds visible to all following commands.
    vk_accel_cmd_barrier(
        device_impl,
        cmd,
        {.ACCELERATION_STRUCTURE_BUILD_KHR},
        {.ACCELERATION_STRUCTURE_WRITE_KHR},
        {.ALL_COMMANDS},
        {
            .ACCELERATION_STRUCTURE_READ_KHR,
            .ACCELERATION_STRUCTURE_WRITE_KHR,
            .SHADER_READ,
            .MEMORY_READ,
        },
    )
}

/*
Rolls back the optimistic built state and recorded last-build inputs of every
acceleration structure touched by a recording that was not submitted.

A later use must then be preceded by a full build, so the next update or
`Prefer_Update` build falls back to a rebuild. The recorded list is cleared
after the invalidation.
*/
vk_command_buffer_invalidate_acceleration_builds :: proc(
    buf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) {
    if len(buf.accel_builds) == 0 {
        return
    }
    device_impl := vk_device_get_impl(buf.device, loc)

    // Invalidate every structure touched by the cancelled recording; missing
    // or destroyed entries are ignored. Recorded builds, updates and copies
    // never ran, so both the optimistic built flag and the refit signature
    // must be cleared.
    for structure in buf.accel_builds {
        switch s in structure {
        case Blas:
            blas_impl := dhm_get_if_valid(
                &device_impl.blas_s,
                unpack_handle(VK_Blas_Handle, s.handle),
            )
            if blas_impl != nil && !blas_impl.destroyed {
                blas_impl.built = false
                blas_impl.has_last_build = false
            }
        case Tlas:
            tlas_impl := dhm_get_if_valid(
                &device_impl.tlas_s,
                unpack_handle(VK_Tlas_Handle, s.handle),
            )
            if tlas_impl != nil && !tlas_impl.destroyed {
                tlas_impl.built = false
                tlas_impl.has_last_build = false
            }
        }
    }
    clear(&buf.accel_builds)
}

/*
Records acceleration-structure builds into `command_encoder`.

BLAS and TLAS entries are fully built from scratch or refit when their
`update_mode` is `.Prefer_Update` and the previous build's layout matches.

Inputs:

- `command_encoder`: Encoder receiving the build commands.
- `blas_builds`: BLAS build entries.
- `tlas_builds`: TLAS build entries.
- `loc`: Caller location forwarded to validation errors.
*/
vk_command_encoder_build_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_builds: []Blas_Build_Entry = {},
    tlas_builds: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    vk_command_encoder_build_acceleration_structures_impl(
        command_encoder,
        blas_builds,
        tlas_builds,
        false,
        loc,
    )
}

/*
Records acceleration-structure updates into `command_encoder`.

Every entry must reference an already-built structure created with the
`Allow_Update` flag, and its input layout must match the previous build; an
invalid entry is skipped with a validation error.
*/
vk_command_encoder_update_acceleration_structures :: proc(
    command_encoder: Command_Encoder,
    blas_updates: []Blas_Build_Entry = {},
    tlas_updates: []Tlas_Build_Entry = {},
    loc := #caller_location,
) {
    vk_command_encoder_build_acceleration_structures_impl(
        command_encoder,
        blas_updates,
        tlas_updates,
        true,
        loc,
    )
}

/*
Records a copy of one acceleration structure into a copy destination.

Both handles must be the same kind, the source must be built, and the
destination must have been created with `device_create_blas_copy` or
`device_create_tlas_copy` and not be built yet. `.Clone` requires the
destination to be at least as large as the source; `.Compact` requires a
source built with `Allow_Compaction` that is not itself a copy target. On
success the destination is marked built.

Inputs:

- `command_encoder`: Encoder receiving the copy command.
- `source`: Built structure to copy.
- `destination`: Copy destination created by `device_create_*_copy`.
- `mode`: Clone or compact copy.
- `loc`: Caller location forwarded to validation errors.
*/
vk_command_encoder_copy_acceleration_structure :: proc(
    command_encoder: Command_Encoder,
    source: Acceleration_Structure,
    destination: Acceleration_Structure,
    mode: Acceleration_Structure_Copy_Mode = .Clone,
    loc := #caller_location,
) {
    impl := vk_command_encoder_get_impl(command_encoder, loc)

    // Copies can only be recorded on an open encoder outside any pass.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    if impl.is_computing || impl.is_rendering || impl.is_ray_tracing {
        gpu_report_validation_error(
            impl.device,
            "acceleration structures can only be copied outside a pass",
            loc,
        )
        return
    }

    // The device needs acceleration structures and the copy entry point.
    device_impl := vk_device_get_impl(impl.device, loc)
    if !device_supports_acceleration_structures(impl.device) {
        gpu_report_validation_error(
            impl.device,
            "copying acceleration structures requires the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
            loc,
        )
        return
    }
    if device_impl.fp.CmdCopyAccelerationStructureKHR == nil {
        gpu_report_validation_error(
            impl.device,
            "Vulkan acceleration structure copy is unavailable",
            loc,
        )
        return
    }

    // Resolve both handles and validate the pair before emitting a command.
    src, src_ok := vk_accel_resolve(impl.device, device_impl, source, loc)
    if !src_ok {
        return
    }
    dst, dst_ok := vk_accel_resolve(impl.device, device_impl, destination, loc)
    if !dst_ok {
        return
    }

    valid := true
    valid &= gpu_validate(
        impl.device,
        src.is_blas == dst.is_blas,
        "acceleration structure copy requires matching kinds",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        src.built,
        "acceleration structure copy source is not built",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        dst.copy_target,
        "acceleration structure copy destination must be created with device_create_*_copy",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        !dst.built,
        "acceleration structure copy destination is already built",
        loc,
    )

    // Mode-specific constraints: clone needs enough destination storage, and
    // compaction needs an uncopied source built with Allow_Compaction.
    switch mode {
    case .Clone:
        valid &= gpu_validate(
            impl.device,
            dst.storage_size >= src.storage_size,
            "clone destination is smaller than the source",
            loc,
        )
    case .Compact:
        valid &= gpu_validate(
            impl.device,
            .Allow_Compaction in src.flags,
            "compact copy requires a source built with Allow_Compaction",
            loc,
        )
        valid &= gpu_validate(
            impl.device,
            !src.copy_target,
            "compacted acceleration structures cannot be compacted again",
            loc,
        )
    }
    if !valid {
        return
    }

    // Order earlier work, perform the copy, then publish the result.
    cmd := impl.cmdbuf.current_cmdbuf
    vk_accel_cmd_barrier(
        device_impl,
        cmd,
        {.ALL_COMMANDS},
        {.MEMORY_READ, .MEMORY_WRITE, .ACCELERATION_STRUCTURE_WRITE_KHR},
        {.ACCELERATION_STRUCTURE_BUILD_KHR},
        {.ACCELERATION_STRUCTURE_READ_KHR, .ACCELERATION_STRUCTURE_WRITE_KHR},
    )

    vk_mode: vk.CopyAccelerationStructureModeKHR = .CLONE
    if mode == .Compact {
        vk_mode = .COMPACT
    }
    info := vk.CopyAccelerationStructureInfoKHR {
        sType = .COPY_ACCELERATION_STRUCTURE_INFO_KHR,
        src   = src.vk_acceleration,
        dst   = dst.vk_acceleration,
        mode  = vk_mode,
    }
    device_impl.fp.CmdCopyAccelerationStructureKHR(cmd, &info)

    vk_accel_cmd_barrier(
        device_impl,
        cmd,
        {.ACCELERATION_STRUCTURE_BUILD_KHR},
        {.ACCELERATION_STRUCTURE_WRITE_KHR},
        {.ALL_COMMANDS},
        {.ACCELERATION_STRUCTURE_READ_KHR, .SHADER_READ, .MEMORY_READ},
    )

    // Mark the destination populated so it can be used by later builds, and
    // track it so a refused submission rolls the optimistic state back.
    if dst.is_blas {
        dst.blas.built = true
    } else {
        dst.tlas.built = true
    }
    append(&impl.cmdbuf.accel_builds, destination)
}

/*
Records compacted-size property queries for acceleration structures.

Each structure must be built and the destination query set must be of type
`Acceleration_Structure_Compacted_Size` with room for `len(structures)`
results starting at `first_query`. The query pool range is reset before the
property write so earlier results do not leak into the new query.
*/
vk_command_encoder_write_acceleration_structure_properties :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    structures: []Acceleration_Structure,
    loc := #caller_location,
) {
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    impl := vk_command_encoder_get_impl(command_encoder, loc)

    // Property queries can only be recorded on an open encoder outside any
    // pass, and an empty list is a no-op.
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "command encoder has finished", loc)
        return
    }
    if impl.is_computing || impl.is_rendering || impl.is_ray_tracing {
        gpu_report_validation_error(
            impl.device,
            "acceleration structure properties can only be queried outside a pass",
            loc,
        )
        return
    }
    if len(structures) == 0 {
        return
    }

    // The device needs acceleration structures and the property-write entry
    // point.
    device_impl := vk_device_get_impl(impl.device, loc)
    if !device_supports_acceleration_structures(impl.device) {
        gpu_report_validation_error(
            impl.device,
            "querying acceleration structure properties requires the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
            loc,
        )
        return
    }
    if device_impl.fp.CmdWriteAccelerationStructuresPropertiesKHR == nil {
        gpu_report_validation_error(
            impl.device,
            "Vulkan acceleration structure property queries are unavailable",
            loc,
        )
        return
    }

    // Resolve the destination query set with a single probe.
    set_impl: ^VK_Query_Set_Impl
    if query_set != {} && query_set.device == impl.device {
        set_impl = dhm_get_if_valid(
            &device_impl.query_sets,
            unpack_handle(VK_Query_Set_Handle, query_set.handle),
        )
    }
    if !gpu_validate(
        impl.device,
        set_impl != nil && set_impl.device == impl.device,
        "query set is not a live query set",
        loc,
    ) {
        return
    }

    // Check the query set type and that the requested range fits the set.
    count := u32(len(structures))
    valid := true
    valid &= gpu_validate(
        impl.device,
        set_impl.type == .Acceleration_Structure_Compacted_Size,
        "query set must have type Acceleration_Structure_Compacted_Size",
        loc,
    )
    valid &= gpu_validate(
        impl.device,
        first_query <= set_impl.count && count <= set_impl.count - first_query,
        "acceleration structure property query range is out of bounds",
        loc,
    )
    if !valid {
        return
    }

    // Resolve and check every structure before touching the query pool.
    vk_structures := make([]vk.AccelerationStructureKHR, len(structures), ta)
    for structure, i in structures {
        resolved, ok := vk_accel_resolve(impl.device, device_impl, structure, loc)
        if !ok {
            return
        }
        if !resolved.built {
            gpu_report_validation_error(
                impl.device,
                "acceleration structure property queries require a built structure",
                loc,
            )
            return
        }
        vk_structures[i] = resolved.vk_acceleration
    }

    // Order prior work, reset the range being queried, then record the
    // property write and its tracker bookkeeping.
    cmd := impl.cmdbuf.current_cmdbuf
    vk_accel_cmd_barrier(
        device_impl,
        cmd,
        {.ALL_COMMANDS},
        {.MEMORY_READ, .MEMORY_WRITE},
        {.ACCELERATION_STRUCTURE_BUILD_KHR},
        {.ACCELERATION_STRUCTURE_READ_KHR},
    )

    device_impl.fp.CmdResetQueryPool(cmd, set_impl.vk_query_pool, first_query, count)
    device_impl.fp.CmdWriteAccelerationStructuresPropertiesKHR(
        cmd,
        count,
        raw_data(vk_structures),
        .ACCELERATION_STRUCTURE_COMPACTED_SIZE_KHR,
        set_impl.vk_query_pool,
        first_query,
    )
    query_set_tracker_insert_single(
        &impl.cmdbuf.tracker.query_sets,
        set_impl.tracker_index,
        query_set,
    )
    for i in 0 ..< count {
        tracker_record_query_write(&impl.cmdbuf.tracker, query_set, first_query + i)
    }
}
