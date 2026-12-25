#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:math"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Bucketed Vulkan descriptor pool allocator.

Pools are bucketed by their exact descriptor-count signature plus whether
update-after-bind is needed. A new descriptor set comes from the oldest pool
in the matching bucket that still has room, and a bucket only exists while at
least one bind group layout with that signature is registered. Pools grow in
bounded powers of two, fragmented pools are retired as their sets drain, and
the trailing empty pool is destroyed once the other pools leave enough
headroom.
*/

// -----------------------------------------------------------------------------
// Descriptor Allocator
// -----------------------------------------------------------------------------

/*
Minimum number of sets a regular pool is sized for.

The initial pool created with a new bucket and a replacement pool both use
this as their capacity hint.
*/
VK_POOL_MIN_SETS :: 64

/*
Maximum number of sets a regular pool grows to.

A pool's capacity is clamped to this bound even when the bucket has allocated
many more sets.
*/
VK_POOL_MAX_SETS :: 512

/*
Descriptor count above which an update-after-bind bucket uses the smaller
large-set pool bounds.

Large update-after-bind (bindless) sets allocate hundreds or thousands of
descriptors each; keeping their pool capacity smaller reduces memory use and
lets fragmented pools drain and reset faster.
*/
VK_LARGE_UPDATE_AFTER_BIND_DESCRIPTOR_THRESHOLD :: 256

/*
Minimum number of sets a large update-after-bind pool is sized for.
*/
VK_LARGE_UPDATE_AFTER_BIND_MIN_SETS :: 4

/*
Maximum number of sets a large update-after-bind pool grows to.
*/
VK_LARGE_UPDATE_AFTER_BIND_MAX_SETS :: 32

/*
Number of `vk.DescriptorType` entries backed by a pool.

The two inline uniform block counters are passed through the pool's `pNext`
struct instead of a `vk.DescriptorPoolSize` entry, so this matches the array
built in `vk_create_descriptor_pool`.
*/
VK_NR_OF_DESCRIPTOR_TYPES :: 12

/*
Number of descriptors of each type, as written by a bind group layout.

The inline uniform block counters are kept alongside the Vulkan descriptor
types because they also count toward the pool's descriptor budget and the
update-after-bind accounting.
*/
VK_Descriptor_Counts :: struct {
    // Standalone samplers.
    sampler:                       u32,
    // Combined image samplers (unused by this backend).
    combined_image_sampler:        u32,
    // Sampled texture descriptors.
    sampled_image:                 u32,
    // Storage texture descriptors.
    storage_image:                 u32,
    // Uniform texel buffers (unused by this backend).
    uniform_texel_buffer:          u32,
    // Storage texel buffers (unused by this backend).
    storage_texel_buffer:          u32,
    // Uniform buffer descriptors.
    uniform_buffer:                u32,
    // Storage buffer descriptors.
    storage_buffer:                u32,
    // Dynamic uniform buffer descriptors.
    uniform_buffer_dynamic:        u32,
    // Dynamic storage buffer descriptors.
    storage_buffer_dynamic:        u32,
    // Input attachment descriptors (unused by this backend).
    input_attachment:              u32,
    // Acceleration structure descriptors.
    acceleration_structure:        u32,
    // Inline uniform block byte count.
    inline_uniform_block_bytes:    u32,
    // Inline uniform block binding count.
    inline_uniform_block_bindings: u32,
}

/*
Sums every descriptor counter into one total.

The total feeds the update-after-bind budget check and the large-pool
threshold, so it includes the inline uniform block counters. Values are
promoted to `u64` before adding so a large combination cannot wrap.
*/
vk_descriptor_counts_total :: proc(counts: VK_Descriptor_Counts) -> u64 {
    return(
        u64(counts.sampler) +
        u64(counts.combined_image_sampler) +
        u64(counts.sampled_image) +
        u64(counts.storage_image) +
        u64(counts.uniform_texel_buffer) +
        u64(counts.storage_texel_buffer) +
        u64(counts.uniform_buffer) +
        u64(counts.storage_buffer) +
        u64(counts.uniform_buffer_dynamic) +
        u64(counts.storage_buffer_dynamic) +
        u64(counts.input_attachment) +
        u64(counts.acceleration_structure) +
        u64(counts.inline_uniform_block_bytes) +
        u64(counts.inline_uniform_block_bindings) \
    )
}

/*
Handle to one descriptor set allocated from a pool.

`bucket_key` and `pool_index` let the free path return the set to the exact
pool it came from without searching the bucket.
*/
VK_Descriptor_Set :: struct {
    // Raw Vulkan descriptor set handle.
    raw:        vk.DescriptorSet,
    // Bucket key of the pool that owns the set.
    bucket_key: VK_Descriptor_Bucket_Key,
    // Index of the owning pool in the bucket's pool list.
    pool_index: int,
}

