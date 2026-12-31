#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"

// Local packages
import artifact "shader/artifact"

/*
Runtime ownership and validation for `Shader_Source_Package` payloads.

The module receives package bytes from the caller, copies them into
device-owned storage, and decodes metadata from that copy. This keeps decoded
strings and section views alive for the module lifetime after the caller's
descriptor goes out of scope.
*/

/*
Owned package bytes together with the decoded metadata view aliasing them.
*/
Shader_Package :: struct {
    // Allocator that owns `bytes` and the decoded arena.
    allocator: runtime.Allocator,
    // Device-owned copy of the original `.odsp` file bytes.
    bytes:     []u8,
    // Decoded metadata and section views aliasing `bytes`.
    decoded:   artifact.Decoded_Package,
}

/*
Copies and decodes a shader package into owned storage.

Inputs:

- `data`: Raw package bytes supplied by the caller.
- `allocator`: Allocator owning the copied bytes and decoded metadata arena.

Returns:

- Empty string on success, or a package validation error on failure. On
  failure nothing remains allocated in `out`.
*/
@(require_results)
shader_package_decode :: proc(
    data: []u8,
    allocator: runtime.Allocator,
    out: ^Shader_Package,
) -> (
    err: string,
) {
    out^ = {}
    bytes := make([]u8, len(data), allocator)
    if len(data) > 0 {
        copy(bytes, data)
    }
    out.allocator = allocator
    out.bytes = bytes
    decode_err := artifact.decode_package(bytes, allocator, &out.decoded)
    if len(decode_err) > 0 {
        delete(bytes, allocator)
        out^ = {}
        return decode_err
    }
    return ""
}

/*
Releases a decoded shader package and its owned byte copy.
*/
shader_package_destroy :: proc(pkg: ^Shader_Package) {
    if pkg == nil {
        return
    }
    if pkg.decoded.backing_allocator.procedure != nil {
        artifact.package_destroy(&pkg.decoded)
    }
    if pkg.bytes != nil {
        delete(pkg.bytes, pkg.allocator)
    }
    pkg^ = {}
}

/*
Finds the payload section for one backend and section kind.

Inputs:

- `pkg`: Decoded package to search.
- `backend`: Target backend recorded in payload metadata.
- `kind`: Expected payload section kind.

Returns:

- `section`: View of the matching payload bytes, aliasing the package.
- `payload`: Metadata record for the matching payload.
- `ok`: `true` when a matching payload exists.
*/
@(require_results)
shader_package_find_payload :: proc(
    pkg: ^Shader_Package,
    backend: artifact.Backend_Kind,
    kind: artifact.Section_Kind,
) -> (
    section: artifact.Section_View,
    payload: artifact.Payload_Metadata,
    ok: bool,
) {
    if pkg == nil {
        return
    }
    for record in pkg.decoded.metadata.payloads {
        if record.backend != backend {
            continue
        }
        index := int(record.section_index)
        if index < 0 || index >= len(pkg.decoded.sections) {
            continue
        }
        candidate := pkg.decoded.sections[index]
        if candidate.kind != kind {
            continue
        }
        return candidate, record, true
    }
    return
}

/*
Finds the payload section for one entry point, backend and section kind.

Inputs:

- `pkg`: Decoded package to search.
- `backend`: Target backend recorded in payload metadata.
- `kind`: Expected payload section kind.
- `entry_index`: Entry-point index recorded in payload metadata.

Returns:

- `section`: View of the matching payload bytes, aliasing the package.
- `payload`: Metadata record for the matching payload.
- `ok`: `true` when a matching payload exists.
*/
@(require_results)
shader_package_find_entry_payload :: proc(
    pkg: ^Shader_Package,
    backend: artifact.Backend_Kind,
    kind: artifact.Section_Kind,
    entry_index: u32,
) -> (
    section: artifact.Section_View,
    payload: artifact.Payload_Metadata,
    ok: bool,
) {
    if pkg == nil {
        return
    }
    for record in pkg.decoded.metadata.payloads {
        if record.backend != backend || record.entry_index != entry_index {
            continue
        }
        index := int(record.section_index)
        if index < 0 || index >= len(pkg.decoded.sections) {
            continue
        }
        candidate := pkg.decoded.sections[index]
        if candidate.kind != kind {
            continue
        }
        return candidate, record, true
    }
    return
}

@(private = "file")
shader_package_require_feature :: proc(
    device: Device,
    feature: Feature_Name,
    name: string,
    loc := #caller_location,
) -> bool {
    if device_has_feature(device, feature) {
        return true
    }
    gpu_report_validation_error(
        device,
        fmt.tprintf("shader package requires the [%s] feature", name),
        loc,
    )
    return false
}

