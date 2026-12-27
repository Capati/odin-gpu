#+build !js
package gpu_allocator

// Core
import "base:runtime"
import "core:log"
import "core:math"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan memory blocks, memory types and the allocator that ties them together.

`VK_Allocator` keeps one `VK_Memory_Type` per memory type of the device, and
each memory type keeps the `VK_Memory_Block`s allocated from it. A block is one
`vkAllocateMemory` allocation: it is either shared between many allocations
through a free list or owned by the single allocation it was created for. A
`VK_Allocation` is the handle a caller holds, naming the block and chunk it
lives in together with its offset, mapped pointer and diagnostic name.

Memory-type selection lives in `vk_allocator_allocate`: it matches the preferred
property flags of the requested `Memory_Location` first and relaxes them when no
type has them. Every entry point that touches block state takes the owning
memory type's `RW_Mutex`, so allocations on different memory types proceed
concurrently.
*/

/*
One live allocation inside a Vulkan memory block.

The allocation borrows its memory: the block it points into owns the
`VkDeviceMemory` and frees it once its last allocation goes away, so a
`VK_Allocation` must not outlive the free call that releases it.
*/
VK_Allocation :: struct {
    // Id of the sub-allocator chunk holding the range, or 0 for a null
    // allocation.
    chunk_id:             u64,
    // Offset of the range inside its memory block, in bytes.
    offset:               u64,
    // Size of the range in bytes.
    size:                 u64,
    // Index of the owning block in `VK_Memory_Type.memory_blocks`.
    memory_block_index:   int,
    // Index of the owning memory type in `VK_Allocator.memory_types`.
    memory_type_index:    int,
    // Vulkan memory handle of the block the range lives in.
    device_memory:        vk.DeviceMemory,
    // Host pointer of the range when its block is mapped, else nil.
    mapped_ptr:           rawptr,
    // True when the block was created as a dedicated allocation for this
    // resource rather than shared.
    dedicated_allocation: bool,
    // Property flags of the memory type the range was allocated from.
    memory_properties:    vk.MemoryPropertyFlags,
    // Diagnostic name of the allocation, NUL padded.
    name:                 [ALLOCATION_NAME_LENGTH]u8,
}

/*
Reports whether `a` is a null allocation.

A null allocation names no chunk, so freeing or renaming it is a no-op and it
must never be dereferenced as mapped memory.
*/
vk_allocation_is_null :: proc(a: ^VK_Allocation) -> bool {
    // Chunk ids start at 1, so 0 can only mean "nothing allocated".
    return a.chunk_id == 0
}

/*
Returns the host-mapped bytes of an allocation.

The slice covers this allocation's range only, so two allocations mapped out of
the same block see disjoint slices.

Inputs:

- `a`: Allocation to view.

Returns:

- Bytes of the allocation, or nil when its memory is not host mapped.
*/
vk_allocation_mapped_slice :: proc(a: ^VK_Allocation) -> []byte {
    // Unmapped allocations have no host view at all.
    if a.mapped_ptr == nil {
        return nil
    }
    // `mapped_ptr` already points at the allocation's offset inside the block.
    return ([^]byte)(a.mapped_ptr)[:a.size]
}

/*
One Vulkan memory allocation together with the sub-allocator that splits it.

The block owns the `VkDeviceMemory` handle and the host mapping, if any; both
are released by `vk_memory_block_destroy`. The sub-allocator decides whether the
block is shared or belongs to one allocation.
*/
VK_Memory_Block :: struct {
    // Vulkan memory handle; owned by the block.
    device_memory: vk.DeviceMemory,
    // Size of the memory allocation in bytes.
    size:          u64,
    // Host pointer of the whole block when it is mapped, else nil.
    mapped_ptr:    rawptr,
    // Allocator handing out ranges of the block.
    sub_allocator: Sub_Allocator,
    // True when the block was created as a driver dedicated allocation for a
    // buffer or image.
    dedicated:     bool,
}

/*
Resolves a memory-block slot to the block it holds.

Inputs:

- `memory_blocks`: Block slots of one memory type.
- `index`: Slot to resolve; must be inside `memory_blocks`.

Returns:

- `block`: The block stored in the slot.
- `err`: `.Internal` when the slot is empty, which is how a released block is
  marked.

Note:

- Bounds checking is off for speed. Callers pass indices taken from a
  `VK_Allocation` or from the slot loops of this file.
*/
@(private="file")
@(optimization_mode="favor_size")
vk_memory_block_ptr :: proc "contextless" (
    memory_blocks: []Maybe(VK_Memory_Block),
    #any_int index: int,
) -> (
    block: ^VK_Memory_Block,
    err: Allocator_Error,
) #no_bounds_check {
    // An empty slot is how a destroyed block is marked.
    if m, m_ok := &memory_blocks[index].?; m_ok {
        return m, .None
    }
    return nil, .Internal
}

