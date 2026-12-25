#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:slice"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan query-set creation, lifetime and query recording.

A `Query_Set` wraps one Vulkan query pool sized for its descriptor's type and
slot count. Creation validates the public descriptor, converts pipeline
statistics into Vulkan flag bits, and gives a zero-count set one hidden pool
slot because Vulkan rejects empty pools. The backend tracks which slots have
results, records timestamp, occlusion and pipeline-statistics queries, resets
slots ahead of passes, and resolves results into buffers with zero-fill for
slots no command wrote. Labels live in the device label store, and last-release
teardown parks the pool on the device deferred queue.
*/

/*
Handle into the device query-set table.

The generation-tagged handle maps a public `Query_Set` to its
`VK_Query_Set_Impl`. Stale handles are rejected when an implementation is
resolved through the table.
*/
VK_Query_Set_Handle :: distinct hm.Handle64

/*
Bytes one resolved query result occupies.

This is the unit of a resolve destination stride and the size of one `u64`
query value. Pipeline-statistics sets scale it by their enabled statistic count.
*/
VK_QUERY_RESULT_SIZE :: 8

/*
Backend state for one live public `Query_Set` handle.

The embedded `base` carries the shared device, query type and reference count.
The remaining fields keep the Vulkan query pool, the result layout, the tracked
slot initialization state and the handle-table identity used for release and
command-buffer tracking.
*/
VK_Query_Set_Impl :: struct {
    // Shared fields plus the reference count and query type.
    using base: _Query_Set_Impl,

    // Backend
    // Handle identifying this entry in the device query-set table.
    handle:            VK_Query_Set_Handle,
    // Number of query slots the public set exposes.
    count:             u32,
    // Result slots one query occupies; a resolve's destination stride.
    results_per_query: u32,
    // Vulkan query pool backing the set.
    vk_query_pool:     vk.QueryPool,
    // Which slots hold a result. A slot no command buffer wrote is unavailable in
    // Vulkan, so a resolve answers it with zeros instead of reading it.
    slots:             Memory_Init_Tracker,
    // Tracker index that keeps the set visible to command-buffer validation.
    tracker_index:     Tracker_Index,
}

/*
Creates a query set from a public descriptor.

Unknown query types are refused before the shared resolver runs. The resolver
checks the count limit, feature requirements and result layout; pipeline
statistics are then converted to `VkQueryPipelineStatisticFlags`. A zero-count
set still gets one Vulkan pool slot, while the public count stays zero. After
the pool is created, the set is registered in the device table, seeded with
slot tracking, and given its debug label.

Inputs:

- `device`: Device that owns the new query set.
- `descriptor`: Public query-set description to validate and convert.
- `loc`: Caller location forwarded to validation and Vulkan helpers.

Returns:

- A new `Query_Set` handle, or `{}` when validation or pool creation fails.
*/
@(require_results)
vk_create_query_set :: proc(
    device: Device,
    descriptor: Query_Set_Descriptor,
    loc := #caller_location,
) -> Query_Set {
    impl := vk_device_get_impl(device, loc)

    // Only the four known query types map to a Vulkan query type; reject any
    // unknown enum value instead of silently treating it as an occlusion set.
    #partial switch descriptor.type {
    case .Occlusion, .Timestamp, .Pipeline_Statistics, .Acceleration_Structure_Compacted_Size:
        // Supported query type.
    case:
        gpu_report_validation_error(device, "query set type is invalid", loc)
        return {}
    }

    // Resolve the result layout and feature requirements shared by all backends.
    resolved, ok := _resolve_query_set_descriptor(device, descriptor, loc)
    if !ok {
        return {}
    }

    // WebGPU's count may be zero (a set no query can name); Vulkan's pool size
    // must be greater than zero, so it gets one unused slot.
    vk_query_count := resolved.count
    if vk_query_count == 0 {
        vk_query_count = 1
    }

    // Pipeline-statistics pools enable only the requested statistic bits.
    statistics: vk.QueryPipelineStatisticFlags
    if resolved.type == .Pipeline_Statistics {
        statistics = vk_query_pipeline_statistics(descriptor.pipeline_statistics)
    }

    // Create the Vulkan query pool with the resolved type and slot count.
    create_info := vk.QueryPoolCreateInfo {
        sType              = .QUERY_POOL_CREATE_INFO,
        queryType          = vk_query_type(resolved.type),
        queryCount         = vk_query_count,
        pipelineStatistics = statistics,
    }

    vk_query_pool: vk.QueryPool
    if res := impl.fp.CreateQueryPool(impl.vk_device, &create_info, nil, &vk_query_pool);
       res != .SUCCESS {
        vk_try(device, res, "vkCreateQueryPool", loc)
        return {}
    }

    // The pool exists, so reserve its tracker index and publish the table entry.
    tracker_index := shared_tracker_index_allocator_alloc(&impl.tracker_indices.query_sets)

    query_set_impl, query_set_handle := add_impl(&impl.query_sets, VK_Query_Set_Impl {
        device            = device,
        type              = resolved.type,
        count             = resolved.count,
        results_per_query = resolved.results_per_query,
        vk_query_pool     = vk_query_pool,
        tracker_index     = tracker_index,
    })

    // Seed slot availability and store the initial borrowed label.
    memory_init_tracker_init(&query_set_impl.slots, impl.allocator, resolved.count)

    vk_label_set(&impl.labels, .Query_Set, pack_handle(query_set_handle), descriptor.label)

    return new_handle(Query_Set, device, query_set_handle)
}

