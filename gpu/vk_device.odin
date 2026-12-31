#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:intrinsics"
import "base:runtime"
import "core:log"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

// Vendor
import gpua "allocator"
import "lib/vma"
import vk "vendor:vulkan"

/*
Creates, queries and tears down the Vulkan logical device.

Most of this file is the device creation checklist. It turns the adapter's
cached capabilities into the extension list and `pNext` feature chain passed to
`vkCreateDevice`, then sets up the allocators, queues, caches, trackers and
resource tables the rest of the backend uses. The entry points further down
handle labels, lost-device futures, error scopes and the final teardown order.
*/

/*
Vulkan device handle paired with its loaded device function table.

Keeping the handle next to the entry points lets helpers that receive a
`^VK_Device_VTable` issue commands without carrying a separate `Device` handle.
*/
VK_Device_VTable :: struct {
    // Dispatchable device handle the table's function pointers belong to.
    vk_device: vk.Device,
    // Device-level entry points loaded through `vkGetDeviceProcAddr`.
    using fp:  vk.Device_VTable,
}

/*
Buffer uses that require ordering around a write mapping.

Writes through a mapped buffer can overlap regular copies and shader accesses,
so the device tracker treats these uses as ordered while other non-overlapping
uses can still run independently.
*/
VK_BUFFER_ORDERED_USES_MASK :: BUFFER_USES_INCLUSIVE | {.Map_Write}

/*
Texture uses that keep their submission order when tracking dependencies.

The tracker uses this mask when deciding which texture transitions must stay in
program order.
*/
VK_TEXTURE_ORDERED_USES_MASK :: TEXTURE_USES_INCLUSIVE

// -----------------------------------------------------------------------------
// Resource tables mapping public handles to their backend implementations.
// -----------------------------------------------------------------------------

/*
Handle table for Vulkan bind group layouts.
Maps each public bind group layout handle to its
`VK_Bind_Group_Layout_Impl`.
*/
VK_DHM_Bind_Group_Layouts :: DHM_Resource(
    VK_Bind_Group_Layout_Impl,
    VK_Bind_Group_Layout_Handle,
)

/*
Handle table for Vulkan bind groups.
Maps each public bind group handle to its `VK_Bind_Group_Impl`.
*/
VK_DHM_Bind_Groups :: DHM_Resource(VK_Bind_Group_Impl, VK_Bind_Group_Handle)

/*
Handle table for Vulkan bottom-level acceleration structures.
Maps each public `Blas` handle to its `VK_Blas_Impl`.
*/
VK_DHM_Blas :: DHM_Resource(VK_Blas_Impl, VK_Blas_Handle)

/*
Handle table for Vulkan buffers.
Maps each public `Buffer` handle to its `VK_Buffer_Impl`.
*/
VK_DHM_Buffers :: DHM_Resource(VK_Buffer_Impl, VK_Buffer_Handle)

/*
Handle table for Vulkan command buffers.
Maps each public `Command_Buffer` handle to its
`VK_Command_Buffer_Wrapper`.
*/
VK_DHM_Command_Buffers :: DHM_Resource(VK_Command_Buffer_Wrapper, VK_Command_Buffer_Handle)

/*
Handle table for Vulkan command encoders.
Maps each public `Command_Encoder` handle to its
`VK_Command_Encoder_Impl`.
*/
VK_DHM_Command_Encoders :: DHM_Resource(VK_Command_Encoder_Impl, VK_Command_Encoder_Handle)

/*
Handle table for Vulkan compute passes.
Maps each public `Compute_Pass` handle to its `VK_Compute_Pass_Impl`.
*/
VK_DHM_Compute_Passes :: DHM_Resource(VK_Compute_Pass_Impl, VK_Compute_Pass_Handle)

/*
Handle table for Vulkan compute pipelines.
Maps each public `Compute_Pipeline` handle to its
`VK_Compute_Pipeline_Impl`.
*/
VK_DHM_Compute_Pipelines :: DHM_Resource(VK_Compute_Pipeline_Impl, VK_Compute_Pipeline_Handle)

/*
Handle table for Vulkan pipeline layouts.
Maps each public `Pipeline_Layout` handle to its
`VK_Pipeline_Layout_Impl`.
*/
VK_DHM_Pipeline_Layouts :: DHM_Resource(VK_Pipeline_Layout_Impl, VK_Pipeline_Layout_Handle)

/*
Handle table for Vulkan query sets.
Maps each public `Query_Set` handle to its `VK_Query_Set_Impl`.
*/
VK_DHM_Query_Sets :: DHM_Resource(VK_Query_Set_Impl, VK_Query_Set_Handle)

/*
Handle table for Vulkan queue wrappers.
Maps each public `Queue` handle to its `VK_Queue_Impl`.
*/
VK_DHM_Queues :: DHM_Resource(VK_Queue_Impl, VK_Queue_Handle)

/*
Handle table for Vulkan ray tracing passes.
Maps each public `Ray_Tracing_Pass` handle to its
`VK_Ray_Tracing_Pass_Impl`.
*/
VK_DHM_Ray_Tracing_Passes :: DHM_Resource(VK_Ray_Tracing_Pass_Impl, VK_Ray_Tracing_Pass_Handle)

/*
Handle table for Vulkan ray tracing pipelines.
Maps each public `Ray_Tracing_Pipeline` handle to its
`VK_Ray_Tracing_Pipeline_Impl`.
*/
VK_DHM_Ray_Tracing_Pipelines :: DHM_Resource(
    VK_Ray_Tracing_Pipeline_Impl,
    VK_Ray_Tracing_Pipeline_Handle,
)

/*
Handle table for Vulkan render bundle encoders.
Maps each public `Render_Bundle_Encoder` handle to its
`VK_Render_Bundle_Encoder_Impl`.
*/
VK_DHM_Render_Bundle_Encoders :: DHM_Resource(
    VK_Render_Bundle_Encoder_Impl,
    VK_Render_Bundle_Encoder_Handle,
)

/*
Handle table for Vulkan render bundles.
Maps each public `Render_Bundle` handle to its `VK_Render_Bundle_Impl`.
*/
VK_DHM_Render_Bundles :: DHM_Resource(VK_Render_Bundle_Impl, VK_Render_Bundle_Handle)

/*
Handle table for Vulkan render passes.
Maps each public `Render_Pass` handle to its `VK_Render_Pass_Impl`.
*/
VK_DHM_Render_Passes :: DHM_Resource(VK_Render_Pass_Impl, VK_Render_Pass_Handle)

/*
Handle table for Vulkan render pipelines.
Maps each public `Render_Pipeline` handle to its `VK_Render_Pipeline_Impl`.
*/
VK_DHM_Render_Pipelines :: DHM_Resource(VK_Render_Pipeline_Impl, VK_Render_Pipeline_Handle)

/*
Handle table for Vulkan samplers.
Maps each public `Sampler` handle to its `VK_Sampler_Impl`.
*/
VK_DHM_Samplers :: DHM_Resource(VK_Sampler_Impl, VK_Sampler_Handle)

/*
Handle table for Vulkan shader modules.
Maps each public `Shader_Module` handle to its `VK_Shader_Module_Impl`.
*/
VK_DHM_Shader_Modules :: DHM_Resource(VK_Shader_Module_Impl, VK_Shader_Module_Handle)

/*
Handle table for Vulkan texture views.
Maps each public `Texture_View` handle to its `VK_Texture_View_Impl`.
*/
VK_DHM_Texture_Views :: DHM_Resource(VK_Texture_View_Impl, VK_Texture_View_Handle)

/*
Handle table for Vulkan textures.
Maps each public `Texture` handle to its `VK_Texture_Impl`.
*/
VK_DHM_Textures :: DHM_Resource(VK_Texture_Impl, VK_Texture_Handle)

/*
Handle table for Vulkan top-level acceleration structures.
Maps each public `Tlas` handle to its `VK_Tlas_Impl`.
*/
VK_DHM_Tlas :: DHM_Resource(VK_Tlas_Impl, VK_Tlas_Handle)

// -----------------------------------------------------------------------------

