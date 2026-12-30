#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

import intr "base:intrinsics"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan presentation surfaces and swapchain management.

This file owns the Vulkan surface handle, its configuration, and the swapchain
images and synchronization objects built for that configuration. Acquire and
present are serialized by the surface mutex and coordinated with the device
submit context through pending acquire records, per-image signal semaphore
pools, and a short presented-submission history that enforces the requested
frame latency. Surface labels live on the surface itself so they survive
reconfiguration and are mirrored to the configured device while it is pinned.
*/

/*
Maximum number of swapchain images tracked per surface.

The per-image texture, acquire slot, touch and present pool arrays all use this
as their inline capacity.
*/
VK_MAX_SWAPCHAIN_IMAGES :: 16

/*
Number of rotate-through acquire slots kept per surface.

It matches `VK_MAX_SWAPCHAIN_IMAGES` so every swapchain image can have its own
acquire semaphore and last-submit record.
*/
VK_MAX_ACQUIRE_SLOTS    :: VK_MAX_SWAPCHAIN_IMAGES

/*
Maximum time an acquire waits for an image or the slot's previous submission.

Matches wgpu-core's one-second frame timeout so an occluded or stalled surface
reports `Timeout` instead of hanging the caller indefinitely.
*/
VK_SURFACE_ACQUIRE_TIMEOUT_NS :: 1_000_000_000

/*
One per-image acquire slot, rotated each frame.

`semaphore` is signaled by `vkAcquireNextImageKHR` and waited on by the first
submit that touches the image. Waiting for `submit_wait` before reusing the
slot proves the previous acquire retired, so no separate acquire fence is
needed outside Windows' pacing fence.
*/
VK_Acquire_Slot :: struct {
    // Binary semaphore signaled by acquire and waited on by the next submit.
    semaphore:   vk.Semaphore,
    // Submission whose completion proves this slot's last acquire retired.
    submit_wait: VK_Submit_Handle,
}

/*
Recoverable backend failure remembered after `surface_configure`.

When swapchain creation fails in a way the caller can fix by reconfiguring,
the surface keeps the failure and reports it from the next acquire without
touching the backend. Configuring again clears it.
*/
VK_Surface_Configure_Failure :: enum u8 {
    // No pending failure; acquire talks to the backend normally.
    None,
    // The surface or swapchain is out of date and needs configure again.
    Outdated,
    // The native surface was lost and must be recreated.
    Lost,
}

/*
Links `internal_head` in front of a caller-supplied `pNext` chain.

The internal structure's `pNext` is rewritten to point at `caller_chain`; the
caller's structures are left untouched. Returns whichever chain head is first,
or `caller_chain` when there is no internal chain.
*/
@(require_results)
vk_surface_chain_swapchain_pnext :: proc(
    internal_head: ^vk.BaseOutStructure,
    caller_chain: rawptr,
) -> rawptr {
    if internal_head != nil {
        internal_head.pNext = cast(^vk.BaseOutStructure)caller_chain
        return rawptr(internal_head)
    }
    return caller_chain
}

/*
Maps a `vkCreateSwapchainKHR` result onto a recoverable configure failure.

`SUBOPTIMAL_KHR`, `NOT_READY` and `ERROR_OUT_OF_DATE_KHR` mean the caller
should reconfigure, `ERROR_SURFACE_LOST_KHR` means the native surface is gone,
and everything else returns `.None` so it is handled as a hard failure.
*/
@(require_results)
vk_surface_configure_failure_for_result :: proc(
    result: vk.Result,
) -> VK_Surface_Configure_Failure {
    #partial switch result {
    case .SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR, .NOT_READY:
        return .Outdated
    case .ERROR_SURFACE_LOST_KHR:
        return .Lost
    }
    return .None
}

/*
Turns a stored configure failure into the public acquire status.

`.Outdated` and `.Lost` map to the matching
`Surface_Get_Current_Texture_Status`; `.None` falls back to `.Success`.
*/
@(require_results)
vk_surface_failed_configure_status :: proc(
    failure: VK_Surface_Configure_Failure,
) -> Surface_Get_Current_Texture_Status {
    #partial switch failure {
    case .Outdated:
        return .Outdated
    case .Lost:
        return .Lost
    }
    return .Success
}

/*
Vulkan surface payload inside a core `Surface`.

The `base` pointer links to the core surface header that owns the instance,
pinned device, configuration, label and reference count. The swapchain fields
below belong to Vulkan and are rebuilt when the surface is configured; the
mutex serializes acquire, present, configure, and teardown, while the condition
variable lets configure and unconfigure wait for an acquired frame to be
presented or abandoned.
*/
VK_Surface_Impl :: struct {
    // Core surface header: instance, pinned device, config, label, refcount.
    using base:           ^_Surface_Impl,
    // Public texture wrappers for the current swapchain images.
    swapchain_textures:   [dynamic; VK_MAX_SWAPCHAIN_IMAGES]Texture,
    // Acquire semaphores and retirement handles, one per swapchain image.
    acquire_slots:        [dynamic; VK_MAX_ACQUIRE_SLOTS]VK_Acquire_Slot,
    // Current swapchain, or a zero handle before configure/after retire.
    vk_swapchain:         vk.SwapchainKHR,
    // Native surface owned by this handle for its whole lifetime.
    vk_surface:           vk.SurfaceKHR,
    // Next acquire slot to use; advances only on a successful acquire.
    acquire_cursor:       u32,
    // Number of images in the current swapchain.
    num_swapchain_images: u32,
    // Last acquired image index, passed to present.
    current_image_index:  u32,
    // True when no frame is outstanding and acquire should call the backend.
    get_next_image:       bool,
    // Recoverable configure failure reported by the next acquire.
    failed_configure:     VK_Surface_Configure_Failure,
    // Windows DXGI pacing fence for acquire; zero on other platforms.
    acquire_fence:        vk.Fence,
    // Past presented submits, oldest first. Caps in-flight frames to latency;
    // cleared on swapchain teardown and freed on release.
    submit_history:       [dynamic]VK_Submit_Handle,
    // Per-image present signal pools. Grow with queued submits and are freed
    // on unconfigure/release after idle.
    present_pools:        [dynamic; VK_MAX_SWAPCHAIN_IMAGES]VK_Present_Pool,
    // Guards acquire/present/configure and label changes. Lock order: surface
    // -> submit, never reverse.
    mtx:                  sync.Mutex,
    // Signaled when a frame is presented or abandoned so teardown can proceed.
    frame_cond:           sync.Cond,
}

/*
Signal semaphores collected for one swapchain image.

Submits that touch the image append a pooled binary semaphore and bump
`count`. Present waits on `sems[0..count]` and resets the prefix to zero under
the submitter lock, so reuse is safe by host order and avoids signaling a
semaphore that is still pending. `sems` is grow-only until unconfigure/release
destroys it after the queue is idle.
*/
VK_Present_Pool :: struct {
    // Semaphores in creation order; entries below `count` wait at next present.
    sems:  [dynamic]vk.Semaphore,
    // Length of the signaled prefix waiting for the next present.
    count: u32,
}

/*
One acquired swapchain image whose acquire semaphore has not been waited on.

The first submit that touches `(surface, image)` consumes the entry and waits
on `sem` before using the image.
*/
VK_Pending_Acquire :: struct {
    // Surface that owns the acquired image.
    surface: Surface,
    // Swapchain image index acquired from the surface.
    image:   u32,
    // Acquire semaphore signaled for this image.
    sem:     vk.Semaphore,
}

/*
Pair identifying one swapchain image touched by a submission.

It is used to match pending acquires and to allocate the present signal
semaphore for the image without taking the surface lock.
*/
VK_Swapchain_Touch :: struct {
    // Surface that owns the swapchain image.
    surface: Surface,
    // Image index inside that surface's swapchain.
    image:   u32,
}

/*
Fixed-capacity list of swapchain touches for one submission.

The inline capacity matches the maximum number of swapchain images; callers
assert loudly if a submission ever touches more entries than fit.
*/
VK_Swapchain_Touch_List :: [dynamic; VK_MAX_SWAPCHAIN_IMAGES]VK_Swapchain_Touch

/*
Collects the swapchain images referenced by `buf`'s texture tracker.

Non-swapchain textures are skipped. The caller must not hold the surface lock;
`touches` may already contain entries, and new touches are appended after them.
Output is bounded by `VK_MAX_SWAPCHAIN_IMAGES`, and the final check asserts
loudly if a fixed-capacity append dropped an entry.

Inputs:

- `buf`: Recorded command buffer whose tracked textures are scanned.
- `touches`: List to append `(surface, image)` pairs to.
- `loc`: Caller location used for texture lookup failures and the overflow
  assertion.
*/
vk_surface_scan_swapchain_touches :: proc(
    buf: ^VK_Command_Buffer_Impl,
    touches: ^VK_Swapchain_Touch_List,
    loc := #caller_location,
) {
    // Walk the tracker's member set once; textures are unique per slot.
    md := &buf.tracker.textures.metadata
    it: Metadata_Index_Iterator(Tracked_Texture)
    metadata_index_iterator_init(&it, md)
    base := len(touches)
    found := 0
    index: Tracker_Index
    for metadata_index_iterator_next(&it, &index) {
        // Empty metadata entries cannot name a live texture.
        texture := resource_metadata_get(md, index).texture
        if texture == {} {
            continue
        }
        // Only swapchain images need acquire/present semaphore coordination.
        texture_impl := vk_texture_get_impl(texture, loc)
        if !texture_impl.is_swapchain {
            continue
        }
        found += 1
        append(touches, {
            surface = texture_impl.surface,
            image   = texture_impl.swapchain_index,
        })
    }
    // Fixed-capacity appends drop silently past capacity, so verify the count.
    ensure(found == len(touches) - base, loc = loc)
}

