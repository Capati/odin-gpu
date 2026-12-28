#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "core:strings"
import gl "lib/gl"

/*
GL query-set implementation, lazy GL query creation and lifetime management.

Query sets support occlusion and timestamp queries, lazily create one GL query
per slot, reject unsupported query types, and free native queries on destroy or
final release.
*/

/*
State for one WebGL2 query set.

Wraps the shared query-set metadata with the table handle, owned label and
lazily allocated GL query objects.
*/
GL_Query_Set_Impl :: struct {
    // Shared query-set metadata: device, type, count, results_per_query,
    // destroyed state and refcount.
    using base:        _Query_Set_Impl,
    // Key of this set in the device query-set table.
    handle:            GL_Query_Set_Handle,
    // Owned debug label text.
    label:             string,
    // Lazily allocated GL query objects, one per slot.
    queries:           []gl.Query,
}

/*
Resolves a query-set handle to its WebGL2 implementation.

Inputs:

- `query_set`: Query-set handle to look up.

Returns:

- Pointer to the live `GL_Query_Set_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_query_set_get_impl :: #force_inline proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^GL_Query_Set_Impl {
    // Resolve through the owning device's query-set table.
    device_impl := gl_device_get_impl(query_set.device, loc)
    return get_handle_impl(&device_impl.query_sets, query_set.handle, loc)
}

/*
Returns the shared `_Query_Set_Impl` portion of a query set.

Inputs:

- `query_set`: Query-set handle to resolve.

Returns:

- Pointer to the shared query-set header.
*/
@(require_results)
gl_query_set_get_internal_impl :: proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^_Query_Set_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gl_query_set_get_impl(query_set, loc).base
}

