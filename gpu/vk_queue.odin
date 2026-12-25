#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:mem"
import "core:os"
import "core:slice"
import "core:sync"
import "core:time"

import hm "core:container/handle_map"

// Vendor
import vk "vendor:vulkan"

/*
Queue submission, host writes and the per-device submission fence.

The Vulkan backend uses one queue per device, shared by graphics, compute and
transfer work. This file owns the queue wrapper, command-buffer slot lifecycle
inside the submit context, host-write batching through deferred writes, the
binary/timeline semaphore lists used for acquire, present and intra-queue
chaining, and the submission fence that decides when slots and staging memory
can be reclaimed. Public queue operations validate inputs and report failures
through the device error path; internal helpers assume the caller already holds
the surrounding locks.
*/

/*
Maximum number of wait semaphores one submission can carry.

Every touched swapchain image may contribute one acquire wait, and the batch
chain adds one wait on the previous submission's semaphore.
*/
VK_MAX_SUBMIT_WAITS :: VK_MAX_ACQUIRE_SLOTS + 1

/*
Maximum number of signal semaphores one submission can carry.

Each touched swapchain image contributes a present-pool signal, the intra-queue
chain adds its semaphore, and the timeline fence arm signals one more semaphore
for the submission value.
*/
VK_MAX_SUBMIT_SIGNALS :: VK_MAX_ACQUIRE_SLOTS + 2

/*
Generate-checked handle identifying one entry in the device's queue table.

Queue handles let callers hold references to the default queue wrapper while
the underlying Vulkan queue belongs to the device.
*/
VK_Queue_Handle :: distinct hm.Handle64

/*
Vulkan state for the device's single default queue.

The embedded `base` carries the common device reference and refcount. Host
writes queued against the queue are staged in `deferred_writes` until the next
submission, and the queue handle/family index are kept for command encoding and
future queue-family ownership handling.
*/
VK_Queue_Default_Impl :: struct {
    // base #subtype
    using base: _Queue_Impl,

    // Vulkan-only: the temporary list names the staging ring's private types.
    deferred_writes: VK_Deferred_Writes,

    // Backend (single-queue for now: compute/transfer share this queue)
    graphics_queue:        vk.Queue,
    graphics_family_index: u32,
}

/*
Reference-counted public queue wrapper stored in the device queue table.

Every `Queue` handle returned by `device_get_queue` names one of these entries.
All wrappers share the device's default queue implementation, so releasing the
last wrapper retires the handle without destroying the Vulkan queue.
*/
VK_Queue_Impl :: struct {
    device: Device,
    handle: VK_Queue_Handle,
    ref:    Ref_Count_Type,
}

/*
Returns the queue-table wrapper named by `queue`.

Panics for an empty or stale queue handle. Callers that expect stale handles
should probe the queue table directly, as `vk_queue_release` does to stay
idempotent.
*/
@(require_results)
vk_queue_get_wrapper_impl :: #force_inline proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^VK_Queue_Impl {
    assert_contextless(queue != {}, "invalid queue", loc)
    device_impl := vk_device_get_impl(queue.device, loc)
    return get_handle_impl(&device_impl.queues, queue.handle, loc)
}

/*
Returns the generic `_Queue_Impl` portion of the default queue.

This is the hook wired into the generic dispatch for code that only needs the
shared queue fields, not the Vulkan-specific queue state.
*/
@(require_results)
vk_queue_get_internal_impl :: #force_inline proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^_Queue_Impl {
    return vk_queue_get_impl(queue, loc)
}

/*
Returns the device's default queue implementation for `queue`.

All queue handles on one device currently refer to the same Vulkan queue, so
this resolves through the queue's device instead of the queue wrapper.
*/
@(require_results)
vk_queue_get_impl :: #force_inline proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^VK_Queue_Default_Impl {
    assert_contextless(queue != {}, "invalid queue", loc)
    device_impl := vk_device_get_impl(queue.device, loc)
    return &device_impl.queue
}

/*
Initializes the device's default queue and its deferred host-write batch.

Retrieves queue index zero from `family_index`, remembers the family for later
ownership handling, and creates the deferred-write scratch state that stages
queue writes before the next submission.
*/
vk_queue_init :: proc(
    self: ^VK_Queue_Default_Impl,
    family_index: u32,
    device: Device,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(device, loc)
    self.device = device
    device_impl.fp.GetDeviceQueue(device_impl.vk_device, family_index, 0, &self.graphics_queue)
    // Recorded for future queue-family ownership transfers.
    self.graphics_family_index = family_index
    vk_deferred_writes_init(&self.deferred_writes, device, device_impl.allocator, loc)
}

/*
Releases the queue's deferred-write scratch batches during device teardown.

Pending writes must already have been abandoned or submitted; this only frees
the batch bookkeeping that `vk_queue_abandon_pending_writes` emptied.
*/
vk_queue_uninit :: proc(self: ^VK_Queue_Default_Impl) {
    vk_deferred_writes_uinit(&self.deferred_writes)
}

/*
Drops host writes that were recorded but never submitted.

The caller must have quiesced the device and no other thread may be recording
or flushing host writes while this runs (device teardown satisfies both). The
scratch encoder is released so its command-buffer slot returns to the submit
context, destination holds are discharged without a submission to wait on, and
staging reservations are returned to their rings as immediately reclaimable
tombstones. Flushed staging buffers are released through the normal deferred
path.
*/
vk_queue_abandon_pending_writes :: proc(self: ^VK_Queue_Default_Impl, loc := #caller_location) {
    if self.deferred_writes.active != nil {
        batch := self.deferred_writes.active
        if batch.encoder != {} {
            vk_command_encoder_release(batch.encoder, loc)
            batch.encoder = {}
        }

        // Nothing will record these writes, so drop the destination holds
        // without waiting on a submission that will never exist.
        for buffer in batch.buffers {
            if buffer == {} {
                continue
            }
            vk_queue_drop_buffer_write_hold(buffer, loc)
        }
        clear(&batch.buffers)
        clear(&batch.buffer_bits)
        for texture in batch.textures {
            if texture == {} {
                continue
            }
            vk_queue_drop_texture_write_hold(texture, loc)
        }
        clear(&batch.textures)
        clear(&batch.texture_bits)

        // Never-submitted staging reservations can be reaped immediately once
        // they reach the front of their ring.
        vk_queue_promote_staging_reclaims(
            vk_device_get_impl(self.device, loc),
            batch.temp[:],
            0,
        )
        for &entry in batch.temp {
            switch t in entry {
            case Flushed_Staging_Buffer:
                // The copy never ran, so a normal release is enough; it is
                // queued behind the next submission or the teardown drain.
                vk_buffer_release(t.buffer, loc)
            case VK_Staging_Reclaim:
                // Already turned into a value-zero tombstone above.
            }
        }
        clear(&batch.temp)
        clear(&batch.transitioned_rings)
    }
    self.deferred_writes.flushing = nil
}

/*
Drops the deferred-write hold taken on `buffer` when no submission will read it.

The hold owns both a reference and a `deferred_holds` count. Releasing through
the public path alone would leave that count stranded on a live buffer, so the
count is decremented first and the reference is dropped normally.
*/
vk_queue_drop_buffer_write_hold :: proc(buffer: Buffer, loc := #caller_location) {
    if buffer == {} {
        return
    }
    // A public double release may already have retired the handle while the
    // deferred write still held its reference; tolerate that stale handle.
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(VK_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        return
    }
    intrinsics.atomic_sub(&impl.deferred_holds, 1)
    vk_buffer_release(buffer, loc)
}

/*
Drops the deferred-write hold taken on `texture` when no submission will read it.

Swapchain textures are owned by their surface and the public release path
ignores them, so the reference added by the hold is dropped directly. Ordinary
textures release through the normal texture path after decrementing the hold
count.
*/
vk_queue_drop_texture_write_hold :: proc(texture: Texture, loc := #caller_location) {
    if texture == {} {
        return
    }
    // A surface teardown or double release may have retired the handle; the
    // deferred batch then has nothing left to release on the host side.
    device_impl := vk_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(VK_Texture_Handle, texture.handle),
    )
    if impl == nil {
        return
    }
    intrinsics.atomic_sub(&impl.deferred_holds, 1)
    if impl.is_owning_vk_image {
        _ = release_ref(impl, loc)
        return
    }
    vk_texture_release(texture, loc)
}

/*
Promotes a batch's staging reservation entries into ring reclaims.

`value` is the submission value that will consume the staged ranges, or zero
when the batch never submitted so the ranges are immediately free. Reclaims are
still consumed by `vk_staging_reap` in ring order, which keeps later ranges
behind a still-live earlier reservation; when `value` is zero any newly free
ring prefix is reaped right away instead of waiting for the next purge.
*/
vk_queue_promote_staging_reclaims :: proc(
    device_impl: ^VK_Device_Impl,
    entries: []VK_Flush_Temp,
    value: u64,
) {
    {
        sync.guard(&device_impl.staging_mtx)
        for entry in entries {
            switch t in entry {
            case VK_Staging_Reclaim:
                append(&device_impl.staging_reclaims, VK_Staging_Reclaim {
                    value   = value,
                    ring    = t.ring,
                    start   = t.start,
                    abs_end = t.abs_end,
                })
            case Flushed_Staging_Buffer:
            }
        }
    }
    if value == 0 {
        vk_staging_reap(device_impl, 0)
    }
}

/*
Releases a staging buffer whose copy was just submitted on `handle`.

The buffer is owned directly (it carries no deferred-write hold), so a hold is
added and discharged immediately to route it through the shared release-after
path that pins destruction to the exact submission reading it.
*/
vk_queue_release_staging_buffer_after :: proc(
    buffer: Buffer,
    handle: VK_Submit_Handle,
    loc := #caller_location,
) {
    if buffer == {} {
        return
    }
    if handle == {} {
        vk_buffer_release(buffer, loc)
        return
    }
    device_impl := vk_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(VK_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        return
    }
    intrinsics.atomic_add(&impl.deferred_holds, 1)
    vk_buffer_release_after(buffer, handle, loc)
}

/*
Registers a callback for when all work submitted so far completes.

Pending host writes are flushed first so they count as submitted queue work.
If the queue is already idle the callback runs synchronously and an empty
future is returned; otherwise a poll future resolves on the next wait or purge
whose completed submission value covers the registered target.

Inputs:

- `queue`: Queue whose submitted work is observed.
- `callback_info`: Callback and user data to invoke on completion.
- `loc`: Caller location forwarded to flushing and fence queries.

Returns:

- A pending `Future`, or `{}` when completion was already observed.
*/
@(require_results)
vk_queue_on_submitted_work_done :: proc(
    queue: Queue,
    callback_info: Queue_Work_Done_Callback_Info,
    loc := #caller_location,
) -> Future {
    impl := vk_queue_get_wrapper_impl(queue, loc)
    device_impl := vk_device_get_impl(impl.device, loc)

    // Host writes are queue work too: flush them first so the future covers
    // them, instead of resolving at the last submission made before the writes
    // were recorded.
    _ = vk_queue_flush_pending_writes(impl.device, loc)
    submitter := &device_impl.submitter

    // Everything already queued resolves at the last submission value.
    target: u64
    completed: u64
    {
        sync.shared_guard(&submitter.mtx)
        if submitter.next_submission_value > 1 {
            target = submitter.next_submission_value - 1
        }
        completed = vk_fence_get_value(&submitter.submission_fence, loc)
    }

    if target == 0 || target <= completed {
        if callback_info.callback != nil {
            callback_info.callback(.Success, "", callback_info.userdata1, callback_info.userdata2)
        }
        return {}
    }

    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
    instance_impl := vk_instance_get_impl(adapter_impl.instance, loc)
    id := intrinsics.atomic_add(&instance_impl.current_future_id, 1)
    // Keep the device alive while the future can still be waited on; device
    // teardown cancels the entry and releases this reference.
    vk_device_add_work_done_ref(impl.device, loc)
    {
        sync.guard(&instance_impl.future_mtx)
        instance_impl.pending_futures[id] = {
            resolve  = vk_queue_work_done_resolve,
            wait     = vk_queue_work_done_wait,
            userdata = Future_Data_For_Work_Done {
                device          = impl.device,
                instance        = adapter_impl.instance,
                future_id       = id,
                value           = target,
                callback_info   = callback_info,
                owns_device_ref = true,
            },
            poll     = true,
            ready    = false,
        }
    }

    // The submission may have completed between the check above and this
    // append; purge will resolve the entry as soon as it runs again.
    sync.guard(&submitter.mtx)
    append(&submitter.work_done, VK_Work_Done_Entry{value = target, future_id = id})
    return {id = id}
}

/*
A work-done future waiting for one submission value to complete.

`value` is the submission value that covers all work queued before the future
was registered; `future_id` names the poll future in the instance map.
*/
VK_Work_Done_Entry :: struct {
    value:     u64,
    future_id: u64,
}

/*
Resolves a completed work-done future by invoking its registered callback.

The callback runs outside the instance future lock, matching the synchronous
completion path. If the payload still owns its device reference, it is dropped
after the callback so the device cannot be freed while the callback runs.
*/
vk_queue_work_done_resolve :: proc(userdata: Future_Data) {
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
        if data.owns_device_ref {
            vk_device_release_work_done_ref(data.device)
        }
    case:
        unreachable()
    }
}

