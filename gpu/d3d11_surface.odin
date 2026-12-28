#+build windows
#+vet explicit-allocators
package gpu

import "base:runtime"
import "core:log"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

/*
D3D11 surface payload, swapchain configuration and presentation.

The D3D11 surface wraps a Windows HWND/HINSTANCE, owns a flip-model DXGI
swapchain and a single tracked back-buffer texture, reports capabilities and
present modes, handles frame-latency waits, and tears down swapchain resources
and deferred device work on reconfigure, unconfigure and release.
*/

/*
State for one D3D11 surface payload.

Stores the core surface link, native window handles, current DXGI swapchain and
format, tracked swapchain textures, present/sync flags, acquire state,
frame-latency waitable and cached premultiplied-alpha probe result.
*/
D3D11_Surface_Impl :: struct {
    // Core surface header link (owned by the core surface).
    using base:              ^_Surface_Impl,
    // Native window handle target for the swapchain.
    hwnd:                    win32.HWND,
    // Application instance used for the premultiplied-alpha probe window.
    hinstance:               win32.HINSTANCE,
    // Active DXGI swapchain, or nil while unconfigured.
    swapchain:               ^dxgi.ISwapChain3,
    // DXGI format used to create the swapchain back buffers.
    swapchain_format:        dxgi.FORMAT,
    // Tracked back-buffer textures (flip-model exposes one).
    swapchain_textures:      []Texture,
    // Number of swapchain buffers requested by the configuration.
    buffer_count:            u32,
    // Present sync interval (1 for Fifo, 0 for immediate/mailbox).
    sync_interval:           u32,
    // DXGI present flags including ALLOW_TEARING when enabled.
    present_flags:           dxgi.PRESENT,
    // DXGI swapchain creation flags.
    swapchain_flags:         dxgi.SWAP_CHAIN,
    // Whether tearing presentation was supported at configure time.
    tearing_supported:       bool,
    // Whether a swapchain configuration is currently active.
    configured:              bool,
    // Whether a frame has been acquired and not yet presented.
    acquired:                bool,
    // Swapchain buffer index of the acquired frame.
    acquired_index:          u32,
    // Frame-latency waitable object when the swapchain provides one.
    frame_latency_waitable:  win32.HANDLE,
    // Whether the frame-latency waitable was already waited for this acquire.
    frame_waited:            bool,
    // Whether premultiplied-alpha support was already probed.
    premultiplied_probed:    bool,
    // Cached premultiplied-alpha probe result.
    premultiplied_supported: bool,
    // Adapter for which the cached premultiplied probe result applies.
    premultiplied_adapter:   Adapter,
}

/*
Returns the D3D11 payload behind a core `Surface` handle.

Inputs:

- `surface`: Public core surface handle.

Returns:

- Pointer to the live `D3D11_Surface_Impl`.

Note:

- Panics when the surface has no D3D11 payload.
*/
d3d11_surface_get_impl :: #force_inline proc "contextless" (
    surface: Surface,
    loc := #caller_location,
) -> ^D3D11_Surface_Impl {
    // Resolve the D3D11 payload from the core surface's backend table.
    core := _surface_get_internal_impl(surface, loc)
    backend := core.backends[.D3D11]
    native := backend.native
    assert_contextless(native != nil, "invalid D3D11 surface", loc)
    return cast(^D3D11_Surface_Impl)native
}

/*
Creates a D3D11 surface payload for a core surface.

Inputs:

- `instance`: Instance associated with the surface.
- `core`: Core surface header that owns the payload.
- `descriptor`: Surface descriptor supplying the Windows HWND/HINSTANCE source.

Returns:

- `native`: Allocated `D3D11_Surface_Impl` payload.
- `ok`: `true` on success, `false` for non-Windows sources or nil HWND.

Note:

- Allocates the payload with the core surface allocator and stores the core
  header link; the core owns the label and instance reference.
*/
d3d11_create_surface :: proc(
    instance: Instance,
    core: ^_Surface_Impl,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> (
    native: rawptr,
    ok: bool,
) {
    // Only Windows HWND sources are accepted by the D3D11 surface.
    hwnd: rawptr
    hinstance: rawptr
    #partial switch src in descriptor.source {
    case Surface_Source_Windows_HWND:
        hwnd = src.hwnd
        hinstance = src.hinstance
    case:
        log.error("Direct3D 11 surface source must be a Windows HWND")
        return nil, false
    }
    if hwnd == nil {
        log.error("Direct3D 11 surface HWND is nil")
        return nil, false
    }

    // Allocate and link the backend payload to the core surface header.
    impl := new(D3D11_Surface_Impl, core.allocator)
    if impl == nil {
        return nil, false
    }
    impl.base = core
    impl.hwnd = win32.HWND(hwnd)
    impl.hinstance = win32.HINSTANCE(hinstance)
    return rawptr(impl), true
}

