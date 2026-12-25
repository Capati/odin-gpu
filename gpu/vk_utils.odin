#+build !js
#+vet explicit-allocators
package gpu

// Core
import "core:fmt"
import "core:log"
import "core:slice"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan helpers shared by the backend.

Small wrappers around Vulkan results, extension/layer queries, queue selection,
pNext chains, the validation callback, format capability checks and handle
creation. Everything here is backend plumbing; public capability reporting
lives in the adapter/device files.
*/

// -----------------------------------------------------------------------------
// Misc
// -----------------------------------------------------------------------------

/*
Panics when `result` is not `.SUCCESS`.

Use it for Vulkan calls whose failure leaves the backend with no coherent state
to continue from. Failures a caller can react to belong in `vk_try` instead.

Inputs:

- `result`: Vulkan result to check.
- `loc`: Caller location attached to the panic message.
*/
vk_check :: proc(result: vk.Result, loc := #caller_location) {
    // Only success is non-fatal here.
    if result != .SUCCESS {
        log.panicf("Vulkan API call failed: %v", result, location = loc)
    }
}

/*
Maps a Vulkan result onto the API's `Error_Type` taxonomy.

`.SUCCESS` maps to `.No_Error`, which is the zero value, so a caller can return
the mapped error directly with `or_return`. Allocation failures collapse to
`.Out_Of_Memory`, validation failures to `.Validation`, and every other result
to `.Internal`.
*/
vk_result_to_error :: proc(result: vk.Result) -> Error_Type {
    #partial switch result {
    case .SUCCESS:
        return .No_Error
    // Host, device, pool and fragmented-pool failures all mean OOM to callers.
    case .ERROR_OUT_OF_HOST_MEMORY,
         .ERROR_OUT_OF_DEVICE_MEMORY,
         .ERROR_OUT_OF_POOL_MEMORY,
         .ERROR_FRAGMENTED_POOL:
        return .Out_Of_Memory
    // Validation layers report API misuse through this result.
    case .ERROR_VALIDATION_FAILED:
        return .Validation
    }
    // Driver-specific or unexpected failure.
    return .Internal
}

/*
Builds the diagnostic text for a failed Vulkan call.

`command` names the operation (for example `"create buffer"`), and the Vulkan
result is appended so initialization failures, OOM and lost-device errors stay
distinguishable.
*/
@(require_results)
vk_result_failure_message :: proc(command: string, result: vk.Result) -> string {
    return fmt.tprintf("%s failed: %v", command, result)
}

/*
Reports a failed Vulkan call and returns the mapped `Error_Type`.

`.SUCCESS` returns `.No_Error` without touching the device error path. Device
loss is fatal because every later call on the device is meaningless. Other
failures are mapped with `vk_result_to_error` and reported through
`gpu_report_error` (error scopes, then the uncaptured-error callback, then the
log); callers can propagate the result with `or_return`.

Inputs:

- `device`: Device whose error path receives the failure.
- `result`: Vulkan result to inspect.
- `message`: Operation name or description used in the diagnostic.
- `loc`: Caller location forwarded to the report and device-loss trap.

Returns:

- `.No_Error` on `.SUCCESS`; the mapped error otherwise.

Example:

    vk_try(device, vk.CreateBuffer(...), "create buffer") or_return
*/
vk_try :: proc(
    device: Device,
    result: vk.Result,
    message: string,
    loc := #caller_location,
) -> (err: Error_Type) {
    // Success is the common path; leave the error path alone.
    if result == .SUCCESS {
        return .No_Error
    }
    // A lost device cannot recover per call; trap with the caller's location.
    if result == .ERROR_DEVICE_LOST {
        ensure(false, "Vulkan device lost", loc = loc)
    }
    // Map the result and report it through the device's error path.
    err = vk_result_to_error(result)
    gpu_report_error(device, err, vk_result_failure_message(message, result), loc)
    return
}

/*
Reports whether `props` contains the layer named `ext`.

Linear scan because layer lists are small and queried rarely. Each layer name
is a NUL-padded fixed byte array converted with `byte_arr_str`.
*/
vk_has_layer_property :: proc(props: []vk.LayerProperties, ext: string) -> bool {
    for &p in props {
        // Convert the fixed byte array once; comparison stops at its first NUL.
        layer_name := byte_arr_str(&p.layerName)
        if layer_name == ext {
            return true
        }
    }
    return false
}

