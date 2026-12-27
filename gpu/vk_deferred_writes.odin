#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import "core:sync"

/*
Deferred host-write batches for the Vulkan queue.

Host writes that cannot be applied directly to their destination are recorded
into one scratch command encoder and submitted with the next queue flush. A
batch tracks the destination buffers and textures it touches, keeps them alive
through the submission, and keeps direct host writes off a destination until
the flush has submitted.

Batches are pooled and reused across flushes. The active batch accepts new
writes while a detached batch is being submitted, so recording and submission
can overlap without sharing a scratch encoder.
*/

/*
One temporary resource owned by a flush batch.

A batch can hold either a staging-ring reclaim entry, which becomes reusable
once the submission that reads the range completes, or a flushed staging
buffer that the submission releases after its copy has retired.
*/
VK_Flush_Temp :: union {
    // Staging-ring range whose reclaim entry is promoted when the batch submits.
    VK_Staging_Reclaim,
    // Staging buffer handed to the queue and released after the submission.
    Flushed_Staging_Buffer,
}

/*
Scratch state for one queue submission's deferred host writes.

A batch owns the scratch encoder that accumulates copy, fill and transition
commands, plus the destinations and staging temporaries the flush must release
or reclaim. Its dynamic arrays keep their capacity when the batch is cleared
and recycled for a later submission.
*/
VK_Flush_Batch :: struct {
    // Scratch encoder that records the batch's host-write commands.
    encoder:            Command_Encoder,
    // Staging reclaims and flushed staging buffers owned by the batch.
    temp:               [dynamic]VK_Flush_Temp,
    // Destination buffers touched by the batch, indexed by track index.
    buffers:            [dynamic]Buffer,
    // Dense bitset marking which slots in `buffers` are populated.
    buffer_bits:        [dynamic]u64,
    // Destination textures touched by the batch, indexed by track index.
    textures:           [dynamic]Texture,
    // Dense bitset marking which slots in `textures` are populated.
    texture_bits:       [dynamic]u64,
    // Staging rings whose barrier this batch has already recorded.
    transitioned_rings: [dynamic]^VK_Staging_Ring,
}

/*
Queue-owned state for deferred host writes.

The active batch is the one currently recording host writes. When a flush
starts, the active batch is detached as `flushing` while a spare batch takes
its place, so recording can continue while the previous submission drains.
`mtx` protects the batches and `flush_mtx` serializes flushes.
*/
VK_Deferred_Writes :: struct {
    // Device that owns the queue and the batches.
    device:    Device,
    // Allocator used for batches and their dynamic arrays.
    allocator: runtime.Allocator,
    // Batch currently accepting deferred writes.
    active:    ^VK_Flush_Batch,
    // Spare batch promoted to `active` when a flush detaches the active batch.
    spare:     ^VK_Flush_Batch,
    // The batch currently being flushed. Kept visible so `contains_buffer`
    // still refuses a direct host write until the flush has submitted.
    flushing:  ^VK_Flush_Batch,
    // Protects `active`, `spare`, `flushing` and the active batch contents.
    mtx:       sync.RW_Mutex,
    // Serializes detach/submit/drain windows so only one batch is in flight.
    flush_mtx: sync.Mutex,
}

/*
Initializes deferred-write state and allocates its first recording batch.

Inputs:

- `self`: Deferred-write state embedded in a queue implementation.
- `device`: Device used to create the batch's scratch encoder on demand.
- `allocator`: Allocator for batches and their dynamic arrays.

Note:

- The first batch is created eagerly; its encoder is still created lazily when
  a write first needs one.
*/
vk_deferred_writes_init :: proc(
    self: ^VK_Deferred_Writes,
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    assert(self != nil, loc = loc)
    self.device = device
    self.allocator = allocator
    // Start with one recording batch so the first deferred write is ready.
    self.active = vk_deferred_writes_batch_create(self, loc)
}