/*
Key that groups descriptor pools with the same descriptor counts.

Pools in one bucket all have the same per-set descriptor signature and the
same update-after-bind pool flag, so any pool in the bucket can serve any
registered layout.
*/
VK_Descriptor_Bucket_Key :: struct {
    // Per-set descriptor counts shared by the bucket's pools.
    counts:            VK_Descriptor_Counts,
    // Whether the bucket's pools carry the update-after-bind pool flag.
    update_after_bind: bool,
}

/*
Returns the pool set capacity bounds for `key`.

Large update-after-bind buckets use the smaller bounds so bindless pools stay
small; every other bucket uses the regular bounds.
*/
vk_descriptor_pool_set_bounds :: proc(
    key: VK_Descriptor_Bucket_Key,
) -> (
    min_sets: u32,
    max_sets: u32,
) {
    if key.update_after_bind &&
       vk_descriptor_counts_total(key.counts) > VK_LARGE_UPDATE_AFTER_BIND_DESCRIPTOR_THRESHOLD {
        return VK_LARGE_UPDATE_AFTER_BIND_MIN_SETS, VK_LARGE_UPDATE_AFTER_BIND_MAX_SETS
    }
    return VK_POOL_MIN_SETS, VK_POOL_MAX_SETS
}

/*
Reports whether the bucket's trailing pool has enough headroom to be retired.

The last pool is kept when it still has live sets, and small buckets keep one
standby pool so ping-pong resets do not repeatedly recreate Vulkan pools. A
fragmented pool contributes no available slots, so it is retired as soon as
the remaining pools leave enough capacity for the freed set.
*/
vk_descriptor_should_destroy_last_pool :: proc(
    pool_count: int,
    last_available: u32,
    last_capacity: u32,
    last_fragmented: bool,
    available_sets: u32,
) -> bool {
    if pool_count <= 1 || last_available != last_capacity {
        return false
    }
    // Keep one standby pool for small pools so ping-pong resets do not
    // repeatedly recreate Vulkan pools.
    if last_capacity <= 16 && pool_count <= 2 {
        return false
    }
    last_contribution: u32
    if !last_fragmented {
        last_contribution = last_capacity
    }
    return(
        available_sets > last_contribution &&
        available_sets - last_contribution > last_capacity / 4 \
    )
}

/*
One Vulkan descriptor pool tracked by a bucket.

`capacity` and `available` count sets, while the driver-side descriptor budget
is implicit in the pool's create info. A fragmented pool still has `available`
slots, but they are excluded from the bucket's usable count until a reset
makes them reliable again.
*/
VK_Descriptor_Pool :: struct {
    // Raw Vulkan descriptor pool handle.
    raw:                vk.DescriptorPool,
    // Number of sets the pool was created with.
    capacity:           u32,
    // Sets not currently allocated from the pool.
    available:          u32,
    // Set when the driver refused an allocation from this pool despite it
    // having free capacity (Mali returns VK_ERROR_FRAGMENTED_POOL). Its free
    // slots stay out of `bucket.available_sets` until the pool can be reset.
    fragmented:         bool,
    // Successful allocations served since the pool was created or last reset.
    allocs_since_reset: u32,
}

/*
Keeps track of all pools created with this bucket's `VK_Descriptor_Bucket_Key`.
*/
VK_Descriptor_Bucket :: struct {
    // We keep track of all descriptor set layouts that might use this bucket.
    // If the set becomes empty, the bucket is destroyed.
    layouts:        map[vk.DescriptorSetLayout]bool,
    // Pools owned by this bucket, in creation order.
    pools:          [dynamic]VK_Descriptor_Pool,
    // Sets currently free across every non-fragmented pool.
    available_sets: u32,
    // Sets currently allocated across every pool.
    allocated_sets: u32,
}

/*
Creates a pool for `self` and appends it to the bucket's pool list.

Returns the new pool's index and a pointer into `self.pools`, or `-1` and
`nil` when the Vulkan pool creation fails. The returned pointer is only valid
until the next append.
*/
vk_descriptor_bucket_create_pool :: proc(
    self: ^VK_Descriptor_Bucket,
    device: Device,
    key: VK_Descriptor_Bucket_Key,
    capacity_hint: u32,
    loc := #caller_location,
) -> (
    pool_index: int,
    pool: ^VK_Descriptor_Pool,
) {
    index := len(self.pools)

    // Create the Vulkan pool first; the bucket only records it on success.
    new_pool := vk_create_descriptor_pool(device, key, capacity_hint, loc)
    if new_pool.raw == {} {
        return -1, nil
    }

    // Every set in a fresh pool starts available.
    self.available_sets += new_pool.capacity
    append(&self.pools, new_pool)
    return index, &self.pools[index]
}

