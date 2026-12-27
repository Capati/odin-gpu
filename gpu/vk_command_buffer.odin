#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import hm "core:container/handle_map"
import "core:fmt"
import "core:mem/virtual"
import "core:strconv"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan command buffer slot state, recording scratch and lifetime.

Each submit slot owns one Vulkan command pool and a `VK_Command_Buffer_Impl`.
Recording appends commands to a per-buffer arena, tracks resource usage in the
scopes and tracker, and reuses scratch arrays across frames. Resetting a slot
recycles split command buffers, trims the pool on the configured window and
retains a bounded set of cached framebuffers until their idle lifetime runs
out.
*/

/*
Generation-tagged handle identifying one entry in a device's command buffer
table. Each handle also carries the slot generation the recording was acquired
for.
*/
VK_Command_Buffer_Handle :: distinct hm.Handle64

/*
Resolves the command pool trim window from the requested option or an
environment override.

A non-zero `requested` value wins. Otherwise `env_value` is parsed as a
decimal `u32`; anything unparsable, zero or out of range falls back to
`DEFAULT_VULKAN_COMMAND_POOL_TRIM_WINDOW`. Errors in the option are handled by
always returning a non-zero window when the instance is created.
*/
@(require_results)
vk_resolve_command_pool_trim_window :: proc(requested: u32, env_value: string) -> u32 {
    if requested > 0 {
        return requested
    }

    // Environment override wins over the built-in default when it parses to a
    // positive `u32`.
    if env_value != "" {
        if value, ok := strconv.parse_u64_of_base(env_value, 10);
           ok && value > 0 && value <= u64(max(u32)) {
            return u32(value)
        }
    }
    return DEFAULT_VULKAN_COMMAND_POOL_TRIM_WINDOW
}

/*
Accounting for freeing split command buffers that went unused across every
reset in the trim window. `min_unused == max(u32)` means no reset has been
observed since the last trim.
*/
VK_Command_Pool_Trim_State :: struct {
    // Smallest spare-buffer count seen since the last trim.
    min_unused:        u32,
    // Resets recorded since the last trim.
    resets_since_trim: u32,
}

/*
Returns a trim state that has not recorded any reset yet.

The `max(u32)` sentinel makes the first recorded reset set the minimum
unused count.
*/
vk_command_pool_trim_state_init :: proc() -> VK_Command_Pool_Trim_State {
    return {min_unused = max(u32)}
}

/*
Records one command buffer reset with `unused` spare buffers and returns how
many buffers to free when the trim window completes.

Each reset lowers `min_unused`, and once `trim_window` resets have accumulated
the minimum becomes the free count and the state restarts. `trim_pool` is true
when at least one buffer should be freed, which also asks the caller to trim
the pool.

Inputs:

- `state`: Running trim state for one command pool.
- `unused`: Spare split buffers available at this reset.
- `trim_window`: Resets required before freeing buffers; clamped to at least 1.

Returns:

- The number of spare buffers to free and whether the pool should be trimmed.
*/
vk_command_pool_trim_record_reset :: proc(
    state: ^VK_Command_Pool_Trim_State,
    unused: u32,
    trim_window: u32,
) -> (
    free_count: u32,
    trim_pool: bool,
) {
    // Track the low-water mark of spare buffers over the window.
    state.min_unused = min(state.min_unused, unused)
    state.resets_since_trim += 1
    if state.resets_since_trim < max(trim_window, 1) {
        return 0, false
    }

    // The window completed: release the minimum seen and reset the state.
    state.resets_since_trim = 0
    free_count = state.min_unused
    state.min_unused = max(u32)
    return free_count, free_count > 0
}

/*
Returns the effective command pool trim window for `device_impl`.

The instance stores the resolved window, and the result is clamped to at
least one reset so the trim state always makes progress.
*/
@(require_results)
vk_command_pool_trim_window :: proc(device_impl: ^VK_Device_Impl, loc := #caller_location) -> u32 {
    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
    instance_impl := vk_instance_get_impl(adapter_impl.instance, loc)
    return max(instance_impl.command_pool_trim_window, 1)
}

/*
Returns a command pool's unused memory to the driver.

`vkTrimCommandPool` is core in Vulkan 1.1 and comes from `VK_KHR_maintenance1`
on Vulkan 1.0; the adapter requires that extension for 1.0 devices, so either
entry point is loaded.
*/
vk_device_trim_command_pool :: proc(device_impl: ^VK_Device_Impl, pool: vk.CommandPool) {
    if pool == {} {
        return
    }
    if device_impl.fp.TrimCommandPool != nil {
        device_impl.fp.TrimCommandPool(device_impl.vk_device, pool, {})
    } else if device_impl.fp.TrimCommandPoolKHR != nil {
        device_impl.fp.TrimCommandPoolKHR(device_impl.vk_device, pool, {})
    }
}

