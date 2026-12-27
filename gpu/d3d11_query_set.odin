#+build windows
#+vet explicit-allocators
package gpu

import hm "core:container/handle_map"
import "core:strings"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"

D3D11_Query_Set_Handle :: distinct hm.Handle64
D3D11_DHM_Query_Sets   :: DHM_Resource(D3D11_Query_Set_Impl, D3D11_Query_Set_Handle)

D3D11_Query_Set_Impl :: struct {
    using base:        _Query_Set_Impl,
    handle:            D3D11_Query_Set_Handle,
    label:             string,
    count:             u32,
    results_per_query: u32,
    statistics_types:  []Pipeline_Statistics_Types,
    queries:           []^d3d11.IQuery,
    destroyed:         bool,
}

@(require_results)
d3d11_query_set_get_impl :: #force_inline proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^D3D11_Query_Set_Impl {
    device_impl := d3d11_device_get_impl(query_set.device, loc)
    return get_handle_impl(&device_impl.query_sets, query_set.handle, loc)
}

@(require_results)
d3d11_query_set_get_internal_impl :: proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^_Query_Set_Impl {
    return &d3d11_query_set_get_impl(query_set, loc).base
}

d3d11_query_set_get_or_create_query :: proc(
    set_impl: ^D3D11_Query_Set_Impl,
    index: u32,
    device_impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> ^d3d11.IQuery {
    if set_impl.queries == nil {
        set_impl.queries = make([]^d3d11.IQuery, set_impl.count, device_impl.allocator)
    }
    if index >= set_impl.count {
        return nil
    }
    if set_impl.queries[index] != nil {
        return set_impl.queries[index]
    }
    // Occlusion sets use predicates for GPU-side query predication.
    if set_impl.type == .Occlusion {
        // Occlusion queries are occlusion predicates so GPU-side query resolve
        // can use SetPredication without a CPU round-trip.
        desc := d3d11.QUERY_DESC {
            Query     = .OCCLUSION_PREDICATE,
            MiscFlags = {},
        }
        predicate: ^d3d11.IPredicate
        if device_impl.d3d_device->CreatePredicate(&desc, &predicate) != win32.S_OK {
            return nil
        }
        query := cast(^d3d11.IQuery)predicate
        set_impl.queries[index] = query
        return query
    }
    // Map timestamp and pipeline-statistics sets to native query types.
    qt: d3d11.QUERY
    #partial switch set_impl.type {
    case .Timestamp:
        qt = .TIMESTAMP
    case .Pipeline_Statistics:
        qt = .PIPELINE_STATISTICS
    case:
        return nil
    }
    // Create and cache the native query for this index.
    desc := d3d11.QUERY_DESC {
        Query     = qt,
        MiscFlags = {},
    }
    query: ^d3d11.IQuery
    if device_impl.d3d_device->CreateQuery(&desc, &query) != win32.S_OK {
        return nil
    }
    set_impl.queries[index] = query
    return query
}

d3d11_create_query_set :: proc(
    device: Device,
    descriptor: Query_Set_Descriptor,
    loc := #caller_location,
) -> Query_Set {
    device_impl := d3d11_device_get_impl(device, loc)
    if descriptor.type != .Occlusion &&
       descriptor.type != .Timestamp &&
       descriptor.type != .Pipeline_Statistics {
        gpu_report_validation_error(device, "query set type is invalid", loc)
        return {}
    }
    resolved, ok := _resolve_query_set_descriptor(device, descriptor, loc)
    if !ok {
        return {}
    }

    set_impl, set_handle := add_impl(&device_impl.query_sets, D3D11_Query_Set_Impl {
        base = _Query_Set_Impl{device = device, type = resolved.type},
        count = resolved.count,
        results_per_query = resolved.results_per_query,
    })
    set_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    if len(descriptor.pipeline_statistics) > 0 {
        set_impl.statistics_types = make(
            []Pipeline_Statistics_Types,
            len(descriptor.pipeline_statistics),
            device_impl.allocator,
        )
        copy(set_impl.statistics_types, descriptor.pipeline_statistics)
    }
    return new_handle(Query_Set, device, set_handle)
}

/*
Marks a query set destroyed and defers release of its native queries.

Inputs:

- `query_set`: Query-set handle to destroy.

Note:

- Empty, stale and already-destroyed sets are ignored.
- Native queries are deferred through the device queue, and the query array is
  freed without removing the set table entry or releasing its label yet.
*/
d3d11_query_set_destroy :: proc(query_set: Query_Set, loc := #caller_location) {
    // Empty handles name no live query set.
    if query_set == {} {
        return
    }
    _dev := d3d11_device_get_impl(query_set.device, loc)
    impl := dhm_get_if_valid(
        &_dev.query_sets,
        unpack_handle(D3D11_Query_Set_Handle, query_set.handle),
    )
    // Probe without panicking; destroying twice is harmless.
    if impl == nil {
        return
    }
    if impl.destroyed {
        return
    }
    impl.destroyed = true
    // Defer release of every allocated native query and free the array.
    if impl.queries != nil {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        for query in impl.queries {
            if query != nil {
                d3d11_defer_com_release(impl.device, query, loc)
            }
        }
        delete(impl.queries, device_impl.allocator)
        impl.queries = nil
    }
}

/*
Returns the query set's query count.

Inputs:

- `query_set`: Query set to query.

Returns:

- The configured number of queries.
*/
d3d11_query_set_get_count :: proc(query_set: Query_Set, loc := #caller_location) -> u32 {
    // Return the configured query count.
    return d3d11_query_set_get_impl(query_set, loc).count
}

/*
Returns the query set's query type.

Inputs:

- `query_set`: Query set to query.

Returns:

- The configured `Query_Type`.
*/
d3d11_query_set_get_type :: proc(query_set: Query_Set, loc := #caller_location) -> Query_Type {
    // Return the configured query type.
    return d3d11_query_set_get_impl(query_set, loc).type
}

/*
Returns the query set's debug label.

Inputs:

- `query_set`: Query set whose label is queried.

Returns:

- The stored label string.
*/
d3d11_query_set_get_label :: proc(query_set: Query_Set, loc := #caller_location) -> string {
    // Return the owned label stored on the implementation.
    return d3d11_query_set_get_impl(query_set, loc).label
}

/*
Replaces the query set's debug label.

Inputs:

- `query_set`: Query set whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed.
*/
d3d11_query_set_set_label :: proc(query_set: Query_Set, label: string, loc := #caller_location) {
    impl := d3d11_query_set_get_impl(query_set, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the query set's reference count.

Inputs:

- `query_set`: Query set to retain.

Note:

- Balance with `d3d11_query_set_release`.
*/
d3d11_query_set_add_ref :: proc(query_set: Query_Set, loc := #caller_location) {
    impl := d3d11_query_set_get_impl(query_set, loc)
    // Retain the query-set implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 query set.

Inputs:

- `query_set`: Query-set handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference destroys deferred native queries, frees the statistics
  types and label, and retires the device table entry.
*/
d3d11_query_set_release :: proc(query_set: Query_Set, loc := #caller_location) {
    // Empty handles name no live query set.
    if query_set == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(query_set.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.query_sets,
        unpack_handle(D3D11_Query_Set_Handle, query_set.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Defer native-query release, free owned arrays/label and retire entry.
        d3d11_query_set_destroy(query_set, loc)
        device_impl := d3d11_device_get_impl(impl.device, loc)
        if impl.statistics_types != nil {
            delete(impl.statistics_types, device_impl.allocator)
        }
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.query_sets, impl.handle)
    }
}