/*
Records that `(surface, image)` has a signaled acquire semaphore waiting for a
submit.

The surface lock is expected to be held; this takes the submit context lock,
which ranks below the surface lock.
*/
vk_surface_arm_acquire :: proc(
    submitter: ^VK_Submit_Context,
    surface: Surface,
    image: u32,
    sem: vk.Semaphore,
    loc := #caller_location,
) {
    // The first submit touching this image will take and wait on `sem`.
    sync.guard(&submitter.mtx)
    append(&submitter.pending_acquires, VK_Pending_Acquire {
        surface = surface,
        image   = image,
        sem     = sem,
    })
}

/*
Removes and returns the pending acquire semaphore for `touch`, if one exists.

The caller must hold `submitter.mtx`. Matching is by surface and image index;
entries are kept in acquisition order and the first match wins. Returns a zero
semaphore and `false` when no submit is waiting for that image.
*/
vk_surface_take_pending_locked :: proc(
    submitter: ^VK_Submit_Context,
    touch: VK_Swapchain_Touch,
    loc := #caller_location,
) -> (
    sem: vk.Semaphore,
    ok: bool,
) {
    // Linear scan; the list only holds acquires not yet consumed by a submit.
    for i in 0 ..< len(submitter.pending_acquires) {
        entry := &submitter.pending_acquires[i]
        if entry.surface == touch.surface && entry.image == touch.image {
            sem = entry.sem
            ordered_remove(&submitter.pending_acquires, i)
            return sem, true
        }
    }
    return {}, false
}

/*
Returns the next pooled signal semaphore for `(surface, image)`.

The caller must hold `submitter.mtx`. The pool grows on demand up to
`VK_MAX_SWAPCHAIN_IMAGES`, reuses semaphores already created for the image, and
returns them in FIFO order through `pool.count`. Semaphores are allocated with
the surface allocator so frees on other threads still match.
*/
vk_surface_present_pool_alloc_locked :: proc(
    surface: Surface,
    image: u32,
    fp: ^VK_Device_VTable,
    loc := #caller_location,
) -> vk.Semaphore {
    impl := vk_surface_get_impl(surface, loc)
    ensure(image < VK_MAX_SWAPCHAIN_IMAGES, loc = loc)
    // Grow-only; semaphores are freed when the surface unconfigures.
    for u32(len(impl.present_pools)) <= image {
        append(&impl.present_pools, VK_Present_Pool{})
    }
    pool := &impl.present_pools[image]
    // Submit can run on any thread; keep pooled semaphores on the surface
    // allocator so destroy frees them with the matching allocator.
    pool.sems.allocator = impl.allocator
    sem: vk.Semaphore
    if pool.count < u32(len(pool.sems)) {
        sem = pool.sems[pool.count]
    } else {
        sem = vk_utils_create_semaphore(fp, "Semaphore: swapchain-present", loc)
        append(&pool.sems, sem)
    }
    pool.count += 1
    return sem
}

/*
Reports whether `image` already has queued present signal semaphores.

Takes the shared submitter lock and only reads the pool count, so the answer is
a hint: callers that act on it hold the surface lock and then present under the
submitter lock.
*/
@(require_results)
vk_surface_present_pool_has_signals :: proc(
    impl: ^VK_Surface_Impl,
    submitter: ^VK_Submit_Context,
    image: u32,
) -> bool {
    // The pool array stays put after creation; only count changes under lock.
    sync.shared_guard(&submitter.mtx)
    return image < u32(len(impl.present_pools)) && impl.present_pools[image].count > 0
}

/*
Presents `image` with every queued signal semaphore in its pool.

Runs under the submitter lock and keeps the wait list aliased to the pool
prefix until `vkQueuePresentKHR` returns, then resets the prefix so those
semaphores can be reused. Rejected presents still execute their semaphore
waits, so only allocation failures keep the prefix signaled. Returns the Vulkan
result and the last submitted handle for latency tracking.

Inputs:

- `impl`: Surface whose present pool is read and reset.
- `submitter`: Queue context whose lock guards the pools.
- `image`: Swapchain image index being presented.
- `present_info`: Present call filled with this image's wait semaphores.
- `loc`: Caller location forwarded to device lookup and assertions.

Returns:

- `result`: Vulkan result from `vkQueuePresentKHR`.
- `last_submit`: Last submission handle recorded before presenting.
*/
@(require_results)
vk_surface_present_pool_queue_present :: proc(
    impl: ^VK_Surface_Impl,
    submitter: ^VK_Submit_Context,
    image: u32,
    present_info: ^vk.PresentInfoKHR,
    loc := #caller_location,
) -> (
    result: vk.Result,
    last_submit: VK_Submit_Handle,
) {
    device_impl := vk_device_get_impl(submitter.device, loc)
    // Serializes host present order with queue submits updating the pools.
    sync.guard(&submitter.mtx)
    ensure(image < u32(len(impl.present_pools)), loc = loc)
    pool := &impl.present_pools[image]
    ensure(pool.count > 0, "present image has no queued signal semaphore", loc)

    // Safe to alias: lock held across present, count reset after.
    present_info.waitSemaphoreCount = u32(pool.count)
    present_info.pWaitSemaphores = raw_data(pool.sems[:pool.count])
    result = device_impl.fp.QueuePresentKHR(submitter.queue, present_info)

    last_submit = submitter.last_submit_handle

    // Rejected presents (OUT_OF_DATE, SURFACE_LOST, ...) are still enqueued,
    // so their semaphore waits execute and consume the prefix. Presenting it
    // again would violate VUID-vkQueuePresentKHR-pWaitSemaphores-03268. Only
    // allocation failures leave the waits unexecuted and the prefix signaled.
    if result != .ERROR_OUT_OF_HOST_MEMORY && result != .ERROR_OUT_OF_DEVICE_MEMORY {
        pool.count = 0
    }
    return
}

/*
Drops all pending acquires belonging to `impl` from `submitter`.

The surface lock may be held; this takes the submitter lock in the allowed
order. Used when a swapchain is torn down so stale semaphores are not waited on
by later submissions.
*/
vk_surface_purge_pending :: proc(
    submitter: ^VK_Submit_Context,
    impl: ^VK_Surface_Impl,
    loc := #caller_location,
) {
    // Public handle is the impl pointer.
    surface := Surface(rawptr(impl))
    sync.guard(&submitter.mtx)
    // Walk backwards so removing an entry cannot skip the next one.
    for i := len(submitter.pending_acquires) - 1; i >= 0; i -= 1 {
        if submitter.pending_acquires[i].surface == surface {
            ordered_remove(&submitter.pending_acquires, i)
        }
    }
}

/*
Destroys every pooled present semaphore and clears the image pools.

The caller holds the surface lock and must have made the queue idle; this takes
the submitter lock before touching the pools. The pool array itself stays
allocated so reconfigure can grow semaphore lists again.
*/
vk_surface_present_pools_destroy :: proc(
    impl: ^VK_Surface_Impl,
    device_impl: ^VK_Device_Impl,
    loc := #caller_location,
) {
    submitter := &device_impl.submitter
    // A submit thread could still be pushing or reading these pools.
    sync.guard(&submitter.mtx)
    for &pool in impl.present_pools {
        // Queue is idle, so every pooled semaphore can be destroyed now.
        for sem in pool.sems {
            device_impl.fp.DestroySemaphore(device_impl.vk_device, sem, nil)
        }
        delete(pool.sems)
        pool.sems = nil
        pool.count = 0
    }
}

/*
Returns the acquire slot index for the frame that is currently acquired.

The acquire path advances `acquire_cursor` before the slot is retired, so the
in-use slot is the one immediately behind the cursor modulo the slot count.
*/
vk_surface_acquired_slot :: #force_inline proc "contextless" (
    impl: ^VK_Surface_Impl,
) -> u32 #no_bounds_check {
    return (impl.acquire_cursor + u32(len(impl.acquire_slots)) - 1) % u32(len(impl.acquire_slots))
}

/*
Returns the Vulkan payload behind a core `Surface` handle.

Panics when `surface` is nil or has no Vulkan payload so handle mix-ups are
caught before they become Vulkan calls.
*/
@(require_results)
vk_surface_get_impl :: #force_inline proc "contextless" (
    surface: Surface,
    loc := #caller_location,
) -> ^VK_Surface_Impl {
    core := _surface_get_internal_impl(surface, loc)
    backend := core.backends[.Vulkan]
    native := backend.native
    assert_contextless(native != nil, "invalid Vulkan surface", loc)
    return cast(^VK_Surface_Impl)native
}