/*
Backend state for one command buffer slot.

The embedded `base` holds the device, command allocator, resource tracker and
usage scopes. The Vulkan pool and command buffers belong to this slot, the
recording scratch arrays are reused across frames, and the framebuffer cache
survives resets under the retention policy.
*/
VK_Command_Buffer_Impl :: struct {
    // Shared device, command allocator, tracker and usage scopes.
    using base: _Command_Buffer_Impl,

    // Command buffer currently being recorded, or `{}` when no recording is
    // open.
    vk_cmdbuf:                      vk.CommandBuffer,
    // First command buffer allocated with the pool; freed with the pool on
    // teardown.
    vk_cmdbuf_allocated:            vk.CommandBuffer,
    // Command pool owned by this slot.
    vk_pool:                        vk.CommandPool,
    // The closed buffers of this recording, in submission order.
    command_buffers:                [dynamic]vk.CommandBuffer,
    // Buffers allocated by splits in the current recording.
    extra_cmdbufs:                  [dynamic]vk.CommandBuffer,
    // Buffers retired by a previous recording, reset and reused instead of
    // freed/reallocated on every pass.
    cmdbuf_pool:                    [dynamic]vk.CommandBuffer,
    // Trim accounting for the spare buffers in `cmdbuf_pool`.
    cmdbuf_trim:                    VK_Command_Pool_Trim_State,
    // Framebuffers cached by this slot's render passes, retained across resets
    // under a bounded idle policy (guarded by device `framebuffer_cache_mtx`).
    framebuffer_cache:              VK_Framebuffer_Cache_Map,
    // Keys evicted by the last retention pass, reused as scratch.
    framebuffer_evict_keys:         [dynamic]VK_Framebuffer_Key,
    // Framebuffer handles to destroy after the retention pass.
    framebuffer_evict_framebuffers: [dynamic]vk.Framebuffer,
    // The buffer currently open for recording, or `{}` when all are closed.
    current_cmdbuf:                 vk.CommandBuffer,
    // The open buffer while a pass is isolated from the submission sequence.
    isolated_cmdbuf:                vk.CommandBuffer,
    // WebGPU invalidates a command buffer as soon as it is passed to submit,
    // whether that submission succeeds or is refused.
    submitted:                      bool,
    // Binary semaphore used when this slot's submission waits for the previous
    // one.
    vk_semaphore:                   vk.Semaphore,
    // Slot index and submission generation for the current recording.
    submit_handle:                  VK_Submit_Handle,
    // The value this recording's submission signals on the fence arm. Assigned
    // at submit, so concurrent encoders never share a value.
    submit_value:                   u64,

    // Recording scratch reused across frames; sized once, cleared per use.
    // Query sets written by this recording, used to place timestamp writes.
    scan_query_uses:          [dynamic]Query_Set_Write,
    // Buffer transitions emitted at the start of the recording.
    initial_buffers:          [dynamic]Buffer_State_Transition,
    // Texture transitions emitted at the start of the recording.
    initial_textures:         [dynamic]Texture_State_Transition,
    // Batched image memory barriers for one transition flush.
    image_barriers:           [dynamic]vk.ImageMemoryBarrier,
    // Batched buffer memory barriers for one transition flush.
    buffer_barriers:          [dynamic]vk.BufferMemoryBarrier,
    // Buffer transitions collected while a pass is open.
    pass_buffer_transitions:  [dynamic]Buffer_State_Transition,
    // Texture transitions collected while a pass is open.
    pass_texture_transitions: [dynamic]Texture_State_Transition,
    // Texture ranges queued for initializing before use.
    init_texture_ranges:      [dynamic]Texture_Init_Range,
    // Buffer ranges queued for initializing before use.
    init_buffer_ranges:       [dynamic]Buffer_Init_Range,
    // Dynamic offsets gathered for one multi-set `CmdBindDescriptorSets`.
    bind_offsets_scratch:     [dynamic]u32,
    // Structures built, updated or copied by this recording. If submission is
    // refused, their optimistic built state and last-build inputs are cleared.
    accel_builds:             [dynamic]Acceleration_Structure,

    // Per-recording scratch state, freed when the slot resets or retires.
    temp_arena: virtual.Arena,
}

/*
Handle-table entry for one `Command_Buffer`.

The wrapper links a public command buffer handle to its submit slot and the
recording generation it was acquired for. The encoder is weak, and `ref` keeps
the wrapper alive until the public handle is released.
*/
VK_Command_Buffer_Wrapper :: struct {
    // Device that owns the submit slot.
    device:       Device,
    // Encoder that produced this command buffer, if still alive.
    encoder:      Command_Encoder,
    // Index of the slot in the submitter's fixed buffer array.
    buffer_index: u32,
    // Slot generation this recording was acquired for. A command buffer handle
    // may outlive its submission; by the time it is released or submitted
    // again, the slot can belong to an unrelated recording.
    submit_id:    u32,
    // Handle-table key for this wrapper.
    handle:       VK_Command_Buffer_Handle,
    // Reference count kept alive until the public handle is released.
    ref:          Ref_Count_Type,
}