/*
Probes whether DXGI allows tearing presentation on the instance factory.

Inputs:

- `inst_impl`: D3D11 instance owning the DXGI factory.

Returns:

- `true` when `IDXGIFactory5::CheckFeatureSupport(PRESENT_ALLOW_TEARING)` allows
  tearing; `false` otherwise.
*/
d3d11_surface_tearing_supported :: proc(
    inst_impl: ^D3D11_Instance_Impl,
    loc := #caller_location,
) -> bool {
    // Tearing support is queried through the optional IFactory5 interface.
    factory5: ^dxgi.IFactory5
    if inst_impl.dxgi_factory->QueryInterface(dxgi.IFactory5_UUID, cast(^rawptr)&factory5) !=
       win32.S_OK {
        return false
    }
    defer factory5->Release()
    allow: win32.BOOL
    if factory5->CheckFeatureSupport(.PRESENT_ALLOW_TEARING, &allow, size_of(win32.BOOL)) !=
       win32.S_OK {
        return false
    }
    return bool(allow)
}

/*
Probes and caches whether premultiplied-alpha swapchains are supported.

Inputs:

- `impl`: Surface payload caching the probe result per adapter.
- `adapter`: Adapter whose support is probed.
- `adapter_impl`: Adapter implementation providing the probe device.

Returns:

- `true` when a 1x1 premultiplied flip-discard swapchain can be created.

Note:

- Probe creation uses a temporary `STATIC` window and the adapter probe device,
  flushes its immediate context, and destroys the window.
- Results are cached until the adapter handle changes.
*/
@(private = "file")
d3d11_surface_premultiplied_supported :: proc(
    impl: ^D3D11_Surface_Impl,
    adapter: Adapter,
    adapter_impl: ^D3D11_Adapter_Impl,
    loc := #caller_location,
) -> bool {
    // Reuse the cached probe result when the adapter is unchanged.
    if impl.premultiplied_probed && impl.premultiplied_adapter == adapter {
        return impl.premultiplied_supported
    }
    supported := false
    if adapter_impl.probe_device != nil {
        class_buf: [16]u16
        class_name := win32.utf8_to_utf16_buf(class_buf[:], "STATIC")
        probe_hwnd := win32.CreateWindowExW(
            dwExStyle    = 0,
            lpClassName  = cast(win32.LPCWSTR)raw_data(class_name),
            lpWindowName = nil,
            dwStyle      = win32.DWORD(win32.WS_POPUP),
            X            = 0,
            Y            = 0,
            nWidth       = 1,
            nHeight      = 1,
            hWndParent   = nil,
            hMenu        = nil,
            hInstance    = impl.hinstance,
            lpParam      = nil,
        )
        // Probe with a tiny hidden window and premultiplied flip swapchain.
        if probe_hwnd != nil {
            desc := dxgi.SWAP_CHAIN_DESC1 {
                Width = 1,
                Height = 1,
                Format = .B8G8R8A8_UNORM,
                Stereo = false,
                SampleDesc = {Count = 1, Quality = 0},
                BufferUsage = {.RENDER_TARGET_OUTPUT},
                BufferCount = 2,
                Scaling = .STRETCH,
                SwapEffect = .FLIP_DISCARD,
                AlphaMode = .PREMULTIPLIED,
                Flags = {.ALLOW_MODE_SWITCH},
            }
            inst_impl := d3d11_instance_get_impl(impl.base.instance, loc)
            swapchain: ^dxgi.ISwapChain1
            hr := inst_impl.dxgi_factory->CreateSwapChainForHwnd(
                cast(^dxgi.IUnknown)adapter_impl.probe_device,
                probe_hwnd,
                &desc,
                nil,
                nil,
                &swapchain,
            )
            // Success proves premultiplied support; flush the probe context.
            if win32.SUCCEEDED(hr) && swapchain != nil {
                supported = true
                swapchain->Release()
                ctx: ^d3d11.IDeviceContext
                adapter_impl.probe_device->GetImmediateContext(&ctx)
                if ctx != nil {
                    ctx->Flush()
                    ctx->Release()
                }
            }
            win32.DestroyWindow(probe_hwnd)
        }
    }
    // Cache the result keyed by the adapter handle.
    impl.premultiplied_probed = true
    impl.premultiplied_adapter = adapter
    impl.premultiplied_supported = supported
    return supported
}

