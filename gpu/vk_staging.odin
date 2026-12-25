#+build !js
#+vet explicit-allocators
package gpu

// Core
import "core:log"
import "core:mem"
import "core:sync"

/*
Mapped staging rings for Vulkan host uploads.

Host writes that cannot go straight into host-visible memory are copied into
one of the device's persistently mapped staging rings and then uploaded by a
deferred copy command. Each ring suballocates from a monotonically increasing
cursor; space is only reused after the submission that copied from it has
completed. Rings start at `VK_STAGING_RING_SIZE`, and new ones are added when
the existing rings are full or a reservation is too large for any of them.
*/

/*
Default capacity of a staging ring in bytes.

`vk_staging_reserve` creates a ring at this size unless a single reservation
is larger, in which case the new ring is rounded up to
`VK_STAGING_RING_ALIGNMENT`.
*/
VK_STAGING_RING_SIZE      :: u64(4 * 1024 * 1024)

/*
Granularity used when sizing a ring for a reservation larger than the default.

Rounding the capacity up keeps the ring size a multiple of the coarse staging
alignment, which keeps wrapped ring offsets aligned.
*/
VK_STAGING_RING_ALIGNMENT :: u64(64 * 1024)

/*
A persistently mapped staging buffer and its allocation cursors.

`first_offset` and `last_offset` are absolute cursors, while positions inside
the mapped buffer are those cursors modulo `size`. `first_offset` is the
oldest live reservation and `last_offset` is where the next one starts. Once
every reservation on the ring has been reclaimed, both cursors reset to zero
so the ring never depends on cursor wrap-around.
*/
VK_Staging_Ring :: struct {
    // Buffer that owns the mapped memory; kept alive for the device lifetime.
    buffer:       Buffer,
    // Mapped pointer to the start of `buffer`.
    ptr:          rawptr,
    // Ring capacity in bytes; also the modulus for cursor-to-offset conversion.
    size:         u64,
    // Absolute cursor of the oldest live reservation, or zero when idle.
    first_offset: u64,
    // Absolute cursor where the next reservation will start.
    last_offset:  u64,
    // Number of reservations made on this ring that have not been reaped yet.
    live_count:   u32,
}

/*
A staged reservation waiting for the submission that reads it to complete.

The deferred-write batch creates one reclaim entry per reservation and fills
in `value` with the actual submission value when the batch is flushed.
`vk_staging_reap` consumes the entry once that submission finishes and the
range is at the front of its ring.
*/
VK_Staging_Reclaim :: struct {
    // Submission value that makes the range reusable; zero until flushed.
    value:   u64,
    // Ring whose cursor advances when this entry is reaped.
    ring:    ^VK_Staging_Ring,
    // Absolute cursor before the reservation, including any alignment padding
    // or skipped wrap tail in front of it.
    start:   u64,
    // Absolute cursor just past the end of the reservation.
    abs_end: u64,
}

/*
A reserved range inside a staging ring.

Callers write into the range through `ring.ptr`, flush the mapped bytes, and
record a copy from the ring. The reservation carries enough cursor data for
the deferred-write batch to reclaim the range after that copy retires.
*/
VK_Staging_Reservation :: struct {
    // Ring that owns the range.
    ring:          ^VK_Staging_Ring,
    // Byte offset of the range inside the ring buffer.
    offset:        u64,
    // Requested length of the reservation in bytes.
    size:          u64,
    // Absolute ring cursor at the end of the reservation. The flush promotes it
    // to a reclaim once the submission that copies from it has a value.
    abs_end:       u64,
    // Absolute cursor the ring had before this reservation. Alignment padding
    // and the skipped tail of a wrapped ring belong to this reservation, so
    // reaping advances past both in one step.
    reclaim_start: u64,
}