/*
Releases every batch owned by the deferred-write state.

Inputs:

- `self`: Deferred-write state being torn down.

Note:

- A batch referenced from more than one of `active`, `spare` and `flushing`
  is destroyed only once; the caller must make sure no flush is still using
  the state before calling this.
*/
vk_deferred_writes_uinit :: proc(self: ^VK_Deferred_Writes, loc := #caller_location) {
    assert(self != nil, loc = loc)
    // Save the pointers before clearing the fields so alias checks still see
    // the original references when deciding which batches to free.
    active := self.active
    spare := self.spare
    flushing := self.flushing
    self.active = nil
    self.spare = nil
    self.flushing = nil

    // Free the active recording batch.
    if active != nil {
        vk_deferred_writes_batch_destroy(self, active)
    }
    // Free the spare batch, which may be nil when a flush just promoted it.
    if spare != nil && spare != active {
        vk_deferred_writes_batch_destroy(self, spare)
    }
    // An in-flight batch might alias `active` or `spare`; only free it when it
    // is a distinct allocation that those branches have not already handled.
    if flushing != nil && flushing != active && flushing != spare {
        vk_deferred_writes_batch_destroy(self, flushing)
    }
}

/*
Allocates an empty flush batch wired to the state's allocator.

Inputs:

- `self`: Deferred-write state whose allocator and device are used.

Returns:

- The new batch with all dynamic arrays using `self.allocator` and an empty
  encoder handle.

Note:

- The scratch encoder is not created until `vk_deferred_writes_activate_locked`
  is called for the batch.
*/
vk_deferred_writes_batch_create :: proc(
    self: ^VK_Deferred_Writes,
    loc := #caller_location,
) -> ^VK_Flush_Batch {
    batch := new(VK_Flush_Batch, self.allocator)
    // Give every dynamic array the queue allocator so the batch owns the
    // memory it grows.
    batch.temp.allocator = self.allocator
    batch.buffers.allocator = self.allocator
    batch.buffer_bits.allocator = self.allocator
    batch.textures.allocator = self.allocator
    batch.texture_bits.allocator = self.allocator
    batch.transitioned_rings.allocator = self.allocator
    return batch
}

/*
Frees a flush batch and all of its dynamic storage.

Inputs:

- `self`: Deferred-write state that allocated the batch.
- `batch`: Batch to destroy; its encoder must already be released or empty.

Note:

- The batch itself is freed through `self.allocator`; its dynamic arrays are
  deleted through the allocators assigned when the batch was created.
*/
vk_deferred_writes_batch_destroy :: proc(
    self: ^VK_Deferred_Writes,
    batch: ^VK_Flush_Batch,
    loc := #caller_location,
) {
    delete(batch.temp)
    delete(batch.buffers)
    delete(batch.buffer_bits)
    delete(batch.textures)
    delete(batch.texture_bits)
    delete(batch.transitioned_rings)
    free(batch, self.allocator)
}

/*
Grows a dense bitset so `index` has a word.

Inputs:

- `bits`: Bitset to grow.
- `index`: Track index whose word must be addressable.

Note:

- The capacity follows the same power-of-two overshoot as `Resource_Metadata`.
- Batches are reused across flushes and `clear` keeps their capacity, so this
  must grow in place: reallocating whenever `len` is short would put a fresh
  allocation and free in every frame's flush path.
- Words exposed by the resize still hold the previous batch's bits because
  `clear` only drops the length, so they are zeroed explicitly.
*/
vk_deferred_bitmap_grow :: proc(bits: ^[dynamic]u64, index: u32) {
    words := int(index / 64 + 1)
    if cap(bits^) < words {
        new_cap := words
        if new_cap < cap(bits^) * 2 {
            new_cap = cap(bits^) * 2
        }
        if new_cap < 4 {
            new_cap = 4
        }
        reserve(bits, new_cap)
    }
    if len(bits^) < words {
        // Words behind the old length still hold the previous batch's bits
        // because `clear` only drops the length, so zero them explicitly.
        old_len := len(bits^)
        resize(bits, words)
        for i in old_len ..< words {
            bits^[i] = 0
        }
    }
}

