#+build !js
package gpu_allocator

// Core
import "base:runtime"
import "core:log"
import "core:mem"

/*
Backend-independent half of the GPU memory allocator.

A memory block is one device allocation, and a sub-allocator carves that block
up for the resources it backs. `Free_List_Allocator` splits a block between
many allocations, `Dedicated_Block_Allocator` hands the whole block to the one
allocation it was created for, and `Sub_Allocator` dispatches between the two.
Nothing here knows about Vulkan: the side that creates and destroys the blocks
lives in `allocator_vulkan.odin`.

The design follows the Rust `gpu-allocator` crate, https://docs.rs/gpu-allocator
*/

/*
Capacity in bytes of the fixed buffers that hold allocation names.

One byte is always reserved for the terminator, so a stored name is at most
`ALLOCATION_NAME_LENGTH - 1` bytes long.
*/
ALLOCATION_NAME_LENGTH :: 128

/*
Result of a sub-allocator or allocator call.

`.None` means the call succeeded; every other member names the reason it did
not, so callers can match the specific failure instead of a generic error.
*/
Allocator_Error :: enum byte {
    // The call succeeded.
    None,
    // No block has a free span large enough for the request.
    Out_Of_Memory,
    // `vkMapMemory` failed or returned a null pointer.
    Failed_To_Map,
    // No memory type has the required property flags.
    No_Compatible_Memory_Type_Found,
    // The allocation descriptor was rejected, for example a zero size or a
    // non power-of-two alignment.
    Invalid_Allocation_Create_Desc,
    // The allocator descriptor was rejected, for example a missing device.
    Invalid_Allocator_Create_Desc,
    // Internal invariants were violated; the allocator state is inconsistent.
    Internal,
}

/*
Where an allocation should live in GPU/CPU memory.

The location is a hint for memory-type selection: the allocator first looks for
a memory type matching the preferred flags of the location and falls back to a
relaxed set when no type has them.
*/
Memory_Location :: enum {
    // Let the driver decide the best location.
    Unknown,
    // GPU-only accessible memory. Most allocations should live here.
    Gpu_Only,
    // Useful for uploading data to the GPU and for constant buffers.
    Cpu_To_Gpu,
    // Useful for CPU readback of data.
    Gpu_To_Cpu,
}

/*
Which diagnostics the allocator logs while it runs.

Every flag is read at the point of use, so the settings can be changed between
calls. The stack-trace flags are carried over from the reference allocator and
do nothing yet.
*/
Allocator_Debug_Settings :: struct {
    // Log the memory types and heaps discovered at init.
    log_memory_information: bool,
    // Log every allocation still live when the allocator shuts down.
    log_leaks_on_shutdown:  bool,
    // Record a stack trace for each allocation. Currently unused (no-op).
    store_stack_traces:     bool,
    // Log every allocation as it is made.
    log_allocations:        bool,
    // Log every allocation as it is freed.
    log_frees:              bool,
    // Log the recorded stack traces. Currently unused (no-op).
    log_stack_traces:       bool,
}

/*
Default debug settings: report leaks on shutdown, everything else off.
*/
DEFAULT_ALLOCATOR_DEBUG_SETTINGS :: Allocator_Debug_Settings {
    log_memory_information = false,
    log_leaks_on_shutdown  = true,
    store_stack_traces     = false,
    log_allocations        = false,
    log_frees              = false,
    log_stack_traces       = false,
}

/*
One mebibyte in bytes: the unit the memory-block size settings use.
*/
MEMBLOCK_MB :: 1 * mem.Megabyte

/*
Controls the size of the memory blocks the allocator creates.

The sizes are clamped between 4MB and 256MB and rounded up to the nearest
multiple of 4MB. They only apply to shared blocks that can hold several
sub-allocations; an allocation that does not fit into a shared block gets its
own dedicated block regardless of these limits.
*/
Allocation_Sizes :: struct {
    // Smallest shared device-local block the allocator creates.
    min_device_memblock_size: u64,
    // Largest shared device-local block the allocator grows to.
    max_device_memblock_size: u64,
    // Smallest shared host-visible block the allocator creates.
    min_host_memblock_size:   u64,
    // Largest shared host-visible block the allocator grows to.
    max_host_memblock_size:   u64,
}

/*
Default block-size bounds: 256MB device-local blocks and 64MB host blocks, with
each maximum equal to its minimum so blocks stay fixed-size.
*/
DEFAULT_ALLOCATION_SIZES :: Allocation_Sizes {
    min_device_memblock_size = 256 * MEMBLOCK_MB,
    max_device_memblock_size = 256 * MEMBLOCK_MB,
    min_host_memblock_size   = 64 * MEMBLOCK_MB,
    max_host_memblock_size   = 64 * MEMBLOCK_MB,
}

/*
Builds block-size settings from a device and a host block size.

Both sizes are clamped to the supported range. The maximums start out equal to
the minimums (fixed-size blocks) until raised through
`allocation_sizes_with_max_device_memblock_size` or
`allocation_sizes_with_max_host_memblock_size`.

Inputs:

- `device_memblock_size`: Requested size of shared device-local blocks.
- `host_memblock_size`: Requested size of shared host-visible blocks.

Returns:

- Settings whose minimums and maximums are both the clamped sizes.
*/
allocation_sizes_new :: proc(device_memblock_size, host_memblock_size: u64) -> Allocation_Sizes {
    // Both sizes go through the same clamp and 4MB rounding.
    device := allocation_sizes_adjust(device_memblock_size, "Device")
    host := allocation_sizes_adjust(host_memblock_size, "Host")
    return Allocation_Sizes{
        min_device_memblock_size = device,
        max_device_memblock_size = device,
        min_host_memblock_size   = host,
        max_host_memblock_size   = host,
    }
}