/*
All state owned by one Vulkan logical device.

The embedded `base` holds the generic device fields. The resource tables at the
top hand out stable handles to the backend's objects. The initialization block
below them owns the allocator, submission context and caches that live for the
whole device lifetime; the tail holds labels, lost/error state and teardown
bookkeeping. Locks protect the fields their comments describe, and teardown
drops those locks before destroying Vulkan objects.
*/
VK_Device_Impl :: struct {
    // Shared device fields: limits, features, trackers, allocator and refcount.
    using base: _Device_Impl,

    // Resource tables keyed by handle. Each entry owns or references one object
    // that the rest of the backend can look up from its public handle.
    // Bind groups keyed by their public handle.
    bind_groups:            VK_DHM_Bind_Groups,
    // Bottom-level acceleration structures keyed by their public handle.
    blas_s:                 VK_DHM_Blas,
    // Top-level acceleration structures keyed by their public handle.
    tlas_s:                 VK_DHM_Tlas,
    // Bind group layouts keyed by their public handle.
    bind_group_layouts:     VK_DHM_Bind_Group_Layouts,
    // Buffers keyed by their public handle.
    buffers:                VK_DHM_Buffers,
    // Command buffers keyed by their public handle.
    command_buffers:        VK_DHM_Command_Buffers,
    // Command encoders keyed by their public handle.
    command_encoders:       VK_DHM_Command_Encoders,
    // Compute passes keyed by their public handle.
    compute_passes:         VK_DHM_Compute_Passes,
    // Compute pipelines keyed by their public handle.
    compute_pipelines:      VK_DHM_Compute_Pipelines,
    // Ray tracing pipelines keyed by their public handle.
    ray_tracing_pipelines:  VK_DHM_Ray_Tracing_Pipelines,
    // Ray tracing passes keyed by their public handle.
    ray_tracing_passes:     VK_DHM_Ray_Tracing_Passes,
    // Pipeline layouts keyed by their public handle.
    pipeline_layouts:       VK_DHM_Pipeline_Layouts,
    // Queue wrappers keyed by their public handle.
    queues:                 VK_DHM_Queues,
    // Render passes keyed by their public handle.
    render_passes:          VK_DHM_Render_Passes,
    // Render pipelines keyed by their public handle.
    render_pipelines:       VK_DHM_Render_Pipelines,
    // Samplers keyed by their public handle.
    samplers:               VK_DHM_Samplers,
    // Render bundles keyed by their public handle.
    render_bundles:         VK_DHM_Render_Bundles,
    // Render bundle encoders keyed by their public handle.
    render_bundle_encoders: VK_DHM_Render_Bundle_Encoders,
    // Query sets keyed by their public handle.
    query_sets:             VK_DHM_Query_Sets,
    // Query sets destroyed by the caller. Their handles may still be referenced
    // by a recorded command buffer, so keep the tombstone until submit checks it.
    destroyed_query_sets:   map[Query_Set]bool,
    // Shader modules keyed by their public handle.
    shader_modules:         VK_DHM_Shader_Modules,
    // Texture views keyed by their public handle.
    texture_views:          VK_DHM_Texture_Views,
    // Textures keyed by their public handle.
    textures:               VK_DHM_Textures,

    // Handles and subsystems created during device initialization.
    // Default queue wrapper and its deferred-write batches.
    queue:                       VK_Queue_Default_Impl,
    // Native Vulkan logical device handle.
    vk_device:                   vk.Device,
    // Shared pipeline cache, or `{}` when pipeline caching is unavailable.
    pipeline_cache:              vk.PipelineCache,
    // Loaded device entry points paired with `vk_device`.
    fp:                          VK_Device_VTable,
    // Command-buffer pools, submission tracking and device-idle waits.
    submitter:                   VK_Submit_Context,
    // Pooled descriptor sets shared by bind groups.
    descriptor:                  VK_Descriptor_Allocator,
    // Deferred Vulkan resource destruction queue.
    deferred:                    VK_Deferred_Deletor,
    // VMA allocator when `USE_VMA` is enabled.
    vma_allocator:               vma.Allocator,
    // Internal GPU allocator when `USE_VMA` is disabled.
    gpu_allocator:               gpua.VK_Allocator,
    // Mask subtracted from non-coherent flush and invalidate offsets.
    non_coherent_atom_size_mask: vk.DeviceSize,
    // Global bit mask AND-ed with any memoryTypeBits to disallow certain memory types.
    valid_memory_type_bits:      u32,
    // Subset of valid memory types that are HOST_VISIBLE | HOST_COHERENT and
    // not DEVICE_LOCAL, preferred for staging buffers.
    host_only_memory_types:      u32,
    // Flags of the queue family used for the default graphics queue.
    queue_flags:                 vk.QueueFlags,
    // Private capability flags copied from the adapter.
    caps:                        VK_Private_Capabilities,
    // Highest SPIR-V version this logical device accepts (including enabled
    // SPIR-V 1.4 extension on pre-1.2 devices).
    max_spirv_major:             u8,
    max_spirv_minor:             u8,

    // Default layouts shared by pipelines that do not need descriptors or push
    // constants.
    // Empty pipeline layout used by pipelines with no descriptor or push set.
    vk_empty_pipeline_layout:       vk.PipelineLayout,
    // Empty descriptor set layout used for unoccupied bind-group slots.
    vk_empty_descriptor_set_layout: vk.DescriptorSetLayout,

    // Resource caches.
    // Compiled render passes, keyed by their attachment and subpass layout.
    render_pass_cache:           map[VK_Render_Pass_Key]vk.RenderPass,
    // MRU handles, not keys: a cache hit reorders this on every pass, and
    // shifting 8-byte handles is far cheaper than shifting 360-byte keys.
    render_pass_cache_order:     [VK_RENDER_PASS_CACHE_MAX]vk.RenderPass,
    // Number of populated entries in `render_pass_cache_order`.
    render_pass_cache_order_len: u32,
    // Small recent-pass cache used to avoid touching the map on repeated keys.
    render_pass_recent:          [VK_RENDER_PASS_RECENT_MAX]VK_Render_Pass_Recent,
    // Next ring slot to replace in `render_pass_recent`.
    render_pass_recent_next:     u8,
    // Separate locks keep cache access independent. They are dropped before
    // Vulkan object destruction or deferred-deletion enqueueing.
    // Guards `render_pass_cache` and its MRU/recent order.
    render_pass_cache_mtx:       sync.RW_Mutex,
    // Guards framebuffer-cache ownership during submit-slot access.
    framebuffer_cache_mtx:       sync.RW_Mutex,
    // Sampler deduplication cache keyed by resolved sampler state.
    sampler_cache:               VK_Sampler_Cache,
    // Labels for resources that are only a pool key.
    labels:                      VK_Label_Store,

    // Device state reported by `device_get_lost_future` and the error scopes.
    // Debug label owned by the device; guarded by `state_mtx`.
    label:               string,
    // Label copied onto every queue created from this device.
    default_queue_label: string,
    // Callback registered for the next device-lost notification; guarded by
    // `state_mtx`.
    lost_callback_info:  Device_Lost_Callback_Info,
    // Set once the device is lost or explicitly destroyed; guarded by the
    // instance future mutex.
    lost:                bool,
    // Set when `device_destroy` has already notified the lost path.
    destroyed:           bool,
    // Future id registered on the instance while the device is alive.
    lost_future_id:      u64,
    // Diagnostic: one per `vkCmdPipelineBarrier` this device records.
    barrier_calls:       u64,
    // Monotonic count of buffers and textures marked `destroyed` here. Validation
    // that would otherwise re-probe every resource in a bind group on every bind
    // can skip that scan while this is zero, which is the entire steady state of
    // an application that destroys its resources at teardown. It only increases,
    // so a non-zero reading is always conservative.
    destroyed_resources: u64,
    // Pending work-done futures that own one reference on this device.
    work_done_refs:      Ref_Count_Type,

    // Staging rings and their reservation reclaim FIFO. `staging_mtx` guards
    // the arrays and every ring cursor. Order: submitter -> staging; ring
    // creation drops the lock before touching the device.
    // Guards `staging_rings`, `staging_reclaims` and every ring cursor.
    staging_mtx:      sync.Mutex,
    // Persistent mapped rings used for staged host uploads.
    staging_rings:    [dynamic]^VK_Staging_Ring,
    // Reclaim entries waiting for their submission to finish.
    staging_reclaims: [dynamic]VK_Staging_Reclaim,

    // Shared zero-filled transfer source for clears that image clear commands
    // cannot address (compressed formats, multi-planar planes). Created lazily.
    // Guards creation and publication of the shared zero buffer.
    zero_buffer_mtx: sync.Mutex,
    // Cached host-visible transfer source, empty until first requested.
    zero_buffer:     VK_Accel_Buffer,
}

/*
Size in bytes of the lazily created shared zero-filled buffer.

It covers most common clear tile sizes in one transfer copy while staying
small enough to allocate on devices with tight memory budgets.
*/
VK_ZERO_BUFFER_SIZE :: 64 * 1024

/*
Returns the shared zero-filled transfer-source buffer, creating it on first
use.

The buffer is host-visible and coherent, so the mapped memory is cleared once
at creation and later clears can copy from it without another host upload.
The buffer stays owned by the device and is destroyed during device teardown.

Inputs:

- `device_impl`: Device implementation owning the zero buffer.

Returns:

- `buffer`: Vulkan buffer handle, or `{}` when creation failed.
- `size`: Buffer size in bytes, or `0` when creation failed.
- `ok`: `true` when the buffer exists and is ready for transfer copies.
*/
vk_device_zero_buffer :: proc(
    device_impl: ^VK_Device_Impl,
    loc := #caller_location,
) -> (
    buffer: vk.Buffer,
    size: u64,
    ok: bool,
) {
    sync.guard(&device_impl.zero_buffer_mtx)
    // Reuse the cached buffer once it has been created.
    if device_impl.zero_buffer.buffer != {} {
        return device_impl.zero_buffer.buffer, u64(device_impl.zero_buffer.size), true
    }
    // Create the host-visible transfer source on first use.
    created, created_ok := vk_accel_buffer_create(
        device       = Device(device_impl),
        device_impl  = device_impl,
        size         = vk.DeviceSize(VK_ZERO_BUFFER_SIZE),
        usage        = {.TRANSFER_SRC},
        host_visible = true,
        label        = "VULKAN zero buffer",
        loc          = loc,
    )
    if !created_ok {
        return {}, 0, false
    }
    // Clear the mapped memory once so later copies read known zeros.
    mem.set(created.mapped, 0, int(created.size))
    // Publish the buffer on the device before returning it to the caller.
    device_impl.zero_buffer = created
    return created.buffer, u64(created.size), true
}

