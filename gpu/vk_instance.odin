#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:os"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Everything the Vulkan backend needs from an instance: creating it, querying
what it supports, discovering adapters, creating surfaces and filling in the
public callback table.

The payload keeps the `VkInstance` and debug messenger; the core instance owns
the future registry. Adapters and surfaces hold references back to the core
instance, and devices and queues reach it through their adapter.
*/

/*
The validation layer we ask for when the `Validation` flag is set.
*/
VK_VALIDATION_LAYER_NAME :: "VK_LAYER_KHRONOS_validation"

/*
Creates the Vulkan instance and takes one reference on the shared loader.

It asks for the newest API version the loader offers (capped at 1.3) and
turns on the surface, portability, debug, wide-gamut and
physical-device-properties extensions that are available. Validation is only
turned on when the Khronos validation layer is actually installed; if it is
missing, we log a warning and keep going without it.

Inputs:

- `allocator`: Allocator for the instance payload and its future map.
- `descriptor`: Instance flags, backend options and memory-budget settings.
- `loc`: Caller location used by allocation helpers and backend setup.

Returns:

- The Vulkan backend payload as `rawptr`, or `nil` if the loader cannot start,
  allocation fails, or `vkCreateInstance` rejects the setup. The core instance
  owns the payload and releases it through `vk_release_backend_instance`.

Note:

- `GPU_Based_Validation` also turns on `Validation`.
- A successful call holds one reference on the process-wide loader;
  `vk_release_backend_instance` releases it when the payload is destroyed.
- A missing validation layer only logs warnings; it does not stop creation.
- Validation callbacks can run on any thread, so the payload saves the
  caller's context when it is created.
*/
vk_create_backend_instance :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor = {},
    loc := #caller_location,
) -> (
    out: rawptr,
) {
    // Keep all temporary Vulkan query storage on the temporary allocator.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Resolve the command-pool trim window from options and the environment.
    options := descriptor.backend_options.vulkan
    command_pool_trim_window := vk_resolve_command_pool_trim_window(
        options.command_pool_trim_window,
        os.get_env("GPU_VULKAN_COMMAND_POOL_TRIM_WINDOW", ta),
    )

    // Accept a host-provided resolver for embedded loaders such as MoltenVK.
    get_instance_proc_addr: vk.ProcGetInstanceProcAddr
    if options.get_instance_proc_addr != nil {
        get_instance_proc_addr = auto_cast options.get_instance_proc_addr
    }

    // Acquire one process-wide loader reference before touching Vulkan globals.
    if vk_initialization(.Init, get_instance_proc_addr) != .SUCCESS {
        return nil
    }
    // Any failure path that does not return an instance drops that reference.
    defer if out == nil {
        _ = vk_initialization(.Uninit)
    }

    // GPU-based validation implies validation at the public API boundary.
    instance_flags := descriptor.flags
    if .GPU_Based_Validation in instance_flags {
        instance_flags |= {.Validation}
    }

    // Allocate the Vulkan payload owned by the core instance entry.
    impl := new_clone(
        VK_Instance_Impl {
            ctx                      = context,
            allocator                = allocator,
            flags                    = instance_flags,
            command_pool_trim_window = command_pool_trim_window,
        },
        allocator,
    )
    if impl == nil {
        return nil
    }
    // Free the payload unless the function returns it to the core instance.
    defer if out == nil {
        free(impl, allocator)
    }

    // Vulkan 1.0 loaders may not expose EnumerateInstanceVersion; start there
    // and cap the requested API version to 1.3 when a newer loader exists.
    impl.instance_version = vk.API_VERSION_1_0
    if vk.EnumerateInstanceVersion != nil {
        if vk.EnumerateInstanceVersion(&impl.instance_version) != .SUCCESS {
            impl.instance_version = vk.API_VERSION_1_0
        }
    }
    impl.instance_version = min(impl.instance_version, vk.API_VERSION_1_3)

    // Query installed layers and probe for the Khronos validation layer.
    layer_count: u32
    vk_check(vk.EnumerateInstanceLayerProperties(&layer_count, nil))
    layer_properties := make([dynamic]vk.LayerProperties, layer_count, ta)
    vk_check(vk.EnumerateInstanceLayerProperties(&layer_count, raw_data(layer_properties)))
    validation_layer_available := vk_has_layer_property(
        layer_properties[:],
        VK_VALIDATION_LAYER_NAME,
    )
    validation_requested := .Validation in instance_flags

    // Query loader and driver extensions before merging extensions supplied by
    // an enabled validation layer.
    extension_count: u32
    vk_check(vk.EnumerateInstanceExtensionProperties(nil, &extension_count, nil))
    instance_extensions := make([dynamic]vk.ExtensionProperties, extension_count, ta)
    vk_check(
        vk.EnumerateInstanceExtensionProperties(
            nil,
            &extension_count,
            raw_data(instance_extensions),
        ),
    )

    // VK_EXT_validation_features is provided by the validation layer itself;
    // query the layer's extension list only when that layer will be enabled.
    validation_active := validation_requested && validation_layer_available
    validation_features_available := false
    if validation_active {
        property_count: u32
        vk_check(
            vk.EnumerateInstanceExtensionProperties(
                VK_VALIDATION_LAYER_NAME,
                &property_count,
                nil,
            ),
        )
        if property_count > 0 {
            layer_extensions := make([]vk.ExtensionProperties, property_count, ta)
            vk_check(
                vk.EnumerateInstanceExtensionProperties(
                    VK_VALIDATION_LAYER_NAME,
                    &property_count,
                    raw_data(layer_extensions),
                ),
            )
            // Merge layer-provided extensions so the availability checks below
            // can see validation-specific extensions.
            for &layer_ext in layer_extensions {
                ext_name := byte_arr_str(&layer_ext.extensionName)
                if vk_has_extension(instance_extensions, ext_name) {
                    continue
                }
                append(&instance_extensions, layer_ext)
            }
        }
        validation_features_available = vk_has_extension(
            instance_extensions,
            vk.EXT_VALIDATION_FEATURES_EXTENSION_NAME,
        )
    }

    // Extensions to enable on the new VkInstance.
    extensions := make([dynamic]cstring, ta)

    // VK_KHR_surface is the base of every window-system integration.
    if vk_has_extension(instance_extensions, vk.KHR_SURFACE_EXTENSION_NAME) {
        append(&extensions, vk.KHR_SURFACE_EXTENSION_NAME)
    }

    has_portability_enumeration: bool

    // Platform-specific WSI extensions.
    when ODIN_OS == .Linux {
        // VK_KHR_xlib_surface
        if vk_has_extension(instance_extensions, vk.KHR_XLIB_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.KHR_XLIB_SURFACE_EXTENSION_NAME)
        }
        // VK_KHR_xcb_surface
        if vk_has_extension(instance_extensions, vk.KHR_XCB_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.KHR_XCB_SURFACE_EXTENSION_NAME)
        }
        // VK_KHR_wayland_surface
        if vk_has_extension(instance_extensions, vk.KHR_WAYLAND_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.KHR_WAYLAND_SURFACE_EXTENSION_NAME)
        }
    } else when ODIN_OS == .Windows {
        // VK_KHR_win32_surface
        if vk_has_extension(instance_extensions, vk.KHR_WIN32_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.KHR_WIN32_SURFACE_EXTENSION_NAME)
        }
    } else when ODIN_OS == .Darwin {
        // VK_EXT_metal_surface
        if vk_has_extension(instance_extensions, vk.EXT_METAL_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.EXT_METAL_SURFACE_EXTENSION_NAME)
        }
    }

    // VK_KHR_portability_enumeration. Non-conformant drivers exist on every
    // platform (MoltenVK, WIP Mesa bring-up), and the loader hides them unless
    // the instance asks for incomplete implementations. Keep it conditional on
    // the extension being exposed by the loader.
    if vk_has_extension(instance_extensions, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME) {
        has_portability_enumeration = true
        append(&extensions, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)
    }

    // VK_EXT_debug_utils is enabled only when debugging was requested and the
    // loader exposes the extension.
    debug_utils_enabled :=
        .Debug in instance_flags &&
        vk_has_extension(instance_extensions, vk.EXT_DEBUG_UTILS_EXTENSION_NAME)

    // VK_EXT_debug_utils
    if debug_utils_enabled {
        append(&extensions, vk.EXT_DEBUG_UTILS_EXTENSION_NAME)
    }

    // VK_EXT_swapchain_colorspace for wide color gamut.
    if vk_has_extension(instance_extensions, vk.EXT_SWAPCHAIN_COLOR_SPACE_EXTENSION_NAME) {
        append(&extensions, vk.EXT_SWAPCHAIN_COLOR_SPACE_EXTENSION_NAME)
    }

    // VK_KHR_get_physical_device_properties2 for Vulkan 1.0 drivers.
    if vk_has_extension(
        instance_extensions,
        vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME,
    ) {
        append(&extensions, vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME)
    }

    // Validation features is a layer extension; enabling it requires listing the
    // extension next to the validation layer itself.
    if validation_features_available {
        append(&extensions, vk.EXT_VALIDATION_FEATURES_EXTENSION_NAME)
    }

    // Request the validation layer only when asked; warn and continue without
    // it when the SDK layer is not installed.
    layers := make([dynamic]cstring, ta)
    if validation_requested {
        if validation_layer_available {
            append(&layers, VK_VALIDATION_LAYER_NAME)
        } else {
            log.warn(
                "VULKAN: validation layer [%s] requested but not available on this system",
                VK_VALIDATION_LAYER_NAME,
            )
            log.warn(
                "VULKAN: install the Vulkan SDK to enable validation:\n\t" +
                "https://vulkan.lunarg.com/sdk/home",
            )
            log.warn("VULKAN: ignoring validation layers...")
        }
    }

    // Ask the loader to enumerate incomplete Vulkan implementations when the
    // portability-enumeration extension is available.
    flags: vk.InstanceCreateFlags
    if has_portability_enumeration {
        flags |= {.ENUMERATE_PORTABILITY_KHR}
    }

    // Identify the application and request the selected API version.
    app_info := vk.ApplicationInfo {
        sType              = .APPLICATION_INFO,
        pApplicationName   = "Odin/Vulkan",
        applicationVersion = vk.MAKE_VERSION(1, 0, 0),
        pEngineName        = "Odin/Vulkan",
        engineVersion      = vk.MAKE_VERSION(1, 0, 0),
        apiVersion         = impl.instance_version,
    }

    // Properties2 is core in Vulkan 1.1 and available as an extension on 1.0.
    impl.has_properties2 =
        impl.instance_version >= vk.API_VERSION_1_1 ||
        vk_has_extension(
            instance_extensions,
            vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME,
        )

    // Instance creation parameters for the probed layers and extensions.
    create_info := vk.InstanceCreateInfo {
        sType                   = .INSTANCE_CREATE_INFO,
        flags                   = flags,
        pApplicationInfo        = &app_info,
        // Count and pointer pairs point at temporary arrays that stay alive
        // until `vk.CreateInstance` returns.
        enabledLayerCount       = u32(len(layers)),
        ppEnabledLayerNames     = raw_data(layers),
        enabledExtensionCount   = u32(len(extensions)),
        ppEnabledExtensionNames = raw_data(extensions),
    }

    // Build the pNext chain for instance-creation-time debug output and
    // validation features.
    pnext_chain := make([dynamic]^vk.BaseOutStructure, ta)

    dbg_create_info := vk.DebugUtilsMessengerCreateInfoEXT {
        sType = .DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
    }
    if debug_utils_enabled {
        // Start at errors and open up to the level the active logger can print.
        severity: vk.DebugUtilsMessageSeverityFlagsEXT = {.ERROR}

        // `log.Level` is ordered least-verbose-first (.Debug is the lowest
        // value), so a more verbose logger must compare `<=`, not `>=`.
        log_priority := context.logger.lowest_level
        if log_priority <= .Debug {
            severity |= {.VERBOSE}
        }
        if log_priority <= .Info {
            severity |= {.INFO}
        }
        if log_priority <= .Warning {
            severity |= {.WARNING}
        }

        dbg_create_info.messageSeverity = severity
        dbg_create_info.messageType = {.GENERAL, .VALIDATION, .PERFORMANCE}
        dbg_create_info.pfnUserCallback = vk_debug_callback
        // The callback restores the instance context from this pointer.
        dbg_create_info.pUserData = impl
        append(&pnext_chain, cast(^vk.BaseOutStructure)&dbg_create_info)
    }

    // Optional validation-feature selection, enabled only when both the
    // validation layer and its extension were found above.
    validation_features_list: [dynamic; 3]vk.ValidationFeatureEnableEXT
    validation_features := vk.ValidationFeaturesEXT {
        sType = .VALIDATION_FEATURES_EXT,
    }
    if validation_features_available {
        // Always enable synchronization validation.
        append(&validation_features_list, vk.ValidationFeatureEnableEXT.SYNCHRONIZATION_VALIDATION)

        // GPU-assisted validation also reserves one binding slot for its
        // internal validation descriptors.
        if .GPU_Based_Validation in instance_flags {
            append(&validation_features_list, vk.ValidationFeatureEnableEXT.GPU_ASSISTED)
            append(
                &validation_features_list,
                vk.ValidationFeatureEnableEXT.GPU_ASSISTED_RESERVE_BINDING_SLOT,
            )
        }

        // Count and pointer describe the list of enabled validation features.
        validation_features.enabledValidationFeatureCount = u32(len(validation_features_list))
        validation_features.pEnabledValidationFeatures = raw_data(validation_features_list[:])
        append(&pnext_chain, cast(^vk.BaseOutStructure)&validation_features)
    }

    // Link the optional structures after the create-info; the last entry keeps a
    // nil `pNext` and only `create_info.pNext` receives the head.
    vk_setup_pnext_chain(&create_info, pnext_chain[:])

    // Create the Vulkan instance; failures leave the loader cleanup defer to
    // release its reference.
    if res := vk.CreateInstance(&create_info, nil, &impl.vk_instance); res != .SUCCESS {
        log.errorf("Vulkan: vk.CreateInstance failed: %v", res)
        return nil
    }

    {
        // Load instance-level functions under the loader mutex; the dispatch
        // table is process-wide.
        sync.guard(vk_loader_get_mutex())
        vk.load_proc_addresses_instance(impl.vk_instance)

        // Preserve this instance's destroy function before another instance
        // overwrites the global, ensuring its messenger uses the correct
        // dispatch entry.
        impl.fp_destroy_debug_messenger = vk.DestroyDebugUtilsMessengerEXT

    }

    if debug_utils_enabled {
        // `vk_setup_pnext_chain` linked the creation-time structures through
        // this struct's `pNext`; the standalone messenger needs its own nil tail.
        dbg_create_info.pNext = nil
        vk_check(
            vk.CreateDebugUtilsMessengerEXT(
                impl.vk_instance,
                &dbg_create_info,
                nil,
                &impl.vk_debug_messenger,
            ),
        )
    }

    // Success: hand the payload to the core instance and keep the loader reference.
    out = rawptr(impl)
    return
}

