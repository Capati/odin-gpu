#+build !js
package vulkan_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Regression tests for Vulkan texture lifetime bookkeeping.

@(test)
test_vk_texture_release_keeps_destroyed_resources_clear :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)

    // A plain release is teardown, not an explicit destroy: it must not trip
    // the destroyed-resource slow path used by bind-group and submit checks.
    released := gpu.device_create_texture(fixture.device, {
        usage           = {.Texture_Binding},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    testing.expect(t, released != {}, "failed to create release test texture")
    if released != {} {
        gpu.texture_release(released)
    }
    testing.expect_value(t, device_impl.destroyed_resources, u64(0))

    destroyed := gpu.device_create_texture(fixture.device, {
        usage           = {.Texture_Binding},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    testing.expect(t, destroyed != {}, "failed to create destroy test texture")
    if destroyed != {} {
        gpu.texture_destroy(destroyed)
        testing.expect_value(t, device_impl.destroyed_resources, u64(1))
        gpu.texture_release(destroyed)
        testing.expect_value(t, device_impl.destroyed_resources, u64(1))
    }
}
