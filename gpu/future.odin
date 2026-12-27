#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import "core:sync"
import "core:time"

/*
Opaque handle representing a pending asynchronous operation.

Returned by procedures such as `buffer_map_async`,
`queue_on_submitted_work_done`, etc.
Can be waited on with `instance_wait_any()`.
*/
Future :: struct {
    // Implementation-defined identifier for the asynchronous operation.
    // A value of `0` typically indicates an invalid / empty future.
    id: u64,
}

/*
One entry passed to `instance_wait_any`.

`completed` is set to `true` when the future resolves or its identifier is no
longer pending.
*/
Future_Wait_Info :: struct {
    future:    Future,
    completed: bool,
}

/*
Payload for an asynchronous buffer-map future.

`future_id` lets the wait path mark the matching pending entry ready before its
resolve callback runs.
*/
Future_Data_For_Map_Buffer_Async :: struct #all_or_none {
    buffer:        Buffer,
    mode:          Map_Mode,
    offset:        uint,
    size:          uint,
    callback_info: Buffer_Map_Callback_Info,
    loc:           runtime.Source_Code_Location,
    // Set by the map wait so it can mark the pending future ready once the
    // queue work using the buffer has finished.
    future_id:     u64,
}

/*
Resolves when the device is lost. The callback is the one registered in the
device descriptor, if any.
*/
Future_Data_For_Lost_Device :: struct #all_or_none {
    device:        Device,
    reason:        Device_Lost_Reason,
    message:       string,
    callback_info: Device_Lost_Callback_Info,
}

/*
Resolves when all work submitted before the registration completes.
*/
Future_Data_For_Work_Done :: struct {
    device:          Device,
    // Instance that owns the pending future map entry.
    instance:        Instance,
    // Map key the wait path revalidates before touching `device`.
    future_id:       u64,
    value:           u64,
    callback_info:   Queue_Work_Done_Callback_Info,
    // True while this payload owns one reference on `device`. Cancellation
    // clears it before dropping that reference, preventing a double release.
    owns_device_ref: bool,
}

/*
Backend-independent payload carried by a pending future.

The core future registry stores `Future_Impl` entries keyed by `Future.id`.
*/
Future_Data :: union #no_nil {
    Future_Data_For_Map_Buffer_Async,
    Future_Data_For_Lost_Device,
    Future_Data_For_Work_Done,
}

/*
Callbacks and state for one pending future in the instance future registry.

`resolve` runs outside the future mutex; `wait` advances or waits for the
producer; poll futures only resolve after `ready` is set.
*/
Future_Impl :: struct #all_or_none {
    resolve:  proc(userdata: Future_Data),
    // Called by `instance_wait_any` while this future is pending. Returns true
    // when the future became ready, false when the timeout elapsed.
    wait:     proc(userdata: Future_Data, timeout_ns: u64) -> bool,
    userdata: Future_Data,
    // `poll` futures are resolved by their producer. `instance_wait_any` calls
    // `wait` to advance them and only resolves them once `ready` is set.
    poll:     bool,
    ready:    bool,
}

/*
How long wait-any sleeps between re-polls when it cannot block on one future.

If pending futures span devices or several futures are pending, no single wait
primitive covers all of them; the wait loop wakes after at most this delay and
checks again.
*/
FUTURE_REPOLL_WAIT_SLICE :: time.Millisecond

/*
Returns the device that owns a future, so wait-any can tell when a wait spans
devices.

Work-done, lost-device and async map futures all carry a device; anything else
returns a zero device and `false`.

Inputs:

- `userdata`: Future payload to inspect.

Returns:

- The owning device and whether a device was found.
*/
@(require_results)
_future_wait_device :: proc(userdata: Future_Data) -> (device: Device, ok: bool) {
    switch data in userdata {
    case Future_Data_For_Work_Done:
        return data.device, true
    case Future_Data_For_Lost_Device:
        return data.device, true
    case Future_Data_For_Map_Buffer_Async:
        return data.buffer.device, true
    }
    return {}, false
}

/*
Allocates a new nonzero future identifier for `instance`.

Inputs:

- `instance`: Instance that owns the future registry.

Returns:

- A fresh monotonic future identifier.
*/
@(require_results)
_instance_alloc_future_id :: proc(instance: Instance, loc := #caller_location) -> u64 {
    impl := _instance_get_internal_impl(instance, loc)
    return intr.atomic_add(&impl.current_future_id, 1)
}

/*
Stores a pending future under a preallocated `id` and wakes wait-any waiters.

Inputs:

- `instance`: Instance that owns the future registry.
- `id`: Preallocated nonzero future identifier.
- `pending`: Future state and callbacks to register.
*/
_instance_register_future_with_id :: proc(
    instance: Instance,
    id: u64,
    pending: Future_Impl,
    loc := #caller_location,
) {
    impl := _instance_get_internal_impl(instance, loc)
    {
        sync.guard(&impl.future_mtx)
        impl.pending_futures[id] = pending
        sync.cond_broadcast(&impl.future_cond)
    }
}

/*
Registers `pending` on `instance` and returns its allocated handle.

Inputs:

- `instance`: Instance that owns the future registry.
- `pending`: Future state and callbacks to register.

Returns:

- A public `Future` handle for the pending operation.
*/
@(require_results)
_instance_register_future :: proc(
    instance: Instance,
    pending: Future_Impl,
    loc := #caller_location,
) -> Future {
    id := _instance_alloc_future_id(instance, loc)
    _instance_register_future_with_id(instance, id, pending, loc)
    return Future{id = id}
}