/*
Creates the Vulkan memory of one block and the sub-allocator that serves it.

`vkAllocateMemory` is called with the optional memory-allocate flags and the
dedicated-allocation info chained only as far as the request needs them. When
`mapped` is set the memory is mapped for the whole lifetime of the block. The
sub-allocator is a dedicated block when the allocation scheme is dedicated or
when `requires_personal_block` is set, and a free list otherwise.

Inputs:

- `device`: Vulkan device the memory is allocated from.
- `fp`: Allocator entry points used to allocate and map.
- `size`: Size of the memory allocation in bytes.
- `mem_type_index`: Memory type to allocate from.
- `mapped`: Whether the memory is mapped right away.
- `buffer_device_address`: Whether the memory needs device-address support.
- `scheme`: Allocation scheme; a dedicated scheme chains a
  `VkMemoryDedicatedAllocateInfo` naming the target buffer or image.
- `requires_personal_block`: Whether the block serves one oversized allocation
  instead of being shared.
- `block`: Receives the created block on success.
- `backing_allocator`: Allocator for the sub-allocator's maps.

Returns:

- `.None` on success, `.Out_Of_Memory` when the device is out of memory,
  `.Failed_To_Map` when mapping failed, or `.Internal` for any other
  `vkAllocateMemory` error.

Note:

- Everything created here is released again on failure, so the caller can treat
  the output block as untouched whenever this returns an error.
*/
vk_memory_block_new :: proc(
    device: vk.Device,
    fp: VK_Functions,
    size: u64,
    mem_type_index: int,
    mapped: bool,
    buffer_device_address: bool,
    scheme: VK_Allocation_Scheme,
    requires_personal_block: bool,
    block: ^VK_Memory_Block,
    backing_allocator: runtime.Allocator,
) -> (
    err: Allocator_Error,
) {
    // Optional structs are only chained into the `pNext` list when needed, so
    // they stay valid for the duration of the call.
    flags_info := vk.MemoryAllocateFlagsInfo{
        sType = .MEMORY_ALLOCATE_FLAGS_INFO,
        flags = {.DEVICE_ADDRESS},
    }
    dedicated_info := vk.MemoryDedicatedAllocateInfo{
        sType = .MEMORY_DEDICATED_ALLOCATE_INFO,
    }

    alloc_info := vk.MemoryAllocateInfo{
        sType           = .MEMORY_ALLOCATE_INFO,
        allocationSize  = vk.DeviceSize(size),
        memoryTypeIndex = u32(mem_type_index),
    }

    // Device-address allocations must say so at allocate time; the flag goes
    // first in the chain so the dedicated info below can prepend itself.
    if buffer_device_address {
        flags_info.pNext = alloc_info.pNext
        alloc_info.pNext = &flags_info
    }

    // A dedicated allocation has to name the buffer or image it is dedicated to.
    switch scheme.kind {
    case .Dedicated_Buffer:
        dedicated_info.buffer = scheme.buffer
        dedicated_info.pNext = alloc_info.pNext
        alloc_info.pNext = &dedicated_info
    case .Dedicated_Image:
        dedicated_info.image = scheme.image
        dedicated_info.pNext = alloc_info.pNext
        alloc_info.pNext = &dedicated_info
    case .Gpu_Allocator_Managed:
        // nothing extra to chain
    }

    device_memory: vk.DeviceMemory
    alloc_result := fp.AllocateMemory(device, &alloc_info, nil, &device_memory)
    if alloc_result != .SUCCESS {
        // Running out of device memory is a normal allocation failure; every
        // other result is a real error worth logging.
        if alloc_result == .ERROR_OUT_OF_DEVICE_MEMORY {
            return .Out_Of_Memory
        }
        log.errorf("unexpected error in vkAllocateMemory: %v", alloc_result)
        return .Internal
    }

    // The memory handle exists from here on, so any later failure has to give
    // it back.
    defer if err != .None {
        fp.FreeMemory(device, device_memory, nil)
    }

    mapped_ptr: rawptr
    if mapped {
        map_result := fp.MapMemory(
            device, device_memory, 0, vk.DeviceSize(vk.WHOLE_SIZE), {}, &mapped_ptr)
        if map_result != .SUCCESS {
            log.errorf("failed to map memory: %v", map_result)
            return .Failed_To_Map
        }
        // A successful map with a null pointer would leave every mapped slice
        // unusable, so it is treated as a mapping failure.
        if mapped_ptr == nil {
            log.error("vkMapMemory returned a null pointer")
            return .Failed_To_Map
        }
    }

    // A dedicated scheme and an oversized allocation both need a block of their
    // own; only a managed allocation small enough for a shared block gets a
    // free list.
    sub_allocator: Sub_Allocator
    dedicated := scheme.kind != .Gpu_Allocator_Managed
    if dedicated || requires_personal_block {
        sub_allocator = Dedicated_Block_Allocator{}
        dedicated_block_allocator_init(
            &sub_allocator.(Dedicated_Block_Allocator),
            size,
            backing_allocator)
    } else {
        sub_allocator = Free_List_Allocator{}
        free_list_allocator_init(
            &sub_allocator.(Free_List_Allocator),
            size,
            backing_allocator)
    }

    block^ = {
        device_memory = device_memory,
        size          = size,
        mapped_ptr    = mapped_ptr,
        sub_allocator = sub_allocator,
        dedicated     = dedicated,
    }

    return .None
}

/*
Releases the Vulkan memory of a block and its sub-allocator.

The mapping is dropped when the block has one, the memory is freed and the
sub-allocator is torn down. The block is zeroed afterwards.

Inputs:

- `self`: Block to destroy.
- `device`: Vulkan device that owns `self.device_memory`.
- `fp`: Allocator entry points used to unmap and free.
- `loc`: Caller location reported by the nil assertion.

Note:

- The caller must have freed every allocation the block held; nothing here
  checks or reports leaks.
- The memory handle is freed unconditionally, so a caller that keeps a second
  copy of the block has to clear that copy as well: a zeroed block holds a null
  handle that must not be freed again.
*/
vk_memory_block_destroy :: proc(
    self: ^VK_Memory_Block,
    device: vk.Device,
    fp: VK_Functions,
    loc := #caller_location,
) {
    assert(self != nil, "Invalid VK memory block", loc)
    // Only a mapped block has a mapping to drop.
    if self.mapped_ptr != nil {
        fp.UnmapMemory(device, self.device_memory)
    }
    // The handle is freed unconditionally; callers drop the slot that names the
    // block before destroying it, so no copy can reach this with a null handle.
    fp.FreeMemory(device, self.device_memory, nil)
    sub_allocator_destroy(&self.sub_allocator)
    self^ = {}
}

/*
One Vulkan memory type: its property flags, its blocks and the lock over them.

Vulkan exposes a fixed table of memory types, each pointing at a heap and
carrying property flags such as device-local or host-visible. The allocator
keeps one of these per type, built up front by `vk_allocator_init`; blocks are
created on demand and kept for reuse.
*/
VK_Memory_Type :: struct {
    // Blocks allocated from this memory type; an empty slot is `nil`.
    memory_blocks:         [dynamic]Maybe(VK_Memory_Block),
    // Property flags Vulkan reports for this memory type.
    memory_properties:     vk.MemoryPropertyFlags,
    // Index of this type in the device's memory type table.
    memory_type_index:     int,
    // Index of the memory heap this type allocates from.
    heap_index:            int,
    // True when the type is host visible, so its blocks are mapped.
    mappable:              bool,
    // Number of live shared blocks, which sets the size the next shared block
    // gets.
    active_general_blocks: int,
    // Whether blocks of this type need device-address support.
    buffer_device_address: bool,
    // Allocator backing the block array and every sub-allocator inside it.
    allocator:             runtime.Allocator,
    // Protects memory_blocks and every sub-allocator it contains. Each memory
    // type is independent, so allocations using different memory types proceed
    // concurrently. All entry points acquire this before accessing block state.
    mtx:                   sync.RW_Mutex,
}

