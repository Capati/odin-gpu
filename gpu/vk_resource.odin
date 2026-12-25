#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:sync"

// Vendor
import gpua "allocator"
import "lib/vma"
import vk "vendor:vulkan"

/*
Deferred release engine for Vulkan resources.

Dropping the last reference to a resource does not destroy its Vulkan object
right away: the resource is parked against the submission that may still use
it and destroyed once that submission retires. Releases are split into one
queue per release kind and drained in dependency order: framebuffers before
render passes, views before textures, pipelines before the layouts they
borrow, and pipeline layouts before the descriptor set layouts they reference.
Each queue preserves FIFO order, and one mutex serializes enqueues and drains.
*/

// -----------------------------------------------------------------------------
// Deferred deletion
// -----------------------------------------------------------------------------

/*
Payload for a buffer waiting on the device deferred queue.

The record owns the buffer's initialization tracker state once the public
handle is gone, and keeps the tracker index and allocation handles needed to
release both host bookkeeping and Vulkan memory on the device thread.
*/
VK_Deferred_Buffer :: struct {
    // Vulkan buffer object to destroy.
    buffer:         vk.Buffer,
    // Dense index in the device buffer tracker and index allocator.
    tracker_index:  Tracker_Index,
    // VMA allocation paired with `buffer` when `USE_VMA` is enabled.
    vma_allocation: vma.Allocation,
    // Internal allocator allocation paired with `buffer` when `USE_VMA` is off.
    gpu_allocation: gpua.VK_Allocation,
    // Content-initialization state whose range list moves with the record.
    init:           Buffer_Init_Tracker,
}

/*
Payload for a texture image waiting on the device deferred queue.

The record owns the texture's initialization tracker state and the allocation
union for whichever allocator backend created the image.
*/
VK_Deferred_Image :: struct {
    // Vulkan image object to destroy.
    image:         vk.Image,
    // Dense index in the device texture tracker and index allocator.
    tracker_index: Tracker_Index,
    // VMA or internal allocation backing `image`.
    allocation:    VK_Texture_Memory_Allocation,
    // Content-initialization state whose subresource tables move with the record.
    init:          Texture_Init_Tracker,
}

/*
Payload for a descriptor set returned to the device descriptor allocator.

The allocator pointer stays valid until device teardown drains the queue.
*/
VK_Deferred_Descriptor_Set :: struct {
    // Descriptor allocator that owns the pool the set came from.
    descriptor:     ^VK_Descriptor_Allocator,
    // Set bookkeeping needed to free the descriptor set back into its pool.
    descriptor_set: VK_Descriptor_Set,
}

/*
Payload for a sampler losing its last handle reference.

The create info key is kept so the deferred release can find and decrement the
same cache entry the handle originally used.
*/
VK_Deferred_Sampler :: struct {
    // Device sampler cache that tracks the entry's reference count.
    cache:       ^VK_Sampler_Cache,
    // Create info keyed into the cache; reused by the deferred destroy.
    create_info: vk.SamplerCreateInfo,
    // Vulkan sampler handle created from `create_info`.
    sampler:     vk.Sampler,
}

/*
Payload for a query pool waiting on the device deferred queue.

The host-side query slots and tracker index are freed when the handle releases;
only the Vulkan pool handle remains for deferred destruction.
*/
VK_Deferred_Query_Set :: struct {
    // Vulkan query pool to destroy.
    pool: vk.QueryPool,
}

/*
Payload for a bind group layout waiting on the device deferred queue.

The layout must be unregistered from the descriptor allocator's bucket before
the raw descriptor set layout object is destroyed, so the record keeps both
pieces together.
*/
VK_Deferred_Bind_Group_Layout :: struct {
    // Descriptor allocator whose layout bucket still names `layout`.
    allocator: ^VK_Descriptor_Allocator,
    // Layout description used to locate and unregister the bucket entry.
    layout:    VK_Descriptor_Layout_Info,
}

