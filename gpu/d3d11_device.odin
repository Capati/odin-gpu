#+build windows
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import "core:log"
import "core:mem"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"
import "core:time"

// Vendor
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

/*
D3D11 device creation, optional-path resolution, lifecycle and device-loss state.

The device payload owns the D3D11 device/context interface versions, resource
tables, trackers, queue state, host-shadow/zero-staging helpers and optional
D3D11.1-11.4 feature paths. This file creates and tears down devices, resolves
opt-in optimization paths from adapter capabilities/overrides, polls queue
completion and reports device-lost futures/callbacks.
*/

/*
Inclusive ordered buffer-use mask tracked by the D3D11 device, including CPU
mapping writes.
*/
D3D11_DEVICE_BUFFER_ORDERED_USES_MASK  :: BUFFER_USES_INCLUSIVE | {.Map_Write}
/*
Inclusive ordered texture-use mask tracked by the D3D11 device.
*/
D3D11_DEVICE_TEXTURE_ORDERED_USES_MASK :: TEXTURE_USES_INCLUSIVE

/*
Byte size of one general host-shadow slot.
*/
D3D11_HOST_SHADOW_SLOT_SIZE        :: 4096
/*
Number of general host-shadow slots in the inline pool.
*/
D3D11_HOST_SHADOW_SLOT_COUNT       :: 16
/*
Inline storage for one general host-shadow slot.
*/
D3D11_Host_Shadow_Slot             :: [D3D11_HOST_SHADOW_SLOT_SIZE]u8
/*
Byte size of one small host-shadow slot.
*/
D3D11_HOST_SHADOW_SMALL_SLOT_SIZE  :: 64
/*
Number of small host-shadow slots in the inline pool.
*/
D3D11_HOST_SHADOW_SMALL_SLOT_COUNT :: 32
/*
Inline storage for one small host-shadow slot.
*/
D3D11_Host_Shadow_Small_Slot       :: [D3D11_HOST_SHADOW_SMALL_SLOT_SIZE]u8
// Tokens 1..16 are big slots; tokens 17..48 are small slots.
D3D11_HOST_SHADOW_SMALL_TOKEN_BASE :: D3D11_HOST_SHADOW_SLOT_COUNT + 1

// Internal opt-in paths for D3D11.1–11.4 capabilities. These are resolved per
// device from capability probes and can be forced by tests/benchmarks; none of
// them change public feature advertisement.
D3D11_Path_Mode :: enum u8 {
    Auto,
    Force_On,
    Force_Off,
}

/*
Resolved queue-completion synchronization strategy.

Selects event-query polling, monitored fences or per-submit system events.
*/
D3D11_Sync_Mode :: enum u8 {
    Event_Query,
    Monitored_Fence,
    System_Event,
}

/*
Test/benchmark override for the queue synchronization mode.

`Auto` lets capability probes choose the mode.
*/
D3D11_Sync_Override :: enum u8 {
    Auto,
    Event_Query,
    Monitored_Fence,
    System_Event,
}

/*
Per-thread test/benchmark overrides for optional D3D11.1-11.4 paths.

Each path can be forced on/off or left to automatic capability resolution.
*/
D3D11_Path_Overrides :: struct {
    // Override for Context1::DiscardView clears.
    discard_view:                D3D11_Path_Mode,
    // Override for UpdateSubresource1(COPY_DISCARD).
    update_subresource1_discard: D3D11_Path_Mode,
    // Override for CPU-mappable DEFAULT buffers.
    map_on_default_buffers:      D3D11_Path_Mode,
    // Override for Context1::ClearView clears.
    clear_view:                  D3D11_Path_Mode,
    // Override for D3D11.3 Read/WriteFromSubresource paths.
    read_write_subresource:      D3D11_Path_Mode,
    // Override for Device4 device-removed events.
    device_removed_event:        D3D11_Path_Mode,
    // Override for queue completion synchronization.
    sync_mode:                   D3D11_Sync_Override,
}

/*
Resolved optional D3D11.1-11.4 feature paths for one device.

Records enabled discard/clear/read-write-subresource/device-removed-event paths,
CPU-mappable default-buffer rules and the active queue synchronization mode.
*/
D3D11_Optional_Paths :: struct {
    // Whether Context1::DiscardView clears are used.
    use_discard_view:                bool,
    // Whether UpdateSubresource1(COPY_DISCARD) is used.
    use_update_subresource1_discard: bool,
    // Whether DEFAULT buffers can be CPU-mapped.
    use_map_on_default_buffers:      bool,
    // Whether MapWrite buffers may share the DEFAULT CPU-mappable storage on
    // this device (UMA auto, or explicit Force_On on non-UMA for tests/bench).
    mappable_default_map_write:      bool,
    // D3D11.1 Context1::ClearView for RTV/UAV clears; DSV clears require the
    // ClearViewAlsoSupportsDepthOnlyFormats capability.
    use_clear_view:                  bool,
    use_clear_view_depth_only:       bool,
    // D3D11.3 ReadFromSubresource/WriteToSubresource on CPU-accessible copy
    // textures (requires MapOnDefaultTextures and ID3D11Device3).
    use_rw_subresource:              bool,
    // D3D11.4 RegisterDeviceRemovedEvent on ID3D11Device4.
    use_device_removed_event:        bool,
    sync_mode:                       D3D11_Sync_Mode,
}

// Thread-local so tests running on parallel threads can resolve different
// path overrides without affecting each other.
@(thread_local)
g_d3d11_path_overrides: D3D11_Path_Overrides

// Internal test/benchmark hook: forces optional D3D11.1–11.4 paths on or off
// for devices created afterwards on the calling thread. Pass a zero value to
// restore Auto.
d3d11_set_path_overrides :: proc(overrides: D3D11_Path_Overrides) {
    g_d3d11_path_overrides = overrides
}

/*
Returns the calling thread's optional-path override configuration.

Returns:

- A copy of the thread-local `D3D11_Path_Overrides`.
*/
@(require_results)
d3d11_get_path_overrides :: proc() -> D3D11_Path_Overrides {
    return g_d3d11_path_overrides
}