/*
Map of descriptor pools keyed by their descriptor-count signature.
*/
VK_Descriptor_Bucket_Map :: map[VK_Descriptor_Bucket_Key]VK_Descriptor_Bucket

/*
Bucketed descriptor set allocator owned by a device.

Buckets and pools are protected by `mtx`. The driver allocation call runs
outside the lock, with the pool's slot reserved under the lock beforehand.
`max_update_after_bind` and `update_after_bind` track the device's
update-after-bind descriptor budget across every bindless bucket.
*/
VK_Descriptor_Allocator :: struct {
    // Device that owns every pool in `buckets`.
    device:                Device,
    // Pools grouped by descriptor counts and update-after-bind flag.
    buckets:               VK_Descriptor_Bucket_Map,
    // Device limit for live update-after-bind descriptors.
    max_update_after_bind: u32,
    // Update-after-bind descriptors currently allocated.
    update_after_bind:     u32,
    // Allocator owning the map and bucket storage.
    allocator:             runtime.Allocator,
    // Serializes bucket and pool bookkeeping.
    mtx:                   sync.Mutex,
}

/*
Initializes `self` for `device` with empty buckets.

`max_update_after_bind` is the device's update-after-bind descriptor limit,
passed as zero when the device has no binding-array support.
*/
vk_descriptor_allocator_init :: proc(
    self: ^VK_Descriptor_Allocator,
    device: Device,
    max_update_after_bind: u32,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    ensure(self != nil, loc = loc)

    // Store the owning device and allocator, and start with no live budget.
    self.device = device
    self.allocator = allocator
    self.max_update_after_bind = max_update_after_bind
    self.update_after_bind = 0
    self.buckets = make(VK_Descriptor_Bucket_Map, allocator)
}

/*
Releases the allocator's bucket map.

Every bind group layout must be unregistered first, so the buckets map must be
empty; the pools themselves are destroyed when their buckets empty.
*/
vk_descriptor_allocator_uninit :: proc(self: ^VK_Descriptor_Allocator, loc := #caller_location) {
    sync.guard(&self.mtx)

    assert(
        len(self.buckets) == 0,
        "buckets are not empty, at least one BGL has not been unregistered",
        loc,
    )
    delete(self.buckets)
}

/*
Device-teardown escape hatch: drop every pool and bucket even if descriptor
sets are still allocated. Vulkan frees those sets with their pool.
*/
vk_descriptor_allocator_destroy_all :: proc(
    self: ^VK_Descriptor_Allocator,
    loc := #caller_location,
) {
    sync.guard(&self.mtx)
    device_impl := vk_device_get_impl(self.device, loc)

    // Destroy every pool and free the bucket's bookkeeping storage.
    for _, bucket in self.buckets {
        // Iterate a slice: the dynamic-array range snapshot path records a
        // disabled `assert` call under `-disable-assert` (odin-lang/Odin#8798).
        for pool in bucket.pools[:] {
            device_impl.fp.DestroyDescriptorPool(device_impl.vk_device, pool.raw, nil)
        }
        delete(bucket.pools)
        delete(bucket.layouts)
    }

    // Keep the map allocated for `vk_descriptor_allocator_uninit`, which
    // deletes it.
    clear(&self.buckets)
    self.update_after_bind = 0
}

/*
Descriptor signature of a bind group layout, used for pool allocation.

The raw layout is only needed for registering and unregistering the layout
with the allocator; the descriptor set allocation itself only reads the
counts and the binding-array flag.
*/
VK_Descriptor_Layout_Info :: struct {
    // Raw Vulkan descriptor set layout registered in the bucket.
    raw:                     vk.DescriptorSetLayout,
    // Per-set descriptor counts written by the layout.
    desc_count:              VK_Descriptor_Counts,
    // Whether the layout contains binding arrays and needs the
    // update-after-bind bucket.
    contains_binding_arrays: bool,
}

/*
Derives the descriptor pool bucket key for `layout`.

Layouts with binding arrays use the update-after-bind bucket because their
descriptor sets are allocated from pools created with the matching flag.
*/
vk_bind_group_layout_bucket_key :: proc(
    layout: VK_Descriptor_Layout_Info,
) -> VK_Descriptor_Bucket_Key {
    return {
        counts            = layout.desc_count,
        update_after_bind = layout.contains_binding_arrays,
    }
}