/*
Reports formats, present modes, alpha modes and usages for an adapter.

Inputs:

- `surface`: Surface being queried.
- `adapter`: Adapter whose compatibility is checked.
- `allocator`: Allocator for the returned capability slices.

Returns:

- `Surface_Capabilities` with supported formats, color-space caps, present
  modes, alpha modes and usages; empty when the adapter is incompatible.

Note:

- Caller frees the slices with `d3d11_surface_capabilities_free_members`.
*/
d3d11_surface_get_capabilities :: proc(
    surface: Surface,
    adapter: Adapter,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Surface_Capabilities {
    impl := d3d11_surface_get_impl(surface)
    caps: Surface_Capabilities
    // Incompatible or missing adapters report an empty capability set.
    if adapter == {} {
        return caps
    }
    adapter_impl := d3d11_adapter_get_impl(adapter, loc)
    if adapter_impl.instance != impl.base.instance {
        return caps
    }

    // Fill fixed format, color-space, present-mode and alpha-mode lists.
    formats := make([]Texture_Format, 4, allocator)
    formats[0] = .BGRA8_Unorm
    formats[1] = .RGBA8_Unorm
    formats[2] = .RGBA16_Float
    formats[3] = .RGB10A2_Unorm
    format_caps := make([]Surface_Format_Capabilities, 4, allocator)
    format_caps[0] = Surface_Format_Capabilities {
        format       = .BGRA8_Unorm,
        color_spaces = {.Srgb},
    }
    format_caps[1] = Surface_Format_Capabilities {
        format       = .RGBA8_Unorm,
        color_spaces = {.Srgb},
    }
    format_caps[2] = Surface_Format_Capabilities {
        format       = .RGBA16_Float,
        color_spaces = {.Srgb},
    }
    format_caps[3] = Surface_Format_Capabilities {
        format       = .RGB10A2_Unorm,
        color_spaces = {.Srgb},
    }
    present_modes := make([]Present_Mode, 3, allocator)
    present_modes[0] = .Fifo
    present_modes[1] = .Immediate
    present_modes[2] = .Mailbox
    // Add premultiplied alpha only when the probe reports support.
    alpha_count := 1
    if d3d11_surface_premultiplied_supported(impl, adapter, adapter_impl, loc) {
        alpha_count = 2
    }
    alpha_modes := make([]Composite_Alpha_Mode, alpha_count, allocator)
    alpha_modes[0] = .Opaque
    if alpha_count > 1 {
        alpha_modes[1] = .Premultiplied
    }

    caps.formats = formats
    caps.format_capabilities = format_caps
    caps.present_modes = present_modes
    caps.alpha_modes = alpha_modes
    caps.usages = {.Render_Attachment, .Texture_Binding, .Copy_Src, .Copy_Dst}
    return caps
}

/*
Frees the slices allocated by a surface capability query.

Inputs:

- `caps`: Capability struct whose slices are freed.
- `allocator`: Allocator that owns the slices.
*/
d3d11_surface_capabilities_free_members :: proc(
    caps: Surface_Capabilities,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // Free each allocated capability slice independently.
    if caps.formats != nil {
        delete(caps.formats, allocator)
    }
    if caps.format_capabilities != nil {
        delete(caps.format_capabilities, allocator)
    }
    if caps.present_modes != nil {
        delete(caps.present_modes, allocator)
    }
    if caps.alpha_modes != nil {
        delete(caps.alpha_modes, allocator)
    }
}

/*
Tears down the active swapchain, textures, waitable and owned view formats.

Inputs:

- `impl`: Surface payload being unconfigured.

Note:

- Destroys and releases tracked swapchain textures, deletes their array, closes
  the frame-latency waitable and frees the owned config view-formats slice.
- Waits for in-flight queue work and releases/flushes the swapchain so flip-model
  back buffers can be reclaimed before the next configure.
- Clears the non-owning device link and configured/acquired/frame-waited state.
*/
@(private = "file")
d3d11_surface_unconfigure_internal :: proc(impl: ^D3D11_Surface_Impl, loc := #caller_location) {
    // Destroy and release tracked swapchain back-buffer textures.
    for texture in impl.swapchain_textures {
        if texture != {} {
            d3d11_texture_destroy(texture, loc)
            d3d11_texture_release_ref(texture, loc)
        }
    }
    if impl.swapchain_textures != nil {
        delete(impl.swapchain_textures, impl.base.allocator)
        impl.swapchain_textures = nil
    }
    if impl.frame_latency_waitable != nil {
        win32.CloseHandle(impl.frame_latency_waitable)
        impl.frame_latency_waitable = nil
    }
    // Free the owned config view-formats copy now that the swapchain is gone.
    if impl.base.config.view_formats != nil {
        delete(impl.base.config.view_formats, impl.base.allocator)
        impl.base.config.view_formats = nil
    }

    // Recreating a swapchain on the same HWND requires all back-buffer
    // references to be gone and in-flight GPU work finished first. Deferred
    // COM releases are retired by waiting on the queue, and the follow-up
    // Flush makes D3D11 finalize the old flip-model swapchain.
    // Wait for in-flight queue work before releasing the flip-model swapchain.
    wait_device: Device = {}
    if impl.base.device != nil {
        device_impl := d3d11_device_get_impl(impl.base.device, loc)
        if !device_impl.destroyed {
            wait_device = impl.base.device
            target: u64
            {
                sync.guard(&device_impl.queue_state.mutex)
                target = device_impl.queue_state.last_issued
            }
            if target > 0 {
                _ = d3d11_queue_wait_value(device_impl, target, max(u64), loc)
            }
            d3d11_queue_poll_once(device_impl)
        }
    }

    // Release the swapchain and flush the immediate context afterward.
    if impl.swapchain != nil {
        impl.swapchain->Release()
        impl.swapchain = nil
    }
    if wait_device != {} {
        device_impl := d3d11_device_get_impl(wait_device, loc)
        if !device_impl.destroyed {
            sync.guard(&device_impl.context_mtx)
            device_impl.d3d_context->Flush()
        }
    }
    // `base.device` is a non-owning handle; clear it so a later surface_release
    // (after the device was released) does not dereference a stale device.
    impl.base.device = {}
    impl.configured = false
    impl.acquired = false
    impl.frame_waited = false
}

/*
Creates the tracked back-buffer texture for the configured swapchain.

Inputs:

- `impl`: Configured surface payload.
- `device`: Device that will own the texture.
- `device_impl`: Device implementation receiving the texture table entry.

Returns:

- `true` on success; `false` after reporting a validation error when the back
  buffer cannot be obtained.

Note:

- Flip-model swapchains expose buffer 0 as the current back buffer; the texture
  is registered as a swapchain texture with blit SRV/UAV caches and tracker
  state.
*/
@(private = "file")
d3d11_surface_create_swapchain_textures :: proc(
    impl: ^D3D11_Surface_Impl,
    device: Device,
    device_impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> bool {
    config := impl.base.config
    // Flip-model swapchains only expose buffer 0 to D3D11; it tracks the current back buffer.
    surface_raw: rawptr
    hr := impl.swapchain->GetBuffer(0, d3d11.ITexture2D_UUID, &surface_raw)
    if win32.FAILED(hr) || surface_raw == nil {
        gpu_report_validation_error(device, "failed to obtain swapchain back buffer", loc)
        return false
    }
    impl.swapchain_textures = make([]Texture, 1, impl.base.allocator)
    tex2d := cast(^d3d11.ITexture2D)surface_raw

    // Derive internal copy/binding usage from the public surface usage.
    internal_usage: Texture_Uses = {.Color_Target, .Copy_Dst}
    if .Copy_Src in config.usage {
        internal_usage |= {.Copy_Src}
    }
    if .Texture_Binding in config.usage || .Copy_Src in config.usage {
        internal_usage |= {.Resource}
    }
    desc_impl := _Texture_Descriptor_Impl {
        desc = Texture_Descriptor {
            usage           = config.usage,
            size            = {config.width, config.height, 1},
            mip_level_count = 1,
            sample_count    = 1,
            dimension       = .D2,
            format          = config.format,
        },
        internal_usage = internal_usage,
    }
    // Copy allowed view formats into device-owned texture descriptor storage.
    if len(config.view_formats) > 0 {
        owned := make([]Texture_Format, len(config.view_formats), device_impl.allocator)
        copy(owned, config.view_formats)
        desc_impl.desc.view_formats = owned
    }
    // Publish the tracked swapchain texture and initialize its tracker state.
    tracker_index := shared_tracker_index_allocator_alloc(&device_impl.tracker_indices.textures)
    tex_impl, tex_handle := add_impl(&device_impl.textures, D3D11_Texture_Impl {
        base = _Texture_Impl {
            desc_impl = desc_impl,
            device = device,
            tracker_index = tracker_index,
            full_range = {mip_start = 0, mip_count = 1, layer_start = 0, layer_count = 1},
        },
        d3d_resource = cast(^d3d11.IResource)tex2d,
        resource_format = impl.swapchain_format,
        is_depth_stencil = false,
        is_swapchain = true,
        surface = cast(Surface)impl,
        swapchain_index = 0,
        gpu_initialized = true,
        blit_srvs = make(
            map[D3D11_Blit_Texture_View_Key]^d3d11.IShaderResourceView,
            device_impl.allocator,
        ),
        blit_uavs = make(
            map[D3D11_Blit_Texture_View_Key]^d3d11.IUnorderedAccessView,
            device_impl.allocator,
        ),
    })
    aspect_count := u32(1)
    texture_init_tracker_init(
        &tex_impl.init,
        device_impl.allocator,
        desc_impl.desc.mip_level_count,
        desc_impl.desc.size.depth_or_array_layers,
        aspect_count,
    )
    tex_public := new_handle(Texture, device, tex_handle)
    impl.swapchain_textures[0] = tex_public
    return true
}

/*
Validates and creates the DXGI swapchain and tracked back-buffer texture.

Inputs:

- `surface`: Surface to configure.
- `config`: Requested swapchain format, size, present mode, alpha mode and usage.
- `backend_options`: Backend-specific options; D3D11 rejects non-empty options.

Note:

- Validates instance/device match, dimensions, format, color space, alpha mode,
  usage set and present mode before tearing down any existing configuration.
- Selects flip-discard swapchain flags, tearing/frame-latency waitable support,
  buffer count from frame latency, creates `ISwapChain3`, and on failure tears
  down partially created state and leaves the surface unconfigured.
*/
d3d11_surface_configure :: proc(
    surface: Surface,
    config: Surface_Configuration,
    backend_options := Surface_Backend_Options{},
    loc := #caller_location,
) {
    impl := d3d11_surface_get_impl(surface)
    // Reject missing devices and unsupported backend options up front.
    device := config.device
    if device == nil {
        log.error("surface configuration has no device")
        return
    }
    if !surface_backend_options_is_empty(backend_options) {
        gpu_report_validation_error(
            device,
            "surface backend options are not supported by the D3D11 backend",
            loc,
        )
        return
    }
    device_impl := d3d11_device_get_impl(device, loc)
    inst_impl := d3d11_instance_get_impl(impl.base.instance, loc)

    // Validate instance, size, format, color space, alpha and usage set.
    valid := true
    if device_impl.instance != impl.base.instance {
        gpu_report_validation_error(device, "surface device belongs to another instance", loc)
        valid = false
    }
    if config.width == 0 || config.height == 0 {
        gpu_report_validation_error(
            device,
            "surface configuration width and height must be non-zero",
            loc,
        )
        valid = false
    }
    swapchain_format: dxgi.FORMAT
    #partial switch config.format {
    case .BGRA8_Unorm, .BGRA8_Unorm_Srgb:
        // Flip-model swapchains do not accept _SRGB formats; the sRGB variant
        // is selected through the render-target view format instead.
        swapchain_format = .B8G8R8A8_UNORM
    case .RGBA8_Unorm:
        swapchain_format = .R8G8B8A8_UNORM
    case .RGBA16_Float:
        swapchain_format = .R16G16B16A16_FLOAT
    case .RGB10A2_Unorm:
        swapchain_format = .R10G10B10A2_UNORM
    case:
        gpu_report_validation_error(device, "surface format is not supported", loc)
        valid = false
    }
    if config.color_space != .Srgb {
        gpu_report_validation_error(device, "surface color space is not supported", loc)
        valid = false
    }
    alpha_mode: dxgi.ALPHA_MODE = .IGNORE
    if config.alpha_mode == .Premultiplied {
        adapter := device_impl.adapter
        adapter_impl := d3d11_adapter_get_impl(adapter, loc)
        if !d3d11_surface_premultiplied_supported(impl, adapter, adapter_impl, loc) {
            gpu_report_validation_error(device, "surface alpha mode is not supported", loc)
            valid = false
        } else {
            alpha_mode = .PREMULTIPLIED
        }
    } else if config.alpha_mode != .Opaque {
        gpu_report_validation_error(device, "surface alpha mode is not supported", loc)
        valid = false
    }
    if .Render_Attachment not_in config.usage ||
       (config.usage &
               ~Texture_Usages{.Render_Attachment, .Texture_Binding, .Copy_Src, .Copy_Dst}) !=
           {} {
        gpu_report_validation_error(device, "surface usage is not supported", loc)
        valid = false
    }
    sync_interval: u32 = 1
    is_mailbox := false
    wants_tearing := false
    #partial switch config.present_mode {
    case .Fifo, .Auto_Vsync:
        sync_interval = 1
    case .Immediate, .Auto_No_Vsync:
        sync_interval = 0
        wants_tearing = true
    case .Mailbox:
        sync_interval = 0
        is_mailbox = true
    case .Fifo_Relaxed:
        gpu_report_validation_error(device, "surface present mode is not supported", loc)
        valid = false
    case:
        gpu_report_validation_error(device, "surface present mode is invalid", loc)
        valid = false
    }
    if !valid {
        return
    }

    // Drop the previous swapchain; unconfigure also frees owned view formats.
    if impl.configured {
        d3d11_surface_unconfigure_internal(impl, loc)
    }

    // Derive frame-latency clamp, buffer count and tearing/present flags.
    latency := max(config.desired_maximum_frame_latency, 1)
    if latency > 15 {
        latency = 15
    }
    buffer_count := latency + 1
    if is_mailbox {
        buffer_count = 3
    }

    tearing := d3d11_surface_tearing_supported(inst_impl, loc)
    present_flags: dxgi.PRESENT
    swapchain_flags: dxgi.SWAP_CHAIN = {.ALLOW_MODE_SWITCH}
    if sync_interval == 0 && wants_tearing && tearing {
        present_flags = {.ALLOW_TEARING}
        swapchain_flags |= {.ALLOW_TEARING}
    }
    if sync_interval != 0 {
        swapchain_flags |= {.FRAME_LATENCY_WAITABLE_OBJECT}
    }

    // Build swapchain usage and descriptor for a flip-discard swapchain.
    swapchain_usage: dxgi.USAGE = {.RENDER_TARGET_OUTPUT}
    if .Texture_Binding in config.usage || .Copy_Src in config.usage {
        swapchain_usage |= {.SHADER_INPUT}
    }
    desc := dxgi.SWAP_CHAIN_DESC1 {
        Width = config.width,
        Height = config.height,
        Format = swapchain_format,
        Stereo = false,
        SampleDesc = {Count = 1, Quality = 0},
        BufferUsage = swapchain_usage,
        BufferCount = buffer_count,
        Scaling = .STRETCH,
        SwapEffect = .FLIP_DISCARD,
        AlphaMode = alpha_mode,
        Flags = swapchain_flags,
    }
    fullscreen := dxgi.SWAP_CHAIN_FULLSCREEN_DESC {
        Windowed = true,
    }
    swapchain1: ^dxgi.ISwapChain1
    hr := inst_impl.dxgi_factory->CreateSwapChainForHwnd(
        cast(^dxgi.IUnknown)device_impl.d3d_device,
        impl.hwnd,
        &desc,
        &fullscreen,
        nil,
        &swapchain1,
    )
    // Retry without the optional waitable flag when creation rejects it.
    if (win32.FAILED(hr) || swapchain1 == nil) &&
       .FRAME_LATENCY_WAITABLE_OBJECT in swapchain_flags {
        if swapchain1 != nil {
            swapchain1->Release()
            swapchain1 = nil
        }
        swapchain_flags &= ~dxgi.SWAP_CHAIN{.FRAME_LATENCY_WAITABLE_OBJECT}
        desc.Flags = swapchain_flags
        hr = inst_impl.dxgi_factory->CreateSwapChainForHwnd(
            cast(^dxgi.IUnknown)device_impl.d3d_device,
            impl.hwnd,
            &desc,
            &fullscreen,
            nil,
            &swapchain1,
        )
    }
    if win32.FAILED(hr) || swapchain1 == nil {
        gpu_report_validation_error(device, "failed to create Direct3D 11 swapchain", loc)
        return
    }

    // Require ISwapChain3 for present flags/format setup.
    swapchain3: ^dxgi.ISwapChain3
    if swapchain1->QueryInterface(dxgi.ISwapChain3_UUID, cast(^rawptr)&swapchain3) != win32.S_OK {
        swapchain1->Release()
        gpu_report_validation_error(device, "failed to query IDXGISwapChain3", loc)
        return
    }
    swapchain1->Release()

    // Configure maximum frame latency and obtain the waitable object if present.
    waitable: win32.HANDLE
    if .FRAME_LATENCY_WAITABLE_OBJECT in swapchain_flags {
        swapchain2: ^dxgi.ISwapChain2
        if swapchain3->QueryInterface(dxgi.ISwapChain2_UUID, cast(^rawptr)&swapchain2) ==
               win32.S_OK &&
           swapchain2 != nil {
            _ = swapchain2->SetMaximumFrameLatency(latency)
            handle := swapchain2->GetFrameLatencyWaitableObject()
            if handle != nil {
                waitable = handle
            }
            swapchain2->Release()
        }
    }

    // Copy the surface-owned view-format slice and publish all swapchain state.
    owned_view_formats: []Texture_Format
    if len(config.view_formats) > 0 {
        owned_view_formats = make([]Texture_Format, len(config.view_formats), impl.base.allocator)
        copy(owned_view_formats, config.view_formats)
    }
    stored_config := config
    stored_config.view_formats = owned_view_formats

    impl.base.device = device
    impl.base.config = stored_config
    impl.swapchain = swapchain3
    impl.swapchain_format = swapchain_format
    impl.buffer_count = buffer_count
    impl.sync_interval = sync_interval
    impl.present_flags = present_flags
    impl.swapchain_flags = swapchain_flags
    impl.tearing_supported = tearing
    impl.frame_latency_waitable = waitable
    impl.frame_waited = false
    impl.configured = true
    impl.acquired = false

    // Create the tracked back-buffer texture or roll back the configuration.
    if !d3d11_surface_create_swapchain_textures(impl, device, device_impl, loc) {
        d3d11_surface_unconfigure_internal(impl, loc)
        return
    }
}