/*
Payload for a shader module whose host-side data has already been released.
*/
VK_Deferred_Shader_Module :: struct {
    // Vulkan shader module to destroy.
    module: vk.ShaderModule,
}

/*
Payload for an acceleration structure and its internal backing buffers.

BLAS and TLAS objects own up to three internal buffers (storage, scratch and
TLAS instance data); the count bounds the fixed array during destruction.
*/
VK_Deferred_Acceleration_Structure :: struct {
    // Vulkan acceleration structure handle, or `{}` if none was created.
    acceleration_structure: vk.AccelerationStructureKHR,
    // Internal storage, scratch and instance buffers owned by the structure.
    buffers:                [3]VK_Accel_Buffer,
    // Number of populated entries in `buffers`.
    buffer_count:           u32,
}

/*
Payload for a standalone internal acceleration buffer, such as a ray-tracing
pipeline's shader binding table.
*/
VK_Deferred_Internal_Buffer :: struct {
    // Internal buffer to destroy and whose allocation to free.
    buffer: VK_Accel_Buffer,
}

/*
Payload for a compute pipeline waiting on the deferred queue.

Compute pipelines use their own release queue so they drain before the pipeline
layouts they borrow, independently of render and ray-tracing pipelines.
*/
VK_Deferred_Compute_Pipeline :: struct {
    // Vulkan compute pipeline to destroy.
    pipeline: vk.Pipeline,
}

/*
Tagged payload stored in a deferred release record.

Structured variants carry the extra backend state needed to destroy the
resource (trackers, allocator pointers or internal buffers); raw Vulkan
handles cover objects that only need their matching destroy call.
*/
VK_Deferred_Resource :: union {
    // Structured payloads with backend bookkeeping to release.
    VK_Deferred_Buffer,
    VK_Deferred_Image,
    VK_Deferred_Descriptor_Set,
    VK_Deferred_Sampler,
    VK_Deferred_Query_Set,
    VK_Deferred_Bind_Group_Layout,
    VK_Deferred_Shader_Module,
    VK_Deferred_Acceleration_Structure,
    VK_Deferred_Internal_Buffer,
    VK_Deferred_Compute_Pipeline,
    // Raw handles whose destruction needs no saved state.
    vk.ImageView,
    vk.Pipeline,
    vk.Sampler,
    vk.Framebuffer,
    vk.RenderPass,
    vk.DescriptorSetLayout,
    vk.PipelineLayout,
}

/*
Destruction kinds in dependency order.

Framebuffers come before the render passes and image views they name, views
before their textures, pipelines before the pipeline layouts they borrow, and
pipeline layouts before the descriptor set layouts they reference. Buffers and
shader modules sit before the higher-level resource kinds, while acceleration
structures are released last so their internal buffers are destroyed with
them.
*/
VK_Release_Kind :: enum u8 {
    // Framebuffers reference render passes, views and textures.
    Framebuffer,
    // Render passes are referenced by framebuffers.
    Render_Pass,
    // Image views reference their parent image.
    View,
    // Buffers and internal acceleration-structure buffers.
    Buffer,
    // Shader modules.
    Shader_Module,
    // Descriptor sets returned to allocator pools.
    Bind_Group,
    // Render pipelines reference pipeline layouts.
    Render_Pipeline,
    // Compute pipelines reference pipeline layouts.
    Compute_Pipeline,
    // Pipeline layouts reference descriptor set layouts.
    Pipeline_Layout,
    // Descriptor set layouts registered with the descriptor allocator.
    Bind_Group_Layout,
    // Cached and passthrough samplers.
    Sampler,
    // Query pools.
    Query_Set,
    // Texture images.
    Texture,
    // Acceleration structures and their internal backing buffers.
    Acceleration_Structure,
    // Sentinel used to size the per-kind queue array; not a real queue.
    Kind_Count,
}

/*
Number of release queues, derived from `VK_Release_Kind.Kind_Count` so a new
kind cannot leave the queue array size behind.
*/
VK_RELEASE_KIND_COUNT :: int(VK_Release_Kind.Kind_Count)