/*
Reports whether `props` contains the instance or device extension named `ext`.

Linear scan over a raw extension-property list, before names are cached or
sorted.
*/
vk_has_extension_property :: proc(props: []vk.ExtensionProperties, ext: string) -> bool {
    for &p in props {
        // Extension names are NUL-padded fixed byte arrays in the Vulkan struct.
        ext_name := byte_arr_str(&p.extensionName)
        if ext_name == ext {
            return true
        }
    }
    return false
}

/*
`vk_has_extension_property` for a dynamic array of extension properties.

Accepts `[dynamic]vk.ExtensionProperties` so the `vk_has_extension` proc group
can be called with the same shape as the slice variant.
*/
@(require_results)
vk_has_extension_property_dyn :: proc(
    props: [dynamic]vk.ExtensionProperties,
    ext: string,
) -> bool {
    // Forward the dynamic array as a slice.
    return #force_inline vk_has_extension_property(props[:], ext)
}

/*
Reports whether the sorted `extensions` list contains `ext`.

The lookup uses `slice.binary_search`, so `extensions` must be sorted; the
adapter sorts its cached name list once after querying the device.
*/
@(require_results)
vk_has_extension_name :: proc(extensions: []string, ext: string) -> (found: bool) {
    // Only the found flag matters; the insertion index is discarded.
    _, found = slice.binary_search(extensions[:], ext)
    return
}

/*
Looks up an extension by property list, dynamic property list or sorted name
list; the matching body is selected from the argument type.
*/
vk_has_extension :: proc {
    vk_has_extension_property,
    vk_has_extension_property_dyn,
    vk_has_extension_name,
}

/*
Returns the index of the first queue family that supports every flag in
`desired_flags`.

A family matches only when all requested flag bits are present in its
`queueFlags`. Returns `vk.QUEUE_FAMILY_IGNORED` when no family matches.
*/
vk_get_first_queue_index :: proc(
    families: []vk.QueueFamilyProperties,
    desired_flags: vk.QueueFlags,
) -> u32 {
    for f, queue_index in families {
        // Require the full set of requested flags, not any one of them.
        if (f.queueFlags & desired_flags) == desired_flags {
            return u32(queue_index)
        }
    }
    return vk.QUEUE_FAMILY_IGNORED
}

/*
Returns the index of the first queue family that can present to `surface`.

Queries each family with `vk.GetPhysicalDeviceSurfaceSupportKHR`; a failed
query is skipped instead of aborting the scan. A zero `surface` has no
presentation support and returns `vk.QUEUE_FAMILY_IGNORED`.

Inputs:

- `families`: Queue family properties from the physical device.
- `vk_physical_device`: Physical device that owns the queue families.
- `surface`: Surface to test presentation support against.

Returns:

- First presenting family index, or `vk.QUEUE_FAMILY_IGNORED`.
*/
vk_get_present_queue_index :: proc(
    families: []vk.QueueFamilyProperties,
    vk_physical_device: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
) -> u32 {
    // Without a surface no family can present.
    if surface == {} {
        return vk.QUEUE_FAMILY_IGNORED
    }

    for _, queue_index in families {
        present_support: b32
        // The Vulkan call writes non-zero when this family can present.
        res :=
            vk.GetPhysicalDeviceSurfaceSupportKHR(
                vk_physical_device, u32(queue_index), surface, &present_support)
        if res != .SUCCESS {
            continue // skip bad query, don't give up entirely
        }
        if present_support {
            return u32(queue_index)
        }
    }
    return vk.QUEUE_FAMILY_IGNORED
}

