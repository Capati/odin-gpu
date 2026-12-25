#+build windows
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import hm "core:container/handle_map"
import "core:log"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"
import "core:time"

// Vendor
import "vendor:directx/d3d11"

D3D11_Queue_Handle :: distinct hm.Handle64

D3D11_DHM_Queues :: DHM_Resource(D3D11_Queue_Impl, D3D11_Queue_Handle)

D3D11_Queue_Impl :: struct {
    using base: _Queue_Impl,
    handle:     D3D11_Queue_Handle,
    label:      string,
}

D3D11_Pending_Sync :: struct {
    value: u64,
    query: ^d3d11.IQuery,
    event: win32.HANDLE,
}

D3D11_Fence_Wait_Event :: struct {
    value: u64,
    event: win32.HANDLE,
}

D3D11_Pending_Query_Resolve :: struct {
    value:              u64,
    kind:               Query_Type,
    destination:        Buffer,
    destination_offset: u64,
    queries:            []^d3d11.IQuery,
    statistics_types:   []Pipeline_Statistics_Types,
}

D3D11_Deferred_Com :: struct {
    value:  u64,
    object: rawptr,
}

D3D11_Work_Done_Entry :: struct {
    value:     u64,
    future_id: u64,
}

D3D11_Pending_Buffer_Copy :: struct {
    src:         Buffer,
    src_offset:  u64,
    dst:         Buffer,
    dst_offset:  u64,
    size:        u64,
    destroy_src: bool,
    // When non-nil this entry is a deferred `queue_write_buffer_raw` host
    // write; `src`/`src_offset`/`destroy_src` are unused and `data` is owned.
    write_data:  []u8,
}

D3D11_Pending_Texture_Write :: struct {
    dst:    Texel_Copy_Texture_Info,
    data:   []u8,
    layout: Texel_Copy_Buffer_Layout,
    size:   Extent_3D,
}

D3D11_QUEUE_HOST_UPLOAD_POOL_MAX_BYTES   :: 8 * 1024 * 1024
D3D11_QUEUE_HOST_UPLOAD_POOL_MAX_ENTRIES :: 8

D3D11_Queue_State :: struct {
    mutex:                  sync.Mutex,
    // Serializes submissions so serial values and fence/monitored signals stay
    // ordered even when submits race on different threads.
    submit_mtx:             sync.Mutex,
    allocator:              runtime.Allocator,
    next_value:             u64,
    last_issued:            u64,
    completed_value:        u64,
    sync_mode:              D3D11_Sync_Mode,
    fence:                  ^D3D11_IFence,
    fence_wait_events:      [dynamic]D3D11_Fence_Wait_Event,
    pending:                [dynamic]D3D11_Pending_Sync,
    query_pool:             [dynamic]^d3d11.IQuery,
    flush_event_pool:       [dynamic]win32.HANDLE,
    deferred:               [dynamic]D3D11_Deferred_Com,
    deferred_head:          int,
    query_resolves:         [dynamic]D3D11_Pending_Query_Resolve,
    query_resolve_head:     int,
    work_done:              [dynamic]D3D11_Work_Done_Entry,
    pending_copies:         [dynamic]D3D11_Pending_Buffer_Copy,
    pending_texture_writes: [dynamic]D3D11_Pending_Texture_Write,
    // Reusable host-owned slices for deferred queue_write_buffer_raw uploads.
    host_upload_pool:       [dynamic][]u8,
    host_upload_pool_bytes: int,
}