/*
Checks that surface view formats only change the format's sRGB-ness.

A view format is allowed when it equals the configured format or shares its
non-sRGB base format, matching the WebGPU surface view-format contract.
*/
@(require_results)
vk_surface_view_formats_valid :: proc(
    format: Texture_Format,
    view_formats: []Texture_Format,
) -> bool {
    // Every allowed view format must share the base format.
    base := texture_format_remove_srgb_suffix(format)
    for view_format in view_formats {
        if view_format != format && texture_format_remove_srgb_suffix(view_format) != base {
            return false
        }
    }
    return true
}

/*
Returns the surface's stored configuration and whether it is configured.

A surface is configured when it has a live swapchain or a remembered
recoverable configure failure; an unconfigured surface returns a zero
configuration and `false`. The returned `view_formats` slice is owned by the
surface and stays valid until the next configure or unconfigure.
*/
@(require_results)
vk_surface_get_configuration :: proc(
    surface: Surface,
    loc := #caller_location,
) -> (
    Surface_Configuration,
    bool,
) {
    impl := vk_surface_get_impl(surface, loc)
    // A recoverable failure still leaves an accepted configuration stored.
    if impl.vk_swapchain == {} && impl.failed_configure == .None {
        return {}, false
    }
    return impl.config, true
}

