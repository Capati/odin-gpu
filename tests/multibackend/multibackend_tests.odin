#+build windows
package multibackend_tests

// Core
import "core:slice"
import win32 "core:sys/windows"
import "core:testing"

// Local
import gpu "../../gpu"

_multibackend_test_errors: int

_multibackend_swallow_error :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    _multibackend_test_errors += 1
}

@(test)
test_multi_backend_instance :: proc(t: ^testing.T) {
    // Default instance: every compiled backend is active, with Vulkan as the
    // primary one.
    instance := gpu.create_instance(context.allocator)
    if instance == nil {
        testing.expect(t, false, "default instance creation failed")
        return
    }

    backends := gpu.instance_backends(instance)
    testing.expect(t, .Vulkan in backends, "default instance should activate Vulkan")
    testing.expect(t, .DX11 in backends, "default instance should activate D3D11")
    testing.expect(t, .GL in backends, "default instance should activate GL")
    testing.expect_value(t, gpu.instance_backend(instance), gpu.Backend_Type.Vulkan)
    testing.expect(t, !gpu.instance_is_embedded(instance))

    // Handle-less feature and limit queries aggregate over compiled backends.
    features := gpu.get_instance_features()
    testing.expect(t, slice.contains(features[:], .Timed_Wait_Any))
    testing.expect(t, slice.contains(features[:], .Shader_Source_SPIRV))
    testing.expect(t, gpu.has_instance_feature(.Timed_Wait_Any))
    testing.expect(t, gpu.has_instance_feature(.Shader_Source_SPIRV))
    limits := gpu.get_instance_limits()
    testing.expect_value(t, limits.timed_wait_any_max_count, max(uint))

    // The core owns the instance label.
    gpu.instance_set_label(instance, "multi")
    testing.expect_value(t, gpu.instance_get_label(instance), "multi")
    gpu.instance_set_label(instance, "")
    testing.expect_value(t, gpu.instance_get_label(instance), "")

    gpu.instance_process_events(instance)

    // Default adapter creation ranks active backends and keeps Vulkan on ties.
    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        testing.expect(t, false, "default instance has no adapter")
    } else {
        info := gpu.adapter_get_info(adapter, context.allocator)
        testing.expect_value(t, info.backend, gpu.Backend_Type.Vulkan)
        gpu.adapter_info_free_members(info, context.allocator)
        gpu.adapter_release(adapter)
    }
    gpu.instance_release(instance)

    // Forced single-backend instances restrict the active set and primary.
    cases := [?]struct {
        backend:  gpu.Backend,
        expected: gpu.Backend_Type,
    }{
        {.Vulkan, .Vulkan},
        {.DX11, .D3D11},
        {.GL, .OpenGL},
    }
    for c in cases {
        single := gpu.create_instance(context.allocator, {backends = {c.backend}})
        if single == nil {
            continue
        }
        active := gpu.instance_backends(single)
        testing.expect_value(t, card(active), 1)
        testing.expect(t, c.backend in active)
        testing.expect_value(t, gpu.instance_backend(single), c.expected)
        gpu.instance_release(single)
    }
}

