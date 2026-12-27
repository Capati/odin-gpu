#+build !js
package vulkan_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Vulkan surface tests that do not need a native window: unconfigured status
// paths and cross-instance adapter rejection.

@(test)
test_vk_surface_unconfigured_calls_return_error :: proc(t: ^testing.T) {
    allocator := context.allocator
    core := new(gpu._Surface_Impl, allocator)
    core.allocator = allocator
    impl := new(gpu.VK_Surface_Impl, allocator)
    impl.base = core
    core.backends[gpu.Backend_Type.Vulkan].native = rawptr(impl)
    defer {
        free(impl, allocator)
        free(core, allocator)
    }

    surface := cast(gpu.Surface)core
    testing.expect_value(t, gpu.vk_surface_present(surface), gpu.Status.Error)
    testing.expect_value(
        t,
        gpu.vk_surface_texture_present(gpu.Surface_Texture{surface = surface}),
        gpu.Status.Error,
    )
    testing.expect_value(
        t,
        gpu.vk_surface_texture_present(gpu.Surface_Texture{}),
        gpu.Status.Error,
    )

    texture := gpu.vk_surface_get_current_texture(surface)
    testing.expect_value(t, texture.status, gpu.Surface_Get_Current_Texture_Status.Outdated)

    _, configured := gpu.vk_surface_get_configuration(surface)
    testing.expect(t, !configured, "unconfigured surface reported a configuration")
}

@(test)
test_vk_surface_capabilities_reject_foreign_adapter :: proc(t: ^testing.T) {
    surface_instance := gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if surface_instance == nil {
        return
    }
    defer gpu.instance_release(surface_instance)

    adapter_instance := gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if adapter_instance == nil {
        return
    }
    defer gpu.instance_release(adapter_instance)

    adapter := gpu.instance_create_adapter(adapter_instance, {})
    if adapter == {} {
        return
    }
    defer gpu.adapter_release(adapter)

    core := new(gpu._Surface_Impl, context.allocator)
    core.allocator = context.allocator
    core.instance = surface_instance
    impl := new(gpu.VK_Surface_Impl, context.allocator)
    impl.base = core
    core.backends[gpu.Backend_Type.Vulkan].native = rawptr(impl)
    defer {
        free(impl, context.allocator)
        free(core, context.allocator)
    }

    surface := cast(gpu.Surface)core
    caps := gpu.vk_surface_get_capabilities(surface, adapter, context.allocator)
    testing.expect_value(t, len(caps.formats), 0)
    testing.expect_value(t, len(caps.format_capabilities), 0)
    testing.expect_value(t, len(caps.present_modes), 0)
    testing.expect_value(t, len(caps.alpha_modes), 0)

    empty_caps := gpu.vk_surface_get_capabilities(surface, {}, context.allocator)
    testing.expect_value(t, len(empty_caps.formats), 0)
}