/*
Configures the surface swapchain for `config.device`.

The device must belong to the surface's instance, `config.usage` must include
`Render_Attachment`, and the extent, format, color space, present mode, alpha
mode, and view formats are checked against the surface capabilities before
anything is committed. `Auto_Vsync` and `Auto_No_Vsync` resolve to the best
supported present mode, and `Auto` alpha picks opaque when available.

When a swapchain already exists the new one is created before the old one is
destroyed. Zero width or height, or a zero resolved extent, leaves the current
swapchain untouched so the next acquire can report `Outdated`. Recoverable
swapchain creation failures (`Outdated`/`Lost`) are stored and reported by the
next acquire until the surface is configured again; other failures report an
error and unconfigure the surface. The first configuration that reaches the
backend pins `config.device` and mirrors the surface label onto it.

Inputs:

- `surface`: Surface to configure.
- `config`: Desired size, format, usage, present/alpha mode, and latency.
- `backend_options`: Vulkan swapchain create flags and an optional caller-owned
  `pNext` chain, borrowed only for this call.
- `loc`: Caller location for validation errors and raw Vulkan checks.
*/
vk_surface_configure :: proc(
    surface: Surface,
    config: Surface_Configuration,
    backend_options := Surface_Backend_Options{},
    loc := #caller_location,
) {
    assert(config.device != nil, "Invalid device", loc)
    // Zero size means minimized: keep the old swapchain, report Outdated next acquire.
    if config.width == 0 || config.height == 0 {
        return
    }

    impl := vk_surface_get_impl(surface, loc)
    sync.guard(&impl.mtx)
    device_impl := vk_device_get_impl(config.device, loc)
    // Surface and device must belong to the same Vulkan instance.
    if device_impl.instance != impl.instance {
        gpu_report_validation_error(
            config.device,
            "surface device belongs to another instance",
            loc,
        )
        return
    }
    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Query what the platform surface can actually do before validating
    // against the caller's request.
    surface_capabilities: vk.SurfaceCapabilitiesKHR
    vk_check(
        vk.GetPhysicalDeviceSurfaceCapabilitiesKHR(
            adapter_impl.vk_physical_device,
            impl.vk_surface,
            &surface_capabilities,
        ),
    )

    caps := vk_surface_fill_capabilities(
        surface,
        device_impl.adapter,
        surface_capabilities,
        ta,
        loc,
    )

    limits := _device_get_internal_impl(config.device, loc).limits
    if config.width > limits.max_texture_dimension_2d ||
       config.height > limits.max_texture_dimension_2d {
        gpu_report_validation_error(
            config.device,
            "surface extent exceeds max_texture_dimension_2d",
            loc,
        )
        return
    }

    // Find the format's capability entry once so color-space validation can
    // reuse it.
    format_supported := false
    format_caps: Surface_Format_Capabilities
    for candidate in caps.format_capabilities {
        if candidate.format == config.format {
            format_caps = candidate
            format_supported = true
            break
        }
    }
    if !format_supported {
        gpu_report_validation_error(
            config.device,
            "surface does not support the configured format",
            loc,
        )
        return
    }
    if config.color_space not_in format_caps.color_spaces {
        gpu_report_validation_error(
            config.device,
            "surface format does not support the configured color space",
            loc,
        )
        return
    }
    if .Render_Attachment not_in config.usage {
        gpu_report_validation_error(
            config.device,
            "surface usage must include Render_Attachment",
            loc,
        )
        return
    }
    if caps.usages & config.usage != config.usage {
        gpu_report_validation_error(
            config.device,
            "surface does not support the configured texture usage",
            loc,
        )
        return
    }

    // Image count is latency + 1, clamped to the surface range and to the
    // number of per-image slots this backend tracks.
    if surface_capabilities.minImageCount > VK_MAX_SWAPCHAIN_IMAGES {
        gpu_report_validation_error(
            config.device,
            "surface requires more swapchain images than supported",
            loc,
        )
        return
    }
    image_count := max(
        intr.saturating_add(config.desired_maximum_frame_latency, 1),
        surface_capabilities.minImageCount,
    )

    // Zero means the surface has no maximum image count.
    if surface_capabilities.maxImageCount > 0 {
        image_count = min(image_count, surface_capabilities.maxImageCount)
    }
    image_count = min(image_count, VK_MAX_SWAPCHAIN_IMAGES)

    find_extent :: proc(
        capabilities: vk.SurfaceCapabilitiesKHR,
        desired_width, desired_height: u32,
    ) -> vk.Extent2D {
        // A concrete current extent is platform-forced and wins over the
        // requested size.
        if capabilities.currentExtent.width != max(u32) {
            return capabilities.currentExtent
        }

        actual_extent: vk.Extent2D = {desired_width, desired_height}

        // Otherwise clamp the requested size to the surface's extent range.
        actual_extent.width = clamp(
            actual_extent.width,
            capabilities.minImageExtent.width,
            capabilities.maxImageExtent.width,
        )
        actual_extent.height = clamp(
            actual_extent.height,
            capabilities.minImageExtent.height,
            capabilities.maxImageExtent.height,
        )

        return actual_extent
    }

    image_format := vk_conv_to_format(adapter_impl.caps, config.format)
    image_color_space := vk_conv_to_color_space(config.color_space)
    image_extent := find_extent(surface_capabilities, config.width, config.height)
    // Zero extent can't back a swapchain; keep old, report Outdated.
    if image_extent.width == 0 || image_extent.height == 0 {
        return
    }
    // Platform may force extent (Wayland/HiDPI); store actual size once the
    // configuration is accepted.
    resolved_config := config
    resolved_config.width = image_extent.width
    resolved_config.height = image_extent.height
    image_usage := vk_conv_to_image_usage_flags(config.usage, config.format)

    // Resolve automatic present modes against what the surface reports.
    present_mode := config.present_mode
    #partial switch present_mode {
    case .Auto_Vsync:
        if slice.contains(caps.present_modes, Present_Mode.Fifo_Relaxed) {
            present_mode = .Fifo_Relaxed
        } else if slice.contains(caps.present_modes, Present_Mode.Fifo) {
            present_mode = .Fifo
        } else {
            gpu_report_validation_error(
                config.device,
                "surface supports no vsync present mode",
                loc,
            )
            return
        }
    case .Auto_No_Vsync:
        // Prefer tearing, then mailbox, and fall back to fifo.
        fallback: [3]Present_Mode = {.Immediate, .Mailbox, .Fifo}
        resolved := false
        for mode in fallback {
            if slice.contains(caps.present_modes, mode) {
                present_mode = mode
                resolved = true
                break
            }
        }
        if !resolved {
            gpu_report_validation_error(
                config.device,
                "surface supports no immediate present mode",
                loc,
            )
            return
        }
    case:
        if !slice.contains(caps.present_modes, present_mode) {
            gpu_report_validation_error(
                config.device,
                "surface does not support the configured present mode",
                loc,
            )
            return
        }
    }
    resolved_config.present_mode = present_mode

    // Resolve auto alpha: opaque when available, otherwise inherit.
    alpha_mode := config.alpha_mode
    if alpha_mode == .Auto {
        if slice.contains(caps.alpha_modes, Composite_Alpha_Mode.Opaque) {
            alpha_mode = .Opaque
        } else if slice.contains(caps.alpha_modes, Composite_Alpha_Mode.Inherit) {
            alpha_mode = .Inherit
        } else {
            gpu_report_validation_error(
                config.device,
                "surface supports neither opaque nor inherit alpha",
                loc,
            )
            return
        }
    } else if !slice.contains(caps.alpha_modes, alpha_mode) {
        gpu_report_validation_error(
            config.device,
            "surface does not support the configured alpha mode",
            loc,
        )
        return
    }
    resolved_config.alpha_mode = alpha_mode

    composite_alpha := vk_conv_to_composite_alpha_flags(alpha_mode)
    vk_present_mode := vk_conv_to_present_mode(present_mode)

    // View formats beyond the configured format need a mutable-format
    // swapchain and a format list containing every view format once.
    flags := vk_conv_to_swapchain_create_flags(backend_options.vulkan.swapchain_create_flags)
    format_list_info: vk.ImageFormatListCreateInfo
    view_formats: [dynamic]vk.Format
    view_formats.allocator = ta
    has_view_formats := false
    if len(config.view_formats) > 0 {
        if !vk_surface_view_formats_valid(config.format, config.view_formats) {
            gpu_report_validation_error(
                config.device,
                "surface view format differs from the configured format beyond sRGB",
                loc,
            )
            return
        }
        // Repeating only the base format needs no mutable-format swapchain.
        for view_format in config.view_formats {
            if view_format != config.format {
                has_view_formats = true
                break
            }
        }
    }

    if has_view_formats {
        // Mutable format needs both the format-list feature and the swapchain
        // extension on the adapter.
        if !adapter_impl.caps.image_format_list ||
           !vk_has_extension(
                   adapter_impl.vk_properties.extensions,
                   vk.KHR_SWAPCHAIN_MUTABLE_FORMAT_EXTENSION_NAME,
               ) {
            gpu_report_validation_error(
                config.device,
                "surface view formats require [VK_KHR_swapchain_mutable_format]",
                loc,
            )
            return
        }
        flags |= {.MUTABLE_FORMAT}
        append(&view_formats, image_format)
        for view_format in config.view_formats {
            vk_view_format := vk_conv_to_format(adapter_impl.caps, view_format)
            if !slice.contains(view_formats[:], vk_view_format) {
                append(&view_formats, vk_view_format)
            }
        }
        format_list_info = vk.ImageFormatListCreateInfo {
            sType           = .IMAGE_FORMAT_LIST_CREATE_INFO,
            viewFormatCount = u32(len(view_formats)),
            pViewFormats    = raw_data(view_formats),
        }
    }

    internal_pnext: ^vk.BaseOutStructure
    if has_view_formats {
        internal_pnext = cast(^vk.BaseOutStructure)&format_list_info
    }

    info := vk.SwapchainCreateInfoKHR {
        sType                 = .SWAPCHAIN_CREATE_INFO_KHR,
        pNext                 = vk_surface_chain_swapchain_pnext(
            internal_pnext,
            backend_options.vulkan.swapchain_create_chain,
        ),
        flags                 = flags,
        surface               = impl.vk_surface,
        minImageCount         = image_count,
        imageFormat           = image_format,
        imageColorSpace       = image_color_space,
        imageExtent           = image_extent,
        imageArrayLayers      = 1,
        imageUsage            = image_usage,
        imageSharingMode      = .EXCLUSIVE,
        queueFamilyIndexCount = 0,
        pQueueFamilyIndices   = nil,
        preTransform          = surface_capabilities.currentTransform,
        compositeAlpha        = composite_alpha,
        presentMode           = vk_present_mode,
        clipped               = true,
        oldSwapchain          = {}, // assigned below
    }

    // Past this point the configuration is accepted. Wait for the old frame to
    // present, or abandon it when no presenter shows up, before replacing the
    // swapchain.
    if !vk_surface_wait_for_present_timeout_locked(impl) {
        vk_surface_abandon_frame_locked(impl, loc)
    }

    // The stored configuration owns a copy of the view-format list so callers
    // may release theirs after configure returns.
    stored_config := resolved_config
    if len(config.view_formats) > 0 {
        owned_view_formats := make([]Texture_Format, len(config.view_formats), impl.allocator)
        copy(owned_view_formats, config.view_formats)
        stored_config.view_formats = owned_view_formats
    } else {
        stored_config.view_formats = nil
    }

    // Create-before-destroy: new swapchain first, teardown after. The device is
    // pinned once a configuration reaches the backend, including recoverable
    // failures, so the stored configuration stays valid until reconfigure.
    if impl.device != {} {
        assert(impl.device == config.device, "surface reconfigure with different device", loc)
    } else {
        // The first configuration pins the device; mirror a label supplied at
        // surface creation or before configuration into the device label store.
        impl.device = config.device
        vk_device_add_ref(impl.device)
        vk_surface_apply_label_locked(impl, impl.label, loc)
    }
    old_swapchain := impl.vk_swapchain
    info.oldSwapchain = old_swapchain
    if impl.config.view_formats != nil {
        delete(impl.config.view_formats, impl.allocator)
    }
    impl.config = stored_config

    // Old wrappers stay alive across Create.
    new_swapchain: vk.SwapchainKHR
    create_result := vk.CreateSwapchainKHR(device_impl.vk_device, &info, nil, &new_swapchain)
    if create_result == .SUBOPTIMAL_KHR {
        // Some drivers (notably NVIDIA on Wayland) return SUBOPTIMAL_KHR
        // without creating a swapchain. The old swapchain is retired either
        // way, so destroy it and retry once without it.
        if old_swapchain != {} {
            vk_surface_retire_swapchain_locked(impl, device_impl, loc)
            old_swapchain = {}
            info.oldSwapchain = {}
        }
        create_result = vk.CreateSwapchainKHR(device_impl.vk_device, &info, nil, &new_swapchain)
    }

    if create_result != .SUCCESS {
        failure := vk_surface_configure_failure_for_result(create_result)
        if failure != .None {
            // The configuration was accepted, but the backend could not create
            // the swapchain this time. Report it as Outdated/Lost on acquire
            // instead of raising a validation error, so the caller can
            // reconfigure later.
            if old_swapchain != {} {
                vk_surface_retire_swapchain_locked(impl, device_impl, loc)
            }
            impl.failed_configure = failure
            impl.get_next_image = true
            return
        }

        if create_result == .ERROR_DEVICE_LOST {
            vk_device_note_lost(config.device, .Unknown, "vkCreateSwapchainKHR: device lost", loc)
        } else {
            _ = vk_try(config.device, create_result, "vkCreateSwapchainKHR", loc)
        }
        if old_swapchain != {} {
            vk_surface_retire_swapchain_locked(impl, device_impl, loc)
        }
        vk_surface_unconfigure_locked(impl, loc)
        return
    }

    impl.failed_configure = .None
    if old_swapchain != {} {
        impl.vk_swapchain = new_swapchain
        info.oldSwapchain = {}
        // Flush queued writes, retire old-image work and destroy old wrappers.
        // Present semaphores survive: host order keeps reuse valid across
        // swapchains.
        vk_swapchain_destroy_resources(impl, loc)
        device_impl.fp.DestroySwapchainKHR(device_impl.vk_device, old_swapchain, nil)
    } else {
        impl.vk_swapchain = new_swapchain
    }

    get_images :: proc(
        device: vk.Device,
        swapchain: vk.SwapchainKHR,
        allocator: runtime.Allocator,
    ) -> (
        images: []vk.Image,
    ) {
        // Clamped to what we can represent.
        image_count: u32 = 0
        vk_check(vk.GetSwapchainImagesKHR(device, swapchain, &image_count, nil))
        image_count = min(image_count, VK_MAX_SWAPCHAIN_IMAGES)

        images = make([]vk.Image, image_count, allocator)

        vk_check(vk.GetSwapchainImagesKHR(device, swapchain, &image_count, raw_data(images)))

        return
    }

    // Swapchain images and per-image wrappers.
    swapchain_images := get_images(device_impl.vk_device, impl.vk_swapchain, ta)
    impl.num_swapchain_images = u32(len(swapchain_images))
    ensure(impl.num_swapchain_images > 0, loc = loc)

    for vk_image, image_index in swapchain_images {
        texture_impl, texture_handle := add_impl(&device_impl.textures, VK_Texture_Impl {
            usage              = config.usage,
            dimension          = .D2,
            size               = {image_extent.width, image_extent.height, 1},
            format             = config.format,
            mip_level_count    = 1,
            sample_count       = 1,
            vk_extent          = {image_extent.width, image_extent.height, 1},
            device             = config.device,
            surface            = surface,
            vk_image           = vk_image,
            vk_usage_flags     = image_usage,
            vk_type            = .D2,
            vk_image_format    = image_format,
            vk_samples         = {._1},
            num_levels         = 1,
            num_layers         = 1,
            is_owning_vk_image = true,
            is_swapchain       = true,
            swapchain_index    = u32(image_index),
            public_usage       = config.usage,
        })

        texture := new_handle(Texture, config.device, texture_handle)

        texture_impl.tracker_index = shared_tracker_index_allocator_alloc(
            &device_impl.tracker_indices.textures,
        )
        texture_impl.full_range = Texture_Selector {
            mip_start   = 0,
            mip_count   = 1,
            layer_start = 0,
            layer_count = 1,
        }
        texture_init_tracker_init(&texture_impl.init, device_impl.allocator, 1, 1, 1)

        {
            sync.guard(&device_impl.trackers_mtx)
            device_texture_tracker_insert_single(
                &device_impl.trackers.textures,
                vk_tracked_texture(texture, texture_impl),
                {.Uninitialized},
            )
        }

        append(&impl.swapchain_textures, texture)
    }

    // One slot per image; more would let the CPU run ahead and miss vsync.
    num_acquire_slots := min(impl.num_swapchain_images, VK_MAX_ACQUIRE_SLOTS)
    for _ in 0 ..< num_acquire_slots {
        append(&impl.acquire_slots, VK_Acquire_Slot {
            semaphore = vk_utils_create_semaphore(
                &device_impl.fp,
                "Semaphore: swapchain-acquire",
                loc,
            ),
        })
    }

    // Windows-only acquire fence for DXGI pacing.
    when ODIN_OS == .Windows {
        impl.acquire_fence = vk_utils_create_fence(
            &device_impl.fp,
            "Fence: swapchain-acquire",
            loc = loc,
        )
    }

    impl.acquire_cursor = 0
    impl.get_next_image = true
}