@(private = "file")
d3d11_queue_init_fence :: proc(
    state: ^D3D11_Queue_State,
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> bool {
    // Create the fence with the shared flag for monitored fence creation.
    flags := D3D11_FENCE_FLAGS{.SHARED}
    fence: ^D3D11_IFence
    hr := impl.d3d_device5->CreateFence(0, flags, D3D11_IFence_UUID, cast(^rawptr)&fence)
    if win32.FAILED(hr) || fence == nil {
        return false
    }
    state.fence = fence
    return true
}

d3d11_queue_state_init :: proc(
    state: ^D3D11_Queue_State,
    device_impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) {
    state.allocator = device_impl.allocator
    state.next_value = 0
    state.last_issued = 0
    state.completed_value = 0
    state.deferred_head = 0
    state.query_resolve_head = 0
    state.sync_mode = .Event_Query
    state.pending = make([dynamic]D3D11_Pending_Sync, 0, 4, state.allocator)
    state.query_pool = make([dynamic]^d3d11.IQuery, 0, 4, state.allocator)
    state.flush_event_pool = make([dynamic]win32.HANDLE, 0, 4, state.allocator)
    state.deferred = make([dynamic]D3D11_Deferred_Com, 0, 16, state.allocator)
    state.query_resolves = make([dynamic]D3D11_Pending_Query_Resolve, 0, 4, state.allocator)
    state.work_done = make([dynamic]D3D11_Work_Done_Entry, 0, 4, state.allocator)
    state.pending_copies = make([dynamic]D3D11_Pending_Buffer_Copy, 0, 16, state.allocator)
    state.host_upload_pool = make([dynamic][]u8, 0, 4, state.allocator)
    state.pending_texture_writes = make(
        [dynamic]D3D11_Pending_Texture_Write,
        0,
        8,
        state.allocator,
    )
    state.fence_wait_events = make([dynamic]D3D11_Fence_Wait_Event, 0, 4, state.allocator)

    if device_impl.paths.sync_mode == .Monitored_Fence &&
       device_impl.d3d_device5 != nil &&
       device_impl.d3d_context4 != nil {
        state.sync_mode = .Monitored_Fence
        if !d3d11_queue_init_fence(state, device_impl, loc) {
            log.warnf("D3D11: failed to create monitored fence; falling back to D3D11_QUERY_EVENT")
            state.sync_mode = .Event_Query
            device_impl.paths.sync_mode = .Event_Query
        }
    } else if device_impl.paths.sync_mode == .System_Event && device_impl.d3d_context3 != nil {
        state.sync_mode = .System_Event
    } else {
        device_impl.paths.sync_mode = .Event_Query
    }
}

d3d11_com_release :: proc(object: rawptr) {
    if object != nil {
        (cast(^d3d11.IUnknown)object)->Release()
    }
}

@(private = "file")
d3d11_queue_retire_deferred_locked :: proc(impl: ^D3D11_Device_Impl) {
    state := &impl.queue_state
    for state.deferred_head < len(state.deferred) {
        item := state.deferred[state.deferred_head]
        if item.value > state.completed_value {
            break
        }
        state.deferred_head += 1
        d3d11_com_release(item.object)
    }
    if state.deferred_head == len(state.deferred) {
        clear(&state.deferred)
        state.deferred_head = 0
    } else if state.deferred_head >= 64 && state.deferred_head * 2 >= len(state.deferred) {
        remaining := len(state.deferred) - state.deferred_head
        copy(state.deferred[:remaining], state.deferred[state.deferred_head:])
        resize(&state.deferred, remaining)
        state.deferred_head = 0
    }
}

@(private = "file")
d3d11_queue_acquire_event_query :: proc(
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> ^d3d11.IQuery {
    state := &impl.queue_state
    if len(state.query_pool) > 0 {
        return pop(&state.query_pool)
    }
    desc := d3d11.QUERY_DESC {
        Query     = .EVENT,
        MiscFlags = {},
    }
    query: ^d3d11.IQuery
    d3d_check(impl.d3d_device->CreateQuery(&desc, &query), "D3D11: CreateQuery(EVENT) failed", loc)
    return query
}

// Acquires a Win32 event from the queue pool (or creates one) for the
// Flush1/System_Event sync path. Caller holds `queue_state.mutex`.
@(private = "file")
d3d11_queue_acquire_flush_event_locked :: proc(state: ^D3D11_Queue_State) -> win32.HANDLE {
    if len(state.flush_event_pool) > 0 {
        event := pop(&state.flush_event_pool)
        if event != nil {
            win32.ResetEvent(event)
            return event
        }
    }
    // Manual-reset so poll and waiters can both observe the signal; the event
    // is reset when recycled by the next submission.
    return win32.CreateEventW(nil, true, false, nil)
}

@(private = "file")
d3d11_async_getdata_donotflush :: #force_inline proc "contextless" () -> u32 {
    return u32(1) << u32(d3d11.ASYNC_GETDATA_FLAG.DONOTFLUSH)
}

@(private = "file")
d3d11_queue_recycle_wait_events_locked :: proc(state: ^D3D11_Queue_State) {
    write := 0
    for entry in state.fence_wait_events {
        if entry.value <= state.completed_value {
            if entry.event != nil {
                win32.CloseHandle(entry.event)
            }
        } else {
            state.fence_wait_events[write] = entry
            write += 1
        }
    }
    resize(&state.fence_wait_events, write)
}

// Advances the completed queue value: monitored fence via GetCompletedValue
// (D3D11.3/11.4), per-submit Flush1 Win32 events (System_Event), or the oldest
// pending event query fallback. Marks work-done futures ready, resolves query
// data and retires deferred objects. Caller must hold `queue_state.mutex`.
@(private = "file")
d3d11_queue_poll_locked :: proc(
    impl: ^D3D11_Device_Impl,
    completed_query_resolves: ^[dynamic]D3D11_Pending_Query_Resolve,
    loc := #caller_location,
) {
    state := &impl.queue_state
    if impl.device_removed_event != nil &&
       impl.device_removed_registered &&
       win32.WaitForSingleObject(impl.device_removed_event, 0) == win32.WAIT_OBJECT_0 {
        d3d11_device_note_lost(
            Device(impl),
            .Unknown,
            "D3D11: device removed (RegisterDeviceRemovedEvent)",
            loc,
        )
        if state.last_issued > state.completed_value {
            state.completed_value = state.last_issued
        }
    }
    if state.sync_mode == .Monitored_Fence {
        if state.fence != nil {
            completed := u64(state.fence->GetCompletedValue())
            if completed == max(u64) {
                // IFence::GetCompletedValue returns UINT64_MAX when the device
                // was removed.
                d3d11_device_note_lost(
                    Device(impl),
                    .Unknown,
                    "D3D11: device removed (fence reported lost)",
                    loc,
                )
                // Consume outstanding work so waiters/futures do not stall.
                if state.last_issued > state.completed_value {
                    state.completed_value = state.last_issued
                }
            } else if completed > state.completed_value {
                state.completed_value = min(completed, state.last_issued)
            }
        }
        d3d11_queue_recycle_wait_events_locked(state)
    } else {
        for len(state.pending) > 0 {
            front := state.pending[0]
            done := false
            failed := false
            if front.event != nil {
                res := win32.WaitForSingleObject(front.event, 0)
                if res == win32.WAIT_OBJECT_0 {
                    done = true
                } else if res == win32.WAIT_FAILED {
                    failed = true
                } else {
                    break
                }
            } else if front.query != nil {
                data: win32.BOOL
                hr: win32.HRESULT
                {
                    sync.guard(&impl.context_mtx)
                    hr = impl.d3d_context->GetData(
                        front.query,
                        &data,
                        u32(size_of(win32.BOOL)),
                        d3d11_async_getdata_donotflush(),
                    )
                }
                if hr == win32.S_FALSE {
                    break
                }
                if win32.SUCCEEDED(hr) && bool(data) {
                    done = true
                } else {
                    failed = true
                }
            } else {
                done = true
            }

            if done {
                state.completed_value = front.value
                ordered_remove(&state.pending, 0)
                if front.event != nil {
                    append(&state.flush_event_pool, front.event)
                } else if front.query != nil {
                    append(&state.query_pool, front.query)
                }
            } else {
                // Failed event/query (device lost or similar): treat the
                // submission as consumed so the queue does not stall forever.
                state.completed_value = front.value
                ordered_remove(&state.pending, 0)
                if front.event != nil {
                    win32.CloseHandle(front.event)
                } else if front.query != nil {
                    front.query->Release()
                }
                if failed {
                    d3d11_device_note_lost(Device(impl), .Unknown, "D3D11 submission failed", loc)
                }
                break
            }
        }
    }

    // Resolve work-done futures whose submission has completed.
    if len(state.work_done) > 0 {
        instance_impl := d3d11_device_instance_impl(impl, loc)
        write := 0
        entries := state.work_done[:]
        for entry in entries {
            if entry.value > state.completed_value {
                entries[write] = entry
                write += 1
                continue
            }
            if sync.guard(&instance_impl.future_mtx) {
                if pending, ok := instance_impl.pending_futures[entry.future_id]; ok {
                    pending.ready = true
                    instance_impl.pending_futures[entry.future_id] = pending
                }
            }
            sync.cond_broadcast(&instance_impl.future_cond)
        }
        resize(&state.work_done, write)
    }

    d3d11_queue_retire_deferred_locked(impl)
    for state.query_resolve_head < len(state.query_resolves) {
        entry := state.query_resolves[state.query_resolve_head]
        if entry.value > state.completed_value {
            break
        }
        state.query_resolve_head += 1
        append(completed_query_resolves, entry)
    }
    if state.query_resolve_head == len(state.query_resolves) {
        clear(&state.query_resolves)
        state.query_resolve_head = 0
    } else if state.query_resolve_head >= 64 &&
       state.query_resolve_head * 2 >= len(state.query_resolves) {
        remaining := len(state.query_resolves) - state.query_resolve_head
        copy(state.query_resolves[:remaining], state.query_resolves[state.query_resolve_head:])
        resize(&state.query_resolves, remaining)
        state.query_resolve_head = 0
    }
}

@(private = "file")
d3d11_pipeline_statistic_value :: proc(
    data: ^d3d11.QUERY_DATA_PIPELINE_STATISTICS,
    statistic: Pipeline_Statistics_Types,
) -> u64 {
    switch statistic {
    case .Vertex_Shader_Invocations:
        return data.VSInvocations
    case .Clipper_Invocations:
        return data.CInvocations
    case .Clipper_Primitives_Out:
        return data.CPrimitives
    case .Fragment_Shader_Invocations:
        return data.PSInvocations
    case .Compute_Shader_Invocations:
        return data.CSInvocations
    }
    return 0
}

@(private = "file")
d3d11_queue_process_query_resolves :: proc(
    impl: ^D3D11_Device_Impl,
    resolves: []D3D11_Pending_Query_Resolve,
    loc := #caller_location,
) {
    for entry in resolves {
        buf_impl := dhm_get_if_valid(
            &impl.buffers,
            unpack_handle(D3D11_Buffer_Handle, entry.destination.handle),
        )
        if buf_impl != nil && !buf_impl.destroyed && len(entry.queries) > 0 {
            // Query results can only be read back through GetData once the
            // submission's event query completed. Write the resolved rows
            // straight into the destination storage instead of bouncing them
            // through a staging copy.
            switch entry.kind {
            case .Timestamp:
                values := make([]u64, len(entry.queries), impl.allocator)
                sync.guard(&impl.context_mtx)
                for query, i in entry.queries {
                    value: u64
                    if query != nil {
                        if impl.d3d_context->GetData(query, &value, size_of(u64), 0) !=
                           win32.S_OK {
                            value = 0
                        }
                    }
                    values[i] = value
                }
                data := (cast([^]u8)raw_data(values))[:len(values) * 8]
                d3d11_buffer_write_host_bytes_locked(buf_impl, entry.destination_offset, data, loc)
                delete(values, impl.allocator)
            case .Pipeline_Statistics:
                results_per_query := len(entry.statistics_types)
                if results_per_query > 0 {
                    values := make([]u64, len(entry.queries) * results_per_query, impl.allocator)
                    sync.guard(&impl.context_mtx)
                    for query, query_index in entry.queries {
                        data: d3d11.QUERY_DATA_PIPELINE_STATISTICS
                        have_data := false
                        if query != nil {
                            have_data =
                                impl.d3d_context->GetData(query, &data, size_of(data), 0) ==
                                win32.S_OK
                        }
                        for statistic, statistic_index in entry.statistics_types {
                            value: u64
                            if have_data {
                                value = d3d11_pipeline_statistic_value(&data, statistic)
                            }
                            values[query_index * results_per_query + statistic_index] = value
                        }
                    }
                    bytes := (cast([^]u8)raw_data(values))[:len(values) * 8]
                    d3d11_buffer_write_host_bytes_locked(
                        buf_impl,
                        entry.destination_offset,
                        bytes,
                        loc,
                    )
                    delete(values, impl.allocator)
                }
            case .Occlusion:
            case .Acceleration_Structure_Compacted_Size:
            }
        }
        for query in entry.queries {
            if query != nil {
                query->Release()
            }
        }
        if entry.statistics_types != nil {
            delete(entry.statistics_types, impl.allocator)
        }
        delete(entry.queries, impl.allocator)
        d3d11_buffer_release(entry.destination, loc)
    }
}

d3d11_queue_poll_once :: proc(impl: ^D3D11_Device_Impl, loc := #caller_location) {
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    completed: [dynamic]D3D11_Pending_Query_Resolve
    completed.allocator = ta
    {
        sync.guard(&impl.queue_state.mutex)
        d3d11_queue_poll_locked(impl, &completed, loc)
    }
    if len(completed) > 0 {
        d3d11_queue_process_query_resolves(impl, completed[:], loc)
    }
}

d3d11_queue_poll :: proc(
    impl: ^D3D11_Device_Impl,
    wait: bool,
    target: u64,
    loc := #caller_location,
) {
    if wait {
        target_value := target
        if target_value == 0 {
            sync.guard(&impl.queue_state.mutex)
            target_value = impl.queue_state.last_issued
        }
        if target_value == 0 {
            d3d11_queue_poll_once(impl, loc)
            return
        }
        _ = d3d11_queue_wait_value(impl, target_value, max(u64), loc)
        return
    }
    d3d11_queue_poll_once(impl, loc)
}

d3d11_queue_wait_value :: proc(
    impl: ^D3D11_Device_Impl,
    target: u64,
    timeout_ns: u64,
    loc := #caller_location,
) -> bool {
    if target == 0 {
        return true
    }
    start := time.tick_now()
    wait_event: win32.HANDLE = nil

    for {
        d3d11_queue_poll_once(impl)

        mode: D3D11_Sync_Mode
        {
            sync.guard(&impl.queue_state.mutex)
            if impl.queue_state.completed_value >= target {
                return true
            }
            mode = impl.queue_state.sync_mode
        }
        if timeout_ns == 0 {
            return false
        }

        wait_ms: u32 = 50
        if timeout_ns != max(u64) {
            elapsed := u64(time.tick_since(start))
            if elapsed >= timeout_ns {
                return false
            }
            remaining_ns := timeout_ns - elapsed
            remaining_ms := (remaining_ns + 999_999) / 1_000_000
            if remaining_ms == 0 {
                remaining_ms = 1
            }
            wait_ms = u32(min(remaining_ms, u64(50)))
        }

        if mode == .Monitored_Fence && wait_event == nil {
            // Register a completion event once. It stays in the queue state until
            // the fence reaches `target` so the fence never references a closed
            // handle; timed-out waits are closed on later completion/uninit.
            state := &impl.queue_state
            sync.guard(&state.mutex)
            if state.completed_value >= target {
                return true
            }
            if state.fence != nil {
                event := win32.CreateEventW(nil, false, false, nil)
                if event != nil {
                    if win32.SUCCEEDED(state.fence->SetEventOnCompletion(u64(target), event)) {
                        append(
                            &state.fence_wait_events,
                            D3D11_Fence_Wait_Event{value = target, event = event},
                        )
                        wait_event = event
                    } else {
                        win32.CloseHandle(event)
                    }
                }
            }
        }

        if mode == .Monitored_Fence {
            if wait_event != nil {
                result := win32.WaitForSingleObject(wait_event, wait_ms)
                if result == win32.WAIT_OBJECT_0 || result == win32.WAIT_TIMEOUT {
                    continue
                }
                // WAIT_FAILED: fall back to polling the fence below.
                wait_event = nil
            }
            // If the event could not be registered, poll the fence directly;
            // Signal already made the work visible, so no context Flush is needed.
            if wait_event == nil {
                win32.Sleep(1)
            }
        } else if mode == .System_Event {
            // Each submission's Flush1 event lives in `pending` until poll_once
            // completes and recycles it. Wait on the event for `target`; if the
            // entry was already consumed, the next poll observes completion.
            flush_wait_event: win32.HANDLE = nil
            {
                state := &impl.queue_state
                sync.guard(&state.mutex)
                if state.completed_value >= target {
                    return true
                }
                for entry in state.pending {
                    if entry.value == target && entry.event != nil {
                        flush_wait_event = entry.event
                        break
                    }
                }
            }
            if flush_wait_event != nil {
                result := win32.WaitForSingleObject(flush_wait_event, wait_ms)
                if result == win32.WAIT_OBJECT_0 || result == win32.WAIT_TIMEOUT {
                    continue
                }
            }
            win32.Sleep(1)
        } else {
            {
                sync.guard(&impl.context_mtx)
                impl.d3d_context->Flush()
            }
            win32.Sleep(1)
        }
    }
}

d3d11_queue_completed_value :: proc(impl: ^D3D11_Device_Impl) -> u64 {
    sync.guard(&impl.queue_state.mutex)
    return impl.queue_state.completed_value
}

d3d11_queue_is_idle :: proc(impl: ^D3D11_Device_Impl) -> bool {
    sync.guard(&impl.queue_state.mutex)
    if impl.queue_state.completed_value >= impl.queue_state.last_issued {
        return true
    }
    if impl.queue_state.sync_mode == .Event_Query {
        return len(impl.queue_state.pending) == 0
    }
    return false
}

d3d11_queue_defer_com :: proc(impl: ^D3D11_Device_Impl, object: rawptr, loc := #caller_location) {
    if object == nil {
        return
    }
    release_now := false
    {
        sync.guard(&impl.queue_state.mutex)
        value := impl.queue_state.last_issued
        if value <= impl.queue_state.completed_value {
            release_now = true
        } else {
            append(&impl.queue_state.deferred, D3D11_Deferred_Com{value = value, object = object})
        }
    }
    if release_now {
        d3d11_com_release(object)
    }
}

d3d11_queue_state_uninit :: proc(impl: ^D3D11_Device_Impl, loc := #caller_location) {
    state := &impl.queue_state
    if state.allocator == {} {
        return
    }

    // Wait briefly for pending submissions so their query objects and deferred
    // releases are cleaned up in order.
    for _ in 0 ..< 1000 {
        d3d11_queue_poll_once(impl)
        if d3d11_queue_is_idle(impl) {
            break
        }
        win32.Sleep(1)
    }

    context.allocator = state.allocator
    for copy in state.pending_copies {
        if copy.write_data != nil {
            delete(copy.write_data, state.allocator)
        }
        if copy.destroy_src {
            d3d11_buffer_destroy(copy.src, loc)
            d3d11_buffer_release(copy.src, loc)
        }
        d3d11_buffer_release(copy.dst, loc)
    }
    for pooled in state.host_upload_pool {
        if pooled != nil {
            delete(pooled, state.allocator)
        }
    }
    delete(state.host_upload_pool)
    for p in state.pending {
        if p.query != nil {
            p.query->Release()
        }
        if p.event != nil {
            win32.CloseHandle(p.event)
        }
    }
    for q in state.query_pool {
        if q != nil {
            q->Release()
        }
    }
    for event in state.flush_event_pool {
        if event != nil {
            win32.CloseHandle(event)
        }
    }
    delete(state.flush_event_pool)
    if state.fence != nil {
        state.fence->Release()
        state.fence = nil
    }
    for entry in state.fence_wait_events {
        if entry.event != nil {
            win32.CloseHandle(entry.event)
        }
    }
    delete(state.fence_wait_events)
    for i := state.query_resolve_head; i < len(state.query_resolves); i += 1 {
        entry := state.query_resolves[i]
        for query in entry.queries {
            if query != nil {
                query->Release()
            }
        }
        if entry.statistics_types != nil {
            delete(entry.statistics_types, state.allocator)
        }
        delete(entry.queries, state.allocator)
        d3d11_buffer_release(entry.destination, loc)
    }
    for i := state.deferred_head; i < len(state.deferred); i += 1 {
        d3d11_com_release(state.deferred[i].object)
    }
    delete(state.pending)
    delete(state.query_pool)
    delete(state.deferred)
    delete(state.query_resolves)
    delete(state.work_done)
    delete(state.pending_copies)
    for write in state.pending_texture_writes {
        if write.data != nil {
            delete(write.data, state.allocator)
        }
        d3d11_texture_release(write.dst.texture, loc)
    }
    delete(state.pending_texture_writes)
    state^ = {}
}

d3d11_defer_com_release :: proc(device: Device, object: rawptr, loc := #caller_location) {
    if object == nil {
        return
    }
    device_impl := d3d11_device_get_impl(device, loc)
    d3d11_queue_defer_com(device_impl, object, loc)
}

d3d11_queue_enqueue_buffer_copy :: proc(
    device_impl: ^D3D11_Device_Impl,
    src: Buffer,
    src_offset: u64,
    dst: Buffer,
    dst_offset: u64,
    size: u64,
    destroy_src: bool,
    loc := #caller_location,
) {
    state := &device_impl.queue_state
    // Keep the destination alive until the queued copy is submitted.
    d3d11_buffer_add_ref(dst, loc)
    sync.guard(&state.mutex)
    append(&state.pending_copies, D3D11_Pending_Buffer_Copy {
        src         = src,
        src_offset  = src_offset,
        dst         = dst,
        dst_offset  = dst_offset,
        size        = size,
        destroy_src = destroy_src,
    })
}

@(require_results)
d3d11_queue_get_internal_impl :: #force_inline proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^_Queue_Impl {
    return d3d11_queue_get_impl(queue, loc)
}