/*
Links `structs` into a `pNext` chain and stores its head in `structure.pNext`.

Each entry must be a valid `VkBaseOutStructure` with its `sType` set. The last
entry's `pNext` is cleared, and an empty `structs` slice just clears
`structure.pNext`. In debug builds, `.APPLICATION_INFO` entries are rejected:
`VkApplicationInfo` is an input structure and cannot sit in a
`VkBaseOutStructure` chain.

Inputs:

- `structure`: Create-info structure whose `pNext` receives the chain head.
- `structs`: Structures to chain in order.
- `loc`: Caller location for the debug assertions.

Note:

- Only the `pNext` fields are modified; the caller owns all structures.
*/
vk_setup_pnext_chain :: proc(
    structure: ^$T,
    structs: []^vk.BaseOutStructure,
    loc := #caller_location,
) {
    // Clear first so an empty chain behaves like "no pNext".
    structure.pNext = nil
    if len(structs) == 0 {
        return
    }

    // Link every entry to the next one in the slice.
    for i := 0; i < len(structs) - 1; i += 1 {
        when ODIN_DEBUG {
            // VkApplicationInfo is an input struct, not a BaseOutStructure.
            assert(structs[i].sType != .APPLICATION_INFO, loc = loc)
        }
        structs[i].pNext = structs[i + 1]
    }

    // Terminate the tail and attach the head to the create-info structure.
    when ODIN_DEBUG {
        assert(structs[len(structs) - 1].sType != .APPLICATION_INFO, loc = loc)
    }
    structs[len(structs) - 1].pNext = nil
    structure.pNext = structs[0]
}

/*
Vulkan debug-utils callback that forwards validation messages to the backend
logging path.

Vulkan may call this on any thread, so the first step restores the instance's
saved `context`. Message severity maps to both `log.Level` and `Log_Level`;
`.ERROR`, `.WARNING` and `.INFO` map directly and anything else (including
`.VERBOSE`) is treated as debug.

When a GPU log callback is installed (`g_log_callback`), messages with
`gpu_level <= g_log_level` are delivered to it and nothing is written through
`log.*`. Otherwise the current context logger receives the message at the
mapped level. The callback always returns `false`, leaving Vulkan's abort flag
unset.

Inputs:

- `messageSeverity`: Vulkan debug severity bits.
- `messageTypes`: Vulkan debug message type bits, formatted into the prefix.
- `pCallbackData`: Message id, text and object metadata from Vulkan; a nil
  pointer also makes the callback return `false` immediately.
- `pUserData`: The `VK_Instance_Impl` pointer installed at messenger creation;
  a nil value makes the callback return `false` immediately.

Returns:

- `false`, always (do not abort the Vulkan call).
*/
vk_debug_callback :: proc "system" (
    messageSeverity: vk.DebugUtilsMessageSeverityFlagsEXT,
    messageTypes: vk.DebugUtilsMessageTypeFlagsEXT,
    pCallbackData: ^vk.DebugUtilsMessengerCallbackDataEXT,
    pUserData: rawptr,
) -> b32 {
    // Restore the instance's saved context on this Vulkan callback thread.
    // `pUserData` is the `VK_Instance_Impl` installed at messenger creation;
    // guard it before dereferencing from this external callback boundary.
    instance_impl := cast(^VK_Instance_Impl)pUserData
    if instance_impl == nil {
        return false
    }
    // `pCallbackData` is normally supplied by Vulkan, but guard the pointer
    // before reading its fields from this external boundary.
    if pCallbackData == nil {
        return false
    }
    context = instance_impl.ctx

    // `log.Level` and `Log_Level` share the least-verbose-first ordering, so
    // both levels are derived from the same severity test.
    level: log.Level
    gpu_level: Log_Level
    if .ERROR in messageSeverity {
        level = .Error
        gpu_level = .Error
    } else if .WARNING in messageSeverity {
        level = .Warning
        gpu_level = .Warn
    } else if .INFO in messageSeverity {
        level = .Info
        gpu_level = .Info
    } else {
        // `.VERBOSE`, and anything added after this, lands here -- as it did
        // before a callback sink existed.
        level = .Debug
        gpu_level = .Debug
    }

    // Build a single diagnostic line; missing id/message strings get markers.
    message_id := pCallbackData.pMessageIdName != nil ? pCallbackData.pMessageIdName : "(no id)"
    message_text := pCallbackData.pMessage != nil ? pCallbackData.pMessage : "(no message)"
    message := fmt.tprintf("[%s] - %s\n%s", messageTypes, message_id, message_text)

    // Installing a callback takes ownership of these messages: `g_log_level`
    // then decides which ones it receives, and nothing leaks through to `log.*`.
    // With no callback installed this is exactly the previous behaviour, so
    // `context.logger` remains the sole authority over `log.*` output.
    if g_log_callback != nil {
        if gpu_level <= g_log_level {
            g_log_callback(gpu_level, message, g_log_callback_userdata)
        }
    } else {
        log.logf(level, "%s", message)
    }

    return false
}