/*
Queries the surface capabilities for `adapter`.

Returns empty slices when `adapter` is invalid, belongs to another instance, or
the surface capability query fails. The returned slices are allocated with
`allocator`; free them with `vk_surface_capabilities_free_members`.
*/
vk_surface_get_capabilities :: proc(
    surface: Surface,
    adapter: Adapter,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    caps: Surface_Capabilities,
) {
    impl := vk_surface_get_impl(surface, loc)
    // An adapter from another instance cannot query this surface.
    if adapter == {} {
        return
    }
    adapter_impl := vk_adapter_get_impl(adapter, loc)
    if adapter_impl.instance != impl.instance {
        return
    }

    // A failed capability query leaves the surface unusable for now; report
    // empty capabilities rather than raising.
    surface_caps: vk.SurfaceCapabilitiesKHR
    if vk.GetPhysicalDeviceSurfaceCapabilitiesKHR(
           adapter_impl.vk_physical_device,
           impl.vk_surface,
           &surface_caps,
       ) !=
       .SUCCESS {
        return
    }

    return vk_surface_fill_capabilities(surface, adapter, surface_caps, allocator, loc)
}

/*
Fills a `Surface_Capabilities` value from one surface capability query.

Formats are deduplicated and sRGB formats sort first. `formats` lists only
formats that accept the default sRGB color space, while `format_capabilities`
carries every supported format with its non-empty color-space set. Present and
alpha modes are deduplicated in driver order, and all returned slices are
allocated with `allocator`.
*/
vk_surface_fill_capabilities :: proc(
    surface: Surface,
    adapter: Adapter,
    surface_caps: vk.SurfaceCapabilitiesKHR,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    caps: Surface_Capabilities,
) {
    impl := vk_surface_get_impl(surface, loc)
    adapter_impl := vk_adapter_get_impl(adapter, loc)

    // Temp allocator for raw query buffers and intermediate lists.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == ta)

    physical_device := adapter_impl.vk_physical_device

    // Supported format/color-space pairs: query the count, then fill.
    format_count: u32
    res := vk.GetPhysicalDeviceSurfaceFormatsKHR(
        physical_device,
        impl.vk_surface,
        &format_count,
        nil,
    )
    if res != .SUCCESS || format_count == 0 {
        return
    }

    vk_formats := make([]vk.SurfaceFormatKHR, format_count, ta)
    res = vk.GetPhysicalDeviceSurfaceFormatsKHR(
        physical_device,
        impl.vk_surface,
        &format_count,
        raw_data(vk_formats),
    )
    if res != .SUCCESS {
        return
    }

    // Supported present modes: query the count, then fill.
    present_mode_count: u32
    res = vk.GetPhysicalDeviceSurfacePresentModesKHR(
        physical_device,
        impl.vk_surface,
        &present_mode_count,
        nil,
    )
    if res != .SUCCESS || present_mode_count == 0 {
        return
    }

    vk_present_modes := make([]vk.PresentModeKHR, present_mode_count, ta)
    res = vk.GetPhysicalDeviceSurfacePresentModesKHR(
        physical_device,
        impl.vk_surface,
        &present_mode_count,
        raw_data(vk_present_modes),
    )
    if res != .SUCCESS {
        return
    }

    // Known formats, each kept once in the driver's first-seen order. The
    // driver returns one entry per format and color space pair.
    unique_formats := make([dynamic]Texture_Format, 0, format_count, ta)

    for vk_format in vk_formats {
        format := vk_conv_from_format(vk_format.format)
        if format == .Undefined || slice.contains(unique_formats[:], format) {
            continue
        }
        append(&unique_formats, format)
    }

    // sRGB formats first.
    slice.sort_by(unique_formats[:], proc(a, b: Texture_Format) -> bool {
        a_srgb := texture_format_is_srgb(a)
        b_srgb := texture_format_is_srgb(b)
        if a_srgb != b_srgb {
            return a_srgb
        }
        return false
    })

    // Formats and color spaces. `format_list` holds the formats that work with
    // the default sRGB color space; the capability list keeps every format
    // with at least one supported color space.
    capability_list :=
        make([dynamic]Surface_Format_Capabilities, 0, len(unique_formats), ta)
    format_list := make([dynamic]Texture_Format, 0, len(unique_formats), ta)

    for format in unique_formats {
        color_spaces: Surface_Color_Spaces

        for vk_format in vk_formats {
            if vk_conv_from_format(vk_format.format) != format {
                continue
            }
            if color_space, ok := vk_conv_from_color_space(vk_format.colorSpace); ok {
                color_spaces += {color_space}
            }
        }

        // Skip formats whose only reported color spaces are not exposed yet.
        if color_spaces == {} {
            continue
        }

        append(&capability_list, Surface_Format_Capabilities {
            format       = format,
            color_spaces = color_spaces,
        })
        if .Srgb in color_spaces {
            append(&format_list, format)
        }
    }

    // Present modes, deduplicated in first-seen order.
    present_mode_list := make([dynamic]Present_Mode, 0, present_mode_count, ta)

    for vk_present_mode in vk_present_modes {
        mode := vk_conv_from_present_mode(vk_present_mode)
        if !slice.contains(present_mode_list[:], mode) {
            append(&present_mode_list, mode)
        }
    }

    // Alpha modes, preserving the driver's supportedCompositeAlpha bits.
    alpha_mode_list := make([dynamic]Composite_Alpha_Mode, 0, 4, ta)

    if .OPAQUE in surface_caps.supportedCompositeAlpha {
        append(&alpha_mode_list, Composite_Alpha_Mode.Opaque)
    }
    if .PRE_MULTIPLIED in surface_caps.supportedCompositeAlpha {
        append(&alpha_mode_list, Composite_Alpha_Mode.Premultiplied)
    }
    if .POST_MULTIPLIED in surface_caps.supportedCompositeAlpha {
        append(&alpha_mode_list, Composite_Alpha_Mode.Unpremultiplied)
    }
    if .INHERIT in surface_caps.supportedCompositeAlpha {
        append(&alpha_mode_list, Composite_Alpha_Mode.Inherit)
    }

    // Usage flags.
    caps.usages = vk_conv_from_image_usage_flags(surface_caps.supportedUsageFlags)

    // Hand the caller exact-sized slices owned by their allocator.
    caps.formats = make([]Texture_Format, len(format_list), allocator)
    copy(caps.formats, format_list[:])
    caps.format_capabilities =
        make([]Surface_Format_Capabilities, len(capability_list), allocator)
    copy(caps.format_capabilities, capability_list[:])
    caps.present_modes = make([]Present_Mode, len(present_mode_list), allocator)
    copy(caps.present_modes, present_mode_list[:])
    caps.alpha_modes = make([]Composite_Alpha_Mode, len(alpha_mode_list), allocator)
    copy(caps.alpha_modes, alpha_mode_list[:])

    return
}

/*
Waits for old presented submissions so in-flight work stays within the
configured frame latency.

The caller holds `impl.mtx`. Completed submissions are dropped from
`submit_history` first, then the oldest remaining submissions are waited on
until at most `desired_maximum_frame_latency` (floored at one) remain. This
bounds latency for mailbox-style present modes that never block on their own.
*/
vk_surface_throttle_latency_locked :: proc(
    impl: ^VK_Surface_Impl,
    device_impl: ^VK_Device_Impl,
    loc := #caller_location,
) {
    latency := impl.config.desired_maximum_frame_latency
    // Floor latency at 1; 0 would serialize every frame.
    latency = max(latency, 1)
    // Drop retired submits, then wait while over latency.
    for len(impl.submit_history) > 0 {
        if !vk_submit_context_is_ready(&device_impl.submitter, impl.submit_history[0], loc = loc) {
            break
        }
        ordered_remove(&impl.submit_history, 0)
    }
    // Wait while more than `latency` are outstanding.
    for u32(len(impl.submit_history)) > latency {
        vk_submit_context_wait(&device_impl.submitter, impl.submit_history[0], loc)
        ordered_remove(&impl.submit_history, 0)
    }
}