/*
Unregisters the device-removed event and closes its Win32 handle.

Inputs:

- `impl`: Device implementation whose removed-event state is torn down.

Note:

- No-op when nothing was registered or no event handle exists.
*/
@(private = "file")
d3d11_device_uninit_removed_event :: proc(impl: ^D3D11_Device_Impl, loc := #caller_location) {
    // Unregister the callback and close the Win32 event handle, if any.
    if impl.device_removed_registered && impl.d3d_device4 != nil {
        impl.d3d_device4->UnregisterDeviceRemoved(impl.device_removed_cookie)
    }
    impl.device_removed_registered = false
    if impl.device_removed_event != nil {
        win32.CloseHandle(impl.device_removed_event)
        impl.device_removed_event = nil
    }
    _ = loc
}

/*
Creates and registers the asynchronous device-removed event.

Inputs:

- `impl`: Device implementation with resolved optional paths and device4.

Note:

- Disables the path with a warning when event creation or registration fails.
*/
@(private = "file")
d3d11_device_init_removed_event :: proc(impl: ^D3D11_Device_Impl, loc := #caller_location) {
    // Only initialize when the resolved path and Device4 are available.
    if !impl.paths.use_device_removed_event || impl.d3d_device4 == nil {
        return
    }
    // Create the manual-reset event and register it with Device4.
    event := win32.CreateEventW(nil, true, false, nil)
    if event == nil {
        log.warnf("D3D11: failed to create device-removed event; disabling path")
        impl.paths.use_device_removed_event = false
        return
    }
    cookie: win32.DWORD
    hr := impl.d3d_device4->RegisterDeviceRemovedEvent(event, &cookie)
    if win32.FAILED(hr) {
        log.warnf("D3D11: RegisterDeviceRemovedEvent failed [%0x]", u32(hr))
        win32.CloseHandle(event)
        impl.paths.use_device_removed_event = false
        return
    }
    // Cache the handle/cookie so teardown can unregister it.
    impl.device_removed_event = event
    impl.device_removed_cookie = cookie
    impl.device_removed_registered = true
    _ = loc
}

/*
Resolves optional D3D11.1-11.4 paths from capabilities and overrides.

Inputs:

- `impl`: Device implementation with queried interface pointers.
- `caps`: Adapter capabilities (UMA, feature supports).
- `vendor_id`: Adapter vendor ID used for vendor-specific defaults.

Returns:

- Populated `D3D11_Optional_Paths` for the device.

Note:

- Honors thread-local overrides and falls back to auto-selected sync mode when a
  forced sync mode is unavailable.
*/
@(private = "file")
d3d11_resolve_optional_paths :: proc(
    impl: ^D3D11_Device_Impl,
    caps: D3D11_Adapter_Capabilities,
    vendor_id: u32,
) -> D3D11_Optional_Paths {
    // Start from thread-local overrides and adapter capabilities.
    overrides := d3d11_get_path_overrides()
    paths: D3D11_Optional_Paths

    // D3D11.1 DiscardView: default on except NVIDIA, which showed performance
    // regressions with it.
    if impl.d3d_context1 != nil {
        switch overrides.discard_view {
        case .Force_On:
            paths.use_discard_view = true
        case .Force_Off:
            paths.use_discard_view = false
        case .Auto:
            paths.use_discard_view = vendor_id != 0x10DE
        }
        // D3D11.1 UpdateSubresource1(D3D11_COPY_DISCARD) is safe whenever
        // Context1 is present; call sites restrict it to full-subresource writes.
        paths.use_update_subresource1_discard = overrides.update_subresource1_discard != .Force_Off
    }

    // D3D11.1 MapOnDefaultBuffers: enables a DEFAULT buffer to be CPU mapped
    // while still GPU-bindable. Per-buffer eligibility (no Vertex/Index/
    // Indirect/Uniform, non-UMA MapWrite caution) is checked in d3d11_buffer.
    if caps.supports_map_on_default_buffer && overrides.map_on_default_buffers != .Force_Off {
        paths.use_map_on_default_buffers = true
        paths.mappable_default_map_write =
            caps.is_uma || overrides.map_on_default_buffers == .Force_On
    }

    // D3D11.1 ClearView for RTV/UAV clears and depth-only DSVs.
    if caps.supports_clear_view && impl.d3d_context1 != nil && overrides.clear_view != .Force_Off {
        paths.use_clear_view = true
        paths.use_clear_view_depth_only = caps.supports_clear_view_depth_only
    }

    // D3D11.3 ReadFromSubresource/WriteToSubresource on CPU-accessible
    // DEFAULT copy textures (MapOnDefaultTextures capability).
    if caps.supports_map_on_default_texture &&
       impl.d3d_device3 != nil &&
       overrides.read_write_subresource != .Force_Off {
        paths.use_rw_subresource = true
    }

    // D3D11.4 RegisterDeviceRemovedEvent for asynchronous device-loss
    // detection polled alongside queue completion.
    if impl.d3d_device4 != nil && overrides.device_removed_event != .Force_Off {
        paths.use_device_removed_event = true
    }

    // D3D11.1 DiscardResource/DiscardView1 were evaluated: whole-attachment
    // StoreOp.Discard is already covered by DiscardView, and DiscardResource
    // before full texture uploads was slower on the test GPU, so neither is
    // exposed as an active path.

    // D3D11.1 CopySubresourceRegion1 with COPY_FLAGS was benchmarked and left
    // out: full-buffer DISCARD copies showed no consistent win over
    // CopySubresourceRegion on the test GPU, and NO_OVERWRITE would require
    // per-resource in-flight usage tracking we do not have.

    // D3D11.3/11.4 fences and Flush1 queue sync:
    // - Monitored fences drive serial completion tracking via
    //   GetCompletedValue/SetEventOnCompletion when advertised.
    // - Otherwise Flush1 + a per-submit Win32 event tracks completion when
    //   ID3D11DeviceContext3 exists.
    // - Event query remains the final fallback.
    // Non-monitored fences are not usable for CPU completion tracking; they
    // only support shared resource signaling.
    // Choose the automatic sync mode, then apply any explicit override.
    has_fence_interfaces := impl.d3d_device5 != nil && impl.d3d_context4 != nil
    auto_mode := D3D11_Sync_Mode.Event_Query
    if has_fence_interfaces && caps.supports_monitored_fence {
        auto_mode = .Monitored_Fence
    } else if impl.d3d_context3 != nil {
        auto_mode = .System_Event
    }
    paths.sync_mode = auto_mode
    #partial switch overrides.sync_mode {
    case .Event_Query:
        paths.sync_mode = .Event_Query
    case .Monitored_Fence:
        if has_fence_interfaces && caps.supports_monitored_fence {
            paths.sync_mode = .Monitored_Fence
        } else {
            log.warnf("D3D11: monitored fence requested but unavailable; using %v", auto_mode)
        }
    case .System_Event:
        if impl.d3d_context3 != nil {
            paths.sync_mode = .System_Event
        } else {
            log.warnf(
                "D3D11: Flush1 event sync requested but ID3D11DeviceContext3 is " +
                "unavailable; using %v",
                auto_mode,
            )
        }
    }
    return paths
}