/*
Creates a new persistently mapped staging ring.

The buffer requests `.Map_Write` and `.Copy_Src` usage, since the host writes
through the mapping and GPU copies read from it. The whole buffer is mapped
once and kept mapped until the ring is destroyed. The ring is not added to
`device_impl.staging_rings`; the caller links it after reserving its first
range.

Inputs:

- `device_impl`: Device that owns the ring and its allocator.
- `size`: Capacity of the new ring in bytes.
- `loc`: Caller location forwarded to buffer creation and logging.

Returns:

- The new ring, or `nil` if buffer creation, mapping or allocation failed.
*/
vk_staging_create_ring :: proc(
    device_impl: ^VK_Device_Impl,
    size: u64,
    loc := #caller_location,
) -> ^VK_Staging_Ring {
    desc := Buffer_Descriptor {
        label = "VK staging ring",
        // Ring capacity; the buffer backend validates and pads it.
        size  = size,
        // The host writes through the mapping and copies read the buffer.
        usage = {.Map_Write, .Copy_Src},
    }
    buffer := device_create_buffer(Device(device_impl), desc, loc)
    if buffer == {} {
        log.error("Vulkan: could not create a staging ring buffer", location = loc)
        return nil
    }

    // Keep one mapping for the life of the ring; reservations write slices of it.
    ptr := buffer_map_sync(buffer, .Write, 0, WHOLE_MAP_SIZE, loc)
    if ptr == nil {
        log.error("Vulkan: could not map a staging ring buffer", location = loc)
        // The buffer is already created, so release it to undo creation.
        buffer_release(buffer, loc)
        return nil
    }

    ring := new(VK_Staging_Ring, device_impl.allocator)
    if ring == nil {
        log.error("Vulkan: could not allocate a staging ring", location = loc)
        // The ring struct owns the mapping; let release unmap and destroy it.
        buffer_release(buffer, loc)
        return nil
    }
    ring.buffer = buffer
    ring.ptr = ptr
    ring.size = size
    return ring
}

/*
Reserves a range inside `ring` without taking `staging_mtx`.

The ring cursor moves forward monotonically. The reservation starts at the
next cursor aligned to `alignment`; if it would run past the end of the ring,
it wraps to the next ring-sized boundary and starts at offset zero. Any
padding skipped by alignment, and any tail skipped by a wrap, is folded into
this reservation's `reclaim_start` so reaping can advance past the whole gap
in one step.

Inputs:

- `ring`: Ring to reserve from; the caller must hold `staging_mtx`.
- `reservation`: Number of bytes to reserve; must be non-zero.
- `alignment`: Required alignment of the returned ring offset.
- `offset`: Receives the byte offset inside the ring buffer.
- `reclaim_start`: Receives the absolute cursor before this reservation.

Returns:

- `true` when the reservation fits in the free part of the ring, `false`
  when it would overwrite live data or requires more space than the ring has.
*/
@(require_results)
vk_staging_ring_reserve :: proc(
    ring: ^VK_Staging_Ring,
    reservation, alignment: u64,
    offset, reclaim_start: ^u64,
) -> bool {
    // A zero request or a reservation larger than the whole ring cannot fit.
    if reservation == 0 || reservation > ring.size {
        return false
    }

    raw_start := ring.last_offset
    start := align_size(raw_start, alignment)

    // Wrap to the next ring-sized boundary when the aligned range would cross
    // the end of the buffer. The wrapped offset is zero.
    if start % ring.size > ring.size - reservation {
        start = align_size(start, ring.size)
    }

    // Check the free window between the oldest live reservation and the new end.
    end := start + reservation
    if end < start || end - ring.first_offset > ring.size {
        return false
    }

    // Commit the cursor and report where the range lives inside the buffer.
    ring.last_offset = end
    ring.live_count += 1
    offset^ = start % ring.size
    reclaim_start^ = raw_start
    return true
}