/*
Releases the D3D11 swapchain configuration and clears the stored config.

Inputs:

- `surface`: Surface to unconfigure.

Note:

- Frees owned view formats and clears the core config after the backend
  swapchain teardown; existing `Surface_Texture` values become invalid.
*/
d3d11_surface_unconfigure :: proc(surface: Surface, loc := #caller_location) {
    impl := d3d11_surface_get_impl(surface, loc)
    // Tear down the active swapchain and clear the stored config.
    if impl.configured {
        d3d11_surface_unconfigure_internal(impl, loc)
    }
    if impl.base.config.view_formats != nil {
        delete(impl.base.config.view_formats, impl.base.allocator)
        impl.base.config.view_formats = nil
    }
    impl.base.config = {}
}

/*
Returns the surface's stored configuration when configured.

Inputs:

- `surface`: Surface whose configuration is queried.

Returns:

- The stored `Surface_Configuration`, or a zero configuration when not
  configured.
- `true` when configured; `false` otherwise.

Note:

- The returned `view_formats` slice is owned by the surface and stays valid
  until the next configure/unconfigure/release.
*/
d3d11_surface_get_configuration :: proc(
    surface: Surface,
    loc := #caller_location,
) -> (
    Surface_Configuration,
    bool,
) {
    impl := d3d11_surface_get_impl(surface)
    // Unconfigured surfaces report a zero configuration and false.
    if !impl.configured {
        return {}, false
    }
    return impl.base.config, true
}