/*
Creates a logical Vulkan device that satisfies `descriptor`.

The adapter must advertise every requested feature and limit. This procedure
sorts a temporary copy of the requested features, builds the extension list
from the adapter's supported extensions, fills the `pNext` feature chain from
the adapter probes, and creates the device with the default graphics queue.
After `vkCreateDevice` succeeds it loads the device entry points and initializes
the pipeline cache, VMA or internal allocator, submission context, descriptor
allocator, deferred-deletion queue, sampler cache, resource tables and tracker.

Inputs:

- `adapter`: Adapter supplying the physical device and cached capabilities.
- `descriptor`: Requested features, limits, labels and callbacks for the device.

Returns:

- `device`: New `Device` handle, or `{}` when validation or creation fails.
- `ok`: `true` when the device and its subsystems were created.

Note:

- A failed call before `vkCreateDevice` releases its temporary allocations.
- Subsystem failures after device creation are fatal through `vk_check`; the
  process does not continue with a half-initialized Vulkan device.
*/
@(require_results)
vk_create_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor,
    loc := #caller_location,
) -> (
    device: Device,
    ok: bool,
) {
    adapter_impl := vk_adapter_get_impl(adapter, loc)
    instance_impl := vk_instance_get_impl(adapter_impl.instance, loc)

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Feature-query helpers binary-search the requested list, and the caller's
    // slice has no ordering guarantee. Sort a private copy so every feature
    // gate and pNext decision below sees the same sorted set.
    required_features := make([]Feature_Name, len(descriptor.required_features), ta)
    copy(required_features, descriptor.required_features)
    slice.sort(required_features)

    for feature in required_features {
        if !adapter_has_feature(adapter, feature, loc) {
            log.errorf("VULKAN: adapter does not support requested feature [%v]", feature)
            return
        }
    }

    // Check the requested limits against the adapter before allocating a
    // device, reporting every exceeded limit through the log.
    limits_ok := true
    limits_check_ex(
        descriptor.required_limits,
        adapter_impl.limits,
        true,
        proc(name: string, requested_value: u64, allowed_value: u64, user_data: rawptr) {
            (^bool)(user_data)^ = false
            log.errorf(
                "VULKAN: requested limit %s=%d exceeds adapter limit %d",
                name,
                requested_value,
                allowed_value,
            )
        },
        &limits_ok,
    )
    if !limits_ok {
        return
    }

    api_version := min(adapter_impl.vk_properties.apiVersion, instance_impl.instance_version)

    impl := new(VK_Device_Impl, adapter_impl.allocator)

    impl.allocator = adapter_impl.allocator
    impl.adapter = adapter
    impl.instance = adapter_impl.instance
    impl.api = adapter_impl.api
    impl.alignments = adapter_impl.alignments
    impl.dl_features = adapter_impl.dl_features
    impl.limits = descriptor.required_limits
    for feature in required_features {
        append(&impl.features, feature)
    }
    slice.sort(impl.features[:])
    impl.caps = adapter_impl.caps
    impl.backend = .Vulkan
    impl.is_embedded = false
    impl.tracks_resources = true
    impl.shader_sources = {.SPIRV, .WGSL, .Package}
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, impl.allocator)
    }
    if descriptor.default_queue.label != "" {
        impl.default_queue_label = strings.clone(descriptor.default_queue.label, impl.allocator)
    }
    impl.lost_callback_info = descriptor.lost_callback_info
    impl.uncaptured_error_callback = descriptor.uncaptured_error_callback_info
    impl.error_scopes = make([dynamic]_Error_Scope, 0, 8, impl.allocator)
    impl.staging_rings = make([dynamic]^VK_Staging_Ring, 0, 4, impl.allocator)
    impl.staging_reclaims = make([dynamic]VK_Staging_Reclaim, 0, 64, impl.allocator)

    // Everything above is owned by `impl`, which only becomes the device handle
    // on the success path; a failure below must not leak it.
    defer if !ok {
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        if impl.default_queue_label != "" {
            delete(impl.default_queue_label, impl.allocator)
        }
        _device_error_scopes_destroy(&impl.base)
        delete(impl.staging_rings)
        delete(impl.staging_reclaims)
        free(impl, adapter_impl.allocator)
    }

    // Build the set of memory type bits the allocators may choose from. Types
    // with property flags outside `known_memory_flags` are skipped because the
    // backend cannot honor their extra requirements.
    for i in 0 ..< adapter_impl.vk_mem_properties.memoryTypeCount {
        mem_type := adapter_impl.vk_mem_properties.memoryTypes[i]
        if mem_type.propertyFlags <= adapter_impl.known_memory_flags {     // subset check
            impl.valid_memory_type_bits |= (1 << i)
        }
    }
    impl.host_only_memory_types = vk_compute_host_only_memory_types(
        &adapter_impl.vk_mem_properties,
        adapter_impl.known_memory_flags,
    )

    // Keep the alignment mask ready for buffers whose memory is not coherent.
    vk_limits := adapter_impl.vk_properties.limits
    non_coherent_atom_size := vk_limits.nonCoherentAtomSize
    impl.non_coherent_atom_size_mask = vk.DeviceSize(non_coherent_atom_size) - 1

    available_extensions := adapter_impl.vk_properties.extensions

    needs_bindless := has_any_features(required_features, INDEXING_FEATURES)

    // Enabled extensions
    extensions_to_enable := make([dynamic]cstring, 0, 16, ta)

    // Require VK_KHR_swapchain
    append(&extensions_to_enable, vk.KHR_SWAPCHAIN_EXTENSION_NAME)

    if api_version < vk.API_VERSION_1_1 {
        // Require VK_KHR_maintenance1
        append(&extensions_to_enable, vk.KHR_MAINTENANCE_1_EXTENSION_NAME)

        // Optional VK_KHR_maintenance2
        if vk_has_extension(available_extensions, vk.KHR_MAINTENANCE_2_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_MAINTENANCE_2_EXTENSION_NAME)
        }

        // Optional VK_KHR_maintenance3
        if instance_impl.has_properties2 &&
           vk_has_extension(available_extensions, vk.KHR_MAINTENANCE_3_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_MAINTENANCE_3_EXTENSION_NAME)
        }

        // Require VK_KHR_storage_buffer_storage_class
        append(&extensions_to_enable, vk.KHR_STORAGE_BUFFER_STORAGE_CLASS_EXTENSION_NAME)

        // Required VK_KHR_multiview (if requested)
        if has_features(required_features, {.Multiview}) ||
           has_features(required_features, {.Selective_Multiview}) ||
           has_features(required_features, {.Mesh_Shader_Multiview}) {
            append(&extensions_to_enable, vk.KHR_MULTIVIEW_EXTENSION_NAME)
        }

        // Required VK_KHR_sampler_ycbcr_conversion (if requested)
        if has_any_features(required_features, {.Texture_Format_Nv12, .Texture_Format_P010}) {
            append(&extensions_to_enable, vk.KHR_SAMPLER_YCBCR_CONVERSION_EXTENSION_NAME)
        }

        // Required VK_KHR_16bit_storage (if `Shader_F16` or `Shader_I16` was requested)
        if has_any_features(required_features, {.Shader_F16, .Shader_I16}) {
            // Shader_F16 needs VK_KHR_shader_float16_int8 (already required if available).
            // VK_KHR_16bit_storage needs VK_KHR_storage_buffer_storage_class (also already
            // required if available).
            append(&extensions_to_enable, vk.KHR_16BIT_STORAGE_EXTENSION_NAME)
        }

        // Required VK_KHR_shader_draw_parameters (if requested)
        if has_features(required_features, {.Shader_Draw_Index}) {
            append(&extensions_to_enable, vk.KHR_SHADER_DRAW_PARAMETERS_EXTENSION_NAME)
        }
    }

    if api_version < vk.API_VERSION_1_2 {
        // Optional VK_KHR_image_format_list
        if vk_has_extension(available_extensions, vk.KHR_IMAGE_FORMAT_LIST_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_IMAGE_FORMAT_LIST_EXTENSION_NAME)
        }

        // Optional VK_KHR_driver_properties
        if instance_impl.has_properties2 &&
           vk_has_extension(available_extensions, vk.KHR_DRIVER_PROPERTIES_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_DRIVER_PROPERTIES_EXTENSION_NAME)
        }

        // Optional VK_KHR_uniform_buffer_standard_layout
        if instance_impl.has_properties2 &&
           api_version < vk.API_VERSION_1_2 &&
           vk_has_extension(
               available_extensions,
               vk.KHR_UNIFORM_BUFFER_STANDARD_LAYOUT_EXTENSION_NAME,
           ) {
            append(&extensions_to_enable, vk.KHR_UNIFORM_BUFFER_STANDARD_LAYOUT_EXTENSION_NAME)
        }

        // Optional VK_KHR_timeline_semaphore
        if instance_impl.has_properties2 &&
           vk_has_extension(available_extensions, vk.KHR_TIMELINE_SEMAPHORE_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_TIMELINE_SEMAPHORE_EXTENSION_NAME)
        }

        // Require VK_EXT_descriptor_indexing if one of the associated features was requested
        if needs_bindless {
            append(&extensions_to_enable, vk.EXT_DESCRIPTOR_INDEXING_EXTENSION_NAME)
        }

        // Always require `VK_KHR_shader_float16_int8` if available as it enables
        // Int8 optimizations. Also require it even if it's not available but
        // requested so that we get a corresponding error message.
        if has_features(required_features, {.Shader_F16}) ||
           (instance_impl.has_properties2 &&
                   vk_has_extension(
                       available_extensions,
                       vk.KHR_SHADER_FLOAT16_INT8_EXTENSION_NAME,
                   )) {
            append(&extensions_to_enable, vk.KHR_SHADER_FLOAT16_INT8_EXTENSION_NAME)
        }
    }

    if api_version < vk.API_VERSION_1_3 {
        // Optional VK_KHR_maintenance4 (requires Vulkan 1.1 as an extension)
        if api_version >= vk.API_VERSION_1_1 &&
           vk_has_extension(available_extensions, vk.KHR_MAINTENANCE_4_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_MAINTENANCE_4_EXTENSION_NAME)
        }

        // Optional VK_EXT_image_robustness
        if instance_impl.has_properties2 &&
           vk_has_extension(available_extensions, vk.EXT_IMAGE_ROBUSTNESS_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.EXT_IMAGE_ROBUSTNESS_EXTENSION_NAME)
        }

        // Optional VK_EXT_subgroup_size_control
        if has_features(required_features, {.Subgroup}) ||
           has_features(required_features, {.Subgroup_Size_Control}) {
            append(&extensions_to_enable, vk.EXT_SUBGROUP_SIZE_CONTROL_EXTENSION_NAME)
        }

        // Optional VK_KHR_zero_initialize_workgroup_memory
        if instance_impl.has_properties2 &&
           vk_has_extension(
               available_extensions,
               vk.KHR_ZERO_INITIALIZE_WORKGROUP_MEMORY_EXTENSION_NAME,
           ) {
            append(
                &extensions_to_enable,
                vk.KHR_ZERO_INITIALIZE_WORKGROUP_MEMORY_EXTENSION_NAME,
            )
        }

        // Optional VK_KHR_shader_integer_dot_product
        if instance_impl.has_properties2 &&
           vk_has_extension(
               available_extensions,
               vk.KHR_SHADER_INTEGER_DOT_PRODUCT_EXTENSION_NAME,
           ) {
            append(&extensions_to_enable, vk.KHR_SHADER_INTEGER_DOT_PRODUCT_EXTENSION_NAME)
        }

        // Optional VK_KHR_dynamic_rendering
        if api_version >= vk.API_VERSION_1_2 &&
           vk_has_extension(available_extensions, vk.KHR_DYNAMIC_RENDERING_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_DYNAMIC_RENDERING_EXTENSION_NAME)
        }

        // Optional VK_KHR_load_store_op_none
        if vk_has_extension(available_extensions, vk.KHR_LOAD_STORE_OP_NONE_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_LOAD_STORE_OP_NONE_EXTENSION_NAME)
        }

        // Optional VK_QCOM_render_pass_store_ops
        if vk_has_extension(available_extensions, vk.QCOM_RENDER_PASS_STORE_OPS_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.QCOM_RENDER_PASS_STORE_OPS_EXTENSION_NAME)
        }

        // Optional VK_EXT_load_store_op_none
        if vk_has_extension(available_extensions, vk.EXT_LOAD_STORE_OP_NONE_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.EXT_LOAD_STORE_OP_NONE_EXTENSION_NAME)
        }
    }

    // Optional VK_KHR_maintenance5 (core in Vulkan 1.4). On Vulkan 1.2 it
    // depends on VK_KHR_dynamic_rendering; Vulkan 1.3 satisfies that
    // dependency in core.
    if api_version >= vk.API_VERSION_1_2 &&
       api_version < vk.API_VERSION_1_4 &&
       vk_has_extension(available_extensions, vk.KHR_MAINTENANCE_5_EXTENSION_NAME) &&
       (api_version >= vk.API_VERSION_1_3 ||
           vk_has_extension(available_extensions, vk.KHR_DYNAMIC_RENDERING_EXTENSION_NAME)) {
        append(&extensions_to_enable, vk.KHR_MAINTENANCE_5_EXTENSION_NAME)
    }

    // Optional VK_KHR_swapchain_mutable_format
    if vk_has_extension(available_extensions, vk.KHR_SWAPCHAIN_MUTABLE_FORMAT_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.KHR_SWAPCHAIN_MUTABLE_FORMAT_EXTENSION_NAME)
    }

    // Optional VK_EXT_robustness2
    if instance_impl.has_properties2 &&
       vk_has_extension(available_extensions, vk.EXT_ROBUSTNESS_2_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.EXT_ROBUSTNESS_2_EXTENSION_NAME)
    }

    // Optional external memory / semaphore and DRM format modifier extensions
    // require Vulkan 1.1 (or dependency extensions this backend does not enable).
    if api_version >= vk.API_VERSION_1_1 {
        // Optional VK_KHR_external_memory_win32
        if vk_has_extension(available_extensions, vk.KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME)
        }

        // Optional VK_KHR_external_semaphore_win32

        // Optional VK_KHR_external_memory_fd
        if vk_has_extension(available_extensions, vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME)
        }

        // Optional VK_EXT_external_memory_dma_buf
        if vk_has_extension(available_extensions, vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME)
        }

        // Optional VK_EXT_image_drm_format_modifier
        if vk_has_extension(
            available_extensions,
            vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME,
        ) {
            append(&extensions_to_enable, vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME)
        }
    }

    // Optional VK_EXT_memory_budget
    if instance_impl.has_properties2 &&
       vk_has_extension(available_extensions, vk.EXT_MEMORY_BUDGET_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.EXT_MEMORY_BUDGET_EXTENSION_NAME)
    }

    // Optional VK_KHR_variable_pointers (core in Vulkan 1.1)
    if api_version < vk.API_VERSION_1_1 &&
       vk_has_extension(available_extensions, vk.KHR_VARIABLE_POINTERS_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.KHR_VARIABLE_POINTERS_EXTENSION_NAME)
    }

    // Optional VK_EXT_shader_uniform_buffer_unsized_array
    if instance_impl.has_properties2 &&
       vk_has_extension(
           available_extensions,
           vk.EXT_SHADER_UNIFORM_BUFFER_UNSIZED_ARRAY_EXTENSION_NAME,
       ) {
        append(&extensions_to_enable, vk.EXT_SHADER_UNIFORM_BUFFER_UNSIZED_ARRAY_EXTENSION_NAME)
    }

    // VK_EXT_conservative_rasterization, requested by conservative rasterized
    // pipelines. The extension has no feature struct of its own.
    if has_features(required_features, {.Conservative_Rasterization}) {
        append(&extensions_to_enable, vk.EXT_CONSERVATIVE_RASTERIZATION_EXTENSION_NAME)
    }

    // VK_KHR_draw_indirect_count is core in Vulkan 1.2; older API versions need
    // the extension enabled when multi-draw indirect count is requested.
    if api_version < vk.API_VERSION_1_2 &&
       has_features(required_features, {.Multi_Draw_Indirect_Count}) {
        append(&extensions_to_enable, vk.KHR_DRAW_INDIRECT_COUNT_EXTENSION_NAME)
    }

    // Require acceleration structures, buffer device addresses and ray queries
    // as a set when either ray-tracing feature is requested.
    if has_features(required_features, {.Ray_Query}) ||
       has_features(required_features, {.Ray_Tracing_Pipelines}) ||
       has_features(required_features, {.Ray_Hit_Vertex_Return}) ||
       has_features(required_features, {.Extended_Acceleration_Structure_Vertex_Formats}) ||
       has_features(required_features, {.Acceleration_Structure_Binding_Array}) {
        if vk_has_extension(available_extensions, vk.KHR_DEFERRED_HOST_OPERATIONS_EXTENSION_NAME) {
            append(&extensions_to_enable, vk.KHR_DEFERRED_HOST_OPERATIONS_EXTENSION_NAME)
        }
        append(&extensions_to_enable, vk.KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME)
        if api_version >= vk.API_VERSION_1_1 && api_version < vk.API_VERSION_1_2 {
            append(&extensions_to_enable, vk.KHR_BUFFER_DEVICE_ADDRESS_EXTENSION_NAME)
        }
        if has_features(required_features, {.Ray_Query}) {
            append(&extensions_to_enable, vk.KHR_RAY_QUERY_EXTENSION_NAME)
        }
        if has_features(required_features, {.Ray_Tracing_Pipelines}) {
            if api_version < vk.API_VERSION_1_2 {
                append(&extensions_to_enable, vk.KHR_SPIRV_1_4_EXTENSION_NAME)
            }
            append(&extensions_to_enable, vk.KHR_RAY_TRACING_PIPELINE_EXTENSION_NAME)
        }
        if has_features(required_features, {.Ray_Hit_Vertex_Return}) {
            append(&extensions_to_enable, vk.KHR_RAY_TRACING_POSITION_FETCH_EXTENSION_NAME)
        }
    }

    // VK_EXT_mesh_shader covers mesh shaders, point outputs and multiview mesh
    // output, and requires SPIR-V 1.4 on Vulkan 1.1.
    if has_any_features(
        required_features,
        {.Mesh_Shader, .Mesh_Shader_Points, .Mesh_Shader_Multiview},
    ) {
        if api_version < vk.API_VERSION_1_2 {
            append(&extensions_to_enable, vk.KHR_SPIRV_1_4_EXTENSION_NAME)
        }
        append(&extensions_to_enable, vk.EXT_MESH_SHADER_EXTENSION_NAME)
    }

    if has_features(required_features, {.Vulkan_Google_Display_Timing}) {
        append(&extensions_to_enable, vk.GOOGLE_DISPLAY_TIMING_EXTENSION_NAME)
    }

    // VK_KHR_portability_subset is required on Apple when the device exposes it.
    if vk_has_extension(available_extensions, vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME)
    }

    // VK_EXT_texture_compression_astc_hdr (core in Vulkan 1.3).
    if api_version < vk.API_VERSION_1_3 &&
       has_features(required_features, {.Texture_Compression_Astc_Hdr}) &&
       vk_has_extension(available_extensions, vk.EXT_TEXTURE_COMPRESSION_ASTC_HDR_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.EXT_TEXTURE_COMPRESSION_ASTC_HDR_EXTENSION_NAME)
    }

    // VK_KHR_shader_atomic_int64 (core in Vulkan 1.2).
    if api_version < vk.API_VERSION_1_2 &&
       (has_features(required_features, {.Shader_Int64_Atomic_Min_Max}) ||
               has_features(required_features, {.Shader_Int64_Atomic_All_Ops})) &&
       vk_has_extension(available_extensions, vk.KHR_SHADER_ATOMIC_INT64_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.KHR_SHADER_ATOMIC_INT64_EXTENSION_NAME)
    }

    // VK_EXT_shader_image_atomic_int64.
    if has_features(required_features, {.Texture_Int64_Atomic}) &&
       vk_has_extension(available_extensions, vk.EXT_SHADER_IMAGE_ATOMIC_INT64_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.EXT_SHADER_IMAGE_ATOMIC_INT64_EXTENSION_NAME)
    }

    // VK_EXT_shader_atomic_float.
    if has_features(required_features, {.Shader_Float32_Atomic}) &&
       vk_has_extension(available_extensions, vk.EXT_SHADER_ATOMIC_FLOAT_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.EXT_SHADER_ATOMIC_FLOAT_EXTENSION_NAME)
    }

    // VK_KHR_fragment_shader_barycentric. Vulkan bundles barycentrics and
    // per-vertex attributes under the same feature.
    if (has_features(required_features, {.Shader_Barycentrics}) ||
           has_features(required_features, {.Shader_Per_Vertex})) &&
       vk_has_extension(available_extensions, vk.KHR_FRAGMENT_SHADER_BARYCENTRIC_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.KHR_FRAGMENT_SHADER_BARYCENTRIC_EXTENSION_NAME)
    }

    // VK_KHR_cooperative_matrix.
    if has_features(required_features, {.Cooperative_Matrix}) &&
       vk_has_extension(available_extensions, vk.KHR_COOPERATIVE_MATRIX_EXTENSION_NAME) {
        append(&extensions_to_enable, vk.KHR_COOPERATIVE_MATRIX_EXTENSION_NAME)
    }

    // Some feature combinations pull the same dependency extension through
    // several paths (for example ray tracing and mesh shading both request
    // SPIR-V 1.4 on older devices). Drop duplicates before device creation.
    unique_extension_count := 0
    for extension in extensions_to_enable {
        duplicate := false
        for existing in extensions_to_enable[:unique_extension_count] {
            if existing == extension {
                duplicate = true
                break
            }
        }
        if !duplicate {
            extensions_to_enable[unique_extension_count] = extension
            unique_extension_count += 1
        }
    }
    resize(&extensions_to_enable, unique_extension_count)

    // Highest SPIR-V version accepted by this logical device. Vulkan core
    // versions imply SPIR-V 1.0, 1.3, 1.5 and 1.6 respectively; older devices
    // can additionally enable SPIR-V 1.4 through VK_KHR_spirv_1_4.
    max_spirv_minor: u8 = 0
    switch {
    case api_version >= vk.API_VERSION_1_3:
        max_spirv_minor = 6
    case api_version >= vk.API_VERSION_1_2:
        max_spirv_minor = 5
    case api_version >= vk.API_VERSION_1_1:
        max_spirv_minor = 3
    }
    if api_version < vk.API_VERSION_1_2 {
        for extension in extensions_to_enable {
            if extension == vk.KHR_SPIRV_1_4_EXTENSION_NAME && max_spirv_minor < 4 {
                max_spirv_minor = 4
            }
        }
    }
    impl.max_spirv_major = 1
    impl.max_spirv_minor = max_spirv_minor

    // Core Vulkan 1.0 features that follow the adapter's downlevel set. The
    // requested-only flags are filled again by `vk_fill_device_features`.
    features_to_enable := VK_Physical_Device_Features {
        core = {
            robustBufferAccess        = b32(adapter_impl.caps.robust_buffer_access),
            imageCubeArray            = .Cube_Array_Textures in adapter_impl.dl_features,

            independentBlend          = .Independent_Blend in adapter_impl.dl_features,
            sampleRateShading         = .Multisampled_Shading in adapter_impl.dl_features,
            multiDrawIndirect         = adapter_impl.vk_features.multiDrawIndirect,
            drawIndirectFirstInstance = b32(
                has_features(required_features, {.Indirect_First_Instance}),
            ),
            samplerAnisotropy         = .Anisotropic_Filtering in adapter_impl.dl_features,
            fragmentStoresAndAtomics  = .Fragment_Writable_Storage in adapter_impl.dl_features,
        },
    }

    // Required features
    pnext_chain := make([dynamic]^vk.BaseOutStructure, ta)

    // Populate every feature struct the adapter supports and the application
    // asked for.
    vk_fill_device_features(
        &features_to_enable,
        required_features,
        &adapter_impl.vk_features,
        adapter_impl.caps.robust_buffer_access,
    )

    features2 := vk.PhysicalDeviceFeatures2 {
        sType    = .PHYSICAL_DEVICE_FEATURES_2,
        features = features_to_enable.core,
    }
    append(&pnext_chain, cast(^vk.BaseOutStructure)&features2)

    if needs_bindless {
        // Update-after-bind descriptors cover every binding type a WebGPU bind
        // group can contain. Partially bound arrays stay optional so devices
        // that only need full binding arrays avoid that requirement.
        needs_partially_bound := has_features(required_features, {.Partially_Bound_Binding_Array})
        features_to_enable.descriptor_indexing = vk.PhysicalDeviceDescriptorIndexingFeaturesEXT {
            sType                                         =
                .PHYSICAL_DEVICE_DESCRIPTOR_INDEXING_FEATURES,
            shaderUniformBufferArrayNonUniformIndexing    = true,
            shaderSampledImageArrayNonUniformIndexing     = true,
            shaderStorageImageArrayNonUniformIndexing     = true,
            shaderStorageBufferArrayNonUniformIndexing    = true,
            descriptorBindingUniformBufferUpdateAfterBind = true,
            descriptorBindingSampledImageUpdateAfterBind  = true,
            descriptorBindingStorageImageUpdateAfterBind  = true,
            descriptorBindingStorageBufferUpdateAfterBind = true,
            descriptorBindingPartiallyBound               = b32(needs_partially_bound),
            runtimeDescriptorArray                        = true,
        }
        append(&pnext_chain, cast(^vk.BaseOutStructure)&features_to_enable.descriptor_indexing)
    }

    // VK_KHR_uniform_buffer_standard_layout (core in Vulkan 1.2). Required by
    // SPIR-V uniform blocks containing arrays with stride 4, such as the
    // buffer-view lowering. Enable it whenever the adapter exposes it.
    if f, feature_ok := adapter_impl.vk_features.uniform_buffer_standard_layout.?;
       feature_ok && f.uniformBufferStandardLayout {
        features_to_enable.uniform_buffer_standard_layout =
            vk.PhysicalDeviceUniformBufferStandardLayoutFeatures {
                sType                       =
                    .PHYSICAL_DEVICE_UNIFORM_BUFFER_STANDARD_LAYOUT_FEATURES,
                uniformBufferStandardLayout = true,
            }
        append(
            &pnext_chain,
            cast(^vk.BaseOutStructure)&features_to_enable.uniform_buffer_standard_layout,
        )
    }

    // VK_KHR_timeline_semaphore (core in Vulkan 1.2) is enabled from the
    // adapter capability so queue submissions can use timeline semaphores.
    if api_version >= vk.API_VERSION_1_2 ||
       vk_has_extension(available_extensions, vk.KHR_TIMELINE_SEMAPHORE_EXTENSION_NAME) {
        features_to_enable.timeline_semaphore = vk.PhysicalDeviceTimelineSemaphoreFeaturesKHR {
                sType             = .PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES,
                timelineSemaphore = b32(adapter_impl.caps.timeline_semaphores),
            }
        append(&pnext_chain, cast(^vk.BaseOutStructure)&features_to_enable.timeline_semaphore)
    }

    // VK_KHR_shader_draw_parameters (core in Vulkan 1.1). Required by any
    // shader that reads `InstanceIndex`/`VertexIndex` draw parameters, which
    // makes the SPIR-V declare the `DrawParameters` capability.
    if has_features(required_features, {.Shader_Draw_Index}) {
        features_to_enable.shader_draw_parameters = vk.PhysicalDeviceShaderDrawParametersFeatures {
                sType                = .PHYSICAL_DEVICE_SHADER_DRAW_PARAMETERS_FEATURES,
                shaderDrawParameters = true,
            }
    }

    // Chain every feature struct filled above. Only structs present in the
    // `Maybe` fields contribute to the chain, so disabled features are absent
    // rather than chained with a false bit.
    if feature, feature_ok := &features_to_enable.image_robustness.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.robustness2.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.multiview.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.sampler_ycbcr_conversion.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.astc_hdr.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.shader_float16_int8.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable._16bit_storage.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.zero_initialize_workgroup_memory.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.acceleration_structure.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.buffer_device_address.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.ray_query.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.ray_tracing_pipeline.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.shader_atomic_int64.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.position_fetch.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.shader_image_atomic_int64.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.shader_atomic_float.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.subgroup_size_control.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.maintenance4.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.maintenance5.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.mesh_shader.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.shader_integer_dot_product.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.shader_barycentrics.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.portability_subset.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.cooperative_matrix.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.vulkan_memory_model.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.shader_draw_parameters.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.variable_pointers.?; feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }
    if feature, feature_ok := &features_to_enable.shader_uniform_buffer_unsized_array.?;
       feature_ok {
        append(&pnext_chain, cast(^vk.BaseOutStructure)feature)
    }

    // Pick the queue family for the device. Presentation takes precedence when
    // the adapter supplied a compatible surface; otherwise use graphics.
    default_family_index := adapter_impl.graphics_family
    if adapter_impl.has_present_family {
        default_family_index = adapter_impl.present_family
    }
    if default_family_index == vk.QUEUE_FAMILY_IGNORED {
        log.error("VULKAN: adapter has no usable queue family")
        return
    }
    default_queue_priority: f32 = 1.0

    // Create one queue for now; additional queues are added through the queue
    // resource table as the application requests them.
    queue_create_info: vk.DeviceQueueCreateInfo = {
            sType            = .DEVICE_QUEUE_CREATE_INFO,
            queueFamilyIndex = default_family_index,
            queueCount       = 1,
            pQueuePriorities = &default_queue_priority,
        }

    device_create_info := vk.DeviceCreateInfo {
            sType                   = .DEVICE_CREATE_INFO,
            queueCreateInfoCount    = 1,
            pQueueCreateInfos       = &queue_create_info,
            enabledExtensionCount   = u32(len(extensions_to_enable)),
            ppEnabledExtensionNames = raw_data(extensions_to_enable),
        }

    // Save the selected family's flags before initializing the queue wrapper.
    impl.queue_flags = adapter_impl.vk_queue_families[default_family_index].queueFlags

    vk_setup_pnext_chain(&device_create_info, pnext_chain[:])

    res := vk.CreateDevice(
        adapter_impl.vk_physical_device,
        &device_create_info,
        nil,
        &impl.vk_device,
    )
    if res != .SUCCESS {
        // No device handle exists yet, so this reports through the log rather
        // than through a device's error scopes.
        vk_try(nil, res, "vkCreateDevice", loc)
        return
    }

    // Load the device-level function table now that the handle exists.
    vk.load_proc_addresses_device_vtable(impl.vk_device, &impl.fp)
    impl.fp.vk_device = impl.vk_device

    // A shared device cache lets pipelines reuse compiled code. Failure is
    // non-fatal: VK_NULL_HANDLE is a valid pipeline-cache argument.
    cache_info := vk.PipelineCacheCreateInfo {
        sType = .PIPELINE_CACHE_CREATE_INFO,
    }
    if impl.fp.CreatePipelineCache(impl.vk_device, &cache_info, nil, &impl.pipeline_cache) !=
       .SUCCESS {
        log.debug("VULKAN: vkCreatePipelineCache failed; pipelines are created uncached")
        impl.pipeline_cache = {}
    }

    device_impl := impl
    init_ref(device_impl)
    device_out := Device(device_impl)

    // For use with empty pipeline layouts. These are shared by pipelines that
    // do not bind descriptors or push constants.
    vk_create_empty_pipeline_layout :: proc(fp: ^VK_Device_VTable) -> vk.PipelineLayout {
        layout_create_info := vk.PipelineLayoutCreateInfo {
            sType                  = .PIPELINE_LAYOUT_CREATE_INFO,
            setLayoutCount         = 0,
            pSetLayouts            = nil,
            pushConstantRangeCount = 0,
            pPushConstantRanges    = nil,
        }
        layout: vk.PipelineLayout
        vk_check(fp.CreatePipelineLayout(fp.vk_device, &layout_create_info, nil, &layout))
        return layout
    }

    device_impl.vk_empty_pipeline_layout = vk_create_empty_pipeline_layout(&device_impl.fp)

    // Create empty layouts
    vk_create_empty_descriptor_set_layout :: proc(fp: ^VK_Device_VTable) -> vk.DescriptorSetLayout {
        vk_info := vk.DescriptorSetLayoutCreateInfo {
            sType        = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
            bindingCount = 0,
            pBindings    = nil,
        }
        layout: vk.DescriptorSetLayout
        vk_check(fp.CreateDescriptorSetLayout(fp.vk_device, &vk_info, nil, &layout))
        return layout
    }

    device_impl.vk_empty_descriptor_set_layout = vk_create_empty_descriptor_set_layout(
        &device_impl.fp,
    )

    // Determine whether the allocator may use buffer device addresses. The
    // feature was enabled earlier in the pNext chain when requested.
    buffer_device_address_enabled := false
    if feature, feature_ok := features_to_enable.buffer_device_address.?; feature_ok {
        buffer_device_address_enabled = bool(feature.bufferDeviceAddress)
    }

    // Create the memory allocator selected by the compile-time `USE_VMA` config
    // (on by default). VMA is used when enabled; otherwise the internal
    // allocator handles allocations.
    when USE_VMA {
        log.debug("VULKAN: using Vulkan Memory Allocator (VMA)")

        // Initializes a subset of Vulkan functions required by VMA
        vma_vulkan_functions := vma.create_device_vulkan_functions(device_impl.fp)

        vma_create_info: vma.AllocatorCreateInfo = {
            instance         = instance_impl.vk_instance,
            physicalDevice   = adapter_impl.vk_physical_device,
            device           = device_impl.vk_device,
            pVulkanFunctions = &vma_vulkan_functions,
            vulkanApiVersion = min(
                instance_impl.instance_version,
                adapter_impl.vk_properties.apiVersion,
            ),
        }
        if buffer_device_address_enabled {
            vma_create_info.flags = {.BUFFER_DEVICE_ADDRESS}
        }

        // Create the VMA (Vulkan Memory Allocator)
        vk_check(vma.CreateAllocator(vma_create_info, &device_impl.vma_allocator))
    } else {
        log.debug("VULKAN: using internal GPU Allocator")

        // Initializes a subset of Vulkan functions required by the GPu allocator
        gpu_vulkan_functions := gpua.create_device_vulkan_functions(device_impl.fp)

        allocator_desc := gpua.VK_Allocator_Create_Desc {
            physical_device       = adapter_impl.vk_physical_device,
            device                = device_impl.vk_device,
            allocation_sizes      = gpua.DEFAULT_ALLOCATION_SIZES,
            vulkan_functions      = gpu_vulkan_functions,
            buffer_device_address = buffer_device_address_enabled,
        }

        when ODIN_DEBUG {
            allocator_desc.debug_settings = {
                log_memory_information = true,
                log_leaks_on_shutdown  = true,
                log_frees              = false,
            }
        }

        gpua.vk_allocator_init(
            &device_impl.gpu_allocator,
            allocator_desc,
            device_impl.allocator,
            loc,
        )
    }

    // Set default graphics queue and the submission context that records and
    // tracks work on it.
    vk_queue_init(&device_impl.queue, default_family_index, device_out)

    vk_submit_context_init(
        &device_impl.submitter,
        device_out,
        default_family_index,
        device_impl.allocator,
    )

    // Size the descriptor pools from the adapter's update-after-bind limit so a
    // bindless pipeline can allocate all of its descriptors up front.
    max_update_after_bind: u32
    if prop, prop_ok := adapter_impl.vk_properties.descriptor_indexing.?; prop_ok {
        max_update_after_bind = prop.maxUpdateAfterBindDescriptorsInAllPools
    }
    vk_descriptor_allocator_init(
        &device_impl.descriptor,
        device_out,
        max_update_after_bind,
        device_impl.allocator,
    )

    vk_deferred_init(
        &device_impl.deferred,
        device_out,
        device_impl.vma_allocator,
        &device_impl.gpu_allocator,
        device_impl.allocator,
    )

    // Set default allocator for the framebuffer and render-pass caches. The
    // framebuffer cache is owned by each submit-context slot.
    device_impl.render_pass_cache.allocator = device_impl.allocator

    // Initialize the sampler cache, label store and every resource table. The
    // tables start empty and are populated as resources are created.
    vk_sampler_cache_init(
        &device_impl.sampler_cache,
        device_out,
        adapter_impl.vk_properties.limits.maxSamplerAllocationCount,
        device_impl.allocator,
    )

    vk_label_store_init(&device_impl.labels, device_impl.allocator)

    // Initialize resources
    dhm_init(&device_impl.bind_groups, device_impl.allocator)
    dhm_init(&device_impl.blas_s, device_impl.allocator)
    dhm_init(&device_impl.tlas_s, device_impl.allocator)
    dhm_init(&device_impl.bind_group_layouts, device_impl.allocator)
    dhm_init(&device_impl.buffers, device_impl.allocator)
    dhm_init(&device_impl.command_buffers, device_impl.allocator)
    dhm_init(&device_impl.command_encoders, device_impl.allocator)
    dhm_init(&device_impl.compute_passes, device_impl.allocator)
    dhm_init(&device_impl.compute_pipelines, device_impl.allocator)
    dhm_init(&device_impl.ray_tracing_pipelines, device_impl.allocator)
    dhm_init(&device_impl.ray_tracing_passes, device_impl.allocator)
    dhm_init(&device_impl.pipeline_layouts, device_impl.allocator)
    dhm_init(&device_impl.queues, device_impl.allocator)
    dhm_init(&device_impl.render_passes, device_impl.allocator)
    dhm_init(&device_impl.render_pipelines, device_impl.allocator)
    dhm_init(&device_impl.samplers, device_impl.allocator)
    dhm_init(&device_impl.render_bundles, device_impl.allocator)
    dhm_init(&device_impl.render_bundle_encoders, device_impl.allocator)
    dhm_init(&device_impl.query_sets, device_impl.allocator)
    dhm_init(&device_impl.shader_modules, device_impl.allocator)
    dhm_init(&device_impl.texture_views, device_impl.allocator)
    dhm_init(&device_impl.textures, device_impl.allocator)

    // Track destroyed query sets separately because recorded command buffers
    // may still reference their handles during validation.
    device_impl.destroyed_query_sets = make(map[Query_Set]bool, device_impl.allocator)

    // Initialize dependency tracking and the adapter reference that keeps the
    // physical-device cache alive for this device.
    device_tracker_init(
        &device_impl.trackers,
        device_impl.allocator,
        VK_BUFFER_ORDERED_USES_MASK,
        VK_TEXTURE_ORDERED_USES_MASK,
    )

    tracker_index_allocators_init(&device_impl.tracker_indices, device_impl.allocator)

    vk_adapter_add_ref(adapter, loc)

    return device_out, true
}