/*
Initializes one command buffer slot for `device`.

Creates the slot's Vulkan command pool and initial command buffer, allocates
all scratch arrays with `allocator`, initializes the tracker and usage scopes,
and sets up the per-recording temp arena and reusable submit-context
semaphore. `queue_family_index` selects the family the pool allocates from and
`buffer_index` identifies the slot in the submitter.

Inputs:

- `buf`: Zeroed slot state to initialize.
- `device`: Device that owns the pool and semaphore.
- `queue_family_index`: Queue family used for command buffer allocation.
- `buffer_index`: Slot index used for labels and submit handles.
- `allocator`: Allocator for every per-slot array, tracker and scope.
- `loc`: Caller location attached to creation errors.
*/
@(private)
vk_command_buffer_init :: proc(
    buf: ^VK_Command_Buffer_Impl,
    device: Device,
    queue_family_index: u32,
    #any_int buffer_index: u32,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(device, loc)

    // Record the owning device and slot index before anything can fail.
    buf.device = device
    buf.submit_handle.buffer_index = buffer_index

    // One pool per slot: Vulkan requires a command pool not be used
    // concurrently with any command buffer allocated from it, so parallel
    // encoders cannot share one. This mirrors one recording context per pool.
    pool_info := vk.CommandPoolCreateInfo {
        sType            = .COMMAND_POOL_CREATE_INFO,
        flags            = {.RESET_COMMAND_BUFFER, .TRANSIENT},
        queueFamilyIndex = queue_family_index,
    }
    vk_check(
        device_impl.fp.CreateCommandPool(device_impl.vk_device, &pool_info, nil, &buf.vk_pool),
        loc = loc,
    )

    // Give the pool a debug name derived from its slot index so validation
    // messages can identify it.
    name_buffer: [64]u8
    vk_utils_set_debug_object_name(
        &device_impl.fp,
        .COMMAND_POOL,
        buf.vk_pool,
        fmt.bprintf(name_buffer[:], "command pool slot %d", buffer_index),
        loc,
    )

    // Attach the shared allocator to every per-slot array and initialize the
    // trim state.
    buf.command_buffers.allocator = allocator
    buf.extra_cmdbufs.allocator = allocator
    buf.cmdbuf_pool.allocator = allocator
    buf.cmdbuf_trim = vk_command_pool_trim_state_init()
    buf.framebuffer_cache.allocator = allocator
    buf.framebuffer_evict_keys.allocator = allocator
    buf.framebuffer_evict_framebuffers.allocator = allocator

    buf.scan_query_uses.allocator = allocator
    buf.initial_buffers.allocator = allocator
    buf.initial_textures.allocator = allocator
    buf.image_barriers.allocator = allocator
    buf.buffer_barriers.allocator = allocator
    buf.pass_buffer_transitions.allocator = allocator
    buf.pass_texture_transitions.allocator = allocator
    buf.init_texture_ranges.allocator = allocator
    buf.init_buffer_ranges.allocator = allocator
    buf.bind_offsets_scratch.allocator = allocator
    buf.accel_builds.allocator = allocator

    // Reserve the common working sizes up front so steady-state recording
    // does not grow the arrays.
    reserve(&buf.command_buffers, 4)
    reserve(&buf.extra_cmdbufs, 4)
    reserve(&buf.cmdbuf_pool, 4)
    reserve(&buf.framebuffer_evict_keys, VK_FRAMEBUFFER_CACHE_RETENTION_LIMIT)
    reserve(&buf.framebuffer_evict_framebuffers, VK_FRAMEBUFFER_CACHE_RETENTION_LIMIT)
    reserve(&buf.scan_query_uses, 16)
    reserve(&buf.initial_buffers, 16)
    reserve(&buf.initial_textures, 16)
    reserve(&buf.image_barriers, 16)
    reserve(&buf.buffer_barriers, 16)
    reserve(&buf.pass_buffer_transitions, 16)
    reserve(&buf.pass_texture_transitions, 16)
    reserve(&buf.init_texture_ranges, 16)
    reserve(&buf.init_buffer_ranges, 16)
    reserve(&buf.bind_offsets_scratch, 16)
    reserve(&buf.accel_builds, 4)

    // Command storage and resource tracking start empty.
    command_allocator_init(&buf.commands, allocator)

    tracker_init(
        &buf.tracker,
        allocator,
        VK_BUFFER_ORDERED_USES_MASK,
        VK_TEXTURE_ORDERED_USES_MASK,
    )

    // The slot owns the semaphore used to chain its submissions.
    buf.vk_semaphore = vk_utils_create_semaphore(&device_impl.fp, "Semaphore: submit-context", loc)

    // Allocate the slot's long-lived command buffer, reused across recordings.
    cmdbuf_allocate_info := vk.CommandBufferAllocateInfo {
        sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
        commandPool        = buf.vk_pool,
        level              = .PRIMARY,
        commandBufferCount = 1,
    }

    vk_check(
        device_impl.fp.AllocateCommandBuffers(
            device_impl.vk_device,
            &cmdbuf_allocate_info,
            &buf.vk_cmdbuf_allocated,
        ),
    )

    // Per-recording scratch arena grows on demand and is reset on reuse.
    arena_err := virtual.arena_init_growing(&buf.temp_arena)
    ensure(arena_err == nil)

    // Usage scopes: a pool for per-pass scopes plus the two scopes owned by
    // this command buffer for its whole lifetime.
    usage_scope_pool_init(
        &buf.scope_pool,
        allocator,
        VK_BUFFER_ORDERED_USES_MASK,
        VK_TEXTURE_ORDERED_USES_MASK,
    )
    usage_scope_init(&buf.pass_scope, allocator)
    usage_scope_init(&buf.global_scope, allocator)
    usage_scope_set_ordered_uses_masks(
        &buf.pass_scope,
        VK_BUFFER_ORDERED_USES_MASK,
        VK_TEXTURE_ORDERED_USES_MASK,
    )
    usage_scope_set_ordered_uses_masks(
        &buf.global_scope,
        VK_BUFFER_ORDERED_USES_MASK,
        VK_TEXTURE_ORDERED_USES_MASK,
    )
}