/*
Registers a bind group layout's descriptor signature with the allocator.

The layout is tracked in its bucket so the bucket stays alive while the layout
exists. The first layout in a new bucket pre-creates one pool unless the layout
has no descriptors, in which case the pool is created lazily on the first
allocation.
*/
vk_descriptor_allocator_register_layout :: proc(
    self: ^VK_Descriptor_Allocator,
    layout: VK_Descriptor_Layout_Info,
    loc := #caller_location,
) {
    sync.guard(&self.mtx)

    key := vk_bind_group_layout_bucket_key(layout)

    // Check if bucket already exists and mutate in place
    if bucket, bucket_ok := &self.buckets[key]; bucket_ok {
        ensure(layout.raw not_in bucket.layouts, "layout already registered in bucket")
        bucket.layouts[layout.raw] = true
        return
    }

    // A new bucket starts empty; layouts and pools use the allocator's
    // allocator so they survive the lock scope.
    bucket := VK_Descriptor_Bucket {
        layouts = make(map[vk.DescriptorSetLayout]bool, self.allocator),
        pools   = make([dynamic]VK_Descriptor_Pool, self.allocator),
    }

    // Create at least 1 pool upfront instead of doing this when creating the
    // first bind group. Layouts without descriptors are skipped: every device
    // registers an empty layout and it rarely gets a bind group; `alloc` creates
    // the pool on first use.
    if vk_descriptor_counts_total(layout.desc_count) != 0 {
        min_sets, _ := vk_descriptor_pool_set_bounds(key)
        vk_descriptor_bucket_create_pool(&bucket, self.device, key, min_sets)
    }

    bucket.layouts[layout.raw] = true
    self.buckets[key] = bucket
}

/*
Removes a bind group layout's signature from the allocator.

When the last layout in a bucket is removed, the bucket and its empty pools
are destroyed. Every descriptor set allocated from the bucket must already be
freed.
*/
vk_descriptor_allocator_unregister_layout :: proc(
    self: ^VK_Descriptor_Allocator,
    layout: VK_Descriptor_Layout_Info,
    loc := #caller_location,
) {
    sync.guard(&self.mtx)

    key := vk_bind_group_layout_bucket_key(layout)
    bucket, bucket_ok := &self.buckets[key]
    ensure(bucket_ok, "bucket does not exists", loc)

    ensure(layout.raw in bucket.layouts, "layout not registered in bucket", loc)
    delete_key(&bucket.layouts, layout.raw)

    // Retire the bucket once no layout references it any more.
    if len(bucket.layouts) == 0 {
        device_impl := vk_device_get_impl(self.device, loc)

        // Copy the bucket before removing it from the map so the pools are
        // read from owned storage rather than the deleted map entry.
        empty_bucket := bucket^
        delete_key(&self.buckets, key)

        // Iterate over a slice to avoid the dynamic-array range snapshot path,
        // which records the disabled `assert` call with `-disable-assert`
        // (odin-lang/Odin#8798).
        for pool in empty_bucket.pools[:] {
            assert(
                pool.available == pool.capacity,
                "pool is not empty, at least one DescriptorSet has not been freed",
            )
            device_impl.fp.DestroyDescriptorPool(device_impl.vk_device, pool.raw, nil)
        }
        delete(empty_bucket.pools)
        delete(empty_bucket.layouts)
    }
}

