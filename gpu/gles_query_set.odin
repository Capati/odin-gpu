#+build js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"
import gl "lib/gl"

Gles_Query_Set_Impl :: struct {
    using base:        _Query_Set_Impl,
    handle:            Gles_Query_Set_Handle,
    label:             string,
    count:             u32,
    results_per_query: u32,
    queries:           []gl.Query,
    destroyed:         bool,
}

@(require_results)
gles_query_set_get_impl :: #force_inline proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^Gles_Query_Set_Impl {
    device_impl := gles_device_get_impl(query_set.device, loc)
    return get_handle_impl(&device_impl.query_sets, query_set.handle, loc)
}

@(require_results)
gles_query_set_get_internal_impl :: proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^_Query_Set_Impl {
    return &gles_query_set_get_impl(query_set, loc).base
}

gles_query_set_get_or_create_query :: proc(
    set_impl: ^Gles_Query_Set_Impl,
    index: u32,
    device_impl: ^Gles_Device_Impl,
    loc := #caller_location,
) -> gl.Query {
    if set_impl == nil || set_impl.destroyed || index >= set_impl.count {
        return 0
    }
    if set_impl.queries == nil {
        set_impl.queries = make([]gl.Query, set_impl.count, device_impl.allocator)
    }
    if set_impl.queries[index] != 0 {
        return set_impl.queries[index]
    }
    query := gl.create_query()
    if query == 0 {
        return 0
    }
    set_impl.queries[index] = query
    return query
}

gles_create_query_set :: proc(
    device: Device,
    descriptor: Query_Set_Descriptor,
    loc := #caller_location,
) -> Query_Set {
    device_impl := gles_device_get_impl(device, loc)
    if descriptor.type != .Occlusion && descriptor.type != .Timestamp {
        gpu_report_validation_error(
            device,
            "WebGL2 only supports occlusion and timestamp query sets; pipeline statistics queries are unavailable",
            loc,
        )
        return {}
    }
    resolved, ok := _resolve_query_set_descriptor(device, descriptor, loc)
    if !ok {
        return {}
    }
    impl, handle := add_impl(&device_impl.query_sets, Gles_Query_Set_Impl {
            base = _Query_Set_Impl{device = device, type = resolved.type},
            handle = {},
            count = resolved.count,
            results_per_query = resolved.results_per_query,
        })
    if impl == nil {
        return {}
    }
    impl.handle = handle
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Query_Set, device, handle)
}

gles_query_set_destroy :: proc(query_set: Query_Set, loc := #caller_location) {
    if query_set == {} {
        return
    }
    device_impl := gles_device_get_impl(query_set.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(Gles_Query_Set_Handle, query_set.handle),
    )
    if impl == nil || impl.destroyed {
        return
    }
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

gles_query_set_get_count :: proc(query_set: Query_Set, loc := #caller_location) -> u32 {
    return gles_query_set_get_impl(query_set, loc).count
}

gles_query_set_get_type :: proc(query_set: Query_Set, loc := #caller_location) -> Query_Type {
    return gles_query_set_get_impl(query_set, loc).type
}

gles_query_set_get_label :: proc(query_set: Query_Set, loc := #caller_location) -> string {
    return gles_query_set_get_impl(query_set, loc).label
}

gles_query_set_set_label :: proc(query_set: Query_Set, label: string, loc := #caller_location) {
    impl := gles_query_set_get_impl(query_set, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_query_set_add_ref :: proc(query_set: Query_Set, loc := #caller_location) {
    impl := gles_query_set_get_impl(query_set, loc)
    add_ref(impl, loc)
}

gles_query_set_release :: proc(query_set: Query_Set, loc := #caller_location) {
    if query_set == {} {
        return
    }
    device_impl := gles_device_get_impl(query_set.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(Gles_Query_Set_Handle, query_set.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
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