/*
One queued release record: the submission to wait for and the payload to
destroy once that submission retires.
*/
VK_Deferred_Deletion :: struct {
    // Submission whose completion makes `resource` safe to destroy.
    wait_on:  VK_Submit_Handle,
    // Payload to destroy once `wait_on` completes.
    resource: VK_Deferred_Resource,
}

/*
Returns the destruction queue for a deferred resource payload.

The union variant alone is enough to route a record: callers already know the
payload type, and raw `vk.Pipeline`/`vk.Sampler` handles share their destroy
path with the structured variants. A new union variant without a matching case
traps instead of silently falling into the wrong queue.

Inputs:

- `resource`: Payload to classify.

Returns:

- The release kind whose queue owns `resource`.
*/
@(private = "file")
vk_release_kind_for :: proc(resource: ^VK_Deferred_Resource) -> VK_Release_Kind {
    #partial switch &res in resource^ {
    case VK_Deferred_Buffer:
        return .Buffer
    case VK_Deferred_Image:
        return .Texture
    case VK_Deferred_Descriptor_Set:
        return .Bind_Group
    case VK_Deferred_Sampler:
        return .Sampler
    case VK_Deferred_Query_Set:
        return .Query_Set
    case VK_Deferred_Bind_Group_Layout:
        return .Bind_Group_Layout
    case VK_Deferred_Shader_Module:
        return .Shader_Module
    case VK_Deferred_Acceleration_Structure:
        return .Acceleration_Structure
    case VK_Deferred_Internal_Buffer:
        return .Buffer
    case VK_Deferred_Compute_Pipeline:
        return .Compute_Pipeline
    case vk.ImageView:
        return .View
    case vk.Pipeline:
        return .Render_Pipeline
    case vk.Sampler:
        return .Sampler
    case vk.Framebuffer:
        return .Framebuffer
    case vk.RenderPass:
        return .Render_Pass
    case vk.DescriptorSetLayout:
        return .Bind_Group_Layout
    case vk.PipelineLayout:
        return .Pipeline_Layout
    }
    // A new `VK_Deferred_Resource` variant must be given a destruction queue here.
    // Trapping is deliberate: a fallback would silently misroute the release
    // instead of pointing at the missing case.
    unreachable()
}

/*
Per-device queue set for deferred resource destruction.

Each release kind has its own FIFO queue in `queues`, drained in kind order so
dependent objects are destroyed before the objects they reference. `mtx`
guards every enqueue and drain, including destruction itself. Destruction may
take descriptor, sampler, tracker and tracker-index locks, which all rank
below this mutex; none of those locks ever acquires the deletor.

`allocator` owns the queue storage, while `vma_allocator` and `gpu_allocator`
are the backend allocation interfaces needed when deferred buffers and images
are finally freed.
*/
VK_Deferred_Deletor :: struct {
    // Device whose resources are deferred.
    device:        Device,
    // One FIFO queue per `VK_Release_Kind`, indexed by its enum value.
    queues:        [VK_RELEASE_KIND_COUNT][dynamic]VK_Deferred_Deletion,
    // Allocator that owns the per-queue dynamic arrays and their records.
    allocator:     runtime.Allocator,
    // VMA allocator passed when destroying VMA-backed buffers and images.
    vma_allocator: vma.Allocator,
    // Internal allocator interface used when `USE_VMA` is disabled.
    gpu_allocator: ^gpua.VK_Allocator,
    // Guards queue appends and drains, and serializes destruction.
    mtx:           sync.Mutex,
}

