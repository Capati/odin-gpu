#+build !js
package vulkan_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan texture view creation and release.

The tests use the shared Vulkan fixture and return quietly when no adapter is
available, so they also run on machines without a Vulkan driver.
*/

@(test)
test_vk_texture_view_release_accepts_null_and_stale_handles :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    // Null handles are ignored so callers can release unconditionally.
    gpu.texture_view_release({})

    texture := gpu.device_create_texture(fixture.device, {
        usage           = {.Texture_Binding},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    testing.expect(t, texture != {}, "failed to create the texture")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture)
    testing.expect(t, view != {}, "failed to create the view")
    if view == {} {
        return
    }

    // The first release retires the handle; releasing the stale handle again
    // must be a no-op instead of a lookup panic.
    gpu.texture_view_release(view)
    gpu.texture_view_release(view)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    testing.expect(
        t,
        gpu.vk_texture_view_get_if_valid(device_impl, view) == nil,
        "a released view handle should no longer resolve",
    )
}

@(test)
test_vk_texture_view_selector_usage_and_labels :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        usage           = {.Texture_Binding, .Copy_Src},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 8, height = 8, depth_or_array_layers = 2},
        mip_level_count = 2,
        sample_count    = 1,
    })
    testing.expect(t, texture != {}, "failed to create the texture")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, {
        label             = "slice",
        dimension         = .D2_Array,
        usage             = {.Texture_Binding},
        base_mip_level    = 1,
        mip_level_count   = 1,
        base_array_layer  = 1,
        array_layer_count = 1,
    })
    testing.expect(t, view != {}, "failed to create the view")
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    view_impl := gpu.vk_texture_view_get_impl(view)
    testing.expect(
        t,
        gpu.vk_texture_view_get_if_valid(device_impl, view) == view_impl,
        "a live view handle should resolve to its implementation",
    )
    testing.expect(
        t,
        gpu.vk_texture_view_get_if_valid(device_impl, {}) == nil,
        "a null view handle should not resolve",
    )

    testing.expect_value(t, gpu.texture_view_get_texture(view), texture)
    testing.expect_value(t, gpu.texture_view_get_label(view), "slice")
    gpu.texture_view_set_label(view, "renamed")
    testing.expect_value(t, gpu.texture_view_get_label(view), "renamed")

    testing.expect_value(t, view_impl.format, gpu.Texture_Format.RGBA8_Unorm)
    testing.expect_value(t, view_impl.dimension, gpu.Texture_View_Dimension.D2_Array)
    testing.expect_value(t, view_impl.public_usage, gpu.Texture_Usages{.Texture_Binding})
    testing.expect_value(t, view_impl.selector.mip_start, u32(1))
    testing.expect_value(t, view_impl.selector.mip_count, u32(1))
    testing.expect_value(t, view_impl.selector.layer_start, u32(1))
    testing.expect_value(t, view_impl.selector.layer_count, u32(1))

    // An extra caller reference keeps the view alive across one release.
    gpu.texture_view_add_ref(view)
    gpu.texture_view_release(view)
    testing.expect(
        t,
        gpu.vk_texture_view_get_if_valid(device_impl, view) != nil,
        "the view should remain live while another reference is held",
    )
}