/*
Resolves a public `Query_Set` to its backend implementation.

Panics with `loc` for an unknown or released handle, so callers must hold a live
reference to the set while using the returned pointer.
*/
@(require_results)
vk_query_set_get_impl :: #force_inline proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^VK_Query_Set_Impl {
    // Resolve the owning device table, then probe the set handle in it.
    device_impl := vk_device_get_impl(query_set.device, loc)
    return get_handle_impl(&device_impl.query_sets, query_set.handle, loc)
}

/*
Returns the shared `_Query_Set_Impl` fields for `query_set`.

This is the backend hook behind the generic query-set API, so callers can read
the common device, type and reference count without knowing the Vulkan
implementation type.
*/
@(require_results)
vk_query_set_get_internal_impl :: #force_inline proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^_Query_Set_Impl {
    // The embedded base is the shared portion returned to generic code.
    return vk_query_set_get_impl(query_set, loc)
}

/*
Marks a query set destroyed and drops one reference.

The handle stays valid until `query_set_release`, as WebGPU requires, but the
set is recorded in the device destroyed-set table so a recorded command buffer
that still names it is refused at submit. Destroying twice is harmless and only
counts once in `destroyed_resources`. The call finishes through
`vk_query_set_release` to drop the caller's reference.
*/
vk_query_set_destroy :: proc(query_set: Query_Set, loc := #caller_location) {
    // A zero handle has nothing to retire.
    if query_set == {} {
        return
    }
    device_impl := vk_device_get_impl(query_set.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(VK_Query_Set_Handle, query_set.handle),
    )
    if impl != nil {
        // Remember the destroyed set so validation refuses pending command
        // buffers, and count only the first destroy of this handle.
        sync.guard(&device_impl.trackers_mtx)
        if _, already_destroyed := device_impl.destroyed_query_sets[query_set];
           !already_destroyed {
            device_impl.destroyed_query_sets[query_set] = true
            intr.atomic_add(&device_impl.destroyed_resources, 1)
        }
    }
    // Destroying the public object also drops the caller's reference.
    vk_query_set_release(query_set, loc)
}

/*
Returns the number of query slots the set exposes.

This is the WebGPU count, so a zero-count set reports zero even though the
Vulkan pool behind it has one hidden unused slot.
*/
vk_query_set_get_count :: proc(query_set: Query_Set, loc := #caller_location) -> u32 {
    // Read the public count from the live backend entry.
    return vk_query_set_get_impl(query_set, loc).count
}