/*
Allocates from one memory type under its lock.

Inputs:

- `self`: Memory type to allocate from.
- `device`: Vulkan device the memory is allocated from.
- `fp`: Allocator entry points used to create blocks.
- `desc`: Allocation request; its requirements carry the size and alignment.
- `granularity`: `bufferImageGranularity` of the device, in bytes.
- `allocation_sizes`: Block-size settings for new shared blocks.
- `allocation`: Receives the allocation on success.

Returns:

- `.None` on success, or the error of the failed allocation.

Note:

- The memory type serializes its own block state, so callers do not hold a lock
  themselves.
*/
vk_memory_type_allocate :: proc(
    self: ^VK_Memory_Type,
    device: vk.Device,
    fp: VK_Functions,
    desc: VK_Allocation_Create_Desc,
    granularity: u64,
    allocation_sizes: Allocation_Sizes,
    allocation: ^VK_Allocation,
) -> (
    err: Allocator_Error,
) {
    // The guard unlocks `mtx` when this procedure returns.
    sync.guard(&self.mtx)
    return vk_memory_type_allocate_locked(
        self, device, fp, desc, granularity, allocation_sizes, allocation)
}

/*
Allocates from one memory type.

The request goes to a block of its own when the allocation scheme is dedicated
or when the size does not fit into the shared block size the memory type would
create next. Otherwise the existing shared blocks are searched newest first, and
only when none of them has room is a new shared block created.

Inputs:

- `self`: Memory type to allocate from.
- `device`: Vulkan device the memory is allocated from.
- `fp`: Allocator entry points used to create blocks.
- `desc`: Allocation request; its requirements carry the size and alignment.
- `granularity`: `bufferImageGranularity` of the device, in bytes.
- `allocation_sizes`: Block-size settings for new shared blocks.
- `allocation`: Receives the allocation on success.

Returns:

- `.None` on success, or the error of the failed allocation.

Note:

- Caller must hold `self.mtx` exclusively.
*/
@(private = "file")
vk_memory_type_allocate_locked :: proc(
    self: ^VK_Memory_Type,
    device: vk.Device,
    fp: VK_Functions,
    desc: VK_Allocation_Create_Desc,
    granularity: u64,
    allocation_sizes: Allocation_Sizes,
    allocation: ^VK_Allocation,
) -> (
    err: Allocator_Error,
) {
    // Buffers and linear images may share a granularity page with their
    // neighbours, tiled images may not.
    allocation_type := Allocation_Type.Non_Linear
    if desc.linear {
        allocation_type = .Linear
    }

    is_host := .HOST_VISIBLE in self.memory_properties
    // Size of the next shared block, which also decides whether this request
    // can be shared at all.
    memblock_size := allocation_sizes_get_memblock_size(
        allocation_sizes, is_host, self.active_general_blocks)

    size := u64(desc.requirements.size)
    alignment := u64(desc.requirements.alignment)

    dedicated_allocation := desc.allocation_scheme.kind != .Gpu_Allocator_Managed
    requires_personal_block := size > memblock_size

    current_name := len(desc.name) > 0 ? desc.name : "<Unnamed vk allocation>"

    // Dedicated / oversized allocations always get their own block
    if dedicated_allocation || requires_personal_block {
        new_block: VK_Memory_Block
        vk_memory_block_new(
            device,
            fp,
            size,
            self.memory_type_index,
            self.mappable,
            self.buffer_device_address,
            desc.allocation_scheme,
            requires_personal_block,
            &new_block,
            self.allocator,
        ) or_return

        // Take the first empty slot left by a destroyed block, or grow the
        // array when every slot is in use. Slots are never removed, so the
        // indices held by live allocations stay valid.
        block_index := -1
        for i in 0 ..< len(self.memory_blocks) {
            if _, occupied := self.memory_blocks[i].?; !occupied {
                block_index = i
                break
            }
        }
        if block_index < 0 {
            append(&self.memory_blocks, new_block)
            block_index = len(self.memory_blocks) - 1
        } else {
            self.memory_blocks[block_index] = new_block
        }

        // Any failure below has to undo the registration: the slot is cleared
        // before the block is destroyed, so a later `vk_allocator_uninit` cannot
        // free the same handle twice.
        defer if err != .None {
            self.memory_blocks[block_index] = nil
            vk_memory_block_destroy(&new_block, device, fp)
        }

        mem_block := vk_memory_block_ptr(self.memory_blocks[:], block_index) or_return

        offset, chunk_id := sub_allocator_allocate(
            &mem_block.sub_allocator,
            size,
            alignment,
            allocation_type,
            granularity,
            current_name) or_return

        // The dedicated block allocator only ever hands out offset 0, so the
        // block's own mapped pointer is already the allocation's.
        allocation^ = {
            chunk_id             = chunk_id,
            offset               = offset,
            size                 = size,
            memory_block_index   = block_index,
            memory_type_index    = self.memory_type_index,
            device_memory        = mem_block.device_memory,
            mapped_ptr           = mem_block.mapped_ptr,
            memory_properties    = self.memory_properties,
            dedicated_allocation = dedicated_allocation,
        }

        str_copy_to_array(allocation.name[:], current_name)

        return .None
    }

    // General allocations: try to fit into an existing shared block, searching
    // newest-first. Tracks the highest empty slot while scanning for reuse if a
    // new block is needed.
    empty_block_index := -1
    for i := len(self.memory_blocks) - 1; i >= 0; i -= 1 {
        mem_block, mb_err := vk_memory_block_ptr(self.memory_blocks[:], i)
        if mb_err != .None {
            // Remember the newest free slot; a new block reuses it below.
            if empty_block_index < 0 {
                empty_block_index = i
            }
            continue // empty slot
        }
        if !sub_allocator_supports_general_allocations(&mem_block.sub_allocator) {
            continue // dedicated/oversized block, cannot host shared allocations
        }

        offset, chunk_id, alloc_err := sub_allocator_allocate(
            &mem_block.sub_allocator,
            size,
            alignment,
            allocation_type,
            granularity,
            current_name)
        if alloc_err == .None {
            // Blocks are mapped as a whole, so the allocation's host pointer is
            // the block's base pointer shifted by its offset.
            mapped_ptr: rawptr
            if mem_block.mapped_ptr != nil {
                mapped_ptr = rawptr(uintptr(mem_block.mapped_ptr) + uintptr(offset))
            }
            allocation^ = {
                chunk_id             = chunk_id,
                offset               = offset,
                size                 = size,
                memory_block_index   = i,
                memory_type_index    = self.memory_type_index,
                device_memory        = mem_block.device_memory,
                memory_properties    = self.memory_properties,
                mapped_ptr           = mapped_ptr,
                dedicated_allocation = false,
            }
            str_copy_to_array(allocation.name[:], current_name)
            return .None
        } else if alloc_err != .Out_Of_Memory {
            return alloc_err // a real error, not just "this block is full"
        }
        // else: block is full, keep searching.
    }

    // No existing block had room: grow a new shared block,
    // reusing the empty slot found during the scan above when available.
    new_block: VK_Memory_Block
    vk_memory_block_new(
        device,
        fp,
        memblock_size,
        self.memory_type_index,
        self.mappable,
        self.buffer_device_address,
        desc.allocation_scheme,
        false,
        &new_block,
        self.allocator,
    ) or_return

    new_block_index: int
    if empty_block_index >= 0 {
        self.memory_blocks[empty_block_index] = new_block
        new_block_index = empty_block_index
    } else {
        append(&self.memory_blocks, new_block)
        new_block_index = len(self.memory_blocks) - 1
    }

    // The new block counts towards the size of the next shared block, so it is
    // counted before anything else can fail.
    self.active_general_blocks += 1

    // Roll the block back out again on any failure below: the slot is cleared,
    // the count is restored and the memory released, leaving the memory type as
    // it was before the call.
    defer if err != .None {
        self.memory_blocks[new_block_index] = nil
        self.active_general_blocks -= 1
        vk_memory_block_destroy(&new_block, device, fp)
    }

    mem_block := vk_memory_block_ptr(self.memory_blocks[:], new_block_index) or_return

    offset, chunk_id, alloc_err := sub_allocator_allocate(
        &mem_block.sub_allocator,
        size,
        alignment,
        allocation_type,
        granularity,
        current_name)
    if alloc_err != .None {
        // A fresh block sized specifically for this allocation failing is a
        // bug in the allocator, not a real out-of-memory condition.
        log.errorf("allocation that must succeed failed (this is a bug): %v", alloc_err)
        return .Internal
    }

    // Blocks are mapped as a whole, so the allocation's host pointer is the
    // block's base pointer shifted by its offset.
    mapped_ptr: rawptr
    if mem_block.mapped_ptr != nil {
        mapped_ptr = rawptr(uintptr(mem_block.mapped_ptr) + uintptr(offset))
    }

    allocation^ = {
        chunk_id             = chunk_id,
        offset               = offset,
        size                 = size,
        memory_block_index   = new_block_index,
        memory_type_index    = self.memory_type_index,
        device_memory        = mem_block.device_memory,
        mapped_ptr           = mapped_ptr,
        memory_properties    = self.memory_properties,
        dedicated_allocation = false,
    }

    str_copy_to_array(allocation.name[:], current_name)

    return .None
}

