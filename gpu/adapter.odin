#+vet explicit-allocators
package gpu

// Core
import "base:runtime"

/*
Handle to a physical graphics and/or compute device.

Adapters can be created using `instance_create_adapter()` or
`instance_enumerate_adapters()`.

Adapters can be used to open a connection to the corresponding `Device`
on the host system by using `adapter_create_device()`.

Does not have to be kept alive: a `Device` holds its own reference to the
adapter it was created from.

Corresponds to [WebGPU `GPUAdapter`](https://gpuweb.github.io/gpuweb/#gpu-adapter).
*/
Adapter :: distinct rawptr

/*
Supported physical device types.
*/
Device_Type :: enum i32 {
    // Other or Unknown.
    Unknown,
    // Integrated GPU with shared CPU/GPU memory.
    Integrated_Gpu,
    // Discrete GPU with separate CPU/GPU memory.
    Discrete_Gpu,
    // Virtual / Hosted.
    Virtual_Gpu,
    // Cpu / Software Rendering.
    Cpu,
}

/*
Power preference when choosing a physical adapter.

Corresponds to [WebGPU `GPUPowerPreference`](
https://gpuweb.github.io/gpuweb/#enumdef-gpupowerpreference).
*/
Power_Preference :: enum i32 {
    // Power usage is not considered when choosing an adapter.
    None,
    // Adapter that uses the least possible power. This is often an integrated GPU.
    Low_Power,
    // Adapter that has the highest performance. This is often a discrete GPU.
    High_Performance,
}

/*
Information about an adapter.
*/
Adapter_Info :: struct {
    // Adapter name.
    name:              string,
    // Backend specific vendor ID of the adapter
    //
    // This generally is a 16-bit PCI vendor ID in the least significant bytes
    // of this field. However, more significant bytes may be non-zero if the
    // backend uses a different representation.
    //
    // - For `Vulkan`, the `VkPhysicalDeviceProperties.vendorID`
    //   is used, which is a superset of PCI IDs.
    vendor:            u32,
    // Backend specific device ID of the adapter
    //
    // This generally is a 16-bit PCI device ID in the least significant bytes
    // of this field. However, more significant bytes may be non-zero if the
    // backend uses a different representation.
    //
    // - For `Vulkan`, the `VkPhysicalDeviceProperties.deviceID` is used, which
    //   is a superset of PCI IDs.
    device:            u32,
    // Type of device
    device_type:       Device_Type,
    // Backend specific PCI bus ID of the adapter.
    //
    // - For `Vulkan`, `VkPhysicalDevicePCIBusInfoPropertiesEXT` is used, if
    //   available, in the form `bus.device.function`, e.g. `0000:01:00.0`.
    device_pci_bus_id: string,
    // Driver name
    driver:            string,
    // Driver info.
    driver_info:       string,
    // Backend used for device.
    backend:           Backend_Type,
    // Minimum possible size of a subgroup on this adapter. Will
    // never be lower than `MINIMUM_SUBGROUP_MIN_SIZE`.
    //
    // This will vary from device to device. Typical values are listed below.
    //
    // - NVIDIA: 32
    // - AMD GCN/Vega: 64
    // - AMD RDNA+: 32
    // - Intel: 8 or 16
    // - Qualcomm: 64
    // - WARP: 4
    // - lavapipe: 8
    subgroup_min_size: u32,
    // Maximum possible size of a subgroup on this adapter. Will
    // never be higher than `MAXIMUM_SUBGROUP_MAX_SIZE`.
    //
    // This will vary from device to device. Typical values are listed below:
    //
    // - NVIDIA: 32
    // - AMD GCN/Vega: 64
    // - AMD RDNA+: 64
    // - Intel: 16 or 32
    // - Qualcomm: 128
    // - WARP: 4 or 128
    // - lavapipe: 8
    subgroup_max_size: u32,
}

/*
Returns the features supported by this adapter for device creation.

Inputs:

- `adapter`: Adapter whose supported feature set is queried.

Returns:

- Features advertised by the adapter.
*/
adapter_get_features :: proc(adapter: Adapter, loc := #caller_location) -> Features {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // Query the backend adapter's advertised features.
    return api.get_features(adapter, loc)
}