/*
Reports whether a track index is set in a dense bitset.

Inputs:

- `bits`: Bitset to inspect.
- `index`: Track index to test.

Returns:

- `true` when `index` is inside the current bitset range and its bit is set;
  `false` when the bit is clear or the index is past the stored words.

Note:

- Out-of-range indices are treated as clear without growing the bitset.
*/
vk_deferred_bitmap_contains :: proc(bits: ^[dynamic]u64, index: u32) -> bool {
    if index >= u32(len(bits^)) * 64 {
        return false
    }
    return (bits^[index / 64] & (1 << (index % 64))) != 0
}

/*
Sets a track index in a dense bitset, growing it when needed.

Inputs:

- `bits`: Bitset to update.
- `index`: Track index whose bit is set.
*/
vk_deferred_bitmap_set :: proc(bits: ^[dynamic]u64, index: u32) {
    // Grow first so the word containing the bit exists.
    vk_deferred_bitmap_grow(bits, index)
    bits^[index / 64] |= 1 << (index % 64)
}

/*
Ensures a sparse-by-index dynamic array has a slot for `index` and stores
`value` there.

Inputs:

- `list`: Dynamic array indexed by track index.
- `index`: Slot to populate.
- `value`: Value to store in the slot.

Note:

- Missing slots up to `index` are padded with zero values; existing entries
  before or after `index` are left untouched.
*/
vk_deferred_dense_set :: proc(list: ^[dynamic]$T, index: u32, value: T) {
    // Pad zero slots until `index` is addressable, then overwrite the slot.
    for u32(len(list^)) <= index {
        append(list, T{})
    }
    list^[index] = value
}

/*
Adds a destination buffer to the active batch.

Inputs:

- `self`: Deferred-write state whose active batch is updated.
- `buffer`: Destination buffer to keep alive through the next submission.

Note:

- Callers must hold `self.mtx` exclusively.
- Inserting a buffer that is already in the active batch is a no-op, so
  repeated writes to one destination take one hold.
- The batch takes an atomic `deferred_holds` count and a reference so a public
  release cannot destroy the buffer before the batch has submitted.
*/
vk_deferred_writes_insert_buffer_locked :: proc(
    self: ^VK_Deferred_Writes,
    buffer: Buffer,
    loc := #caller_location,
) {
    ensure(self.active != nil, "no active flush batch", loc)
    impl := vk_buffer_get_impl(buffer, loc)
    index := u32(impl.tracker_index)
    // Duplicate destination: the batch already holds this buffer.
    if vk_deferred_bitmap_contains(&self.active.buffer_bits, index) {
        return
    }
    // Record the destination by track index and mark its bit.
    vk_deferred_dense_set(&self.active.buffers, index, buffer)
    vk_deferred_bitmap_set(&self.active.buffer_bits, index)
    // Pin the buffer until the flush resolves the holds on submission.
    intr.atomic_add(&impl.deferred_holds, 1)
    add_ref(impl, loc)
}

/*
Adds a destination texture to the active batch.

Inputs:

- `self`: Deferred-write state whose active batch is updated.
- `texture`: Destination texture to keep alive through the next submission.

Note:

- Callers must hold `self.mtx` exclusively.
- Inserting a texture that is already in the active batch is a no-op, so
  repeated writes to one destination take one hold.
- The batch takes an atomic `deferred_holds` count and a reference so a public
  release cannot destroy the texture before the batch has submitted.
*/
vk_deferred_writes_insert_texture_locked :: proc(
    self: ^VK_Deferred_Writes,
    texture: Texture,
    loc := #caller_location,
) {
    ensure(self.active != nil, "no active flush batch", loc)
    impl := vk_texture_get_impl(texture, loc)
    index := u32(impl.tracker_index)
    // Duplicate destination: the batch already holds this texture.
    if vk_deferred_bitmap_contains(&self.active.texture_bits, index) {
        return
    }
    // Record the destination by track index and mark its bit.
    vk_deferred_dense_set(&self.active.textures, index, texture)
    vk_deferred_bitmap_set(&self.active.texture_bits, index)
    // Pin the texture until the flush resolves the holds on submission.
    intr.atomic_add(&impl.deferred_holds, 1)
    add_ref(impl, loc)
}