/*
Reports whether the physical device supports all `features` for `format` with
`tiling`.

Queries `vk.GetPhysicalDeviceFormatProperties` once and checks that every bit
in `features` is present in the selected tiling's feature mask. Any tiling
other than `.LINEAR` or `.OPTIMAL` returns `false`.

Inputs:

- `pd`: Physical device to query.
- `format`: Vulkan format to test.
- `tiling`: Tiling mode to check.
- `features`: Feature bits that must all be present.

Returns:

- `true` when all requested feature bits are supported.
*/
@(require_results)
vk_supports_format :: proc "contextless" (
    pd: vk.PhysicalDevice,
    format: vk.Format,
    tiling: vk.ImageTiling,
    features: vk.FormatFeatureFlags,
) -> bool {
    properties: vk.FormatProperties
    vk.GetPhysicalDeviceFormatProperties(pd, format, &properties)
    #partial switch tiling {
    case .LINEAR:
        // Subset test: every requested feature bit must be present.
        return features & properties.linearTilingFeatures == features
    case .OPTIMAL:
        return features & properties.optimalTilingFeatures == features
    case:
        // Other tilings (such as DRM modifiers) are not queried here.
        return false
    }
}

/*
Reports whether the 16-bit normalized R/RG/RGBA formats support the full WebGPU
use set.

Every UNORM and SNORM variant in `FORMATS` must support `SAMPLED_IMAGE`,
`STORAGE_IMAGE`, `TRANSFER_SRC` and `TRANSFER_DST` on optimal tiling. Returns
`false` as soon as one format lacks the full set.
*/
@(require_results)
vk_is_format_16bit_norm_supported :: proc "contextless" (pd: vk.PhysicalDevice) -> bool {
    FORMATS :: []vk.Format {
        .R16_UNORM,
        .R16_SNORM,
        .R16G16_UNORM,
        .R16G16_SNORM,
        .R16G16B16A16_UNORM,
        .R16G16B16A16_SNORM,
    }

    // Sampled, storage and copy usage are all part of the format contract.
    features := vk.FormatFeatureFlags {
        .SAMPLED_IMAGE,
        .STORAGE_IMAGE,
        .TRANSFER_SRC,
        .TRANSFER_DST,
    }

    for vk_format in FORMATS {
        if !vk_supports_format(pd, vk_format, .OPTIMAL, features) {
            return false
        }
    }

    return true
}

/*
Reports whether R32, RG32 and RGBA32 float formats support linear filtering.

All three formats must expose `SAMPLED_IMAGE_FILTER_LINEAR` on optimal tiling.
*/
@(require_results)
vk_is_float32_filterable :: proc "contextless" (pd: vk.PhysicalDevice) -> bool {
    FORMATS :: []vk.Format {
        .R32_SFLOAT,
        .R32G32_SFLOAT,
        .R32G32B32A32_SFLOAT,
    }

    for vk_format in FORMATS {
        if !vk_supports_format(pd, vk_format, .OPTIMAL, {.SAMPLED_IMAGE_FILTER_LINEAR}) {
            return false
        }
    }

    return true
}

/*
Reports whether R32, RG32 and RGBA32 float formats support color blending.

All three formats must expose `COLOR_ATTACHMENT_BLEND` on optimal tiling.
*/
@(require_results)
vk_is_float32_blendable :: proc "contextless" (pd: vk.PhysicalDevice) -> bool {
    FORMATS :: []vk.Format {
        .R32_SFLOAT,
        .R32G32_SFLOAT,
        .R32G32B32A32_SFLOAT,
    }

    for vk_format in FORMATS {
        if !vk_supports_format(pd, vk_format, .OPTIMAL, {.COLOR_ATTACHMENT_BLEND}) {
            return false
        }
    }

    return true
}