/*
Frees an allocation from one memory type under its lock.

Inputs:

- `self`: Memory type the allocation came from.
- `allocation`: Allocation to free; zeroed on success.
- `device`: Vulkan device that owns the block's memory.
- `fp`: Allocator entry points used to destroy an emptied block.
- `loc`: Caller location forwarded to the free path.

Returns:

- `.None` on success, or the error of the sub-allocator free.

Note:

- The memory type serializes its own block state, so callers do not hold a lock
  themselves.
*/
vk_memory_type_free :: proc(
    self: ^VK_Memory_Type,
    allocation: ^VK_Allocation,
    device: vk.Device,
    fp: VK_Functions,
    loc := #caller_location,
) -> Allocator_Error {
    // The guard unlocks `mtx` when this procedure returns.
    sync.guard(&self.mtx)
    return vk_memory_type_free_locked(self, allocation, device, fp, loc)
}

/*
Frees an allocation and destroys its block once the block is empty.

A dedicated block, or any shared block that is not the memory type's last one,
is destroyed as soon as it holds no allocation. One shared block is always kept
alive, so the next allocation of the type has a ready-made block to land in.

Inputs:

- `self`: Memory type the allocation came from.
- `allocation`: Allocation to free; zeroed on success.
- `device`: Vulkan device that owns the block's memory.
- `fp`: Allocator entry points used to destroy an emptied block.
- `loc`: Caller location reported by the nil assertion.

Returns:

- `.None` on success, or the error of the sub-allocator free.

Note:

- Caller must hold `self.mtx` exclusively.
*/
@(private = "file")
vk_memory_type_free_locked :: proc(
    self: ^VK_Memory_Type,
    allocation: ^VK_Allocation,
    device: vk.Device,
    fp: VK_Functions,
    loc := #caller_location,
) -> Allocator_Error {
    assert(allocation != nil, "Invalid allocation object", loc)

    block_idx := allocation.memory_block_index

    mem_block := vk_memory_block_ptr(self.memory_blocks[:], block_idx) or_return
    sub_allocator_free(&mem_block.sub_allocator, allocation.chunk_id, loc) or_return

    // Destroy the block once it's empty, unless it's a shared block and the
    // only one left, so there's always at least one ready for reuse.
    is_dedicated_or_not_last_general_block :=
        !sub_allocator_supports_general_allocations(
            &mem_block.sub_allocator) || self.active_general_blocks > 1

    if sub_allocator_is_empty(&mem_block.sub_allocator) && is_dedicated_or_not_last_general_block {
        // The block is about to be destroyed, so the slot has to be cleared
        // first: `mem_block` points into the array and a stale slot would make
        // the shutdown path free the same handle twice.
        block_copy := mem_block^
        if sub_allocator_supports_general_allocations(&block_copy.sub_allocator) {
            self.active_general_blocks -= 1
        }
        self.memory_blocks[block_idx] = nil
        vk_memory_block_destroy(&block_copy, device, fp)
    }

    // The allocation no longer refers to any block.
    allocation^ = {}

    return .None
}

/*
The Vulkan procedures the allocator calls.

Collected once by `vk_allocator_init` and stored on the allocator, so the rest of
the code never touches the global Vulkan table directly.
*/
VK_Functions :: struct {
    // Reads the memory types and heaps of a physical device.
    GetPhysicalDeviceMemoryProperties: vk.ProcGetPhysicalDeviceMemoryProperties,
    // Reads the device limits, including `bufferImageGranularity`.
    GetPhysicalDeviceProperties:       vk.ProcGetPhysicalDeviceProperties,
    // Allocates the device memory of a block.
    AllocateMemory:                    vk.ProcAllocateMemory,
    // Frees the device memory of a block.
    FreeMemory:                        vk.ProcFreeMemory,
    // Maps a block for host access.
    MapMemory:                         vk.ProcMapMemory,
    // Drops the mapping of a block.
    UnmapMemory:                       vk.ProcUnmapMemory,
}