/*
Returns the kind of query stored in the set.
*/
vk_query_set_get_type :: proc(query_set: Query_Set, loc := #caller_location) -> Query_Type {
    // The shared base carries the validated query type.
    return vk_query_set_get_impl(query_set, loc).type
}

/*
Returns the set's current debug label.

The label lives in the device label store keyed by the table handle, so the
returned string is borrowed and stays valid until the next
`vk_query_set_set_label` or until the set is released.
*/
vk_query_set_get_label :: proc(query_set: Query_Set, loc := #caller_location) -> string {
    impl := vk_query_set_get_impl(query_set, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Read the borrowed label stored for this query-set table handle.
    return vk_label_get(&device_impl.labels, .Query_Set, pack_handle(impl.handle))
}

/*
Replaces the set's debug label.

The label store clones the new text, and the same string is mirrored onto the
Vulkan query pool through debug utils when available.
*/
vk_query_set_set_label :: proc(query_set: Query_Set, label: string, loc := #caller_location) {
    impl := vk_query_set_get_impl(query_set, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Update the host-side label store, then name the Vulkan query pool.
    vk_label_set(&device_impl.labels, .Query_Set, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .QUERY_POOL, impl.vk_query_pool, label, loc)
}

/*
Increments the query set's shared reference count.
*/
vk_query_set_add_ref :: proc(query_set: Query_Set, loc := #caller_location) {
    impl := vk_query_set_get_impl(query_set, loc)
    // The embedded reference count keeps the handle-table entry alive.
    add_ref(impl, loc)
}

/*
Drops one reference and tears the query set down at zero.

When the last reference goes away the Vulkan pool is parked on the deferred
queue so in-flight work can finish using it. The slot tracker, tracker index,
label and handle-table entry are released immediately. A zero or already
released handle is ignored, which makes a duplicate release safe.
*/
vk_query_set_release :: proc(query_set: Query_Set, loc := #caller_location) {
    // A zero handle names no live query set.
    if query_set == {} {
        return
    }
    device_impl := vk_device_get_impl(query_set.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(VK_Query_Set_Handle, query_set.handle),
    )
    // A released or unknown handle has no entry left to drop.
    if impl == nil {
        return
    }
    if release_ref(impl) {
        // Park the query pool on the deferred queue before dropping bookkeeping.
        resource: VK_Deferred_Resource = VK_Deferred_Query_Set {
            pool = impl.vk_query_pool,
        }
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)

        // Remove the label and retire the tracker state with the handle entry.
        vk_label_remove(&device_impl.labels, .Query_Set, pack_handle(impl.handle))
        memory_init_tracker_free(&impl.slots)
        shared_tracker_index_allocator_free(
            &device_impl.tracker_indices.query_sets,
            impl.tracker_index,
        )
        remove_handle_impl(&device_impl.query_sets, impl.handle)
    }
}

// -----------------------------------------------------------------------------
// Recording
// -----------------------------------------------------------------------------

/*
Validates a query set and slot named by a pass query.

Pipeline-statistics begin calls use this before emitting Vulkan commands. The
set must be present, belong to `device`, resolve to a live entry on that device,
have `expected_type`, and `query_index` must be below its public count.

Inputs:

- `device`: Device recording the pass query.
- `device_impl`: Vulkan implementation for `device`.
- `query_set`: Query set handle named by the caller.
- `expected_type`: Query kind the pass operation requires.
- `query_index`: Slot index to validate against the set count.
- `loc`: Caller location reported when validation fails.

Returns:

- `true` when the set and slot are valid, or `false` after reporting an error.
*/
vk_query_set_validate_for_pass :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    query_set: Query_Set,
    expected_type: Query_Type,
    query_index: u32,
    loc := #caller_location,
) -> bool {
    // A missing handle cannot be looked up.
    if query_set == {} {
        gpu_report_validation_error(device, "pass query requires a query set", loc)
        return false
    }
    // Check the handle's device field before probing this device's table.
    if query_set.device != device {
        gpu_report_validation_error(device, "query set belongs to another device", loc)
        return false
    }
    // Probe once without panicking on stale or recycled handles.
    set_impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(VK_Query_Set_Handle, query_set.handle),
    )
    if set_impl == nil || set_impl.device != device {
        gpu_report_validation_error(device, "query set is not a live set", loc)
        return false
    }
    // The pass operation only accepts its own query kind.
    if set_impl.type != expected_type {
        gpu_report_validation_error(device, "query set has the wrong type for the pass", loc)
        return false
    }
    // Zero-count sets reject every slot here.
    if query_index >= set_impl.count {
        gpu_report_validation_error(device, "query index is out of bounds", loc)
        return false
    }
    return true
}