/*
Destroys one command buffer slot and every resource it owns.

Frees the usage scopes, destroys cached framebuffers and the semaphore, frees
the split and recycled command buffers, deletes the scratch arrays, then
destroys the command pool (which also frees the allocated command buffer).
*/
@(private)
vk_command_buffer_uninit :: proc(buf: ^VK_Command_Buffer_Impl, loc := #caller_location) {
    usage_scope_free(&buf.global_scope)
    usage_scope_free(&buf.pass_scope)
    usage_scope_pool_free(&buf.scope_pool)
    device_impl := vk_device_get_impl(buf.device, loc)

    // Collect cached framebuffers under the cache lock, then destroy them once
    // the lock is released.
    if len(buf.framebuffer_cache) > 0 {
        {
            sync.guard(&device_impl.framebuffer_cache_mtx)
            clear(&buf.framebuffer_evict_framebuffers)
            for _, entry in buf.framebuffer_cache {
                append(&buf.framebuffer_evict_framebuffers, entry.vk_framebuffer)
            }
            clear(&buf.framebuffer_cache)
        }
        for framebuffer in buf.framebuffer_evict_framebuffers {
            device_impl.fp.DestroyFramebuffer(device_impl.vk_device, framebuffer, nil)
        }
    }

    // Release the cache bookkeeping and the submit-context semaphore.
    delete(buf.framebuffer_cache)
    delete(buf.framebuffer_evict_keys)
    delete(buf.framebuffer_evict_framebuffers)
    device_impl.fp.DestroySemaphore(device_impl.vk_device, buf.vk_semaphore, nil)

    // The pool is destroyed after every slot is uninitialized; drop the split
    // buffers explicitly so nothing dangles.
    if len(buf.extra_cmdbufs) > 0 {
        device_impl.fp.FreeCommandBuffers(
            device_impl.vk_device,
            buf.vk_pool,
            u32(len(buf.extra_cmdbufs)),
            raw_data(buf.extra_cmdbufs),
        )
    }
    if len(buf.cmdbuf_pool) > 0 {
        device_impl.fp.FreeCommandBuffers(
            device_impl.vk_device,
            buf.vk_pool,
            u32(len(buf.cmdbuf_pool)),
            raw_data(buf.cmdbuf_pool),
        )
    }

    // Free the command-buffer lists, then the recording scratch arrays.
    delete(buf.command_buffers)
    delete(buf.extra_cmdbufs)
    delete(buf.cmdbuf_pool)
    delete(buf.scan_query_uses)
    delete(buf.initial_buffers)
    delete(buf.initial_textures)
    delete(buf.image_barriers)
    delete(buf.buffer_barriers)
    delete(buf.pass_buffer_transitions)
    delete(buf.pass_texture_transitions)
    delete(buf.init_texture_ranges)
    delete(buf.init_buffer_ranges)
    delete(buf.bind_offsets_scratch)
    delete(buf.accel_builds)
    command_allocator_destroy(&buf.commands)
    tracker_free(&buf.tracker)
    virtual.arena_destroy(&buf.temp_arena) // also zeroes the arena

    // Frees `vk_cmdbuf_allocated` with the pool.
    device_impl.fp.DestroyCommandPool(device_impl.vk_device, buf.vk_pool, nil)
    buf.vk_pool = {}
}