/*
Returns information about the adapter itself.

Inputs:

- `adapter`: Adapter whose information is queried.
- `allocator`: Allocator used for the returned strings.

Returns:

- Adapter information whose strings are owned by the caller.

Note:

- Release the returned strings with `adapter_info_free_members()` using the
  same allocator.
*/
adapter_get_info :: proc(
    adapter: Adapter,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Adapter_Info {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // Backend fills the info struct and allocates its strings.
    return api.get_info(adapter, allocator, loc)
}

/*
Frees the strings `adapter_get_info()` allocated in `adapter_info`.

Inputs:

- `adapter_info`: Information whose owned strings are released.
- `allocator`: Allocator that was passed to `adapter_get_info()`.

Note:

- Uses the backend free hook when available, otherwise frees the four string
  fields directly.
*/
adapter_info_free_members :: proc(
    adapter_info: Adapter_Info,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    adapter_api: ^Backend_Adapter_Api
    when ODIN_OS != .JS {
        // Native adapters know how their info strings were allocated.
        api := _compiled_backend_api(adapter_info.backend)
        if api != nil {
            adapter_api = &api.adapter
        }
    }
    if adapter_api != nil && adapter_api.info_free_members != nil {
        adapter_api.info_free_members(adapter_info, allocator, loc)
        return
    }

    // No matching backend: release the strings with the caller's allocator.
    if len(adapter_info.name) > 0 {
        delete(adapter_info.name, allocator)
    }
    if len(adapter_info.device_pci_bus_id) > 0 {
        delete(adapter_info.device_pci_bus_id, allocator)
    }
    if len(adapter_info.driver) > 0 {
        delete(adapter_info.driver, allocator)
    }
    if len(adapter_info.driver_info) > 0 {
        delete(adapter_info.driver_info, allocator)
    }
}

/*
Returns the best limits usable to create devices on this adapter.

Inputs:

- `adapter`: Adapter whose limits are queried.

Returns:

- Limits supported by the adapter.
*/
adapter_get_limits :: proc(adapter: Adapter, loc := #caller_location) -> Limits {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // Query the backend adapter's supported limits.
    return api.get_limits(adapter, loc)
}

/*
Reports whether this adapter supports `feature`.

Inputs:

- `adapter`: Adapter whose support is queried.
- `feature`: Feature to check.

Returns:

- `true` when the adapter supports `feature`.

Note:

- Adapter support does not enable the feature on a device; it must also be
  listed in `Device_Descriptor.required_features`.
*/
adapter_has_feature :: proc(
    adapter: Adapter,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // Delegate the feature probe to the owning backend.
    return api.has_feature(adapter, feature, loc)
}

/*
Reports whether this adapter supports all `features`.

Inputs:

- `adapter`: Adapter whose support is queried.
- `features`: Feature list to check.

Returns:

- `true` when every listed feature is supported.

Note:

- Adapter support does not enable the features on a device; they must also be
  listed in `Device_Descriptor.required_features`.
*/
adapter_has_features :: proc(
    adapter: Adapter,
    features: []Feature_Name,
    loc := #caller_location,
) -> bool {
    for f in features {
        // Short-circuit on the first unsupported feature.
        if !adapter_has_feature(adapter, f) {
            return false
        }
    }
    return true
}

/*
Requests a connection to a physical device, creating a logical device.

Inputs:

- `adapter`: Adapter used to open the logical device.
- `descriptor`: Required features, limits and callbacks.

Returns:

- The new `Device`, or `nil` when the adapter or underlying API cannot create it.

Note:

- Its default `Queue`, obtained with `device_get_queue()`, executes command
  buffers.
- Per the WebGPU specification, an `Adapter` may only be used once to create a
  device. If another device is wanted, call `instance_create_adapter()` again
  to get a fresh `Adapter`. However, `odin-gpu` does not currently enforce this
  restriction: backends allow repeated calls on the same `Adapter`.
- Returns `nil` when required features or limits exceed adapter support, or the
  underlying API fails.
*/
adapter_create_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // WebGPU requires a device to implicitly enable every feature depended on
    // by each requested feature. Expand the set once for all backends before
    // feature validation and device creation.
    expanded: Features
    features_append_with_dependencies(&expanded, descriptor.required_features)
    resolved := descriptor
    resolved.required_features = expanded[:]
    // Backend negotiates features/limits and creates the logical device.
    return api.create_device(adapter, resolved, loc)
}

/*
Alias to `adapter_create_device`.

Inputs:

- `adapter`: Adapter used to open the logical device.
- `descriptor`: Required features, limits and callbacks.

Returns:

- The new `Device`, or `nil` when creation fails.
*/
adapter_request_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    // Forward to the canonical device-creation entry point.
    return adapter_create_device(adapter, descriptor, loc)
}

/*
Returns the `Adapter`'s debug label.

The string is owned by the adapter and stays valid until the next
`adapter_set_label()` or until the adapter is released.

Inputs:

- `adapter`: Adapter whose label is queried.

Returns:

- The adapter's current debug label.
*/
adapter_get_label :: proc(adapter: Adapter, loc := #caller_location) -> string {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // The backend owns the label storage for the adapter.
    return api.get_label(adapter, loc)
}

/*
Sets the `Adapter`'s debug label.

The adapter keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `adapter`: Adapter whose label is updated.
- `label`: New debug label.
*/
adapter_set_label :: proc(adapter: Adapter, label: string, loc := #caller_location) {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // Let the backend copy the label into adapter-owned storage.
    api.set_label(adapter, label, loc)
}