/*
Validates a timestamp write issued through a pass or encoder.

The set must be present, belong to `device`, resolve to a live set, have type
`Timestamp`, and `query_index` must be in range. Feature checks stay with the
callers because encoder and pass writes require different timestamp features.

Inputs:

- `device`: Device recording the timestamp write.
- `device_impl`: Vulkan implementation for `device`.
- `query_set`: Timestamp query set named by the caller.
- `query_index`: Slot index to validate against the set count.
- `loc`: Caller location reported when validation fails.

Returns:

- `true` when the set and slot are valid, or `false` after reporting an error.
*/
vk_timestamp_write_validate :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) -> bool {
    // A missing handle cannot be looked up.
    if query_set == {} {
        gpu_report_validation_error(device, "timestamp write requires a query set", loc)
        return false
    }
    // Check the handle's device field before probing this device's table.
    if query_set.device != device {
        gpu_report_validation_error(device, "timestamp query set belongs to another device", loc)
        return false
    }
    // Probe once without panicking on stale or recycled handles.
    set_impl := dhm_get_if_valid(
        &device_impl.query_sets,
        unpack_handle(VK_Query_Set_Handle, query_set.handle),
    )
    if set_impl == nil || set_impl.device != device {
        gpu_report_validation_error(device, "timestamp query set is not a live set", loc)
        return false
    }
    // Timestamps require a timestamp-typed set, not just any live pool.
    if set_impl.type != .Timestamp {
        gpu_report_validation_error(device, "timestamp writes require a timestamp query set", loc)
        return false
    }
    if query_index >= set_impl.count {
        gpu_report_validation_error(device, "timestamp write index is out of bounds", loc)
        return false
    }
    return true
}

/*
Records a timestamp without resetting its slot.

Used inside a render pass, where `vkCmdResetQueryPool` is illegal: the pass
resets its timestamp slots in the pre-pass transit buffer instead. The write is
also recorded in the command-buffer tracker so a later resolve copies the result
instead of zero-filling the slot. An undefined slot sentinel is ignored.

Inputs:

- `device_impl`: Vulkan implementation recording the command.
- `cmdbuf`: Command buffer receiving the timestamp command.
- `query_set`: Timestamp query set to write.
- `query_index`: Slot to write; `QUERY_SET_INDEX_UNDEFINED` means skip.
- `stage`: Pipeline stage at which the timestamp is captured.
- `loc`: Caller location forwarded to handle lookup.
*/
vk_record_write_timestamp_only :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    query_set: Query_Set,
    query_index: u32,
    stage: vk.PipelineStageFlags = {.BOTTOM_OF_PIPE},
    loc := #caller_location,
) {
    // The undefined index sentinel means the pass descriptor skipped this
    // timestamp write, so do not emit a Vulkan command for it.
    if query_set == {} || query_index == QUERY_SET_INDEX_UNDEFINED {
        return
    }
    set_impl := vk_query_set_get_impl(query_set, loc)

    // Emit the timestamp without resetting the pool slot inside the pass.
    device_impl.fp.CmdWriteTimestamp(
        cmdbuf.current_cmdbuf,
        stage,
        set_impl.vk_query_pool,
        query_index,
    )

    // Track both the set and the written slot for validation and resolve.
    query_set_tracker_insert_single(&cmdbuf.tracker.query_sets, set_impl.tracker_index, query_set)
    tracker_record_query_write(&cmdbuf.tracker, query_set, query_index)
}