/*
Collects the allocator entry points from the global Vulkan table.

Used where only the global procedures are loaded; the device-level procedures
come from `create_device_vulkan_functions`.

Inputs:

- `loc`: Caller location reported by the nil assertions.

Returns:

- Entry points bound to the global Vulkan procedures.
*/
create_vulkan_functions :: proc(loc := #caller_location) -> VK_Functions {
    // Basic validation
    assert(vk.GetPhysicalDeviceMemoryProperties != nil,
        "VULKAN: invalid [VkGetPhysicalDeviceMemoryProperties] function", loc)
    assert(vk.GetPhysicalDeviceProperties != nil,
        "VULKAN: invalid [VkGetPhysicalDeviceProperties] function", loc)
    assert(vk.AllocateMemory != nil, "VULKAN: invalid [VkAllocateMemory] function", loc)
    assert(vk.FreeMemory != nil, "VULKAN: invalid [VkFreeMemory] function", loc)
    assert(vk.MapMemory != nil, "VULKAN: invalid [VkMapMemory] function", loc)
    assert(vk.UnmapMemory != nil, "VULKAN: invalid [VkUnmapMemory] function", loc)
    // Every procedure the allocator calls is present, so the copy is safe.
    return {
        GetPhysicalDeviceMemoryProperties = vk.GetPhysicalDeviceMemoryProperties,
        GetPhysicalDeviceProperties       = vk.GetPhysicalDeviceProperties,
        AllocateMemory                    = vk.AllocateMemory,
        FreeMemory                        = vk.FreeMemory,
        MapMemory                         = vk.MapMemory,
        UnmapMemory                       = vk.UnmapMemory,
    }
}

/*
Collects the allocator entry points from a device dispatch table.

The device-level procedures come from `fp`, so memory is allocated and freed
through the device the allocator serves. The physical-device queries stay on the
global table: Vulkan exposes them per instance, not per device.

Inputs:

- `fp`: Device dispatch table of the device the allocator serves.
- `loc`: Caller location reported by the nil assertions.

Returns:

- Entry points bound to the device procedures and the global queries.
*/
create_device_vulkan_functions :: proc(
    fp: vk.Device_VTable,
    loc := #caller_location,
) -> VK_Functions {
    // Basic validation
    assert(vk.GetPhysicalDeviceMemoryProperties != nil,
        "VULKAN: invalid [VkGetPhysicalDeviceMemoryProperties] function", loc)
    assert(vk.GetPhysicalDeviceProperties != nil,
        "VULKAN: invalid [VkGetPhysicalDeviceProperties] function", loc)
    assert(fp.AllocateMemory != nil, "VULKAN: invalid [VkAllocateMemory] function", loc)
    assert(fp.FreeMemory != nil, "VULKAN: invalid [VkFreeMemory] function", loc)
    assert(fp.MapMemory != nil, "VULKAN: invalid [VkMapMemory] function", loc)
    assert(fp.UnmapMemory != nil, "VULKAN: invalid [VkUnmapMemory] function", loc)
    // Device procedures are taken from the device, the queries from the loader.
    return {
        GetPhysicalDeviceMemoryProperties = vk.GetPhysicalDeviceMemoryProperties,
        GetPhysicalDeviceProperties       = vk.GetPhysicalDeviceProperties,
        AllocateMemory                    = fp.AllocateMemory,
        FreeMemory                        = fp.FreeMemory,
        MapMemory                         = fp.MapMemory,
        UnmapMemory                       = fp.UnmapMemory,
    }
}

/*
Vulkan memory allocator: one memory type per Vulkan memory type, each with its
own blocks.

Created by `vk_allocator_init` and torn down by `vk_allocator_uninit`. The
allocator itself holds no Vulkan memory; everything lives in the blocks the
memory types own.
*/
VK_Allocator :: struct {
    // One entry per memory type of the device, indexed by type index.
    memory_types:             [dynamic]VK_Memory_Type,
    // Heaps of the device, indexed by `VK_Memory_Type.heap_index`.
    memory_heaps:             [dynamic]vk.MemoryHeap,
    // Device the blocks are allocated from.
    device:                   vk.Device,
    // Vulkan procedures the allocator calls.
    fp:                       VK_Functions,
    // `bufferImageGranularity` of the device, in bytes.
    buffer_image_granularity: u64,
    // Which diagnostics the allocator logs.
    debug_settings:           Allocator_Debug_Settings,
    // Block-size settings for shared blocks.
    allocation_sizes:         Allocation_Sizes,
    // Allocator backing the allocator's own state.
    allocator:                runtime.Allocator,
}

/*
Everything `vk_allocator_init` needs to build an allocator.

`physical_device` is only used for the memory type, heap and limit queries; the
device procedures do the allocation.
*/
VK_Allocator_Create_Desc :: struct {
    // Physical device the memory types and limits are read from.
    physical_device:       vk.PhysicalDevice,
    // Device that owns any memory the allocator creates.
    device:                vk.Device,
    // Vulkan procedures the allocator calls.
    vulkan_functions:      VK_Functions,
    // Which diagnostics the allocator logs.
    debug_settings:        Allocator_Debug_Settings,
    // Whether blocks need device-address support.
    buffer_device_address: bool,
    // Block-size settings for shared blocks.
    allocation_sizes:      Allocation_Sizes,
}

/*
Who owns the memory an allocation lives in.

A managed allocation is carved out of a block shared with other allocations. A
dedicated allocation gets its own `VkDeviceMemory` that the driver also knows is
dedicated to the named buffer or image.
*/
VK_Allocation_Scheme_Kind :: enum {
    // Memory for this resource is allocated/managed by gpu_allocator
    Gpu_Allocator_Managed,
    // Driver-managed dedicated allocation for a specific buffer
    Dedicated_Buffer,
    // Driver-managed dedicated allocation for a specific image
    Dedicated_Image,
}

/*
Allocation scheme of one allocation request.

The kind decides whether the memory is shared or dedicated, and the buffer and
image handles are only read for the matching kind: they are what the driver is
told the dedicated memory belongs to.
*/
VK_Allocation_Scheme :: struct {
    // Which scheme the request uses.
    kind:   VK_Allocation_Scheme_Kind,
    // valid when kind == .Dedicated_Buffer
    buffer: vk.Buffer,
    // valid when kind == .Dedicated_Image
    image:  vk.Image,
}

/*
The default allocation scheme: gpu_allocator owns and shares the memory.
*/
VK_ALLOCATION_SCHEME_MANAGED :: VK_Allocation_Scheme {
    kind = .Gpu_Allocator_Managed,
}