@(require_results)
d3d11_queue_get_impl :: #force_inline proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^D3D11_Queue_Impl {
    assert_contextless(queue != {}, "invalid queue", loc)
    device_impl := d3d11_device_get_impl(queue.device, loc)
    return get_handle_impl(&device_impl.queues, queue.handle, loc)
}

@(require_results)
d3d11_queue_create :: proc(device: Device, label: string, loc := #caller_location) -> Queue {
    device_impl := d3d11_device_get_impl(device, loc)
    impl, handle := add_impl(&device_impl.queues, D3D11_Queue_Impl {
        device = device,
    })
    if label != "" {
        impl.label = strings.clone(label, device_impl.allocator)
    }
    return new_handle(Queue, device, handle)
}

d3d11_queue_get_label :: proc(queue: Queue, loc := #caller_location) -> string {
    impl := d3d11_queue_get_impl(queue, loc)
    return impl.label
}

d3d11_queue_set_label :: proc(queue: Queue, label: string, loc := #caller_location) {
    impl := d3d11_queue_get_impl(queue, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    context.allocator = device_impl.allocator
    if impl.label != "" {
        delete(impl.label, device_impl.allocator)
    }
    impl.label = ""
    if label != "" {
        impl.label = strings.clone(label, device_impl.allocator)
    }
}

d3d11_queue_add_ref :: proc(queue: Queue, loc := #caller_location) {
    impl := d3d11_queue_get_impl(queue, loc)
    add_ref(impl, loc)
}

d3d11_queue_release :: proc(queue: Queue, loc := #caller_location) {
    if queue == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(queue.device, loc)
    impl := dhm_get_if_valid(&_impl_dev.queues, unpack_handle(D3D11_Queue_Handle, queue.handle))
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        context.allocator = device_impl.allocator
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.queues, impl.handle)
    }
}