/*
Initializes an empty deferred deletor for `device`.

The device implementation starts zero-initialized, so the queues and mutex
already begin empty. This stores the owning device, allocators and queue
allocator so records can be appended with the device's lifetime.

Inputs:

- `self`: Deferred deletor to initialize.
- `device`: Device whose resources will be deferred.
- `vma_allocator`: VMA allocator used to destroy VMA-backed resources.
- `gpu_allocator`: Internal allocator interface used without VMA.
- `allocator`: Allocator that backs the per-kind dynamic queues.
*/
@(private)
vk_deferred_init :: proc(
    self: ^VK_Deferred_Deletor,
    device: Device,
    vma_allocator: vma.Allocator,
    gpu_allocator: ^gpua.VK_Allocator,
    allocator: runtime.Allocator,
) {
    // Save the device and both allocation backends for deferred teardown.
    self.device = device
    self.vma_allocator = vma_allocator
    self.allocator = allocator
    self.gpu_allocator = gpu_allocator

    // Attach the device allocator to each queue before any record is appended.
    for &queue in self.queues {
        queue.allocator = allocator
    }
}

/*
Frees the queue storage owned by the deletor.

All pending records must already have been drained by
`vk_deferred_wait_and_process_all`; this only releases each dynamic array's
storage.
*/
@(private)
vk_deferred_uninit :: proc(self: ^VK_Deferred_Deletor) {
    // Release each queue's dynamic-array backing buffer.
    for &queue in self.queues {
        delete(queue)
    }
}

/*
Parks `resource` until the next submission handle retires.

The wait handle is the submit context's latest acquired command-buffer handle,
so a resource released while an encoder is active waits for the work that may
still reference it. An empty wait handle means no command buffer has ever been
acquired, so the queue is drained immediately in release-kind order rather than
left for a submission that may never come (for example, resource churn before
the first submit).

Inputs:

- `self`: Deferred deletor for the resource's device.
- `submitter`: Submit context that provides the pinning submission handle.
- `resource`: Payload copied into a queued release record.
- `loc`: Caller location used by invariant checks.
*/
@(private)
vk_deferred_add_resource :: proc(
    self: ^VK_Deferred_Deletor,
    submitter: ^VK_Submit_Context,
    resource: ^VK_Deferred_Resource,
    loc := #caller_location,
) {
    ensure(resource != nil, "a deferred resource payload is required", loc)

    // Serialize the append with the drain path and pin the latest submission.
    sync.lock(&self.mtx)
    wait_on := vk_submit_context_get_next_submit_handle(submitter)
    vk_deferred_add_resource_locked(self, resource, wait_on)

    // Before the first command buffer is acquired no GPU work can reference
    // any queued resource; drain in kind order so churn cannot accumulate.
    if wait_on == {} {
        vk_deferred_process(self, submitter, loc)
    }
}

/*
Parks `resource` against an explicit submission handle.

Use this when the caller already knows which submission last used the
resource, such as a deferred-write batch pinned to its flush submission. The
next-handle heuristic would pin a slot that may not have been submitted yet.

Inputs:

- `self`: Deferred deletor for the resource's device.
- `resource`: Payload copied into a queued release record.
- `wait_on`: Submission handle that must complete before destruction.
- `loc`: Caller location used by invariant checks.
*/
@(private)
vk_deferred_add_resource_after :: proc(
    self: ^VK_Deferred_Deletor,
    resource: ^VK_Deferred_Resource,
    wait_on: VK_Submit_Handle,
    loc := #caller_location,
) {
    ensure(resource != nil, "a deferred resource payload is required", loc)
    ensure(wait_on != {}, "an explicit wait-on submission is required", loc)

    sync.lock(&self.mtx)
    vk_deferred_add_resource_locked(self, resource, wait_on)
}

/*
Exclusive-lock body shared by both enqueue entry points.

Classifies the payload, appends the record to the matching kind queue using
the queue's allocator, and releases the deletor mutex.

Inputs:

- `self`: Deferred deletor whose mutex is already held.
- `resource`: Payload copied into the new record.
- `wait_on`: Submission handle to park the record against.
*/
@(private = "file")
vk_deferred_add_resource_locked :: proc(
    self: ^VK_Deferred_Deletor,
    resource: ^VK_Deferred_Resource,
    wait_on: VK_Submit_Handle,
) {
    // Route the payload to its dependency-ordered queue.
    kind := vk_release_kind_for(resource)
    queue := &self.queues[int(kind)]

    // Copy the payload; callers usually pass a stack temporary.
    append(queue, VK_Deferred_Deletion {
        wait_on  = wait_on,
        resource = resource^,
    })

    // Enqueue is complete; the next drain can process the record.
    sync.unlock(&self.mtx)
}

