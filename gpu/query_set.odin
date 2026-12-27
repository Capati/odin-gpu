#+vet explicit-allocators
package gpu

/*
Query set creation, reset and readback.

A `Query_Set` stores timestamp, occlusion, pipeline-statistics or acceleration
structure query results. Core validates descriptor limits and feature gates,
then dispatches to the backend for native query-pool storage.
*/

/*
Handle to a query set.

A `Query_Set` is an opaque, mutable storage location for the results of
queries: which are small pieces of information extracted from other
operations such as render passes. See `Query_Type` for what types of
information can be collected.

Each query writes data into one or more result slots in the `Query_Set`,
which must be created with a sufficient number of slots for that usage. Each
result slot is a an unsigned 64-bit number.

Using queries consists of the following steps:

1. Create a `Query_Set` of the appropriate type and number of query result
   slots using `device_create_query_set()`.
2. Pass the `Query_Set` to the commands which will write to it. See
   `Query_Type` for the possible commands.
3. Execute the command `command_encoder_resolve_query_set()`. This converts
   the opaque data stored in a `Query_Set` into `u64`s stored in a `Buffer`.
4. Make use of that buffer, such as by copying its contents to the CPU or
   reading it from a compute shader.

Corresponds to [WebGPU
`GPUQuerySet`](https://gpuweb.github.io/gpuweb/#queryset).
*/
Query_Set :: distinct Handle

/*
WebGPU's default limit; the backend sizes its Vulkan pool from it.
*/
QUERY_SET_MAX_QUERIES :: 4096

/*
Describes a `Query_Set`.

For use with `device_create_query_set`.

Corresponds to [WebGPU `GPUQuerySetDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpuquerysetdescriptor).
*/
Query_Set_Descriptor :: struct {
    // Debug label for the query set.
    label:               string,
    // Kind of query that this query set should contain.
    type:                Query_Type,
    // Total number of query result slots the set contains. May be zero.
    // Must not be greater than `QUERY_SET_MAX_QUERIES`.
    count:               u32,
    // A pipeline statistics query records information about the execution of pipelines.
    pipeline_statistics: []Pipeline_Statistics_Types,
}

/*
Creates a query set.

`count` must be at most `QUERY_SET_MAX_QUERIES`; zero is allowed and creates a
set no query can name. Timestamp, pipeline-statistics and compacted-size sets
require their corresponding device features.

Inputs:

- `device`: Device that will own the query set.
- `descriptor`: Query type, slot count and pipeline-statistics selection.

Returns:

- The new `Query_Set`, or `{}` when the descriptor is invalid.

Note:

- Pipeline-statistics entries must be non-empty and unique.
*/
device_create_query_set :: proc(
    device: Device,
    descriptor: Query_Set_Descriptor,
    loc := #caller_location,
) -> Query_Set {
    api := _device_get_device_api_impl(device, loc)

    // Query types have a fixed enum surface; unknown values must be refused.
    query_type_ok := false
    #partial switch descriptor.type {
    case .Occlusion, .Timestamp, .Pipeline_Statistics, .Acceleration_Structure_Compacted_Size:
        query_type_ok = true
    }
    if !gpu_validate(device, query_type_ok, "query set type is invalid", loc) {
        return {}
    }
    if !gpu_validate(
        device,
        descriptor.count <= QUERY_SET_MAX_QUERIES,
        "query set count exceeds maxQueryCount",
        loc,
    ) {
        return {}
    }
    if descriptor.type == .Timestamp &&
       !gpu_validate(
               device,
               device_has_feature(device, .Timestamp_Query),
               "timestamp queries require the [Timestamp_Query] feature",
               loc,
           ) {
        return {}
    }

    // Pipeline-statistics sets require the feature and a non-empty, unique set
    // of statistic bits; the result stride follows the number of bits.
    results_per_query: u32 = 1
    if descriptor.type == .Pipeline_Statistics {
        if !gpu_validate(
            device,
            device_has_feature(device, .Pipeline_Statistics_Query),
            "pipeline-statistics queries require the [Pipeline_Statistics_Query] feature",
            loc,
        ) {
            return {}
        }
        if !gpu_validate(
            device,
            len(descriptor.pipeline_statistics) > 0,
            "pipeline-statistics queries require at least one statistic",
            loc,
        ) {
            return {}
        }
        seen: [5]bool
        for statistic in descriptor.pipeline_statistics {
            index := -1
            #partial switch statistic {
            case .Vertex_Shader_Invocations:  index = 0
            case .Clipper_Invocations:         index = 1
            case .Clipper_Primitives_Out:      index = 2
            case .Fragment_Shader_Invocations: index = 3
            case .Compute_Shader_Invocations:  index = 4
            }
            if !gpu_validate(
                device,
                index >= 0,
                "pipeline-statistics entry is invalid",
                loc,
            ) {
                return {}
            }
            if !gpu_validate(
                device,
                !seen[index],
                "pipeline-statistics entries must be unique",
                loc,
            ) {
                return {}
            }
            seen[index] = true
        }
        results_per_query = u32(len(descriptor.pipeline_statistics))
    }
    if descriptor.type == .Acceleration_Structure_Compacted_Size {
        if !gpu_validate(
            device,
            device_supports_acceleration_structures(device),
            "compacted-size queries require the [Ray_Query] or [Ray_Tracing_Pipelines] feature",
            loc,
        ) {
            return {}
        }
    }

    // Backends receive the resolved result layout alongside the public descriptor.
    resolved := _Query_Set_Descriptor_Impl {
        type              = descriptor.type,
        count             = descriptor.count,
        results_per_query = results_per_query,
    }
    return api.create_query_set(device, descriptor, resolved, loc)
}