/*
Queues a staging-ring reservation for reclamation after the batch submits.

Inputs:

- `self`: Deferred-write state whose active batch is updated.
- `reservation`: Staging reservation whose range was copied from by the batch.

Note:

- Callers must hold `self.mtx` exclusively and must have already recorded the
  copy that reads this reservation into the scratch encoder.
- The reclaim entry starts with value zero; the flush fills in the actual
  submission value before handing these entries to the reaper.
*/
vk_deferred_writes_defer_staging_locked :: proc(
    self: ^VK_Deferred_Writes,
    reservation: VK_Staging_Reservation,
    loc := #caller_location,
) {
    ensure(self.active != nil, "no active flush batch", loc)
    // Store the reclaim range now; the submission value is assigned at flush.
    append(
        &self.active.temp,
        VK_Flush_Temp(
            VK_Staging_Reclaim {
                value   = 0, // assigned when the batch is submitted
                ring    = reservation.ring,
                start   = reservation.reclaim_start,
                abs_end = reservation.abs_end,
            },
        ),
    )
}

/*
Records the staging ring's `Map_Write -> Copy_Src` barrier unless this batch
already did.

Inputs:

- `self`: Deferred-write state whose active batch is updated.
- `ring`: Staging ring that must be transitioned before its copy is recorded.

Note:

- The caller must hold `self.mtx` for the whole recording operation.
- Each ring is transitioned at most once per batch; repeated reservations on
  the same ring reuse the first barrier.
*/
vk_deferred_writes_ring_ready_locked :: proc(self: ^VK_Deferred_Writes, ring: ^VK_Staging_Ring) {
    ensure(self.active != nil, "no active flush batch")
    // Skip rings that this batch has already transitioned.
    for existing in self.active.transitioned_rings {
        if existing == ring {
            return
        }
    }
    append(&self.active.transitioned_rings, ring)
    // Transition the ring buffer from host-write to copy-source visibility.
    barriers := [1]Buffer_State_Transition {
        {buffer = ring.buffer, from = {.Map_Write}, to = {.Copy_Src}},
    }
    _command_encoder_transition_buffers(self.active.encoder, barriers[:])
}

/*
Reports whether a buffer has a pending deferred write or is being flushed.

Inputs:

- `self`: Deferred-write state to inspect.
- `buffer`: Buffer whose track index is looked up.

Returns:

- `true` when the active batch or the batch currently flushing contains
  `buffer`; `false` when neither batch holds it.

Note:

- Takes the shared `mtx` guard, so the result is stable only for the duration
  of the call unless the caller already coordinates with writers.
- Checking `flushing` as well as `active` keeps direct host writes blocked
  until the flush has fully submitted.
*/
vk_deferred_writes_contains_buffer :: proc(self: ^VK_Deferred_Writes, buffer: Buffer) -> bool {
    index := u32(_buffer_tracker_index(buffer))
    sync.shared_guard(&self.mtx)
    // The active batch is recording the next submission.
    if self.active != nil && vk_deferred_bitmap_contains(&self.active.buffer_bits, index) {
        return true
    }
    // The flushing batch is detached but not yet submitted.
    if self.flushing != nil && vk_deferred_bitmap_contains(&self.flushing.buffer_bits, index) {
        return true
    }
    return false
}