/*
Logs a failed backend allocation free with the resource kind that failed.

Inputs:

- `resource`: Human-readable resource kind ("buffer" or "image").
- `err`: Allocator error returned by the free call.
- `loc`: Caller location attached to the log entry.
*/
@(private = "file")
vk_deferred_log_free_error :: proc(
    resource: string,
    err: gpua.Allocator_Error,
    loc := #caller_location,
) {
    log.errorf("VULKAN: failed to free %s allocation: %v", resource, err, location = loc)
}

/*
Tears down one deferred buffer payload.

Host-side initialization state and tracker entries are released first, then
the Vulkan buffer and its backing allocation are destroyed through VMA or the
internal allocator. Must be called with the deletor mutex held.

Inputs:

- `self`: Deferred deletor owning the allocator interfaces.
- `res`: Buffer payload to destroy.
- `loc`: Caller location forwarded to lookups and error logs.
*/
@(private)
vk_deferred_destroy_buffer :: proc(
    self: ^VK_Deferred_Deletor,
    res: ^VK_Deferred_Buffer,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(self.device, loc)

    // Drop the buffer's initialization ranges before its Vulkan storage.
    buffer_init_tracker_free(&res.init)

    // Forget usage state under the tracker lock, then recycle the dense index.
    {
        sync.guard(&device_impl.trackers_mtx)
        device_buffer_tracker_forget(&device_impl.trackers.buffers, res.tracker_index)
    }
    shared_tracker_index_allocator_free(&device_impl.tracker_indices.buffers, res.tracker_index)

    when USE_VMA {
        // VMA owns both the buffer object and its memory.
        vma.DestroyBuffer(self.vma_allocator, res.buffer, res.vma_allocation)
    } else {
        // Destroy the Vulkan object first, then release its internal allocation.
        device_impl.fp.DestroyBuffer(device_impl.vk_device, res.buffer, nil)
        free_err := gpua.vk_allocator_free(self.gpu_allocator, &res.gpu_allocation)
        if free_err != .None {
            vk_deferred_log_free_error("buffer", free_err, loc)
        }
    }
}

/*
Tears down one deferred texture image payload.

Host-side initialization state and tracker entries are released first, then
the Vulkan image and its backing allocation are destroyed through VMA or the
internal allocator. Must be called with the deletor mutex held.

Inputs:

- `self`: Deferred deletor owning the allocator interfaces.
- `res`: Image payload to destroy.
- `loc`: Caller location forwarded to lookups and error logs.
*/
@(private = "file")
vk_deferred_destroy_image :: proc(
    self: ^VK_Deferred_Deletor,
    res: ^VK_Deferred_Image,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(self.device, loc)

    // Drop the subresource initialization table before its Vulkan storage.
    texture_init_tracker_free(&res.init)

    // Forget usage state under the tracker lock, then recycle the dense index.
    {
        sync.guard(&device_impl.trackers_mtx)
        device_texture_tracker_forget(&device_impl.trackers.textures, res.tracker_index)
    }
    shared_tracker_index_allocator_free(&device_impl.tracker_indices.textures, res.tracker_index)

    when USE_VMA {
        // The allocation union must hold the VMA handle in this configuration.
        #partial switch &allocation in res.allocation {
        case vma.Allocation:
            vma.DestroyImage(self.vma_allocator, res.image, allocation)
        case:
            unreachable()
        }
    } else {
        // Destroy the Vulkan image first, then free the internal allocation.
        device_impl.fp.DestroyImage(device_impl.vk_device, res.image, nil)
        #partial switch &allocation in res.allocation {
        case gpua.VK_Allocation:
            free_err := gpua.vk_allocator_free(self.gpu_allocator, &allocation)
            if free_err != .None {
                vk_deferred_log_free_error("image", free_err, loc)
            }
        case:
            unreachable()
        }
    }
}