/*
Acquires the surface texture for the next frame.

If a frame is already acquired, returns the same texture again so repeated
mid-frame calls are safe. Otherwise waits for the acquire slot's previous
submit, throttles to the configured latency, and calls
`vkAcquireNextImageKHR`, mapping the result to a public status. On success it
arms the first submission's acquire wait, seeds the swapchain texture tracker
state, and rotates to the next acquire slot. Timeout, outdated, and lost
results leave the surface ready for a later attempt or reconfigure.
*/
vk_surface_get_current_texture :: proc(
    surface: Surface,
    loc := #caller_location,
) -> (
    surface_texture: Surface_Texture,
) {
    impl := vk_surface_get_impl(surface, loc)
    sync.guard(&impl.mtx)

    // Always return the handle that was queried, even on failure.
    surface_texture.surface = surface
    surface_texture.status = .Success
    // A remembered configure failure short-circuits without touching Vulkan.
    if impl.failed_configure != .None {
        surface_texture.status = vk_surface_failed_configure_status(impl.failed_configure)
        return
    }
    // No swapchain or acquire ring means the surface is not configured.
    if impl.vk_swapchain == {} || len(impl.acquire_slots) == 0 {
        surface_texture.status = .Outdated
        return
    }

    device_impl := vk_device_get_impl(impl.device, loc)
    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)

    if impl.get_next_image {
        num_slots := u32(len(impl.acquire_slots))
        slot := &impl.acquire_slots[impl.acquire_cursor]

        // Wait on this slot's last submit; cursor moves only on success.
        timeout_ns := u64(VK_SURFACE_ACQUIRE_TIMEOUT_NS)
        if slot.submit_wait != {} {
            if !vk_submit_context_wait_timeout(
                &device_impl.submitter,
                slot.submit_wait,
                timeout_ns,
                loc,
            ) {
                surface_texture.status = .Timeout
                return
            }
            slot.submit_wait = {}
        }

        // Enforce the latency cap (mailbox never blocks on its own).
        vk_surface_throttle_latency_locked(impl, device_impl, loc)

        acquire_fence: vk.Fence
        when ODIN_OS == .Windows {
            acquire_fence = impl.acquire_fence
        }

        // Prefer waiting on our slot's submit handle over an acquire fence;
        // Windows also needs the fence for DXGI pacing.
        image_index: u32
        res := vk.AcquireNextImageKHR(
            device_impl.vk_device,
            impl.vk_swapchain,
            timeout_ns,
            slot.semaphore,
            // No fence off Windows: `submit_wait` already covers it.
            acquire_fence,
            &image_index,
        )

        #partial switch res {
        case .SUCCESS:
            surface_texture.status = .Success
        case .SUBOPTIMAL_KHR:
            surface_texture.status = .Suboptimal
        case .TIMEOUT:
            surface_texture.status = .Timeout
            return
        case .NOT_READY, .ERROR_OUT_OF_DATE_KHR:
            surface_texture.status = .Outdated
            return
        case .ERROR_SURFACE_LOST_KHR, .ERROR_DEVICE_LOST:
            surface_texture.status = .Lost
            return
        case:
            vk_check(res, loc = loc)
            return
        }

        // Windows: wait + reset the acquire fence. The image was already
        // acquired, so wait without a timeout to avoid leaving a pending
        // acquire on the bookkeeping path.
        when ODIN_OS == .Windows {
            vk_check(
                device_impl.fp.WaitForFences(
                    device_impl.vk_device,
                    1,
                    &impl.acquire_fence,
                    true,
                    max(u64),
                ),
                loc = loc,
            )
            vk_check(
                device_impl.fp.ResetFences(device_impl.vk_device, 1, &impl.acquire_fence),
                loc = loc,
            )
        }

        // Intel quirk: bogus image index means Outdated; keep slot for reconfigure.
        if adapter_impl.vk_properties.vendorID == VENDOR_INTEL && image_index > 0x100 {
            device_impl.fp.DestroySemaphore(device_impl.vk_device, slot.semaphore, nil)
            slot.semaphore = vk_utils_create_semaphore(
                &device_impl.fp,
                "Semaphore: swapchain-acquire",
                loc,
            )
            surface_texture.status = .Outdated
            return
        }

        impl.acquire_cursor = (impl.acquire_cursor + 1) % num_slots
        impl.current_image_index = image_index
        impl.get_next_image = false

        // First submit touching this image waits on the acquire.
        vk_surface_arm_acquire(&device_impl.submitter, surface, image_index, slot.semaphore, loc)

        ensure(image_index < impl.num_swapchain_images, loc = loc)
        surface_texture.texture = impl.swapchain_textures[image_index]

        // Acquired images arrive in present layout. Their previous contents are
        // no longer defined: reset init tracking on every fresh acquire so a
        // copy/read before any write zero-initializes the image, while render
        // stores and writes/copies can mark it initialized again. Repeat
        // mid-frame acquires skip this branch and preserve that state.
        texture_impl := vk_texture_get_impl(surface_texture.texture, loc)
        {
            sync.guard(&device_impl.submitter.mtx)
            init_range := texture_init_range_from_selector(texture_impl.full_range)
            for aspect in 0 ..< texture_impl.init.aspect_count {
                texture_init_tracker_mark_uninitialized(
                    &texture_impl.init,
                    init_range,
                    aspect,
                )
            }
        }
        // Seed new images here; repeats mid-frame must not clobber app state.
        // Surface lock serializes this.
        tracked := vk_tracked_texture(surface_texture.texture, texture_impl)
        {
            // Keep the read and the re-seed in one critical section so another
            // thread cannot advance the state between them.
            sync.guard(&device_impl.trackers_mtx)
            cur := device_texture_tracker_state_at(
                &device_impl.trackers.textures,
                texture_impl.tracker_index,
                surface_texture.texture,
            )
            if cur == TEXTURE_USES_UNINITIALIZED {
                device_texture_tracker_insert_single(
                    &device_impl.trackers.textures,
                    tracked,
                    TEXTURE_USES_UNINITIALIZED,
                )
            } else {
                device_texture_tracker_insert_single(
                    &device_impl.trackers.textures,
                    tracked,
                    TEXTURE_USES_PRESENT,
                )
            }
        }
    } else {
        ensure(impl.current_image_index < impl.num_swapchain_images, loc = loc)
        surface_texture.texture = impl.swapchain_textures[impl.current_image_index]
    }

    return
}

/*
Returns whether present must submit a fallback Present transition first.

A texture already in `Present` with queued signal semaphores can be presented
directly. Anything else, including an empty frame in the present state with no
submit yet, needs a transition-only or signal-only submission so present has a
semaphore to wait on.
*/
@(require_results)
vk_surface_needs_present_submit :: proc(texture_state: Texture_Uses, has_signals: bool) -> bool {
    return texture_state != TEXTURE_USES_PRESENT || !has_signals
}

/*
Submits a fallback Present transition for the current swapchain image.

The caller holds `impl.mtx`. A fresh command encoder records a `Present` use
for the full image range; draining it emits any needed barrier, and releasing
the command buffer and encoder happens after the submission is queued. Returns
the submission handle so present can retire the acquire slot.
*/
vk_surface_submit_transition_locked :: proc(
    impl: ^VK_Surface_Impl,
    device_impl: ^VK_Device_Impl,
    loc := #caller_location,
) -> VK_Submit_Handle {
    texture := impl.swapchain_textures[impl.current_image_index]
    texture_impl := vk_texture_get_impl(texture, loc)

    // Empty encoder: the Present use is the only thing it tracks.
    encoder := vk_create_command_encoder(impl.device, {}, loc)
    encoder_impl := vk_command_encoder_get_impl(encoder, loc)
    at: Texture_Selector
    current: Texture_Uses
    added: Texture_Uses
    ok := texture_usage_scope_merge_single(
        &encoder_impl.cmdbuf.global_scope.textures,
        vk_tracked_texture(texture, texture_impl),
        true,
        texture_impl.full_range,
        {.Present},
        &at,
        &current,
        &added,
    )
    ensure(ok, "failed to track surface texture for fallback present", loc)

    command_buffer := vk_command_encoder_finish(encoder, loc = loc)
    cmdbuf_impl := vk_command_buffer_get_impl(command_buffer, loc)
    // Drain emits barriers so signals follow layout transitions.
    last_submit := vk_submit_context_submit(&device_impl.submitter, cmdbuf_impl, loc)

    // The command buffer and encoder can be released once queued.
    vk_command_buffer_release(command_buffer, loc)
    vk_command_encoder_release(encoder, loc)
    return last_submit
}