/*
Casts a `Device` handle back to its Vulkan implementation.

Panics when `device` is `nil`, which catches handle mix-ups before they reach a
Vulkan call with an invalid dispatchable handle.

Inputs:

- `device`: Device handle to cast.

Returns:

- The `VK_Device_Impl` behind `device`.

Note:

- Panics when `device` is `nil`, catching handle mix-ups before they
  reach a Vulkan call with an invalid dispatchable handle.
*/
@(require_results)
vk_device_get_impl :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> ^VK_Device_Impl {
    // Reject null handles before casting.
    assert_contextless(device != nil, "invalid device", loc)
    return cast(^VK_Device_Impl)device
}

/*
Returns the limits accepted when the device was created.

The result is a plain copy, so callers can compare or store it without keeping
a reference to the device implementation.

Inputs:

- `device`: Device whose creation-time limits are queried.

Returns:

- A copy of the `Limits` accepted when `device` was created.
*/
vk_device_get_limits :: proc(device: Device, loc := #caller_location) -> Limits {
    impl := vk_device_get_impl(device, loc)
    return impl.limits
}

/*
Reports whether `feature` was enabled when the device was created.

The device's feature list is kept sorted, so this lookup is a binary search.

Inputs:

- `device`: Device whose feature list is searched.
- `feature`: Feature to look for.

Returns:

- `true` when `feature` was enabled at device creation; `false`
  otherwise.

Note:

- The enabled feature list is kept sorted, so the lookup is a binary
  search.
*/
vk_device_has_feature :: proc(
    device: Device,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    impl := vk_device_get_impl(device, loc)
    // The enabled feature list is sorted at creation, so a binary search suffices.
    _, found := slice.binary_search(impl.features[:], feature)
    return found
}