/*
Folds a finished usage scope into the command buffer's tracker and empties
it so the scope can be reused.

Folding rather than overwriting matters: two scopes touching the same resource
with conflicting uses produce a barrier between them, not a lost update.
*/
@(private)
vk_command_buffer_fold_usage_scope :: proc(
    buf: ^VK_Command_Buffer_Impl,
    scope: ^Usage_Scope,
    loc := #caller_location,
) {
    ensure(buf != nil, loc = loc)
    ensure(scope != nil, loc = loc)

    // Merge the scope's recorded uses into the tracker.
    buffer_tracker_set_from_usage_scope(&buf.tracker.buffers, &scope.buffers)
    texture_tracker_set_from_usage_scope(&buf.tracker.textures, &scope.textures)

    // Empty the scope so its storage can be reused for the next pass.
    buffer_usage_scope_clear(&scope.buffers)
    texture_usage_scope_clear(&scope.textures)
}

/*
Reports whether every resource the recording touched is still usable.

A command buffer may name a resource destroyed or mapped after encoding;
WebGPU refuses the submission instead of running such work. Two atomic
counters let the common case skip all scanning: destroyed and mapped state is
only ever added, never cleared, so two zero readings mean no tracked resource
can currently be invalid. Once either counter is non-zero, the full walk
checks every source the recording can hold:

- buffer metadata: a destroyed buffer, or one still mapped at submit, fails.
- texture metadata: the parent texture of a tracked texture must be alive.
- tracked texture views: the view's parent texture must be alive; the view
  itself stays alive through the recording's reference.
- tracked bind groups: every buffer and texture view the group references must
  have a live parent, using the cached view impl when it was resolved at
  creation.
- query sets: checked against the device's destroyed-query-set table under the
  trackers lock, because that table is updated by query-set destruction.

Every failure reports through the device validation callback, and the walk
keeps going after a problem so one submission with several invalid resources
reports all of them instead of stopping at the first.

Inputs:

- `buf`: Command buffer whose tracked resources are checked.
- `loc`: Caller location attached to validation errors.

Returns:

- `true` when no tracked resource was destroyed or left mapped.
*/
@(private)
vk_command_buffer_resources_live :: proc(
    buf: ^VK_Command_Buffer_Impl,
    loc := #caller_location,
) -> bool {
    // Resolve the owning device once: the counters, validation callback and
    // query-set destruction table all live on it.
    device := buf.device
    device_impl := vk_device_get_impl(device, loc)

    // Steady-state fast path: neither state is ever undone, so two zero
    // counters mean there is nothing to scan. A non-zero reading takes the full
    // path, which the CTS destroyed-resource and mapped-buffer tests cover.
    if intr.atomic_load_explicit(&device_impl.destroyed_resources, .Relaxed) == 0 &&
       intr.atomic_load_explicit(&device_impl.mapped_buffers, .Relaxed) == 0 {
        return true
    }

    // Keep walking after a failure so every invalid resource in the recording
    // is reported, not just the first one.
    live := true

    // Buffers recorded by this command buffer (direct binds, copies, clears
    // and vertex/index buffers) must be alive and unmapped at submission.
    buffers := &buf.tracker.buffers.metadata
    buffer_it: Metadata_Index_Iterator(Buffer)
    metadata_index_iterator_init(&buffer_it, buffers)
    index: Tracker_Index
    for metadata_index_iterator_next(&buffer_it, &index) {
        buffer := resource_metadata_get(buffers, index)
        buffer_impl := vk_buffer_get_impl(buffer, loc)

        // A destroyed buffer can no longer back a recording.
        if buffer_impl.destroyed {
            gpu_report_validation_error(
                device,
                "submitted command buffer uses a destroyed buffer",
                loc,
            )
            live = false
        }

        // A buffer that is still mapped at submit would be read while the CPU
        // holds the mapping, so WebGPU refuses the submission.
        if !vk_buffer_is_unmapped(buffer_impl) {
            gpu_report_validation_error(
                device,
                "submitted command buffer uses a mapped buffer",
                loc,
            )
            live = false
        }
    }

    // Textures recorded by this command buffer must still be alive; the
    // metadata entry names the public texture whose impl holds the flag.
    textures := &buf.tracker.textures.metadata
    texture_it: Metadata_Index_Iterator(Tracked_Texture)
    metadata_index_iterator_init(&texture_it, textures)
    for metadata_index_iterator_next(&texture_it, &index) {
        texture := resource_metadata_get(textures, index).texture
        if vk_texture_get_impl(texture, loc).destroyed {
            gpu_report_validation_error(
                device,
                "submitted command buffer uses a destroyed texture",
                loc,
            )
            live = false
        }
    }

    // Texture views are tracked separately from textures. The recording holds a
    // reference on each view, so the view itself is alive; only the parent
    // texture can have been destroyed.
    for view in buf.tracker.views.resources {
        view_impl := vk_texture_view_get_impl(view, loc)
        if vk_texture_get_impl(view_impl.texture, loc).destroyed {
            gpu_report_validation_error(
                device,
                "submitted command buffer uses a destroyed texture",
                loc,
            )
            live = false
        }
    }

    // A bound bind group contributes every buffer and texture view it
    // references, not just the group handle.
    for group in buf.tracker.bind_groups.resources {
        group_impl := vk_bind_group_get_impl(group, loc)

        // Every buffer referenced by the group must still be alive.
        for buffer_access in group_impl.buffers {
            if vk_buffer_get_impl(buffer_access.buffer, loc).destroyed {
                gpu_report_validation_error(
                    device,
                    "submitted command buffer uses a destroyed buffer",
                    loc,
                )
                live = false
            }
        }

        // The group caches each view's impl at creation; only fall back to a
        // handle lookup when the cache is empty.
        for view_access in group_impl.texture_views {
            view_impl := view_access.view_impl
            if view_impl == nil {
                view_impl = vk_texture_view_get_impl(view_access.texture_view, loc)
            }
            if vk_texture_get_impl(view_impl.texture, loc).destroyed {
                gpu_report_validation_error(
                    device,
                    "submitted command buffer uses a destroyed texture",
                    loc,
                )
                live = false
            }
        }
    }

    // Query-set destruction lives in a device-wide table, so the scan runs
    // under the shared trackers lock and stops at the first destroyed set.
    queries := &buf.tracker.query_sets.metadata
    query_it: Metadata_Index_Iterator(Query_Set)
    metadata_index_iterator_init(&query_it, queries)
    has_destroyed_query := false
    {
        sync.shared_guard(&device_impl.trackers_mtx)
        for metadata_index_iterator_next(&query_it, &index) {
            if resource_metadata_get(queries, index) in device_impl.destroyed_query_sets {
                has_destroyed_query = true
                break
            }
        }
    }

    // Report after releasing the trackers lock so the callback does not run
    // while it is held.
    if has_destroyed_query {
        gpu_report_validation_error(
            device,
            "submitted command buffer uses a destroyed query set",
            loc,
        )
        live = false
    }

    return live
}