/*
Waits on the swapchain frame-latency gate when one exists.

Inputs:

- `surface`: Configured surface.

Note:

- No-op when unconfigured or no waitable object exists.
- Waits up to one second and marks the frame as waited for the next acquire.
*/
d3d11_surface_wait_frame :: proc(surface: Surface, loc := #caller_location) {
    impl := d3d11_surface_get_impl(surface)
    // No-op when unconfigured or without a waitable frame-latency object.
    if !impl.configured || impl.frame_latency_waitable == nil {
        return
    }
    // Wait up to one second and remember that the gate was waited.
    impl.frame_waited = false
    _ = win32.WaitForSingleObject(impl.frame_latency_waitable, 1000)
    impl.frame_waited = true
    _ = loc
}

/*
Acquires the tracked swapchain back-buffer texture for the next frame.

Inputs:

- `surface`: Configured surface.

Returns:

- A `Surface_Texture` with status `.Success` and the swapchain texture, or
  `.Lost` when unconfigured, already acquired or without a tracked texture.

Note:

- Waits on the frame-latency waitable when it has not already been waited.
*/
d3d11_surface_get_current_texture :: proc(
    surface: Surface,
    loc := #caller_location,
) -> Surface_Texture {
    impl := d3d11_surface_get_impl(surface)
    // Unconfigured, acquired or texture-less surfaces report Lost.
    if !impl.configured || impl.swapchain == nil {
        return Surface_Texture{surface = surface, status = .Lost}
    }
    if len(impl.swapchain_textures) == 0 {
        return Surface_Texture{surface = surface, status = .Lost}
    }
    // Repeated mid-frame acquires return the outstanding image without waiting.
    if impl.acquired {
        return Surface_Texture {
            surface = surface,
            texture = impl.swapchain_textures[0],
            status  = .Success,
        }
    }
    // Honor the frame-latency gate before handing out the back buffer.
    if impl.frame_latency_waitable != nil && !impl.frame_waited {
        _ = win32.WaitForSingleObject(impl.frame_latency_waitable, 1000)
    }
    impl.frame_waited = false
    impl.acquired = true
    impl.acquired_index = 0
    return Surface_Texture {
        surface = surface,
        texture = impl.swapchain_textures[0],
        status  = .Success,
    }
}