/*
Returns shared query-set metadata when `query_set` is live, or `nil` for a
stale, destroyed or released handle.

Inputs:

- `query_set`: Public query-set handle to resolve.

Returns:

- The shared query-set header, or `nil` when the handle is not live.
*/
@(require_results)
gl_query_set_get_internal_impl_if_valid :: proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^_Query_Set_Impl {
    // Empty or device-less handles cannot name a live query set.
    if query_set == {} || query_set.device == nil {
        return nil
    }
    device_impl := gl_device_get_impl(query_set.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(GL_Query_Set_Handle, query_set.handle),
    )
    // Reject stale, destroyed and reference-less sets.
    if impl == nil ||
       impl.destroyed ||
       intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Returns the GL query for an index, creating it lazily on first use.

Inputs:

- `set_impl`: Query-set implementation.
- `index`: Query index.
- `device_impl`: Device providing the allocator.

Returns:

- The GL query object, or `0` when invalid/out-of-range/creation fails.
*/
gl_query_set_get_or_create_query :: proc(
    set_impl: ^GL_Query_Set_Impl,
    index: u32,
    device_impl: ^GL_Device_Impl,
    loc := #caller_location,
) -> gl.Query {
    // Validate set/index and lazily allocate the query array.
    if set_impl == nil || set_impl.destroyed || index >= set_impl.count {
        return 0
    }
    if set_impl.queries == nil {
        set_impl.queries = make([]gl.Query, set_impl.count, device_impl.allocator)
    }
    if set_impl.queries[index] != 0 {
        return set_impl.queries[index]
    }
    // Create and cache the native query for this slot.
    query := gl.create_query()
    if query == 0 {
        return 0
    }
    set_impl.queries[index] = query
    return query
}

/*
Creates a query set for occlusion or timestamp queries.

Inputs:

- `device`: Device that will own the query set.
- `descriptor`: Public query-set descriptor.
- `resolved`: Resolved type/count/results-per-query metadata.

Returns:

- A new `Query_Set` handle, or `{}` for unsupported query types or allocation
  failure.

Note:

- Pipeline-statistics and acceleration-structure query sets are rejected; GL
  query objects are created lazily per index.
*/
gl_create_query_set :: proc(
    device: Device,
    descriptor: Query_Set_Descriptor,
    resolved: _Query_Set_Descriptor_Impl,
    loc := #caller_location,
) -> Query_Set {
    // Only occlusion and timestamp query sets map to GL query objects.
    device_impl := gl_device_get_impl(device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    if descriptor.type != .Occlusion && descriptor.type != .Timestamp {
        gpu_report_validation_error(
            device,
            "the GL backend only supports occlusion and timestamp query sets",
            loc,
        )
        return {}
    }
    // Publish the query set with shared metadata and empty query storage.
    impl, handle := add_impl(&device_impl.query_sets, GL_Query_Set_Impl {
            base = _Query_Set_Impl {
                device            = device,
                type              = resolved.type,
                count             = resolved.count,
                results_per_query = resolved.results_per_query,
            },
            handle = {},
        })
    if impl == nil {
        return {}
    }
    // Set handle and clone the optional label.
    impl.handle = handle
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Query_Set, device, handle)
}

/*
Marks a query set destroyed and deletes its native GL queries.

Inputs:

- `query_set`: Query-set handle to destroy.

Note:

- Empty, stale and already-destroyed sets are ignored; the query array is freed
  without retiring the handle table entry.
*/
gl_query_set_destroy :: proc(query_set: Query_Set, loc := #caller_location) {
    // Empty handles name no live query set.
    if query_set == {} {
        return
    }
    device_impl := gl_device_get_impl(query_set.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(GL_Query_Set_Handle, query_set.handle),
    )
    // Ignore stale/already-destroyed sets and delete allocated GL queries.
    if impl == nil || impl.destroyed {
        return
    }
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    impl.destroyed = true
    if impl.queries != nil {
        for query in impl.queries {
            if query != 0 {
                gl.delete_query(query)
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
*/
gl_query_set_get_count :: proc(query_set: Query_Set, loc := #caller_location) -> u32 {
    // Return the configured query count.
    return gl_query_set_get_impl(query_set, loc).count
}

/*
Returns the query set's query type.

Inputs:

- `query_set`: Query set to query.
*/
gl_query_set_get_type :: proc(query_set: Query_Set, loc := #caller_location) -> Query_Type {
    // Return the configured query type.
    return gl_query_set_get_impl(query_set, loc).type
}

/*
Returns the query set's debug label.

Inputs:

- `query_set`: Query set to query.
*/
gl_query_set_get_label :: proc(query_set: Query_Set, loc := #caller_location) -> string {
    // Return the owned label stored on the implementation.
    return gl_query_set_get_impl(query_set, loc).label
}

/*
Replaces the query set's debug label.

Inputs:

- `query_set`: Query set whose label is replaced.
- `label`: New label text.
*/
gl_query_set_set_label :: proc(query_set: Query_Set, label: string, loc := #caller_location) {
    impl := gl_query_set_get_impl(query_set, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the query set's reference count.

Inputs:

- `query_set`: Query set to retain.
*/
gl_query_set_add_ref :: proc(query_set: Query_Set, loc := #caller_location) {
    impl := gl_query_set_get_impl(query_set, loc)
    // Retain the query-set implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 query set.

Inputs:

- `query_set`: Query-set handle whose reference is dropped.

Note:

- Empty/stale handles are ignored; the last reference deletes any remaining GL
  queries, frees the label and retires the table entry.
*/
gl_query_set_release :: proc(query_set: Query_Set, loc := #caller_location) {
    if query_set == {} {
        return
    }
    device_impl := gl_device_get_impl(query_set.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(GL_Query_Set_Handle, query_set.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Make the context current before deleting the native queries.
        inst_impl := gl_instance_get_impl(device_impl.instance, loc)
        gl_platform_context_guard(&inst_impl.gl_context, loc)
        // Delete remaining native queries, free label and retire table entry.
        context.allocator = device_impl.allocator
        if !impl.destroyed && impl.queries != nil {
            for query in impl.queries {
                if query != 0 {
                    gl.delete_query(query)
                }
            }
            delete(impl.queries, device_impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.query_sets, impl.handle)
    }
}