/*
Finds space for a staged upload, adding a ring when none can fit it.

The ring list and cursors are protected by `staging_mtx`. Ring creation runs
without that lock because creating and mapping a buffer takes device locks of
its own. A zero alignment means no alignment requirement, and a zero-sized
request is rejected. New rings use `VK_STAGING_RING_SIZE`, rounded up to
`VK_STAGING_RING_ALIGNMENT` when the request is larger.

Inputs:

- `device_impl`: Device owning the staging rings.
- `size`: Number of bytes to reserve.
- `alignment`: Required alignment of the ring offset, or zero for one byte.
- `loc`: Caller location forwarded to ring creation and logging.

Returns:

- `reservation`: Ring, offset, size and reclaim cursors for the new range.
- `ok`: `true` on success, `false` when no ring could be created.
*/
@(require_results)
vk_staging_reserve :: proc(
    device_impl: ^VK_Device_Impl,
    size, alignment: u64,
    loc := #caller_location,
) -> (
    reservation: VK_Staging_Reservation,
    ok: bool,
) {
    if size == 0 {
        return {}, false
    }
    align := alignment
    if align == 0 {
        align = 1
    }

    target: ^VK_Staging_Ring
    offset, reclaim_start: u64
    sync.lock(&device_impl.staging_mtx)
    for ring in device_impl.staging_rings {
        if vk_staging_ring_reserve(ring, size, align, &offset, &reclaim_start) {
            target = ring
            break
        }
    }
    if target != nil {
        abs_end := target.last_offset
        sync.unlock(&device_impl.staging_mtx)
        return {
            ring          = target,
            offset        = offset,
            size          = size,
            abs_end       = abs_end,
            reclaim_start = reclaim_start,
        }, true
    }
    sync.unlock(&device_impl.staging_mtx)

    // No existing ring has room. Create one without the lock: buffer creation
    // and mapping can take the deferred-writes and tracker locks.
    capacity := VK_STAGING_RING_SIZE
    if size > capacity {
        capacity = align_size(size, VK_STAGING_RING_ALIGNMENT)
    }
    target = vk_staging_create_ring(device_impl, capacity, loc)
    if target == nil {
        return {}, false
    }

    // Link and reserve on the fresh ring in one critical section so it cannot
    // be observed half-initialized or used by another thread first.
    sync.lock(&device_impl.staging_mtx)
    reserved := vk_staging_ring_reserve(target, size, align, &offset, &reclaim_start)
    if !reserved {
        sync.unlock(&device_impl.staging_mtx)
        // The fresh ring is not linked anywhere; release its buffer and struct.
        buffer_release(target.buffer, loc)
        free(target, device_impl.allocator)
        return {}, false
    }
    append(&device_impl.staging_rings, target)
    abs_end := target.last_offset
    sync.unlock(&device_impl.staging_mtx)

    return {
        ring          = target,
        offset        = offset,
        size          = size,
        abs_end       = abs_end,
        reclaim_start = reclaim_start,
    }, true
}

/*
Copies bytes from host memory into a reserved staging range.

The source and destination can each be offset so texture uploads can copy one
row at a time into the reservation's mapped slice. Only the destination range
is bounds-checked against the reservation; the source buffer has no length
here, so the caller is responsible for keeping `data_offset` and `size`
inside it.

Inputs:

- `reservation`: Reservation to write into.
- `data`: Start of the source host buffer.
- `data_offset`: Byte offset of the source bytes inside `data`.
- `ring_offset`: Byte offset inside the reservation to write at.
- `size`: Number of bytes to copy.
- `loc`: Caller location attached to the bounds assertion.
*/
vk_staging_write :: proc(
    reservation: VK_Staging_Reservation,
    data: rawptr,
    data_offset, ring_offset, size: u64,
    loc := #caller_location,
) {
    // Keep writes inside the reservation; the source has no length to check.
    ensure(
        ring_offset <= reservation.size && size <= reservation.size - ring_offset,
        "staged write exceeds its reservation",
        loc,
    )
    // The destination is the ring mapping plus the reservation's offset and the
    // in-reservation offset; the source gets the caller's `data_offset`.
    mem.copy_non_overlapping(
        rawptr(uintptr(reservation.ring.ptr) + uintptr(reservation.offset + ring_offset)),
        rawptr(uintptr(data) + uintptr(data_offset)),
        int(size),
    )
}