/*
Records a timestamp and counts it as a write.

Resets the slot immediately before writing it outside any pass, because
`vkCmdResetQueryPool` is illegal inside a render pass. The beginning stamp goes
into the transit buffer and the ending stamp after `vkCmdEndRenderPass`; resetting
a run ahead of a pass would wipe earlier writes. Descriptor timestamp writes use
`QUERY_SET_INDEX_UNDEFINED` to skip a stamp, which this helper ignores entirely.

Inputs:

- `device_impl`: Vulkan implementation recording the commands.
- `cmdbuf`: Command buffer receiving the reset and timestamp commands.
- `query_set`: Timestamp query set to write.
- `query_index`: Slot to reset and write; `QUERY_SET_INDEX_UNDEFINED` means skip.
- `stage`: Pipeline stage at which the timestamp is captured.
- `loc`: Caller location forwarded to handle lookup.
*/
vk_record_write_timestamp :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    query_set: Query_Set,
    query_index: u32,
    stage: vk.PipelineStageFlags = {.BOTTOM_OF_PIPE},
    loc := #caller_location,
) {
    // Descriptor timestamp writes leave a slot undefined to skip that stamp;
    // never reset or write an out-of-range sentinel index.
    if query_set == {} || query_index == QUERY_SET_INDEX_UNDEFINED {
        return
    }
    set_impl := vk_query_set_get_impl(query_set, loc)

    // Reset the single slot before writing it so stale results cannot survive.
    device_impl.fp.CmdResetQueryPool(cmdbuf.current_cmdbuf, set_impl.vk_query_pool, query_index, 1)
    vk_record_write_timestamp_only(device_impl, cmdbuf, query_set, query_index, stage, loc)
}

/*
Begins an occlusion or pipeline-statistics query in `cmdbuf`.

The query is ended later with `vk_record_end_query`. Both query types share the
same Vulkan command; the pool type selected at creation decides what is
measured. The flags argument stays empty, which is required for occlusion and
pipeline-statistics queries.

Inputs:

- `device_impl`: Vulkan implementation recording the command.
- `cmdbuf`: Command buffer receiving the begin command.
- `query_set`: Query set owning the slot.
- `query_index`: Slot to begin.
- `loc`: Caller location forwarded to handle lookup.
*/
vk_record_begin_query :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    set_impl := vk_query_set_get_impl(query_set, loc)
    // Start the query without occlusion-precise flag semantics.
    device_impl.fp.CmdBeginQuery(cmdbuf.current_cmdbuf, set_impl.vk_query_pool, query_index, {})
}

/*
Ends the open query and records its result as written.

The tracker entry keeps the set visible to command-buffer validation, while the
write record tells a later resolve in the same command buffer that the slot has
a result to copy.

Inputs:

- `device_impl`: Vulkan implementation recording the command.
- `cmdbuf`: Command buffer receiving the end command.
- `query_set`: Query set owning the slot.
- `query_index`: Slot to end.
- `loc`: Caller location forwarded to handle lookup.
*/
vk_record_end_query :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    set_impl := vk_query_set_get_impl(query_set, loc)
    device_impl.fp.CmdEndQuery(cmdbuf.current_cmdbuf, set_impl.vk_query_pool, query_index)

    // Track the set and count this slot as written.
    query_set_tracker_insert_single(&cmdbuf.tracker.query_sets, set_impl.tracker_index, query_set)
    tracker_record_query_write(&cmdbuf.tracker, query_set, query_index)
}

/*
Appends a query slot to a pass's use list unless it is already present.

Returns `true` when a new use was appended and `false` for duplicates, an empty
set, or `QUERY_SET_INDEX_UNDEFINED`. A pass only has to reset a slot once, so
deduplicating here keeps the reset list small. Duplicate lookup uses
`core:slice.contains`.

Inputs:

- `uses`: Dynamic list collecting the pass's query uses.
- `query_set`: Query set named by the pass command.
- `index`: Query slot named by the pass command.

Returns:

- `true` when `uses` gained an entry.
*/
vk_query_use_append :: proc(
    uses: ^[dynamic]Query_Set_Write,
    query_set: Query_Set,
    index: u32,
) -> bool {
    // A null set or undefined slot names no query to reset.
    if query_set == {} || index == QUERY_SET_INDEX_UNDEFINED {
        return false
    }
    entry := Query_Set_Write {
        query_set = query_set,
        index     = index,
    }
    // Skip slots the pass already named.
    if slice.contains(uses^[:], entry) {
        return false
    }
    append(uses, entry)
    return true
}