@(private = "file")
d3d11_device_timestamp_frequency :: proc(
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> u64 {
    desc := d3d11.QUERY_DESC {
        Query     = .TIMESTAMP_DISJOINT,
        MiscFlags = {},
    }
    query: ^d3d11.IQuery
    if !d3d_check_ok(
        impl.d3d_device->CreateQuery(&desc, &query),
        "D3D11: CreateQuery(TIMESTAMP_DISJOINT) failed",
        loc,
    ) {
        return 0
    }
    defer query->Release()

    data: d3d11.QUERY_DATA_TIMESTAMP_DISJOINT
    {
        sync.guard(&impl.context_mtx)
        impl.d3d_context->Begin(query)
        impl.d3d_context->End(query)
        impl.d3d_context->Flush()
        for _ in 0 ..< 64 {
            hr := impl.d3d_context->GetData(
                query,
                &data,
                size_of(data),
                d3d11_async_getdata_donotflush(),
            )
            if hr == win32.S_OK {
                return data.Frequency
            }
            if win32.FAILED(hr) {
                return 0
            }
            impl.d3d_context->Flush()
            win32.Sleep(1)
        }
    }
    return 0
}

d3d11_queue_get_timestamp_period :: proc(queue: Queue, loc := #caller_location) -> f32 {
    impl := d3d11_queue_get_impl(queue, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    frequency := d3d11_device_timestamp_frequency(device_impl, loc)
    if frequency == 0 {
        return 0
    }
    return 1_000_000_000.0 / f32(frequency)
}

d3d11_queue_get_native_metal_command_queue :: proc(
    queue: Queue,
    loc := #caller_location,
) -> rawptr {
    return nil
}

d3d11_queue_work_done_resolve :: proc(userdata: Future_Data) {
    #partial switch data in userdata {
    case Future_Data_For_Work_Done:
        if data.callback_info.callback != nil {
            data.callback_info.callback(
                .Success,
                "",
                data.callback_info.userdata1,
                data.callback_info.userdata2,
            )
        }
    case:
        unreachable()
    }
}

d3d11_queue_work_done_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Work_Done:
        device_impl := d3d11_device_get_impl(data.device)
        return d3d11_queue_wait_value(device_impl, data.value, timeout_ns)
    }
    return false
}