/*
Removes `id` from the instance future map and runs its resolve callback outside
the future lock.

Inputs:

- `instance`: Instance that owns the future registry.
- `id`: Future identifier to resolve.
*/
_instance_resolve_future :: proc(
    instance: Instance,
    id: u64,
    loc := #caller_location,
) {
    // Zero is an empty future and has nothing to resolve.
    if id == 0 {
        return
    }
    impl := _instance_get_internal_impl(instance, loc)
    pending: Future_Impl
    found := false
    {
        sync.guard(&impl.future_mtx)
        if existing, ok := impl.pending_futures[id]; ok {
            pending = existing
            found = true
            delete_key(&impl.pending_futures, id)
            sync.cond_broadcast(&impl.future_cond)
        }
    }
    // Run user callbacks after releasing the registry lock.
    if found && pending.resolve != nil {
        pending.resolve(pending.userdata)
    }
}

/*
Drops `id` from the instance future map without invoking its callback.

Used when a producer abandons a pending operation (for example, unmapping a
buffer before its map future resolved).

Inputs:

- `instance`: Instance that owns the future registry.
- `id`: Future identifier to remove.
*/
_instance_remove_future :: proc(
    instance: Instance,
    id: u64,
    loc := #caller_location,
) {
    // Zero is an empty future and has nothing to remove.
    if id == 0 {
        return
    }
    impl := _instance_get_internal_impl(instance, loc)
    {
        sync.guard(&impl.future_mtx)
        if _, ok := impl.pending_futures[id]; ok {
            delete_key(&impl.pending_futures, id)
            sync.cond_broadcast(&impl.future_cond)
        }
    }
}

/*
Marks a pending future ready for wait-any and wakes waiters.

Inputs:

- `instance`: Instance that owns the future registry.
- `id`: Future identifier to mark ready.

Returns:

- `true` when the future was found and marked ready.
*/
_instance_future_mark_ready :: proc(
    instance: Instance,
    id: u64,
    loc := #caller_location,
) -> bool {
    // Zero is an empty future and cannot become ready.
    if id == 0 {
        return false
    }
    impl := _instance_get_internal_impl(instance, loc)
    marked := false
    {
        sync.guard(&impl.future_mtx)
        if pending, ok := impl.pending_futures[id]; ok {
            pending.ready = true
            impl.pending_futures[id] = pending
            marked = true
            sync.cond_broadcast(&impl.future_cond)
        }
    }
    return marked
}

/*
Removes and resolves every pending future already marked ready.

Inputs:

- `instance`: Instance that owns the future registry.
*/
_instance_poll_futures :: proc(instance: Instance, loc := #caller_location) {
    impl := _instance_get_internal_impl(instance, loc)
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Collect ready futures under the lock and resolve them afterward.
    to_resolve := make([dynamic]Future_Impl, 0, 0, ta)
    {
        sync.guard(&impl.future_mtx)
        for id, pending in impl.pending_futures {
            if pending.ready {
                append(&to_resolve, pending)
                delete_key(&impl.pending_futures, id)
            }
        }
        if len(to_resolve) > 0 {
            sync.cond_broadcast(&impl.future_cond)
        }
    }
    for pending in to_resolve {
        if pending.resolve != nil {
            pending.resolve(pending.userdata)
        }
    }
}

/*
Checks whether finite timed waits are allowed for the pending futures in
`futures` and returns the tightest allowed future count.

Every pending future's device backend must advertise `.Timed_Wait_Any`; when no
futures are pending yet, the instance's aggregated feature metadata is used.

Inputs:

- `instance`: Instance whose pending futures are checked.
- `futures`: Wait-info entries participating in the timed wait.

Returns:

- The tightest future count limit and whether timed waits are allowed.
*/
_instance_timed_wait_check :: proc(
    instance: Instance,
    futures: []^Future_Wait_Info,
    loc := #caller_location,
) -> (
    limit: uint,
    ok: bool,
) {
    impl := _instance_get_internal_impl(instance, loc)
    limit = max(uint)
    pending_seen := false

    {
        sync.guard(&impl.future_mtx)
        for f in futures {
            // Skip nil, already-completed and empty future entries.
            if f == nil || f.completed {
                continue
            }
            id := f.future.id
            if id == 0 {
                continue
            }
            pending, found := impl.pending_futures[id]
            if !found {
                continue
            }
            pending_seen = true
            device, has_device := _future_wait_device(pending.userdata)
            if !has_device || device == nil {
                return 0, false
            }
            device_impl := _device_get_internal_impl(device, loc)
            entry := _compiled_backend_entry(device_impl.backend)
            // Every backend involved must support timed waits.
            if entry == nil || !entry.has_feature(.Timed_Wait_Any, loc) {
                return 0, false
            }
            entry_limit := entry.get_limits(loc).timed_wait_any_max_count
            if entry_limit < limit {
                limit = entry_limit
            }
        }
    }

    // With no pending entries, fall back to the instance capability metadata.
    if !pending_seen {
        if !has_instance_feature(.Timed_Wait_Any, loc) {
            return 0, false
        }
        limit = get_instance_limits(loc).timed_wait_any_max_count
    }
    return limit, true
}