/*
Raises the largest shared device-local block the allocator may create.

The new maximum is clamped like any other block size and can never drop below
the configured minimum, so growth stays monotonic.

Inputs:

- `sizes`: Settings to copy and adjust.
- `size`: Requested maximum shared device-local block size.

Returns:

- The adjusted copy; `sizes` itself is untouched.
*/
allocation_sizes_with_max_device_memblock_size :: proc(
    sizes: Allocation_Sizes,
    size: u64,
) -> Allocation_Sizes {
    // Work on a copy: the caller's settings are passed by value.
    sizes := sizes
    adjusted := allocation_sizes_adjust(size, "Device")
    sizes.max_device_memblock_size = max(adjusted, sizes.min_device_memblock_size)
    return sizes
}

/*
Raises the largest shared host-visible block the allocator may create.

The new maximum is clamped like any other block size and can never drop below
the configured minimum, so growth stays monotonic.

Inputs:

- `sizes`: Settings to copy and adjust.
- `size`: Requested maximum shared host-visible block size.

Returns:

- The adjusted copy; `sizes` itself is untouched.
*/
allocation_sizes_with_max_host_memblock_size :: proc(
    sizes: Allocation_Sizes,
    size: u64,
) -> Allocation_Sizes {
    // Work on a copy: the caller's settings are passed by value.
    sizes := sizes
    adjusted := allocation_sizes_adjust(size, "Host")
    sizes.max_host_memblock_size = max(adjusted, sizes.min_host_memblock_size)
    return sizes
}

/*
Clamps a requested block size to the supported range and rounds it up.

Sizes below 4MB are raised to 4MB, sizes above 256MB are lowered to 256MB, and
a size that is still not a multiple of 4MB is rounded up to the next multiple
with a warning naming `kind`.

Inputs:

- `size`: Requested block size in bytes.
- `kind`: Block kind printed in the rounding warning, e.g. `Device`.

Returns:

- `size` clamped to 4MB..256MB and rounded up to a multiple of 4MB.
*/
@(private)
allocation_sizes_adjust :: proc(size: u64, kind: string) -> u64 {
    size := size
    // Clamp first, so the rounding below can never push past the 256MB ceiling.
    if size < 4 * MEMBLOCK_MB do size = 4 * MEMBLOCK_MB
    if size > 256 * MEMBLOCK_MB do size = 256 * MEMBLOCK_MB

    // Already a whole number of 4MB units: nothing to round or log.
    if size % (4 * MEMBLOCK_MB) == 0 {
        return size
    }

    // Round up to the next 4MB boundary.
    val := size / (4 * MEMBLOCK_MB) + 1
    new_size := val * 4 * MEMBLOCK_MB
    log.warnf("%s memory block size must be a multiple of 4MB, clamping to %dMB",
        kind, new_size / MEMBLOCK_MB)
    return new_size
}

/*
Returns the size of the next shared memory block for a memory type.

The block doubles for every general-purpose block the memory type already has,
starting at the minimum and capped by the maximum, so a memory type that is
already large does not keep allocating its smallest block size.

Inputs:

- `self`: Size settings holding the minimum and maximum block sizes.
- `is_host`: True for host-visible blocks, false for device-local blocks.
- `count`: Number of general-purpose blocks the memory type already has.

Returns:

- Block size in bytes, between the configured minimum and maximum.
*/
allocation_sizes_get_memblock_size :: proc "contextless" (
    self: Allocation_Sizes,
    is_host: bool,
    count: int,
) -> u64 {
    // Host-visible and device-local blocks have independent size bounds.
    min_size := is_host ? self.min_host_memblock_size : self.min_device_memblock_size
    max_size := is_host ? self.max_host_memblock_size : self.max_device_memblock_size

    // Seven doublings reach the ceiling from the smallest allowed minimum, so
    // the count is capped instead of shifting the base without bound.
    shift := u64(min(count, 7))
    result := min_size << shift
    if result > max_size {
        result = max_size
    }

    return result
}

/*
Kind of resource an allocation backs, which decides granularity conflicts.

The allocator tracks Vulkan's `bufferImageGranularity` rule: a linear resource
and a tiled image must not share one granularity page. `.Free` is the sentinel
an unused chunk carries and never conflicts with anything.
*/
Allocation_Type :: enum {
    // sentinel used internally by sub-allocators for an unused chunk
    Free,
    // Buffers and linear images, which may share a granularity page.
    Linear,
    // Tiled images, which may not share a granularity page with `.Linear`.
    Non_Linear,
}

/*
One live allocation as reported by a sub-allocator.

The name is the fixed buffer the chunk stores, so it is padded and NUL
terminated rather than an owned string.
*/
Allocation_Report :: struct {
    // Diagnostic name of the allocation, NUL padded.
    name:   [ALLOCATION_NAME_LENGTH]u8,
    // Offset of the allocation inside its memory block, in bytes.
    offset: u64,
    // Size of the allocation in bytes.
    size:   u64,
}

/*
Half-open range of allocation indices belonging to one memory block.

The indices refer to `Allocator_Report.allocations`, so the block's allocations
are `allocations[start:end]`.
*/
Allocation_Range :: struct {
    // Index of the block's first allocation in `Allocator_Report.allocations`.
    start: int,
    // Index one past the block's last allocation.
    end:   int,
}

/*
One live memory block together with the allocations it holds.
*/
Memory_Block_Report :: struct {
    // Size of the memory block in bytes.
    size:        u64,
    // Range of the block's allocations in `Allocator_Report.allocations`.
    allocations: Allocation_Range,
}

/*
Snapshot of every allocation a `VK_Allocator` currently has live.

Generated by `vk_allocator_generate_report`; the two dynamic arrays are
allocated with the allocator passed there and freed by
`allocator_report_destroy`.
*/
Allocator_Report :: struct {
    // Every live allocation, grouped by memory block.
    allocations:           [dynamic]Allocation_Report,
    // One entry per live memory block.
    blocks:                [dynamic]Memory_Block_Report,
    // Sum of the sizes of `allocations`.
    total_allocated_bytes: u64,
    // Sum of the sizes of every live memory block.
    total_capacity_bytes:  u64,
}