/*
State for one D3D11 device.

Owns the shared device header, resource handle tables, D3D11 device/context
interface versions, optional paths, trackers, queue state, zero/host-shadow
helpers, clear/blit caches and loss/label state.
*/
D3D11_Device_Impl :: struct {
    // Shared device fields: instance, adapter, limits, features, trackers,
    // callbacks, destroy/lost state and allocator.
    using base: _Device_Impl,

    // Resource handle tables.
    buffers:                D3D11_DHM_Buffers,
    queues:                 D3D11_DHM_Queues,
    samplers:               D3D11_DHM_Samplers,
    textures:               D3D11_DHM_Textures,
    texture_views:          D3D11_DHM_Texture_Views,
    external_textures:      D3D11_DHM_External_Textures,
    command_buffers:        D3D11_DHM_Command_Buffers,
    command_encoders:       D3D11_DHM_Command_Encoders,
    render_passes:          D3D11_DHM_Render_Passes,
    compute_passes:         D3D11_DHM_Compute_Passes,
    compute_pipelines:      D3D11_DHM_Compute_Pipelines,
    bind_groups:            D3D11_DHM_Bind_Groups,
    bind_group_layouts:     D3D11_DHM_Bind_Group_Layouts,
    pipeline_layouts:       D3D11_DHM_Pipeline_Layouts,
    render_pipelines:       D3D11_DHM_Render_Pipelines,
    render_bundles:         D3D11_DHM_Render_Bundles,
    render_bundle_encoders: D3D11_DHM_Render_Bundle_Encoders,
    query_sets:             D3D11_DHM_Query_Sets,
    shader_modules:         D3D11_DHM_Shader_Modules,

    // Native device/context interfaces across D3D11.0-11.4.
    d3d_device:   ^d3d11.IDevice,
    d3d_device3:  ^D3D11_IDevice3,
    d3d_device4:  ^D3D11_IDevice4,
    d3d_device5:  ^D3D11_IDevice5,
    d3d_context:  ^d3d11.IDeviceContext,
    d3d_context1: ^d3d11.IDeviceContext1,
    d3d_context3: ^D3D11_IDeviceContext3,
    d3d_context4: ^D3D11_IDeviceContext4,
    annotation:   ^d3d11.IUserDefinedAnnotation,
    info_queue:   ^d3d11.IInfoQueue,
    debug_layer_enabled: bool,
    debug_draining:      bool,

    // Registered Win32 event for ID3D11Device4::RegisterDeviceRemovedEvent.
    device_removed_event:      win32.HANDLE,
    device_removed_cookie:     win32.DWORD,
    device_removed_registered: bool,

    paths:                D3D11_Optional_Paths,
    // Internal path-usage counters for tests/benchmarks.
    discard_view_calls:   u64,
    update_discard_calls: u64,
    clear_view_calls:     u64,
    rw_subresource_calls: u64,

    // Immediate-context lock and queue completion state.
    context_mtx: sync.Mutex,
    queue_state: D3D11_Queue_State,

    // Left: default queue label, callbacks, label and loss state.
    default_queue_label: string,
    lost_callback_info:  Device_Lost_Callback_Info,
    label:               string,
    lost:                bool,
    destroyed:           bool,
    lost_future_id:      u64,

    // Monotonic count of destroyed resources; skips some validation scans.
    destroyed_resources: u64,

    // Shared zeroed staging buffer used to fill buffer ranges.
    zero_buffer:             ^d3d11.IBuffer,
    zero_buffer_size:        u32,
    // Cached zeroed CPU buffer used for UpdateSubresource clears that have no
    // clearable view.
    zero_scratch:            []u8,
    // Inline fixed pool for host-writable CPU-read shadows (index/indirect):
    // 16 x 4 KiB general slots + 32 x 64 B slots for small count/small index
    // buffers, so tiny buffers do not consume 4 KiB slots.
    // Host-shadow pool metadata and inline storage.
    host_shadow_mtx:         sync.Mutex,
    host_shadow_used:        u32,
    host_shadow_small_used:  u32,
    host_shadow_slots:       [D3D11_HOST_SHADOW_SLOT_COUNT]D3D11_Host_Shadow_Slot,
    host_shadow_small_slots: [D3D11_HOST_SHADOW_SMALL_SLOT_COUNT]D3D11_Host_Shadow_Small_Slot,
    immediate_buffer:        ^d3d11.IBuffer,
    // Reusable readback staging texture for the non-blit texture-to-buffer
    // fallback; recreated only when the format changes or the size grows.
    readback_texture:        ^d3d11.ITexture2D,
    readback_texture_format: dxgi.FORMAT,
    readback_texture_width:  u32,
    readback_texture_height: u32,

    // Clear-pipeline shaders/states/constant buffers.
    clear_vertex_shader:            ^d3d11.IVertexShader,
    clear_pixel_shader_uint:        ^d3d11.IPixelShader,
    clear_pixel_shader_sint:        ^d3d11.IPixelShader,
    clear_constant_buffer:          ^d3d11.IBuffer,
    clear_internal_constant_buffer: ^d3d11.IBuffer,
    clear_blend_state:              ^d3d11.IBlendState,
    clear_rasterizer_state:         ^d3d11.IRasterizerState,
    clear_depth_stencil_state:      ^d3d11.IDepthStencilState,

    // Shared blit parameter buffer and cached compute shaders.
    blit_params_buffer: ^d3d11.IBuffer,
    blit_shaders:       map[D3D11_Blit_Shader_Key]^d3d11.IComputeShader,
}