/*
Allocates one descriptor set for `layout` from its bucket.

The bucket is looked up under the lock and a slot is reserved before the
driver call runs unlocked. When the driver reports an out-of-memory or
fragmented pool, the reservation is rolled back and the allocator either
retires the pool, resets an empty pool in place, or replaces it so the
allocation can be retried on another pool. Update-after-bind layouts also
check the device's update-after-bind descriptor budget before reserving.

Inputs:

- `self`: Allocator owning the bucket map.
- `layout`: Descriptor signature whose raw layout is allocated from.
- `loc`: Caller location attached to reported errors.

Returns:

- The allocated set with its bucket key and pool index, or `{}` when the
  bucket is missing, the budget is exhausted, or the driver allocation fails.
*/
vk_descriptor_allocator_alloc :: proc(
    self: ^VK_Descriptor_Allocator,
    layout: VK_Descriptor_Layout_Info,
    loc := #caller_location,
) -> VK_Descriptor_Set {
    update_after_bind := layout.contains_binding_arrays
    total_descriptors := vk_descriptor_counts_total(layout.desc_count)
    key := vk_bind_group_layout_bucket_key(layout)
    vk_layout_raw := layout.raw
    device_impl := vk_device_get_impl(self.device, loc)

    vk_raw_set: vk.DescriptorSet

    // Reserve a slot under the lock, then call the driver outside it so a
    // multi-threaded creator does not serialize every allocation. The pool's
    // index and raw handle stay valid while unlocked: pools are only appended,
    // and the reclaim path pops the last pool only when it is fully available,
    // which our reservation prevents.
    retired_fragmented_pool: bool
    for {
        pool_raw: vk.DescriptorPool
        pool_index: int

        sync.lock(&self.mtx)

        // The bucket must still be registered; layouts own it through their
        // registration, so a missing bucket is a caller error.
        bucket, bucket_ok := &self.buckets[key]
        if !bucket_ok {
            sync.unlock(&self.mtx)
            gpu_report_error(
                Device(device_impl),
                .Validation,
                "descriptor bucket is not registered",
                loc,
            )
            return {}
        }

        // Update-after-bind sets draw from a device-wide descriptor budget, so
        // check the running total rather than only this pool's capacity.
        if update_after_bind &&
           u64(self.update_after_bind) + total_descriptors > u64(self.max_update_after_bind) {
            sync.unlock(&self.mtx)
            gpu_report_error(
                Device(device_impl),
                .Out_Of_Memory,
                "update-after-bind descriptor budget exhausted",
                loc,
            )
            return {}
        }

        // Pick the oldest pool that is not fragmented and still has room.
        selected := -1
        for i in 0 ..< len(bucket.pools) {
            if !bucket.pools[i].fragmented && bucket.pools[i].available > 0 {
                selected = i
                break
            }
        }

        // With no pool available, create a new one sized from the bucket's
        // current live set count (or the bucket minimum after retiring a
        // fragmented pool).
        created_pool := false
        if selected < 0 {
            // All pools are full or marked exhausted, so create a new one. A
            // freshly created, correctly sized pool failing its first
            // allocation would be genuinely unexpected per the Vulkan spec.
            capacity_hint := bucket.allocated_sets
            if retired_fragmented_pool {
                min_sets, _ := vk_descriptor_pool_set_bounds(key)
                capacity_hint = min_sets
            }
            new_index, _ := vk_descriptor_bucket_create_pool(
                bucket,
                self.device,
                key,
                capacity_hint,
                loc,
            )
            if new_index < 0 {
                sync.unlock(&self.mtx)
                return {}
            }
            selected = new_index
            created_pool = true
        }

        // Reserve the slot under the lock so another thread cannot pick the
        // same pool slot while the driver call runs unlocked.
        pool := &bucket.pools[selected]
        pool.available -= 1
        if pool.allocs_since_reset < max(u32) {
            pool.allocs_since_reset += 1
        }
        bucket.available_sets -= 1
        bucket.allocated_sets += 1
        if update_after_bind {
            self.update_after_bind += u32(total_descriptors)
        }
        pool_raw = pool.raw
        pool_index = selected

        sync.unlock(&self.mtx)

        vk_info := vk.DescriptorSetAllocateInfo {
            sType              = .DESCRIPTOR_SET_ALLOCATE_INFO,
            descriptorPool     = pool_raw,
            descriptorSetCount = 1,
            pSetLayouts        = &vk_layout_raw,
        }
        result := device_impl.fp.AllocateDescriptorSets(
            device_impl.vk_device,
            &vk_info,
            &vk_raw_set,
        )
        if result == .SUCCESS {
            return {
                raw        = vk_raw_set,
                bucket_key = key,
                pool_index = pool_index,
            }
        }

        // Roll the reservation back. A pool that reports out-of-memory or
        // fragmentation is retired and the allocation retries on another pool.
        sync.lock(&self.mtx)
        bucket2, bucket2_ok := &self.buckets[key]
        if !bucket2_ok || pool_index >= len(bucket2.pools) {
            // The bucket vanished while unlocked; give the budget back before
            // reporting the failure.
            if update_after_bind {
                self.update_after_bind -= u32(total_descriptors)
            }
            sync.unlock(&self.mtx)
            gpu_report_error(
                Device(device_impl),
                .Internal,
                "descriptor pool disappeared during allocation",
                loc,
            )
            return {}
        }

        pool2 := &bucket2.pools[pool_index]
        was_fragmented := pool2.fragmented
        pool2.available += 1
        if pool2.allocs_since_reset > 0 {
            pool2.allocs_since_reset -= 1
        }
        if !was_fragmented {
            bucket2.available_sets += 1
        }
        bucket2.allocated_sets -= 1
        if update_after_bind {
            self.update_after_bind -= u32(total_descriptors)
        }
        #partial switch result {
        case .ERROR_OUT_OF_POOL_MEMORY, .ERROR_FRAGMENTED_POOL:
            if created_pool {
                // The fresh pool could not even fit its own layout. Destroy
                // it when it is still the newest pool and empty; otherwise
                // retire it so its slot index stays stable for live sets.
                if pool_index == len(bucket2.pools) - 1 && pool2.available == pool2.capacity {
                    popped := pop(&bucket2.pools)
                    if !popped.fragmented {
                        bucket2.available_sets -= popped.available
                    }
                    sync.unlock(&self.mtx)
                    device_impl.fp.DestroyDescriptorPool(device_impl.vk_device, popped.raw, nil)
                } else {
                    if !pool2.fragmented {
                        pool2.fragmented = true
                        bucket2.available_sets -= pool2.available
                    }
                    sync.unlock(&self.mtx)
                }
                gpu_report_error(
                    Device(device_impl),
                    .Out_Of_Memory,
                    "descriptor pool exhausted",
                    loc,
                )
                return {}
            }

            if !pool2.fragmented {
                // A pool with no live sets can be reset and used again; any
                // other fragmented pool is skipped until its last set is
                // freed (see `vk_descriptor_allocator_free`).
                if pool2.available == pool2.capacity {
                    reset_result := device_impl.fp.ResetDescriptorPool(
                        device_impl.vk_device,
                        pool2.raw,
                        {},
                    )
                    if reset_result != .SUCCESS {
                        sync.unlock(&self.mtx)
                        gpu_report_error(
                            Device(device_impl),
                            vk_result_to_error(reset_result),
                            "failed to reset a descriptor pool",
                            loc,
                        )
                        return {}
                    }
                    pool2.allocs_since_reset = 0

                    retry_info := vk.DescriptorSetAllocateInfo {
                        sType              = .DESCRIPTOR_SET_ALLOCATE_INFO,
                        descriptorPool     = pool2.raw,
                        descriptorSetCount = 1,
                        pSetLayouts        = &vk_layout_raw,
                    }
                    retry_set: vk.DescriptorSet
                    retry_res := device_impl.fp.AllocateDescriptorSets(
                        device_impl.vk_device,
                        &retry_info,
                        &retry_set,
                    )
                    if retry_res == .SUCCESS {
                        pool2.available -= 1
                        if pool2.allocs_since_reset < max(u32) {
                            pool2.allocs_since_reset += 1
                        }
                        bucket2.available_sets -= 1
                        bucket2.allocated_sets += 1
                        if update_after_bind {
                            self.update_after_bind += u32(total_descriptors)
                        }
                        sync.unlock(&self.mtx)
                        return {
                            raw        = retry_set,
                            bucket_key = key,
                            pool_index = pool_index,
                        }
                    }
                    if retry_res == .ERROR_FRAGMENTED_POOL ||
                       retry_res == .ERROR_OUT_OF_POOL_MEMORY {
                        // Replacing the empty pool in place avoids stranding an
                        // empty fragmented pool (which `free` would never visit
                        // again), while keeping existing pool indices stable.
                        min_sets, _ := vk_descriptor_pool_set_bounds(key)
                        replacement := vk_create_descriptor_pool(self.device, key, min_sets, loc)
                        if replacement.raw == {} {
                            sync.unlock(&self.mtx)
                            return {}
                        }
                        old_pool := pool2^
                        bucket2.pools[pool_index] = replacement
                        bucket2.available_sets =
                            bucket2.available_sets - old_pool.capacity + replacement.capacity
                        device_impl.fp.DestroyDescriptorPool(
                            device_impl.vk_device,
                            old_pool.raw,
                            nil,
                        )

                        replacement_info := vk.DescriptorSetAllocateInfo {
                            sType              = .DESCRIPTOR_SET_ALLOCATE_INFO,
                            descriptorPool     = bucket2.pools[pool_index].raw,
                            descriptorSetCount = 1,
                            pSetLayouts        = &vk_layout_raw,
                        }
                        replacement_set: vk.DescriptorSet
                        replacement_res := device_impl.fp.AllocateDescriptorSets(
                            device_impl.vk_device,
                            &replacement_info,
                            &replacement_set,
                        )
                        if replacement_res == .SUCCESS {
                            replacement_pool := &bucket2.pools[pool_index]
                            replacement_pool.available -= 1
                            if replacement_pool.allocs_since_reset < max(u32) {
                                replacement_pool.allocs_since_reset += 1
                            }
                            bucket2.available_sets -= 1
                            bucket2.allocated_sets += 1
                            if update_after_bind {
                                self.update_after_bind += u32(total_descriptors)
                            }
                            sync.unlock(&self.mtx)
                            return {
                                raw        = replacement_set,
                                bucket_key = key,
                                pool_index = pool_index,
                            }
                        }
                        sync.unlock(&self.mtx)
                        if replacement_res == .ERROR_FRAGMENTED_POOL ||
                           replacement_res == .ERROR_OUT_OF_POOL_MEMORY {
                            gpu_report_error(
                                Device(device_impl),
                                .Out_Of_Memory,
                                "descriptor set allocation from a replacement pool failed unexpectedly",
                                loc,
                            )
                        } else {
                            gpu_report_error(
                                Device(device_impl),
                                vk_result_to_error(replacement_res),
                                "failed to allocate a descriptor set from a replacement pool",
                                loc,
                            )
                        }
                        return {}
                    }
                    sync.unlock(&self.mtx)
                    gpu_report_error(
                        Device(device_impl),
                        vk_result_to_error(retry_res),
                        "failed to allocate a descriptor set",
                        loc,
                    )
                    return {}
                }
                pool2.fragmented = true
                bucket2.available_sets -= pool2.available
            }
            retired_fragmented_pool = true
        case:
            sync.unlock(&self.mtx)
            gpu_report_error(
                Device(device_impl),
                vk_result_to_error(result),
                "failed to allocate a descriptor set",
                loc,
            )
            return {}
        }
        sync.unlock(&self.mtx)
        // Retry with the next pool.
    }
}