/*
Frees the dynamic arrays of a report.

The ranges in `r` become invalid; the struct itself is left for the caller to
drop. Both arrays carry the allocator they were created with, so `delete` frees
them with the right allocator whatever the current context allocator is.
*/
allocator_report_destroy :: proc(r: ^Allocator_Report) {
    // Both arrays are owned by the report; the caller keeps the struct itself.
    delete(r.allocations)
    delete(r.blocks)
}

/*
Whether the free list picks the smallest chunk that fits instead of the first.

Configure with `-define:GPU_USE_BEST_FIT=false` to get the first-fit behaviour
of the reference allocator, which is faster but fragments more.
*/
USE_BEST_FIT :: #config(GPU_USE_BEST_FIT, true)

/*
Reports whether two adjacent ranges land on the same granularity page.

The page of the first range is taken from its last byte: a second range starts
on the same granularity page when the first one ends there, which is the
situation Vulkan's `bufferImageGranularity` rule is about.

Inputs:

- `offset_a`: Start of the first range, in bytes.
- `size_a`: Length of the first range in bytes; must be non-zero.
- `offset_b`: Start of the second range, in bytes.
- `page_size`: `bufferImageGranularity` of the device, a power of two.

Returns:

- True when the end of the first range and the start of the second fall on the
  same granularity page.
*/
is_on_same_page :: proc "contextless" (offset_a, size_a, offset_b, page_size: u64) -> bool {
    // Compare the page of A's last byte with the page B starts on.
    end_a := offset_a + size_a - 1
    end_page_a := align_down(end_a, page_size)
    start_page_b := align_down(offset_b, page_size)
    return end_page_a == start_page_b
}

/*
Reports whether two allocation kinds may not share a granularity page.

Free chunks never conflict, and two allocations of the same kind may always
share a page; only a linear and a non-linear resource next to each other do.

Inputs:

- `type_a`: Kind of the first allocation.
- `type_b`: Kind of the second allocation.

Returns:

- True when the two kinds must be separated onto different pages.
*/
has_granularity_conflict :: proc "contextless" (type_a, type_b: Allocation_Type) -> bool {
    // A free chunk is not a resource, so it never conflicts with a neighbour.
    if type_a == .Free || type_b == .Free {
        return false
    }
    return type_a != type_b
}

/*
One contiguous range of a memory block.

Chunks form a doubly linked list through `prev` and `next`, ordered by offset,
so a chunk can be merged with its neighbours without searching the map.
*/
Memory_Chunk :: struct {
    // Id of this chunk, unique inside the owning sub-allocator.
    chunk_id:        u64,
    // Length of the range in bytes, including any alignment padding it absorbed.
    size:            u64,
    // Offset of the range from the start of the memory block, in bytes.
    offset:          u64,
    // Kind of resource holding the range, or `.Free` when the range is unused.
    allocation_type: Allocation_Type,
    // Diagnostic name of the allocation, NUL padded.
    name:            [ALLOCATION_NAME_LENGTH]u8,
    // Id of the next chunk in offset order, or 0 at the end of the block.
    next:            u64,
    // Id of the previous chunk in offset order, or 0 at the start of the block.
    prev:            u64,
}

/*
Splits one memory block between any number of allocations.

Chunks form a doubly linked list in offset order and are tracked in two maps:
`chunks` holds every chunk by id, and `free_chunks` holds the ids of the chunks
currently free. Freeing a chunk merges it with free neighbours, so the block can
return to a single free chunk. Unsynchronized: callers must serialize operations
on an instance, which Vulkan memory types provide with their per-type RW_Mutex.
*/
Free_List_Allocator :: struct {
    // Size of the whole memory block in bytes.
    size:             u64,
    // Bytes handed out to live allocations, including absorbed padding.
    allocated:        u64,
    // Next chunk id to hand out; ids start at 2 because id 1 is the first chunk.
    chunk_id_counter: u64,
    // Every chunk of the block, free or live, keyed by chunk id.
    chunks:           map[u64]Memory_Chunk,
    // Ids of the chunks that are free, used as the allocation search set.
    free_chunks:      map[u64]bool,
    // Allocator backing both maps.
    allocator:        runtime.Allocator,
}

/*
Sets up a free-list sub-allocator over a block of `size` bytes.

The block starts as one free chunk with id 1 covering the whole range, and the
chunk id counter starts at 2 so id 1 is never handed out again.

Inputs:

- `self`: Sub-allocator to initialize; any previous contents are dropped.
- `size`: Size of the memory block in bytes.
- `backing_allocator`: Allocator for the chunk maps.
- `loc`: Caller location reported by the nil assertion.
*/
free_list_allocator_init :: proc(
    self: ^Free_List_Allocator,
    size: u64,
    backing_allocator: runtime.Allocator,
    loc := #caller_location,
) {
    assert(self != nil, "Invalid free list allocator object", loc)
    // Start from a zero value so a re-initialized instance owns no stale maps.
    self^ = {}
    self.size = size
    // id 1 is taken by the initial chunk below
    self.chunk_id_counter = 2
    self.chunks = make(map[u64]Memory_Chunk, backing_allocator)
    self.free_chunks = make(map[u64]bool, backing_allocator)
    self.allocator = backing_allocator
    self.chunks[1] = Memory_Chunk{
        chunk_id = 1,
        size = size,
        offset = 0,
        allocation_type = .Free,
    }
    self.free_chunks[1] = true
}

/*
Releases the chunk maps of a free-list sub-allocator.

Live allocations are not walked or reported here; the memory block that held
them is destroyed by the caller.

Inputs:

- `self`: Sub-allocator to tear down.
- `loc`: Caller location reported by the nil assertion.
*/
free_list_allocator_uninit :: proc(self: ^Free_List_Allocator, loc := #caller_location) {
    assert(self != nil, "Invalid free list allocator object", loc)
    // The maps are freed with the allocator that created them.
    context.allocator = self.allocator
    delete(self.chunks)
    delete(self.free_chunks)
    // reset memory
    self^ = {}
}