/*
Casts a public `Device` handle to its D3D11 implementation.

Inputs:

- `device`: Public device handle; must not be nil.

Returns:

- Pointer to the `D3D11_Device_Impl`.
*/
@(require_results)
d3d11_device_get_impl :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> ^D3D11_Device_Impl {
    // Public device pointers point directly at the implementation header.
    assert_contextless(device != nil, "invalid device", loc)
    return cast(^D3D11_Device_Impl)device
}

/*
Returns the core instance header that owns the backend instance of `device_impl`.
*/
@(require_results)
d3d11_device_instance_impl :: #force_inline proc "contextless" (
    device_impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> ^_Instance_Impl {
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
    return _instance_get_internal_impl(adapter_impl.instance, loc)
}

/*
Creates a D3D11 device for an adapter and descriptor.

Inputs:

- `adapter`: D3D11 adapter to create the device on.
- `descriptor`: Required features/limits, callbacks and labels.

Returns:

- A new `Device` handle, or `nil` when adapter/limit validation, device
  creation, interface queries or clear-pipeline setup fails.

Note:

- Tries feature level 11.1 then 11.0, retries without debug flags on failure,
  queries optional device/context versions/annotation, initializes trackers and
  tables, resolves optional paths and retains the adapter.
*/
@(require_results)
d3d11_create_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    // Validate required features/limits before creating the D3D11 device.
    adapter_impl := d3d11_adapter_get_impl(adapter, loc)

    for feature in descriptor.required_features {
        if !d3d11_adapter_has_feature(adapter, feature, loc) {
            log.errorf("D3D11: adapter does not support requested feature [%v]", feature)
            return nil
        }
    }
    limits_ok := true
    limits_check_ex(
        descriptor.required_limits,
        adapter_impl.limits,
        true,
        proc(name: string, requested_value: u64, allowed_value: u64, user_data: rawptr) {
            (^bool)(user_data)^ = false
            log.errorf(
                "D3D11: requested limit %s=%d exceeds adapter limit %d",
                name,
                requested_value,
                allowed_value,
            )
        },
        &limits_ok,
    )
    if !limits_ok {
        return nil
    }

    // Request BGRA support and debug flags when the instance enables them.
    instance_impl := d3d11_instance_get_impl(adapter_impl.instance, loc)

    flags: d3d11.CREATE_DEVICE_FLAGS = {.BGRA_SUPPORT}
    if .Debug in instance_impl.flags || .Validation in instance_impl.flags {
        flags |= {.DEBUG}
    }
    debug_layer_requested := .DEBUG in flags
    debug_layer_enabled := debug_layer_requested

    // Try D3D11.1 then 11.0, retrying without debug layers if creation fails.
    feature_levels := [2]d3d11.FEATURE_LEVEL{d3d11.FEATURE_LEVEL._11_1, ._11_0}
    d3d_device: ^d3d11.IDevice
    d3d_context: ^d3d11.IDeviceContext
    feature_level: d3d11.FEATURE_LEVEL
    hr := d3d11.CreateDevice(
        cast(^dxgi.IAdapter)adapter_impl.dxgi_adapter,
        .UNKNOWN,
        nil,
        flags,
        raw_data(feature_levels[:]),
        u32(len(feature_levels)),
        d3d11.SDK_VERSION,
        &d3d_device,
        &feature_level,
        &d3d_context,
    )
    if win32.FAILED(hr) && .DEBUG in flags {
        flags &= ~{.DEBUG}
        debug_layer_enabled = false
        hr = d3d11.CreateDevice(
            cast(^dxgi.IAdapter)adapter_impl.dxgi_adapter,
            .UNKNOWN,
            nil,
            flags,
            raw_data(feature_levels[:]),
            u32(len(feature_levels)),
            d3d11.SDK_VERSION,
            &d3d_device,
            &feature_level,
            &d3d_context,
        )
    }
    if debug_layer_requested && !debug_layer_enabled {
        log.warn("D3D11: debug layer unavailable; continuing without D3D11 debug validation")
    }
    if !d3d_check_ok(hr, "D3D11: D3D11CreateDevice failed", loc) || d3d_device == nil {
        return nil
    }
    if d3d_context == nil {
        d3d_device->Release()
        return nil
    }

    // Allocate the device payload and set up failure cleanup.
    impl := new_clone(D3D11_Device_Impl {
            allocator                 = adapter_impl.allocator,
            instance                  = adapter_impl.instance,
            adapter                   = adapter,
            object                    = _Object_Impl{api = adapter_impl.api},
            limits                    = descriptor.required_limits,
            dl_features               = adapter_impl.dl_features,
            alignments                = adapter_impl.alignments,
            backend                   = .D3D11,
            is_embedded               = false,
            tracks_resources          = true,
            shader_sources            = {.WGSL, .DXBC, .HLSL, .Package},
            d3d_device                = d3d_device,
            d3d_context               = d3d_context,
            debug_layer_enabled       = debug_layer_enabled,
            lost_callback_info        = descriptor.lost_callback_info,
            uncaptured_error_callback = descriptor.uncaptured_error_callback_info,
        }, adapter_impl.allocator)
    if impl == nil {
        d3d_context->Release()
        d3d_device->Release()
        return nil
    }
    init_ref(impl)
    ok := false
    defer if !ok {
        d3d11_device_uninit_removed_event(impl, loc)
        if impl.d3d_device3 != nil {
            d3d11_com_release(cast(rawptr)impl.d3d_device3)
            impl.d3d_device3 = nil
        }
        if impl.d3d_device4 != nil {
            d3d11_com_release(cast(rawptr)impl.d3d_device4)
            impl.d3d_device4 = nil
        }
        if impl.d3d_device5 != nil {
            d3d11_com_release(cast(rawptr)impl.d3d_device5)
            impl.d3d_device5 = nil
        }
        if impl.d3d_context1 != nil {
            impl.d3d_context1->Release()
            impl.d3d_context1 = nil
        }
        if impl.d3d_context3 != nil {
            impl.d3d_context3->Release()
            impl.d3d_context3 = nil
        }
        if impl.d3d_context4 != nil {
            impl.d3d_context4->Release()
            impl.d3d_context4 = nil
        }
        if impl.annotation != nil {
            impl.annotation->Release()
            impl.annotation = nil
        }
        if impl.info_queue != nil {
            impl.info_queue->Release()
            impl.info_queue = nil
        }
        d3d_context->Release()
        d3d_device->Release()
        free(impl, adapter_impl.allocator)
    }

    // Populate and insertion-sort the enabled feature set.
    for feature in descriptor.required_features {
        append(&impl.features, feature)
    }
    // `Features` is a fixed-capacity inline array without a sort proc; use a
    // small insertion sort over `[:]`.
    for i in 1 ..< len(impl.features) {
        value := impl.features[i]
        j := i
        for j > 0 && impl.features[j - 1] > value {
            impl.features[j] = impl.features[j - 1]
            j -= 1
        }
        impl.features[j] = value
    }

    // Query optional D3D11.1-11.4 interfaces and the annotation interface.
    context1: ^d3d11.IDeviceContext1
    if !d3d_check_ok(
        d3d_context->QueryInterface(d3d11.IDeviceContext1_UUID, cast(^rawptr)&context1),
        "D3D11: ID3D11DeviceContext1 unavailable",
        loc,
    ) {
        return nil
    }
    impl.d3d_context1 = context1

    device3: ^D3D11_IDevice3
    if win32.SUCCEEDED(d3d_device->QueryInterface(D3D11_IDevice3_UUID, cast(^rawptr)&device3)) &&
       device3 != nil {
        impl.d3d_device3 = device3
    }

    device4: ^D3D11_IDevice4
    if win32.SUCCEEDED(d3d_device->QueryInterface(D3D11_IDevice4_UUID, cast(^rawptr)&device4)) &&
       device4 != nil {
        impl.d3d_device4 = device4
    }

    device5: ^D3D11_IDevice5
    if win32.SUCCEEDED(d3d_device->QueryInterface(D3D11_IDevice5_UUID, cast(^rawptr)&device5)) &&
       device5 != nil {
        impl.d3d_device5 = device5
    }

    context4: ^D3D11_IDeviceContext4
    if win32.SUCCEEDED(
           d3d_context->QueryInterface(D3D11_IDeviceContext4_UUID, cast(^rawptr)&context4),
       ) &&
       context4 != nil {
        impl.d3d_context4 = context4
    }

    context3: ^D3D11_IDeviceContext3
    if win32.SUCCEEDED(
           d3d_context->QueryInterface(D3D11_IDeviceContext3_UUID, cast(^rawptr)&context3),
       ) &&
       context3 != nil {
        impl.d3d_context3 = context3
    }

    annotation: ^d3d11.IUserDefinedAnnotation
    if win32.SUCCEEDED(
        d3d_context->QueryInterface(d3d11.IUserDefinedAnnotation_UUID, cast(^rawptr)&annotation),
    ) {
        impl.annotation = annotation
    }

    // Capture the debug-layer info queue when the debug device is active so
    // debug-layer errors become GPU validation errors instead of disappearing
    // into the debugger output.
    if debug_layer_enabled {
        queue: ^d3d11.IInfoQueue
        if win32.SUCCEEDED(
            d3d_device->QueryInterface(d3d11.IInfoQueue_UUID, cast(^rawptr)&queue),
        ) &&
           queue != nil {
            impl.info_queue = queue
            _ = queue->SetMessageCountLimit(4096)
            queue->ClearStoredMessages()
            log.debug("D3D11: debug layer enabled")
        } else {
            log.warn("D3D11: debug layer info queue unavailable")
        }
    }

    // Clone labels and initialize error-scope/blit-shader containers.
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, impl.allocator)
    }
    if descriptor.default_queue.label != "" {
        impl.default_queue_label = strings.clone(descriptor.default_queue.label, impl.allocator)
    }
    impl.error_scopes = make([dynamic]_Error_Scope, 0, 8, impl.allocator)
    impl.blit_shaders = make(map[D3D11_Blit_Shader_Key]^d3d11.IComputeShader, impl.allocator)

    // Initialize trackers, tracker-index allocators and resource handle tables.
    device_tracker_init(
        &impl.trackers,
        impl.allocator,
        D3D11_DEVICE_BUFFER_ORDERED_USES_MASK,
        D3D11_DEVICE_TEXTURE_ORDERED_USES_MASK,
    )
    tracker_index_allocators_init(&impl.tracker_indices, impl.allocator)

    dhm_init(&impl.buffers, impl.allocator)
    dhm_init(&impl.queues, impl.allocator)
    dhm_init(&impl.samplers, impl.allocator)
    dhm_init(&impl.textures, impl.allocator)
    dhm_init(&impl.texture_views, impl.allocator)
    dhm_init(&impl.external_textures, impl.allocator)
    dhm_init(&impl.command_buffers, impl.allocator)
    dhm_init(&impl.command_encoders, impl.allocator)
    dhm_init(&impl.render_passes, impl.allocator)
    dhm_init(&impl.compute_passes, impl.allocator)
    dhm_init(&impl.compute_pipelines, impl.allocator)
    dhm_init(&impl.bind_groups, impl.allocator)
    dhm_init(&impl.bind_group_layouts, impl.allocator)
    dhm_init(&impl.pipeline_layouts, impl.allocator)
    dhm_init(&impl.render_pipelines, impl.allocator)
    dhm_init(&impl.render_bundles, impl.allocator)
    dhm_init(&impl.render_bundle_encoders, impl.allocator)
    dhm_init(&impl.query_sets, impl.allocator)
    dhm_init(&impl.shader_modules, impl.allocator)

    // Resolve optional paths, queue state, removed event and clear pipeline.
    impl.paths = d3d11_resolve_optional_paths(
        impl,
        adapter_impl.caps,
        u32(adapter_impl.desc.VendorId),
    )

    d3d11_queue_state_init(&impl.queue_state, impl, loc)
    d3d11_device_init_removed_event(impl, loc)
    if !d3d11_device_init_clear_pipeline(impl, loc) {
        d3d11_queue_state_uninit(impl, loc)
        return nil
    }

    // Report any debug-layer errors raised during device setup.
    if impl.info_queue != nil {
        d3d11_debug_drain_info_queue(impl, loc)
    }

    // Retain the adapter and mark creation successful.
    d3d11_adapter_add_ref(adapter, loc)

    ok = true
    return Device(impl)
}