/*
Returns the adapter that created `device`.

Inputs:

- `device`: Device whose creator adapter is queried.

Returns:

- The `Adapter` that created `device`.
*/
vk_device_get_adapter :: proc(device: Device, loc := #caller_location) -> Adapter {
    impl := vk_device_get_impl(device, loc)
    return impl.adapter
}

/*
Returns the instance that owns the device's adapter.

Inputs:

- `device`: Device whose owning instance is queried.

Returns:

- The `Instance` that owns the device's adapter.
*/
vk_device_get_instance :: proc(device: Device, loc := #caller_location) -> Instance {
    impl := vk_device_get_impl(device, loc)
    return impl.instance
}

/*
Returns the sorted feature list enabled on `device`.

The slice is owned by the device and remains valid until the device is
released.

Inputs:

- `device`: Device whose enabled features are queried.

Returns:

- The sorted slice of features enabled on `device`.

Note:

- The returned slice is owned by the device and remains valid until
  the device is released.
*/
vk_device_get_features :: proc(device: Device, loc := #caller_location) -> Features {
    impl := vk_device_get_impl(device, loc)
    return impl.features
}

/*
Creates a bind group through `vk_create_bind_group`.

Inputs:

- `device`: Device that will own the bind group.
- `descriptor`: Bind group descriptor to resolve against its layout.

Returns:

- A new `Bind_Group` handle, or `{}` when validation or allocation
  fails.
*/
vk_device_create_bind_group :: vk_create_bind_group

