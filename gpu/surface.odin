#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"

/*
Handle to a presentable surface.

A `Surface` represents a platform-specific surface (e.g. a window) onto which
rendered images may be presented. A `Surface` may be created with the
function `instance_create_surface`.

This type is unique to our API. In the WebGPU specification,
[`GPUCanvasContext`](https://gpuweb.github.io/gpuweb/#canvas-context) serves
a similar role.
*/
Surface :: distinct rawptr

/*
The color space in which the presentation engine interprets the values
written to a surface texture.
*/
Surface_Color_Space :: enum u32 {
    // `Srgb` is supported.
    Srgb,
    // `Extended_Srgb_Linear` is supported.
    Extended_Srgb_Linear,
    // `Display_P3` is supported.
    Display_P3,
    // `Bt2100_Pq` is supported.
    Bt2100_Pq,
    // `Bt2100_Hlg` is supported.
    Bt2100_Hlg,
    // `Extended_Srgb` is supported.
    Extended_Srgb,
    // `Extended_Display_P3` is supported.
    Extended_Display_P3,
}

/*
A set of `Surface_Color_Space`s supported by a surface for a particular
texture format.

Reported per format in `Surface_Capabilities.formats` via
`Surface_Format_Capabilities`.
*/
Surface_Color_Spaces :: distinct bit_set[Surface_Color_Space;u32]

/*
A texture format supported by a surface, together with the color spaces in
which the surface can present it.
*/
Surface_Format_Capabilities :: struct {
    // The texture format.
    format:       Texture_Format,
    // The set of color spaces the surface supports for this format.
    //
    // This reports which color spaces the surface can be *configured* with; it
    // does not reflect whether the display is currently in HDR mode. For the
    // display's live HDR state.
    //
    // Guaranteed to be non-empty.
    color_spaces: Surface_Color_Spaces,
}

/*
Defines the capabilities of a given surface and adapter.
*/
Surface_Capabilities :: struct {
    // List of supported formats to use with the given adapter. The first format
    // in the slice is preferred.
    //
    // Only contains formats that can be configured with the default
    // `Surface_Color_Space.Auto`; formats available exclusively in
    // explicit-opt-in (wide-gamut / HDR) color spaces appear only in
    // `format_capabilities`.
    //
    // Returns an empty slice if the surface is incompatible with the adapter.
    formats:             []Texture_Format,
    // List of supported formats together with the color spaces supported for
    // each format, in the same preference order as `formats`.
    //
    // Returns an empty slice if the surface is incompatible with the adapter.
    format_capabilities: []Surface_Format_Capabilities,
    // List of supported presentation modes to use with the given adapter.
    //
    // Returns an empty vector if the surface is incompatible with the adapter.
    present_modes:       []Present_Mode,
    // List of supported alpha modes to use with the given adapter.
    //
    // Will return at least one element, `Opaque` or `Inherit`.
    alpha_modes:         []Composite_Alpha_Mode,
    // Bitflag of supported texture usages for the surface to use with the given adapter.
    //
    // The usage `Render_Attachment` is guaranteed.
    usages:              Texture_Usages,
}

/*
Color-management options for a surface configuration.
*/
Surface_Color_Management :: struct {
    // The color space used for presentation.
    color_space:       Predefined_Color_Space,
    // Tone mapping applied when presenting HDR content.
    tone_mapping_mode: Tone_Mapping_Mode,
}

/*
Vulkan-specific swapchain creation flags.

Matches `VkSwapchainCreateFlagBitsKHR`.
*/
Vulkan_Swapchain_Create_Flag :: enum u32 {
    Split_Instance_Bind_Regions           = 0,
    Protected                             = 1,
    Mutable_Format                        = 2,
    Deferred_Memory_Allocation            = 3,
    Present_Id_2                          = 6,
    Present_Wait_2                        = 7,
    Multisampled_Render_To_Single_Sampled = 8,
    Present_Timing                        = 9,
}

/*
Bit set of `Vulkan_Swapchain_Create_Flag` values.
*/
Vulkan_Swapchain_Create_Flags :: distinct bit_set[Vulkan_Swapchain_Create_Flag;u32]