/*
Takes ownership of the bind-group refs recorded by this command buffer.

The caller holds the submit-context lock and must release the returned slice
after dropping it, because the last release can take the deferred-deletion
lock.
*/
@(require_results)
@(private)
vk_command_buffer_take_bind_group_refs :: proc(
    buf: ^VK_Command_Buffer_Impl,
) -> [dynamic]Bind_Group {
    return stateless_tracker_take(&buf.tracker.bind_groups)
}

/*
Takes ownership of the texture view refs recorded by this command buffer.

The caller releases the returned slice after unlocking the submit context,
matching `vk_command_buffer_take_bind_group_refs`.
*/
@(require_results)
@(private)
vk_command_buffer_take_view_refs :: proc(buf: ^VK_Command_Buffer_Impl) -> [dynamic]Texture_View {
    return stateless_tracker_take(&buf.tracker.views)
}

/*
Takes ownership of the render pipeline refs recorded by this command buffer.

The caller releases the returned slice after unlocking the submit context.
*/
@(require_results)
@(private)
vk_command_buffer_take_render_pipeline_refs :: proc(
    buf: ^VK_Command_Buffer_Impl,
) -> [dynamic]Render_Pipeline {
    return stateless_tracker_take(&buf.tracker.render_pipelines)
}

/*
Takes ownership of the render bundle refs recorded by this command buffer.

One reference on a render bundle stands for every group, pipeline and buffer
it recorded: the bundle took those refs at encode and holds them until
release.
*/
@(require_results)
@(private)
vk_command_buffer_take_bundle_refs :: proc(
    buf: ^VK_Command_Buffer_Impl,
) -> [dynamic]Render_Bundle {
    return stateless_tracker_take(&buf.tracker.bundles)
}