/*
Presents the currently acquired image and returns a public status.

Queued host writes are flushed before taking the surface lock so the submit
that carries them is ordered ahead of the present transition. An unconfigured
surface, a pending configure failure, or a frame that was not acquired returns
`.Error` without touching the swapchain. Present waits only on queued signal
semaphores; when the image is not yet in the present state or has no signal, a
fallback transition submission runs first. The acquire slot is retired, the
submission is appended to the latency history, and configure/unconfigure
waiters are woken after the present attempt, even when it fails.

Note:

- A rejected present (`Outdated`, `Surface_Lost`, `Device_Lost`) still retires
  the slot so the next configure or unconfigure does not block on this frame.
*/
@(require_results)
vk_surface_present_impl :: proc(impl: ^VK_Surface_Impl, loc := #caller_location) -> Status {
    // An unconfigured surface has no device to flush against or image to
    // present.
    if impl.device == {} {
        return .Error
    }

    // Queued host writes to the image must be submitted before the PRESENT
    // transition below can be ordered against them. Flush before taking the
    // surface lock: the flush itself submits and may need the submitter lock.
    _ = vk_queue_flush_pending_writes(impl.device, loc)

    sync.guard(&impl.mtx)
    // Nothing to present when configured failed or no frame is acquired.
    if impl.failed_configure != .None || impl.vk_swapchain == {} || impl.get_next_image {
        return .Error
    }
    ensure(impl.current_image_index < impl.num_swapchain_images, loc = loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    submitter := &device_impl.submitter

    present_info := vk.PresentInfoKHR {
        sType          = .PRESENT_INFO_KHR,
        swapchainCount = 1,
        pSwapchains    = &impl.vk_swapchain,
        pImageIndices  = &impl.current_image_index,
    }

    // Check the tracker state and pool signals to decide whether a fallback
    // submit is needed before present.
    texture := impl.swapchain_textures[impl.current_image_index]
    texture_impl := vk_texture_get_impl(texture, loc)
    texture_state: Texture_Uses
    {
        sync.shared_guard(&device_impl.trackers_mtx)
        texture_state = device_texture_tracker_state_at(
            &device_impl.trackers.textures,
            texture_impl.tracker_index,
            texture,
        )
    }
    has_present_signals := vk_surface_present_pool_has_signals(
        impl,
        submitter,
        impl.current_image_index,
    )

    // Present waits on pool signals, never the acquire directly. Ensure one
    // submit touched this image: transition if needed, or a signal-only submit
    // for empty frames.
    if vk_surface_needs_present_submit(texture_state, has_present_signals) {
        vk_surface_submit_transition_locked(impl, device_impl, loc)
    }

    // Present this image's signals; index keeps it safe if retirement lags.
    res, last_submit := vk_surface_present_pool_queue_present(
        impl,
        submitter,
        impl.current_image_index,
        &present_info,
        loc,
    )

    // Retire the slot so next acquire can proceed; track it for the latency cap.
    impl.acquire_slots[vk_surface_acquired_slot(impl)].submit_wait = last_submit
    // Track for latency cap.
    if last_submit != {} {
        append(&impl.submit_history, last_submit)
    }

    // Present completed (or was rejected): allow the next acquire and wake
    // configure/unconfigure waiting on this frame.
    impl.get_next_image = true
    sync.cond_broadcast(&impl.frame_cond)

    #partial switch res {
    case .SUCCESS, .SUBOPTIMAL_KHR:
        return .Success
    case .ERROR_OUT_OF_DATE_KHR, .ERROR_SURFACE_LOST_KHR, .ERROR_DEVICE_LOST:
        return .Error
    case:
        vk_check(res, loc = loc)
        return .Error
    }
}

/*
Presents the acquired frame for `surface`.

Looks up the Vulkan surface implementation and forwards to
`vk_surface_present_impl`.
*/
@(require_results)
vk_surface_present :: proc(surface: Surface, loc := #caller_location) -> Status {
    impl := vk_surface_get_impl(surface, loc)
    return vk_surface_present_impl(impl, loc)
}