/*
Flushes host writes covering a reservation to device-visible memory.

The full reservation is flushed because the caller may have written it in
several slices through `vk_staging_write`. Coherent rings skip the actual
cache maintenance inside `buffer_flush_mapped_ranges`.

Inputs:

- `reservation`: Reservation whose mapped bytes have been written.
- `loc`: Caller location forwarded to the buffer flush.
*/
vk_staging_flush :: proc(reservation: VK_Staging_Reservation, loc := #caller_location) {
    // One range covers all writes made into this reservation.
    buffer_flush_mapped_ranges(
        reservation.ring.buffer, uint(reservation.offset), uint(reservation.size), loc)
}

/*
Reclaims staging reservations whose submissions have completed.

`completed` is the highest submission value signaled by the submit fence. A
reclaim is only consumed when its submission has completed *and* its range
starts at the ring's `first_offset`. That ordering rule matters because host
writes reserve ring space before recording the copy: a later reservation can
reach the GPU first, and freeing it early would let new writes overwrite an
earlier reservation that is still being copied. The outer loop repeats when
anything was reclaimed so ranges freed behind a slower earlier reservation
are picked up in the same call.

Inputs:

- `device_impl`: Device whose reclaim list and ring cursors are updated.
- `completed`: Highest completed submission value.
*/
vk_staging_reap :: proc(device_impl: ^VK_Device_Impl, completed: u64) {
    sync.guard(&device_impl.staging_mtx)

    // Host writes reserve before taking the deferred-write lock, so a later
    // reservation can submit before an earlier one. Reclaim only contiguous
    // ring prefixes: freeing a completed later range would overwrite an earlier
    // reservation that is still in flight.
    progressed := true
    for progressed {
        progressed = false
        write := 0
        // Compact the list in place instead of calling `ordered_remove` per
        // entry, which would move the tail of the list for every reclaim.
        for i := 0; i < len(device_impl.staging_reclaims); i += 1 {
            reclaim := device_impl.staging_reclaims[i]
            ring := reclaim.ring
            if reclaim.value > completed || reclaim.start != ring.first_offset {
                // Keep entries that are not ready yet, preserving their order.
                device_impl.staging_reclaims[write] = reclaim
                write += 1
                continue
            }

            // The range is complete and contiguous with the ring's live cursor,
            // so the whole prefix through `abs_end` can be reused.
            ring.first_offset = max(ring.first_offset, reclaim.abs_end)
            if ring.live_count > 0 {
                ring.live_count -= 1
            }
            // Reset the cursors once nothing on the ring is live so they never
            // keep growing toward 64-bit wrap-around.
            if ring.live_count == 0 {
                ring.first_offset = 0
                ring.last_offset = 0
            }
            progressed = true
        }
        if write != len(device_impl.staging_reclaims) {
            resize(&device_impl.staging_reclaims, write)
        }
    }
}

/*
Destroys every staging ring and releases the device's ring bookkeeping.

Called during device teardown once the device is idle. The ring and reclaim
lists are detached under `staging_mtx` so a concurrent reap sees empty lists
instead of a list being freed underneath it. The detached rings are then
unmapped, released and freed without holding the staging mutex, because the
buffer calls take their own device locks.

Inputs:

- `device_impl`: Device being torn down.
- `loc`: Caller location forwarded to buffer unmap and release.
*/
vk_staging_uninit :: proc(device_impl: ^VK_Device_Impl, loc := #caller_location) {
    // Detach the lists atomically with respect to reserve and reap.
    sync.lock(&device_impl.staging_mtx)
    rings := device_impl.staging_rings
    reclaims := device_impl.staging_reclaims
    device_impl.staging_rings = nil
    device_impl.staging_reclaims = nil
    sync.unlock(&device_impl.staging_mtx)

    for ring in rings {
        // Unmap flushes the active write mapping, then release drops the last
        // buffer reference and queues its deferred Vulkan destruction.
        buffer_unmap(ring.buffer, loc)
        buffer_release(ring.buffer, loc)
        free(ring, device_impl.allocator)
    }
    delete(rings)
    delete(reclaims)
}