@(require_results)
d3d11_queue_on_submitted_work_done :: proc(
    queue: Queue,
    callback_info: Queue_Work_Done_Callback_Info,
    loc := #caller_location,
) -> Future {
    impl := d3d11_queue_get_impl(queue, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    state := &device_impl.queue_state

    d3d11_queue_poll_once(device_impl)

    target, completed: u64
    {
        sync.guard(&state.mutex)
        target = state.last_issued
        completed = state.completed_value
    }

    if target == 0 || target <= completed {
        if callback_info.callback != nil {
            callback_info.callback(.Success, "", callback_info.userdata1, callback_info.userdata2)
        }
        return {}
    }

    instance_impl := d3d11_device_instance_impl(device_impl, loc)
    id := intr.atomic_add(&instance_impl.current_future_id, 1)
    {
        sync.guard(&instance_impl.future_mtx)
        instance_impl.pending_futures[id] = {
            resolve = d3d11_queue_work_done_resolve,
            wait = d3d11_queue_work_done_wait,
            userdata = Future_Data_For_Work_Done {
                device        = impl.device,
                value         = target,
                callback_info = callback_info,
            },
            poll = true,
            ready = false,
        }
    }
    {
        sync.guard(&state.mutex)
        append(&state.work_done, D3D11_Work_Done_Entry{value = target, future_id = id})
    }
    return {id = id}
}

@(private = "file")
d3d11_execute_texture_write_locked :: proc(
    device_impl: ^D3D11_Device_Impl,
    write: D3D11_Pending_Texture_Write,
    loc := #caller_location,
) -> bool {
    tex_impl, ok := d3d11_lookup_texture(Device(device_impl), write.dst.texture, loc)
    if !ok {
        return false
    }
    d3d11_texture_ensure_zero_initialized_locked(tex_impl, loc)

    desc := tex_impl.desc
    block_w, _ := texture_format_block_dimensions(desc.format)
    block_bytes := d3d11_format_texel_byte_size(desc.format)
    row_bytes := ((write.size.width + block_w - 1) / block_w) * block_bytes
    pitch := write.layout.bytes_per_row
    if pitch == 0 || pitch == COPY_STRIDE_UNDEFINED {
        pitch = row_bytes
    }
    rows_per_image := write.layout.rows_per_image
    if rows_per_image == 0 || rows_per_image == COPY_STRIDE_UNDEFINED {
        rows_per_image = max(u32(1), (write.size.height + 7) / 8)
    }
    layer_pitch := rows_per_image * pitch
    origin := write.dst.origin
    copy_size := write.size
    base := raw_data(write.data)
    if base == nil {
        return false
    }
    mip_w, mip_h, mip_d := d3d11_texture_mip_size(desc, write.dst.mip_level)
    full_depth_stencil := texture_format_is_depth_stencil_format(desc.format)
    for slice_index in 0 ..< copy_size.depth_or_array_layers {
        // With a destination box, UpdateSubresource expects pSrcData to point
        // at the first texel of the box, not at the texture's (0, 0) origin.
        src_ptr := rawptr(
            uintptr(base) + uintptr(write.layout.offset + u64(slice_index) * u64(layer_pitch)),
        )
        if desc.dimension == .D3 {
            box := d3d11.BOX {
                left   = origin.x,
                top    = origin.y,
                front  = origin.z,
                right  = origin.x + copy_size.width,
                bottom = origin.y + copy_size.height,
                back   = origin.z + copy_size.depth_or_array_layers,
            }
            full :=
                !full_depth_stencil &&
                origin.x == 0 &&
                origin.y == 0 &&
                origin.z == 0 &&
                copy_size.width == mip_w &&
                copy_size.height == mip_h &&
                copy_size.depth_or_array_layers == mip_d
            d3d11_texture_write_subresource_locked(
                device_impl,
                tex_impl,
                write.dst.mip_level,
                &box,
                src_ptr,
                pitch,
                layer_pitch,
                full,
                loc,
            )
            break
        }
        layer := origin.z + slice_index
        subresource := d3d11_subresource_index(write.dst.mip_level, layer, desc.mip_level_count)
        box := d3d11.BOX {
            left   = origin.x,
            top    = origin.y,
            front  = 0,
            right  = origin.x + copy_size.width,
            bottom = origin.y + copy_size.height,
            back   = 1,
        }
        full :=
            !full_depth_stencil &&
            origin.x == 0 &&
            origin.y == 0 &&
            copy_size.width == mip_w &&
            copy_size.height == mip_h
        d3d11_texture_write_subresource_locked(
            device_impl,
            tex_impl,
            subresource,
            &box,
            src_ptr,
            pitch,
            layer_pitch,
            full,
            loc,
        )
    }
    return true
}

d3d11_queue_write_texture :: proc(
    queue: Queue,
    destination: Texel_Copy_Texture_Info,
    data: []u8,
    data_layout: Texel_Copy_Buffer_Layout,
    write_size: Extent_3D,
    loc := #caller_location,
) {
    impl := d3d11_queue_get_impl(queue, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    tex_impl, ok := d3d11_lookup_texture(impl.device, destination.texture, loc)
    if !ok {
        return
    }
    if .Copy_Dst not_in tex_impl.desc.usage {
        gpu_report_validation_error(
            impl.device,
            "queue write texture destination is missing the [Copy_Dst] usage",
            loc,
        )
        return
    }
    if tex_impl.desc.sample_count > 1 {
        gpu_report_validation_error(
            impl.device,
            "queue write texture cannot target a multisampled texture",
            loc,
        )
        return
    }
    if write_size.width == 0 || write_size.height == 0 || write_size.depth_or_array_layers == 0 {
        return
    }
    if !d3d11_copy_aspect_valid(tex_impl.desc.format, destination.aspect, loc) ||
       !texture_format_depth_stencil_copy_supported(
               tex_impl.desc.format,
               destination.aspect,
               true,
           ) {
        gpu_report_validation_error(
            impl.device,
            "queue write texture aspect is not valid for the texture format",
            loc,
        )
        return
    }
    if destination.mip_level >= tex_impl.desc.mip_level_count {
        gpu_report_validation_error(
            impl.device,
            "queue write texture mip level is out of bounds",
            loc,
        )
        return
    }
    if !d3d11_texture_copy_region_validate(
        impl.device,
        tex_impl,
        destination.mip_level,
        destination.origin,
        write_size,
        destination.aspect,
        loc,
    ) {
        return
    }

    block_w, _ := texture_format_block_dimensions(tex_impl.desc.format)
    block_bytes := d3d11_format_texel_byte_size(tex_impl.desc.format)
    row_bytes := ((write_size.width + block_w - 1) / block_w) * block_bytes
    blocks_y := (write_size.height + 7) / 8
    multiple_rows := write_size.height > 1 || write_size.depth_or_array_layers > 1
    pitch := data_layout.bytes_per_row
    if pitch == 0 || pitch == COPY_STRIDE_UNDEFINED {
        if multiple_rows {
            gpu_report_validation_error(
                impl.device,
                "queue write texture requires bytes_per_row",
                loc,
            )
            return
        }
        pitch = row_bytes
    } else if pitch < row_bytes {
        gpu_report_validation_error(
            impl.device,
            "queue write texture bytes_per_row is too small",
            loc,
        )
        return
    }
    rows_per_image := data_layout.rows_per_image
    if rows_per_image == 0 || rows_per_image == COPY_STRIDE_UNDEFINED {
        if write_size.depth_or_array_layers > 1 {
            gpu_report_validation_error(
                impl.device,
                "queue write texture requires rows_per_image",
                loc,
            )
            return
        }
        rows_per_image = blocks_y
    } else if rows_per_image < blocks_y {
        gpu_report_validation_error(
            impl.device,
            "queue write texture rows_per_image is too small",
            loc,
        )
        return
    }
    total :=
        u64(data_layout.offset) +
        u64(write_size.depth_or_array_layers - 1) * u64(rows_per_image) * u64(pitch) +
        u64(write_size.height - 1) * u64(pitch) +
        u64(row_bytes)
    if total > u64(len(data)) {
        gpu_report_validation_error(impl.device, "queue write texture data is too small", loc)
        return
    }

    owned := make([]u8, len(data), device_impl.allocator)
    copy(owned, data)
    pending := D3D11_Pending_Texture_Write {
        dst    = destination,
        data   = owned,
        layout = data_layout,
        size   = write_size,
    }
    // Keep the destination alive until the queued write is submitted.
    d3d11_texture_add_ref(destination.texture, loc)
    sync.guard(&device_impl.queue_state.mutex)
    append(&device_impl.queue_state.pending_texture_writes, pending)
}

@(private = "file")
d3d11_queue_acquire_host_upload_buffer :: proc(
    device_impl: ^D3D11_Device_Impl,
    size: int,
    loc := #caller_location,
) -> []u8 {
    state := &device_impl.queue_state
    sync.guard(&state.mutex)
    for i in 0 ..< len(state.host_upload_pool) {
        pooled := state.host_upload_pool[i]
        if len(pooled) >= size {
            last := len(state.host_upload_pool) - 1
            state.host_upload_pool[i] = state.host_upload_pool[last]
            pop(&state.host_upload_pool)
            state.host_upload_pool_bytes -= len(pooled)
            return pooled
        }
    }
    return make([]u8, size, state.allocator)
}

@(private = "file")
d3d11_queue_release_host_upload_buffer :: proc(
    device_impl: ^D3D11_Device_Impl,
    data: []u8,
    loc := #caller_location,
) {
    state := &device_impl.queue_state
    n := len(data)
    pooled := false
    if n > 0 && n <= D3D11_QUEUE_HOST_UPLOAD_POOL_MAX_BYTES {
        sync.guard(&state.mutex)
        if len(state.host_upload_pool) < D3D11_QUEUE_HOST_UPLOAD_POOL_MAX_ENTRIES &&
           state.host_upload_pool_bytes + n <= D3D11_QUEUE_HOST_UPLOAD_POOL_MAX_BYTES {
            append(&state.host_upload_pool, data)
            state.host_upload_pool_bytes += n
            pooled = true
        }
    }
    if !pooled {
        delete(data, device_impl.allocator)
    }
}

d3d11_queue_write_buffer_raw :: proc(
    queue: Queue,
    buffer: Buffer,
    offset: u64,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := d3d11_queue_get_impl(queue, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        return
    }
    if .Copy_Dst not_in buffer_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "queue write buffer requires the [Copy_Dst] usage",
            loc,
        )
        return
    }
    #partial switch _ in buffer_impl.map_state {
    case Buffer_Map_State_Active:
        gpu_report_validation_error(impl.device, "buffer cannot be written while mapped", loc)
        return
    case Buffer_Map_State_Waiting:
        gpu_report_validation_error(
            impl.device,
            "buffer cannot be written while a mapping is pending",
            loc,
        )
        return
    case Buffer_Map_State_Init:
        gpu_report_validation_error(
            impl.device,
            "buffer cannot be written while mapped at creation",
            loc,
        )
        return
    case:
    }
    if offset % 4 != 0 || u64(size) % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "queue write buffer offset and size must be multiples of 4",
            loc,
        )
        return
    }
    if offset > buffer_impl.visible_size || u64(size) > buffer_impl.visible_size - offset {
        gpu_report_validation_error(
            impl.device,
            "queue write buffer range exceeds the buffer size",
            loc,
        )
        return
    }
    if size == 0 {
        return
    }
    if data == nil {
        gpu_report_validation_error(impl.device, "queue write buffer data is nil", loc)
        return
    }
    owned := d3d11_queue_acquire_host_upload_buffer(device_impl, int(size), loc)
    if owned == nil {
        return
    }
    copy(owned[:int(size)], (cast([^]u8)data)[:int(size)])
    // Keep the destination alive until the queued write is submitted.
    d3d11_buffer_add_ref(buffer, loc)
    sync.guard(&device_impl.queue_state.mutex)
    append(&device_impl.queue_state.pending_copies, D3D11_Pending_Buffer_Copy {
        dst        = buffer,
        dst_offset = offset,
        size       = u64(size),
        write_data = owned,
    })
}