/*
Builds a dedicated allocation scheme for `buffer`.

Inputs:

- `buffer`: Vulkan buffer the memory is dedicated to.

Returns:

- Scheme whose kind is `.Dedicated_Buffer`.
*/
vk_allocation_scheme_dedicated_buffer :: proc "contextless" (
    buffer: vk.Buffer,
) -> VK_Allocation_Scheme {
    // The image handle stays zero: it is unused for a buffer scheme.
    return { kind = .Dedicated_Buffer, buffer = buffer }
}

/*
Builds a dedicated allocation scheme for `image`.

Inputs:

- `image`: Vulkan image the memory is dedicated to.

Returns:

- Scheme whose kind is `.Dedicated_Image`.
*/
vk_allocation_scheme_dedicated_image :: proc "contextless" (
    image: vk.Image,
) -> VK_Allocation_Scheme {
    // The buffer handle stays zero: it is unused for an image scheme.
    return { kind = .Dedicated_Image, image = image }
}

/*
One allocation request.

The requirements come straight from Vulkan, so the allocator never has to guess
the size or alignment a resource needs.
*/
VK_Allocation_Create_Desc :: struct {
    // Diagnostic name of the allocation, shown in logs and reports.
    name:              string,
    // Size, alignment and memory type bits of the resource being allocated.
    requirements:      vk.MemoryRequirements,
    // Which kind of memory the allocation should come from.
    location:          Memory_Location,
    // true for buffers / linear textures, false for tiled (regular) textures
    linear:            bool,
    // Whether the memory is shared or dedicated to a resource.
    allocation_scheme: VK_Allocation_Scheme,
}

/*
Discovers the memory types and heaps of a physical device and readies the
allocator.

The memory type table, the heap table and the device limits are read once here;
blocks are created lazily by `vk_allocator_allocate` afterwards.

Inputs:

- `self`: Allocator to initialize.
- `desc`: Device, entry points and settings the allocator runs with.
- `backing_allocator`: Allocator for the memory type and heap tables and for
  every block map created later.
- `loc`: Caller location reported by the assertions.

Returns:

- `.None` on success, `.Invalid_Allocator_Create_Desc` when the descriptor has
  no device or no physical device.

Note:

- The Vulkan procedures in `desc.vulkan_functions` must be non-nil; a missing
  one panics instead of failing the call.
*/
vk_allocator_init :: proc(
    self: ^VK_Allocator,
    desc: VK_Allocator_Create_Desc,
    backing_allocator: runtime.Allocator,
    loc := #caller_location,
) -> Allocator_Error {
    assert(self != nil, "VULKAN: Invalid [out] allocator", loc)

    // Both handles are needed: the physical device for the queries and the
    // device for the allocations.
    if desc.device == nil || desc.physical_device == nil {
        return .Invalid_Allocator_Create_Desc
    }

    assert(desc.vulkan_functions.GetPhysicalDeviceMemoryProperties != nil,
        "VULKAN: invalid [VkGetPhysicalDeviceMemoryProperties] function", loc)
    assert(desc.vulkan_functions.GetPhysicalDeviceProperties != nil,
        "VULKAN: invalid [VkGetPhysicalDeviceProperties] function", loc)
    assert(desc.vulkan_functions.AllocateMemory != nil,
        "VULKAN: invalid [VkAllocateMemory] function", loc)
    assert(desc.vulkan_functions.FreeMemory != nil,
        "VULKAN: invalid [VkFreeMemory] function", loc)
    assert(desc.vulkan_functions.MapMemory != nil,
        "VULKAN: invalid [VkMapMemory] function", loc)
    assert(desc.vulkan_functions.UnmapMemory != nil,
        "VULKAN: invalid [VkUnmapMemory] function", loc)

    self.device = desc.device
    self.fp = desc.vulkan_functions
    self.debug_settings = desc.debug_settings
    self.allocation_sizes = desc.allocation_sizes
    self.allocator = backing_allocator

    mem_props: vk.PhysicalDeviceMemoryProperties
    self.fp.GetPhysicalDeviceMemoryProperties(desc.physical_device, &mem_props)

    memory_type_count := int(mem_props.memoryTypeCount)
    memory_heap_count := int(mem_props.memoryHeapCount)

    // Optional dump of the device's memory layout, which is what the
    // memory-type selection below works with.
    if desc.debug_settings.log_memory_information {
        log.debugf("VULKAN: memory type count: %d", memory_type_count)
        log.debugf("VULKAN: memory heap count: %d", memory_heap_count)
        for i in 0 ..< memory_type_count {
            mtp := mem_props.memoryTypes[i]
            log.debugf("VULKAN: memory type[%d]: prop flags: %v, heap[%d]",
                i, mtp.propertyFlags, mtp.heapIndex)
        }
        for i in 0 ..< memory_heap_count {
            heap := mem_props.memoryHeaps[i]
            log.debugf("VULKAN: heap[%d] flags: %v, size: %d MiB",
                i, heap.flags, heap.size / (1024 * 1024))
        }
    }

    // One `VK_Memory_Type` per Vulkan memory type, indexed by its type index so
    // `memory_type_index` can be used as the array index directly.
    self.memory_types = make([dynamic]VK_Memory_Type, 0, memory_type_count, backing_allocator)
    for i in 0 ..< memory_type_count {
        vk_mt := mem_props.memoryTypes[i]
        mt := VK_Memory_Type{
            memory_properties     = vk_mt.propertyFlags,
            memory_type_index     = i,
            heap_index            = int(vk_mt.heapIndex),
            mappable              = .HOST_VISIBLE in vk_mt.propertyFlags,
            active_general_blocks = 0,
            buffer_device_address = desc.buffer_device_address,
            allocator             = backing_allocator,
        }
        // The block array is still empty, so its allocator is set here before
        // anything can append to it.
        mt.memory_blocks.allocator = backing_allocator
        append(&self.memory_types, mt)
    }

    // Heap sizes are what memory-type selection prefers, so they are copied out
    // of the properties struct instead of re-querying the device later.
    self.memory_heaps = make([dynamic]vk.MemoryHeap, 0, memory_heap_count, backing_allocator)
    for i in 0 ..< memory_heap_count {
        append(&self.memory_heaps, mem_props.memoryHeaps[i])
    }

    physical_device_properties: vk.PhysicalDeviceProperties
    self.fp.GetPhysicalDeviceProperties(desc.physical_device, &physical_device_properties)

    // Granularity decides when a linear and a tiled resource may not share a
    // page, so it is cached for every allocation.
    self.buffer_image_granularity  = u64(physical_device_properties.limits.bufferImageGranularity)

    return .None
}