/*
Encodes the query-pool resets a pass needs before it begins.

Sorts `uses` in place by set handle and slot index, then emits one
`vkCmdResetQueryPool` per contiguous run of slots. Callers only keep these lists
for resetting, so sorting in place stays allocation-free and has no fixed-size
cap. Render passes need this because resets are illegal inside a Vulkan render
pass; compute passes submit the reset buffer before the pass too.

Inputs:

- `device_impl`: Vulkan implementation recording the commands.
- `vk_cmdbuf`: Command buffer receiving the reset commands.
- `uses`: Query slots the pass touches; reordered in place.
- `loc`: Caller location forwarded to handle lookup.
*/
vk_encode_query_resets :: proc(
    device_impl: ^VK_Device_Impl,
    vk_cmdbuf: vk.CommandBuffer,
    uses: []Query_Set_Write,
    loc := #caller_location,
) {
    if len(uses) == 0 {
        return
    }

    // Sort in place by (set, index) so every reset run is found by a single
    // linear scan. Callers only keep these lists for resetting, so mutating
    // them here keeps the path allocation-free with no fixed-size cap.
    slice.sort_by(uses, proc(a, b: Query_Set_Write) -> bool {
        if a.query_set.handle != b.query_set.handle {
            return a.query_set.handle < b.query_set.handle
        }
        return a.index < b.index
    })

    // Walk each contiguous run of adjacent slots and reset it in one command.
    i := 0
    for i < len(uses) {
        set := uses[i].query_set
        first := uses[i].index
        run := u32(1)
        i += 1
        for i < len(uses) && uses[i].query_set == set && uses[i].index == first + run {
            run += 1
            i += 1
        }

        // Ignore an undefined sentinel even if a caller put one in the list.
        if set == {} || first == QUERY_SET_INDEX_UNDEFINED {
            continue
        }
        set_impl := vk_query_set_get_impl(set, loc)
        device_impl.fp.CmdResetQueryPool(vk_cmdbuf, set_impl.vk_query_pool, first, run)
    }
}

/*
Copies a run of queries into `cmd.destination`, zero-filling unwritten slots.

The requested slots are split into contiguous runs of available and unavailable
results. A slot is available when an earlier submission wrote it, tracked in the
set's slot tracker, or when this command buffer already wrote it. Available runs
use `vkCmdCopyQueryPoolResults` with 64-bit results and the wait flag; unavailable
runs are filled with zeros by `vkCmdFillBuffer`, matching WebGPU's zero default
for queries no command wrote.

Inputs:

- `device_impl`: Vulkan implementation recording the commands.
- `cmdbuf`: Command buffer receiving resolve and fill commands.
- `cmd`: Resolve command naming the set, range, destination and offset.
- `loc`: Caller location forwarded to handle lookups.
*/
vk_record_resolve_query_set :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    cmd: Resolve_Query_Set_Cmd,
    loc := #caller_location,
) {
    set_impl := vk_query_set_get_impl(cmd.query_set, loc)
    buffer_impl := vk_buffer_get_impl(cmd.destination, loc)

    // Stride is bytes per query result row in the destination buffer.
    stride := u64(set_impl.results_per_query) * VK_QUERY_RESULT_SIZE
    if cmd.query_count == 0 || stride == 0 {
        return
    }

    // Keep the set visible to command-buffer validation for this resolve.
    query_set_tracker_insert_single(
        &cmdbuf.tracker.query_sets,
        set_impl.tracker_index,
        cmd.query_set,
    )

    // Split the requested range into written and unwritten runs.
    end := cmd.start_query + cmd.query_count
    first := cmd.start_query
    for first < end {
        initialized :=
            memory_init_tracker_is_initialized(&set_impl.slots, first, first + 1) ||
            tracker_query_written(&cmdbuf.tracker, cmd.query_set, first)

        run_end := first + 1
        for run_end < end {
            next :=
                memory_init_tracker_is_initialized(&set_impl.slots, run_end, run_end + 1) ||
                tracker_query_written(&cmdbuf.tracker, cmd.query_set, run_end)
            if next != initialized {
                break
            }
            run_end += 1
        }

        // Destination offset advances by one stride per query in the run.
        offset := cmd.destination_offset + u64(first - cmd.start_query) * stride
        if initialized {
            device_impl.fp.CmdCopyQueryPoolResults(
                cmdbuf.current_cmdbuf,
                set_impl.vk_query_pool,
                first,
                run_end - first,
                buffer_impl.vk_buffer,
                vk.DeviceSize(offset),
                vk.DeviceSize(stride),
                {._64, .WAIT},
            )
        } else {
            // Unwritten results resolve to zeros instead of leaking pool memory.
            device_impl.fp.CmdFillBuffer(
                cmdbuf.current_cmdbuf,
                buffer_impl.vk_buffer,
                vk.DeviceSize(offset),
                vk.DeviceSize(u64(run_end - first) * stride),
                0,
            )
        }

        first = run_end
    }
}