/*
Destroys one deferred payload, dispatching on its union variant.

Structured payloads release their tracker, allocator or backing-buffer state;
raw Vulkan handles go straight to the matching destroy entry point. Must be
called with the deletor mutex held.

Inputs:

- `self`: Deferred deletor owning the device and allocator interfaces.
- `pending`: Release record whose payload should be destroyed.
- `loc`: Caller location forwarded to resource-specific destruction.
*/
@(private = "file")
vk_deferred_destroy_resource :: proc(
    self: ^VK_Deferred_Deletor,
    pending: ^VK_Deferred_Deletion,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(self.device, loc)

    switch &res in pending.resource {
    case VK_Deferred_Buffer:
        // Buffers release host trackers, then their Vulkan object and allocation.
        vk_deferred_destroy_buffer(self, &res, loc)

    case VK_Deferred_Image:
        // Images release host trackers, then their Vulkan object and allocation.
        vk_deferred_destroy_image(self, &res, loc)

    case VK_Deferred_Descriptor_Set:
        // Return the set to its pool so the layout bucket can report pool state.
        vk_descriptor_allocator_free(res.descriptor, res.descriptor_set, loc)

    case VK_Deferred_Sampler:
        // Decrement the cache entry and destroy the sampler at zero uses.
        vk_sampler_cache_destroy_sampler(res.cache, &res.create_info, res.sampler, loc)

    case VK_Deferred_Query_Set:
        device_impl.fp.DestroyQueryPool(device_impl.vk_device, res.pool, nil)

    case VK_Deferred_Bind_Group_Layout:
        // Unregister before destroying the raw layout so buckets drop the entry.
        vk_descriptor_allocator_unregister_layout(res.allocator, res.layout, loc)
        device_impl.fp.DestroyDescriptorSetLayout(device_impl.vk_device, res.layout.raw, nil)

    case vk.ImageView:
        device_impl.fp.DestroyImageView(device_impl.vk_device, res, nil)

    case VK_Deferred_Compute_Pipeline:
        device_impl.fp.DestroyPipeline(device_impl.vk_device, res.pipeline, nil)

    case vk.Pipeline:
        device_impl.fp.DestroyPipeline(device_impl.vk_device, res, nil)

    case vk.Sampler:
        device_impl.fp.DestroySampler(device_impl.vk_device, res, nil)

    case vk.Framebuffer:
        device_impl.fp.DestroyFramebuffer(device_impl.vk_device, res, nil)

    case vk.RenderPass:
        device_impl.fp.DestroyRenderPass(device_impl.vk_device, res, nil)

    case vk.DescriptorSetLayout:
        device_impl.fp.DestroyDescriptorSetLayout(device_impl.vk_device, res, nil)

    case vk.PipelineLayout:
        device_impl.fp.DestroyPipelineLayout(device_impl.vk_device, res, nil)

    case VK_Deferred_Shader_Module:
        device_impl.fp.DestroyShaderModule(device_impl.vk_device, res.module, nil)

    case VK_Deferred_Acceleration_Structure:
        // Guard the optional ray-tracing entry point before destroying the
        // acceleration structure, then release its internal backing buffers.
        if res.acceleration_structure != {} &&
           device_impl.fp.DestroyAccelerationStructureKHR != nil {
            device_impl.fp.DestroyAccelerationStructureKHR(
                device_impl.vk_device,
                res.acceleration_structure,
                nil,
            )
        }
        count := min(res.buffer_count, u32(len(res.buffers)))
        for i in 0 ..< count {
            vk_accel_buffer_destroy(device_impl, &res.buffers[i], loc)
        }

    case VK_Deferred_Internal_Buffer:
        // Standalone internal buffers own only their allocation.
        vk_accel_buffer_destroy(device_impl, &res.buffer, loc)
    }
}