/*
Does nothing for Vulkan.

Vulkan acquisition paces frames through its acquire path, so there is no
separate frame-latency wait before rendering.
*/
vk_surface_wait_frame :: proc(surface: Surface, loc := #caller_location) {}

/*
Returns the surface's stored debug label, or `""` when none is set.

The label is owned by the surface and returned as a borrowed string; it stays
valid until the next `vk_surface_set_label` or surface release.
*/
vk_surface_get_label :: proc(surface: Surface, loc := #caller_location) -> string {
    impl := vk_surface_get_impl(surface, loc)
    return impl.label
}

/*
Copies `label` into the configured device's label table and debug-utils object
name.

The caller holds `impl.mtx`. Does nothing before a device is pinned; the
surface's own stored copy is untouched so it can be re-applied after a later
configuration.
*/
@(private = "file")
vk_surface_apply_label_locked :: proc(
    impl: ^VK_Surface_Impl,
    label: string,
    loc := #caller_location,
) {
    // Before configuration there is no device label store or device vtable yet.
    if impl.device == {} {
        return
    }
    device_impl := vk_device_get_impl(impl.device, loc)
    // A surface has no handle of its own; the VkSurfaceKHR is stable for the
    // surface's whole lifetime and unique among live surfaces.
    vk_label_set(&device_impl.labels, .Surface, u64(impl.vk_surface), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .SURFACE_KHR, impl.vk_surface, label, loc)
}

/*
Replaces the surface's stored debug label.

The label is cloned with the surface allocator before the old string is freed,
so passing the current label back in stays valid. If a device is pinned the
new label is mirrored into the device label store and debug-utils object name
while holding `impl.mtx`.
*/
vk_surface_set_label :: proc(surface: Surface, label: string, loc := #caller_location) {
    impl := vk_surface_get_impl(surface, loc)
    // Serialize the stored label with configure/unconfigure, which may apply
    // or remove the device-side copy.
    sync.guard(&impl.mtx)

    // Clone before freeing the old string so passing the current label back in
    // remains valid.
    new_label := label != "" ? strings.clone(label, impl.allocator) : ""
    if impl.label != "" {
        delete(impl.label, impl.allocator)
    }
    impl.label = new_label

    // Mirror the label only while Vulkan is the configured backend; the core
    // surface may currently be configured on another backend.
    if impl.active_backend == .Vulkan {
        vk_surface_apply_label_locked(impl, impl.label, loc)
    }
}

/*
Flushes writes, drains submissions and destroys resources owned by the
swapchain.

The caller holds `impl.mtx`; the surface keeps its device reference and
configuration, and present semaphore pools survive so a reconfigure can reuse
them. Queued host writes are flushed first because their scratch batch may
still target these swapchain images. Cached swapchain views are destroyed with
their cached framebuffers, and tracker entries, semaphores, and the Windows
acquire fence are released before the per-swapchain arrays are cleared.
*/
vk_swapchain_destroy_resources :: proc(impl: ^VK_Surface_Impl, loc := #caller_location) {
    ensure(impl.vk_swapchain != {}, "Invalid vk.SwapchainKHR", loc)
    ensure(impl.device != {}, "Invalid VK_Device_Impl", loc)

    device_impl := vk_device_get_impl(impl.device, loc)

    // Flush queued host writes first: the shared scratch batch can still hold
    // copies targeting this swapchain's images and their texture handles.
    _ = vk_queue_flush_pending_writes(impl.device, loc)
    // Drop acquires no submission consumed; the flush already took any acquire
    // its writes needed.
    vk_surface_purge_pending(&device_impl.submitter, impl, loc)

    // No DeviceWaitIdle: wait_all drains without stalling all surfaces.
    vk_submit_context_wait_all(&device_impl.submitter, loc)

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    matched_framebuffers: [dynamic]vk.Framebuffer
    matched_framebuffers.allocator = ta

    // Textures and their cached views.
    for texture in impl.swapchain_textures {
        texture_impl := vk_texture_get_impl(texture, loc)
        for entry in texture_impl.swapchain_views {
            // wait_all drained every submission, so framebuffers can be
            // destroyed immediately before their image views go away.
            clear(&matched_framebuffers)
            vk_framebuffer_cache_remove_view(
                device_impl,
                entry.view,
                &matched_framebuffers,
                owns_temp_guard = false,
            )
            for framebuffer in matched_framebuffers {
                device_impl.fp.DestroyFramebuffer(device_impl.vk_device, framebuffer, nil)
            }

            view_impl := vk_texture_view_get_impl(entry.view, loc)
            device_impl.fp.DestroyImageView(device_impl.vk_device, view_impl.vk_image_view, nil)
            vk_label_remove(
                &device_impl.labels,
                .Texture_View,
                pack_handle(view_impl.handle),
            )
            remove_handle_impl(&device_impl.texture_views, view_impl.handle)
        }
        {
            sync.guard(&device_impl.trackers_mtx)
            device_texture_tracker_forget(
                &device_impl.trackers.textures,
                texture_impl.tracker_index,
            )
        }
        texture_init_tracker_free(&texture_impl.init)
        shared_tracker_index_allocator_free(
            &device_impl.tracker_indices.textures,
            texture_impl.tracker_index,
        )
        remove_handle_impl(&device_impl.textures, texture_impl.handle)
    }

    // Sync objects.
    for &slot in impl.acquire_slots {
        device_impl.fp.DestroySemaphore(device_impl.vk_device, slot.semaphore, nil)
    }

    // Windows fence.
    when ODIN_OS == .Windows {
        if impl.acquire_fence != {} {
            device_impl.fp.DestroyFence(device_impl.vk_device, impl.acquire_fence, nil)
            impl.acquire_fence = {}
        }
    }

    // Reset state.
    //
    // NOTE: present pools survive reconfigure; freed at release.
    clear(&impl.swapchain_textures)
    clear(&impl.acquire_slots)
    clear(&impl.submit_history)
    impl.acquire_cursor = 0
    impl.current_image_index = 0
    impl.num_swapchain_images = 0
    impl.get_next_image = true
}

/*
Destroys the current swapchain and all resources owned by it.

The caller holds `impl.mtx` and a pinned device. On return `impl.vk_swapchain`
is zero, the surface has no swapchain resources, and the device stays pinned so
the caller can either retry or unconfigure. A no-op when no swapchain exists.
*/
vk_surface_retire_swapchain_locked :: proc(
    impl: ^VK_Surface_Impl,
    device_impl: ^VK_Device_Impl,
    loc := #caller_location,
) {
    if impl.vk_swapchain == {} {
        return
    }
    swapchain := impl.vk_swapchain
    // Flush, purge, and drain work before dropping the swapchain handle.
    vk_swapchain_destroy_resources(impl, loc)
    device_impl.fp.DestroySwapchainKHR(device_impl.vk_device, swapchain, nil)
    impl.vk_swapchain = {}
}

/*
Releases the surface's swapchain configuration and pinned device.

If a frame was acquired but never presented, waits briefly for present and then
abandons the frame so teardown cannot hang. Existing `Surface_Texture` values
become invalid.
*/
vk_surface_unconfigure :: proc(surface: Surface, loc := #caller_location) {
    impl := vk_surface_get_impl(surface, loc)
    sync.guard(&impl.mtx)
    // Let a concurrent present finish; abandon after the timeout.
    if !vk_surface_wait_for_present_timeout_locked(impl) {
        vk_surface_abandon_frame_locked(impl, loc)
    }
    vk_surface_unconfigure_locked(impl, loc)
}

/*
Maximum time configure, unconfigure, or release waits for a presenter before
abandoning an acquired frame.

The value keeps teardown from hanging on a stopped presenter while giving a
slow present call time to finish normally.
*/
VK_SURFACE_PRESENT_WAIT_TIMEOUT :: 2 * time.Second

/*
Waits while a frame is acquired and not yet presented.

The caller holds `impl.mtx`; the condition wait releases it so present can run.
Returns `true` when the frame was presented or none is outstanding, and `false`
when `timeout` expires without a present. Spurious wakes re-wait.

Inputs:

- `impl`: Surface whose frame condition is awaited.
- `timeout`: Maximum time to wait for a presenter.

Returns:

- `true` if the surface is ready for reconfigure/teardown, `false` on timeout.
*/
vk_surface_wait_for_present_timeout_locked :: proc(
    impl: ^VK_Surface_Impl,
    timeout := VK_SURFACE_PRESENT_WAIT_TIMEOUT,
) -> bool {
    // The wait releases `impl.mtx`, so present can run while we sleep here.
    for !impl.get_next_image {
        timed_out := !sync.cond_wait_with_timeout(&impl.frame_cond, &impl.mtx, timeout)
        if impl.get_next_image {
            // Present landed during timeout; honor it.
            return true
        }
        if timed_out {
            return false
        }
        // Spurious wake; wait again.
    }
    return true
}

/*
Abandons an acquired frame that no presenter retired before the timeout.

The caller holds `impl.mtx`. Submits an empty command buffer so the surface has
a submission handle to retire on, records that handle on the acquired slot and
latency history, marks the frame ready for the next acquire, and wakes
configure/unconfigure waiters. The pending acquire entry is purged later by
swapchain teardown.
*/
vk_surface_abandon_frame_locked :: proc(impl: ^VK_Surface_Impl, loc := #caller_location) {
    if impl.get_next_image {
        return
    }

    // A live frame implies a configured device.
    device_impl := vk_device_get_impl(impl.device, loc)
    encoder := vk_create_command_encoder(impl.device, {}, loc)
    command_buffer := vk_command_encoder_finish(encoder, loc = loc)
    cmdbuf_impl := vk_command_buffer_get_impl(command_buffer, loc)
    // Drain emits barriers so signals follow layout transitions.
    last_submit := vk_submit_context_submit(&device_impl.submitter, cmdbuf_impl, loc)
    vk_command_buffer_release(command_buffer, loc)
    vk_command_encoder_release(encoder, loc)

    // Record the empty submit on the acquired slot and latency history.
    impl.acquire_slots[vk_surface_acquired_slot(impl)].submit_wait = last_submit
    if last_submit != {} {
        append(&impl.submit_history, last_submit)
    }
    impl.get_next_image = true
    sync.cond_broadcast(&impl.frame_cond)
}

/*
Unconfigures the surface while `impl.mtx` is held.

Waits for the queue to go idle, tears down the current swapchain if present,
destroys present semaphore pools, disarms the surface label on the device, and
drops the device reference. The stored configuration and its owned view-format
list are freed, any recoverable configure failure is cleared, and the surface
is ready for a fresh configuration.
*/
vk_surface_unconfigure_locked :: proc(impl: ^VK_Surface_Impl, loc := #caller_location) {
    device := impl.device
    if device != {} {
        device_impl := vk_device_get_impl(device, loc)
        // Retire queue work before tearing down swapchain resources.
        vk_submit_context_queue_wait_idle(&device_impl.submitter, loc)
        if impl.vk_swapchain != {} {
            swapchain := impl.vk_swapchain
            vk_swapchain_destroy_resources(impl, loc)
            // Pools die here after idle; reconfigure regrows them.
            vk_surface_present_pools_destroy(impl, device_impl, loc)
            device_impl.fp.DestroySwapchainKHR(device_impl.vk_device, swapchain, nil)
            impl.vk_swapchain = {}
        } else {
            // Recoverable configure failure leaves the device pinned with no
            // swapchain; still release the present pools and reset state.
            vk_surface_present_pools_destroy(impl, device_impl, loc)
        }
        // Disarm the surface label on the device before dropping the device ref;
        // the surface keeps its own copy for a later configuration.
        vk_label_remove(&device_impl.labels, .Surface, u64(impl.vk_surface))
        vk_device_release(device, loc)
        impl.device = {}
    }
    // Release the stored configuration and its owned view-format list.
    if impl.config.view_formats != nil {
        delete(impl.config.view_formats, impl.allocator)
    }
    impl.config = {}
    impl.failed_configure = .None
    impl.get_next_image = true
}

/*
Destroys the Vulkan surface payload owned by a core surface.

Waits briefly for an acquired frame to present or abandons it, unconfigures the
surface when Vulkan is active (releasing its device reference), frees the
submission history, and destroys the native `VkSurfaceKHR`. The core surface
owns the label, reference count and instance reference, so this does not touch
them.
*/
vk_surface_release :: proc(surface: Surface, loc := #caller_location) {
    impl := vk_surface_get_impl(surface, loc)
    instance_impl := vk_instance_get_impl(impl.instance, loc)

    sync.guard(&impl.mtx)
    // Only the active Vulkan configuration owns a pinned device and swapchain.
    if impl.active_backend == .Vulkan {
        // Let a live presenter finish, otherwise abandon after timeout.
        if !vk_surface_wait_for_present_timeout_locked(impl) {
            vk_surface_abandon_frame_locked(impl, loc)
        }
        if impl.vk_swapchain != {} || impl.device != {} {
            vk_surface_unconfigure_locked(impl, loc)
        }
    }

    vk.DestroySurfaceKHR(instance_impl.vk_instance, impl.vk_surface, nil)
    // Free submit history; other arrays are inline.
    delete(impl.submit_history)
    free(impl, impl.allocator)
}

// -----------------------------------------------------------------------------
// Procedures of Surface_Texture
// -----------------------------------------------------------------------------

/*
Presents the frame associated with `texture`.

Returns `.Error` when the texture has no surface; otherwise looks up its Vulkan
surface and presents the acquired frame.
*/
vk_surface_texture_present :: proc(texture: Surface_Texture, loc := #caller_location) -> Status {
    if texture.surface == {} {
        return .Error
    }
    impl := vk_surface_get_impl(texture.surface, loc)
    return vk_surface_present_impl(impl, loc)
}

// -----------------------------------------------------------------------------
// Procedures of Surface_Capabilities
// -----------------------------------------------------------------------------

/*
Frees the slices allocated by `vk_surface_get_capabilities`.

Pass the same `allocator` that was used for the capability query. Each slice
is optional, so nil or empty members from an incompatible adapter are skipped.
*/
vk_surface_capabilities_free_members :: proc(
    surface_capabilities: Surface_Capabilities,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    if surface_capabilities.formats != nil {
        delete(surface_capabilities.formats, allocator)
    }
    if surface_capabilities.format_capabilities != nil {
        delete(surface_capabilities.format_capabilities, allocator)
    }
    if surface_capabilities.present_modes != nil {
        delete(surface_capabilities.present_modes, allocator)
    }
    if surface_capabilities.alpha_modes != nil {
        delete(surface_capabilities.alpha_modes, allocator)
    }
}