/*
Returns a descriptor set to its pool and retires stale pools.

The set is freed back to the pool recorded in `set.pool_index`. Completely
empty pools are reset when fragmented or after a full capacity of allocation
churn, and trailing empty pools are destroyed when the remaining pools leave
enough headroom. The update-after-bind descriptor budget is released as well.

Inputs:

- `self`: Allocator owning the pool.
- `set`: Set returned by `vk_descriptor_allocator_alloc`.
- `loc`: Caller location attached to reported errors.
*/
vk_descriptor_allocator_free :: proc(
    self: ^VK_Descriptor_Allocator,
    set: VK_Descriptor_Set,
    loc := #caller_location,
) {
    sync.guard(&self.mtx)

    bucket := &self.buckets[set.bucket_key]
    pool_count := len(bucket.pools)
    pool := &bucket.pools[set.pool_index]
    device_impl := vk_device_get_impl(self.device, loc)

    // Hand the Vulkan set back to its pool first.
    vk_raw_set := set.raw
    vk_check(
        device_impl.fp.FreeDescriptorSets(device_impl.vk_device, pool.raw, 1, &vk_raw_set),
        loc = loc,
    )

    // A fragmented pool's slots stay out of the bucket's usable count until a
    // successful reset.
    pool.available += 1
    if !pool.fragmented {
        bucket.available_sets += 1
    }

    // Decide up front whether this pool will be retired, so the reset below is
    // skipped when the pool is about to be destroyed anyway.
    will_destroy_this_pool :=
        set.pool_index + 1 == pool_count &&
        vk_descriptor_should_destroy_last_pool(
            pool_count,
            pool.available,
            pool.capacity,
            pool.fragmented,
            bucket.available_sets,
        )

    // Reset completely empty pools when fragmented, or proactively after a
    // full capacity's worth of allocation churn so drivers with internal pool
    // fragmentation (e.g. Mali) stay defragmented without hitting allocation
    // failures or recreating pools.
    if !will_destroy_this_pool &&
       pool.available == pool.capacity &&
       (pool.fragmented || pool.allocs_since_reset >= pool.capacity) {
        if device_impl.fp.ResetDescriptorPool(device_impl.vk_device, pool.raw, {}) == .SUCCESS {
            // A reset pool becomes fully usable again, so its free slots
            // return to the bucket's usable count.
            if pool.fragmented {
                pool.fragmented = false
                bucket.available_sets += pool.capacity
            }
            pool.allocs_since_reset = 0
        }
    }

    // Release the set's bookkeeping and its share of the update-after-bind
    // descriptor budget.
    bucket.allocated_sets -= 1
    if set.bucket_key.update_after_bind {
        self.update_after_bind -= u32(vk_descriptor_counts_total(set.bucket_key.counts))
    }

    // Don't immediately destroy empty pools since they might have been
    // recently created. Destroy trailing empty pools only if we have
    // sufficient headroom in remaining pools. This never destroys the last
    // pool.
    for len(bucket.pools) > 0 {
        last := &bucket.pools[len(bucket.pools) - 1]
        last_contribution := u32(0)
        if !last.fragmented {
            last_contribution = last.capacity
        }
        if !vk_descriptor_should_destroy_last_pool(
            len(bucket.pools),
            last.available,
            last.capacity,
            last.fragmented,
            bucket.available_sets,
        ) {
            break
        }

        // Pop from the tail and destroy the pool's Vulkan handle.
        popped := pop(&bucket.pools)
        device_impl.fp.DestroyDescriptorPool(device_impl.vk_device, popped.raw, nil)
        bucket.available_sets -= last_contribution
    }
}