/*
Lists the instance-level features Vulkan supports.

Timed waits, SPIR-V shaders and multiple devices per adapter are all there, so
this simply returns every `Instance_Feature_Name`.
*/
vk_get_instance_features :: proc(loc := #caller_location) -> Instance_Features {
    // Advertise the complete set of backend-level instance features.
    return {.Timed_Wait_Any, .Shader_Source_SPIRV, .Multiple_Devices_Per_Adapter}
}

/*
Reports the instance limits for Vulkan.

Timed waits have no practical limit, so `timed_wait_any_max_count` is set to
`max(uint)`.
*/
vk_get_instance_limits :: proc(loc := #caller_location) -> (limits: Instance_Limits) {
    limits.timed_wait_any_max_count = max(uint)
    return
}

/*
Always returns `true`: Vulkan supports every feature in
`Instance_Feature_Name`.
*/
@(require_results)
vk_has_instance_feature :: proc(feature: Instance_Feature_Name, loc := #caller_location) -> bool {
    return true
}

/*
The Vulkan payload owned by a core `Instance` entry.

Holds the allocator, flags and saved context copied from the core instance, the
Vulkan instance and debug messenger. The core instance owns the future registry.
*/
VK_Instance_Impl :: struct {
    // Saved caller context restored by the debug callback and backend helpers.
    ctx:                        runtime.Context,
    // Allocator where this payload was created.
    allocator:                  runtime.Allocator,
    // Instance flags as seen by the Vulkan backend (validation implies debug).
    flags:                      Instance_Flags,
    // Vulkan handle destroyed when the backend payload is released.
    vk_instance:                vk.Instance,
    // Debug-utils messenger created for this instance, or zero when debugging
    // is disabled or `VK_EXT_debug_utils` is unavailable.
    vk_debug_messenger:         vk.DebugUtilsMessengerEXT,
    // Cached because `load_proc_addresses_instance` rewrites the global table.
    fp_destroy_debug_messenger: vk.ProcDestroyDebugUtilsMessengerEXT,
    // API version requested for this instance (Vulkan 1.0 through 1.3).
    instance_version:           u32,
    // True when `vkGetPhysicalDeviceProperties2` and
    // `vkGetPhysicalDeviceFeatures2` may be used, either because the instance
    // is Vulkan 1.1+ or because the KHR extension was enabled on a Vulkan 1.0
    // instance.
    has_properties2:            bool,
    // Command-encoder resets observed before idle spare command buffers are
    // trimmed from the pool.
    command_pool_trim_window:   u32,
}