/*
Returns the adapter that created the device.

Inputs:

- `device`: Device to query.

Returns:

- The retained `Adapter` handle.
*/
d3d11_device_get_adapter :: proc(device: Device, loc := #caller_location) -> Adapter {
    impl := d3d11_device_get_impl(device, loc)
    return impl.adapter
}

/*
Returns the instance that owns the device.

Inputs:

- `device`: Device to query.

Returns:

- The retained `Instance` handle.
*/
d3d11_device_get_instance :: proc(device: Device, loc := #caller_location) -> Instance {
    impl := d3d11_device_get_impl(device, loc)
    return impl.instance
}

/*
Returns the device's enabled features.

Inputs:

- `device`: Device to query.

Returns:

- The stored `Features` set.
*/
d3d11_device_get_features :: proc(device: Device, loc := #caller_location) -> Features {
    impl := d3d11_device_get_impl(device, loc)
    return impl.features
}

/*
Returns the device's configured limits.

Inputs:

- `device`: Device to query.

Returns:

- The stored `Limits`.
*/
d3d11_device_get_limits :: proc(device: Device, loc := #caller_location) -> Limits {
    impl := d3d11_device_get_impl(device, loc)
    return impl.limits
}

/*
Reports whether a named feature is enabled on the device.

Inputs:

- `device`: Device to query.
- `feature`: Feature name to check.

Returns:

- `true` when `feature` is present in the device feature set.
*/
@(require_results)
d3d11_device_has_feature :: proc(
    device: Device,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    impl := d3d11_device_get_impl(device, loc)
    // Linear scan over the enabled feature set.
    for f in impl.features {
        if f == feature {
            return true
        }
    }
    return false
}