/*
Queues a flushed staging buffer for release after the batch submits.

Inputs:

- `self`: Deferred-write state whose active batch is updated.
- `buffer`: Flushed staging buffer owned by the pending copy command.

Note:

- Callers must hold `self.mtx` exclusively.
- Ownership of the staging buffer moves to the batch; the flush releases it
  after the submission that reads it has been recorded.
*/
vk_deferred_writes_consume_locked :: proc(
    self: ^VK_Deferred_Writes,
    buffer: Flushed_Staging_Buffer,
    loc := #caller_location,
) {
    ensure(self.active != nil, "no active flush batch", loc)
    // Take ownership of the flushed staging buffer in the batch's temporary list.
    append(&self.active.temp, VK_Flush_Temp(buffer))
}

/*
Returns the active batch's scratch encoder, creating it on first use.

Inputs:

- `self`: Deferred-write state whose active batch is activated.

Returns:

- The active batch's scratch `Command_Encoder`; a new one is created when the
  batch does not have an encoder yet.

Note:

- The caller must hold `self.mtx` for the entire recording operation. Each
  batch has exactly one scratch encoder, so a locking wrapper would not make
  concurrent recording safe.
- All operations that append commands must use the `_locked` helpers while
  holding the mutex.
*/
vk_deferred_writes_activate_locked :: proc(
    self: ^VK_Deferred_Writes,
    loc := #caller_location,
) -> Command_Encoder {
    assert(self != nil, loc = loc)
    // Lazily allocate a batch if the state was initialized without one.
    if self.active == nil {
        self.active = vk_deferred_writes_batch_create(self, loc)
    }
    // Reuse the batch's existing scratch encoder when it is already open.
    if self.active.encoder != {} {
        return self.active.encoder
    }
    // Create the scratch encoder on first use, then cache it on the batch.
    self.active.encoder = device_create_command_encoder(self.device, {}, loc)
    return self.active.encoder
}

/*
Detaches the active batch and promotes the spare to the new recording batch.

Inputs:

- `self`: Deferred-write state whose active batch is detached.

Returns:

- `batch`: The detached batch, or `nil` when no encoded write was pending.
- `ok`: `true` when a batch with a scratch encoder was detached; `false` when
  there was no active batch or nothing was recorded into it.

Note:

- The caller must submit and drain the returned batch, then recycle it with
  `vk_deferred_writes_recycle_batch`.
- `flush_mtx` serializes flushes, so one spare is enough to keep recording
  concurrent with submission. The detached batch only needs to be drained, not
  completed, before it can be recycled.
*/
vk_deferred_writes_take_batch :: proc(
    self: ^VK_Deferred_Writes,
    loc := #caller_location,
) -> (
    batch: ^VK_Flush_Batch,
    ok: bool,
) {
    sync.guard(&self.mtx)
    // Nothing to flush unless the active batch has recorded commands.
    if self.active == nil || self.active.encoder == {} {
        return nil, false
    }
    // Only one batch may be in flight; refuse overlapping flushes.
    ensure(self.flushing == nil, "a flush batch is already in flight", loc)

    // Detach the active batch and keep it visible as the in-flight batch.
    batch = self.active
    self.flushing = batch

    // Promote the spare batch so recording can continue during submission.
    self.active = self.spare
    self.spare = nil
    if self.active == nil {
        self.active = vk_deferred_writes_batch_create(self, loc)
    }
    return batch, true
}

/*
Returns a drained batch to the pool.

Inputs:

- `self`: Deferred-write state that owns the batch pool.
- `batch`: Detached batch whose submission has been recorded and drained.

Note:

- The batch's destination arrays may still be populated when this is called:
  the flush releases their refs but leaves presence for `contains_buffer`
  until this point. They are cleared here.
- The batch keeps its array capacity for reuse; an extra batch beyond the one
  spare slot is destroyed.
- The batch must no longer own an encoder; `ensure` guards against recycling a
  still-open batch.
*/
vk_deferred_writes_recycle_batch :: proc(
    self: ^VK_Deferred_Writes,
    batch: ^VK_Flush_Batch,
    loc := #caller_location,
) {
    sync.guard(&self.mtx)
    ensure(batch.encoder == {}, "flush batch still owns an encoder", loc)
    // Clear contents while keeping capacity for the next flush.
    clear(&batch.temp)
    clear(&batch.buffers)
    clear(&batch.buffer_bits)
    clear(&batch.textures)
    clear(&batch.texture_bits)
    clear(&batch.transitioned_rings)
    // Stop treating the batch as in flight.
    if self.flushing == batch {
        self.flushing = nil
    }
    // Keep one spare batch for the next detach; discard any extra.
    if self.spare == nil {
        self.spare = batch
    } else {
        vk_deferred_writes_batch_destroy(self, batch, loc)
    }
}