/*
Advances a work-done future, waiting at most `timeout_ns` for its value.

On completion, completed submissions are purged so the future is marked ready,
staging rings are reclaimed and deferred resources are released. A lost device
counts as complete through the submission fence wait. The pending entry is
revalidated under the instance future lock and a temporary device reference is
taken across the wait, so a concurrent device release cannot free the device
under this call.

Inputs:

- `userdata`: Future data containing the device and target submission value.
- `timeout_ns`: Maximum wait in nanoseconds; `max(u64)` waits forever.

Returns:

- `true` once the target value completed or the future was canceled, `false`
  on timeout.
*/
vk_queue_work_done_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Work_Done:
        temp_ref := false
        // Revalidate the pending entry before touching `data.device`; a
        // concurrent device teardown may have canceled this future already.
        if data.instance != nil && data.future_id != 0 {
            instance_impl := vk_instance_get_impl(data.instance)
            {
                sync.guard(&instance_impl.future_mtx)
                if pending, ok := instance_impl.pending_futures[data.future_id]; ok {
                    #partial switch pending_data in pending.userdata {
                    case Future_Data_For_Work_Done:
                        if pending_data.owns_device_ref &&
                           pending_data.device == data.device {
                            device_impl := vk_device_get_impl(data.device)
                            add_ref(device_impl)
                            temp_ref = true
                        }
                    }
                }
            }
        }
        if data.instance != nil && data.future_id != 0 && !temp_ref {
            // The entry was canceled or resolved after wait-any copied it.
            return true
        }
        device_impl := vk_device_get_impl(data.device)
        completed := false
        if vk_fence_wait_value(
            &device_impl.submitter.submission_fence,
            data.value,
            timeout_ns,
            &device_impl.submitter.mtx,
        ) {
            vk_submit_context_purge(&device_impl.submitter)
            completed = true
        }
        if temp_ref {
            vk_device_release_temp_ref(data.device)
        }
        return completed
    }
    return false
}

