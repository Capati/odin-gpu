#+build !js
package gpu

// Core
import "base:runtime"
import "core:math"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

// Bucketed descriptor-pool allocator.
//
// Pools are bucketed by their exact descriptor-count signature (and whether
// update-after-bind is needed), and a descriptor set is allocated from the
// oldest pool in the matching bucket that still has room.

// -----------------------------------------------------------------------------
// Descriptor Allocator
// -----------------------------------------------------------------------------

VK_POOL_MIN_SETS :: 64
VK_POOL_MAX_SETS :: 512

// Large update-after-bind (bindless) sets allocate hundreds or thousands of
// descriptors each; keeping their pool capacity smaller reduces memory use and
// lets fragmented pools drain and reset faster.
VK_LARGE_UPDATE_AFTER_BIND_DESCRIPTOR_THRESHOLD :: 256
VK_LARGE_UPDATE_AFTER_BIND_MIN_SETS             :: 4
VK_LARGE_UPDATE_AFTER_BIND_MAX_SETS             :: 32

VK_NR_OF_DESCRIPTOR_TYPES :: 12

// Number of descriptors of each type.
VK_Descriptor_Counts :: struct {
    sampler:                       u32,
    combined_image_sampler:        u32,
    sampled_image:                 u32,
    storage_image:                 u32,
    uniform_texel_buffer:          u32,
    storage_texel_buffer:          u32,
    uniform_buffer:                u32,
    storage_buffer:                u32,
    uniform_buffer_dynamic:        u32,
    storage_buffer_dynamic:        u32,
    input_attachment:              u32,
    acceleration_structure:        u32,
    inline_uniform_block_bytes:    u32,
    inline_uniform_block_bindings: u32,
}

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

VK_Descriptor_Set :: struct {
    raw:        vk.DescriptorSet,
    bucket_key: VK_Descriptor_Bucket_Key,
    pool_index: int,
}

VK_Descriptor_Bucket_Key :: struct {
    counts:            VK_Descriptor_Counts,
    update_after_bind: bool,
}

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

VK_Descriptor_Pool :: struct {
    raw:                vk.DescriptorPool,
    capacity:           u32,
    available:          u32,
    // Set when the driver refused an allocation from this pool despite it
    // having free capacity (Mali returns VK_ERROR_FRAGMENTED_POOL). Its free
    // slots stay out of `bucket.available_sets` until the pool can be reset.
    fragmented:         bool,
    // Successful allocations served since the pool was created or last reset.
    allocs_since_reset: u32,
}

// Keeps track of all pools created with this bucket's VK_Descriptor_Bucket_Key.
VK_Descriptor_Bucket :: struct {
    // We keep track of all descriptor set layouts that might use this bucket.
    // If the set becomes empty, the bucket is destroyed.
    layouts:        map[vk.DescriptorSetLayout]bool,
    pools:          [dynamic]VK_Descriptor_Pool,
    available_sets: u32,
    allocated_sets: u32,
}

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
    new_pool := vk_create_descriptor_pool(device, key, capacity_hint, loc)
    if new_pool.raw == {} {
        return -1, nil
    }
    self.available_sets += new_pool.capacity
    append(&self.pools, new_pool)
    return index, &self.pools[index]
}

VK_Descriptor_Bucket_Map :: map[VK_Descriptor_Bucket_Key]VK_Descriptor_Bucket

VK_Descriptor_Allocator :: struct {
    device:                Device,
    buckets:               VK_Descriptor_Bucket_Map,
    max_update_after_bind: u32,
    update_after_bind:     u32,
    allocator:             runtime.Allocator,
    mtx:                   sync.Mutex,
}

vk_descriptor_allocator_init :: proc(
    self: ^VK_Descriptor_Allocator,
    device: Device,
    max_update_after_bind: u32,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    ensure(self != nil, loc = loc)
    self.device = device
    self.allocator = allocator
    self.max_update_after_bind = max_update_after_bind
    self.update_after_bind = 0
    self.buckets = make(VK_Descriptor_Bucket_Map, allocator)
}

vk_descriptor_allocator_uninit :: proc(self: ^VK_Descriptor_Allocator, loc := #caller_location) {
    sync.guard(&self.mtx)
    assert(
        len(self.buckets) == 0,
        "buckets are not empty, at least one BGL has not been unregistered",
        loc,
    )
    delete(self.buckets)
}

// Device-teardown escape hatch: drop every pool and bucket even if descriptor
// sets are still allocated. Vulkan frees those sets with their pool.
vk_descriptor_allocator_destroy_all :: proc(
    self: ^VK_Descriptor_Allocator,
    loc := #caller_location,
) {
    sync.guard(&self.mtx)
    device_impl := vk_device_get_impl(self.device, loc)
    for _, bucket in self.buckets {
        for pool in bucket.pools {
            device_impl.fp.DestroyDescriptorPool(device_impl.vk_device, pool.raw, nil)
        }
        delete(bucket.pools)
        delete(bucket.layouts)
    }
    clear(&self.buckets)
    self.update_after_bind = 0
}

VK_Descriptor_Layout_Info :: struct {
    raw:                     vk.DescriptorSetLayout,
    desc_count:              VK_Descriptor_Counts,
    contains_binding_arrays: bool,
}

vk_bind_group_layout_bucket_key :: proc(
    layout: VK_Descriptor_Layout_Info,
) -> VK_Descriptor_Bucket_Key {
    return {
        counts            = layout.desc_count,
        update_after_bind = layout.contains_binding_arrays,
    }
}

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

    if len(bucket.layouts) == 0 {
        device_impl := vk_device_get_impl(self.device, loc)
        // Remove the bucket and destroy any remaining pools.
        delete_key(&self.buckets, key)
        // Iterate over a slice to avoid the dynamic-array range snapshot path,
        // which records the disabled `assert` call with `-disable-assert`
        // (odin-lang/Odin#8798).
        for pool in bucket.pools[:] {
            assert(
                pool.available == pool.capacity,
                "pool is not empty, at least one DescriptorSet has not been freed",
            )
            device_impl.fp.DestroyDescriptorPool(device_impl.vk_device, pool.raw, nil)
        }
        delete(bucket.pools)
        delete(bucket.layouts)
    }
}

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

        if update_after_bind &&
           total_descriptors > u64(self.max_update_after_bind - self.update_after_bind) {
            sync.unlock(&self.mtx)
            gpu_report_error(
                Device(device_impl),
                .Out_Of_Memory,
                "update-after-bind descriptor budget exhausted",
                loc,
            )
            return {}
        }

        selected := -1
        for i in 0 ..< len(bucket.pools) {
            if !bucket.pools[i].fragmented && bucket.pools[i].available > 0 {
                selected = i
                break
            }
        }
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

    vk_raw_set := set.raw
    vk_check(
        device_impl.fp.FreeDescriptorSets(device_impl.vk_device, pool.raw, 1, &vk_raw_set),
        loc = loc,
    )

    pool.available += 1
    if !pool.fragmented {
        bucket.available_sets += 1
    }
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
            if pool.fragmented {
                pool.fragmented = false
                bucket.available_sets += pool.capacity
            }
            pool.allocs_since_reset = 0
        }
    }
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
        popped := pop(&bucket.pools)
        device_impl.fp.DestroyDescriptorPool(device_impl.vk_device, popped.raw, nil)
        bucket.available_sets -= last_contribution
    }
}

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