/*
Returns the Vulkan payload stored on the core `Instance` entry.

Panics when `instance` is `nil` or was created without Vulkan active.
*/
@(require_results)
vk_instance_get_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^VK_Instance_Impl {
    native := _instance_backend_native(instance, .Vulkan, loc)
    assert_contextless(native != nil, "invalid Vulkan instance", loc)
    return cast(^VK_Instance_Impl)native
}

/*
Returns resource registry counts for the instance.

The Vulkan backend does not keep those counters, so the report is all zeros.
*/
vk_generate_report :: proc(instance: Instance, loc := #caller_location) -> Global_Report {
    // Registry bookkeeping is not tracked by this backend.
    return {}
}

/*
Creates a Vulkan surface payload for the core surface `core`.

Pick the `descriptor.source` variant that matches the platform you are on:
Wayland, XCB or Xlib on Linux, an HWND on Windows, or a Metal layer on Darwin.
The matching WSI extension must also have been enabled when the instance was
created. The core surface owns the label and instance reference; this only
wraps the native handle and creates the Vulkan payload.

Inputs:

- `instance`: Vulkan instance whose `VkInstance` owns the new surface.
- `core`: Core surface header that keeps the surface alive and stores config.
- `descriptor`: Native surface handles.
- `loc`: Caller location reported if validation or allocation fails.

Returns:

- The Vulkan surface payload as `rawptr`, or `nil` when the native surface or
  its backing allocation could not be created.

Note:

- Bad source handles or a missing WSI extension still panic; the wrong source
  variant is logged and returns failure so other backends can try.
*/
@(require_results)
vk_instance_create_surface :: proc(
    instance: Instance,
    core: ^_Surface_Impl,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> (
    native: rawptr,
    ok: bool,
) {
    impl := vk_instance_get_impl(instance, loc)

    // Filled by the platform-specific creation call below.
    vk_surface: vk.SurfaceKHR

    when ODIN_OS == .Linux {
        #partial switch source in descriptor.source {
        case Surface_Source_Wayland_Surface:
            // Wayland requires both the compositor display and its surface.
            assert(source.surface != nil, "VULKAN: Invalid Wayland surface", loc)
            assert(source.display != nil, "VULKAN: Invalid Wayland display", loc)
            ensure(
                vk.CreateWaylandSurfaceKHR != nil,
                "VULKAN: VK_KHR_wayland_surface is not enabled by this instance",
                loc,
            )
            ci := vk.WaylandSurfaceCreateInfoKHR {
                sType   = .WAYLAND_SURFACE_CREATE_INFO_KHR,
                surface = auto_cast source.surface,
                display = auto_cast source.display,
            }
            vk_check(vk.CreateWaylandSurfaceKHR(impl.vk_instance, &ci, nil, &vk_surface))
        case Surface_Source_XCB_Window:
            // XCB needs the server connection and a nonzero window id.
            assert(source.connection != nil, "VULKAN: Invalid XCB connection", loc)
            assert(source.window != 0, "VULKAN: Invalid XCB window", loc)
            ensure(
                vk.CreateXcbSurfaceKHR != nil,
                "VULKAN: VK_KHR_xcb_surface is not enabled by this instance",
                loc,
            )
            ci := vk.XcbSurfaceCreateInfoKHR {
                sType      = .XCB_SURFACE_CREATE_INFO_KHR,
                connection = auto_cast source.connection,
                window     = auto_cast source.window,
            }
            vk_check(vk.CreateXcbSurfaceKHR(impl.vk_instance, &ci, nil, &vk_surface))
        case Surface_Source_Xlib_Window:
            // Xlib uses the display pointer and the X window id.
            assert(source.display != nil, "VULKAN: Invalid Xlib display", loc)
            assert(source.window != 0, "VULKAN: Invalid Xlib window", loc)
            ensure(
                vk.CreateXlibSurfaceKHR != nil,
                "VULKAN: VK_KHR_xlib_surface is not enabled by this instance",
                loc,
            )
            ci := vk.XlibSurfaceCreateInfoKHR {
                sType  = .XLIB_SURFACE_CREATE_INFO_KHR,
                dpy    = auto_cast source.display,
                window = auto_cast source.window,
            }
            vk_check(vk.CreateXlibSurfaceKHR(impl.vk_instance, &ci, nil, &vk_surface))
        case:
            log.errorf("VULKAN: Invalid surface source for Linux", location = loc)
            return nil, false
        }
    } else when ODIN_OS == .Windows {
        #partial switch source in descriptor.source {
        case Surface_Source_Windows_HWND:
            // Windows surfaces wrap an HWND; the module instance is optional.
            assert(source.hwnd != nil, "VULKAN: Invalid Windows HWND", loc)
            ensure(
                vk.CreateWin32SurfaceKHR != nil,
                "VULKAN: VK_KHR_win32_surface is not enabled by this instance",
                loc,
            )
            ci := vk.Win32SurfaceCreateInfoKHR {
                sType     = .WIN32_SURFACE_CREATE_INFO_KHR,
                hinstance = auto_cast source.hinstance,
                hwnd      = auto_cast source.hwnd,
            }
            vk_check(vk.CreateWin32SurfaceKHR(impl.vk_instance, &ci, nil, &vk_surface))
        case:
            log.errorf("VULKAN: Invalid surface source for Windows", location = loc)
            return nil, false
        }
    } else when ODIN_OS == .Darwin {
        #partial switch source in descriptor.source {
        case Surface_Source_Metal_Layer:
            // MoltenVK presents through a CAMetalLayer.
            assert(source.layer != nil, "VULKAN: Invalid Darwin metal layer", loc)
            ensure(
                vk.CreateMetalSurfaceEXT != nil,
                "VULKAN: VK_EXT_metal_surface is not enabled by this instance",
                loc,
            )
            ci := vk.MetalSurfaceCreateInfoEXT {
                sType  = .METAL_SURFACE_CREATE_INFO_EXT,
                pLayer = auto_cast source.layer,
            }
            vk_check(vk.CreateMetalSurfaceEXT(impl.vk_instance, &ci, nil, &vk_surface))
        case:
            log.errorf("VULKAN: Invalid surface source for Darwin", location = loc)
            return nil, false
        }
    } else {
        #panic("VULKAN: Unsupported platform")
    }

    // A successful creation must yield a usable native handle.
    ensure(vk_surface != {}, "VULKAN: Failed to create vk.SurfaceKHR", loc)

    // The payload links back to the core surface and starts with a small
    // submit-history reservation for latency tracking.
    surface_impl := new_clone(
        VK_Surface_Impl {
            base           = core,
            vk_surface     = vk_surface,
            get_next_image = true,
        },
        core.allocator,
    )
    if surface_impl == nil {
        // Allocation failure rolls back the native object created above.
        vk.DestroySurfaceKHR(impl.vk_instance, vk_surface, nil)
        return nil, false
    }
    surface_impl.submit_history.allocator = core.allocator
    reserve(&surface_impl.submit_history, 4)
    return rawptr(surface_impl), true
}