/*
Creates one Vulkan descriptor pool sized for `key`.

The capacity grows in powers of two from `capacity_hint` between the bucket's
set bounds, then is reduced when needed so `count * capacity` for any
descriptor type cannot overflow `u32`. Pools always allow individual set free,
and update-after-bind buckets also get the update-after-bind pool flag and
chain the inline uniform block count into `pNext`.

Inputs:

- `device`: Device that creates the pool.
- `key`: Descriptor signature and update-after-bind flag for the pool.
- `capacity_hint`: Requested minimum number of sets before growth clamping.
- `loc`: Caller location attached to reported errors.

Returns:

- The created pool with its capacity and free counts, or an empty pool when
  `vkCreateDescriptorPool` fails.
*/
vk_create_descriptor_pool :: proc(
    device: Device,
    key: VK_Descriptor_Bucket_Key,
    capacity_hint: u32,
    loc := #caller_location,
) -> VK_Descriptor_Pool {
    counts := key.counts

    Count_Entry :: struct {
        ty:    vk.DescriptorType,
        count: u32,
    }

    // The fixed array mirrors `VK_NR_OF_DESCRIPTOR_TYPES`; inline uniform block
    // counters use the `pNext` struct instead of a pool-size entry.
    entries := [VK_NR_OF_DESCRIPTOR_TYPES]Count_Entry {
        {.SAMPLER, counts.sampler},
        {.COMBINED_IMAGE_SAMPLER, counts.combined_image_sampler},
        {.SAMPLED_IMAGE, counts.sampled_image},
        {.STORAGE_IMAGE, counts.storage_image},
        {.UNIFORM_TEXEL_BUFFER, counts.uniform_texel_buffer},
        {.STORAGE_TEXEL_BUFFER, counts.storage_texel_buffer},
        {.UNIFORM_BUFFER, counts.uniform_buffer},
        {.STORAGE_BUFFER, counts.storage_buffer},
        {.UNIFORM_BUFFER_DYNAMIC, counts.uniform_buffer_dynamic},
        {.STORAGE_BUFFER_DYNAMIC, counts.storage_buffer_dynamic},
        {.INPUT_ATTACHMENT, counts.input_attachment},
        {.ACCELERATION_STRUCTURE_KHR, counts.acceleration_structure},
    }

    // bounded doubling growth strategy
    min_sets, max_sets := vk_descriptor_pool_set_bounds(key)
    capacity := u32(
        math.next_power_of_two(clamp(int(capacity_hint), int(min_sets), int(max_sets))),
    )

    // Lower capacity to avoid overflowing `count * capacity` calculations
    // below. The resulting `capacity` might not be a power of 2 but that's ok.
    for entry in entries {
        capacity = min(max(u32) / max(entry.count, 1), capacity)
    }

    // Inline uniform block fields don't map to a single vk.DescriptorType
    // entry (they're scaled separately below), so they're clamped here too.
    if counts.inline_uniform_block_bytes > 0 {
        capacity = min(capacity, max(u32) / counts.inline_uniform_block_bytes)
    }
    if counts.inline_uniform_block_bindings > 0 {
        capacity = min(capacity, max(u32) / counts.inline_uniform_block_bindings)
    }

    // Build one pool-size entry per descriptor type the bucket actually uses.
    pool_sizes: [dynamic; VK_NR_OF_DESCRIPTOR_TYPES]vk.DescriptorPoolSize
    for entry in entries {
        if entry.count != 0 {
            append(&pool_sizes, vk.DescriptorPoolSize {
                type            = entry.ty,
                descriptorCount = entry.count * capacity,
            })
        }
    }

    // Prior to Vulkan 1.3.215 `poolSizeCount` was required to be non-zero, so
    // add a single small sampler entry if `pool_sizes` would otherwise be
    // empty.
    if len(pool_sizes) == 0 {
        append(&pool_sizes, vk.DescriptorPoolSize {
            type            = .SAMPLER,
            descriptorCount = 1,
        })
    }

    // Individual sets are freed through `FreeDescriptorSets`, and bindless
    // buckets need the update-after-bind pool flag.
    flags := vk.DescriptorPoolCreateFlags{.FREE_DESCRIPTOR_SET}
    if key.update_after_bind {
        flags |= {.UPDATE_AFTER_BIND}
    }

    vk_info := vk.DescriptorPoolCreateInfo {
        sType         = .DESCRIPTOR_POOL_CREATE_INFO,
        flags         = flags,
        maxSets       = capacity,
        poolSizeCount = u32(len(pool_sizes)),
        pPoolSizes    = raw_data(pool_sizes[:]),
    }

    // Inline uniform block pools carry their binding count in a chained create
    // info rather than a pool-size entry.
    iub_info: vk.DescriptorPoolInlineUniformBlockCreateInfo
    inline_uniform_block_bindings := counts.inline_uniform_block_bindings * capacity
    if inline_uniform_block_bindings > 0 {
        iub_info = {
            sType                         = .DESCRIPTOR_POOL_INLINE_UNIFORM_BLOCK_CREATE_INFO,
            maxInlineUniformBlockBindings = inline_uniform_block_bindings,
        }
        vk_info.pNext = &iub_info
    }

    device_impl := vk_device_get_impl(device, loc)

    // Create the Vulkan pool; the caller receives an empty pool on failure.
    raw: vk.DescriptorPool
    result := device_impl.fp.CreateDescriptorPool(device_impl.vk_device, &vk_info, nil, &raw)
    if result != .SUCCESS {
        vk_try(device, result, "create descriptor pool", loc)
        return {}
    }

    return {
        raw                = raw,
        capacity           = capacity,
        available          = capacity,
        fragmented         = false,
        allocs_since_reset = 0,
    }
}