/*
Reports whether `B8G8R8A8_UNORM` supports storage-image access without a
format.

Requires Vulkan 1.3 and a loaded `vk.GetPhysicalDeviceFormatProperties2`; it
chains `vk.FormatProperties3` to read `STORAGE_WRITE_WITHOUT_FORMAT` alongside
the base `STORAGE_IMAGE` flag on optimal tiling. Older API versions return
`false` here, even if an extension could expose the same query.

Inputs:

- `pd`: Physical device to query.
- `api_version`: Vulkan API version available for the instance/device pair.

Returns:

- `true` when both storage and formatless storage writes are supported.
*/
@(require_results)
vk_supports_bgra8_unorm_storage :: proc "contextless" (
    pd: vk.PhysicalDevice,
    api_version: u32,
) -> bool {
    // FormatProperties3 is core in Vulkan 1.3; older versions skip the query.
    if api_version < vk.API_VERSION_1_3 || vk.GetPhysicalDeviceFormatProperties2 == nil {
        return false
    }

    // Chain FormatProperties3 after FormatProperties2 for extended fields.
    properties3 := vk.FormatProperties3 {
        sType = .FORMAT_PROPERTIES_3,
    }
    properties2 := vk.FormatProperties2 {
        sType = .FORMAT_PROPERTIES_2,
        pNext = &properties3,
    }
    vk.GetPhysicalDeviceFormatProperties2(pd, .B8G8R8A8_UNORM, &properties2)

    // Both the base storage bit and the formatless-write bit are required.
    features := properties2.formatProperties.optimalTilingFeatures
    return .STORAGE_IMAGE in features &&
        .STORAGE_WRITE_WITHOUT_FORMAT in properties3.optimalTilingFeatures
}

/*
Reports whether all ASTC LDR formats can be sampled as 3D images.

Each ASTC 4x4 through 12x12 UNORM and SRGB format is queried with
`vk.GetPhysicalDeviceImageFormatProperties` for `.D3`, `.OPTIMAL` tiling and
`{.SAMPLED}` usage. Any unsupported format returns `false`.
*/
@(require_results)
vk_supports_astc_3d :: proc "contextless" (pd: vk.PhysicalDevice) -> bool {
    FORMATS :: []vk.Format {
        .ASTC_4x4_UNORM_BLOCK,
        .ASTC_4x4_SRGB_BLOCK,
        .ASTC_5x4_UNORM_BLOCK,
        .ASTC_5x4_SRGB_BLOCK,
        .ASTC_5x5_UNORM_BLOCK,
        .ASTC_5x5_SRGB_BLOCK,
        .ASTC_6x5_UNORM_BLOCK,
        .ASTC_6x5_SRGB_BLOCK,
        .ASTC_6x6_UNORM_BLOCK,
        .ASTC_6x6_SRGB_BLOCK,
        .ASTC_8x5_UNORM_BLOCK,
        .ASTC_8x5_SRGB_BLOCK,
        .ASTC_8x6_UNORM_BLOCK,
        .ASTC_8x6_SRGB_BLOCK,
        .ASTC_8x8_UNORM_BLOCK,
        .ASTC_8x8_SRGB_BLOCK,
        .ASTC_10x5_UNORM_BLOCK,
        .ASTC_10x5_SRGB_BLOCK,
        .ASTC_10x6_UNORM_BLOCK,
        .ASTC_10x6_SRGB_BLOCK,
        .ASTC_10x8_UNORM_BLOCK,
        .ASTC_10x8_SRGB_BLOCK,
        .ASTC_10x10_UNORM_BLOCK,
        .ASTC_10x10_SRGB_BLOCK,
        .ASTC_12x10_UNORM_BLOCK,
        .ASTC_12x10_SRGB_BLOCK,
        .ASTC_12x12_UNORM_BLOCK,
        .ASTC_12x12_SRGB_BLOCK,
    }

    for vk_format in FORMATS {
        properties: vk.ImageFormatProperties
        res :=
            vk.GetPhysicalDeviceImageFormatProperties(
                pd, vk_format, .D3, .OPTIMAL, {.SAMPLED}, {}, &properties)
        // `.ERROR_FORMAT_NOT_SUPPORTED` and any other failure reject the set.
        if res != .SUCCESS {
            return false
        }
    }

    return true
}