/*
Schedules a zero fill of `offset..offset+size` on the buffer, folded into the
next queue submission.

Inputs:

- `self`: Deferred-write state whose active batch records the fill.
- `buffer`: Destination buffer to clear.
- `offset`: Byte offset of the clear range.
- `size`: Number of bytes to clear.

Note:

- Takes the exclusive `mtx` lock and delegates to
  `vk_deferred_writes_clear_buffer_locked`.
- The locked body requires `offset` and `size` to be multiples of 4, the range
  to fit inside the buffer, and `buffer` to have `Copy_Dst` usage.
*/
vk_deferred_writes_clear_buffer :: proc(
    self: ^VK_Deferred_Writes,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    sync.guard(&self.mtx)
    vk_deferred_writes_clear_buffer_locked(self, buffer, offset, size, loc)
}

/*
Exclusive-lock body of `vk_deferred_writes_clear_buffer`.

Inputs:

- `self`: Deferred-write state whose active batch records the fill.
- `buffer`: Destination buffer to clear.
- `offset`: Byte offset of the clear range.
- `size`: Number of bytes to clear.

Note:

- Callers must hold `self.mtx` exclusively.
- `size == 0` is a no-op; otherwise the range is validated and recorded into
  the active batch's scratch encoder.
*/
vk_deferred_writes_clear_buffer_locked :: proc(
    self: ^VK_Deferred_Writes,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    assert(self != nil, loc = loc)

    // Nothing to do, and don't touch tracker state for a no-op.
    if size == 0 {
        return
    }

    // Vulkan fill commands require 4-byte aligned offset and size.
    assert(offset % 4 == 0, "clear offset must be a multiple of 4", loc)
    assert(size % 4 == 0, "clear size must be a multiple of 4", loc)

    device_impl := vk_device_get_impl(self.device, loc)
    buffer_impl := vk_buffer_get_impl(buffer, loc)

    // Written to avoid u64 overflow in offset + size.
    assert(
        offset <= buffer_impl.size && size <= buffer_impl.size - offset,
        "clear range out of bounds",
        loc,
    )
    assert(.Copy_Dst in buffer_impl.usage, "buffer missing Copy_Dst usage", loc)

    encoder := vk_deferred_writes_activate_locked(self, loc)
    encoder_impl := vk_command_encoder_get_impl(encoder, loc)

    // Keep destination usage in the batch transcript; submit prepends the
    // device-to-copy barrier ahead of the recorded fill.
    buffer_tracker_set_single(
        &encoder_impl.cmdbuf.tracker.buffers,
        buffer_impl.tracker_index,
        buffer,
        {.Copy_Dst},
    )
    vk_flush_pending_transitions(device_impl, encoder_impl.cmdbuf, loc)

    // Internal padding clear: bypasses the public clearBuffer validation, which
    // works in terms of the application-visible size and usages.
    vk_command_encoder_clear_buffer_internal(encoder, buffer, offset, size, loc)
    // Mark the cleared range as initialized so later tracker reads see zeros.
    tracker_record_buffer_init(
        &encoder_impl.cmdbuf.tracker,
        buffer,
        {start = offset, end = offset + size},
        .Implicitly_Initialized,
    )

    // Keep the buffer alive and mark it as pending until the batch submits.
    vk_deferred_writes_insert_buffer_locked(self, buffer)
}