/*
Presents the current swapchain image.

Inputs:

- `impl`: Surface payload to present.

Returns:

- `.Success` when presentation succeeded or the window was occluded; `.Error`
  when unconfigured or presentation failed.

Note:

- Clears the acquired state after calling `Present`;
  `DXGI_STATUS_OCCLUDED` is treated as success.
*/
d3d11_surface_present_index :: proc(impl: ^D3D11_Surface_Impl, loc := #caller_location) -> Status {
    if !impl.configured || impl.swapchain == nil || !impl.acquired {
        return .Error
    }
    // Present and clear the acquired state; occluded windows still succeed.
    hr := impl.swapchain->Present(impl.sync_interval, impl.present_flags)
    impl.acquired = false
    if win32.FAILED(hr) && hr != dxgi.STATUS_OCCLUDED {
        return .Error
    }
    return .Success
}

/*
Presents the surface's current swapchain image.

Inputs:

- `surface`: Surface to present.

Returns:

- Presentation status from the D3D11 implementation.
*/
d3d11_surface_present :: proc(surface: Surface, loc := #caller_location) -> Status {
    impl := d3d11_surface_get_impl(surface)
    // Present through the shared swapchain helper.
    return d3d11_surface_present_index(impl, loc)
}

/*
Retires the acquired swapchain frame without presenting it.

Inputs:

- `surface`: Configured surface with an acquired frame.

Returns:

- `.Success` when the outstanding frame is released, `.Error` otherwise.
*/
d3d11_surface_discard :: proc(surface: Surface, loc := #caller_location) -> Status {
    impl := d3d11_surface_get_impl(surface)
    if !impl.configured || impl.swapchain == nil || !impl.acquired {
        return .Error
    }
    impl.acquired = false
    _ = loc
    return .Success
}