/*
Hands out the next chunk id of a sub-allocator.

Ids are never reused, so a stale id refers to a chunk that no longer exists and
is rejected by the free path instead of freeing a live allocation.

Inputs:

- `self`: Sub-allocator to take an id from.
- `loc`: Caller location reported by the nil assertion.

Returns:

- `id`: Fresh chunk id, never zero.
- `err`: `.Out_Of_Memory` when the id counter is exhausted.
*/
@(private)
free_list_next_chunk_id :: proc(
    self: ^Free_List_Allocator,
    loc := #caller_location,
) -> (
    id: u64,
    err: Allocator_Error,
) {
    assert(self != nil, "Invalid free list allocator object", loc)
    // Running out of ids is treated as an allocation failure, not an internal
    // error: the block simply cannot hand out another chunk.
    if self.chunk_id_counter == max(u64) {
        return 0, .Out_Of_Memory // end of the id counter, no more allocations possible
    }
    id = self.chunk_id_counter
    self.chunk_id_counter += 1
    return id, .None
}

/*
Merges `chunk_right` into `chunk_left` and removes `chunk_right`.

Both chunks must be free and adjacent in offset order, with `chunk_left`
directly before `chunk_right`. `chunk_left` keeps its id and grows to cover
both ranges, so the merged chunk stays reachable through `free_chunks`.

Inputs:

- `self`: Sub-allocator owning both chunks.
- `chunk_left`: Id of the chunk that absorbs its successor.
- `chunk_right`: Id of the chunk that is removed.
- `loc`: Caller location reported by the nil assertion.

Returns:

- `.None` on success, `.Internal` when either chunk or the successor link is
  missing.
*/
@(private)
free_list_merge_chunks :: proc(
    self: ^Free_List_Allocator,
    chunk_left, chunk_right: u64,
    loc := #caller_location,
) -> Allocator_Error {
    assert(self != nil, "Invalid free list allocator object", loc)
    // Read the absorbed chunk before it is removed from the maps.
    right, right_ok := self.chunks[chunk_right]
    if !right_ok {
        return .Internal
    }
    delete_key(&self.chunks, chunk_right)
    delete_key(&self.free_chunks, chunk_right)

    left, left_ok := self.chunks[chunk_left]
    if !left_ok {
        return .Internal
    }
    // `left` takes over the range and the successor link of `right`.
    left.next = right.next
    left.size += right.size
    self.chunks[chunk_left] = left

    // The chunk after `right` now points back at `left`.
    if right.next != 0 {
        right_next, ok := self.chunks[right.next]
        if !ok {
            return .Internal
        }
        right_next.prev = chunk_left
        self.chunks[right.next] = right_next
    }

    return .None
}