/*
Marks query slots written by `cmdbuf` as initialized at submit.

Runs in submission order once the command buffer is queued, so later
submissions resolving the same slots see them as having results.
*/
vk_commit_query_writes :: proc(cmdbuf: ^VK_Command_Buffer_Impl, loc := #caller_location) {
    for write in cmdbuf.tracker.query_set_writes {
        set_impl := vk_query_set_get_impl(write.query_set, loc)
        // Mark the single slot permanently available for later resolves.
        memory_init_tracker_mark(&set_impl.slots, write.index, write.index + 1, true)
    }
}

// -----------------------------------------------------------------------------
// Conversions
// -----------------------------------------------------------------------------

/*
Maps a public `Query_Type` to the matching `vk.QueryType`.

Every public query type has a Vulkan equivalent. Unknown cast values fall back
to occlusion here; creation rejects unknown types before this converter runs.
*/
vk_query_type :: proc(query_type: Query_Type) -> vk.QueryType {
    switch query_type {
    case .Occlusion:
        return .OCCLUSION
    case .Timestamp:
        return .TIMESTAMP
    case .Pipeline_Statistics:
        return .PIPELINE_STATISTICS
    case .Acceleration_Structure_Compacted_Size:
        return .ACCELERATION_STRUCTURE_COMPACTED_SIZE_KHR
    }
    // Keep the fallback deterministic for callers that skip create validation.
    return .OCCLUSION
}

/*
Converts a list of selected pipeline statistics into Vulkan flag bits.

Vulkan expects a bitmask rather than the public enum list; each entry turns on
its matching statistic bit so pool queries record the requested counters.

Inputs:

- `statistics`: Public pipeline-statistics names to enable.

Returns:

- The Vulkan bitmask for the named statistics.
*/
vk_query_pipeline_statistics :: proc(
    statistics: []Pipeline_Statistics_Types,
) -> vk.QueryPipelineStatisticFlags {
    flags: vk.QueryPipelineStatisticFlags
    for statistic in statistics {
        // Map each public statistic name to its Vulkan flag bit.
        switch statistic {
        case .Vertex_Shader_Invocations:
            flags |= {.VERTEX_SHADER_INVOCATIONS}
        case .Clipper_Invocations:
            flags |= {.CLIPPING_INVOCATIONS}
        case .Clipper_Primitives_Out:
            flags |= {.CLIPPING_PRIMITIVES}
        case .Fragment_Shader_Invocations:
            flags |= {.FRAGMENT_SHADER_INVOCATIONS}
        case .Compute_Shader_Invocations:
            flags |= {.COMPUTE_SHADER_INVOCATIONS}
        }
    }
    return flags
}