/*
Returns the debug label stored for `queue`.

The returned string is owned by the device label store and stays valid until
the label is replaced or the queue is released.
*/
vk_queue_get_label :: proc(queue: Queue, loc := #caller_location) -> string {
    impl := vk_queue_get_wrapper_impl(queue, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    return vk_label_get(&device_impl.labels, .Queue, pack_handle(impl.handle))
}

/*
Stores `label` for `queue` and mirrors it onto the Vulkan queue object.

The label store keeps its own copy, so callers may free or reuse `label` after
this returns.
*/
vk_queue_set_label :: proc(queue: Queue, label: string, loc := #caller_location) {
    impl := vk_queue_get_wrapper_impl(queue, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    vk_label_set(&device_impl.labels, .Queue, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(
        &device_impl.fp,
        .QUEUE,
        uintptr(device_impl.queue.graphics_queue),
        label,
        loc,
    )
}

/*
Returns nanoseconds per timestamp query tick, or zero when unsupported.

The adapter advertises `.Timestamp_Query` only when its graphics queue family
reports enough valid timestamp bits for WebGPU microsecond timestamps; without
that feature the period has no meaning and the API contract expects zero.
*/
@(require_results)
vk_queue_get_timestamp_period :: proc(queue: Queue, loc := #caller_location) -> f32 {
    impl := vk_queue_get_impl(queue, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
    if !has_features(adapter_impl.features[:], {.Timestamp_Query}) {
        return 0
    }
    return adapter_impl.vk_properties.limits.timestampPeriod
}

/*
Returns `nil` because Metal command queues do not exist on Vulkan.

Provided so generic code can query the native command queue on any backend.
*/
vk_queue_get_native_metal_command_queue :: proc(queue: Queue, loc := #caller_location) -> rawptr {
    _ = queue
    _ = loc
    return nil
}

/*
Flushes one deferred-write batch into a submission.

Holds `flush_mtx` across detach, submit and drain so only one batch is in
flight, while queue writes keep recording into the next batch under `mtx`.
Swapchain images touched by the batch get their pending acquire wait and
present-pool signal merged in here. The destination buffers and textures keep
their batch holds until a successful submission has been queued, staging
reservations are promoted to ring reclaims with the submitted value, and
staging buffers are released pinned to that exact submission.

Inputs:

- `pw`: Deferred-write state whose active batch is detached.
- `device`: Device owning the batch and submit context.
- `loc`: Caller location forwarded to lookups, submits and releases.

Returns:

- The submission handle for the flushed batch, or `{}` when there was no
  pending write or the submission was refused.
*/
vk_pending_writes_flush :: proc(
    pw: ^VK_Deferred_Writes,
    device: Device,
    loc := #caller_location,
) -> VK_Submit_Handle {
    // Serialize the detach -> submit -> drain window. Queue writes do not take
    // this lock, so recording overlaps the previous flush.
    sync.guard(&pw.flush_mtx)

    batch, pending := vk_deferred_writes_take_batch(pw, loc)
    if !pending {
        return {}
    }
    defer vk_deferred_writes_recycle_batch(pw, batch, loc)

    device_impl := vk_device_get_impl(device, loc)
    encoder_impl := vk_command_encoder_get_impl(batch.encoder, loc)

    // A queue write to a swapchain image still has to wait on its acquire and
    // signal the present pool. The batch texture array names every destination,
    // including any image whose tracker entry may already have retired; the
    // submit path deduplicates these against its own scan.
    extra_touches: VK_Swapchain_Touch_List
    for texture in batch.textures {
        if texture == {} {
            continue
        }
        texture_impl := dhm_get_if_valid(
            &device_impl.textures,
            unpack_handle(VK_Texture_Handle, texture.handle),
        )
        if texture_impl == nil || !texture_impl.is_swapchain {
            continue
        }
        touch := VK_Swapchain_Touch {
            surface = texture_impl.surface,
            image   = texture_impl.swapchain_index,
        }
        if !slice.contains(extra_touches[:], touch) {
            ensure(
                len(extra_touches) < VK_MAX_SWAPCHAIN_IMAGES,
                "too many swapchain images for one write batch",
                loc,
            )
            append(&extra_touches, touch)
        }
    }

    // The deferred encoder accumulates raw copy/transition commands; issue them
    // now, before the buffer is closed and submitted.
    vk_execute_pending(device, encoder_impl.cmdbuf, loc)

    // Claimed from the submit context and detached, so recording is single-owner.
    handle, submit_value := vk_submit_context_submit_extra_with_value(
        &device_impl.submitter,
        encoder_impl.cmdbuf,
        extra_touches[:],
        loc,
    )

    // The submission resolved every destination handle. Dropping the refs pins
    // the deferred destroy to this submission. The destination arrays stay
    // populated until `recycle_batch`, so `contains_buffer` keeps refusing
    // direct host writes until the flush has fully submitted.
    if handle != {} {
        for buffer in batch.buffers {
            if buffer == {} {
                continue
            }
            if dhm_get_if_valid(
                &device_impl.buffers,
                unpack_handle(VK_Buffer_Handle, buffer.handle),
            ) == nil {
                continue
            }
            vk_buffer_release_after(buffer, handle, loc)
        }
        for texture in batch.textures {
            if texture == {} {
                continue
            }
            if dhm_get_if_valid(
                &device_impl.textures,
                unpack_handle(VK_Texture_Handle, texture.handle),
            ) == nil {
                continue
            }
            vk_texture_release_after(texture, handle, loc)
        }
    } else {
        // Nothing was queued, so no submission will discharge the holds.
        for buffer in batch.buffers {
            if buffer == {} {
                continue
            }
            vk_queue_drop_buffer_write_hold(buffer, loc)
        }
        for texture in batch.textures {
            if texture == {} {
                continue
            }
            vk_queue_drop_texture_write_hold(texture, loc)
        }
    }

    // Staging reservations are promoted with the submission value that actually
    // consumes them. A refused submit promotes them with zero so the reaper can
    // return the rings to their live_count accounting immediately.
    vk_queue_promote_staging_reclaims(
        device_impl,
        batch.temp[:],
        handle != {} ? submit_value : 0,
    )
    for entry in batch.temp {
        switch t in entry {
        case Flushed_Staging_Buffer:
            vk_queue_release_staging_buffer_after(t.buffer, handle, loc)
        case VK_Staging_Reclaim:
        }
    }
    clear(&batch.temp)

    encoder_impl.is_encoding = false
    vk_command_encoder_release(batch.encoder, loc)
    batch.encoder = {}
    return handle
}

/*
Flushes every recorded host write on `device`.

Returns the submission handle, or an empty handle when nothing was recorded.
*/
@(require_results)
vk_queue_flush_pending_writes :: proc(
    device: Device,
    loc := #caller_location,
) -> VK_Submit_Handle {
    device_impl := vk_device_get_impl(device, loc)
    return vk_pending_writes_flush(&device_impl.queue.deferred_writes, device, loc)
}

/*
Flushes the pending host-write batch only when it targets `buffer`.

The whole batch is submitted, not just the matching write, because the batch
shares one scratch encoder. A buffer with no pending write leaves the batch
alone and reports `false`.

Inputs:

- `device`: Device whose pending writes are checked.
- `buffer`: Destination buffer to look for in the active batch.
- `loc`: Caller location forwarded to the flush.

Returns:

- `handle`: Submission handle when the batch was flushed, otherwise `{}`.
- `flushed`: Whether a batch was flushed.
*/
@(require_results)
vk_queue_flush_writes_for_buffer :: proc(
    device: Device,
    buffer: Buffer,
    loc := #caller_location,
) -> (
    handle: VK_Submit_Handle,
    flushed: bool,
) {
    device_impl := vk_device_get_impl(device, loc)
    if !vk_deferred_writes_contains_buffer(&device_impl.queue.deferred_writes, buffer) {
        return {}, false
    }
    return vk_pending_writes_flush(&device_impl.queue.deferred_writes, device, loc), true
}

/*
Submits `commands` after flushing any pending host writes.

Submission failures are reported through the device validation path and submit
nothing; the command buffers are consumed either way. See the public
`queue_submit` declaration for the full contract.
*/
vk_queue_submit :: proc(queue: Queue, commands: []Command_Buffer, loc := #caller_location) {
    _ = vk_queue_submit_impl(queue, commands, loc)
}

/*
Submits `commands` and returns an opaque submission index.

Pending host writes are submitted first; the returned index can be passed back
to `device_poll` to query this submission. Returns zero when neither commands
nor pending writes produced a submission.
*/
vk_queue_submit_for_index :: proc(
    queue: Queue,
    commands: []Command_Buffer,
    loc := #caller_location,
) -> Submission_Index {
    return vk_queue_submit_impl(queue, commands, loc)
}

/*
Claims the single allowed submission for `buf`.

Returns `false` when another submitter already claimed it. The flag stays set
even if submission later fails or is refused, matching WebGPU's invalidation
rule; the owning submit path clears it when the slot is reset for reuse.
*/
vk_submit_context_mark_submitted :: proc(
    self: ^VK_Submit_Context,
    buf: ^VK_Command_Buffer_Impl,
) -> bool {
    sync.guard(&self.mtx)
    if buf.submitted {
        return false
    }
    buf.submitted = true
    return true
}

/*
Validates and submits `commands` on `queue`.

Pending host writes are flushed first. Every command buffer must belong to the
queue's device and be submitted only once. A refused submission consumes each
active recording that this call newly claimed, cancelling it and dropping its
tracked references, but never touches a command buffer already owned by an
in-flight submission. On success each recording is handed to the submit context
in order and deferred resources are drained.

Inputs:

- `queue`: Queue receiving the submission.
- `commands`: Command buffers to submit in order; may be empty to flush writes.
- `loc`: Caller location forwarded to validation and submits.

Returns:

- The packed handle of the last submission queued, or the pending-write flush
  handle when no command buffer was submitted.
*/
vk_queue_submit_impl :: proc(
    queue: Queue,
    commands: []Command_Buffer,
    loc := #caller_location,
) -> Submission_Index {
    impl := vk_queue_get_impl(queue, loc)
    device_impl := vk_device_get_impl(impl.device, loc)

    // Host writes ride in their own submission ahead of the command buffers.
    last := vk_pending_writes_flush(&device_impl.queue.deferred_writes, impl.device, loc)

    valid := true
    // Track only the recordings this call newly claimed. A refused submission
    // must not steal tracker refs from a buffer already submitted elsewhere.
    VK_INLINE_SUBMIT_CMDBUFS :: 64
    claimed_storage: [VK_INLINE_SUBMIT_CMDBUFS]bool
    claimed: []bool
    if len(commands) <= VK_INLINE_SUBMIT_CMDBUFS {
        claimed = claimed_storage[:len(commands)]
    } else {
        claimed = make([]bool, len(commands), device_impl.allocator)
    }
    defer if len(commands) > VK_INLINE_SUBMIT_CMDBUFS {
        delete(claimed, device_impl.allocator)
    }

    for cmdbuf, index in commands {
        if cmdbuf == {} {
            gpu_report_validation_error(
                impl.device,
                "submit contains an invalid command buffer",
                loc,
            )
            valid = false
            continue
        }
        if slice.contains(commands[:index], cmdbuf) {
            gpu_report_validation_error(
                impl.device,
                "submit lists the same command buffer twice",
                loc,
            )
            valid = false
            continue
        }
        if cmdbuf.device != impl.device {
            gpu_report_validation_error(
                impl.device,
                "submitted command buffer belongs to another device",
                loc,
            )
            valid = false
            continue
        }
        if !dhm_is_valid(
            &device_impl.command_buffers,
            unpack_handle(VK_Command_Buffer_Handle, cmdbuf.handle),
        ) {
            gpu_report_validation_error(
                impl.device,
                "submit contains an invalid command buffer",
                loc,
            )
            valid = false
            continue
        }
        // The handle may be old enough that its slot was purged and reused.
        if !vk_command_buffer_is_current(cmdbuf, loc) {
            gpu_report_validation_error(
                impl.device,
                "command buffer has already been submitted",
                loc,
            )
            valid = false
            continue
        }
        cmdbuf_impl := vk_command_buffer_get_impl(cmdbuf, loc)
        if !vk_submit_context_mark_submitted(&device_impl.submitter, cmdbuf_impl) {
            gpu_report_validation_error(
                impl.device,
                "command buffer has already been submitted",
                loc,
            )
            valid = false
            continue
        }
        claimed[index] = true
    }

    live := true
    for cmdbuf, index in commands {
        // Only recordings this call claimed are actually candidates for
        // submission; already-submitted buffers must not be inspected while an
        // in-flight purge may be draining their tracker state.
        if !claimed[index] {
            continue
        }
        cmdbuf_impl := vk_command_buffer_get_impl(cmdbuf, loc)
        live = vk_command_buffer_resources_live(cmdbuf_impl, loc) && live
    }
    if !valid || !live {
        // A refused submission records nothing, but every recording this call
        // claimed still owns the refs it took while recording. Cancel those
        // active buffers so their refs and slots return; buffers from an
        // accepted submission keep their refs for the in-flight work.
        for cmdbuf, index in commands {
            if !claimed[index] {
                continue
            }
            cmdbuf_impl := vk_command_buffer_get_impl(cmdbuf, loc)
            vk_submit_context_cancel_active(&device_impl.submitter, cmdbuf_impl, loc)
        }
        return Submission_Index(vk_submit_handle_pack(last))
    }

    for cmdbuf in commands {
        if cmdbuf == {} {
            continue
        }
        cmdbuf_impl := vk_command_buffer_get_impl(cmdbuf, loc)
        handle := vk_submit_context_submit(&device_impl.submitter, cmdbuf_impl, loc)
        if handle == {} {
            // The submit context refused the recording after validation, for
            // example because its swapchain touches exceed the semaphore
            // budget. Consume it instead of leaving its slot active.
            vk_submit_context_cancel_active(&device_impl.submitter, cmdbuf_impl, loc)
            continue
        }
        last = handle
        cmdbuf_impl.submitted = true
        clear(&cmdbuf_impl.accel_builds)
    }

    vk_deferred_process(&device_impl.deferred, &device_impl.submitter, loc)
    return Submission_Index(vk_submit_handle_pack(last))
}

/*
Validates a host texture write before staging or recording it.

Unlike command-buffer copies, queue writes have no block-size offset alignment
and no 256-byte row-pitch requirement. The destination texture, mip level,
aspect, rectangle, compressed block alignment and complete data layout are
still checked against the texture's subresources and `data_len`. A zero-sized
write is a no-op once the basic texture checks pass, matching the other
backends.

Inputs:

- `device_impl`: Device owning the destination and reporting validation errors.
- `texture_impl`: Resolved destination texture implementation.
- `destination`: Texture subresource, origin and aspect to write.
- `data_layout`: Source offset, row pitch and image stride.
- `write_size`: Extent of the region in texels (or blocks for compressed formats).
- `data_len`: Number of bytes available in the source slice.
- `loc`: Caller location attached to validation errors.

Returns:

- `true` when the write is valid (or a zero-sized no-op), `false` otherwise.
*/
@(require_results)
vk_queue_write_texture_validate :: proc(
    device_impl: ^VK_Device_Impl,
    texture_impl: ^VK_Texture_Impl,
    destination: Texel_Copy_Texture_Info,
    data_layout: Texel_Copy_Buffer_Layout,
    write_size: Extent_3D,
    data_len: int,
    loc := #caller_location,
) -> bool {
    device := Device(device_impl)
    valid := gpu_validate(
        device,
        destination.texture.device == device,
        "write texture belongs to another device",
        loc,
    )
    valid &= gpu_validate(device, !texture_impl.destroyed, "write texture has been destroyed", loc)
    valid &= gpu_validate(
        device,
        .Copy_Dst in texture_impl.public_usage,
        "write texture requires the [Copy_Dst] usage",
        loc,
    )
    valid &= gpu_validate(
        device,
        texture_impl.sample_count == 1,
        "multisampled textures cannot be written from the host",
        loc,
    )
    if !valid {
        return false
    }

    // A zero-sized write is a no-op: do not demand strides or mip/aspect data
    // for rows that will never be touched.
    if write_size.width == 0 || write_size.height == 0 || write_size.depth_or_array_layers == 0 {
        return true
    }

    valid &= gpu_validate(
        device,
        destination.mip_level < texture_impl.num_levels,
        "write mip level is out of bounds",
        loc,
    )

    // Match the aspect against the format's actual aspects. Planes only exist
    // on multi-planar formats, depth/stencil aspects only on formats carrying
    // them, and `.All` cannot name a plane of a multi-planar image.
    format_aspects := texture_format_aspects_from(texture_impl.format)
    aspect_ok: bool
    switch destination.aspect {
    case .All:
        aspect_ok =
            !texture_format_is_multi_planar(texture_impl.format) &&
            texture_format_depth_stencil_copy_supported(
                texture_impl.format,
                destination.aspect,
                true,
            )
    case .Depth_Only:
        aspect_ok =
            .Depth in format_aspects &&
            texture_format_depth_stencil_copy_supported(
                texture_impl.format,
                destination.aspect,
                true,
            )
    case .Stencil_Only:
        aspect_ok =
            .Stencil in format_aspects &&
            texture_format_depth_stencil_copy_supported(
                texture_impl.format,
                destination.aspect,
                true,
            )
    case .Plane0:
        aspect_ok = .Plane0 in format_aspects
    case .Plane1:
        aspect_ok = .Plane1 in format_aspects
    case .Plane2:
        aspect_ok = .Plane2 in format_aspects
    }
    valid &= gpu_validate(
        device,
        aspect_ok,
        "write aspect is not valid for the texture format",
        loc,
    )
    if !valid {
        return false
    }

    mip_width := max(u32(1), u32(texture_impl.vk_extent.width) >> destination.mip_level)
    mip_height := max(u32(1), u32(texture_impl.vk_extent.height) >> destination.mip_level)
    mip_depth := max(u32(1), u32(texture_impl.vk_extent.depth) >> destination.mip_level)

    // Widen before adding so large origins cannot wrap around u32 bounds.
    origin_x_end := u64(destination.origin.x) + u64(write_size.width)
    origin_y_end := u64(destination.origin.y) + u64(write_size.height)
    valid &= gpu_validate(
        device,
        origin_x_end <= u64(mip_width) && origin_y_end <= u64(mip_height),
        "write rectangle is out of bounds",
        loc,
    )
    origin_z_end := u64(destination.origin.z) + u64(write_size.depth_or_array_layers)
    if texture_impl.dimension == .D3 {
        valid &= gpu_validate(
            device,
            origin_z_end <= u64(mip_depth),
            "write depth is out of bounds",
            loc,
        )
    } else {
        valid &= gpu_validate(
            device,
            origin_z_end <= u64(texture_impl.num_layers),
            "write layers are out of bounds",
            loc,
        )
    }

    block_width, block_height := texture_format_block_dimensions(texture_impl.format)
    block_size := texture_format_block_copy_size(texture_impl.format, destination.aspect)
    width_blocks := (u64(write_size.width) + u64(block_width - 1)) / u64(block_width)
    height_blocks := (u64(write_size.height) + u64(block_height - 1)) / u64(block_height)
    layers := u64(write_size.depth_or_array_layers)
    bytes_in_last_row := width_blocks * u64(block_size)

    if texture_format_is_compressed(texture_impl.format) {
        valid &= gpu_validate(
            device,
            destination.origin.x % block_width == 0 &&
            destination.origin.y % block_height == 0 &&
            write_size.width % block_width == 0 &&
            write_size.height % block_height == 0,
            "compressed write rectangle must be block aligned",
            loc,
        )
    }

    offset := u64(data_layout.offset)
    valid &= gpu_validate(
        device,
        offset <= u64(data_len),
        "write data offset is out of bounds",
        loc,
    )

    defined_pitch :=
        data_layout.bytes_per_row != 0 && data_layout.bytes_per_row != COPY_STRIDE_UNDEFINED
    defined_rows :=
        data_layout.rows_per_image != 0 && data_layout.rows_per_image != COPY_STRIDE_UNDEFINED

    bytes_per_row := u64(data_layout.bytes_per_row)
    if !defined_pitch {
        valid &= gpu_validate(
            device,
            height_blocks <= 1 && layers <= 1,
            "write bytesPerRow is required for a multi-row or multi-layer write",
            loc,
        )
        bytes_per_row = bytes_in_last_row
    } else {
        valid &= gpu_validate(
            device,
            bytes_per_row >= bytes_in_last_row,
            "write bytesPerRow is smaller than a row",
            loc,
        )
    }

    rows_per_image := u64(data_layout.rows_per_image)
    if !defined_rows {
        valid &= gpu_validate(
            device,
            layers <= 1,
            "write rowsPerImage is required for a multi-image write",
            loc,
        )
        rows_per_image = height_blocks
    } else {
        valid &= gpu_validate(
            device,
            rows_per_image >= height_blocks,
            "write rowsPerImage is smaller than the write height",
            loc,
        )
    }

    if valid {
        // u128 keeps the layout size check exact even for maximal u32 strides.
        required := u128(offset)
        if layers > 1 {
            required += u128(bytes_per_row) * u128(rows_per_image) * u128(layers - 1)
        }
        if height_blocks > 1 {
            required += u128(bytes_per_row) * u128(height_blocks - 1)
        }
        required += u128(bytes_in_last_row)
        valid &= gpu_validate(
            device,
            required <= u128(data_len),
            "write data is too small for the layout",
            loc,
        )
    }

    return valid
}

/*
Copies host bytes into a texture through staging and the next submission.

The texture destination is validated first, then the source is copied row by
row into a staging ring reservation, flushed to device-visible memory, and
recorded as a copy and transition in the deferred-write scratch encoder. The
caller may reuse `data` immediately; the actual GPU copy is submitted with the
next flush or queue submit. Zero-sized writes are no-ops.

Inputs:

- `queue`: Queue that will own the deferred copy.
- `destination`: Destination texture, mip level, origin and aspect.
- `data`: Source bytes laid out according to `data_layout`.
- `data_layout`: Source offset, row pitch and image stride.
- `write_size`: Extent of the region to write in texels (or blocks).
- `loc`: Caller location forwarded to validation, staging and recording.
*/
vk_queue_write_texture :: proc(
    queue: Queue,
    destination: Texel_Copy_Texture_Info,
    data: []u8,
    data_layout: Texel_Copy_Buffer_Layout,
    write_size: Extent_3D,
    loc := #caller_location,
) {
    impl := vk_queue_get_impl(queue, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    if destination.texture == {} {
        gpu_report_validation_error(impl.device, "write texture is not a live texture", loc)
        return
    }
    if destination.texture.device != impl.device {
        gpu_report_validation_error(impl.device, "write texture belongs to another device", loc)
        return
    }
    texture_impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(VK_Texture_Handle, destination.texture.handle),
    )
    if texture_impl == nil {
        gpu_report_validation_error(impl.device, "write texture is not a live texture", loc)
        return
    }

    if !vk_queue_write_texture_validate(
        device_impl,
        texture_impl,
        destination,
        data_layout,
        write_size,
        len(data),
        loc,
    ) {
        return
    }

    if write_size.width == 0 || write_size.height == 0 || write_size.depth_or_array_layers == 0 {
        return
    }

    // 3D textures pack depth slices in one layer; layers count slices here.
    is_3d := texture_impl.dimension == .D3

    block_width, block_height := texture_format_block_dimensions(texture_impl.format)
    width_in_blocks := write_size.width / block_width
    height_in_blocks := write_size.height / block_height

    block_size := texture_format_block_copy_size(texture_impl.format, destination.aspect)
    bytes_in_last_row := width_in_blocks * block_size

    bytes_per_row := data_layout.bytes_per_row
    if bytes_per_row == 0 || bytes_per_row == COPY_STRIDE_UNDEFINED {
        bytes_per_row = bytes_in_last_row
    }

    rows_per_image := data_layout.rows_per_image
    if rows_per_image == 0 || rows_per_image == COPY_STRIDE_UNDEFINED {
        rows_per_image = height_in_blocks
    }

    // Staging row pitch must align to block size and driver pitch.
    pitch_alignment := math.lcm(
        max(u64(1), device_impl.alignments.buffer_copy_pitch),
        max(u64(1), u64(block_size)),
    )
    stage_bytes_per_row := u32(
        mem.align_forward_uint(uint(bytes_in_last_row), uint(pitch_alignment)),
    )

    // 3D uses one array layer with N slices; 2D arrays copy per layer.
    staging_slice_count := write_size.depth_or_array_layers
    array_layer_count := is_3d ? 1 : staging_slice_count

    stage_size := u64(stage_bytes_per_row) * u64(rows_per_image) * u64(staging_slice_count)

    reservation, reserved := vk_staging_reserve(device_impl, stage_size, u64(block_size), loc)
    if !reserved {
        gpu_report_error(
            Device(device_impl),
            .Out_Of_Memory,
            "failed to reserve staging memory for texture write",
            loc,
        )
        return
    }

    // Copy only the bytes each row actually occupies. Padding inside a row and
    // the trailing rows after the last written row are not part of the source
    // layout - WebGPU's required data length stops at the last byte of the last
    // written row, and a bulk copy of the whole aligned staging size would read
    // past the caller's buffer.
    for slice in 0 ..< u64(staging_slice_count) {
        rows_offset := slice * u64(rows_per_image)
        for row in 0 ..< u64(height_in_blocks) {
            source_row := rows_offset + row
            src_offset := u64(data_layout.offset) + source_row * u64(bytes_per_row)
            dst_offset := source_row * u64(stage_bytes_per_row)
            vk_staging_write(
                reservation,
                raw_data(data),
                src_offset,
                dst_offset,
                u64(bytes_in_last_row),
                loc,
            )
        }
    }
    vk_staging_flush(reservation, loc)

    deferred_writes := &device_impl.queue.deferred_writes

    // One scratch encoder: hold the lock while recording so concurrent
    // writes/unmaps can't interleave. Order: VK_Deferred_Writes -> device tracker.
    sync.guard(&deferred_writes.mtx)

    encoder := vk_deferred_writes_activate_locked(deferred_writes, loc)
    encoder_impl := vk_command_encoder_get_impl(encoder, loc)

    vk_deferred_writes_ring_ready_locked(deferred_writes, reservation.ring)

    // Move destination to `Copy_Dst` in this batch's transcript. The device
    // tracker advances in submission order at submit, where the initial barrier
    // is prepended ahead of the copy.
    base_layer := is_3d ? 0 : destination.origin.z
    selector := Texture_Selector {
        mip_start   = destination.mip_level,
        mip_count   = 1,
        layer_start = base_layer,
        layer_count = array_layer_count,
    }

    texture_tracker_set_single(
        &encoder_impl.cmdbuf.tracker.textures,
        vk_tracked_texture(destination.texture, texture_impl),
        selector,
        {.Copy_Dst},
    )
    for &transition in encoder_impl.cmdbuf.tracker.textures.temp {
        cmd := command_allocator_allocate(
            &encoder_impl.cmdbuf.commands,
            Transition_Texture_Cmd,
            loc,
        )
        cmd.texture = transition.texture
        cmd.selector = Image_Subresource_Range {
            aspect            = destination.aspect,
            base_mip_level    = transition.selector.mip_start,
            mip_level_count   = transition.selector.mip_count,
            base_array_layer  = transition.selector.layer_start,
            array_layer_count = transition.selector.layer_count,
        }
        cmd.state_from = transition.from
        cmd.state_to = transition.to
        cmd.force_barrier = transition.from != TEXTURE_USES_UNKNOWN
    }
    texture_tracker_clear_pending(&encoder_impl.cmdbuf.tracker.textures)

    // One region covers all layers: contiguous from base_layer with identical
    // extents, and the explicit row pitch/height stride matches Vulkan's
    // per-layer offset rule. 3D keeps depth slices in a single layer.
    cmd := command_allocator_allocate(
        &encoder_impl.cmdbuf.commands,
        Copy_Buffer_To_Texture_Cmd,
        loc,
    )
    cmd.src = Texel_Copy_Buffer_Info {
        buffer = reservation.ring.buffer,
        layout = {
            offset         = reservation.offset,
            bytes_per_row  = stage_bytes_per_row,
            rows_per_image = rows_per_image,
        },
    }
    layer_dst := destination
    if !is_3d {
        layer_dst.origin.z = base_layer
    }
    cmd.dst = layer_dst
    cmd.size = Extent_3D {
        width                 = write_size.width,
        height                = write_size.height,
        depth_or_array_layers = is_3d ? write_size.depth_or_array_layers : array_layer_count,
    }

    vk_deferred_writes_insert_texture_locked(deferred_writes, destination.texture)
    vk_deferred_writes_defer_staging_locked(deferred_writes, reservation)
}

/*
Writes a buffer through CPU access when that is safely observable.

Host-visible buffers with no pending deferred write qualify, but only while the
queue is idle: a direct CPU write must not race a submission that can still
read the buffer. Buffer-specific submission tracking would be more precise;
requiring an idle queue is the conservative version. Returns `false` when the
caller must stage instead.

Inputs:

- `device_impl`: Device owning the buffer and submit context.
- `buffer`: Public handle used for mapping and unmap tracking.
- `buffer_impl`: Resolved buffer implementation.
- `offset`: Byte offset of the write inside the buffer.
- `data`: Source bytes to copy.
- `size`: Number of bytes to copy; must be non-zero.
- `loc`: Caller location forwarded to map, copy and unmap helpers.

Returns:

- `true` when the bytes were written directly, `false` when staging is needed.
*/
@(require_results)
vk_queue_try_write_buffer_host_visible :: proc(
    device_impl: ^VK_Device_Impl,
    buffer: Buffer,
    buffer_impl: ^VK_Buffer_Impl,
    offset: u64,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> bool {
    if .HOST_VISIBLE not_in buffer_impl.vk_mem_flags {
        return false
    }
    if vk_deferred_writes_contains_buffer(&device_impl.queue.deferred_writes, buffer) {
        return false
    }
    last_submit := vk_submit_context_get_last_submit_handle(&device_impl.submitter)
    if !vk_submit_context_is_ready(&device_impl.submitter, last_submit) {
        return false
    }

    temporary_map := buffer_impl.mapped_ptr == nil
    mapped := buffer_impl.mapped_ptr
    if temporary_map {
        mapped = vk_buffer_map_sync(buffer, .Write, 0, WHOLE_MAP_SIZE, loc)
        if mapped == nil {
            return false
        }
    }

    destination := rawptr(uintptr(mapped) + uintptr(offset))
    mem.copy(destination, data, int(size))
    if temporary_map {
        // Unmap flushes non-coherent mappings over the whole allocation.
        vk_buffer_unmap(buffer, loc)
    } else if !buffer_impl.is_coherent {
        vk_buffer_flush_mapped_ranges(buffer, uint(offset), size, loc)
    }
    // The write defined this byte range even though it bypassed the GPU.
    buffer_init_tracker_mark_initialized(&buffer_impl.init, offset, offset + u64(size))
    return true
}

/*
Copies `size` bytes from `data` into `buffer` at `offset`.

The buffer must be live on this device, have the `Copy_Dst` usage and be
unmapped. Offset and size must be multiples of 4 and lie inside the visible
buffer size. Host-visible buffers with an idle queue and no pending write take
a direct CPU path; everything else is staged into a staging ring and copied by
the next queue submission. The caller may reuse `data` immediately.

Inputs:

- `queue`: Queue owning the deferred copy.
- `buffer`: Destination buffer handle.
- `offset`: Byte offset inside the buffer.
- `data`: Source bytes; must be non-nil when `size` is non-zero.
- `size`: Number of bytes to write.
- `loc`: Caller location forwarded to validation and staging.
*/
vk_queue_write_buffer_raw :: proc(
    queue: Queue,
    buffer: Buffer,
    offset: u64,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := vk_queue_get_impl(queue, loc)
    device_impl := vk_device_get_impl(impl.device, loc)

    if buffer == {} {
        gpu_report_validation_error(impl.device, "write buffer is not a live buffer", loc)
        return
    }
    if buffer.device != impl.device {
        gpu_report_validation_error(impl.device, "write buffer belongs to another device", loc)
        return
    }
    if !dhm_is_valid(&device_impl.buffers, unpack_handle(VK_Buffer_Handle, buffer.handle)) {
        gpu_report_validation_error(impl.device, "write buffer is not a live buffer", loc)
        return
    }
    buffer_impl := vk_buffer_get_impl(buffer, loc)
    if buffer_impl.destroyed {
        gpu_report_validation_error(impl.device, "write buffer has been destroyed", loc)
        return
    }
    if .Copy_Dst not_in buffer_impl.public_usage {
        gpu_report_validation_error(impl.device, "write buffer requires the [Copy_Dst] usage", loc)
        return
    }
    if !vk_buffer_is_unmapped(buffer_impl) {
        gpu_report_validation_error(impl.device, "cannot write a mapped buffer", loc)
        return
    }
    if offset % 4 != 0 || u64(size) % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "write_buffer offset and size must be 4-byte aligned",
            loc,
        )
        return
    }
    if offset > buffer_impl.visible_size || u64(size) > buffer_impl.visible_size - offset {
        gpu_report_validation_error(impl.device, "write_buffer range is out of bounds", loc)
        return
    }
    if size == 0 {
        return
    }
    if data == nil {
        gpu_report_validation_error(impl.device, "write buffer data is nil", loc)
        return
    }

    if vk_queue_try_write_buffer_host_visible(
        device_impl,
        buffer,
        buffer_impl,
        offset,
        data,
        size,
        loc,
    ) {
        return
    }

    reservation, reserved := vk_staging_reserve(device_impl, u64(size), 4, loc)
    if !reserved {
        gpu_report_error(
            Device(device_impl),
            .Out_Of_Memory,
            "failed to reserve staging memory for buffer write",
            loc,
        )
        return
    }
    vk_staging_write(reservation, data, 0, 0, u64(size), loc)
    vk_staging_flush(reservation, loc)

    // One scratch encoder serializes recording; order is deferred writes ->
    // device tracker -> command buffer. The copy command is drained at flush.
    deferred_writes := &device_impl.queue.deferred_writes
    sync.guard(&deferred_writes.mtx)

    encoder := vk_deferred_writes_activate_locked(deferred_writes, loc)
    vk_deferred_writes_ring_ready_locked(deferred_writes, reservation.ring)
    vk_command_encoder_copy_buffer_internal(
        encoder,
        reservation.ring.buffer,
        reservation.offset,
        buffer,
        offset,
        u64(size),
        loc,
    )
    vk_deferred_writes_insert_buffer_locked(deferred_writes, buffer)
    vk_deferred_writes_defer_staging_locked(deferred_writes, reservation)
}

/*
Polls `device` for completed work.

With `wait = true`, blocks until the submission named by `submission_index`
completes, or until all in-flight work completes when the pointer is nil/zero.
With `wait = false`, checks without blocking and purges completed submissions
when the target is ready so slots, staging rings and deferred resources are
released. A nil submission index covers every submission.

Inputs:

- `device`: Device to poll.
- `wait`: Whether to block until completion.
- `submission_index`: Optional index returned by `queue_submit_for_index`.
- `loc`: Caller location forwarded to waits and purges.

Returns:

- `true` when the requested submission or all in-flight work has completed.
*/
vk_device_poll :: proc(
    device: Device,
    wait: bool,
    submission_index: ^Submission_Index,
    loc := #caller_location,
) -> bool {
    impl := vk_device_get_impl(device, loc)
    submitter := &impl.submitter

    if submission_index != nil && submission_index^ != 0 {
        handle := vk_submit_handle_unpack(u64(submission_index^))
        if wait {
            return vk_submit_context_wait_timeout(submitter, handle, max(u64), loc)
        }
        ready := vk_submit_context_is_ready(submitter, handle, loc = loc)
        if ready {
            // Observing completion here should release completed work now
            // instead of waiting for the next submit or full-device purge.
            vk_submit_context_purge(submitter, loc)
        }
        return ready
    }

    if wait {
        vk_submit_context_wait_all(submitter, loc)
        return true
    }

    vk_submit_context_purge(submitter, loc)
    last_submit := vk_submit_context_get_last_submit_handle(submitter)
    return vk_submit_context_is_ready(submitter, last_submit, loc = loc)
}

/*
Returns `nil` because Vulkan devices have no native Metal device.

Provided so generic code can query the native device on any backend.
*/
vk_device_get_native_metal_device :: proc(device: Device, loc := #caller_location) -> rawptr {
    _ = device
    _ = loc
    return nil
}

/*
Increments the reference count of `queue`.

Each caller that releases its handle must balance this with `queue_release`.
*/
vk_queue_add_ref :: proc(queue: Queue, loc := #caller_location) {
    impl := vk_queue_get_wrapper_impl(queue, loc)
    add_ref(impl, loc)
}

/*
Releases one reference to `queue`, retiring the wrapper at zero.

Empty, stale and already-released handles are ignored so cleanup code can
release unconditionally, matching the other backends.
*/
vk_queue_release :: proc(queue: Queue, loc := #caller_location) {
    if queue == {} {
        return
    }
    device_impl := vk_device_get_impl(queue.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.queues,
        unpack_handle(VK_Queue_Handle, queue.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        vk_label_remove(&device_impl.labels, .Queue, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.queues, impl.handle)
    }
}

// -----------------------------------------------------------------------------
// Submission fence
// -----------------------------------------------------------------------------

/*
Which mechanism the submission fence uses to track completed submissions.

`Timeline_Semaphore` is one device-wide timeline semaphore whose counter is the
submission value. `Fence_Pool` uses one `VkFence` per in-flight submission and
is the Vulkan 1.0 fallback when timeline semaphores are unavailable.
*/
VK_Fence_Kind :: enum {
    Timeline_Semaphore,
    Fence_Pool,
}

/*
Device-wide submission completion tracker.

The timeline arm owns one `VkSemaphore` that every submission signals with its
monotonic submission value. The fence-pool arm owns a reusable list of
`VkFence` objects plus the active entries ordered by submission value; both
arms answer completion queries with the highest contiguous completed value.
*/
VK_Fence :: struct {
    device:         Device,
    kind:           VK_Fence_Kind,
    timeline:       vk.Semaphore,
    last_completed: u64,

    // FENCE_POOL arm.
    all_fences:   [dynamic]^VK_Fence_Pool_Fence,
    active:       [dynamic]VK_Fence_Entry,
    free_fences:  [dynamic]^VK_Fence_Pool_Fence,
    // Reset batch, reused across maintenance passes.
    reset_fences: [dynamic]vk.Fence,
}

/*
One heap-allocated fence in the fence-pool arm.

Keeping fences individually allocated keeps their addresses stable while the
all-fences list grows, so active entries can point at them directly.
*/
VK_Fence_Pool_Fence :: struct {
    vk_fence: vk.Fence,
}

/*
An active submission fence in the fence-pool arm.

`value` is the submission value the fence was armed for; entries are kept in
ascending value order.
*/
VK_Fence_Entry :: struct {
    fence: ^VK_Fence_Pool_Fence,
    value: u64,
}

/*
Creates one unsignaled fence for the fence-pool arm.

The fence is allocated from the device allocator and stored on the device's
`all_fences` list by the caller. Creation failure is fatal through `vk_check`.

Inputs:

- `device_impl`: Device owning the fence and its allocator.
- `loc`: Caller location attached to creation failures.

Returns:

- The new pooled fence wrapper.
*/
@(require_results)
vk_fence_pool_create :: proc(
    device_impl: ^VK_Device_Impl,
    loc := #caller_location,
) -> ^VK_Fence_Pool_Fence {
    fence := new(VK_Fence_Pool_Fence, device_impl.allocator)
    create_info := vk.FenceCreateInfo {
        sType = .FENCE_CREATE_INFO,
    }
    vk_check(
        device_impl.fp.CreateFence(device_impl.vk_device, &create_info, nil, &fence.vk_fence),
        loc = loc,
    )
    return fence
}

/*
Selects which submission fence arm `device` should use.

Timeline semaphores are used when the adapter supports them on Vulkan 1.2+;
older or unsupported adapters fall back to the fence pool. The
`VK_GPU_FORCE_FENCE_POOL` environment variable forces the pool arm for testing
both paths.
*/
@(require_results)
vk_fence_select_kind :: proc(device: Device, loc := #caller_location) -> VK_Fence_Kind {
    device_impl := vk_device_get_impl(device, loc)
    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)

    if !adapter_impl.caps.timeline_semaphores ||
       adapter_impl.vk_properties.apiVersion < vk.API_VERSION_1_2 {
        return .Fence_Pool
    }
    // Dev-only overrides so both arms can be exercised.
    if value, forced := os.lookup_env("VK_GPU_FORCE_FENCE_POOL", context.allocator); forced {
        delete(value, context.allocator)
        return .Fence_Pool
    }
    return .Timeline_Semaphore
}

/*
Initializes the submission fence for `device`.

The timeline arm creates a timeline semaphore starting at counter zero; the
fence-pool arm pre-creates four fences so the first frames do not pay
allocation and fence creation per submit. Both arms reserve their bookkeeping
arrays from the device allocator.

Inputs:

- `self`: Fence state to initialize; must be zeroed or freshly owned.
- `device`: Device that owns the fence objects.
- `kind`: Submission fence arm selected for the device.
- `loc`: Caller location forwarded to object creation.
*/
vk_fence_init :: proc(
    self: ^VK_Fence,
    device: Device,
    kind: VK_Fence_Kind,
    loc := #caller_location,
) {
    self.device = device
    self.kind = kind

    device_impl := vk_device_get_impl(device, loc)
    self.all_fences.allocator = device_impl.allocator
    self.active.allocator = device_impl.allocator
    self.free_fences.allocator = device_impl.allocator
    self.reset_fences.allocator = device_impl.allocator
    reserve(&self.all_fences, 4)
    reserve(&self.active, 4)
    reserve(&self.reset_fences, 16)

    if kind != .Timeline_Semaphore {
        // Pre-create the common in-flight depth so the first frames do not pay
        // `new` + `vkCreateFence` per submission. Deeper pipelines grow the
        // pool in `vk_fence_arm_submission`.
        for _ in 0 ..< 4 {
            fence := vk_fence_pool_create(device_impl, loc)
            append(&self.all_fences, fence)
            append(&self.free_fences, fence)
        }
        return
    }

    // The counter starts at 0 and only counts up: submission N signals N and
    // nothing resets it.
    type_info := vk.SemaphoreTypeCreateInfo {
        sType         = .SEMAPHORE_TYPE_CREATE_INFO,
        semaphoreType = .TIMELINE,
        initialValue  = 0,
    }
    create_info := vk.SemaphoreCreateInfo {
        sType = .SEMAPHORE_CREATE_INFO,
        pNext = &type_info,
    }
    vk_check(
        device_impl.fp.CreateSemaphore(device_impl.vk_device, &create_info, nil, &self.timeline),
        loc = loc,
    )
}

/*
Arms `value` for the submission currently being built.

On the timeline arm this appends a signal for the timeline semaphore carrying
`value` to `signal_semaphores`. On the fence-pool arm it takes a free pooled
fence or creates a new one, records it as active for `value`, and returns the
raw `VkFence` to pass to `QueueSubmit`.

Inputs:

- `self`: Initialized submission fence.
- `value`: Monotonic submission value being armed.
- `signal_semaphores`: Signal list receiving the timeline semaphore on that arm.
- `loc`: Caller location forwarded to fence creation.

Returns:

- The fence to submit with, or `{}` on the timeline arm.
*/
vk_fence_arm_submission :: proc(
    self: ^VK_Fence,
    value: u64,
    signal_semaphores: ^VK_Semaphore_List,
    loc := #caller_location,
) -> vk.Fence {
    if self.kind == .Timeline_Semaphore {
        vk_semaphore_list_push_signal(signal_semaphores, self.timeline, value)
        return {}
    }

    device_impl := vk_device_get_impl(self.device, loc)

    fence: ^VK_Fence_Pool_Fence
    if len(self.free_fences) > 0 {
        fence = self.free_fences[len(self.free_fences) - 1]
        resize(&self.free_fences, len(self.free_fences) - 1)
    } else {
        fence = vk_fence_pool_create(device_impl, loc)
        append(&self.all_fences, fence)
    }

    append(&self.active, VK_Fence_Entry{fence = fence, value = value})
    return fence.vk_fence
}

/*
Returns the highest submission value known to have completed.

The fence-pool arm polls only active fences later than the last completion and
stops at the first fence that is not ready, since one queue completes in order.
The timeline arm reads the semaphore counter. A non-success Vulkan result means
the device is gone; every outstanding submission then counts as complete,
which is what Vulkan declares on loss.

Inputs:

- `self`: Submission fence to query.
- `loc`: Caller location forwarded to device lookup.

Returns:

- Highest contiguous completed submission value, or `max(u64)` on device loss.
*/
vk_fence_get_value :: proc "contextless" (self: ^VK_Fence, loc := #caller_location) -> u64 {
    device_impl := vk_device_get_impl(self.device, loc)

    if self.kind != .Timeline_Semaphore {
        // Ascending values: poll only fences later than the last completion.
        latest := self.last_completed
        for entry in self.active {
            if entry.value <= latest {
                continue
            }
            status := device_impl.fp.GetFenceStatus(device_impl.vk_device, entry.fence.vk_fence)
            if status == .NOT_READY {
                // Submissions complete in order on one queue, so a fence that
                // is not ready proves every later entry is not ready either.
                break
            }
            if status != .SUCCESS {
                return max(u64)
            }
            latest = entry.value
        }
        return latest
    }

    value: u64
    result := device_impl.fp.GetSemaphoreCounterValue(device_impl.vk_device, self.timeline, &value)
    if result != .SUCCESS {
        return max(u64)
    }
    return value
}

/*
Blocks until `value` is signaled, waiting at most `timeout_ns`.

`max(u64)` waits forever. Returns `false` only on timeout; a lost device answers
`true`, because the work can never signal but the API contract treats it as
finished. The fence-pool arm holds the shared submit-context lock across the
blocking wait so maintenance cannot recycle the fence while it is waited on.

Inputs:

- `self`: Submission fence to wait on.
- `value`: Submission value that must complete.
- `timeout_ns`: Timeout in nanoseconds, or `max(u64)` to wait indefinitely.
- `lock`: Submit-context mutex guarding the fence-pool active list.
- `loc`: Caller location forwarded to device lookup.

Returns:

- `true` when `value` completed or the device was lost, `false` on timeout.
*/
@(require_results)
vk_fence_wait_value :: proc(
    self: ^VK_Fence,
    value: u64,
    timeout_ns: u64,
    lock: ^sync.RW_Mutex,
    loc := #caller_location,
) -> bool {
    if self.kind != .Timeline_Semaphore {
        // `active` and `last_completed` are owned by the submit context. Hold
        // the shared lock across the wait so `arm`/`maintain` cannot recycle the
        // fence while we are waiting on it. The fence is already submitted, so
        // blocking new submitters cannot prevent it from signalling.
        sync.shared_guard(lock)
        if value <= self.last_completed {
            return true
        }
        device_impl := vk_device_get_impl(self.device, loc)
        // Ascending values: the first fence reaching `value` proves the rest.
        for entry in self.active {
            if entry.value < value {
                continue
            }
            result := device_impl.fp.WaitForFences(
                device_impl.vk_device,
                1,
                &entry.fence.vk_fence,
                true,
                timeout_ns,
            )
            if result == .TIMEOUT {
                return false
            }
            // Lost device counts as done, like the timeline arm.
            return true
        }
        return false
    }

    device_impl := vk_device_get_impl(self.device, loc)
    semaphores := [1]vk.Semaphore{self.timeline}
    values := [1]u64{value}
    wait_info := vk.SemaphoreWaitInfo {
        sType          = .SEMAPHORE_WAIT_INFO,
        semaphoreCount = 1,
        pSemaphores    = &semaphores[0],
        pValues        = &values[0],
    }
    result := device_impl.fp.WaitSemaphores(device_impl.vk_device, &wait_info, timeout_ns)
    if result == .TIMEOUT {
        return false
    }
    return true
}

/*
Recycles the pool fences that signaled and remembers how far the pool is
complete.

The caller holds the submit-context mutex. Retired fences are collected into
the reusable reset batch and reset for reuse; without this maintenance pass the
pool would allocate a new fence for every submission. A lost device ignores
reset failures because its fences die with it.
*/
vk_fence_maintain :: proc(self: ^VK_Fence, loc := #caller_location) {
    if self.kind != .Fence_Pool {
        return
    }

    device_impl := vk_device_get_impl(self.device, loc)
    latest := vk_fence_get_value(self, loc)

    base_free := len(self.free_fences)
    for len(self.active) > 0 && self.active[0].value <= latest {
        append(&self.free_fences, self.active[0].fence)
        ordered_remove(&self.active, 0)
    }

    // Only the fences retired now need resetting; the rest were reset when
    // they were retired.
    retired := len(self.free_fences) - base_free
    if retired > 0 {
        clear(&self.reset_fences)
        for i in 0 ..< retired {
            append(&self.reset_fences, self.free_fences[base_free + i].vk_fence)
        }
        result := device_impl.fp.ResetFences(
            device_impl.vk_device,
            u32(retired),
            raw_data(self.reset_fences[:]),
        )
        // A lost device cannot reset fences; they die with it.
        _ = result
    }

    self.last_completed = latest
}

/*
Destroys the submission fence's Vulkan objects and bookkeeping arrays.

The device must already be idle and drained. The fence-pool arm destroys every
pooled fence and frees its wrapper; the timeline arm destroys its semaphore.
*/
vk_fence_destroy :: proc(self: ^VK_Fence, loc := #caller_location) {
    device_impl := vk_device_get_impl(self.device, loc)

    if self.kind == .Fence_Pool {
        for fence in self.all_fences {
            if fence.vk_fence != {} {
                device_impl.fp.DestroyFence(device_impl.vk_device, fence.vk_fence, nil)
            }
            free(fence, device_impl.allocator)
        }
    } else if self.timeline != {} {
        device_impl.fp.DestroySemaphore(device_impl.vk_device, self.timeline, nil)
        self.timeline = {}
    }

    delete(self.all_fences)
    delete(self.active)
    delete(self.free_fences)
    delete(self.reset_fences)
}

// -----------------------------------------------------------------------------
// Submit Context
// -----------------------------------------------------------------------------

/*
Identifies one submission by command-buffer slot and slot generation.

`buffer_index` selects the slot in the submit context and `submit_id` is the
generation assigned when that slot was acquired. Comparing both lets stale
handles resolve as already finished instead of waiting on a recycled slot.
*/
VK_Submit_Handle :: struct {
    buffer_index: u32,
    submit_id:    u32,
}

/*
Packs a submission handle into one atomic-friendly 64-bit value.

Lock-free: purge holds `mtx` while resetting slots, which routes back through
this helper, so taking `mtx` here would self-deadlock (RW_Mutex is not
recursive). `buffer_index` sits in the low 32 bits and `submit_id` in the high
32 bits.
*/
@(require_results)
vk_submit_handle_pack :: #force_inline proc "contextless" (h: VK_Submit_Handle) -> u64 {
    return u64(h.buffer_index) | (u64(h.submit_id) << 32)
}

/*
Unpacks a 64-bit value produced by `vk_submit_handle_pack`.

The inverse keeps `Submission_Index` values opaque to callers while internal
poll and deferred-release paths can recover the slot and generation.
*/
@(require_results)
vk_submit_handle_unpack :: #force_inline proc "contextless" (v: u64) -> VK_Submit_Handle {
    return VK_Submit_Handle{buffer_index = u32(v & 0xFFFFFFFF), submit_id = u32(v >> 32)}
}

/*
Per-device submission context for the single queue.

The context owns the command-buffer slot array, the submission fence, the
semaphore chain, pending swapchain acquire waits, queued work-done futures and
the reclaimed-resource batch pool. Slots move between the free stack, active
recording and the in-flight list; resources tracked by a recording are drained
into a reclaim batch when its submission value completes. `mtx` guards slot
bookkeeping, the semaphore chain and fence state, while `buffer_available_mtx`
and its condition variable wake encoders waiting for a free slot.
*/
VK_Submit_Context :: struct {
    buffers: [MAX_COMMAND_BUFFERS]VK_Command_Buffer_Impl,

    device:             Device,
    queue:              vk.Queue,
    queue_family_index: u32,

    last_submit_handle: VK_Submit_Handle,
    // Packed `VK_Submit_Handle`, atomically accessed; see `vk_submit_handle_pack`.
    next_submit_handle: u64,

    // Intra-queue chain: signaled by the previous submit, waited by the next.
    last_submit_semaphore: vk.SemaphoreSubmitInfo,
    // Pending acquire waits keyed by (surface, image). The first submit touching
    // an image consumes its entry. Surface lock ranks above submitter lock.
    pending_acquires:      [dynamic]VK_Pending_Acquire,

    available_command_buffers: u32,
    submit_counter:            u32,
    // Strictly increasing value signaled by each submission; independent of
    // `submit_counter`, which identifies slots/generations.
    next_submission_value:     u64,
    submission_fence:          VK_Fence,

    allocator: runtime.Allocator,
    in_flight: [dynamic]^VK_Command_Buffer_Impl,

    // `queue_on_submitted_work_done` futures waiting on a submission value.
    work_done: [dynamic]VK_Work_Done_Entry,

    reclaim_pool:     [dynamic]^VK_Submit_Context_Reclaim_Batch,
    // Guards only the pool's pointer list, never held across release calls.
    reclaim_pool_mtx: sync.Mutex,

    // Guards slot bookkeeping and the semaphore chain. Released for recording
    // (parallel encoders) and blocking waits. Held across QueueSubmit/Present.
    mtx:                   sync.RW_Mutex,
    buffer_available_mtx:  sync.Mutex,
    buffer_available_cond: sync.Cond,
    // Free-slot indices, mirroring `vk_cmdbuf == {}` purged or cancelled slots.
    // The acquire path pops from here instead of scanning 64 large slots. The
    // purge and cancel paths push it under `mtx`.
    free_slots:            [MAX_COMMAND_BUFFERS]u32,
    free_slots_count:      u32,
}

/*
Initializes the submit context for `device`'s single queue family.

Retrieves queue index zero, creates the command-buffer slots and their pools,
initializes the submission fence chosen for the adapter, and seeds the free
slot stack with every slot idle. All owned dynamic arrays use `allocator` so
they can be freed from any thread during teardown.

Inputs:

- `self`: Submit context to initialize.
- `device`: Device that owns the queue and command-buffer slots.
- `queue_family_index`: Graphics queue family used by every slot.
- `allocator`: Allocator for context bookkeeping and command-buffer arrays.
- `loc`: Caller location forwarded to creation and fence setup.
*/
vk_submit_context_init :: proc(
    self: ^VK_Submit_Context,
    device: Device,
    queue_family_index: u32,
    allocator := context.allocator,
    loc := #caller_location,
) {
    self.allocator = allocator
    self.device = device
    self.queue_family_index = queue_family_index

    device_impl := vk_device_get_impl(device, loc)
    device_impl.fp.GetDeviceQueue(device_impl.vk_device, queue_family_index, 0, &self.queue)

    DEFAULT_SEMAPHORE_SUBMIT_INFO :: vk.SemaphoreSubmitInfo {
        sType     = .SEMAPHORE_SUBMIT_INFO,
        stageMask = {.ALL_COMMANDS},
    }
    self.last_submit_semaphore = DEFAULT_SEMAPHORE_SUBMIT_INFO
    self.pending_acquires = make([dynamic]VK_Pending_Acquire, 0, 4, allocator)
    self.work_done = make([dynamic]VK_Work_Done_Entry, 0, 4, allocator)

    self.available_command_buffers = MAX_COMMAND_BUFFERS
    self.submit_counter = 1 // 0 reserved as "no submission"
    self.next_submission_value = 1
    self.in_flight = {}
    self.in_flight.allocator = allocator
    reserve(&self.in_flight, 4)
    self.reclaim_pool = {}
    self.reclaim_pool.allocator = allocator
    reserve(&self.reclaim_pool, 4)
    self.buffer_available_mtx = {}
    self.buffer_available_cond = {}

    vk_fence_init(&self.submission_fence, device, vk_fence_select_kind(device, loc), loc)

    for &buf, i in self.buffers {
        vk_command_buffer_init(&buf, device, queue_family_index, i, self.allocator, loc)
    }

    // Seed the free-slot stack: every slot is idle at init. The acquire path
    // pops from here (LIFO) instead of scanning 64 ~1.5-2 KiB slots inline.
    self.free_slots_count = MAX_COMMAND_BUFFERS
    for i in 0 ..< MAX_COMMAND_BUFFERS {
        self.free_slots[i] = u32(MAX_COMMAND_BUFFERS - 1 - i)
    }
}

/*
Drains and destroys the submit context during device teardown.

Waits for all submitted work and purges it so every in-flight recording is
reset and its resources returned, then destroys the submission fence and all
command-buffer slots. Reclaim batches must be empty before their arrays are
freed; a non-empty batch here means a caller skipped the release step.

Inputs:

- `self`: Submit context being torn down.
- `loc`: Caller location forwarded to waits and invariants.
*/
vk_submit_context_uninit :: proc(self: ^VK_Submit_Context, loc := #caller_location) {
    // wait_all locks itself; blocking waits must not exclude others.
    vk_submit_context_wait_all(self, loc)
    vk_fence_destroy(&self.submission_fence, loc)
    for &buf in self.buffers {
        vk_command_buffer_uninit(&buf)
    }
    delete(self.pending_acquires)
    delete(self.work_done)
    delete(self.in_flight)

    for b in self.reclaim_pool {
        // Batches must come back drained; a full batch here means a caller
        // skipped the release step and its refs would leak.
        ensure(
            len(b.bind_group_refs) == 0 &&
            len(b.view_refs) == 0 &&
            len(b.render_pipeline_refs) == 0 &&
            len(b.bundle_refs) == 0,
            loc = loc,
        )
        delete(b.bind_group_refs)
        delete(b.view_refs)
        delete(b.render_pipeline_refs)
        delete(b.bundle_refs)
        free(b, self.allocator)
    }
    delete(self.reclaim_pool)
}

/*
Moves every resource handle from `src` into `dst` and clears `src`.

Used when an in-flight recording finishes so its tracked bind groups, views,
pipelines and bundles can be released after the submit-context lock is dropped,
while the tracker keeps its array capacity for reuse.
*/
vk_submit_context_drain_refs :: proc(dst: ^[dynamic]$T, src: ^[dynamic]T) {
    if len(src^) > 0 {
        append(dst, ..src[:])
        clear(src)
    }
}

/*
Reusable container for resources reclaimed by one purge pass.

A command buffer may reference any number of bind groups, views, render
pipelines and bundles, so the arrays have no upper bound. Batches are pooled and
cleared after release to settle at the per-frame high-water mark instead of
allocating every purge.
*/
VK_Submit_Context_Reclaim_Batch :: struct {
    bind_group_refs:      [dynamic]Bind_Group,
    view_refs:            [dynamic]Texture_View,
    render_pipeline_refs: [dynamic]Render_Pipeline,
    bundle_refs:          [dynamic]Render_Bundle,
}

/*
Checks a drained reclaim batch out of the pool, allocating one if the pool is
empty.

The pool lock only guards the pointer list. Callers fill the returned batch
under the submit-context lock and must return it through
`vk_reclaim_batch_release` after releasing its handles.
*/
@(require_results)
vk_reclaim_batch_acquire :: proc(self: ^VK_Submit_Context) -> ^VK_Submit_Context_Reclaim_Batch {
    sync.guard(&self.reclaim_pool_mtx)
    if n := len(self.reclaim_pool); n > 0 {
        b := self.reclaim_pool[n - 1]
        resize(&self.reclaim_pool, n - 1)
        return b
    }
    // Cold path: only hit on the first N concurrent callers ever seen.
    b := new(VK_Submit_Context_Reclaim_Batch, self.allocator)
    b.bind_group_refs = make([dynamic]Bind_Group, 0, self.allocator)
    b.view_refs = make([dynamic]Texture_View, 0, self.allocator)
    b.render_pipeline_refs = make([dynamic]Render_Pipeline, 0, self.allocator)
    b.bundle_refs = make([dynamic]Render_Bundle, 0, self.allocator)
    return b
}

/*
Returns a drained reclaim batch to the pool.

The caller must have already released and cleared every resource array in `b`
(`vk_submit_context_release_reclaimed_bind_groups` does this) before returning
it here.
*/
vk_reclaim_batch_release :: proc(self: ^VK_Submit_Context, b: ^VK_Submit_Context_Reclaim_Batch) {
    sync.guard(&self.reclaim_pool_mtx)
    append(&self.reclaim_pool, b)
}

/*
Reclaims completed submissions and resolves completed work-done futures.

The caller holds `mtx` exclusively. Reads the submission fence once for the
whole sweep, reaps completed staging ranges, marks matching work-done futures
ready, then walks `in_flight` oldest-first. Each completed buffer's tracked
resource refs are moved into `reclaimed` for release after unlocking, the
command buffer is reset, and its slot returns to the free stack. Later
in-flight entries are left untouched once an incomplete submission value is
seen, and the fence pool is maintained at the end of the pass.

Inputs:

- `self`: Submit context whose lock is held by the caller.
- `reclaimed`: Caller-owned batch receiving resources to release after unlock.
- `loc`: Caller location forwarded to resets, barriers and invariants.
*/
vk_submit_context_purge_locked :: proc(
    self: ^VK_Submit_Context,
    reclaimed: ^VK_Submit_Context_Reclaim_Batch,
    loc := #caller_location,
) {
    // Track how many buffers we've reclaimed in this pass.
    reclaimed_count := 0

    // Read the submission fence once for the whole sweep; both arms answer
    // with the highest completed submission value.
    completion_value := vk_fence_get_value(&self.submission_fence, loc)

    vk_staging_reap(vk_device_get_impl(self.device, loc), completion_value)

    // Work-done futures become resolvable once their value has completed.
    if len(self.work_done) > 0 {
        device_impl := vk_device_get_impl(self.device, loc)
        adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
        instance_impl := vk_instance_get_impl(adapter_impl.instance, loc)
        sync.guard(&instance_impl.future_mtx)
        write := 0
        resolved_any := false
        for entry in self.work_done {
            if entry.value > completion_value {
                self.work_done[write] = entry
                write += 1
                continue
            }
            if pending, ok := instance_impl.pending_futures[entry.future_id]; ok {
                pending.ready = true
                instance_impl.pending_futures[entry.future_id] = pending
                resolved_any = true
            }
        }
        if resolved_any {
            sync.cond_broadcast(&instance_impl.future_cond)
        }
        resize(&self.work_done, write)
    }

    // Scan only in-flight buffers (submitted but not yet known finished).
    for i := 0; i < len(self.in_flight); i += 1 {
        buf := self.in_flight[i]
        if buf == nil {
            // Skip compacted entries.
            continue
        }

        // Skip if buffer state is invalid (shouldn't happen for in-flight buffers).
        if buf.vk_cmdbuf == {} || buf.is_active {
            continue
        }

        // In-order completion: later submissions cannot be done yet.
        if buf.submit_value > completion_value {
            break
        }

        // Buffer finished: hand its refs to the release batch and recycle it.
        vk_submit_context_drain_refs(
            &reclaimed.bind_group_refs,
            &buf.tracker.bind_groups.resources,
        )
        vk_submit_context_drain_refs(&reclaimed.view_refs, &buf.tracker.views.resources)
        vk_submit_context_drain_refs(
            &reclaimed.render_pipeline_refs,
            &buf.tracker.render_pipelines.resources,
        )
        vk_submit_context_drain_refs(&reclaimed.bundle_refs, &buf.tracker.bundles.resources)

        vk_command_buffer_reset(buf, loc)
        buf.vk_cmdbuf = {}
        self.available_command_buffers += 1
        // Push the reclaimed slot back on the free stack so acquire pops it
        // O(1) instead of scanning 64 slots. We already hold `mtx`; nobody
        // else can see the slot until we release it.
        if self.free_slots_count < MAX_COMMAND_BUFFERS {
            self.free_slots[self.free_slots_count] = buf.submit_handle.buffer_index
            self.free_slots_count += 1
        }
        sync.cond_signal(&self.buffer_available_cond)

        // Mark the entry removed for the compaction pass below.
        self.in_flight[i] = nil
        reclaimed_count += 1
    }

    // Recycle the fences whose submissions completed, so the pool reuses them.
    vk_fence_maintain(&self.submission_fence, loc)

    // Compact in_flight in place to keep its order for the next completion
    // scan; capacity grows to the high-water mark of live buffers.
    if reclaimed_count > 0 {
        write_idx := 0
        for read_idx in 0 ..< len(self.in_flight) {
            if self.in_flight[read_idx] != nil {
                self.in_flight[write_idx] = self.in_flight[read_idx]
                write_idx += 1
            }
        }
        resize(&self.in_flight, write_idx)
    }
}

/*
Releases the resource references collected by a purge batch.

Runs after the submit-context lock has been released because releasing a bind
group or view can take the framebuffer-cache and deferred-deletion locks. The
arrays are cleared but keep their capacity for the pooled batch.
*/
vk_submit_context_release_reclaimed_bind_groups :: proc(
    reclaimed: ^VK_Submit_Context_Reclaim_Batch,
    loc := #caller_location,
) {
    for bind_group in reclaimed.bind_group_refs {
        vk_bind_group_release(bind_group, loc)
    }
    clear(&reclaimed.bind_group_refs)

    for view in reclaimed.view_refs {
        vk_texture_view_release(view, loc)
    }
    clear(&reclaimed.view_refs)

    for pipeline in reclaimed.render_pipeline_refs {
        vk_render_pipeline_release(pipeline, loc)
    }
    clear(&reclaimed.render_pipeline_refs)

    for bundle in reclaimed.bundle_refs {
        vk_render_bundle_release(bundle, loc)
    }
    clear(&reclaimed.bundle_refs)
}

/*
Cancels an acquired-but-unsubmitted command buffer and returns its slot.

Any acceleration-structure builds or updates recorded into the buffer are
invalidated because they never ran; tracked resource refs are taken before the
reset and released after the buffer no longer holds them, and the slot index is
pushed back onto the free stack under `mtx` so acquire sees the same capacity
as after a purge.

Inputs:

- `self`: Submit context that owns `buf`.
- `buf`: Active command-buffer slot to cancel.
- `loc`: Caller location forwarded to reset, release and invariants.
*/
vk_submit_context_cancel_active :: proc(
    self: ^VK_Submit_Context,
    buf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) {
    ensure(buf.is_active, loc = loc)

    // Recorded builds never submitted, so a later update must do a full build.
    vk_command_buffer_invalidate_acceleration_builds(buf, loc)

    bind_group_refs := vk_command_buffer_take_bind_group_refs(buf)
    view_refs := vk_command_buffer_take_view_refs(buf)
    render_pipeline_refs := vk_command_buffer_take_render_pipeline_refs(buf)
    bundle_refs := vk_command_buffer_take_bundle_refs(buf)

    // No lock held: cleanup may enter deferred deletion.
    vk_command_buffer_reset(buf, loc)

    for bind_group in bind_group_refs {
        vk_bind_group_release(bind_group, loc)
    }
    delete(bind_group_refs)

    for view in view_refs {
        vk_texture_view_release(view, loc)
    }
    delete(view_refs)

    for pipeline in render_pipeline_refs {
        vk_render_pipeline_release(pipeline, loc)
    }
    delete(render_pipeline_refs)

    for bundle in bundle_refs {
        vk_render_bundle_release(bundle, loc)
    }
    delete(bundle_refs)

    sync.guard(&self.mtx)
    ensure(buf.is_active && buf.vk_cmdbuf != {}, loc = loc)
    buf.vk_cmdbuf = {}
    buf.submit_value = 0
    buf.is_active = false
    self.available_command_buffers += 1
    // The slot is idle again, so restore the free-stack invariant that acquire
    // relies on to avoid scanning all slots.
    if self.free_slots_count < MAX_COMMAND_BUFFERS {
        self.free_slots[self.free_slots_count] = buf.submit_handle.buffer_index
        self.free_slots_count += 1
    }
    sync.cond_signal(&self.buffer_available_cond)
}

/*
Purges completed submissions without holding the caller inside `mtx`.

Checks out a reclaim batch, runs the locked purge sweep, releases the reclaimed
resource handles outside the lock, and returns the drained batch to the pool.
*/
vk_submit_context_purge :: proc(self: ^VK_Submit_Context, loc := #caller_location) {
    reclaimed := vk_reclaim_batch_acquire(self)
    defer vk_reclaim_batch_release(self, reclaimed)
    {
        sync.guard(&self.mtx)
        vk_submit_context_purge_locked(self, reclaimed, loc)
    }
    vk_submit_context_release_reclaimed_bind_groups(reclaimed, loc)
}

/*
Bounds a missed wakeup in acquire; the loop re-checks the predicate anyway.
*/
VK_SUBMIT_ACQUIRE_WAIT_TIMEOUT :: 5 * time.Second

/*
Claims a command-buffer slot for a new recording.

Takes the exclusive submit-context lock only for bookkeeping, then opens the
slot's command buffer outside the lock. The fast path pops the free-slot stack;
if the stack is empty it purges completed submissions and retries, falling back
to a linear scan before waiting on `buffer_available_cond`. Waiting releases all
locks so submits and purges can recycle a slot and signal.

Returns:

- The now-active slot; its `vk_cmdbuf` is already begun for recording.
*/
@(require_results)
vk_submit_context_acquire :: proc(
    self: ^VK_Submit_Context,
    loc := #caller_location,
) -> ^VK_Command_Buffer_Impl {
    device_impl := vk_device_get_impl(self.device, loc)

    current: ^VK_Command_Buffer_Impl
    reclaimed := vk_reclaim_batch_acquire(self)
    defer vk_reclaim_batch_release(self, reclaimed)

    ACQUIRE_BUFFER: for {
        {
            sync.guard(&self.mtx)

            // Fast path: pop from the free-slot stack O(1). Only fall back to a
            // linear scan (and a purge) if the stack is empty, which happens
            // only when every slot is in flight.
            if self.free_slots_count > 0 {
                self.free_slots_count -= 1
                current = &self.buffers[self.free_slots[self.free_slots_count]]
            }

            if current == nil {
                // All slots busy; reclaim finished ones.
                vk_submit_context_purge_locked(self, reclaimed, loc)
                if self.free_slots_count > 0 {
                    self.free_slots_count -= 1
                    current = &self.buffers[self.free_slots[self.free_slots_count]]
                } else {
                    // Purge reclaimed nothing; fall back to the pre-existing
                    // linear scan as a final check (e.g. a slot was returned by
                    // a path that does not go through purge, such as cancel).
                    for &buf in self.buffers {
                        if buf.vk_cmdbuf == {} {
                            current = &buf
                            break
                        }
                    }
                }
            }

            if current != nil {
                ensure(current.vk_cmdbuf_allocated != {}, loc = loc)

                current.submit_handle.submit_id = self.submit_counter
                self.available_command_buffers -= 1

                current.vk_cmdbuf = current.vk_cmdbuf_allocated
                // Visible under lock so purge skips it.
                current.is_active = true

                // Lock-free publish; see `vk_submit_handle_pack`.
                sync.atomic_store(
                    &self.next_submit_handle,
                    vk_submit_handle_pack(current.submit_handle),
                )
            }
        }

        vk_submit_context_release_reclaimed_bind_groups(reclaimed, loc)
        if current != nil {
            break
        }

        // No buffer free: wait outside `mtx` so purge/submit can reclaim a
        // slot and signal. The timeout bounds a signal missed between the
        // failed check above and this wait; the loop re-checks regardless,
        // so spurious wakeups are harmless.
        sync.mutex_lock(&self.buffer_available_mtx)
        sync.cond_wait_with_timeout(
            &self.buffer_available_cond,
            &self.buffer_available_mtx,
            VK_SUBMIT_ACQUIRE_WAIT_TIMEOUT,
        )
        sync.mutex_unlock(&self.buffer_available_mtx)
    }

    // Fences are recycled and reset by `vk_fence_maintain`.
    begin_info := vk.CommandBufferBeginInfo {
        sType = .COMMAND_BUFFER_BEGIN_INFO,
        flags = {.ONE_TIME_SUBMIT},
    }
    vk_check(device_impl.fp.BeginCommandBuffer(current.vk_cmdbuf, &begin_info), loc = loc)

    return current
}

/*
Waits for a submitted handle with an infinite timeout.

An empty handle drains the whole device instead; recycled and stale generations
count as already done.
*/
vk_submit_context_wait :: proc(
    self: ^VK_Submit_Context,
    handle: VK_Submit_Handle,
    loc := #caller_location,
) {
    if handle == {} {
        vk_submit_context_device_wait_idle(self, loc)
        return
    }
    _ = vk_submit_context_wait_timeout(self, handle, max(u64), loc)
}

/*
Waits for a submitted handle, returning `false` if `timeout_ns` elapses first.

Idle slots, recycled generations and active recordings without a submission
all count as done, matching teardown where encoders may be abandoned rather
than submitted. A completed wait purges finished submissions so staging rings
and tracked references are released promptly.

Inputs:

- `self`: Submit context owning the slot.
- `handle`: Submission handle to wait for.
- `timeout_ns`: Timeout in nanoseconds.
- `loc`: Caller location forwarded to the fence wait and purge.

Returns:

- `true` when the handle is complete, `false` on timeout.
*/
@(require_results)
vk_submit_context_wait_timeout :: proc(
    self: ^VK_Submit_Context,
    handle: VK_Submit_Handle,
    timeout_ns: u64,
    loc := #caller_location,
) -> bool {
    if handle == {} {
        return true
    }
    if vk_submit_context_is_ready(self, handle, loc = loc) {
        // The fence was already signalled. Reclaim completed submissions so
        // staging rings and tracked resource refs are released instead of
        // lingering until every command-buffer slot fills.
        vk_submit_context_purge(self, loc)
        return true
    }

    // Validate the generation under the lock, then wait unlocked on the value.
    submission_value: u64
    {
        sync.shared_guard(&self.mtx)
        buf := &self.buffers[handle.buffer_index]
        if buf.vk_cmdbuf == {} {
            return true // slot idle, nothing to wait on
        }
        if buf.submit_handle.submit_id != handle.submit_id {
            return true // recycled, original submission already resolved
        }
        if buf.is_active {
            // No submission exists yet. At teardown the encoder may be
            // abandoned instead of submitted, so treat it as done, matching
            // the recycled-generation rule.
            return true
        }
        submission_value = buf.submit_value
    }

    if vk_fence_wait_value(&self.submission_fence, submission_value, timeout_ns, &self.mtx, loc) {
        vk_submit_context_purge(self, loc)
        return true
    }
    return false
}

/*
Waits for every submitted command buffer and purges all completed work.

The highest submitted value across inactive slots is waited on through the
submission fence (an empty value skips the wait), then a purge releases slots,
staging ranges and tracked references. Used during teardown and swapchain
retirement.
*/
vk_submit_context_wait_all :: proc(self: ^VK_Submit_Context, loc := #caller_location) {
    last_value: u64
    {
        sync.shared_guard(&self.mtx)
        for &buf in self.buffers {
            if buf.vk_cmdbuf != {} && !buf.is_active {
                last_value = max(last_value, buf.submit_value)
            }
        }
    }
    if last_value > 0 {
        _ = vk_fence_wait_value(&self.submission_fence, last_value, max(u64), &self.mtx, loc)
    }
    vk_submit_context_purge(self, loc)
}

/*
Reports whether a submission handle has completed.

Empty handles, idle slots and recycled generations resolve without touching
Vulkan. An active slot or one whose submission value is still zero is not
ready: resources pinned to that handle must wait for the actual submission
rather than treating zero as complete. `fast_check_no_vulkan` lets deferred
deletion reject clearly pending entries without issuing a fence query.

Inputs:

- `self`: Submit context owning the slot.
- `handle`: Submission handle to test.
- `fast_check_no_vulkan`: Skip the Vulkan fence query for a non-empty slot.
- `loc`: Caller location attached to the handle bounds assertion.

Returns:

- `true` when the submission completed (or the handle is stale/empty).
*/
@(require_results)
vk_submit_context_is_ready :: proc "contextless" (
    self: ^VK_Submit_Context,
    handle: VK_Submit_Handle,
    fast_check_no_vulkan := false,
    loc := #caller_location,
) -> bool {
    assert_contextless(handle.buffer_index < MAX_COMMAND_BUFFERS, loc = loc)
    if handle == {} {
        return true
    }

    // Shared lock is enough: read-only slot check.
    sync.shared_guard(&self.mtx)

    buf := &self.buffers[handle.buffer_index]
    if buf.vk_cmdbuf == {} {
        return true // slot idle, nothing to wait on
    }
    if buf.submit_handle.submit_id != handle.submit_id {
        // Newer generation: already resolved.
        return true
    }
    if buf.is_active || buf.submit_value == 0 {
        // Claimed but not submitted yet. A resource pinned to this handle must
        // wait for the submission, not treat the zero value as complete.
        return false
    }
    if fast_check_no_vulkan {
        return false
    }

    // Both arms answer with the highest completed submission value.
    return buf.submit_value <= vk_fence_get_value(&self.submission_fence, loc)
}

/*
Blocks until the whole Vulkan device is idle while holding `mtx`.

Holding the submit-context lock serializes DeviceWaitIdle with queue submits
and present calls, while timeline fence waits remain unlocked.
*/
vk_submit_context_device_wait_idle :: proc(self: ^VK_Submit_Context, loc := #caller_location) {
    device_impl := vk_device_get_impl(self.device, loc)
    sync.guard(&self.mtx)
    vk_check(device_impl.fp.DeviceWaitIdle(device_impl.vk_device), loc = loc)
}

/*
Blocks until the submit context's Vulkan queue is idle while holding `mtx`.
*/
vk_submit_context_queue_wait_idle :: proc(self: ^VK_Submit_Context, loc := #caller_location) {
    device_impl := vk_device_get_impl(self.device, loc)
    sync.guard(&self.mtx)
    vk_check(device_impl.fp.QueueWaitIdle(self.queue), loc = loc)
}

/*
Returns a snapshot of the most recently submitted handle.

Takes the shared lock so callers outside the submit path never read a torn
slot/generation pair; fence queries can then run without holding the lock.
*/
@(require_results)
vk_submit_context_get_last_submit_handle :: proc(self: ^VK_Submit_Context) -> VK_Submit_Handle {
    sync.shared_guard(&self.mtx)
    return self.last_submit_handle
}

/*
Returns the atomically published handle of the most recently acquired slot.

Lock-free because deferred-resource release can run inside the submitter lock;
taking it there would self-deadlock.
*/
@(require_results)
vk_submit_context_get_next_submit_handle :: proc(self: ^VK_Submit_Context) -> VK_Submit_Handle {
    return vk_submit_handle_unpack(sync.atomic_load(&self.next_submit_handle))
}

// -----------------------------------------------------------------------------
// Semaphore lists
// -----------------------------------------------------------------------------

/*
Sentinel value marking a binary semaphore in a semaphore list.

Timeline values are submission counters, so `max(u64)` cannot collide with a
real timeline signal.
*/
VK_SEMAPHORE_BINARY :: max(u64)

/*
Which role a `VK_Semaphore_List` fills in one `QueueSubmit`.

Wait lists collect acquire and chain waits with their pipeline stages; signal
lists collect present-pool, chain and timeline-fence signals.
*/
VK_Semaphore_List_Mode :: enum {
    Wait,
    Signal,
}

/*
Fixed-capacity wait or signal semaphore list for one submission.

`values` stays aligned with `semaphores` once a timeline semaphore appears:
binary entries use 0 in those slots because Vulkan ignores their values. Wait
lists also carry one stage mask per wait semaphore.
*/
VK_Semaphore_List :: struct {
    mode:        VK_Semaphore_List_Mode,
    semaphores:  [dynamic; VK_MAX_SUBMIT_SIGNALS]vk.Semaphore,
    values:      [dynamic; VK_MAX_SUBMIT_SIGNALS]u64,
    stage_masks: [dynamic; VK_MAX_SUBMIT_WAITS]vk.PipelineStageFlags,
}

/*
Appends one signal semaphore to a signal list.

Binary semaphores use the default sentinel; timeline signals pass their
submission value. The mode is asserted so a signal cannot be pushed into a wait
list by mistake.
*/
vk_semaphore_list_push_signal :: proc(
    list: ^VK_Semaphore_List,
    semaphore: vk.Semaphore,
    value: u64 = VK_SEMAPHORE_BINARY,
) {
    ensure(list.mode == .Signal, "signal semaphore pushed to a wait list")
    vk_semaphore_list_push_inner(list, semaphore, value)
}

/*
Appends one wait semaphore and its destination pipeline stage mask.

Binary waits use the default sentinel; timeline waits pass the value to wait
for. The mode is asserted so a wait cannot be pushed into a signal list.
*/
vk_semaphore_list_push_wait :: proc(
    list: ^VK_Semaphore_List,
    semaphore: vk.Semaphore,
    stage: vk.PipelineStageFlags,
    value: u64 = VK_SEMAPHORE_BINARY,
) {
    ensure(list.mode == .Wait, "wait semaphore pushed to a signal list")
    append(&list.stage_masks, stage)
    vk_semaphore_list_push_inner(list, semaphore, value)
}

/*
Shared append body for signal and wait semaphore lists.

Binary entries append a zero value slot only if a timeline value array already
exists, so lists that stay all-binary never allocate one. Timeline entries pad
existing binary entries first to keep values aligned with semaphores.
*/
vk_semaphore_list_push_inner :: proc(
    list: ^VK_Semaphore_List,
    semaphore: vk.Semaphore,
    value: u64,
) {
    // A binary semaphore keeps the value array aligned only once it exists.
    if value == VK_SEMAPHORE_BINARY {
        append(&list.semaphores, semaphore)
        if len(list.values) > 0 {
            append(&list.values, 0)
        }
        return
    }

    vk_semaphore_list_pad_values(list)
    append(&list.semaphores, semaphore)
    append(&list.values, value)
}

/*
Fills the value slots of binary semaphores already in the list with zero.

This keeps the values array aligned when a timeline value is appended after
binary entries, since Vulkan requires one value slot per semaphore in a list
chained with `VkTimelineSemaphoreSubmitInfo`.
*/
vk_semaphore_list_pad_values :: proc(list: ^VK_Semaphore_List) {
    for len(list.values) < len(list.semaphores) {
        append(&list.values, 0)
    }
}

/*
Points `submit_info` at both semaphore lists and chains timeline values if needed.

`VkTimelineSemaphoreSubmitInfo` is attached only when either list holds at
least one timeline value; both lists are padded so counts match their semaphore
arrays exactly. A nil stage-mask list or empty semaphore list leaves the
corresponding submit field unset.
*/
vk_semaphore_lists_to_submit :: proc(
    wait_semaphores: ^VK_Semaphore_List,
    signal_semaphores: ^VK_Semaphore_List,
    submit_info: ^vk.SubmitInfo,
    timeline_info: ^vk.TimelineSemaphoreSubmitInfo,
) {
    submit_info.pNext = nil

    uses_timeline := len(wait_semaphores.values) > 0 || len(signal_semaphores.values) > 0
    if uses_timeline {
        // A chained timeline struct needs a value slot for every semaphore in
        // each list, even one holding only binary semaphores; binary slots carry
        // 0, which Vulkan ignores.
        vk_semaphore_list_pad_values(wait_semaphores)
        vk_semaphore_list_pad_values(signal_semaphores)

        timeline_info^ = vk.TimelineSemaphoreSubmitInfo {
            sType                     = .TIMELINE_SEMAPHORE_SUBMIT_INFO,
            waitSemaphoreValueCount   = u32(len(wait_semaphores.semaphores)),
            pWaitSemaphoreValues      = raw_data(wait_semaphores.values[:]),
            signalSemaphoreValueCount = u32(len(signal_semaphores.semaphores)),
            pSignalSemaphoreValues    = raw_data(signal_semaphores.values[:]),
        }
        submit_info.pNext = timeline_info
    }

    submit_info.waitSemaphoreCount = u32(len(wait_semaphores.semaphores))
    if len(wait_semaphores.semaphores) > 0 {
        submit_info.pWaitSemaphores = raw_data(wait_semaphores.semaphores[:])
    }
    if len(wait_semaphores.stage_masks) > 0 {
        submit_info.pWaitDstStageMask = raw_data(wait_semaphores.stage_masks[:])
    }

    submit_info.signalSemaphoreCount = u32(len(signal_semaphores.semaphores))
    if len(signal_semaphores.semaphores) > 0 {
        submit_info.pSignalSemaphores = raw_data(signal_semaphores.semaphores[:])
    }
}

/*
Submits one active command-buffer recording on the queue.

Closes the recording, applies submit-time init clears and query commits,
advances device trackers, prepends the clear/transit buffers, arms acquire,
present, chain and fence semaphores, and queues the command buffers. The
caller owns `buf` between acquire and submit.

Inputs:

- `self`: Submit context owning the slot.
- `buf`: Active command-buffer recording to submit.
- `loc`: Caller location forwarded to tracking, barriers and QueueSubmit.

Returns:

- The new submission handle, or `{}` when submission was refused before
  QueueSubmit.
*/
vk_submit_context_submit :: proc(
    self: ^VK_Submit_Context,
    buf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) -> VK_Submit_Handle {
    handle, _ := vk_submit_context_submit_extra_with_value(self, buf, nil, loc)
    return handle
}

/*
Submits one active recording with optional extra swapchain touches.

`extra_touches` names swapchain images used by commands recorded outside
`buf`'s tracker, such as a deferred-write copy into a swapchain image. Touches
already found by the tracker scan are deduplicated before semaphore allocation.

Inputs:

- `self`: Submit context owning the slot.
- `buf`: Active command-buffer recording to submit.
- `extra_touches`: Additional `(surface, image)` pairs to coordinate.
- `loc`: Caller location forwarded to tracking, barriers and QueueSubmit.

Returns:

- The new submission handle, or `{}` when submission was refused before
  QueueSubmit.
*/
vk_submit_context_submit_extra :: proc(
    self: ^VK_Submit_Context,
    buf: ^VK_Command_Buffer_Impl,
    extra_touches: []VK_Swapchain_Touch,
    loc := #caller_location,
) -> VK_Submit_Handle {
    handle, _ := vk_submit_context_submit_extra_with_value(self, buf, extra_touches, loc)
    return handle
}

/*
Core submit body shared by direct submits and deferred-write flushes.

Performs the same work as `vk_submit_context_submit_extra` and also returns the
monotonic submission value assigned to the queued submit. Deferred writes use
that value to promote their staging reclaims with the exact submission even
after the submit-context lock has been released. Semaphore-budget and
swapchain-touch limits are checked before tracker state, init actions or
semaphore pools are mutated, so a refused submit leaves the recording active
for cancellation.

Inputs:

- `self`: Submit context owning the slot.
- `buf`: Active command-buffer recording to submit.
- `extra_touches`: Additional `(surface, image)` pairs to coordinate.
- `loc`: Caller location forwarded to tracking, barriers and QueueSubmit.

Returns:

- `handle`: The new submission handle, or `{}` on refusal.
- `submit_value`: The submission value assigned to that handle, or zero on
  refusal.
*/
@(require_results)
vk_submit_context_submit_extra_with_value :: proc(
    self: ^VK_Submit_Context,
    buf: ^VK_Command_Buffer_Impl,
    extra_touches: []VK_Swapchain_Touch,
    loc := #caller_location,
) -> (
    handle:       VK_Submit_Handle,
    submit_value: u64,
) {
    device_impl := vk_device_get_impl(self.device, loc)

    // Caller owns this buffer between acquire and submit.
    ensure(buf.is_active)
    vk_command_buffer_close_recording(buf, loc)
    ensure(len(buf.command_buffers) > 0, "nothing to submit", loc)

    // Collect swapchain touches before taking the lock or mutating tracker
    // state, so a failed limit check only needs the recording cancelled.
    touches: VK_Swapchain_Touch_List
    vk_surface_scan_swapchain_touches(buf, &touches, loc)
    for touch in extra_touches {
        if slice.contains(touches[:], touch) {
            continue
        }
        if len(touches) >= VK_MAX_SWAPCHAIN_IMAGES {
            gpu_report_error(
                Device(device_impl),
                .Validation,
                "too many swapchain images for one submit",
                loc,
            )
            return {}, 0
        }
        append(&touches, touch)
    }

    // Waits: one acquire per touched image plus the intra-queue chain wait.
    // Signals: one present semaphore per touch, the chain signal, and the
    // timeline submission fence when that arm is active.
    if 1 + len(touches) > VK_MAX_SUBMIT_WAITS || 2 + len(touches) > VK_MAX_SUBMIT_SIGNALS {
        gpu_report_error(
            Device(device_impl),
            .Validation,
            "too many swapchain semaphores for one submit",
            loc,
        )
        return {}, 0
    }

    // Lock before merging device state: the merge advances the tracker to this
    // recording's end state, so it must run in submission order. Covers
    // QueueSubmit sync, semaphore chain, and pool state. Held across submit so
    // present collects signals only after queuing (VUID-03268).
    sync.guard(&self.mtx)

    // Init clears run at submit, after pending writes have marked what they
    // uploaded, so they never wipe fresh contents. They advance the device
    // tracker to COPY_DST, so compute the device-to-recording barriers after
    // them and run the clear buffer first.
    init_clear := vk_apply_pending_init_actions_at_submit(device_impl, buf, loc)

    // Query writes become visible to later submissions only once this one is
    // actually queued, in submission order.
    vk_commit_query_writes(buf, loc)

    // Device-to-recording-start barriers. Direct recording no longer folds
    // these at submit, so compute them here and prepend one transit buffer.
    clear(&buf.initial_buffers)
    clear(&buf.initial_textures)
    {
        sync.guard(&device_impl.trackers_mtx)
        device_buffer_tracker_set_from_tracker_and_drain_transitions(
            &device_impl.trackers.buffers,
            &buf.tracker.buffers,
            &buf.initial_buffers,
        )
        device_texture_tracker_set_from_tracker_and_drain_transitions(
            &device_impl.trackers.textures,
            &buf.tracker.textures,
            &buf.initial_textures,
        )
    }
    if len(buf.initial_buffers) > 0 || len(buf.initial_textures) > 0 {
        barrier_buffer := vk_command_buffer_allocate_recording(device_impl, buf, loc)
        buf.current_cmdbuf = barrier_buffer
        vk_encode_barriers(device_impl, buf, buf.initial_textures[:], buf.initial_buffers[:], loc)
        vk_check(device_impl.fp.EndCommandBuffer(barrier_buffer), loc = loc)
        append(&buf.command_buffers, barrier_buffer)
        // Move the barrier buffer in front of everything already recorded.
        for i := len(buf.command_buffers) - 1; i > 0; i -= 1 {
            buf.command_buffers[i], buf.command_buffers[i - 1] =
                buf.command_buffers[i - 1], buf.command_buffers[i]
        }
        buf.current_cmdbuf = {}
    }

    if init_clear != {} {
        injected, _ := inject_at(&buf.command_buffers, 0, init_clear)
        ensure(injected, "failed to insert the init-clear buffer", loc)
    }

    wait_semaphores: VK_Semaphore_List
    wait_semaphores.mode = .Wait
    signal_semaphores: VK_Semaphore_List
    signal_semaphores.mode = .Signal

    for touch in touches {
        // First submit per image consumes the acquire wait.
        if sem, ok := vk_surface_take_pending_locked(self, touch, loc); ok {
            vk_semaphore_list_push_wait(
                &wait_semaphores,
                sem,
                vk.PipelineStageFlags{.ALL_COMMANDS},
            )
        }
        // Every touching submit contributes one present-pool signal.
        vk_semaphore_list_push_signal(
            &signal_semaphores,
            vk_surface_present_pool_alloc_locked(
                touch.surface,
                touch.image,
                &device_impl.fp,
                loc,
            ),
        )
    }
    if self.last_submit_semaphore.semaphore != {} {
        vk_semaphore_list_push_wait(
            &wait_semaphores,
            self.last_submit_semaphore.semaphore,
            vk.PipelineStageFlags{.ALL_COMMANDS},
        )
    }

    // Chain signal for the next submit.
    vk_semaphore_list_push_signal(&signal_semaphores, buf.vk_semaphore)

    // Arm the submission value: timeline semaphore signal, or a pooled fence.
    // The value is assigned here, under the lock, so two encoders acquired
    // before either submits cannot signal the same value.
    submission_value := self.next_submission_value
    self.next_submission_value += 1
    buf.submit_value = submission_value

    submission_fence := vk_fence_arm_submission(
        &self.submission_fence,
        submission_value,
        &signal_semaphores,
        loc,
    )

    submit_info := vk.SubmitInfo {
        sType              = .SUBMIT_INFO,
        commandBufferCount = u32(len(buf.command_buffers)),
        pCommandBuffers    = raw_data(buf.command_buffers),
    }
    timeline_info: vk.TimelineSemaphoreSubmitInfo
    vk_semaphore_lists_to_submit(
        &wait_semaphores,
        &signal_semaphores,
        &submit_info,
        &timeline_info,
    )
    vk_check(device_impl.fp.QueueSubmit(self.queue, 1, &submit_info, submission_fence), loc = loc)
    append(&self.in_flight, buf)

    // The next submit chains after this one through `buf.vk_semaphore`.
    self.last_submit_semaphore.semaphore = buf.vk_semaphore
    self.last_submit_handle = buf.submit_handle

    // The slot is now owned by the in-flight list, not a recording.
    buf.is_active = false
    // Zero is reserved as "no submission", so skip it on counter wrap.
    self.submit_counter += 1
    if self.submit_counter == 0 {
        self.submit_counter = 1
    }

    return self.last_submit_handle, submission_value
}