d3d11_queue_submit_for_index :: proc(
    queue: Queue,
    commands: []Command_Buffer,
    loc := #caller_location,
) -> Submission_Index {
    impl := d3d11_queue_get_impl(queue, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    valid := true
    cmd_impls := make([dynamic]^D3D11_Command_Buffer_Impl, 0, len(commands), ta)

    for command_buffer in commands {
        if command_buffer == {} {
            gpu_report_validation_error(impl.device, "command buffer is not live", loc)
            valid = false
            continue
        }
        if command_buffer.device != impl.device {
            gpu_report_validation_error(
                impl.device,
                "command buffer belongs to another device",
                loc,
            )
            valid = false
            continue
        }
        cb_impl := dhm_get_if_valid(
            &device_impl.command_buffers,
            unpack_handle(D3D11_Command_Buffer_Handle, command_buffer.handle),
        )
        if cb_impl == nil {
            gpu_report_validation_error(impl.device, "command buffer is not live", loc)
            valid = false
            continue
        }
        if cb_impl.submitted {
            gpu_report_validation_error(
                impl.device,
                "command buffer has already been submitted",
                loc,
            )
            valid = false
            continue
        }
        cb_impl.submitted = true
        if cb_impl.invalid {
            gpu_report_validation_error(impl.device, "command buffer is invalid", loc)
            valid = false
            continue
        }
        append(&cmd_impls, cb_impl)
    }
    if !valid {
        return {}
    }
    validation_cache: D3D11_Submit_Validation_Cache
    command_validation_ok := true
    for cb_impl in cmd_impls {
        if !d3d11_validate_submit_commands(
            device_impl,
            &cb_impl.commands,
            &validation_cache,
            loc,
        ) {
            command_validation_ok = false
        }
    }
    if !command_validation_ok {
        return {}
    }

    state := &device_impl.queue_state
    sync.guard(&state.submit_mtx)

    wait_target: u64
    {
        sync.guard(&state.mutex)
        if state.query_resolve_head < len(state.query_resolves) {
            wait_target = state.query_resolves[state.query_resolve_head].value
        }
    }
    if wait_target != 0 {
        _ = d3d11_queue_wait_value(device_impl, wait_target, max(u64), loc)
    }

    pending_copies := make([dynamic]D3D11_Pending_Buffer_Copy, 0, 0, ta)
    pending_writes := make([dynamic]D3D11_Pending_Texture_Write, 0, 0, ta)
    sync_mode: D3D11_Sync_Mode
    fence: ^D3D11_IFence
    flush_event: win32.HANDLE = nil
    query: ^d3d11.IQuery = nil
    value: u64
    {
        sync.guard(&state.mutex)
        for item in state.pending_copies {
            append(&pending_copies, item)
        }
        clear(&state.pending_copies)
        for item in state.pending_texture_writes {
            append(&pending_writes, item)
        }
        clear(&state.pending_texture_writes)
        state.next_value += 1
        value = state.next_value
        // Publish the serial before replaying so deferred COM releases created
        // during replay/application callbacks wait for this submission too.
        state.last_issued = value
        sync_mode = state.sync_mode
        fence = state.fence
        if sync_mode == .Event_Query {
            query = d3d11_queue_acquire_event_query(device_impl, loc)
        } else if sync_mode == .System_Event {
            flush_event = d3d11_queue_acquire_flush_event_locked(state)
            if flush_event == nil {
                // Out of Win32 event handles: fall back to an event query for
                // this submission; the pending poll handles both entry kinds.
                query = d3d11_queue_acquire_event_query(device_impl, loc)
            }
        }
    }

    execute_ok := true
    deferred_query_resolves := make([dynamic]D3D11_Pending_Query_Resolve, 0, 0, ta)
    fence_signal_failed := false
    {
        sync.guard(&device_impl.context_mtx)
        for copy in pending_copies {
            if copy.write_data != nil {
                dst_impl, dst_ok := d3d11_lookup_buffer(impl.device, copy.dst, loc)
                if dst_ok {
                    d3d11_buffer_write_host_bytes_locked(
                        dst_impl,
                        copy.dst_offset,
                        copy.write_data[:int(copy.size)],
                        loc,
                    )
                }
                continue
            }
            src_impl, src_ok := d3d11_lookup_buffer(impl.device, copy.src, loc)
            dst_impl, dst_ok := d3d11_lookup_buffer(impl.device, copy.dst, loc)
            if src_ok && dst_ok {
                d3d11_buffer_copy_to_buffer_locked(
                    src_impl,
                    copy.src_offset,
                    dst_impl,
                    copy.dst_offset,
                    copy.size,
                    loc,
                )
            }
        }
        for write in pending_writes {
            _ = d3d11_execute_texture_write_locked(device_impl, write, loc)
        }
        for cb_impl in cmd_impls {
            d3d11_replay_command_buffer_locked(device_impl, cb_impl, &deferred_query_resolves, loc)
        }
        if sync_mode == .Monitored_Fence {
            if fence == nil || device_impl.d3d_context4 == nil {
                fence_signal_failed = true
            } else if win32.FAILED(device_impl.d3d_context4->Signal(fence, u64(value))) {
                fence_signal_failed = true
            }
        } else if sync_mode == .System_Event {
            if flush_event != nil {
                if device_impl.d3d_context3 != nil {
                    device_impl.d3d_context3->Flush1(D3D11_CONTEXT_TYPE.ALL, flush_event)
                } else {
                    device_impl.d3d_context->Flush()
                }
            } else {
                if query != nil {
                    device_impl.d3d_context->End(query)
                }
                device_impl.d3d_context->Flush()
            }
        } else {
            if query != nil {
                device_impl.d3d_context->End(query)
            }
            device_impl.d3d_context->Flush()
        }
    }

    {
        sync.guard(&state.mutex)
        if sync_mode == .Event_Query && query != nil {
            append(&state.pending, D3D11_Pending_Sync{value = value, query = query})
        } else if sync_mode == .System_Event {
            if flush_event != nil {
                append(&state.pending, D3D11_Pending_Sync{value = value, event = flush_event})
            } else if query != nil {
                append(&state.pending, D3D11_Pending_Sync{value = value, query = query})
            }
        }
        for &entry in deferred_query_resolves {
            entry.value = value
            append(&state.query_resolves, entry)
        }
        if fence_signal_failed && state.completed_value < value {
            // A failed Signal indicates a lost/reset device; consume the serial
            // so waits resolve instead of stalling forever.
            state.completed_value = value
        }
    }
    if fence_signal_failed {
        d3d11_device_note_lost(
            Device(device_impl),
            .Unknown,
            "D3D11: queue fence signal failed",
            loc,
        )
    }

    for copy in pending_copies {
        d3d11_buffer_release(copy.dst, loc)
        if copy.write_data != nil {
            d3d11_queue_release_host_upload_buffer(device_impl, copy.write_data, loc)
        }
        if copy.destroy_src {
            d3d11_buffer_destroy(copy.src, loc)
            d3d11_buffer_release(copy.src, loc)
        }
    }
    for write in pending_writes {
        if write.data != nil {
            delete(write.data, state.allocator)
        }
        d3d11_texture_release(write.dst.texture, loc)
    }
    if !execute_ok {
        return {}
    }
    d3d11_queue_poll_once(device_impl)
    return Submission_Index(value)
}

d3d11_queue_submit :: proc(queue: Queue, commands: []Command_Buffer, loc := #caller_location) {
    _ = d3d11_queue_submit_for_index(queue, commands, loc)
}