@(test)
test_multi_backend_adapters :: proc(t: ^testing.T) {
    instance := gpu.create_instance(context.allocator)
    if instance == nil {
        testing.expect(t, false, "default instance creation failed")
        return
    }
    defer gpu.instance_release(instance)

    backends := gpu.instance_backends(instance)
    if .Vulkan not_in backends || .DX11 not_in backends {
        testing.expect(t, false, "adapter test needs both Vulkan and D3D11 active")
        return
    }

    // A backend filter selects that backend's best adapter.
    dx_adapter := gpu.instance_create_adapter(instance, {backend_type = .D3D11})
    if dx_adapter == {} {
        testing.expect(t, false, "D3D11 adapter request failed")
    } else {
        info := gpu.adapter_get_info(dx_adapter, context.allocator)
        testing.expect_value(t, info.backend, gpu.Backend_Type.D3D11)
        gpu.adapter_info_free_members(info, context.allocator)

        limits := gpu.adapter_get_limits(dx_adapter)
        testing.expect(t, limits.max_texture_dimension_2d > 0)
        _ = gpu.adapter_get_features(dx_adapter)
        gpu.adapter_set_label(dx_adapter, "dx11")
        testing.expect_value(t, gpu.adapter_get_label(dx_adapter), "dx11")
        gpu.adapter_release(dx_adapter)
    }

    vulkan_adapter := gpu.instance_create_adapter(instance, {backend_type = .Vulkan})
    if vulkan_adapter == {} {
        testing.expect(t, false, "Vulkan adapter request failed")
    } else {
        info := gpu.adapter_get_info(vulkan_adapter, context.allocator)
        testing.expect_value(t, info.backend, gpu.Backend_Type.Vulkan)
        gpu.adapter_info_free_members(info, context.allocator)
        gpu.adapter_release(vulkan_adapter)
    }

    // Enumeration concatenates adapters in backend priority order.
    adapters := gpu.instance_enumerate_adapters(instance, {}, context.allocator)
    saw_vulkan := false
    saw_d3d11 := false
    seen_d3d11 := false
    for adapter in adapters {
        info := gpu.adapter_get_info(adapter, context.allocator)
        if info.backend == .Vulkan {
            testing.expect(
                t,
                !seen_d3d11,
                "Vulkan adapters should precede D3D11 adapters",
            )
            saw_vulkan = true
        } else if info.backend == .D3D11 {
            seen_d3d11 = true
            saw_d3d11 = true
        } else if info.backend == .OpenGL || info.backend == .OpenGLES {
            // GL adapters are enumerated after the higher-priority backends.
            testing.expect(t, seen_d3d11, "GL adapters should follow D3D11 adapters")
        } else {
            testing.expect(t, false, "unexpected adapter backend")
        }
        gpu.adapter_info_free_members(info, context.allocator)
        gpu.adapter_release(adapter)
    }
    delete(adapters, context.allocator)
    testing.expect(t, saw_vulkan, "enumeration should include Vulkan adapters")
    testing.expect(t, saw_d3d11, "enumeration should include D3D11 adapters")

    // Backend filters in enumeration skip other backends.
    dx_adapters := gpu.instance_enumerate_adapters(
        instance,
        {backends = {.DX11}},
        context.allocator,
    )
    testing.expect(t, len(dx_adapters) > 0)
    for adapter in dx_adapters {
        info := gpu.adapter_get_info(adapter, context.allocator)
        testing.expect_value(t, info.backend, gpu.Backend_Type.D3D11)
        gpu.adapter_info_free_members(info, context.allocator)
        gpu.adapter_release(adapter)
    }
    delete(dx_adapters, context.allocator)

    vulkan_adapters := gpu.instance_enumerate_adapters(
        instance,
        {backends = {.Vulkan}},
        context.allocator,
    )
    testing.expect(t, len(vulkan_adapters) > 0)
    for adapter in vulkan_adapters {
        info := gpu.adapter_get_info(adapter, context.allocator)
        testing.expect_value(t, info.backend, gpu.Backend_Type.Vulkan)
        gpu.adapter_info_free_members(info, context.allocator)
        gpu.adapter_release(adapter)
    }
    delete(vulkan_adapters, context.allocator)
}