/*
Vulkan-specific options for `surface_configure()`.

These options are consumed only by the configuration call that receives
them; they are not stored or returned by `surface_get_configuration()`.
Configure again with the same options after a resize or unconfigure.
*/
Vulkan_Surface_Configuration :: struct {
    // Flags included in `VkSwapchainCreateInfoKHR::flags`. The backend adds
    // `Mutable_Format` automatically when `view_formats` requires it.
    swapchain_create_flags: Vulkan_Swapchain_Create_Flags,
    // Raw pointer to a caller-owned `pNext` chain of Vulkan structures that
    // extend `VkSwapchainCreateInfoKHR` (for example
    // `VkSwapchainLatencyCreateInfoNV`). Extensions used by the chain must be
    // enabled on the device.
    //
    // The chain must remain valid and unmodified until `surface_configure()`
    // returns. The Vulkan backend links its internal structures ahead of this
    // chain without modifying the caller's chain.
    swapchain_create_chain: rawptr,
}

/*
Backend-specific options for `surface_configure()`.

Backends that do not support the specified options reject the configuration
with a validation error.
*/
Surface_Backend_Options :: struct {
    // Options for the Vulkan backend's swapchain creation.
    vulkan: Vulkan_Surface_Configuration,
}

/*
Returns true when no backend-specific surface option is set.

Inputs:

- `options`: Backend options to inspect.

Returns:

- `true` when no option field is set.
*/
surface_backend_options_is_empty :: proc(options: Surface_Backend_Options) -> bool {
    return(
        options.vulkan.swapchain_create_flags == {} &&
        options.vulkan.swapchain_create_chain == nil \
    )
}

/*
Describes a `Surface`.

For use with `surface_configure`.

Corresponds to [WebGPU `GPUCanvasConfiguration`](
https://gpuweb.github.io/gpuweb/#canvas-configuration).
*/
Surface_Configuration :: struct {
    device:                        Device,
    // The usage of the swap chain. The only usage guaranteed to be supported is
    // `Render_Attachment`.
    usage:                         Texture_Usages,
    // The texture format of the swap chain. The only formats that are
    // guaranteed are `BGRA8_Unorm` and `BGRA8_Unorm_Srgb`.
    format:                        Texture_Format,
    // The color space in which the presentation engine interprets the values
    // written to the swap chain.
    //
    // The supported color spaces for each format are listed in
    // `Surface_Capabilities.format_capabilities`. The default is supported for
    // every format in `Surface_Capabilities.formats`; any other value must be
    // present in the format's `Surface_Format_Capabilities.color_spaces` set.
    color_space:                   Surface_Color_Space,
    // Width of the swap chain. Must be the same size as the surface, and nonzero.
    //
    // If this is not the same size as the underlying surface (e.g. if it is
    // set once, and the window is later resized), the behaviour is defined
    // but platform-specific, and may change in the future (currently macOS
    // scales the surface, other platforms may do something else).
    width:                         u32,
    // Height of the swap chain. Must be the same size as the surface, and nonzero.
    //
    // If this is not the same size as the underlying surface (e.g. if it is
    // set once, and the window is later resized), the behaviour is defined
    // but platform-specific, and may change in the future (currently macOS
    // scales the surface, other platforms may do something else).
    height:                        u32,
    // Presentation mode of the swap chain. Fifo is the only mode guaranteed to
    // be supported. `FifoRelaxed`, `Immediate`, and `Mailbox` will crash if
    // unsupported, while `AutoVsync` and `AutoNoVsync` will gracefully do a
    // designed sets of fallbacks if their primary modes are unsupported.
    present_mode:                  Present_Mode,
    // Desired maximum number of monitor refreshes between a
    // `surface_get_current_texture` call and the texture being presented to the
    // screen. This is sometimes called "Frames in Flight".
    //
    // Defaults to `2` when created via `surface_get_default_config` as this is
    // a reasonable default.
    //
    // This is ultimately a hint to the backend implementation and will always
    // be clamped to the supported range.
    //
    // Typical values are `1` to `3`, but higher values are valid, though likely
    // to be clamped.
    //
    // - Choose `1` to minimize latency above all else. This only gives a single
    //   monitor refresh for all of the CPU and GPU work to complete. ⚠️ As a
    //   result of these short swapchains, the CPU and GPU cannot run in
    //   parallel, prioritizing latency over throughput. For applications like
    //   GUIs doing a small amount of GPU work each frame that need low latency,
    //   this is a reasonable choice.
    // - Choose `2` for a balance between latency and throughput. The CPU and
    //   GPU both can each use a full monitor refresh to do their computations.
    //   This is a reasonable default for most applications.
    // - Choose `3` or higher to maximize throughput, sacrificing latency when
    //   the CPU and GPU are using less than a full monitor refresh each. For
    //   applications that use CPU-side pipelining of frames this may be a
    //   reasonable choice. ⚠️ On 60hz displays the latency can be very
    //   noticeable.
    //
    // This maps to the backend in the following ways:
    //
    // - Vulkan: Number of frames in the swapchain is
    //   `desired_maximum_frame_latency + 1`, clamped to the supported range.
    //   Acquire additionally waits while more than `desired_maximum_frame_latency`
    //   submissions are still outstanding, bounding queue depth and latency
    //   (but not frame rate: mailbox still presents as fast as rendered).
    // - DX12: Calls `IDXGISwapChain2::SetMaximumFrameLatency`.
    // - DX11: Uses a waitable swapchain with `SetMaximumFrameLatency`, and waits
    //   before the first frame/render work to avoid DXGI's extra Present queue
    //   latency.
    // - Metal: Sets the `maximumDrawableCount` of the underlying `CAMetalLayer`
    //   to `desired_maximum_frame_latency + 1`, clamped to the supported range.
    // - OpenGL: Ignored
    //
    // It also has various subtle interactions with various present modes and
    // APIs.
    //
    // - DX12 + Mailbox: Limits framerate to `desired_maximum_frame_latency *
    //   Monitor Hz` fps.
    // - Vulkan/Metal + Mailbox: If this is set to `2`, limits framerate to `2 *
    //   Monitor Hz` fps. `3` or higher is unlimited.
    desired_maximum_frame_latency: u32,
    // Specifies how the alpha channel of the textures should be handled during
    // compositing.
    alpha_mode:                    Composite_Alpha_Mode,
    // Specifies what view formats will be allowed when calling
    // `texture_create_view` on the texture returned by
    // `surface_get_current_texture`.
    //
    // View formats of the same format as the texture are always allowed.
    //
    // Note:                       currently, only the srgb-ness is allowed to change. (ex:
    // `RGBA8_Unorm` texture + `RGBA8_Unorm_Srgb` view)
    view_formats:                  []Texture_Format,
}