/*
Checks a package's language features and validation limits against a device.

Inputs:

- `device`: Device that will own shader modules created from the package.
- `meta`: Decoded package metadata.
- `loc`: Caller location attached to validation reports.

Returns:

- `true` when every device-gated language feature is enabled and the device
  limits are at least the limits the package was validated against.
- `false` after reporting the first mismatch through the validation callback.
*/
@(require_results)
shader_package_validate_device :: proc(
    device: Device,
    meta: artifact.Metadata,
    loc := #caller_location,
) -> bool {
    for feature in meta.required_language_features {
        #partial switch feature {
        case .F16:
            if !shader_package_require_feature(device, .Shader_F16, "Shader_F16", loc) {
                return false
            }
        case .Int64:
            if !shader_package_require_feature(device, .Shader_Int64, "Shader_Int64", loc) {
                return false
            }
        case .Float64:
            if !shader_package_require_feature(device, .Shader_F64, "Shader_F64", loc) {
                return false
            }
        case .Subgroups:
            if !device_has_feature(device, .Subgroups) &&
               !device_has_feature(device, .Subgroup) &&
               !device_has_feature(device, .Subgroup_Size_Control) {
                gpu_report_validation_error(
                    device,
                    "shader package requires the [Subgroups], [Subgroup] or [Subgroup_Size_Control] feature",
                    loc,
                )
                return false
            }
        case .Clip_Distances:
            if !shader_package_require_feature(device, .Clip_Distances, "Clip_Distances", loc) {
                return false
            }
        case .Primitive_Index:
            if !shader_package_require_feature(device, .Primitive_Index, "Primitive_Index", loc) {
                return false
            }
        case .Draw_Index:
            if !shader_package_require_feature(device, .Shader_Draw_Index, "Shader_Draw_Index", loc) {
                return false
            }
        case .Dual_Source_Blending:
            if !shader_package_require_feature(
                device,
                .Dual_Source_Blending,
                "Dual_Source_Blending",
                loc,
            ) {
                return false
            }
        case .Per_Vertex:
            if !shader_package_require_feature(
                device,
                .Shader_Per_Vertex,
                "Shader_Per_Vertex",
                loc,
            ) {
                return false
            }
        case .Cooperative_Matrix:
            if !shader_package_require_feature(
                device,
                .Cooperative_Matrix,
                "Cooperative_Matrix",
                loc,
            ) {
                return false
            }
        case .Ray_Query:
            if !shader_package_require_feature(device, .Ray_Query, "Ray_Query", loc) {
                return false
            }
        case .Mesh_Shader:
            if !shader_package_require_feature(device, .Mesh_Shader, "Mesh_Shader", loc) {
                return false
            }
        case .Ray_Tracing_Pipeline, .Ray_Tracing_Invocation_Reorder:
            if !shader_package_require_feature(
                device,
                .Ray_Tracing_Pipelines,
                "Ray_Tracing_Pipelines",
                loc,
            ) {
                return false
            }
        case .Subgroup_Size_Control:
            if !shader_package_require_feature(
                device,
                .Subgroup_Size_Control,
                "Subgroup_Size_Control",
                loc,
            ) {
                return false
            }
        case .Atomic_Vec2u_Min_Max:
            if !shader_package_require_feature(device, .Shader_Int64, "Shader_Int64", loc) {
                return false
            }
            if !shader_package_require_feature(
                device,
                .Shader_Int64_Atomic_Min_Max,
                "Shader_Int64_Atomic_Min_Max",
                loc,
            ) {
                return false
            }
        case:
            // Validation-only language features, buffer views and immediates
            // have no matching device feature gate here; immediates are checked
            // when a pipeline layout is resolved or inferred.
        }
    }

    limits := device_get_limits(device, loc)
    required := meta.validation_limits
    if limits.max_compute_workgroup_size_x < required.max_compute_workgroup_size_x {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "device max_compute_workgroup_size_x %d is smaller than the shader package requirement %d",
                limits.max_compute_workgroup_size_x,
                required.max_compute_workgroup_size_x,
            ),
            loc,
        )
        return false
    }
    if limits.max_compute_workgroup_size_y < required.max_compute_workgroup_size_y {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "device max_compute_workgroup_size_y %d is smaller than the shader package requirement %d",
                limits.max_compute_workgroup_size_y,
                required.max_compute_workgroup_size_y,
            ),
            loc,
        )
        return false
    }
    if limits.max_compute_workgroup_size_z < required.max_compute_workgroup_size_z {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "device max_compute_workgroup_size_z %d is smaller than the shader package requirement %d",
                limits.max_compute_workgroup_size_z,
                required.max_compute_workgroup_size_z,
            ),
            loc,
        )
        return false
    }
    if limits.max_compute_invocations_per_workgroup <
       required.max_compute_invocations_per_workgroup {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "device max_compute_invocations_per_workgroup %d is smaller than the shader package requirement %d",
                limits.max_compute_invocations_per_workgroup,
                required.max_compute_invocations_per_workgroup,
            ),
            loc,
        )
        return false
    }
    if limits.max_bind_groups < required.max_bind_groups {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "device max_bind_groups %d is smaller than the shader package requirement %d",
                limits.max_bind_groups,
                required.max_bind_groups,
            ),
            loc,
        )
        return false
    }
    if limits.max_bindings_per_bind_group < required.max_bindings_per_bind_group {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "device max_bindings_per_bind_group %d is smaller than the shader package requirement %d",
                limits.max_bindings_per_bind_group,
                required.max_bindings_per_bind_group,
            ),
            loc,
        )
        return false
    }
    return true
}
