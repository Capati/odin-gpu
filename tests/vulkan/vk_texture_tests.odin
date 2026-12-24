#+build !js
package vulkan_tests

// Core
import "core:strings"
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

@(test)
test_vk_texture_destroy_ignores_null_repeated_and_stale_handles :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)

    // Null handles are ignored so callers can destroy or release unconditionally.
    gpu.texture_destroy({})
    gpu.texture_release({})

    texture := gpu.device_create_texture(fixture.device, {
        usage           = {.Texture_Binding},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    testing.expect(t, texture != {}, "failed to create destroy guard texture")
    if texture == {} {
        return
    }

    // Destroying twice must not bump the destroyed-resource counter twice.
    gpu.texture_destroy(texture)
    gpu.texture_destroy(texture)
    testing.expect_value(t, device_impl.destroyed_resources, u64(1))

    gpu.texture_release(texture)
    testing.expect_value(t, device_impl.destroyed_resources, u64(1))

    // Handles retired by release are ignored by later destroy/release calls.
    gpu.texture_destroy(texture)
    gpu.texture_release(texture)
    testing.expect_value(t, device_impl.destroyed_resources, u64(1))
}

@(test)
test_vk_texture_descriptor_label_tracks_label_store :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    label := strings.clone("created texture label", context.allocator)
    texture := gpu.device_create_texture(fixture.device, {
        label           = label,
        usage           = {.Texture_Binding},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    delete(label, context.allocator)
    testing.expect(t, texture != {}, "failed to create label test texture")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    // The label store owns a copy, so freeing the caller's string right after
    // creation must not affect the stored label.
    testing.expect_value(t, gpu.texture_get_label(texture), "created texture label")
    testing.expect_value(
        t,
        gpu.texture_get_descriptor(texture).label,
        "created texture label",
    )

    // The descriptor label reflects the label store, including later updates.
    gpu.texture_set_label(texture, "updated texture label")
    testing.expect_value(t, gpu.texture_get_label(texture), "updated texture label")
    testing.expect_value(
        t,
        gpu.texture_get_descriptor(texture).label,
        "updated texture label",
    )
}