/*
Surface texture that can be rendered to.
*/
Surface_Texture :: struct {
    // The surface where this texture belong to.
    surface: Surface,
    // Accessible view of the frame.
    texture: Texture,
    // Result of a call to `surface_get_current_texture`.
    status:  Surface_Get_Current_Texture_Status,
}

/*
Used in  `Surface_Descriptor` to make an `Surface` wrapping an Android `ANativeWindow.`
*/
Surface_Source_Android_Native_Window :: struct {
    // The pointer to the `ANativeWindow` that will be wrapped by the `Surface`.
    window: rawptr,
}

/*
Used in `Surface_Descriptor` to make an `Surface` wrapping a html `selector` id.
*/
Surface_Source_Canvas_HTML_Selector :: struct {
    // The html `selector` id that will be wrapped by the `Surface`.
    selector: string,
}

/*
Used in `Surface_Descriptor` to make an `Surface` wrapping a `CAMetalLayer`.
*/
Surface_Source_Metal_Layer :: struct {
    // The pointer to the `CAMetalLayer` that will be wrapped by the `Surface`.
    layer: rawptr,
}

/*
Used in `Surface_Descriptor` to make an `Surface` wrapping a `Wayland` `wl_surface`.
*/
Surface_Source_Wayland_Surface :: struct {
    // A `wl_display`for this Wayland instance.
    display: rawptr,
    // A `wl_surface` that will be wrapped by the `Surface`
    surface: rawptr,
}

/*
Used in `Surface_Descriptor` to make an `Surface` wrapping a Windows `HWND`.
*/
Surface_Source_Windows_HWND :: struct {
    // The `HINSTANCE` for this application. Most commonly
    // `win32.GetModuleHandle(nil)`.
    hinstance: rawptr,
    // The `HWND` that will be wrapped by the `Surface`.
    hwnd:      rawptr,
}

/*
Used in `Surface_Descriptor` to make an `Surface` wrapping a `XCB` `xcb_window_t`.
*/
Surface_Source_XCB_Window :: struct {
    // The `xcb_connection_t` for the connection to the X server.
    connection: rawptr,
    // The `xcb_window_t` for the window that will be wrapped by the `Surface`.
    window:     u32,
}