/*
Creates a bind group layout through `vk_create_bind_group_layout`.

Inputs:

- `device`: Device that will own the layout.
- `descriptor`: Layout descriptor.
- `entries`: Binding entries for the layout.

Returns:

- A new `Bind_Group_Layout` handle, or `{}` when validation or
  creation fails.
*/
vk_device_create_bind_group_layout :: vk_create_bind_group_layout

/*
Creates a buffer through `vk_create_buffer`.

Inputs:

- `device`: Device that will own the buffer.
- `descriptor`: Resolved buffer descriptor from the core path.

Returns:

- A new `Buffer` handle, or `{}` when allocation fails.
*/
vk_device_create_buffer :: vk_create_buffer

/*
Creates a command encoder through `vk_create_command_encoder`.

Inputs:

- `device`: Device that will own the encoder.
- `descriptor`: Encoder descriptor providing the label.

Returns:

- A live `Command_Encoder` handle.
*/
vk_device_create_command_encoder :: vk_create_command_encoder

/*
Creates a compute pipeline through `vk_create_compute_pipeline`.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Compute pipeline description to validate and create.

Returns:

- The new `Compute_Pipeline` handle, or `{}` when validation or
  creation fails.
*/
vk_device_create_compute_pipeline :: vk_create_compute_pipeline

/*
Starts asynchronous compute pipeline creation through
`vk_create_compute_pipeline_async`.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Compute pipeline description to create.
- `callback_info`: Optional callback and user data for the result.

Returns:

- An empty `Future`; creation completes synchronously in this
  backend.
*/
vk_device_create_compute_pipeline_async :: vk_create_compute_pipeline_async

/*
Creates a pipeline layout through `vk_create_pipeline_layout`.

Inputs:

- `device`: Device that will own the layout.
- `descriptor`: Pipeline layout description including group layouts.

Returns:

- The new `Pipeline_Layout` handle, or `{}` when validation or
  creation fails.
*/
vk_device_create_pipeline_layout :: vk_create_pipeline_layout

/*
Creates a query set through `vk_create_query_set`.

The wrapper exists so the public device procedure can carry the
`require_results` attribute while forwarding the arguments and caller location.

Inputs:

- `device`: Device that will own the query set.
- `descriptor`: Query set descriptor.
- `resolved`: Resolved query count and query type.

Returns:

- A new `Query_Set` handle, or `{}` when validation or pool creation
  fails.
*/
@(require_results)
vk_device_create_query_set :: proc(
    device: Device,
    descriptor: Query_Set_Descriptor,
    resolved: _Query_Set_Descriptor_Impl,
    loc := #caller_location,
) -> Query_Set {
    return vk_create_query_set(device, descriptor, resolved, loc)
}

/*
Creates a render bundle encoder through `vk_create_render_bundle_encoder`.

The wrapper forwards the arguments and caller location while keeping the
`require_results` attribute on the public device procedure.

Inputs:

- `device`: Device that will own the encoder.
- `descriptor`: Bundle encoder descriptor.
- `resolved`: Resolved color targets and sample count.

Returns:

- A new `Render_Bundle_Encoder` handle.
*/
@(require_results)
vk_device_create_render_bundle_encoder :: proc(
    device: Device,
    descriptor: Render_Bundle_Encoder_Descriptor,
    resolved: _Render_Bundle_Encoder_Descriptor_Impl,
    loc := #caller_location,
) -> Render_Bundle_Encoder {
    return vk_create_render_bundle_encoder(device, descriptor, resolved, loc)
}

/*
Creates a render pipeline through `vk_create_render_pipeline`.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Render pipeline description to validate and create.

Returns:

- The new `Render_Pipeline`, or `{}` when validation or creation
  fails.
*/
vk_device_create_render_pipeline :: vk_create_render_pipeline

/*
Starts asynchronous render pipeline creation through
`vk_create_render_pipeline_async`.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Render pipeline description to create.
- `callback_info`: Optional callback and user data for the result.

Returns:

- An empty, already-complete `Future`.
*/
vk_device_create_render_pipeline_async :: vk_create_render_pipeline_async

/*
Creates a sampler through `vk_create_sampler`.

Inputs:

- `device`: Device that will own the sampler.
- `descriptor`: Sampler descriptor.
- `resolved`: Resolved sampler state and anisotropy limits.

Returns:

- A new `Sampler` handle, or `{}` when validation or cache creation
  fails.
*/
vk_device_create_sampler :: vk_create_sampler

/*
Creates a shader module from SPIR-V through `vk_create_shader_module_spirv`.

Inputs:

- `device`: Device that will own the shader module.
- `descriptor`: SPIR-V words, label and entry-point metadata.

Returns:

- A new `Shader_Module` handle, or `{}` when creation fails.
*/
vk_device_create_shader_module_spirv :: vk_create_shader_module_spirv

/*
Creates a shader module from WGSL through `vk_create_shader_module`.

Inputs:

- `device`: Device that will own the shader module.
- `descriptor`: Shader source and label.

Returns:

- A new `Shader_Module` handle, or `{}` when creation fails.
*/
vk_device_create_shader_module :: vk_create_shader_module

/*
Creates a trusted WGSL shader module through `vk_create_shader_module_trusted`.

Inputs:

- `device`: Device that will own the shader module.
- `descriptor`: Shader source and label.
- `runtime_checks`: Requested runtime-check flags; ignored here.

Returns:

- A new `Shader_Module` handle, or `{}` when creation fails.

Note:

- This backend has no translator-side runtime-check instrumentation,
  so `runtime_checks` is accepted for API compatibility only.
*/
vk_device_create_shader_module_trusted :: vk_create_shader_module_trusted

/*
Creates a texture through `vk_create_texture`.

Inputs:

- `device`: Device that will own the texture.
- `descriptor`: Resolved texture descriptor.

Returns:

- A new `Texture` handle, or `{}` when creation fails.
*/
vk_device_create_texture :: vk_create_texture

/*
Marks the device as destroyed and notifies its lost-device future.

Repeated calls are ignored. This does not tear down Vulkan resources; callers
release those through `device_release`.

Inputs:

- `device`: Device to mark as destroyed.

Note:

- Repeated calls are ignored; this does not tear down Vulkan resources.
*/
vk_device_destroy :: proc(device: Device, loc := #caller_location) {
    impl := vk_device_get_impl(device, loc)
    // Ignore repeated destroy calls; the lost path must run only once.
    if impl.destroyed {
        return
    }
    impl.destroyed = true
    vk_device_note_lost(device, .Destroyed, "", loc)
}

/*
Builds an `Adapter_Info` for the adapter that created `device`.

The returned strings are allocated with `allocator` and should be freed with
`adapter_info_free_members` using the same allocator. Vulkan information
retrieval is synchronous here, so the status is always `.Success`.

Inputs:

- `device`: Device whose adapter information is queried.
- `allocator`: Allocator for the returned strings.

Returns:

- `info`: Adapter information built for the device's adapter.
- `status`: Always `.Success` because Vulkan retrieval is synchronous.

Note:

- The returned strings are allocated with `allocator` and should be freed with
  `adapter_info_free_members` using the same allocator.
*/
vk_device_get_adapter_info :: proc(
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    info: Adapter_Info,
    status: Status,
) {
    impl := vk_device_get_impl(device, loc)
    return adapter_get_info(impl.adapter, allocator, loc), .Success
}