/*
Reports whether `self` contains Vulkan's depth/stencil attachment usage bit.

Vulkan uses one usage flag for depth and stencil attachments; callers use this
check to choose the depth/stencil attachment layout and resolve ordering.
*/
@(require_results)
vk_image_usage_flags_is_depth_attachment :: #force_inline proc "contextless" (
    self: vk.ImageUsageFlags,
) -> bool {
    // One flag covers both depth and stencil attachments.
    return .DEPTH_STENCIL_ATTACHMENT in self
}

// -----------------------------------------------------------------------------
// Create utils
// -----------------------------------------------------------------------------

/*
Gives a Vulkan object a debug name when debug utils are available.

Returns immediately for an empty `name` or when
`SetDebugUtilsObjectNameEXT` is not loaded. The name is copied into a fixed
256-byte stack buffer; labels longer than 255 bytes are truncated so they
cannot overrun it. The Vulkan call is checked with `vk_check`.

Inputs:

- `device`: Device vtable pointer whose `SetDebugUtilsObjectNameEXT` is called.
- `type`: Vulkan object type matching `handle`.
- `handle`: Non-dispatchable Vulkan handle to name.
- `name`: Debug name to assign.
- `loc`: Caller location used by `vk_check`.
*/
vk_utils_set_debug_object_name :: proc(
    device: ^VK_Device_VTable,
    type: vk.ObjectType,
    #any_int handle: vk.NonDispatchableHandle,
    name: string,
    loc := #caller_location,
) {
    // Nothing to name, or debug utils are unavailable on this instance.
    if len(name) == 0 || device.fp.SetDebugUtilsObjectNameEXT == nil {
        return
    }

    name_buf: [256]byte
    // Copy the name into a temporary buffer; clamp long user labels so they
    // cannot overrun the fixed buffer.
    name_len := min(len(name), len(name_buf) - 1)
    ni := vk.DebugUtilsObjectNameInfoEXT {
        sType        = .DEBUG_UTILS_OBJECT_NAME_INFO_EXT,
        objectType   = type,
        objectHandle = u64(handle),
        pObjectName  = clone_to_cstring_buf(name_buf[:], name[:name_len], loc),
    }

    vk_check(device.fp.SetDebugUtilsObjectNameEXT(device.vk_device, &ni), loc = loc)
}

/*
Creates a binary semaphore and applies `debug_name` when possible.

Creation failure is fatal via `vk_check`. The returned semaphore is owned by
the caller and starts unsignaled.
*/
vk_utils_create_semaphore :: proc(
    device: ^VK_Device_VTable,
    debug_name: string,
    loc := #caller_location,
) -> (semaphore: vk.Semaphore) {
    // A plain binary semaphore only needs its `sType`.
    ci := vk.SemaphoreCreateInfo {
        sType = .SEMAPHORE_CREATE_INFO,
    }

    vk_check(device.fp.CreateSemaphore(device.vk_device, &ci, nil, &semaphore), loc = loc)
    // Optional debug name; no-op when debug utils are unavailable.
    vk_utils_set_debug_object_name(device, .SEMAPHORE, semaphore, debug_name, loc)

    return
}

/*
Creates a fence, optionally already signaled, and applies `debug_name` when
possible.

Creation failure is fatal via `vk_check`. The returned fence is owned by the
caller.
*/
vk_utils_create_fence :: proc(
    device: ^VK_Device_VTable,
    debug_name: string,
    signaled := false,
    loc := #caller_location,
) -> (fence: vk.Fence) {
    // Start signaled when requested so a caller can wait on it immediately.
    ci := vk.FenceCreateInfo {
        sType = .FENCE_CREATE_INFO,
        flags = signaled ? {.SIGNALED} : {},
    }

    vk_check(device.fp.CreateFence(device.vk_device, &ci, nil, &fence), loc = loc)
    // Optional debug name; no-op when debug utils are unavailable.
    vk_utils_set_debug_object_name(device, .FENCE, fence, debug_name, loc)

    return
}