/*
Resets a completed submission or cancels an unsubmitted recording, leaving the
command buffer ready for reuse.

The caller must detach stateless resource refs and release them after
unlocking the submit context. Once reset and tracker cleanup finish, the caller
clears `vk_cmdbuf` under the context mutex. Split command buffers are recycled
for the next recording, the trim window decides when spare buffers are freed,
and cached framebuffers are retained under the idle policy.
*/
@(private)
vk_command_buffer_reset :: proc(buf: ^VK_Command_Buffer_Impl, loc := #caller_location) {
    device_impl := vk_device_get_impl(buf.device, loc)

    vk_check(device_impl.fp.ResetCommandPool(device_impl.vk_device, buf.vk_pool, {}), loc = loc)

    // Split buffers are no longer referenced by a pending submission. Keep
    // them for the next recording instead of freeing and reallocating every
    // pass; `vk_command_buffer_allocate_recording` resets one before reuse.
    // Buffers that go unused at every reset across the trim window are freed
    // and the pool is trimmed to return their memory to the driver.
    unused := u32(len(buf.cmdbuf_pool))
    if len(buf.extra_cmdbufs) > 0 {
        append(&buf.cmdbuf_pool, ..buf.extra_cmdbufs[:])
        clear(&buf.extra_cmdbufs)
    }
    free_count, trim_pool := vk_command_pool_trim_record_reset(
        &buf.cmdbuf_trim,
        unused,
        vk_command_pool_trim_window(device_impl, loc),
    )
    if free_count > 0 {
        // Free the least recently retired buffers from the tail of the spare
        // list, clamped to what is actually idle.
        count := min(int(free_count), len(buf.cmdbuf_pool))
        if count > 0 {
            excess := buf.cmdbuf_pool[len(buf.cmdbuf_pool) - count:]
            device_impl.fp.FreeCommandBuffers(
                device_impl.vk_device,
                buf.vk_pool,
                u32(count),
                raw_data(excess),
            )
            resize(&buf.cmdbuf_pool, len(buf.cmdbuf_pool) - count)
        }
        if trim_pool {
            vk_device_trim_command_pool(device_impl, buf.vk_pool)
        }
    }

    // Drop the handles and status fields of the finished recording. The next
    // recording starts with no open command buffer and is submittable again.
    clear(&buf.command_buffers)
    buf.current_cmdbuf = {}
    buf.isolated_cmdbuf = {}
    buf.submitted = false

    // Reset the per-recording scratch lists so the next recording refills them
    // from the start.
    clear(&buf.scan_query_uses)
    clear(&buf.initial_buffers)
    clear(&buf.initial_textures)
    clear(&buf.image_barriers)
    clear(&buf.buffer_barriers)
    clear(&buf.pass_buffer_transitions)
    clear(&buf.pass_texture_transitions)

    // Acceleration structures were already invalidated on a refused submission;
    // clearing here keeps the list empty for the next recording.
    clear(&buf.accel_builds)

    tracker_clear(&buf.tracker)

    // Retain the most recently useful framebuffers across resets, bounded by
    // the idle-reset and retention limits; destroy the rest now that the slot
    // is no longer in flight.
    {
        sync.guard(&device_impl.framebuffer_cache_mtx)
        vk_framebuffer_cache_retain_after_reset(
            &buf.framebuffer_cache,
            &buf.framebuffer_evict_keys,
            &buf.framebuffer_evict_framebuffers,
        )
    }
    for framebuffer in buf.framebuffer_evict_framebuffers {
        device_impl.fp.DestroyFramebuffer(device_impl.vk_device, framebuffer, nil)
    }

    // Clear commands here, each recording appends, so otherwise the array
    // grows for the buffer's lifetime and scales with runtime.
    command_allocator_reset(&buf.commands, loc)

    // Per-recording scratch: free every block after the first, reset offset to 0.
    virtual.arena_check_temp(&buf.temp_arena, loc) // catches any Arena_Temp left open
    virtual.arena_free_all(&buf.temp_arena)

    // Both scopes are owned by this command buffer for its whole lifetime,
    // clear their tables in place rather than dropping to the pool.
    buffer_usage_scope_clear(&buf.pass_scope.buffers)
    texture_usage_scope_clear(&buf.pass_scope.textures)
    buffer_usage_scope_clear(&buf.global_scope.buffers)
    texture_usage_scope_clear(&buf.global_scope.textures)
}

/*
Returns the shared `_Command_Buffer_Impl` portion of a command buffer.

This is the hook behind the generic command buffer lookup, giving core code
access to the device and reference count without exposing the Vulkan slot
state.
*/
@(require_results)
@(private)
vk_command_buffer_get_public_impl :: #force_inline proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^_Command_Buffer_Impl {
    return vk_command_buffer_get_impl(command_buffer, loc)
}

/*
Resolves a public `Command_Buffer` to its slot implementation.

The handle table lookup panics with `loc` for an unknown or released handle;
callers must hold a live reference to the command buffer.
*/
@(require_results)
@(private)
vk_command_buffer_get_impl :: #force_inline proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^VK_Command_Buffer_Impl {
    device_impl := vk_device_get_impl(command_buffer.device, loc)
    wrapper := get_handle_impl(&device_impl.command_buffers, command_buffer.handle, loc)
    cmdbuf := &device_impl.submitter.buffers[wrapper.buffer_index]
    return cmdbuf
}