/*
Reports leaks and releases every memory block the allocator created.

Inputs:

- `self`: Allocator to tear down.

Note:

- The caller must have stopped every allocation, free, rename and report call
  that uses this allocator.
*/
vk_allocator_uninit :: proc(self: ^VK_Allocator) {
    // The memory type and heap tables and every block map are freed with the
    // allocator that created them, so the context allocator is switched first.
    context.allocator = self.allocator

    if self.debug_settings.log_leaks_on_shutdown {
        vk_allocator_report_memory_leaks(self)
    }

    // Blocks are released whatever they still hold; the leak report above is
    // the only place those allocations are mentioned.
    for mt_i in 0 ..< len(self.memory_types) {
        mt := &self.memory_types[mt_i]
        for block_i in 0 ..< len(mt.memory_blocks) {
            block, err := vk_memory_block_ptr(mt.memory_blocks[:], block_i)
            if err != .None {
                continue
            }
            vk_memory_block_destroy(block, self.device, self.fp)
            mt.memory_blocks[block_i] = nil
        }
        delete(mt.memory_blocks)
    }

    delete(self.memory_types)
    delete(self.memory_heaps)
}

/*
Finds the memory type that satisfies a request.

A type qualifies when its bit is set in `requirements.memoryTypeBits` and it has
every property flag in `flags`. Among the qualifying types the one backed by the
largest heap wins, so a long run of allocations does not fill a small pool while
a larger one is free; ties keep the first type.

Inputs:

- `self`: Allocator whose memory types and heaps are searched.
- `requirements`: Memory requirements of the resource being allocated.
- `flags`: Property flags the memory type must have.

Returns:

- `index`: Index of the chosen memory type, meaningless when `found` is false.
- `found`: False when no memory type qualifies.
*/
vk_allocator_find_memorytype_index :: proc(
    self: ^VK_Allocator,
    requirements: vk.MemoryRequirements,
    flags: vk.MemoryPropertyFlags,
) -> (
    index: int,
    found: bool,
) {
    // Several types can satisfy the request. Prefer the one backed by the
    // largest heap so a long run of allocations does not fill a small pool
    // while a larger one is available. Ties keep the first type.
    best_heap_size: u64
    for &mt in self.memory_types {
        // The memory type bits are a bitmask indexed by memory type index.
        bit := u64(1) << u64(mt.memory_type_index)
        if bit & u64(requirements.memoryTypeBits) == 0 ||
           (mt.memory_properties & flags) != flags {
            continue
        }
        // A type with every required flag still loses to a type on a bigger
        // heap; equal sizes keep the type found first.
        heap_size := u64(self.memory_heaps[mt.heap_index].size)
        if found && heap_size <= best_heap_size {
            continue
        }
        index = mt.memory_type_index
        best_heap_size = heap_size
        found = true
    }
    return
}

/*
Allocates memory for a resource.

The memory type comes from the requested `Memory_Location`: the preferred flags
of the location are tried first and a relaxed set second. A `Cpu_To_Gpu` request
that still fails is retried once against a plain host-visible, host-coherent
type, because a host-visible device-local type does not exist on every device.

Inputs:

- `self`: Allocator to allocate from.
- `desc`: Allocation request; the requirements need a non-zero size and a
  power-of-two alignment.
- `allocation`: Receives the allocation on success.
- `loc`: Caller location reported by the assertions.

Returns:

- `.None` on success, `.Invalid_Allocation_Create_Desc` for a zero size or a
  non power-of-two alignment, `.No_Compatible_Memory_Type_Found` when no memory
  type matches, or the allocation error of the memory type.
*/
vk_allocator_allocate :: proc(
    self: ^VK_Allocator,
    desc: VK_Allocation_Create_Desc,
    allocation: ^VK_Allocation,
    loc := #caller_location,
) -> (
    err: Allocator_Error,
) {
    assert(self != nil, "VULKAN: invalid allocator object", loc)
    assert(allocation != nil, "VULKAN: invalid allocation object", loc)

    size := u64(desc.requirements.size)
    alignment := u64(desc.requirements.alignment)

    // Vulkan requires a non-zero size and a power-of-two alignment; anything
    // else cannot be satisfied by any memory type.
    if size == 0 || !math.is_power_of_two(int(alignment)) {
        return .Invalid_Allocation_Create_Desc
    }

    if self.debug_settings.log_allocations {
        log.debugf("VULKAN: Allocating `%s` of %d bytes with an alignment of %d.",
            desc.name, size, alignment)
    }

    // Preferred property flags of each location; `.Unknown` accepts any type.
    preferred_bits: vk.MemoryPropertyFlags
    switch desc.location {
    case .Gpu_Only:   preferred_bits = {.DEVICE_LOCAL}
    case .Cpu_To_Gpu: preferred_bits = {.HOST_VISIBLE, .HOST_COHERENT, .DEVICE_LOCAL}
    case .Gpu_To_Cpu: preferred_bits = {.HOST_VISIBLE, .HOST_COHERENT, .HOST_CACHED}
    case .Unknown:    preferred_bits = {}
    }

    memory_type_index, found :=
        vk_allocator_find_memorytype_index(self, desc.requirements, preferred_bits)

    // No type has the full preferred set: fall back to the properties the
    // location cannot do without.
    if !found {
        required_bits: vk.MemoryPropertyFlags
        switch desc.location {
        case .Gpu_Only:               required_bits = {.DEVICE_LOCAL}
        case .Cpu_To_Gpu, .Gpu_To_Cpu: required_bits = {.HOST_VISIBLE, .HOST_COHERENT}
        case .Unknown:                required_bits = {}
        }
        memory_type_index, found =
            vk_allocator_find_memorytype_index(self, desc.requirements, required_bits)
    }

    if !found {
        return .No_Compatible_Memory_Type_Found
    }

    mt := &self.memory_types[memory_type_index]

    // Skip even trying to create a block if the heap can't fit it, avoids
    // validation-layer noise for allocations that could never succeed.
    if size > u64(self.memory_heaps[mt.heap_index].size) {
        err = .Out_Of_Memory
    } else {
        err = vk_memory_type_allocate(
            mt,
            self.device,
            self.fp,
            desc,
            self.buffer_image_granularity,
            self.allocation_sizes,
            allocation)
    }

    // Cpu_To_Gpu allocations that failed get one retry against a plain
    // host-visible+host-coherent memory type (drops the DEVICE_LOCAL preference).
    if desc.location == .Cpu_To_Gpu && err != .None {
        fallback_bits := vk.MemoryPropertyFlags{.HOST_VISIBLE, .HOST_COHERENT}
        fallback_index, fallback_found :=
        vk_allocator_find_memorytype_index(self, desc.requirements, fallback_bits)
        if !fallback_found {
            return .No_Compatible_Memory_Type_Found
        }
        fallback_mt := &self.memory_types[fallback_index]
        return vk_memory_type_allocate(
            fallback_mt,
            self.device,
            self.fp,
            desc,
            self.buffer_image_granularity,
            self.allocation_sizes,
            allocation)
    }

    return err
}