/*
Returns the WGSL language extensions Vulkan can compile.

The set is fixed in `WGSL_LANGUAGE_FEATURES_VULKAN`. The returned slice is
allocated with `allocator`; release it with
`supported_wgsl_language_features_free_members` using the same allocator.
*/
vk_instance_get_wgsl_language_features :: proc(
    instance: Instance,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Supported_WGSL_Language_Features {
    features := make(
        []WGSL_Language_Feature_Name,
        len(WGSL_LANGUAGE_FEATURES_VULKAN),
        allocator,
    )
    copy(features, WGSL_LANGUAGE_FEATURES_VULKAN)
    return Supported_WGSL_Language_Features{features = features}
}

/*
Checks whether Vulkan supports one WGSL language extension.

Looks for `feature` in `WGSL_LANGUAGE_FEATURES_VULKAN`; unknown names return
`false`.
*/
@(require_results)
vk_instance_has_wgsl_language_feature :: proc(
    instance: Instance,
    feature: WGSL_Language_Feature_Name,
    loc := #caller_location,
) -> bool {
    for supported in WGSL_LANGUAGE_FEATURES_VULKAN {
        if supported == feature {
            return true
        }
    }
    return false
}

/*
Does nothing for Vulkan.

Work here is synchronous, and future callbacks run from `vk_instance_wait_any`
or queue completion, so there is no separate event loop to pump.
*/
vk_instance_process_events :: proc(instance: Instance, loc := #caller_location) {
    // Vulkan work is synchronous here and callbacks are resolved by
    // `instance_wait_any`, so there is nothing to pump.
}

/*
Picks the best Vulkan physical device for `options` and wraps it as an
`Adapter`.

Devices that fail `vk_create_adapter`'s capability checks are skipped. The
rest are scored by `force_fallback_adapter`, then power preference, then
`maxImageDimension2D`; candidates that lose release their resources and
instance reference right away. If `options.compatible_surface` is set, it has
to belong to this instance and each candidate has to be able to present to
it.

Inputs:

- `instance`: Vulkan instance whose physical devices are enumerated.
- `options`: Hard filters (`backend_type`, `force_fallback_adapter`,
  `compatible_surface`) plus the advisory `power_preference` ranking.
- `loc`: Caller location used for surface validation and adapter creation.

Returns:

- The highest-scoring suitable adapter, or `{}` if none match or allocating
  the winning adapter fails.

Note:

- `force_fallback_adapter` rejects every device whose Vulkan device type is
  not `.CPU`; if the machine has no CPU device, this returns `{}`.
*/
vk_instance_create_adapter :: proc(
    instance: Instance,
    options: Request_Adapter_Options = {},
    loc := #caller_location,
) -> Adapter {
    impl := vk_instance_get_impl(instance, loc)

    // Reject backends other than Vulkan before enumerating devices.
    if options.backend_type != .Undefined && options.backend_type != .Vulkan {
        return {}
    }

    // A compatible surface must belong to this instance so its `VkSurfaceKHR`
    // can be queried against this instance's physical devices.
    if options.compatible_surface != {} {
        surface_impl := vk_surface_get_impl(options.compatible_surface, loc)
        if surface_impl.instance != instance {
            log.errorf("VULKAN: compatible_surface belongs to another instance", location = loc)
            return {}
        }
    }

    // Temporary storage for the physical-device list.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Query the physical-device count first, then fill a temporary slice.
    device_count: u32
    res := vk.EnumeratePhysicalDevices(impl.vk_instance, &device_count, nil)
    if res != .SUCCESS {
        log.errorf("vk.EnumeratePhysicalDevices failed: %v", res)
        return {}
    }
    physical_devices := make([]vk.PhysicalDevice, device_count, ta)
    res = vk.EnumeratePhysicalDevices(impl.vk_instance, &device_count, raw_data(physical_devices))
    if res != .SUCCESS {
        log.errorf("vk.EnumeratePhysicalDevices failed: %v", res)
        return {}
    }

    // Track the best candidate while owning every candidate's resources.
    suitable_device: VK_Adapter_Impl
    has_suitable_device := false
    best_score: u32

    for pd in physical_devices {
        adapter, adapter_ok := vk_create_adapter(pd, instance, options.compatible_surface)
        if !adapter_ok {
            continue
        }

        // A zero score is a hard filter (currently force_fallback_adapter).
        score := _adapter_rate(
            adapter.device_type,
            adapter.limits.max_texture_dimension_2d,
            options,
        )
        if score == 0 {
            vk_adapter_release_internal(&adapter)
            continue
        }

        if !has_suitable_device || score > best_score {
            // Replace the previous best and release its resources.
            if has_suitable_device {
                vk_adapter_release_internal(&suitable_device)
            }
            best_score = score
            suitable_device = adapter
            has_suitable_device = true
        } else {
            // Free this losing candidate immediately.
            vk_adapter_release_internal(&adapter)
        }
    }

    if !has_suitable_device {
        log.error("VULKAN: no suitable adapter found")
        return {}
    }

    // Move the winning stack candidate to persistent storage.
    adapter_impl := new_clone(suitable_device, impl.allocator)
    if adapter_impl == nil {
        // The winning candidate still owns its allocations and instance ref.
        vk_adapter_release_internal(&suitable_device)
        return {}
    }
    init_ref(adapter_impl)
    return Adapter(adapter_impl)
}

/*
Lists every Vulkan physical device as an `Adapter`.

The returned slice is allocated with `allocator` and holds one reference per
adapter; release each adapter with `vk_adapter_release` and free the slice with
`delete(adapters, allocator)`. An empty `options.backends` or a set containing
`.Vulkan` lists this backend; any other filter returns `nil`. A device that
cannot be wrapped, or whose adapter allocation fails, is skipped and its
temporary candidate is released.

Inputs:

- `instance`: Vulkan instance whose physical devices are enumerated.
- `options`: Backend filter for the returned adapters.
- `allocator`: Allocator for the returned slice of adapter handles.
- `loc`: Caller location passed through to adapter creation.

Returns:

- A caller-owned slice of adapters, or `nil` if enumeration fails or the
  backend filter excludes Vulkan.
*/
vk_instance_enumerate_adapters :: proc(
    instance: Instance,
    options: Instance_Enumerate_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Adapter {
    impl := vk_instance_get_impl(instance, loc)

    // An empty backend set means all backends; otherwise Vulkan must be listed.
    if options.backends != {} && .Vulkan not_in options.backends {
        return nil
    }

    // Temporary storage for the physical-device list.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Query the count first, then fill a temporary slice of handles.
    device_count: u32
    res := vk.EnumeratePhysicalDevices(impl.vk_instance, &device_count, nil)
    if res != .SUCCESS {
        log.errorf("vk.EnumeratePhysicalDevices failed: %v", res)
        return nil
    }
    physical_devices := make([]vk.PhysicalDevice, device_count, ta)
    res = vk.EnumeratePhysicalDevices(impl.vk_instance, &device_count, raw_data(physical_devices))
    if res != .SUCCESS {
        log.errorf("vk.EnumeratePhysicalDevices failed: %v", res)
        return nil
    }

    // Build the caller-owned adapter list; losers are released on allocation
    // failure so they do not leak their instance reference.
    adapters := make([dynamic]Adapter, 0, device_count, allocator)
    for pd in physical_devices {
        adapter, ok := vk_create_adapter(pd, instance, {}, loc)
        if !ok {
            continue
        }

        adapter_impl := new_clone(adapter, impl.allocator)
        if adapter_impl == nil {
            vk_adapter_release_internal(&adapter)
            continue
        }
        init_ref(adapter_impl)
        append(&adapters, Adapter(adapter_impl))
    }

    return adapters[:]
}

/*
Destroys the Vulkan instance payload.

Called by the core instance once its reference count reaches zero, so this
only tears down backend-owned state: it destroys the debug messenger and
`VkInstance`, releases the process-wide loader reference and frees the payload.
The core instance header, future registry and debug label are owned by the core
and are not touched here.
*/
vk_release_backend_instance :: proc(instance: Instance, loc := #caller_location) {
    impl := vk_instance_get_impl(instance, loc)
    // Use the payload allocator for all frees below.
    context.allocator = impl.allocator

    // Prefer the per-instance destroy function captured at creation, then
    // fall back to the current global table if it was unavailable.
    if impl.vk_debug_messenger != {} {
        if impl.fp_destroy_debug_messenger != nil {
            impl.fp_destroy_debug_messenger(impl.vk_instance, impl.vk_debug_messenger, nil)
        } else {
            vk.DestroyDebugUtilsMessengerEXT(impl.vk_instance, impl.vk_debug_messenger, nil)
        }
    }

    // Destroy the Vulkan instance before dropping the loader reference, so the
    // loader remains loaded for the call.
    vk.DestroyInstance(impl.vk_instance, nil)
    _ = vk_initialization(.Uninit)
    free(impl, impl.allocator)
}

/*
Frees the feature-name slice with `allocator`.

This is the release hook paired with `vk_get_instance_features`; pass the
same allocator that was active when the slice was created.
*/
vk_supported_instance_features_free_members :: proc(
    features: []Instance_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}

/*
Frees the slice returned by `vk_instance_get_wgsl_language_features`.

Pass the same allocator that was active when the slice was created.
*/
vk_supported_wgsl_language_features_free_members :: proc(
    features: []WGSL_Language_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}