/*
Reserves `size` bytes aligned to `alignment` inside the block.

The free chunks are scanned for one that can hold the request, taking the
smallest chunk that fits when `USE_BEST_FIT` is set and the first fit
otherwise. A chunk whose tail is larger than the request is split: the new
prefix becomes a live chunk with a fresh id, while the remainder stays free
under the chunk's original id. When the request fills the chunk exactly the
chunk is reused in place, so no extra record is created.

Granularity is honoured on both sides of the range: an offset that lands on a
page shared with a neighbour of a different kind is pushed to the next page
boundary, and a range that would still share a page with a conflicting
successor is skipped in favour of another chunk.

Inputs:

- `self`: Sub-allocator to allocate from.
- `size`: Bytes to reserve.
- `alignment`: Power-of-two alignment of the returned offset, in bytes.
- `allocation_type`: Kind of resource the range backs, used for granularity
  conflicts.
- `granularity`: `bufferImageGranularity` of the device, in bytes.
- `name`: Diagnostic name stored on the new chunk; an empty name gets the
  placeholder `<Unnamed FreeList allocation>`.
- `loc`: Caller location reported by the nil assertion.

Returns:

- `offset`: Start of the reserved range inside the block, in bytes.
- `chunk_id`: Id to pass to `free_list_allocator_free`.
- `err`: `.Out_Of_Memory` when no chunk fits, `.Internal` when the chunk map is
  inconsistent.

Note:

- Free chunks are walked in map order, so with `USE_BEST_FIT` off the chunk a
  request lands in depends on that order.
*/
free_list_allocator_allocate :: proc(
    self: ^Free_List_Allocator,
    size, alignment: u64,
    allocation_type: Allocation_Type,
    granularity: u64,
    name: string,
    loc := #caller_location,
) -> (
    offset: u64,
    chunk_id: u64,
    err: Allocator_Error,
) {
    assert(self != nil, "Invalid free list allocator object", loc)

    // Cheap reject before scanning: the block as a whole cannot hold the
    // request even if it were entirely free.
    free_size := self.size - self.allocated
    if size > free_size {
        return 0, 0, .Out_Of_Memory
    }

    // Best candidate found so far; id 0 means "none yet", since ids start at 1.
    best_fit_id: u64
    best_offset: u64
    best_aligned_size: u64
    best_chunk_size: u64

    for id in self.free_chunks {
        chunk, ok := self.chunks[id]
        if !ok {
            return 0, 0, .Internal
        }
        if chunk.size < size {
            continue
        }

        // First guess: the start of the chunk aligned up to the request.
        off := u64(mem.align_forward_int(int(chunk.offset), int(alignment)))

        // A conflicting predecessor on the same granularity page pushes the
        // range to the next page boundary.
        if chunk.prev != 0 {
            prev, prev_ok := self.chunks[chunk.prev]
            if !prev_ok {
                return 0, 0, .Internal
            }
            if is_on_same_page(prev.offset, prev.size, off, granularity) &&
                    has_granularity_conflict(prev.allocation_type, allocation_type) {
                off = u64(mem.align_forward_int(int(off), int(granularity)))
            }
        }

        // The chunk has to cover the alignment padding as well as the request.
        padding := off - chunk.offset
        aligned_size := padding + size
        if aligned_size > chunk.size {
            continue
        }

        // A conflicting successor means this page cannot be used: try the next
        // chunk instead of bumping past the successor.
        if chunk.next != 0 {
            next, next_ok := self.chunks[chunk.next]
            if !next_ok {
                return 0, 0, .Internal
            }
            if is_on_same_page(off, size, next.offset, granularity) &&
                    has_granularity_conflict(allocation_type, next.allocation_type) {
                continue
            }
        }

        when USE_BEST_FIT {
            // Keep the tightest chunk, so large requests still find a chunk
            // big enough to hold them later.
            if best_fit_id == 0 || chunk.size < best_chunk_size {
                best_fit_id = id
                best_aligned_size = aligned_size
                best_offset = off
                best_chunk_size = chunk.size
            }
        } else {
            // First fit: take the chunk as soon as it fits.
            best_fit_id = id
            best_aligned_size = aligned_size
            best_offset = off
            best_chunk_size = chunk.size
            break
        }
    }

    if best_fit_id == 0 {
        return 0, 0, .Out_Of_Memory
    }
    first_fit_id := best_fit_id

    result_id: u64

    current_name := len(name) > 0 ? name : "<Unnamed FreeList allocation>"

    if best_chunk_size > best_aligned_size {
        // Peel a new "used" chunk off the front of the matched free chunk;
        // the free chunk shrinks in place and keeps its own id as the
        // trailing remainder.
        new_id, id_err := free_list_next_chunk_id(self)
        if id_err != .None {
            return 0, 0, id_err
        }

        free_chunk, ok := self.chunks[first_fit_id]
        if !ok {
            return 0, 0, .Internal
        }

        new_chunk := Memory_Chunk{
            chunk_id        = new_id,
            size            = best_aligned_size,
            offset          = free_chunk.offset,
            allocation_type = allocation_type,
            prev            = free_chunk.prev,
            next            = first_fit_id,
        }

        str_copy_to_array(new_chunk.name[:], current_name)

        // The remainder starts right after the peeled range and points back at
        // the new chunk.
        free_chunk.prev = new_id
        free_chunk.offset += best_aligned_size
        free_chunk.size -= best_aligned_size
        self.chunks[first_fit_id] = free_chunk

        // The chunk before the peeled one now points at it instead of at the
        // shrunk free chunk.
        if new_chunk.prev != 0 {
            prev_chunk, prev_ok := self.chunks[new_chunk.prev]
            if !prev_ok {
                return 0, 0, .Internal
            }
            prev_chunk.next = new_id
            self.chunks[new_chunk.prev] = prev_chunk
        }

        self.chunks[new_id] = new_chunk
        result_id = new_id
    } else {
        // Perfect fit (padding + size == the free chunk's size): reuse
        // the free chunk's own id instead of splitting.
        chunk, ok := self.chunks[first_fit_id]
        if !ok {
            return 0, 0, .Internal
        }
        chunk.allocation_type = allocation_type
        chunk.name = {}
        str_copy_to_array(chunk.name[:], current_name)
        self.chunks[first_fit_id] = chunk

        // The chunk is no longer free, so it leaves the search set.
        delete_key(&self.free_chunks, first_fit_id)
        result_id = first_fit_id
    }

    self.allocated += best_aligned_size
    return best_offset, result_id, .None
}

/*
Releases a chunk handed out by `free_list_allocator_allocate`.

The chunk is marked free again and merged with a free successor and then with a
free predecessor, so a span freed in pieces still comes back as one contiguous
free chunk.

Inputs:

- `self`: Sub-allocator owning the chunk.
- `id`: Chunk id returned by the matching allocation.
- `loc`: Caller location reported by the nil assertion.

Returns:

- `.None` on success, `.Internal` for a zero or unknown id, or the merge error
  of an inconsistent chunk.
*/
free_list_allocator_free :: proc(
    self: ^Free_List_Allocator,
    id: u64,
    loc := #caller_location,
) -> Allocator_Error {
    assert(self != nil, "Invalid free list allocator object", loc)

    // Ids are never reused, so 0 and unknown ids cannot name a live chunk.
    if id == 0 { return .Internal }

    chunk, ok := self.chunks[id]
    if !ok { return .Internal }

    // Mark the chunk free before merging; it joins the search set as well.
    chunk.allocation_type = .Free
    chunk.name = {}
    self.allocated -= chunk.size
    self.chunks[id] = chunk
    self.free_chunks[id] = true

    next_id := chunk.next
    prev_id := chunk.prev

    // Merge forward first: a later backward merge then covers both sides in
    // one chunk.
    if next_id != 0 {
        next_chunk, next_ok := self.chunks[next_id]
        if next_ok && next_chunk.allocation_type == .Free {
            free_list_merge_chunks(self, id, next_id) or_return
        }
    }

    // The predecessor absorbed the merged chunk, so `id` may be gone by now.
    if prev_id != 0 {
        prev_chunk, prev_ok := self.chunks[prev_id]
        if prev_ok && prev_chunk.allocation_type == .Free {
            free_list_merge_chunks(self, prev_id, id) or_return
        }
    }

    return .None
}

/*
Changes the diagnostic name of a live chunk.

Inputs:

- `self`: Sub-allocator owning the chunk.
- `id`: Chunk id returned by the matching allocation.
- `name`: New name, truncated to the name buffer.
- `loc`: Caller location reported by the nil assertion.

Returns:

- `.None` on success, `.Internal` for a zero or unknown id or for a chunk that
  has already been freed.
*/
free_list_allocator_rename :: proc(
    self: ^Free_List_Allocator,
    id: u64,
    name: string,
    loc := #caller_location,
) -> Allocator_Error {
    assert(self != nil, "Invalid free list allocator object", loc)
    // Ids are never reused, so 0 and unknown ids cannot name a live chunk.
    if id == 0 { return .Internal }
    chunk, ok := self.chunks[id]
    if !ok { return .Internal }
    // A free chunk is not an allocation, so there is nothing to rename.
    if chunk.allocation_type == .Free {
        return .Internal // attempting to rename a freed allocation
    }
    str_copy_to_array(chunk.name[:], name)
    self.chunks[id] = chunk
    return .None
}