/*
Used in `Surface_Descriptor` to make an `Surface` wrapping a `Xlib` window.
*/
Surface_Source_Xlib_Window :: struct {
    // A pointer to the `Display` connected to the X server.
    display: rawptr,
    // The `Window` that will be wrapped by the `Surface`.
    window:  u64,
}

/*
Used in `Surface_Descriptor` to wrap a Swapchain panel native object.
*/
Surface_Source_Swap_Chain_Panel :: struct {
    panel_native: rawptr,
}

/*
Used in `Surface_Descriptor` to wrap an OHOS native window.
*/
Surface_Source_Ohos_Native_Window :: struct {
    window: rawptr,
}

/*
Platform-specific surface source.
*/
Surface_Source :: union {
    Surface_Source_Android_Native_Window,
    Surface_Source_Canvas_HTML_Selector,
    Surface_Source_Metal_Layer,
    Surface_Source_Wayland_Surface,
    Surface_Source_Windows_HWND,
    Surface_Source_XCB_Window,
    Surface_Source_Xlib_Window,
    Surface_Source_Swap_Chain_Panel,
    Surface_Source_Ohos_Native_Window,
}

/*
Describes a `Surface`.

For use with `instance_create_surface`.
*/
Surface_Descriptor :: struct {
    // Debug label of a surface.
    label:  string,
    // Platform-specific surface source.
    source: Surface_Source,
}