/*
Runs the callback attached to a resolved lost-device future.

The callback receives a pointer to a local copy of the device handle so it can
observe the handle without mutating the future's stored userdata.

Inputs:

- `userdata`: Future payload for the lost-device future.

Note:

- The callback receives a pointer to a local copy of the device handle
  so it can observe the handle without mutating stored userdata.
- Other future payload variants are unreachable.
*/
vk_device_lost_resolve :: proc(userdata: Future_Data) {
    // Only lost-device futures are resolved through this entry point.
    #partial switch data in userdata {
    case Future_Data_For_Lost_Device:
        // Pass a local copy of the handle so the callback cannot mutate stored data.
        if data.callback_info.callback != nil {
            device := data.device
            data.callback_info.callback(
                &device,
                data.reason,
                data.message,
                data.callback_info.userdata1,
                data.callback_info.userdata2,
            )
        }
    case:
        unreachable()
    }
}

/*
Waits until the device is lost or `timeout_ns` elapses.

The wait is coordinated through the instance's future condition variable, so a
normal device-destroy or driver-loss notification wakes every waiter. A zero
timeout polls once, while `max(u64)` waits without a deadline.

Inputs:

- `userdata`: Future payload identifying the device and lost-state future.
- `timeout_ns`: Wait budget in nanoseconds, or `max(u64)` for no timeout.

Returns:

- `true` once the device is lost, or `false` when the timeout expires first.
*/
vk_device_lost_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Lost_Device:
        impl := vk_device_get_impl(data.device)
        adapter_impl := vk_adapter_get_impl(impl.adapter)
        instance_impl := _instance_get_internal_impl(adapter_impl.instance)

        sync.guard(&instance_impl.future_mtx)
        // Fast path when the device already went lost.
        if impl.lost {
            return true
        }
        // Zero timeout is a pure poll.
        if timeout_ns == 0 {
            return false
        }
        start := time.tick_now()

        for !impl.lost {
            // Infinite wait avoids computing elapsed time.
            if timeout_ns == max(u64) {
                sync.cond_wait(&instance_impl.future_cond, &instance_impl.future_mtx)
                continue
            }
            elapsed := u64(time.tick_since(start))
            if elapsed >= timeout_ns {
                return false
            }
            remaining := timeout_ns - elapsed
            if !sync.cond_wait_with_timeout(
                &instance_impl.future_cond,
                &instance_impl.future_mtx,
                time.Duration(remaining),
            ) {
                return impl.lost
            }
        }
        return true
    }
    return true
}

/*
Records that the device was lost and resolves its pending lost-device future.

Loss is recorded once; later calls with a different reason are ignored. The
future leaves the instance map under the future lock, then its callback runs
after unlocking so callbacks may safely call back into the API.

Inputs:

- `device`: Device entering the lost state.
- `reason`: Why the device was lost.
- `message`: Diagnostic text forwarded to the callback; empty when none.

Note:

- Only the first loss notification is delivered; the future callback
  runs after `future_mtx` is released.
*/
vk_device_note_lost :: proc(
    device: Device,
    reason: Device_Lost_Reason,
    message: string,
    loc := #caller_location,
) {
    impl := vk_device_get_impl(device, loc)

    adapter_impl := vk_adapter_get_impl(impl.adapter, loc)
    instance_impl := _instance_get_internal_impl(adapter_impl.instance, loc)

    pending: Future_Impl
    have_pending := false
    {
        sync.guard(&instance_impl.future_mtx)
        // Only the first loss notification is delivered.
        if impl.lost {
            return
        }
        impl.lost = true

        if impl.lost_future_id != 0 {
            if p, ok := instance_impl.pending_futures[impl.lost_future_id]; ok {
                p.ready = true
                // Preserve the callback registered for this future, but fill in
                // the loss reason and message supplied by the caller.
                p.userdata = Future_Data_For_Lost_Device {
                    device        = device,
                    reason        = reason,
                    message       = message,
                    callback_info = p.userdata.(Future_Data_For_Lost_Device).callback_info,
                }
                pending = p
                have_pending = true
                delete_key(&instance_impl.pending_futures, impl.lost_future_id)
            }
            impl.lost_future_id = 0
        }
    }
    // Callbacks may call back into the API; never run them under future_mtx.
    if have_pending {
        if pending.resolve != nil {
            pending.resolve(pending.userdata)
        }
        sync.cond_broadcast(&instance_impl.future_cond)
    }
}

/*
Returns a future that resolves when `device` is lost or destroyed.

The first call registers one pending future on the owning instance and stores
its id on the device; later calls return the same future while the device is
alive. Once the device is already lost, an empty future is returned.

Inputs:

- `device`: Device to observe.

Returns:

- A pending lost-device `Future`, or `{}` when the device is already lost.
*/
vk_device_get_lost_future :: proc(device: Device, loc := #caller_location) -> Future {
    impl := vk_device_get_impl(device, loc)

    adapter_impl := vk_adapter_get_impl(impl.adapter, loc)
    instance := adapter_impl.instance
    instance_impl := _instance_get_internal_impl(instance, loc)

    // Snapshot the callback under the device state lock before entering the
    // instance future lock.
    lost_callback_info: Device_Lost_Callback_Info
    {
        sync.shared_guard(&impl.state_mtx)
        lost_callback_info = impl.lost_callback_info
    }

    sync.guard(&instance_impl.future_mtx)
    // A lost device cannot register another pending future.
    if impl.lost {
        return {}
    }
    // Reuse the existing future id while the device is still alive.
    if impl.lost_future_id != 0 {
        return {id = impl.lost_future_id}
    }

    // Allocate an instance-wide future id and register the lost handler.
    id := _instance_alloc_future_id(instance, loc)
    instance_impl.pending_futures[id] = {
        resolve = vk_device_lost_resolve,
        wait = vk_device_lost_wait,
        userdata = Future_Data_For_Lost_Device {
            device        = device,
            reason        = .Unknown,
            message       = "",
            callback_info = lost_callback_info,
        },
        poll = true,
        ready = false,
    }
    impl.lost_future_id = id
    return {id = id}
}

/*
Creates a handle for the default queue and applies its configured label.

Each call allocates a queue wrapper in the device's queue table and wraps it in
a new `Queue` handle. The queue itself shares the device's single Vulkan queue
family and submission context.

Inputs:

- `device`: Device that owns the queue table.

Returns:

- A new `Queue` handle owning a queue table entry; each call allocates
  another handle.
*/
@(require_results)
vk_device_get_queue :: proc(device: Device, loc := #caller_location) -> Queue {
    impl := vk_device_get_impl(device, loc)
    // Each call publishes a new wrapper around the device's default queue.
    _, queue_handle := add_impl(&impl.queues, VK_Queue_Impl {
        device = device,
    })
    queue := new_handle(Queue, device, queue_handle)
    // Copy the descriptor's default queue label onto the new handle.
    if impl.default_queue_label != "" {
        vk_queue_set_label(queue, impl.default_queue_label, loc)
    }
    return queue
}

/*
Starts a graphics debugger capture when the backend supports one.

Vulkan has no portable capture entry point here, so this reports failure
without changing device state.

Inputs:

- `device`: Device to start capturing on.

Returns:

- `true` when capture started; always `false` on Vulkan because no
  portable capture entry point is implemented.
*/
vk_device_start_graphics_debugger_capture :: proc(
    device: Device,
    loc := #caller_location,
) -> bool {
    // Vulkan has no portable capture entry point implemented here.
    return false
}

/*
Stops a graphics debugger capture.

Nothing is started by `vk_device_start_graphics_debugger_capture`, so there is
nothing to stop.

Inputs:

- `device`: Device to stop capturing on.

Note:

- No-op because `vk_device_start_graphics_debugger_capture` never
  starts a capture.
*/
vk_device_stop_graphics_debugger_capture :: proc(device: Device, loc := #caller_location) {
    // No capture is ever started, so there is nothing to stop.
}

/*
Returns `.Vulkan` for devices created by this backend.

Inputs:

- `device`: Device whose backend is queried.

Returns:

- `.Vulkan`.
*/
vk_device_backend :: proc(device: Device, loc := #caller_location) -> Backend_Type {
    return .Vulkan
}

/*
Reports whether the device belongs to an embedded platform.

The Vulkan backend only creates standalone devices, so this is always `false`.

Inputs:

- `device`: Device to inspect.

Returns:

- `true` when the device belongs to an embedded platform; always
  `false` for Vulkan, which only creates standalone devices.
*/
@(require_results)
vk_device_is_embedded :: proc(device: Device, loc := #caller_location) -> bool {
    return false
}

/*
Replaces the callback invoked when a future lost-device notification runs.

The callback is copied under `state_mtx`. Futures already requested keep the
callback they captured when they were registered.

Inputs:

- `device`: Device whose lost-device callback is replaced.
- `callback_info`: New callback and user data.

Note:

- The callback is copied under `state_mtx`; futures already requested
  keep the callback captured at registration.
*/
vk_device_set_lost_callback :: proc(
    device: Device,
    callback_info: Device_Lost_Callback_Info,
    loc := #caller_location,
) {
    impl := vk_device_get_impl(device, loc)
    sync.guard(&impl.state_mtx)
    // Store the callback under the device state lock.
    impl.lost_callback_info = callback_info
}

/*
Replaces the callback used for errors not captured by an active error scope.

The callback is copied under `state_mtx` and consulted by the shared error
reporting path.

Inputs:

- `device`: Device whose error callback is replaced.
- `callback_info`: New callback and user data.

Note:

- The callback is copied under `state_mtx` and consulted by the shared
  error reporting path.
*/
vk_device_set_uncaptured_error_callback :: proc(
    device: Device,
    callback_info: Uncaptured_Error_Callback_Info,
    loc := #caller_location,
) {
    impl := vk_device_get_impl(device, loc)
    sync.guard(&impl.state_mtx)
    // Store the callback under the device state lock.
    impl.uncaptured_error_callback = callback_info
}

/*
Returns the device's debug label.

The returned string stays valid until the label is replaced or the device is
released.

Inputs:

- `device`: Device whose label is queried.

Returns:

- The device's current debug label.

Note:

- The string stays valid until the label is replaced or the device is
  released.
*/
vk_device_get_label :: proc(device: Device, loc := #caller_location) -> string {
    impl := vk_device_get_impl(device, loc)
    // Read the label under the shared state lock.
    sync.shared_guard(&impl.state_mtx)
    return impl.label
}

/*
Copies `label` into the device, replacing any previous label.

The new value is cloned before the old label is freed so passing the current
label back in is safe. An empty label clears the stored value. When debug utils
are available, the new label is also attached to the Vulkan device object.

Inputs:

- `device`: Device whose label is replaced.
- `label`: New label; an empty string clears the stored label.

Note:

- The new value is cloned before the old label is freed, so passing
  the current label back in is safe.
- The Vulkan debug-object name is updated best effort when debug utils
  are available.
*/
vk_device_set_label :: proc(device: Device, label: string, loc := #caller_location) {
    impl := vk_device_get_impl(device, loc)
    // Clone before acquiring the lock and freeing the old value so passing the
    // current label back in is safe.
    new_label := label != "" ? strings.clone(label, impl.allocator) : ""
    {
        sync.guard(&impl.state_mtx)
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        impl.label = new_label
    }
    // The Vulkan object name is best effort; the helper skips it when debug
    // utils are unavailable or the label is empty.
    vk_utils_set_debug_object_name(&impl.fp, .DEVICE, uintptr(impl.vk_device), new_label, loc)
}

/*
Increments the device's reference count.

Inputs:

- `device`: Device to retain.

Note:

- Increments the implementation reference count; balance with
  `vk_device_release`.
*/
vk_device_add_ref :: proc(device: Device, loc := #caller_location) {
    impl := vk_device_get_impl(device, loc)
    add_ref(impl, loc)
}