/*
Returns adapter information for the device's adapter.

Inputs:

- `device`: Device to query.
- `allocator`: Allocator for the returned strings.

Returns:

- `info`: Adapter information whose strings are owned by the caller.
- `status`: `.Success` on success.
*/
@(require_results)
d3d11_device_get_adapter_info :: proc(
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    info: Adapter_Info,
    status: Status,
) {
    impl := d3d11_device_get_impl(device, loc)
    // Delegate adapter info queries to the retained adapter.
    return d3d11_adapter_get_info(impl.adapter, allocator, loc), .Success
}

/*
Attempts to start a graphics-debugger capture.

Inputs:

- `device`: Device to capture.

Returns:

- `false`; D3D11 has no capture hook in this backend.
*/
d3d11_device_start_graphics_debugger_capture :: proc(
    device: Device,
    loc := #caller_location,
) -> bool {
    return false
}

/*
Stops a graphics-debugger capture.

Inputs:

- `device`: Device whose capture would stop.

Note:

- No-op; D3D11 has no capture hook in this backend.
*/
d3d11_device_stop_graphics_debugger_capture :: proc(device: Device, loc := #caller_location) {}

/*
Returns the native Metal device.

Inputs:

- `device`: Device to query.

Returns:

- `nil`; D3D11 has no Metal device.
*/
d3d11_device_get_native_metal_device :: proc(device: Device, loc := #caller_location) -> rawptr {
    return nil
}

/*
Returns the backend tag for a D3D11 device.

Returns:

- `.D3D11`.
*/
d3d11_device_backend :: proc(device: Device, loc := #caller_location) -> Backend_Type {
    return .D3D11
}

/*
Reports whether the device is an embedded device.

Returns:

- `false` for D3D11 devices.
*/
@(require_results)
d3d11_device_is_embedded :: proc(device: Device, loc := #caller_location) -> bool {
    return false
}

/*
Marks a device destroyed and reports device loss with `.Destroyed`.

Inputs:

- `device`: Device to destroy.

Note:

- Repeated destroy calls are ignored.
*/
d3d11_device_destroy :: proc(device: Device, loc := #caller_location) {
    impl := d3d11_device_get_impl(device, loc)
    // Repeated destruction is ignored; first destroy reports device loss.
    if impl.destroyed {
        return
    }
    impl.destroyed = true
    d3d11_device_note_lost(device, .Destroyed, "", loc)
}

/*
Resolves a pending lost-device future by invoking its callback.

Inputs:

- `userdata`: Future data containing the device, loss reason/message and
  callback info.

Note:

- Non-lost-device userdata is unreachable.
*/
d3d11_device_lost_resolve :: proc(userdata: Future_Data) {
    // Invoke the stored loss callback with the device value and reason.
    #partial switch data in userdata {
    case Future_Data_For_Lost_Device:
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
Waits for a pending device-lost future to resolve.

Inputs:

- `userdata`: Future data identifying the device.
- `timeout_ns`: Timeout in nanoseconds, or `max(u64)` to wait indefinitely.

Returns:

- `true` when the device is lost (or for unrelated userdata); `false` on
  timeout.
*/
d3d11_device_lost_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Lost_Device:
        // Wait on the instance future condition until lost or timeout.
        impl := d3d11_device_get_impl(data.device)
        instance_impl := d3d11_device_instance_impl(impl)

        sync.guard(&instance_impl.future_mtx)
        if impl.lost {
            return true
        }
        if timeout_ns == 0 {
            return false
        }
        start := time.tick_now()

        for !impl.lost {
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
Marks the device lost and resolves its pending lost future when present.

Inputs:

- `device`: Device entering the lost state.
- `reason`: Loss reason.
- `message`: Optional loss message.

Note:

- Repeated notifications are ignored; resolution runs outside the future mutex.
*/
d3d11_device_note_lost :: proc(
    device: Device,
    reason: Device_Lost_Reason,
    message: string,
    loc := #caller_location,
) {
    impl := d3d11_device_get_impl(device, loc)
    instance_impl := d3d11_device_instance_impl(impl, loc)

    // Mark lost under the future lock and detach a pending lost future.
    pending: Future_Impl
    have_pending := false
    {
        sync.guard(&instance_impl.future_mtx)
        if impl.lost {
            return
        }
        impl.lost = true

        if impl.lost_future_id != 0 {
            if p, ok := instance_impl.pending_futures[impl.lost_future_id]; ok {
                p.ready = true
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
    // Resolve the detached future and wake waiters outside the lock.
    if have_pending {
        if pending.resolve != nil {
            pending.resolve(pending.userdata)
        }
        sync.cond_broadcast(&instance_impl.future_cond)
    }
}

/*
Returns a future tracking device loss for this device.

Inputs:

- `device`: Device whose loss is tracked.

Returns:

- A future handle, or `{}` when the device is already lost; repeated calls reuse
  the same pending future id.
*/
@(require_results)
d3d11_device_get_lost_future :: proc(device: Device, loc := #caller_location) -> Future {
    impl := d3d11_device_get_impl(device, loc)
    adapter_impl := d3d11_adapter_get_impl(impl.adapter, loc)
    instance := adapter_impl.instance
    instance_impl := _instance_get_internal_impl(instance, loc)

    // Snapshot callback info under the state lock, then register/lookup future.
    lost_callback_info: Device_Lost_Callback_Info
    {
        sync.shared_guard(&impl.state_mtx)
        lost_callback_info = impl.lost_callback_info
    }

    sync.guard(&instance_impl.future_mtx)
    if impl.lost {
        return {}
    }
    if impl.lost_future_id != 0 {
        return {id = impl.lost_future_id}
    }

    // Allocate and store a pollable lost-device future.
    id := _instance_alloc_future_id(instance, loc)
    instance_impl.pending_futures[id] = {
        resolve = d3d11_device_lost_resolve,
        wait = d3d11_device_lost_wait,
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
Creates a queue handle for the device's default queue.

Inputs:

- `device`: Device whose queue is requested.

Returns:

- A new `Queue` handle for the device.
*/
@(require_results)
d3d11_device_get_queue :: proc(device: Device, loc := #caller_location) -> Queue {
    impl := d3d11_device_get_impl(device, loc)
    return d3d11_queue_create(device, impl.default_queue_label, loc)
}

/*
Polls or waits for device queue work completion.

Inputs:

- `device`: Device whose queue is polled.
- `wait`: Whether to block until completion.
- `submission_index`: Optional submission index to wait for.

Returns:

- `true` when the queue is idle/completed through the target; `false` on
  timeout or incomplete work.
*/
d3d11_device_poll :: proc(
    device: Device,
    wait: bool,
    submission_index: ^Submission_Index,
    loc := #caller_location,
) -> bool {
    // Resolve optional target submission and poll or wait for completion.
    impl := d3d11_device_get_impl(device, loc)
    target: u64
    if submission_index != nil && submission_index^ != 0 {
        target = u64(submission_index^)
    }

    if wait {
        if target != 0 {
            return d3d11_queue_wait_value(impl, target, max(u64), loc)
        }
        d3d11_queue_poll(impl, true, 0, loc)
        return d3d11_queue_is_idle(impl)
    }

    d3d11_queue_poll(impl, false, 0, loc)
    if target != 0 {
        return d3d11_queue_completed_value(impl) >= target
    }
    return d3d11_queue_is_idle(impl)
}

/*
Replaces the device-lost callback info.

Inputs:

- `device`: Device whose callback is updated.
- `callback_info`: New loss callback and userdata.
*/
d3d11_device_set_lost_callback :: proc(
    device: Device,
    callback_info: Device_Lost_Callback_Info,
    loc := #caller_location,
) {
    impl := d3d11_device_get_impl(device, loc)
    // Update the loss callback under the device state lock.
    sync.guard(&impl.state_mtx)
    impl.lost_callback_info = callback_info
}

/*
Replaces the uncaptured-error callback info.

Inputs:

- `device`: Device whose callback is updated.
- `callback_info`: New uncaptured-error callback and userdata.
*/
d3d11_device_set_uncaptured_error_callback :: proc(
    device: Device,
    callback_info: Uncaptured_Error_Callback_Info,
    loc := #caller_location,
) {
    impl := d3d11_device_get_impl(device, loc)
    // Update the uncaptured-error callback under the device state lock.
    sync.guard(&impl.state_mtx)
    impl.uncaptured_error_callback = callback_info
}

/*
Returns the device's debug label.

Inputs:

- `device`: Device to query.

Returns:

- The stored label string.
*/
d3d11_device_get_label :: proc(device: Device, loc := #caller_location) -> string {
    impl := d3d11_device_get_impl(device, loc)
    // Read the label under the shared state lock.
    sync.shared_guard(&impl.state_mtx)
    return impl.label
}

/*
Replaces the device's debug label and updates the native debug name.

Inputs:

- `device`: Device whose label is replaced.
- `label`: New label text.
*/
d3d11_device_set_label :: proc(device: Device, label: string, loc := #caller_location) {
    impl := d3d11_device_get_impl(device, loc)
    // Replace the owned label under the state lock, then update native name.
    {
        sync.guard(&impl.state_mtx)
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        impl.label = ""
        if label != "" {
            impl.label = strings.clone(label, impl.allocator)
        }
    }
    if impl.d3d_device != nil {
        d3d11_debug_name(cast(^d3d11.IDeviceChild)impl.d3d_device, label, loc)
    }
}

/*
Returns the shared zero-filled staging buffer, creating it on first use.

Inputs:

- `impl`: Device implementation.

Returns:

- `buffer`: Shared staging buffer handle.
- `size`: Buffer size in bytes.

Note:

- Creation/mapping failures panic through `d3d_check`; caller holds the device
  context lock.
*/
@(private = "file")
d3d11_device_zero_buffer_locked :: proc(
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> (
    buffer: ^d3d11.IBuffer,
    size: u32,
) {
    // Reuse the cached zero staging buffer when already created.
    if impl.zero_buffer != nil {
        return impl.zero_buffer, impl.zero_buffer_size
    }

    // Create, map and zero a 64 KiB staging buffer.
    size = 64 * 1024
    desc := d3d11.BUFFER_DESC {
        ByteWidth           = size,
        Usage               = .STAGING,
        BindFlags           = {},
        CPUAccessFlags      = {.WRITE},
        MiscFlags           = {},
        StructureByteStride = 0,
    }
    d3d_check(
        impl.d3d_device->CreateBuffer(&desc, nil, &impl.zero_buffer),
        "D3D11: CreateBuffer(zero staging) failed",
        loc,
    )

    mapped: d3d11.MAPPED_SUBRESOURCE
    d3d_check(
        impl.d3d_context->Map(impl.zero_buffer, 0, .WRITE, {}, &mapped),
        "D3D11: Map(zero staging) failed",
        loc,
    )
    mem.set(mapped.pData, 0, int(size))
    impl.d3d_context->Unmap(impl.zero_buffer, 0)

    impl.zero_buffer_size = size
    return impl.zero_buffer, size
}

// Fills `[start, end)` with zero bytes using the shared zero staging buffer.
// Caller holds the device context lock.
d3d11_device_clear_buffer_range_locked :: proc(
    impl: ^D3D11_Device_Impl,
    dst: ^d3d11.IBuffer,
    start, end: u64,
    loc := #caller_location,
) {
    if dst == nil || end <= start {
        return
    }
    // Copy zero bytes in chunks from the shared staging buffer.
    zero, zero_size := d3d11_device_zero_buffer_locked(impl, loc)

    pos := start
    for pos < end {
        n := min(u64(zero_size), end - pos)
        src_box := d3d11.BOX {
            left   = 0,
            top    = 0,
            front  = 0,
            right  = u32(n),
            bottom = 1,
            back   = 1,
        }
        impl.d3d_context->CopySubresourceRegion(
            cast(^d3d11.IResource)dst,
            0,
            u32(pos),
            0,
            0,
            cast(^d3d11.IResource)zero,
            0,
            &src_box,
        )
        pos += n
    }
}

/*
Increments the device's reference count.

Inputs:

- `device`: Device to retain.
*/
d3d11_device_add_ref :: proc(device: Device, loc := #caller_location) {
    impl := d3d11_device_get_impl(device, loc)
    // Retain the device implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 device, destroying it at zero.

Inputs:

- `device`: Device whose reference is dropped.

Note:

- Final teardown uninitializes queue state/removed event, flushes and releases
  all native interfaces/caches, destroys resource tables/trackers, releases the
  adapter and frees the implementation.
*/
d3d11_device_release :: proc(device: Device, loc := #caller_location) {
    impl := d3d11_device_get_impl(device, loc)
    if release_ref(impl, loc) {
        // Ensure no pending work remains before tearing down the device.
        if impl.destroyed {
            impl.destroyed = true
        }
        // Tear down queue state, removed event, live interfaces and caches.
        d3d11_queue_state_uninit(impl, loc)
        d3d11_device_uninit_removed_event(impl, loc)
        if impl.d3d_context != nil {
            impl.d3d_context->Flush()
        }
        if impl.info_queue != nil {
            d3d11_debug_drain_info_queue(impl, loc)
        }

        context.allocator = impl.allocator

        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        if impl.default_queue_label != "" {
            delete(impl.default_queue_label, impl.allocator)
        }
        _device_error_scopes_destroy(&impl.base)

        // Destroy all resource tables, trackers and helper caches.
        dhm_destroy(&impl.buffers)
        dhm_destroy(&impl.queues)
        dhm_destroy(&impl.samplers)
        dhm_destroy(&impl.textures)
        dhm_destroy(&impl.texture_views)
        dhm_destroy(&impl.external_textures)
        dhm_destroy(&impl.command_buffers)
        dhm_destroy(&impl.command_encoders)
        dhm_destroy(&impl.render_passes)
        dhm_destroy(&impl.compute_passes)
        dhm_destroy(&impl.compute_pipelines)
        dhm_destroy(&impl.bind_groups)
        dhm_destroy(&impl.bind_group_layouts)
        dhm_destroy(&impl.pipeline_layouts)
        dhm_destroy(&impl.render_pipelines)
        dhm_destroy(&impl.render_bundles)
        dhm_destroy(&impl.render_bundle_encoders)
        dhm_destroy(&impl.query_sets)
        dhm_destroy(&impl.shader_modules)
        device_tracker_free(&impl.trackers)
        tracker_index_allocators_uninit(&impl.tracker_indices)

        if impl.zero_scratch != nil {
            delete(impl.zero_scratch, impl.allocator)
            impl.zero_scratch = nil
        }
        d3d11_device_destroy_clear_pipeline(impl, loc)
        for _, shader in impl.blit_shaders {
            if shader != nil {
                shader->Release()
            }
        }
        delete(impl.blit_shaders)
        if impl.blit_params_buffer != nil {
            impl.blit_params_buffer->Release()
        }
        if impl.immediate_buffer != nil {
            impl.immediate_buffer->Release()
        }
        if impl.readback_texture != nil {
            impl.readback_texture->Release()
        }
        if impl.zero_buffer != nil {
            impl.zero_buffer->Release()
        }
        if impl.info_queue != nil {
            d3d11_debug_drain_info_queue(impl, loc)
            impl.info_queue->Release()
            impl.info_queue = nil
        }
        if impl.annotation != nil {
            impl.annotation->Release()
        }
        if impl.d3d_context1 != nil {
            impl.d3d_context1->Release()
        }
        if impl.d3d_context3 != nil {
            impl.d3d_context3->Release()
        }
        if impl.d3d_device3 != nil {
            d3d11_com_release(cast(rawptr)impl.d3d_device3)
        }
        if impl.d3d_device4 != nil {
            d3d11_com_release(cast(rawptr)impl.d3d_device4)
        }
        if impl.d3d_device5 != nil {
            d3d11_com_release(cast(rawptr)impl.d3d_device5)
        }
        if impl.d3d_context4 != nil {
            impl.d3d_context4->Release()
        }
        if impl.d3d_context != nil {
            impl.d3d_context->Release()
        }
        if impl.d3d_device != nil {
            impl.d3d_device->Release()
        }

        // Drop the adapter reference and free the device payload.
        d3d11_adapter_release(impl.adapter, loc)
        free(impl, impl.allocator)
    }
}