/*
Resolves a public `Command_Buffer` to its handle-table wrapper.

Unlike `vk_command_buffer_get_impl`, this returns the wrapper that records the
slot generation and reference count, which the label and lifetime paths need.
*/
@(require_results)
@(private = "file")
vk_command_buffer_get_wrapper :: #force_inline proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^VK_Command_Buffer_Wrapper {
    device_impl := vk_device_get_impl(command_buffer.device, loc)
    return get_handle_impl(&device_impl.command_buffers, command_buffer.handle, loc)
}

/*
Returns the command buffer's debug label.

The label lives in the device label store keyed by the wrapper handle, so it
stays valid until the next `vk_command_buffer_set_label` or until the command
buffer is released.
*/
@(private)
vk_command_buffer_get_label :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> string {
    wrapper := vk_command_buffer_get_wrapper(command_buffer, loc)
    device_impl := vk_device_get_impl(wrapper.device, loc)

    // Read the label stored for this wrapper handle generation.
    return vk_label_get(&device_impl.labels, .Command_Buffer, pack_handle(wrapper.handle))
}

/*
Replaces the command buffer's debug label.

The label store clones the text, and the same name is mirrored onto the
Vulkan command buffer for debug utils when the extension is available.
*/
@(private)
vk_command_buffer_set_label :: proc(
    command_buffer: Command_Buffer,
    label: string,
    loc := #caller_location,
) {
    wrapper := vk_command_buffer_get_wrapper(command_buffer, loc)
    device_impl := vk_device_get_impl(wrapper.device, loc)

    // Update the host-side label store, then apply the Vulkan debug name.
    vk_label_set(&device_impl.labels, .Command_Buffer, pack_handle(wrapper.handle), label)
    cmdbuf := &device_impl.submitter.buffers[wrapper.buffer_index]
    // `vk_cmdbuf` is only live during recording; the allocation outlives it.
    vk_utils_set_debug_object_name(
        &device_impl.fp,
        .COMMAND_BUFFER,
        uintptr(cmdbuf.vk_cmdbuf_allocated),
        label,
        loc,
    )
}

/*
Increments the command buffer's wrapper reference count.
*/
@(private)
vk_command_buffer_add_ref :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    wrapper := vk_command_buffer_get_wrapper(command_buffer, loc)

    // The shared refcount keeps the wrapper entry alive.
    add_ref(wrapper)
}

/*
Reports whether the wrapper still names the slot generation it was acquired
for.

Once the slot has been purged and reused, an old handle must not cancel,
submit, or inspect the new recording.
*/
@(private)
vk_command_buffer_is_current :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> bool {
    wrapper := vk_command_buffer_get_wrapper(command_buffer, loc)
    device_impl := vk_device_get_impl(wrapper.device, loc)
    sync.shared_guard(&device_impl.submitter.mtx)
    cmdbuf := &device_impl.submitter.buffers[wrapper.buffer_index]

    // `vk_cmdbuf == {}` means the slot was purged after its submission; the
    // generation may still match until the slot is acquired again, but the
    // command buffer has already been submitted.
    return cmdbuf.vk_cmdbuf != {} && cmdbuf.submit_handle.submit_id == wrapper.submit_id
}

/*
Drops one reference to the command buffer, releasing the wrapper at zero.

If the wrapper's recording is still active on its slot, the active submission
is cancelled before the label and handle table entry are removed, so the
released handle cannot leave an unreferenced recording behind.
*/
@(private)
vk_command_buffer_release :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    wrapper := vk_command_buffer_get_wrapper(command_buffer, loc)

    // Only the last reference tears down the wrapper.
    if release_ref(wrapper) {
        device_impl := vk_device_get_impl(wrapper.device, loc)

        // Check under the submitter lock whether this recording is still the
        // slot's active one.
        cancel := false
        {
            sync.shared_guard(&device_impl.submitter.mtx)
            cmdbuf := &device_impl.submitter.buffers[wrapper.buffer_index]
            cancel = cmdbuf.is_active && cmdbuf.submit_handle.submit_id == wrapper.submit_id
        }
        if cancel {
            cmdbuf := &device_impl.submitter.buffers[wrapper.buffer_index]
            vk_submit_context_cancel_active(&device_impl.submitter, cmdbuf, loc)
        }

        // wrapper.encoder is weak, nothing to release here.
        vk_label_remove(&device_impl.labels, .Command_Buffer, pack_handle(wrapper.handle))
        remove_handle_impl(&device_impl.command_buffers, wrapper.handle)
    }
}

// -----------------------------------------------------------------------------
// @private procedures
// -----------------------------------------------------------------------------

/*
Returns the temporary arena allocator used while recording `command_buffer`.

Memory allocated from it lives until the command buffer's completion fence
signals or the slot is reset.
*/
@(private)
vk_command_buffer_arena_allocator :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> runtime.Allocator {
    impl := vk_command_buffer_get_impl(command_buffer, loc)
    return virtual.arena_allocator(&impl.temp_arena)
}