/*
Presents the surface associated with an acquired `Surface_Texture`.

Inputs:

- `texture`: Acquired surface texture to present.

Returns:

- `.Error` when the texture has no surface; otherwise presentation status.
*/
d3d11_surface_texture_present :: proc(
    texture: Surface_Texture,
    loc := #caller_location,
) -> Status {
    // Validate the surface link, then present through the shared helper.
    if texture.surface == {} {
        return .Error
    }
    impl := d3d11_surface_get_impl(texture.surface)
    return d3d11_surface_present_index(impl, loc)
}

/*
Replaces the D3D11 surface payload's debug label.

Inputs:

- `surface`: Surface whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned with the core surface allocator before the old
  label is freed.
*/
d3d11_surface_set_label :: proc(surface: Surface, label: string, loc := #caller_location) {
    impl := d3d11_surface_get_impl(surface, loc)
    // Clone the label before freeing the old copy.
    new_label := strings.clone(label, impl.base.allocator)
    delete(impl.label, impl.base.allocator)
    impl.label = new_label
}

/*
Destroys the D3D11 surface payload owned by a core surface.

Inputs:

- `surface`: Surface whose D3D11 payload is released.

Note:

- Unconfigures when configured, frees owned view formats and the payload; the
  core surface owns the label, reference count and instance reference.
*/
d3d11_surface_release :: proc(surface: Surface, loc := #caller_location) {
    impl := d3d11_surface_get_impl(surface, loc)
    // Tear down swapchain state and free owned config/view formats.
    if impl.configured {
        d3d11_surface_unconfigure_internal(impl, loc)
    }
    if impl.base.config.view_formats != nil {
        delete(impl.base.config.view_formats, impl.base.allocator)
        impl.base.config.view_formats = nil
    }
    impl.base.config = {}
    free(impl, impl.base.allocator)
}