@(test)
test_multi_backend_surface :: proc(t: ^testing.T) {
    instance := gpu.create_instance(context.allocator)
    if instance == nil {
        testing.expect(t, false, "default instance creation failed")
        return
    }
    defer gpu.instance_release(instance)

    backends := gpu.instance_backends(instance)
    if .Vulkan not_in backends || .DX11 not_in backends {
        testing.expect(t, false, "surface test needs both Vulkan and D3D11 active")
        return
    }

    class_buf: [16]u16
    class_name := win32.utf8_to_utf16_buf(class_buf[:], "STATIC")
    hinstance := win32.GetModuleHandleW(nil)
    hwnd := win32.CreateWindowExW(
        0,
        cast(win32.LPCWSTR)raw_data(class_name),
        nil,
        win32.DWORD(win32.WS_POPUP),
        0,
        0,
        64,
        64,
        nil,
        nil,
        win32.HINSTANCE(hinstance),
        nil,
    )
    testing.expect(t, hwnd != nil)
    if hwnd == nil {
        return
    }
    defer win32.DestroyWindow(hwnd)

    surface_descriptor := gpu.Surface_Descriptor {
        label  = "multi surface",
        source = gpu.Surface_Source_Windows_HWND {
            hinstance = rawptr(hinstance),
            hwnd      = rawptr(hwnd),
        },
    }
    surface := gpu.instance_create_surface(instance, surface_descriptor)
    testing.expect(t, surface != {})
    if surface == {} {
        return
    }
    defer gpu.surface_release(surface)

    gpu.surface_set_label(surface, "multi")
    testing.expect_value(t, gpu.vk_surface_get_label(surface), "multi")

    // Capabilities resolve against the adapter's backend payload.
    for backend in ([?]gpu.Backend_Type{.Vulkan, .D3D11, .OpenGL}) {
        request: gpu.Request_Adapter_Options
        request.backend_type = backend
        adapter := gpu.instance_create_adapter(instance, request)
        testing.expect(t, adapter != {})
        if adapter == {} {
            continue
        }
        caps := gpu.surface_get_capabilities(surface, adapter, context.allocator)
        testing.expect(t, len(caps.formats) > 0, "adapter backend should have surface caps")
        gpu.surface_capabilities_free_members(caps, context.allocator)
        gpu.adapter_release(adapter)
    }

    dx_adapter := gpu.instance_create_adapter(
        instance,
        {backend_type = .D3D11, compatible_surface = surface},
    )
    testing.expect(t, dx_adapter != {})
    if dx_adapter == {} {
        return
    }
    device_descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    device_descriptor.uncaptured_error_callback_info = {
        callback = _multibackend_swallow_error,
    }
    _multibackend_test_errors = 0
    dx_device := gpu.adapter_create_device(dx_adapter, device_descriptor)
    testing.expect(t, dx_device != nil)
    if dx_device == nil {
        gpu.adapter_release(dx_adapter)
        return
    }

    vk_adapter := gpu.instance_create_adapter(
        instance,
        {backend_type = .Vulkan, compatible_surface = surface},
    )
    testing.expect(t, vk_adapter != {})
    if vk_adapter == {} {
        gpu.device_release(dx_device)
        gpu.adapter_release(dx_adapter)
        return
    }
    vk_device := gpu.adapter_create_device(vk_adapter, device_descriptor)
    testing.expect(t, vk_device != nil)
    if vk_device == nil {
        gpu.device_release(dx_device)
        gpu.adapter_release(dx_adapter)
        gpu.adapter_release(vk_adapter)
        return
    }

    // Configure on D3D11 first.
    dx_config := gpu.surface_get_default_config(surface, dx_adapter, 64, 64, context.allocator)
    dx_config.device = dx_device
    gpu.surface_configure(surface, dx_config)
    config, configured := gpu.surface_get_configuration(surface)
    testing.expect(t, configured, "D3D11 configuration should be stored")
    testing.expect_value(t, config.device, dx_device)
    testing.expect_value(t, config.width, 64)

    // A Vulkan configure while D3D11 is active is rejected without replacing it.
    vk_config := gpu.surface_get_default_config(surface, vk_adapter, 64, 64, context.allocator)
    vk_config.device = vk_device
    gpu.surface_configure(surface, vk_config)
    config, configured = gpu.surface_get_configuration(surface)
    testing.expect(t, configured)
    testing.expect_value(t, config.device, dx_device)
    testing.expect_value(t, _multibackend_test_errors, 1)

    // Switching backends requires unconfiguring first.
    gpu.surface_unconfigure(surface)
    _, configured = gpu.surface_get_configuration(surface)
    testing.expect(t, !configured, "unconfigure should clear the configuration")

    gpu.surface_configure(surface, vk_config)
    config, configured = gpu.surface_get_configuration(surface)
    testing.expect(t, configured, "Vulkan configuration should be stored")
    testing.expect_value(t, config.device, vk_device)
    gpu.surface_wait_frame(surface)

    // A surface created on a Vulkan-only instance has no D3D11 payload.
    vk_instance := gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if vk_instance != nil {
        vk_only_surface := gpu.instance_create_surface(vk_instance, surface_descriptor)
        testing.expect(t, vk_only_surface != {})
        if vk_only_surface != {} {
            gpu.surface_configure(vk_only_surface, dx_config)
            _, configured = gpu.surface_get_configuration(vk_only_surface)
            testing.expect(t, !configured, "missing backend payload should reject configure")
            testing.expect_value(t, _multibackend_test_errors, 2)
            gpu.surface_release(vk_only_surface)
        }
        gpu.instance_release(vk_instance)
    }

    gpu.surface_unconfigure(surface)
    gpu.device_release(vk_device)
    gpu.device_release(dx_device)
    gpu.adapter_release(vk_adapter)
    gpu.adapter_release(dx_adapter)
}