/*
Clears the render-pass and framebuffer caches, deferring Vulkan destruction.

Entries are detached while the cache locks are held, then queued on the
device's deferred-deletion list after unlocking so cache teardown never nests
cache locks inside the deferred queue lock. The caches stay usable for new
entries after the call.

Inputs:

- `device`: Device whose render-pass caches are cleared.

Note:

- Entries are detached under the cache locks and queued for deferred
  deletion after unlocking; the caches stay usable for new entries.
*/
vk_device_clear_render_passes :: proc(device: Device, loc := #caller_location) {
    impl := vk_device_get_impl(device, loc)

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Detach entries under their cache locks, then enqueue destruction after
    // unlocking so cache -> deferred-deletion is never a nested lock order.
    framebuffers := make([dynamic]vk.Framebuffer, 0, 2, ta)
    render_passes := make([dynamic]vk.RenderPass, 0, 2, ta)

    {
        vk_framebuffer_cache_clear_all(impl, &framebuffers)
        sync.guard(&impl.render_pass_cache_mtx)
        for _, rp in impl.render_pass_cache {
            append(&render_passes, rp)
        }
        clear(&impl.render_pass_cache)
        impl.render_pass_cache_order_len = 0
        impl.render_pass_recent = {}
        impl.render_pass_recent_next = 0
    }

    for fb in framebuffers {
        resource: VK_Deferred_Resource = fb
        vk_deferred_add_resource(&impl.deferred, &impl.submitter, &resource)
    }
    for rp in render_passes {
        resource: VK_Deferred_Resource = rp
        vk_deferred_add_resource(&impl.deferred, &impl.submitter, &resource)
    }
}

/*
Adds one reference held by a pending work-done future.

The separate `work_done_refs` counter lets device release recognize when only
futures keep it alive and cancel them so teardown can proceed.

Inputs:

- `device`: Device to retain for a pending work-done future.

Note:

- Private helper; adds one reference and increments `work_done_refs`
  so `vk_device_release` can cancel future holds.
*/
@(private)
vk_device_add_work_done_ref :: proc(device: Device, loc := #caller_location) {
    impl := vk_device_get_impl(device, loc)
    // Retain the device, then account for the future-owned reference.
    add_ref(impl, loc)
    intrinsics.atomic_add(&impl.work_done_refs, 1)
}

/*
Releases the device reference owned by a resolved work-done future.

The future's `owns_device_ref` flag must have been cleared first if the entry
was canceled, so this runs exactly once per acquired reference.

Inputs:

- `device`: Device whose work-done reference is dropped.

Note:

- Decrements `work_done_refs`, then releases the device reference; the
  last reference runs teardown.
*/
@(private)
vk_device_release_work_done_ref :: proc(device: Device, loc := #caller_location) {
    impl := vk_device_get_impl(device, loc)
    // Drop the future bookkeeping count before releasing the device reference.
    intrinsics.atomic_sub(&impl.work_done_refs, 1)
    if release_ref(impl, loc) {
        vk_device_teardown(impl, loc)
    }
}

/*
Releases one temporary reference taken by a work-done wait in progress.

Inputs:

- `device`: Device whose temporary wait reference is dropped.

Note:

- Releases a temporary wait reference and runs teardown when it was
  the last reference.
*/
@(private)
vk_device_release_temp_ref :: proc(device: Device, loc := #caller_location) {
    impl := vk_device_get_impl(device, loc)
    // Release the temporary wait reference and tear down if it was the last one.
    if release_ref(impl, loc) {
        vk_device_teardown(impl, loc)
    }
}

/*
Marks pending work-done futures owned by `impl` ready and clears their device
reference bookkeeping.

The future map entries stay in place so `instance_wait_any` still delivers
their callbacks; with `owns_device_ref` cleared and `device` zeroed, resolution
never touches the device again.

Inputs:

- `impl`: Device implementation whose pending work-done futures are
  canceled.

Returns:

- The number of pending futures whose device reference was canceled.

Note:

- Entries stay in the future map with `ready` set so
  `instance_wait_any` still delivers their callbacks.
- `future_mtx` guards the scan; callbacks never touch the device after
  cancellation because `device` is zeroed and `owns_device_ref` is
  cleared.
*/
@(private = "file")
vk_device_cancel_work_done_futures :: proc(
    impl: ^VK_Device_Impl,
    loc := #caller_location,
) -> Ref_Count_Type {
    adapter_impl := vk_adapter_get_impl(impl.adapter, loc)
    instance_impl := _instance_get_internal_impl(adapter_impl.instance, loc)
    device := Device(impl)
    canceled: Ref_Count_Type

    {
        sync.guard(&instance_impl.future_mtx)
        for _, &pending in instance_impl.pending_futures {
            #partial switch &data in pending.userdata {
            case Future_Data_For_Work_Done:
                if data.device != device || !data.owns_device_ref {
                    continue
                }
                // Keep the entry ready for the waiter but remove every device
                // reference before the caller drops the held device refs.
                pending.ready = true
                data.device = {}
                data.owns_device_ref = false
                canceled += 1
            }
        }
        if canceled > 0 {
            sync.cond_broadcast(&instance_impl.future_cond)
        }
    }
    return canceled
}

/*
Destroys `impl` after its last reference is gone.

Shared by public release, future-reference release and canceled work-done
handoff so teardown runs exactly once.

Inputs:

- `impl`: Device implementation with no remaining references.

Note:

- Private helper; waits for idle work, drops pending host writes,
  destroys Vulkan objects in reverse creation order, and frees `impl`
  with its saved allocator.
*/
@(private = "file")
vk_device_teardown :: proc(impl: ^VK_Device_Impl, loc := #caller_location) {
    // Stop GPU work before touching any resource, buffer or cache.
    vk_submit_context_device_wait_idle(&impl.submitter, loc)

    // Use the allocator that created the device for every deferred cleanup.
    context.allocator = impl.allocator

    // Drop writes that were queued for the next submission; they can no
    // longer be observed after the device is gone.
    vk_queue_abandon_pending_writes(&impl.queue, loc)

    // Command-buffer trackers own strong references to resources used by
    // submitted work. Purge them while the framebuffer cache is still alive:
    // releasing a tracked bind group may release a texture view, which
    // invalidates matching framebuffer-cache entries.
    vk_submit_context_wait_all(&impl.submitter, loc)

    // Detach cached render passes and framebuffers, then free the map.
    vk_device_clear_render_passes(Device(impl), loc)
    {
        sync.guard(&impl.render_pass_cache_mtx)
        delete(impl.render_pass_cache)
    }

    // Staging rings and the shared zero buffer hold device-owned buffers.
    vk_staging_uninit(impl, loc)
    vk_accel_buffer_destroy(impl, &impl.zero_buffer, loc)

    // Process every remaining deferred deletion before destroying caches
    // and allocators that may back those resources.
    vk_deferred_wait_and_process_all(&impl.deferred, &impl.submitter)

    vk_sampler_cache_destroy(&impl.sampler_cache)
    vk_label_store_destroy(&impl.labels)

    // Free the device-owned strings and any error messages left in active
    // scopes.
    if impl.label != "" {
        delete(impl.label, impl.allocator)
    }
    if impl.default_queue_label != "" {
        delete(impl.default_queue_label, impl.allocator)
    }
    _device_error_scopes_destroy(&impl.base)

    // Tear down the subsystems in reverse creation order.
    vk_deferred_uninit(&impl.deferred)
    vk_submit_context_uninit(&impl.submitter)
    vk_descriptor_allocator_destroy_all(&impl.descriptor, loc)
    vk_descriptor_allocator_uninit(&impl.descriptor)

    vk_queue_uninit(&impl.queue)

    when USE_VMA {
        vma.DestroyAllocator(impl.vma_allocator)
    } else {
        gpua.vk_allocator_uninit(&impl.gpu_allocator)
    }

    // Destroy shared layouts and the pipeline cache before the device.
    impl.fp.DestroyPipelineLayout(impl.vk_device, impl.vk_empty_pipeline_layout, nil)
    impl.fp.DestroyDescriptorSetLayout(
        impl.vk_device,
        impl.vk_empty_descriptor_set_layout,
        nil,
    )
    if impl.pipeline_cache != {} {
        impl.fp.DestroyPipelineCache(impl.vk_device, impl.pipeline_cache, nil)
    }

    vk.DestroyDevice(impl.vk_device, nil)
    vk_adapter_release(impl.adapter, loc)

    // Free resource-table storage, tombstones, trackers and the device
    // implementation itself.
    dhm_destroy(&impl.bind_groups)
    dhm_destroy(&impl.blas_s)
    dhm_destroy(&impl.tlas_s)
    dhm_destroy(&impl.bind_group_layouts)
    dhm_destroy(&impl.buffers)
    dhm_destroy(&impl.command_buffers)
    dhm_destroy(&impl.command_encoders)
    dhm_destroy(&impl.compute_passes)
    dhm_destroy(&impl.compute_pipelines)
    dhm_destroy(&impl.ray_tracing_pipelines)
    dhm_destroy(&impl.ray_tracing_passes)
    dhm_destroy(&impl.pipeline_layouts)
    dhm_destroy(&impl.queues)
    dhm_destroy(&impl.render_passes)
    dhm_destroy(&impl.render_pipelines)
    dhm_destroy(&impl.samplers)
    dhm_destroy(&impl.render_bundles)
    dhm_destroy(&impl.render_bundle_encoders)
    dhm_destroy(&impl.query_sets)
    dhm_destroy(&impl.shader_modules)
    dhm_destroy(&impl.texture_views)
    dhm_destroy(&impl.textures)

    delete(impl.destroyed_query_sets)

    device_tracker_free(&impl.trackers)
    tracker_index_allocators_uninit(&impl.tracker_indices)

    free(impl, impl.allocator)
}

/*
Releases one reference to `device` and destroys it when the last reference goes away.

Teardown waits for device idle and submitted work, releases tracked resources
and deferred deletions, destroys staging and shared clear buffers, caches,
labels, error scopes, allocator state, shared layouts, the pipeline cache and
the Vulkan device itself, then releases the adapter and frees the resource
tables and trackers. The final allocations are freed with the device's saved
allocator.

When the last non-future owner goes away, pending work-done futures are marked
ready and their device references are released so they cannot keep the device
alive or later dereference freed state.

Inputs:

- `device`: Device handle whose reference is released.

Note:

- The last reference runs `vk_device_teardown`; stalled work-done
  futures are canceled so teardown can proceed.
*/
vk_device_release :: proc(device: Device, loc := #caller_location) {
    impl := vk_device_get_impl(device, loc)
    if release_ref(impl, loc) {
        vk_device_teardown(impl, loc)
        return
    }

    // A pending work-done future takes a device reference so waits cannot
    // outlive the device. Once the caller drops the last non-future reference,
    // cancel those futures so teardown can run instead of leaking the device.
    remaining := intrinsics.atomic_load_explicit(&impl.ref, .Acquire)
    future_refs := intrinsics.atomic_load_explicit(&impl.work_done_refs, .Acquire)
    if future_refs == 0 || remaining != future_refs {
        return
    }
    canceled := vk_device_cancel_work_done_futures(impl, loc)
    if canceled == 0 {
        return
    }
    intrinsics.atomic_sub(&impl.work_done_refs, canceled)
    for _ in 0 ..< canceled {
        if release_ref(impl, loc) {
            vk_device_teardown(impl, loc)
            return
        }
    }
}