/*
Frees an allocation and drops the memory block behind it when it is now empty.

Inputs:

- `self`: Allocator the allocation came from.
- `allocation`: Allocation to free; zeroed on success.

Returns:

- `.None` on success, or the error of the memory type's free. Freeing a null
  allocation is a no-op that also returns `.None`.

Note:

- Nothing here waits for the GPU: the caller must have stopped using the memory
  before freeing it.
*/
vk_allocator_free :: proc(self: ^VK_Allocator, allocation: ^VK_Allocation) -> Allocator_Error {
    if self.debug_settings.log_frees {
        // A null or unnamed allocation has an empty name buffer, so the log
        // gets a placeholder instead of an empty name.
        name := "<null>"
        if !vk_allocation_is_null(allocation) {
            decoded := str_from_array(allocation.name[:])
            name = len(decoded) > 0 ? decoded : "<Unnamed vk allocation>"
        }
        log.debugf("Freeing `%s`.", name)
    }

    if vk_allocation_is_null(allocation) {
        return .None
    }

    err := vk_memory_type_free(
        &self.memory_types[allocation.memory_type_index],
        allocation,
        self.device,
        self.fp)
    return err
}

/*
Renames an allocation.

The name is stored on both the `VK_Allocation` and the sub-allocator chunk that
owns the range, so the new name shows up in leak reporting and allocation
reports.

Inputs:

- `self`: Allocator the allocation came from.
- `allocation`: Allocation to rename.
- `name`: New name, truncated to the name buffer.

Returns:

- `.None` on success, or the sub-allocator's rename error. Renaming a null
  allocation is a no-op that returns `.None`.
*/
vk_allocator_rename_allocation :: proc(
    self: ^VK_Allocator,
    allocation: ^VK_Allocation,
    name: string,
) -> Allocator_Error {
    // The name lives on the allocation itself, so it is updated even when the
    // chunk below cannot be reached.
    str_copy_to_array(allocation.name[:], name)

    if vk_allocation_is_null(allocation) {
        return .None
    }

    mt := &self.memory_types[allocation.memory_type_index]
    // The chunk is renamed under the memory type lock, like any other block
    // state change.
    sync.guard(&mt.mtx)
    mem_block := vk_memory_block_ptr(mt.memory_blocks[:], allocation.memory_block_index) or_return

    return sub_allocator_rename_allocation(&mem_block.sub_allocator, allocation.chunk_id, name)
}

/*
Logs every allocation still live in the allocator.

Each memory type is walked under a shared lock, so leak reporting can run next
to allocation on other memory types.

Inputs:

- `self`: Allocator to check for leaks.
*/
vk_allocator_report_memory_leaks :: proc(self: ^VK_Allocator) {
    for mt_i in 0 ..< len(self.memory_types) {
        mt := &self.memory_types[mt_i]
        // A shared lock keeps writers out while the report reads the blocks.
        sync.shared_guard(&mt.mtx)
        for block_i in 0 ..< len(mt.memory_blocks) {
            block, err := vk_memory_block_ptr(mt.memory_blocks[:], block_i)
            // Empty slots hold no block and therefore no allocations.
            if err != .None {
                continue
            }
            // The type and block indices are what identifies a block in the log.
            sub_allocator_report_memory_leaks(&block.sub_allocator, mt_i, block_i)
        }
    }
}

/*
Builds a snapshot of the live allocations and blocks of the allocator.

Inputs:

- `self`: Allocator to report on.
- `allocator`: Allocator backing the returned report.

Returns:

- Report whose arrays the caller owns and releases with
  `allocator_report_destroy`.

Note:

- Every memory type is read under a shared lock, so the snapshot is consistent
  per memory type but not across them.
*/
vk_allocator_generate_report :: proc(
    self: ^VK_Allocator,
    allocator: runtime.Allocator,
) -> Allocator_Report {
    // Both arrays are collected in one pass over the blocks, with the per-block
    // ranges recorded as the allocations are appended.
    allocations := make([dynamic]Allocation_Report, allocator)
    blocks := make([dynamic]Memory_Block_Report, allocator)

    total_capacity_bytes: u64
    total_allocated_bytes: u64

    for mt_i in 0 ..< len(self.memory_types) {
        mt := &self.memory_types[mt_i]
        // A shared lock keeps the block state stable while it is read.
        sync.shared_guard(&mt.mtx)
        for block_i in 0 ..< len(mt.memory_blocks) {
            block, err := vk_memory_block_ptr(mt.memory_blocks[:], block_i)
            // Empty slots hold no block, so they take no capacity either.
            if err != .None { continue }

            total_capacity_bytes += block.size
            // The block's allocations are the ones appended from here on.
            first_allocation := len(allocations)
            block_reports := sub_allocator_report_allocations(&block.sub_allocator, allocator)
            for r in block_reports {
                total_allocated_bytes += r.size
                append(&allocations, r)
            }
            // The per-block slice was allocated with `allocator`, so it is freed
            // with that same allocator rather than the context allocator.
            delete(block_reports, allocator)
            append(&blocks, Memory_Block_Report{
                size = block.size,
                allocations = Allocation_Range{
                    start = first_allocation,
                    end = len(allocations),
                }})
        }
    }

    return Allocator_Report{
        allocations           = allocations,
        blocks                = blocks,
        total_allocated_bytes = total_allocated_bytes,
        total_capacity_bytes  = total_capacity_bytes,
    }
}

/*
Returns the total capacity of the memory blocks allocated on the device.

Inputs:

- `self`: Allocator to measure.

Returns:

- Sum of the sizes of every live block, in bytes.
*/
vk_allocator_capacity :: proc(self: ^VK_Allocator) -> u64 {
    total: u64
    for mt_i in 0 ..< len(self.memory_types) {
        mt := &self.memory_types[mt_i]
        // Block state is only read, so a shared lock is enough.
        sync.shared_guard(&mt.mtx)
        for block_i in 0 ..< len(mt.memory_blocks) {
            block, err := vk_memory_block_ptr(mt.memory_blocks[:], block_i)
            // Empty slots hold no block and add no capacity.
            if err == .None {
                total += block.size
            }
        }
    }
    return total
}