/*
Increments the reference count of `adapter`.

Inputs:

- `adapter`: Adapter receiving another reference.

Note:

- Every `adapter_add_ref()` call must be balanced by `adapter_release()`.
*/
adapter_add_ref :: proc(adapter: Adapter, loc := #caller_location) {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // Reference accounting lives in the shared adapter header.
    api.add_ref(adapter, loc)
}

/*
Releases `adapter`, destroying it at zero.

Inputs:

- `adapter`: Adapter whose reference is released.
*/
adapter_release :: proc(adapter: Adapter, loc := #caller_location) {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // Let the backend drop its reference and free at zero.
    api.release(adapter, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared header embedded at the start of every backend `Adapter` implementation.

Holds the common dispatch header, owning instance, enabled features and limits,
allocator and reference count.
*/
_Adapter_Impl :: struct {
    // Common dispatch header; its `api` is the backend that created us.
    using object: _Object_Impl,
    // Instance that owns the adapter.
    instance:    Instance,
    // Device type reported by the backend, used for cross-backend ranking.
    device_type: Device_Type,
    // Negotiated capability sets and limits for device creation.
    features:    Features,
    dl_features: Downlevel_Features,
    limits:      Limits,
    alignments:  Alignments,
    ref:         Ref_Count_Type,
    allocator:   runtime.Allocator,
    label:       string,
}

/*
Returns the shared implementation header behind an `Adapter`.

Every backend implementation embeds `_Adapter_Impl` as its first field, so the
generic part sits at offset zero regardless of the backend that created the
adapter.

Inputs:

- `adapter`: Non-nil adapter handle.

Returns:

- The shared adapter header.
*/
@(require_results)
_adapter_get_internal_impl :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^_Adapter_Impl {
    // Backends guarantee `_Adapter_Impl` sits at offset zero.
    assert_contextless(adapter != nil, "invalid adapter", loc)
    return cast(^_Adapter_Impl)adapter
}

/*
Returns the adapter role table for `adapter`.

Every backend adapter embeds `_Adapter_Impl` at offset zero, so the shared
header is read directly without another lookup layer.

Inputs:

- `adapter`: Non-nil adapter handle.

Returns:

- The backend adapter operation table.
*/
_adapter_get_adapter_api_impl :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^Backend_Adapter_Api {
    assert_contextless(adapter != nil, "invalid adapter", loc)
    impl := cast(^_Adapter_Impl)adapter
    api := impl.api
    return &api.adapter
}

/*
Backend hook that reports which texture usages and sample counts `format`
supports on `adapter`.

Inputs:

- `adapter`: Adapter whose format capabilities are queried.
- `format`: Texture format to inspect.

Returns:

- Supported usage and sample-count capabilities for `format`.
*/
_adapter_texture_format_capabilities :: proc(
    adapter: Adapter,
    format: Texture_Format,
    loc := #caller_location,
) -> Texture_Format_Capabilities {
    api := _adapter_get_adapter_api_impl(adapter, loc)
    // Delegate the format capability query to the backend.
    return api.texture_format_capabilities(adapter, format, loc)
}

/*
Ranks `device_type` for an adapter request.

Returns zero when the adapter must be filtered out (`force_fallback_adapter`
with a non-CPU device). Otherwise the score combines the power preference with
the 2D texture limit so larger same-class adapters win ties.

Inputs:

- `device_type`: Type of the candidate adapter.
- `max_texture_dimension_2d`: Maximum 2D texture dimension for tie-breaking.
- `options`: Request options controlling power preference and fallback filtering.

Returns:

- Ranking score, or `0` when the adapter is ineligible.
*/
_adapter_rate :: proc(
    device_type: Device_Type,
    max_texture_dimension_2d: u32,
    options: Request_Adapter_Options,
) -> u32 {
    // Every suitable device starts with the same base score.
    score: u32 = 1

    if options.force_fallback_adapter {
        // Only software adapters can satisfy a fallback request.
        if device_type != .Cpu {
            return 0
        }
    } else {
        #partial switch options.power_preference {
        case .High_Performance:
            // Prefer discrete GPUs, then integrated, virtual and software.
            #partial switch device_type {
            case .Discrete_Gpu:
                score += 1000
            case .Integrated_Gpu:
                score += 100
            case .Virtual_Gpu:
                score += 50
            case .Cpu:
                score += 10
            case .Unknown:
                score += 1
            }
        case .Low_Power:
            // Prefer integrated GPUs, then virtual, software and discrete.
            #partial switch device_type {
            case .Integrated_Gpu:
                score += 1000
            case .Virtual_Gpu:
                score += 100
            case .Cpu:
                score += 50
            case .Discrete_Gpu:
                score += 10
            case .Unknown:
                score += 1
            }
        case .None:
            // No preference: gently favor discrete over integrated.
            if device_type == .Discrete_Gpu {
                score += 100
            }
            if device_type == .Integrated_Gpu {
                score += 50
            }
        }
    }

    // Larger 2D image limits break ties between same-class devices.
    score += max_texture_dimension_2d
    return score
}
