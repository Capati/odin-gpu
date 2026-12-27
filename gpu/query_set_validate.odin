#+vet explicit-allocators
package gpu

/*
Shared query-set validation helpers used by core command recording.

These helpers own the device-ownership, liveness, query-type and slot-range
rules so passes and backends only need to resolve the query-set metadata.
*/

/*
Validates that `query_index` addresses an existing slot in a query set.

Inputs:

- `device`: Device used to report validation errors.
- `query_index`: Query slot index to check.
- `count`: Number of slots in the query set.

Returns:

- `true` when the index is in bounds.
*/
_query_set_index_validate :: proc(
    device: Device,
    query_index: u32,
    count: u32,
    loc := #caller_location,
) -> bool {
    if query_index >= count {
        gpu_report_validation_error(device, "query index is out of bounds", loc)
        return false
    }
    return true
}

/*
Validates a query set and slot used by a pass query.

Backends resolve `set` and `alive` from their handle tables; this helper owns
the shared null, device-ownership, type, and slot-range rules.

Inputs:

- `device`: Device that will run the query.
- `query_set`: Public query-set handle.
- `set`: Resolved internal query-set implementation.
- `alive`: Whether the resolved query set is still alive.
- `expected_type`: Query type required by the pass.
- `query_index`: Query slot index to validate.
- `count`: Number of slots in the query set.

Returns:

- `true` when the handle, metadata, type and slot all validate.
*/
_query_set_slot_validate :: proc(
    device: Device,
    query_set: Query_Set,
    set: ^_Query_Set_Impl,
    alive: bool,
    expected_type: Query_Type,
    query_index: u32,
    count: u32,
    loc := #caller_location,
) -> bool {
    // A pass query must name a live query set owned by this device.
    if query_set == {} {
        gpu_report_validation_error(device, "pass query requires a query set", loc)
        return false
    }
    if query_set.device != device {
        gpu_report_validation_error(device, "query set belongs to another device", loc)
        return false
    }
    if set == nil || !alive || set.device != device {
        gpu_report_validation_error(device, "query set is not a live set", loc)
        return false
    }
    if set.type != expected_type {
        gpu_report_validation_error(device, "query set has the wrong type for the pass", loc)
        return false
    }
    return _query_set_index_validate(device, query_index, count, loc)
}

/*
Validates a render-pass timestamp write pair.

Backends resolve `set` and `alive` from their handle tables; this helper owns
the shared null, device-ownership, feature, type, and slot-range rules.

Inputs:

- `device`: Device that will record the timestamp writes.
- `writes`: Timestamp write locations and query-set handle.
- `set`: Resolved internal query-set implementation.
- `alive`: Whether the resolved query set is still alive.
- `count`: Number of slots in the query set.

Returns:

- `true` when the timestamp writes validate.
*/
_query_set_timestamp_writes_validate :: proc(
    device: Device,
    writes: Render_Pass_Timestamp_Writes,
    set: ^_Query_Set_Impl,
    alive: bool,
    count: u32,
    loc := #caller_location,
) -> bool {
    // Timestamp writes need a live timestamp query set on this device.
    if writes.query_set == {} {
        gpu_report_validation_error(device, "timestamp writes require a live query set", loc)
        return false
    }
    if writes.query_set.device != device {
        gpu_report_validation_error(device, "query set belongs to another device", loc)
        return false
    }
    if !device_has_feature(device, .Timestamp_Query) {
        gpu_report_validation_error(
            device,
            "timestamp writes require the [Timestamp_Query] feature",
            loc,
        )
        return false
    }
    if set == nil || !alive || set.device != device {
        gpu_report_validation_error(device, "timestamp query set is not a live set", loc)
        return false
    }
    if set.type != .Timestamp {
        gpu_report_validation_error(device, "timestamp writes require a timestamp query set", loc)
        return false
    }
    return _render_pass_timestamp_writes_validate(device, writes, count, loc)
}