/*
Returns a reasonable default configuration for `surface` and `adapter`.

Picks the adapter's preferred format, `Fifo` presentation when available,
opaque alpha when available, and `Srgb`; `width` and `height` are used as-is.

Inputs:

- `surface`: Surface being configured.
- `adapter`: Adapter used to query capabilities for the default.
- `width`: Requested swapchain width.
- `height`: Requested swapchain height.
- `allocator`: Allocator used for temporary capability queries.

Returns:

- Default surface configuration for the surface and adapter.
*/
surface_get_default_config :: proc(
    surface: Surface,
    adapter: Adapter,
    width: u32,
    height: u32,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Surface_Configuration {
    caps := surface_get_capabilities(surface, adapter, allocator, loc)
    defer surface_capabilities_free_members(caps, allocator, loc)

    // Start from the guaranteed baseline and prefer adapter defaults.
    config := Surface_Configuration {
        usage                         = {.Render_Attachment},
        width                         = width,
        height                        = height,
        color_space                   = .Srgb,
        desired_maximum_frame_latency = 2,
    }
    if len(caps.formats) > 0 {
        config.format = caps.formats[0]
    }
    // Prefer Fifo when available, otherwise use the adapter's first mode.
    if len(caps.present_modes) > 0 {
        config.present_mode = caps.present_modes[0]
        for mode in caps.present_modes {
            if mode == .Fifo {
                config.present_mode = .Fifo
                break
            }
        }
    }
    // Prefer opaque alpha when available, otherwise use the first mode.
    if len(caps.alpha_modes) > 0 {
        config.alpha_mode = caps.alpha_modes[0]
        for mode in caps.alpha_modes {
            if mode == .Opaque {
                config.alpha_mode = .Opaque
                break
            }
        }
    }
    return config
}

/*
Returns the surface's current configuration.

The second result is false when the surface has not been configured. The
returned `view_formats` slice is borrowed.

Inputs:

- `surface`: Surface whose configuration is queried.

Returns:

- The active configuration and whether the surface is configured.
*/
surface_get_configuration :: proc(
    surface: Surface,
    loc := #caller_location,
) -> (
    Surface_Configuration,
    bool,
) {
    impl := _surface_get_internal_impl(surface, loc)
    backend := _surface_active_backend(impl)
    api := backend.api
    // Unconfigured or unsupported surfaces have no active payload.
    if backend.native == nil || api == nil {
        return {}, false
    }
    surface_api := &api.surface
    return surface_api.get_configuration(surface, loc)
}

/*
Configures the surface's swapchain for rendering with `config.device`.

The device must be compatible with the surface, the format must be supported,
and width/height must be nonzero. Invalid configurations are reported through
the device's validation path. Backend-specific options are passed in
`backend_options`; backends that do not support them report a validation error.
These options are consumed for this call only and are not returned by
`surface_get_configuration()`.

Inputs:

- `surface`: Surface being configured.
- `config`: Swapchain format, usage, size and color settings.
- `backend_options`: Optional backend-specific swapchain options.
*/
surface_configure :: proc(
    surface: Surface,
    config: Surface_Configuration,
    backend_options := Surface_Backend_Options{},
    loc := #caller_location,
) {
    impl := _surface_get_internal_impl(surface, loc)
    // A surface cannot be configured without a device.
    if config.device == nil {
        return
    }
    device_impl := _device_get_internal_impl(config.device, loc)
    device_api := device_impl.api
    if device_api == nil {
        gpu_report_validation_error(config.device, "device has no backend table", loc)
        return
    }

    // Select the surface payload matching the device's backend.
    tag := device_api.backend
    backend := impl.backends[tag]
    api := backend.api
    if backend.native == nil || api == nil {
        gpu_report_validation_error(
            config.device,
            "surface has no payload for the device backend",
            loc,
        )
        return
    }
    if impl.active_backend != .Undefined && impl.active_backend != tag {
        gpu_report_validation_error(
            config.device,
            "surface is already configured with another backend",
            loc,
        )
        return
    }

    surface_api := &api.surface
    surface_api.configure(surface, config, backend_options, loc)
    _, configured := surface_api.get_configuration(surface, loc)
    // Only publish active state after the backend accepts the configuration.
    if configured {
        impl.active_backend = tag
        impl.device = config.device
        // Mirror the active backend table on the common dispatch header.
        impl.object.api = api
    } else if impl.active_backend == tag {
        // A runtime configure failure may have torn down the previous
        // swapchain; clear the stale core state so another backend can be
        // configured and old frames cannot present.
        impl.active_backend = .Undefined
        impl.device = {}
        impl.config = {}
        impl.acquired_texture = {}
        instance_impl := _instance_get_internal_impl(impl.instance, loc)
        impl.object.api = instance_impl.api
    }
}

/*
Returns the surface capabilities for `adapter`.

The returned slices are allocated with `allocator`; free them with
`surface_capabilities_free_members()`. An incompatible adapter returns empty
slices.

Inputs:

- `surface`: Surface whose capabilities are queried.
- `adapter`: Adapter to query against.
- `allocator`: Allocator for the returned capability slices.

Returns:

- Supported formats, present modes, alpha modes and usages.
*/
surface_get_capabilities :: proc(
    surface: Surface,
    adapter: Adapter,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Surface_Capabilities {
    if surface == nil || adapter == nil {
        return {}
    }
    impl := _surface_get_internal_impl(surface, loc)
    adapter_impl := _adapter_get_internal_impl(adapter, loc)
    adapter_api := adapter_impl.api
    if adapter_api == nil {
        return {}
    }

    // Match the adapter's backend payload before querying capabilities.
    backend := impl.backends[adapter_api.backend]
    api := backend.api
    if backend.native == nil || api == nil {
        return {}
    }
    surface_api := &api.surface
    return surface_api.get_capabilities(surface, adapter, allocator, loc)
}

/*
Acquires the next image from the configured swapchain.

The returned texture must be presented with `surface_texture_present()` or
retired with `surface_texture_discard()` before the next acquire.

Inputs:

- `surface`: Configured surface to acquire from.

Returns:

- The acquired surface texture, with a `.Lost` status when unavailable.
*/
surface_get_current_texture :: proc(
    surface: Surface,
    loc := #caller_location,
) -> Surface_Texture {
    // A null handle cannot be configured or acquired from.
    if surface == nil {
        return Surface_Texture{status = .Lost}
    }
    impl := _surface_get_internal_impl(surface, loc)
    backend := _surface_active_backend(impl)
    api := backend.api
    // Unconfigured surfaces report a lost acquire result.
    if backend.native == nil || api == nil {
        return Surface_Texture{surface = surface, status = .Lost}
    }
    surface_api := &api.surface
    surface_texture := surface_api.get_current_texture(surface, loc)
    if (surface_texture.status == .Success || surface_texture.status == .Suboptimal) &&
       surface_texture.texture != {} {
        impl.acquired_texture = surface_texture.texture
    } else {
        impl.acquired_texture = {}
    }
    return surface_texture
}

/*
Blocks until the swapchain can accept another frame, when the backend has a
frame-latency gate (e.g. a DXGI waitable swapchain).

Call this at the top of the frame loop, before sampling input, to keep
input-to-present latency low. Backends without a gate return immediately.

Inputs:

- `surface`: Surface whose frame gate is waited on.
*/
surface_wait_frame :: proc(surface: Surface, loc := #caller_location) {
    if surface == nil {
        return
    }
    impl := _surface_get_internal_impl(surface, loc)
    backend := _surface_active_backend(impl)
    api := backend.api
    if backend.native == nil || api == nil {
        return
    }
    surface_api := &api.surface
    // Backends without a latency gate leave the hook nil.
    if surface_api.wait_frame != nil {
        surface_api.wait_frame(surface, loc)
    }
}

/*
Presents the most recently acquired surface texture.

Inputs:

- `surface`: Configured surface to present.

Returns:

- Presentation status from the active backend.
*/
surface_present :: proc(surface: Surface, loc := #caller_location) -> Status {
    if surface == nil {
        return .Error
    }
    impl := _surface_get_internal_impl(surface, loc)
    backend := _surface_active_backend(impl)
    api := backend.api
    if backend.native == nil || api == nil {
        return .Error
    }
    surface_api := &api.surface
    status := surface_api.present(surface, loc)
    impl.acquired_texture = {}
    return status
}

/*
Sets the debug label for the surface.

The surface keeps its own copy and forwards it to every active backend payload.

Inputs:

- `surface`: Surface whose label is updated.
- `label`: New debug label.
*/
surface_set_label :: proc(surface: Surface, label: string, loc := #caller_location) {
    impl := _surface_get_internal_impl(surface, loc)
    // Replace the core-owned label copy.
    new_label := label != "" ? strings.clone(label, impl.allocator) : ""
    if impl.label != "" {
        delete(impl.label, impl.allocator)
    }
    impl.label = new_label

    // Sync the label to every live backend surface payload.
    for tag in Backend_Type {
        if tag == .Undefined || tag == .Null {
            continue
        }
        backend := impl.backends[tag]
        api := backend.api
        if backend.native == nil || api == nil {
            continue
        }
        surface_api := &api.surface
        if surface_api.set_label != nil {
            surface_api.set_label(surface, impl.label, loc)
        }
    }
}

/*
Releases the current swapchain configuration.

Existing `Surface_Texture` values from this surface become invalid.

Inputs:

- `surface`: Surface to unconfigure.
*/
surface_unconfigure :: proc(surface: Surface, loc := #caller_location) {
    impl := _surface_get_internal_impl(surface, loc)
    backend := _surface_active_backend(impl)
    api := backend.api
    if backend.native != nil && api != nil {
        surface_api := &api.surface
        if surface_api.unconfigure != nil {
            surface_api.unconfigure(surface, loc)
        }
    }
    // Clear active configuration state.
    impl.active_backend = .Undefined
    impl.device = {}
    impl.config = {}
    impl.acquired_texture = {}
    // Fall back to the primary backend table while unconfigured.
    instance_impl := _instance_get_internal_impl(impl.instance, loc)
    impl.object.api = instance_impl.api
}

/*
Increments the surface's reference count.

Inputs:

- `surface`: Surface receiving another reference.
*/
surface_add_ref :: proc(surface: Surface, loc := #caller_location) {
    impl := _surface_get_internal_impl(surface, loc)
    add_ref(impl, loc)
}

/*
Decrements the surface's reference count, destroying it at zero.

Inputs:

- `surface`: Surface whose reference is released.
*/
surface_release :: proc(surface: Surface, loc := #caller_location) {
    impl := _surface_get_internal_impl(surface, loc)
    if release_ref(impl, loc) {
        // Release every backend payload attached to the surface.
        for tag in Backend_Type {
            if tag == .Undefined || tag == .Null {
                continue
            }
            backend := impl.backends[tag]
            api := backend.api
            if backend.native == nil || api == nil {
                continue
            }
            surface_api := &api.surface
            if surface_api.release != nil {
                surface_api.release(surface, loc)
            }
        }
        // Free owned configuration/label state and drop the instance reference.
        if impl.config.view_formats != nil {
            delete(impl.config.view_formats, impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        instance_release(impl.instance, loc)
        free(impl, impl.allocator)
    }
}

/*
Presents the acquired texture and returns the presentation status.

Inputs:

- `texture`: Acquired surface texture to present.

Returns:

- Presentation status from the surface.
*/
surface_texture_present :: proc(texture: Surface_Texture, loc := #caller_location) -> Status {
    if texture.surface == {} ||
       texture.texture == {} ||
       (texture.status != .Success && texture.status != .Suboptimal) {
        return .Error
    }
    impl := _surface_get_internal_impl(texture.surface, loc)
    if impl.acquired_texture != texture.texture {
        return .Error
    }
    return surface_present(texture.surface, loc)
}

/*
Retires a successfully acquired surface texture when the caller has no work to
present.

Release views and cancel any unfinished encoders that reference the image first;
it must not be used by later submissions. The backend may submit a transition-only
operation and present unchanged or undefined contents to return the acquired
image to the presentation engine.

Inputs:

- `texture`: Acquired surface texture to discard.

Returns:

- Presentation status from the surface.
*/
surface_texture_discard :: proc(texture: Surface_Texture, loc := #caller_location) -> Status {
    if texture.surface == {} ||
       texture.texture == {} ||
       (texture.status != .Success && texture.status != .Suboptimal) {
        return .Error
    }
    impl := _surface_get_internal_impl(texture.surface, loc)
    if impl.acquired_texture != texture.texture {
        return .Error
    }
    backend := _surface_active_backend(impl)
    api := backend.api
    if backend.native == nil || api == nil {
        return .Error
    }
    surface_api := &api.surface
    if surface_api.discard != nil {
        status := surface_api.discard(texture.surface, loc)
        impl.acquired_texture = {}
        return status
    }
    return surface_present(texture.surface, loc)
}

/*
Frees the slices returned by `surface_get_capabilities()`.

Inputs:

- `surface_capabilities`: Capability struct whose owned slices are freed.
- `allocator`: Allocator that was passed to `surface_get_capabilities()`.
*/
surface_capabilities_free_members :: proc(
    surface_capabilities: Surface_Capabilities,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // Free each owned capability slice with the matching allocator.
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

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
One backend payload inside a core `Surface`.
*/
_Surface_Backend :: struct {
    // Backend dispatch table for this payload.
    api:    ^Backend_Api,
    // Native surface object.
    native: rawptr,
}

/*
Core-owned surface state.

Mirrors wgpu's core surface split: the instance owns the active backend set and
tables, while the surface owns one native surface payload per active backend in
`backends`. The core also owns the label, reference count and per-backend
dispatch header; the active backend and pinned device are selected by the last
successful `surface_configure`.
*/
_Surface_Impl :: struct {
    // Common dispatch header; `api` is the active backend table after
    // configure and falls back to the instance's primary table while
    // unconfigured.
    using object:     _Object_Impl,
    // Instance that created this surface; the surface holds a reference to it.
    instance:         Instance,
    // Device pinned by the last successful configure, or nil while unconfigured.
    device:           Device,
    // Core-owned reference count; payloads are released when this hits zero.
    ref:              Ref_Count_Type,
    // Configuration from the last configure for backends that mirror it into
    // the core header; `view_formats` is borrowed from the caller.
    config:           Surface_Configuration,
    // Texture handle returned by the most recent successful acquire, or zero
    // when no frame is outstanding.
    acquired_texture: Texture,
    // Allocator for the core header and per-backend payload allocations.
    allocator:        runtime.Allocator,
    // Core-owned debug label; forwarded to backend payloads by `set_label`.
    label:            string,
    // Backend selected by the last successful configure, or `.Undefined` while
    // unconfigured.
    active_backend:   Backend_Type,
    // Native surface payload and backend table per active instance backend.
    // Entries for backends that rejected the source stay zero.
    backends:         [Backend_Type]_Surface_Backend,
}

/*
Returns the core surface header behind a `Surface` handle.

Inputs:

- `surface`: Non-nil surface handle.

Returns:

- The shared surface header.
*/
_surface_get_internal_impl :: #force_inline proc "contextless" (
    surface: Surface,
    loc := #caller_location,
) -> ^_Surface_Impl {
    // Backends guarantee `_Surface_Impl` sits at offset zero.
    assert_contextless(surface != nil, "invalid surface", loc)
    return cast(^_Surface_Impl)surface
}

/*
Returns the active backend payload of `surface`, or zero when unconfigured.

Inputs:

- `impl`: Shared surface header.

Returns:

- Active backend payload, or a zero payload while unconfigured.
*/
_surface_active_backend :: proc(impl: ^_Surface_Impl) -> _Surface_Backend {
    if impl.active_backend == .Undefined {
        return {}
    }
    return impl.backends[impl.active_backend]
}