/*
Destroys every deferred resource whose pinning submission has retired.

Scans release kinds in dependency order and stops at the first record that is
not ready yet, leaving it and everything behind it (including later release
kinds) for a later pass. That preserves FIFO order within a queue and the
cross-kind dependency order: a layout or render pass can never be destroyed
while a pipeline or framebuffer still waits ahead of it. Stale handles whose
slot was recycled resolve through the fast path without querying Vulkan.

Inputs:

- `self`: Deferred deletor to process.
- `submitter`: Submit context used to check submission readiness.
- `loc`: Caller location forwarded to readiness checks and destruction.
*/
@(optimization_mode = "favor_size")
@(private)
vk_deferred_process :: proc(
    self: ^VK_Deferred_Deletor,
    submitter: ^VK_Submit_Context,
    loc := #caller_location,
) #no_bounds_check {
    sync.guard(&self.mtx)

    // Submit ids already verified complete for each command-buffer slot during
    // this pass. Live submit ids start at 1, so zero means "not cached yet".
    ready_slots: [MAX_COMMAND_BUFFERS]u32

    for &queue in self.queues {
        read_index := 0
        for ; read_index < len(queue); read_index += 1 {
            pending := &queue[read_index]

            // Cheap path first: a stale handle (slot recycled onto a newer
            // submit id) or an empty handle resolves without touching Vulkan.
            ready := vk_submit_context_is_ready(
                submitter,
                pending.wait_on,
                fast_check_no_vulkan = true,
                loc = loc,
            )
            if !ready {
                idx := pending.wait_on.buffer_index
                if ready_slots[idx] != pending.wait_on.submit_id {
                    // Query the fence once per slot generation in this pass.
                    full_ready :=
                        vk_submit_context_is_ready(submitter, pending.wait_on, loc = loc)
                    if !full_ready {
                        // Keep this record and every record behind it, and stop
                        // before later release kinds that may depend on it.
                        break
                    }
                    ready_slots[idx] = pending.wait_on.submit_id
                }
            }

            // The record is ready; destroy the payload while the queue entry
            // still provides a stable pointer.
            vk_deferred_destroy_resource(self, pending, loc)
        }

        // Drop the destroyed prefix and slide any blocked tail to the front.
        if read_index > 0 {
            write_index := 0
            for i := read_index; i < len(queue); i += 1 {
                queue[write_index] = queue[i]
                write_index += 1
            }
            resize(&queue, write_index)
        }

        // A pending earlier kind may own resources referenced by later kinds,
        // so leave all later queues untouched until a later pass.
        if len(queue) > 0 {
            break
        }
    }
}

/*
Waits for every deferred record and destroys it during device teardown.

The queues run in dependency order, waiting on each record's pinning
submission before destroying it. An empty wait handle is already retired and
skips the wait, which also avoids issuing a device wait per pre-submission
record. The device teardown has already waited for all GPU work before calling
this, so the remaining waits only confirm explicit release-after pins.

Inputs:

- `self`: Deferred deletor whose queues are drained.
- `submitter`: Submit context used to wait on pinned submissions.
- `loc`: Caller location forwarded to waits and destruction.
*/
@(private)
vk_deferred_wait_and_process_all :: proc(
    self: ^VK_Deferred_Deletor,
    submitter: ^VK_Submit_Context,
    loc := #caller_location,
) {
    sync.guard(&self.mtx)

    // Drain kind by kind so dependency ordering still holds at teardown.
    for &queue in self.queues {
        for &pending in queue {
            // A zero handle has no submission to wait for.
            if pending.wait_on != {} {
                vk_submit_context_wait(submitter, pending.wait_on, loc = loc)
            }
            vk_deferred_destroy_resource(self, &pending, loc)
        }
        clear(&queue)
    }
}