/*
Collects one report entry per live chunk of the block.

Inputs:

- `self`: Sub-allocator to report on.
- `allocator`: Allocator backing the returned slice.
- `loc`: Caller location reported by the nil assertion.

Returns:

- Slice of allocation reports, allocated with `allocator`; the caller owns and
  frees it. Free chunks are left out.
*/
free_list_allocator_report_allocations :: proc(
    self: ^Free_List_Allocator,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Allocation_Report {
    assert(self != nil, "Invalid free list allocator object", loc)
    reports := make([dynamic]Allocation_Report, allocator)
    for _, chunk in self.chunks {
        // Free chunks are not allocations.
        if chunk.allocation_type == .Free {
            continue
        }
        append(&reports, Allocation_Report{
            name = chunk.name,
            offset = chunk.offset,
            size = chunk.size,
        })
    }
    return reports[:]
}

/*
Logs every chunk of the block that is still live.

Called while the allocator shuts down when `log_leaks_on_shutdown` is set.

Inputs:

- `self`: Sub-allocator to check for leaks.
- `memory_type_index`: Memory type the block belongs to, printed in the log.
- `memory_block_index`: Index of the block inside its memory type, printed in
  the log.
- `loc`: Caller location reported by the nil assertion.
*/
free_list_allocator_report_memory_leaks :: proc(
    self: ^Free_List_Allocator,
    memory_type_index, memory_block_index: int,
    loc := #caller_location,
) {
    assert(self != nil, "Invalid free list allocator object", loc)
    for id, &chunk in self.chunks {
        // Free chunks are not leaks.
        if chunk.allocation_type == .Free {
            continue
        }
        // The name buffer decodes to an empty string when the allocation was
        // made without a name, so an empty name gets the placeholder.
        name := str_from_array(chunk.name[:])
        if len(name) == 0 {
            name = "<Unnamed FreeList allocation>"
        }
        log.warnf("leak detected: {{" +
            "chunk_id: %d, size: 0x%x, " +
            "offset: 0x%x, " +
            "memory type: %d, " +
            "memory block: %d, " +
            "name: %s}}",
            id, chunk.size, chunk.offset, memory_type_index, memory_block_index, name)
    }
}

/*
Backs a dedicated block that holds exactly one allocation.

Used for allocations that own their memory block: driver-required dedicated
allocations and allocations too large for a shared block. There is nothing to
split, so the allocator only tracks whether the one allocation is live.
Unsynchronized: callers must serialize operations on an instance, which Vulkan
memory types provide with their per-type RW_Mutex.
*/
Dedicated_Block_Allocator :: struct {
    // Size of the whole memory block in bytes.
    size:      u64,
    // Bytes handed out: either 0 or the full block size.
    allocated: u64,
    // Diagnostic name of the one allocation, NUL padded.
    name:      [ALLOCATION_NAME_LENGTH]u8,
    // Allocator the block was created with; kept for symmetry with the free
    // list allocator.
    allocator: runtime.Allocator,
}

/*
Sets up a dedicated block allocator over a block of `size` bytes.

The one allocation a dedicated block serves has to be exactly `size` bytes
wide, so the size is remembered and checked again on allocate.

Inputs:

- `self`: Sub-allocator to initialize.
- `size`: Size of the memory block in bytes.
- `backing_allocator`: Allocator kept for symmetry with the free list
  allocator; nothing is allocated from it.
- `loc`: Caller location reported by the nil assertion.
*/
dedicated_block_allocator_init :: proc(
    self: ^Dedicated_Block_Allocator,
    size: u64,
    backing_allocator: runtime.Allocator,
    loc := #caller_location,
) {
    assert(self != nil, "Invalid dedicated block allocator object", loc)
    // Only the block size and the backing allocator matter; there is nothing to
    // split, so no maps are created.
    self.size = size
    self.allocator = backing_allocator
}

/*
Tears down a dedicated block allocator.

The allocator owns no allocation of its own, so only the remembered backing
allocator is restored.

Inputs:

- `self`: Sub-allocator to tear down.
- `loc`: Caller location reported by the nil assertion.
*/
dedicated_block_allocator_uninit :: proc(
    self: ^Dedicated_Block_Allocator,
    loc := #caller_location,
) {
    assert(self != nil, "Invalid dedicated block allocator object", loc)
    // Keep the backing allocator in effect for the caller's teardown, matching
    // the free list allocator.
    context.allocator = self.allocator
}

/*
Hands the whole block to its one allocation.

Alignment and granularity are not consumed here: the block is a single
allocation that starts at offset 0, which is aligned to anything.

Inputs:

- `self`: Sub-allocator to allocate from.
- `size`: Bytes requested; must equal the block size.
- `alignment`: Unused; accepted so the sub-allocator interface matches the free
  list allocator's.
- `allocation_type`: Unused, for the same reason.
- `granularity`: Unused, for the same reason.
- `name`: Diagnostic name stored on the block.

Returns:

- `offset`: Always 0, the start of the block.
- `chunk_id`: Always 1, the sentinel for the one allocation.
- `err`: `.Out_Of_Memory` when the allocation was already handed out,
  `.Internal` when `size` does not match the block size.
*/
dedicated_block_allocator_allocate :: proc(
    self: ^Dedicated_Block_Allocator,
    size, alignment: u64,
    allocation_type: Allocation_Type,
    granularity: u64,
    name: string,
    loc := #caller_location,
) -> (
    offset: u64,
    chunk_id: u64,
    err: Allocator_Error,
) {
    assert(self != nil, "Invalid dedicated block allocator object", loc)
    if self.allocated != 0 {
        // a dedicated block only ever holds one allocation
        return 0, 0, .Out_Of_Memory
    }
    if self.size != size {
        // dedicated block size must match the allocation size
        return 0, 0, .Internal
    }
    self.allocated = size
    current_name := len(name) > 0 ? name : "<Unnamed Dedicated allocation>"
    str_copy_to_array(self.name[:], current_name)
    // chunk_id 1 is the sentinel for "the one allocation"
    return 0, 1, .None
}

/*
Gives the block back so its one allocation can be made again.

Inputs:

- `self`: Sub-allocator to free from.
- `id`: Chunk id of the allocation; only the sentinel 1 is accepted.
- `loc`: Caller location reported by the nil assertion.

Returns:

- `.None` on success, `.Internal` for any other id.
*/
dedicated_block_allocator_free :: proc(
    self: ^Dedicated_Block_Allocator,
    id: u64,
    loc := #caller_location,
) -> Allocator_Error {
    assert(self != nil, "Invalid dedicated block allocator object", loc)
    // The block only ever holds chunk 1, so any other id is stale.
    if id != 1 {
        return .Internal
    }
    self.allocated = 0
    self.name = {}
    return .None
}

/*
Changes the diagnostic name of the block's one allocation.

Inputs:

- `self`: Sub-allocator to rename in.
- `id`: Chunk id of the allocation; only the sentinel 1 is accepted.
- `name`: New name, truncated to the name buffer.
- `loc`: Caller location reported by the nil assertion.

Returns:

- `.None` on success, `.Internal` for any other id.
*/
dedicated_block_allocator_rename :: proc(
    self: ^Dedicated_Block_Allocator,
    id: u64,
    name: string,
    loc := #caller_location,
) -> Allocator_Error {
    assert(self != nil, "Invalid dedicated block allocator object", loc)
    // The block only ever holds chunk 1, so any other id is stale.
    if id != 1 {
        return .Internal
    }
    str_copy_to_array(self.name[:], name)
    return .None
}

/*
Collects a report entry when the block's one allocation is live.

Inputs:

- `self`: Sub-allocator to report on.
- `allocator`: Allocator backing the returned slice.
- `loc`: Caller location passed to the allocation of the report slice.

Returns:

- Slice holding one entry at offset 0 covering the whole block, or an empty
  slice when the block is free; the caller owns and frees it.
*/
dedicated_block_allocator_report_allocations :: proc(
    self: ^Dedicated_Block_Allocator,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Allocation_Report {
    reports := make([dynamic]Allocation_Report, allocator, loc = loc)
    if self.allocated != 0 {
        // The name buffer decodes to an empty string when the allocation was
        // made without a name, so an empty name gets the placeholder.
        name := str_from_array(self.name[:])
        if len(name) == 0 {
            name = "<Unnamed Dedicated allocation>"
        }
        append(&reports, Allocation_Report{offset = 0, size = self.size})
        last_report := &reports[len(reports)-1]
        str_copy_to_array(last_report.name[:], name)
    }
    return reports[:]
}

/*
Logs the block's one allocation when it is still live.

Called while the allocator shuts down when `log_leaks_on_shutdown` is set.

Inputs:

- `self`: Sub-allocator to check for leaks.
- `memory_type_index`: Memory type the block belongs to, printed in the log.
- `memory_block_index`: Index of the block inside its memory type, printed in
  the log.
- `loc`: Caller location, carried so every sub-allocator entry point takes the
  same trailing arguments.
*/
dedicated_block_allocator_report_memory_leaks :: proc(
    self: ^Dedicated_Block_Allocator,
    memory_type_index, memory_block_index: int,
    loc := #caller_location,
) {
    // A free dedicated block has nothing live in it.
    if self.allocated == 0 {
        return
    }
    // The name buffer decodes to an empty string when the allocation was made
    // without a name, so an empty name gets the placeholder.
    name := str_from_array(self.name[:])
    if len(name) == 0 {
        name = "<Unnamed Dedicated allocation>"
    }
    log.warnf(
        "leak detected: {{" +
        "size: 0x%x, " +
        "memory type: %d, " +
        "memory block: %d, " +
        "name: %s, " +
        "dedicated: true}}",
        self.size, memory_type_index, memory_block_index, name)
}

/*
Either sub-allocator a memory block can hold.

A block created for many allocations holds a `Free_List_Allocator`; a block
created for exactly one allocation holds a `Dedicated_Block_Allocator`. The
`sub_allocator_*` procedures dispatch on the active variant, so callers never
have to know which one a block holds.
*/
Sub_Allocator :: union {
    // Block shared by many allocations.
    Free_List_Allocator,
    // Block owned by exactly one allocation.
    Dedicated_Block_Allocator,
}

/*
Tears down the active sub-allocator variant.

Inputs:

- `self`: Sub-allocator to destroy.
- `loc`: Caller location reported by the nil assertions of the variant.
*/
sub_allocator_destroy :: proc(self: ^Sub_Allocator, loc := #caller_location) {
    // Switching on a pointer keeps the variant in place for the callee.
    switch &v in self^ {
    case Free_List_Allocator:
        free_list_allocator_uninit(&v, loc)
    case Dedicated_Block_Allocator:
        dedicated_block_allocator_uninit(&v, loc)
    }
}

/*
Allocates from the active sub-allocator variant.

Inputs:

- `self`: Sub-allocator to allocate from.
- `size`: Bytes to reserve.
- `alignment`: Power-of-two alignment of the returned offset, in bytes.
- `allocation_type`: Kind of resource the range backs.
- `granularity`: `bufferImageGranularity` of the device, in bytes.
- `name`: Diagnostic name stored on the allocation.
- `loc`: Caller location forwarded to the variant.

Returns:

- `offset`: Start of the reserved range inside the block, in bytes.
- `chunk_id`: Id to pass to `sub_allocator_free`.
- `err`: Error of the active variant, or `.Internal` when the union is empty.
*/
sub_allocator_allocate :: proc(
    self: ^Sub_Allocator,
    size, alignment: u64,
    allocation_type: Allocation_Type,
    granularity: u64,
    name: string,
    loc := #caller_location,
) -> (
    offset: u64,
    chunk_id: u64,
    err: Allocator_Error,
) {
    // Dispatch on the variant the union currently holds.
    switch &v in self^ {
    case Free_List_Allocator:
        return free_list_allocator_allocate(
            &v, size, alignment, allocation_type, granularity, name, loc)
    case Dedicated_Block_Allocator:
        return dedicated_block_allocator_allocate(
            &v, size, alignment, allocation_type, granularity, name, loc)
    }
    // A zero union value matches no variant.
    return 0, 0, .Internal
}

/*
Frees a chunk of the active sub-allocator variant.

Inputs:

- `self`: Sub-allocator owning the chunk.
- `id`: Chunk id returned by the matching allocation.
- `loc`: Caller location forwarded to the variant.

Returns:

- `.None` on success, the variant's error otherwise, or `.Internal` when the
  union is empty.
*/
sub_allocator_free :: proc(
    self: ^Sub_Allocator,
    id: u64,
    loc := #caller_location,
) -> Allocator_Error {
    // Dispatch on the variant the union currently holds.
    switch &v in self^ {
    case Free_List_Allocator:
        return free_list_allocator_free(&v, id, loc)
    case Dedicated_Block_Allocator:
        return dedicated_block_allocator_free(&v, id, loc)
    }
    return .Internal
}

/*
Renames a live allocation of the active sub-allocator variant.

Inputs:

- `self`: Sub-allocator owning the allocation.
- `id`: Chunk id returned by the matching allocation.
- `name`: New name, truncated to the name buffer.
- `loc`: Caller location forwarded to the variant.

Returns:

- `.None` on success, the variant's error otherwise, or `.Internal` when the
  union is empty.
*/
sub_allocator_rename_allocation :: proc(
    self: ^Sub_Allocator,
    id: u64,
    name: string,
    loc := #caller_location,
) -> Allocator_Error {
    // Dispatch on the variant the union currently holds.
    switch &v in self^ {
    case Free_List_Allocator:
        return free_list_allocator_rename(&v, id, name, loc)
    case Dedicated_Block_Allocator:
        return dedicated_block_allocator_rename(&v, id, name, loc)
    }
    return .Internal
}

/*
Reports whether the block holds no live allocation.

Inputs:

- `self`: Sub-allocator to inspect.

Returns:

- True when nothing is allocated, including for an empty union.
*/
sub_allocator_is_empty :: proc(self: ^Sub_Allocator) -> bool {
    // Both variants track the size they handed out, so one check covers both.
    switch v in self^ {
    case Free_List_Allocator:
        return v.allocated == 0
    case Dedicated_Block_Allocator:
        return v.allocated == 0
    }
    return true
}

/*
Reports whether the block can host allocations other than the one it was made
for.

Only shared blocks can take general allocations; dedicated and oversized
blocks are skipped when an allocation searches the existing blocks.

Inputs:

- `sa`: Sub-allocator to inspect.

Returns:

- True for a free-list block, false for a dedicated block or an empty union.
*/
sub_allocator_supports_general_allocations :: proc(sa: ^Sub_Allocator) -> bool {
    // Only the free list splits its block between several allocations.
    switch _ in sa^ {
    case Free_List_Allocator:
        return true
    case Dedicated_Block_Allocator:
        return false
    }
    return false
}

/*
Collects the allocation reports of the active sub-allocator variant.

Inputs:

- `self`: Sub-allocator to report on.
- `allocator`: Allocator backing the returned slice.
- `loc`: Caller location forwarded to the variant.

Returns:

- Slice of allocation reports allocated with `allocator`; the caller owns and
  frees it.
*/
sub_allocator_report_allocations :: proc(
    self: ^Sub_Allocator,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Allocation_Report {
    // Dispatch on the variant the union currently holds.
    switch &v in self^ {
    case Free_List_Allocator:
        return free_list_allocator_report_allocations(&v, allocator, loc)
    case Dedicated_Block_Allocator:
        return dedicated_block_allocator_report_allocations(&v, allocator, loc)
    }
    // Both variants return above, so this is only reached for an empty union.
    unreachable()
}

/*
Logs the live allocations of the active sub-allocator variant.

Inputs:

- `self`: Sub-allocator to check for leaks.
- `memory_type_index`: Memory type the block belongs to, printed in the log.
- `memory_block_index`: Index of the block inside its memory type, printed in
  the log.
- `loc`: Caller location forwarded to the variant.
*/
sub_allocator_report_memory_leaks :: proc(
    self: ^Sub_Allocator,
    memory_type_index, memory_block_index: int,
    loc := #caller_location,
) {
    // Dispatch on the variant the union currently holds.
    switch &v in self^ {
    case Free_List_Allocator:
        free_list_allocator_report_memory_leaks(&v, memory_type_index, memory_block_index, loc)
    case Dedicated_Block_Allocator:
        dedicated_block_allocator_report_memory_leaks(
            &v, memory_type_index, memory_block_index, loc)
    }
}

/*
Overload group allocating from either sub-allocator by its concrete type.
*/
allocator_allocate :: proc {
    // Free list blocks host many allocations, dedicated blocks exactly one.
    free_list_allocator_allocate,
    dedicated_block_allocator_allocate,
}

/*
Overload group freeing from either sub-allocator by its concrete type.
*/
allocator_free :: proc {
    // Dispatches on the sub-allocator type the caller holds.
    free_list_allocator_free,
    dedicated_block_allocator_free,
}

/*
Overload group renaming in either sub-allocator by its concrete type.
*/
allocator_rename :: proc {
    // Dispatches on the sub-allocator type the caller holds.
    free_list_allocator_rename,
    dedicated_block_allocator_rename,
}