/*
Releases the query set's native resources as soon as possible.

The handle stays valid until `query_set_release()`.

Inputs:

- `query_set`: Query set whose native storage is destroyed.

Note:

- Destroying `{}` is a no-op.
*/
query_set_destroy :: proc(query_set: Query_Set, loc := #caller_location) {
    // Empty handles carry no native storage to destroy.
    if query_set == {} {
        return
    }
    api := _device_get_device_api_impl(query_set.device, loc)
    // Let the backend destroy native resources early.
    api.query_set_destroy(query_set, loc)
}

/*
Returns the number of query slots in the set.

Inputs:

- `query_set`: Query set whose slot count is queried.

Returns:

- The number of result slots in the set.
*/
query_set_get_count :: proc(query_set: Query_Set, loc := #caller_location) -> u32 {
    api := _device_get_device_api_impl(query_set.device, loc)
    // Query the backend-owned slot count.
    return api.query_set_get_count(query_set, loc)
}

/*
Returns the kind of query stored in the set.

Inputs:

- `query_set`: Query set whose query type is queried.

Returns:

- The `Query_Type` stored in the set.
*/
query_set_get_type :: proc(query_set: Query_Set, loc := #caller_location) -> Query_Type {
    api := _device_get_device_api_impl(query_set.device, loc)
    // Query the backend-owned query type.
    return api.query_set_get_type(query_set, loc)
}

/*
Returns the query set's debug label.

The string is owned by the query set and stays valid until the next
`query_set_set_label()` or until the query set is released.

Inputs:

- `query_set`: Query set whose label is queried.

Returns:

- The query set's current debug label.
*/
query_set_get_label :: proc(query_set: Query_Set, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(query_set.device, loc)
    // The backend owns the label storage for the query set.
    return api.query_set_get_label(query_set, loc)
}

/*
Sets the query set's debug label.

The query set keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `query_set`: Query set whose label is updated.
- `label`: New debug label.
*/
query_set_set_label :: proc(query_set: Query_Set, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(query_set.device, loc)
    // Let the backend copy the label into set-owned storage.
    api.query_set_set_label(query_set, label, loc)
}

/*
Increments the query set's reference count.

Inputs:

- `query_set`: Query set receiving another reference.

Note:

- Every `query_set_add_ref()` call must be balanced by `query_set_release()`.
*/
query_set_add_ref :: proc(query_set: Query_Set, loc := #caller_location) {
    api := _device_get_device_api_impl(query_set.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.query_set_add_ref(query_set, loc)
}

/*
Decrements the query set's reference count, destroying it at zero.

Inputs:

- `query_set`: Query set whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
query_set_release :: proc(query_set: Query_Set, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if query_set == {} {
        return
    }
    api := _device_get_device_api_impl(query_set.device, loc)
    // Let the backend drop its reference and free at zero.
    api.query_set_release(query_set, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared query-set state embedded at the start of every native query-set implementation.
*/
_Query_Set_Impl :: struct {
    // Backend device that owns the query set.
    device:            Device,
    // Query kind stored in the set.
    type:              Query_Type,
    // Total number of result slots.
    count:             u32,
    // Result slots written per query (more than one for statistics).
    results_per_query: u32,
    // Set by `query_set_destroy` before final release.
    destroyed:         bool,
    ref:               Ref_Count_Type,
}

/*
Returns the concrete implementation behind a query set handle.

Inputs:

- `query_set`: Non-empty query-set handle.

Returns:

- The backend-specific implementation header.
*/
_query_set_get_internal_impl :: #force_inline proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^_Query_Set_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(query_set != {}, "invalid query set", loc)
    api := _device_get_device_api_impl(query_set.device, loc)
    return api.query_set_get_internal_impl(query_set, loc)
}

/*
Returns shared query-set metadata when `query_set` is live, or `nil` for a
stale, destroyed or released handle.

Inputs:

- `query_set`: Public query-set handle to resolve.

Returns:

- The shared query-set header, or `nil` when the handle is not live.
*/
_query_set_lookup_internal_impl :: #force_inline proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^_Query_Set_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if query_set == {} || query_set.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(query_set.device, loc)
    lookup := api.query_set_get_internal_impl_if_valid
    // Backends without metadata parity cannot answer the safe lookup.
    if lookup == nil {
        return nil
    }
    return lookup(query_set, loc)
}

/*
Resolved query-set descriptor passed to backend creation.
*/
_Query_Set_Descriptor_Impl :: struct {
    // Validated query kind.
    type:              Query_Type,
    // Validated slot count.
    count:             u32,
    // Resolved result stride per query.
    results_per_query: u32,
}
