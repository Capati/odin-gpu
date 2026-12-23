#+build !js
package gpu

// Core
import "core:log"
import "core:mem"
import "core:sync"

VK_STAGING_RING_SIZE      :: u64(4 * 1024 * 1024)
VK_STAGING_RING_ALIGNMENT :: u64(64 * 1024)

VK_Staging_Ring :: struct {
    buffer:       Buffer,
    ptr:          rawptr,
    size:         u64,
    first_offset: u64,
    last_offset:  u64,
    live_count:   u32,
}

VK_Staging_Reclaim :: struct {
    value:   u64,
    ring:    ^VK_Staging_Ring,
    start:   u64,
    abs_end: u64,
}

VK_Staging_Reservation :: struct {
    ring:          ^VK_Staging_Ring,
    offset:        u64,
    size:          u64,
    // Absolute ring cursor at the end of the reservation. The flush promotes it
    // to a reclaim once the submission that copies from it has a value.
    abs_end:       u64,
    // Absolute cursor the ring had before this reservation. Alignment padding
    // and the skipped tail of a wrapped ring belong to this reservation, so
    // reaping advances past both in one step.
    reclaim_start: u64,
}

vk_staging_create_ring :: proc(
    device_impl: ^VK_Device_Impl,
    size: u64,
    loc := #caller_location,
) -> ^VK_Staging_Ring {
    desc := Buffer_Descriptor {
        label = "VK staging ring",
        size  = size,
        usage = {.Map_Write, .Copy_Src},
    }
    buffer := device_create_buffer(Device(device_impl), desc, loc)
    if buffer == {} {
        log.error("Vulkan: could not create a staging ring buffer", location = loc)
        return nil
    }

    ptr := buffer_map_sync(buffer, .Write, 0, WHOLE_MAP_SIZE, loc)
    if ptr == nil {
        log.error("Vulkan: could not map a staging ring buffer", location = loc)
        buffer_release(buffer, loc)
        return nil
    }

    ring := new(VK_Staging_Ring, device_impl.allocator)
    ring.buffer = buffer
    ring.ptr = ptr
    ring.size = size
    return ring
}

@(require_results)
vk_staging_ring_reserve :: proc(
    ring: ^VK_Staging_Ring,
    reservation, alignment: u64,
    offset, reclaim_start: ^u64,
) -> bool {
    start := ring.last_offset
    raw_start := start
    start = align_size(start, alignment)
    if start % ring.size + reservation > ring.size {
        start = align_size(start, ring.size)
    }
    end := start + reservation
    if end - ring.first_offset > ring.size {
        return false
    }
    ring.last_offset = end
    ring.live_count += 1
    offset^ = start % ring.size
    reclaim_start^ = raw_start
    return true
}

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

    // No ring fits. Create one without the lock: `device_create_buffer` can take
    // the deferred-writes and tracker locks.
    capacity := VK_STAGING_RING_SIZE
    if size > capacity {
        capacity = align_size(size, VK_STAGING_RING_ALIGNMENT)
    }
    target = vk_staging_create_ring(device_impl, capacity, loc)
    if target == nil {
        return {}, false
    }

    sync.lock(&device_impl.staging_mtx)
    reserved := vk_staging_ring_reserve(target, size, align, &offset, &reclaim_start)
    if !reserved {
        sync.unlock(&device_impl.staging_mtx)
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

vk_staging_write :: proc(
    reservation: VK_Staging_Reservation,
    data: rawptr,
    data_offset, ring_offset, size: u64,
    loc := #caller_location,
) {
    ensure(
        ring_offset <= reservation.size && size <= reservation.size - ring_offset,
        "staged write exceeds its reservation",
        loc,
    )
    mem.copy_non_overlapping(
        rawptr(uintptr(reservation.ring.ptr) + uintptr(reservation.offset + ring_offset)),
        rawptr(uintptr(data) + uintptr(data_offset)),
        int(size),
    )
}

vk_staging_flush :: proc(reservation: VK_Staging_Reservation, loc := #caller_location) {
    buffer_flush_mapped_ranges(
        reservation.ring.buffer,
        uint(reservation.offset),
        uint(reservation.size),
        loc,
    )
}

vk_staging_reap :: proc(device_impl: ^VK_Device_Impl, completed: u64) {
    sync.guard(&device_impl.staging_mtx)

    // Host writes reserve before taking the deferred-write lock, so a later
    // reservation can submit before an earlier one. Reclaim only contiguous
    // ring prefixes: freeing a completed later range would overwrite an earlier
    // reservation that is still in flight.
    progressed := true
    for progressed {
        progressed = false
        for i := 0; i < len(device_impl.staging_reclaims); {
            reclaim := device_impl.staging_reclaims[i]
            ring := reclaim.ring
            if reclaim.value > completed || reclaim.start != ring.first_offset {
                i += 1
                continue
            }

            ring.first_offset = max(ring.first_offset, reclaim.abs_end)
            if ring.live_count > 0 {
                ring.live_count -= 1
            }
            if ring.live_count == 0 {
                ring.first_offset = 0
                ring.last_offset = 0
            }
            ordered_remove(&device_impl.staging_reclaims, i)
            progressed = true
        }
    }
}

vk_staging_uninit :: proc(device_impl: ^VK_Device_Impl, loc := #caller_location) {
    // Teardown requires quiescence, but take the lock so a stray reap cannot
    // observe a half-cleared list.
    sync.lock(&device_impl.staging_mtx)
    defer sync.unlock(&device_impl.staging_mtx)

    for ring in device_impl.staging_rings {
        buffer_unmap(ring.buffer, loc)
        buffer_destroy(ring.buffer, loc)
        free(ring, device_impl.allocator)
    }
    delete(device_impl.staging_rings)
    delete(device_impl.staging_reclaims)
    device_impl.staging_rings = nil
    device_impl.staging_reclaims = nil
}
