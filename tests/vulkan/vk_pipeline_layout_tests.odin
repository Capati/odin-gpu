#+build !js
package vulkan_tests

// Core
import "core:testing"

// Vendor
import vk "vendor:vulkan"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan pipeline layout validation, ownership and failure
rollback.
*/

/*
Returns a Vulkan failure result so tests can exercise pipeline-layout creation
rollback without needing a real driver failure.
*/
@(private = "file")
vk_pipeline_layout_fail_create :: proc "system" (
    device: vk.Device,
    create_info: ^vk.PipelineLayoutCreateInfo,
    allocator: ^vk.AllocationCallbacks,
    layout: ^vk.PipelineLayout,
) -> vk.Result {
    return .ERROR_OUT_OF_HOST_MEMORY
}

@(test)
test_vk_pipeline_layout_rejects_released_cross_device_layout :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    second_descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    second_descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    second_device := gpu.adapter_create_device(fixture.adapter, second_descriptor)
    testing.expect(t, second_device != nil, "failed to create the second device")
    if second_device == nil {
        return
    }
    defer gpu.device_release(second_device)

    own_layout := gpu.device_create_bind_group_layout(fixture.device, {})
    testing.expect(t, own_layout != {}, "failed to create the first device's layout")
    if own_layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(own_layout)

    other_layout := gpu.device_create_bind_group_layout(second_device, {})
    testing.expect(t, other_layout != {}, "failed to create the second device's layout")
    if other_layout == {} {
        return
    }
    // Both tables start empty, so the first layout on each device shares the
    // same slot and generation even though the devices differ.
    testing.expect_value(t, own_layout.handle, other_layout.handle)

    // The matching slot is still live on `fixture.device`, while the handle is
    // stale on its own device. Validation must reject it without panicking.
    gpu.bind_group_layout_release(other_layout)

    layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = []gpu.Bind_Group_Layout{other_layout},
    })
    testing.expect(t, layout == {}, "a released layout from another device must be rejected")
    if layout != {} {
        gpu.pipeline_layout_release(layout)
    }
}

@(test)
test_vk_pipeline_layout_caps_bind_groups_at_storage_limit :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    layout := gpu.device_create_bind_group_layout(fixture.device, {})
    testing.expect(t, layout != {}, "failed to create the bind group layout")
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    original_limit := device_impl.limits.max_bind_groups
    defer device_impl.limits.max_bind_groups = original_limit
    // Pretend the device allows more slots than the fixed backend arrays hold.
    device_impl.limits.max_bind_groups = u32(gpu.MAX_BIND_GROUPS) + 4

    layouts := [gpu.MAX_BIND_GROUPS + 1]gpu.Bind_Group_Layout{}
    for &entry in layouts {
        entry = layout
    }
    descriptor := gpu.Pipeline_Layout_Descriptor {
        bind_group_layouts = layouts[:],
    }
    testing.expect(
        t,
        !gpu.vk_pipeline_layout_validate(fixture.device, device_impl, descriptor),
        "a pipeline layout past MAX_BIND_GROUPS must be rejected",
    )
}

@(test)
test_vk_pipeline_layout_immediate_size_requires_feature :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    if !gpu.adapter_has_feature(fixture.adapter, .Immediates) {
        return
    }
    limits := gpu.adapter_get_limits(fixture.adapter)
    if limits.max_immediate_size < 4 {
        return
    }

    descriptor := gpu.Device_Descriptor {
        required_limits = limits,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }

    // The limit is available, but the application did not enable the feature.
    device := gpu.adapter_create_device(fixture.adapter, descriptor)
    testing.expect(t, device != nil, "failed to create a device with full adapter limits")
    if device == nil {
        return
    }
    defer gpu.device_release(device)

    layout := gpu.device_create_pipeline_layout(device, {
        immediate_size = 4,
    })
    testing.expect(
        t,
        layout == {},
        "a non-zero immediate_size should require the [Immediates] feature",
    )
    if layout != {} {
        gpu.pipeline_layout_release(layout)
    }

    // Requesting the feature makes the same layout valid.
    descriptor.required_features = []gpu.Feature_Name{.Immediates}
    enabled_device := gpu.adapter_create_device(fixture.adapter, descriptor)
    testing.expect(t, enabled_device != nil, "failed to create a device with [Immediates]")
    if enabled_device == nil {
        return
    }
    defer gpu.device_release(enabled_device)

    enabled_layout := gpu.device_create_pipeline_layout(enabled_device, {
        immediate_size = 4,
    })
    testing.expect(
        t,
        enabled_layout != {},
        "an [Immediates] device should accept a non-zero immediate_size",
    )
    if enabled_layout != {} {
        gpu.pipeline_layout_release(enabled_layout)
    }
}

@(test)
test_vk_pipeline_layout_failed_create_releases_borrows :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    layout := gpu.device_create_bind_group_layout(fixture.device, {})
    testing.expect(t, layout != {}, "failed to create the bind group layout")
    if layout == {} {
        return
    }

    device_impl := gpu.vk_device_get_impl(fixture.device)
    original_create := device_impl.fp.CreatePipelineLayout
    defer device_impl.fp.CreatePipelineLayout = original_create
    device_impl.fp.CreatePipelineLayout = vk_pipeline_layout_fail_create

    pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = []gpu.Bind_Group_Layout{layout},
    })
    testing.expect(
        t,
        pipeline_layout == {},
        "a failed vkCreatePipelineLayout call must return an empty handle",
    )
    if pipeline_layout != {} {
        gpu.pipeline_layout_release(pipeline_layout)
    }

    layout_impl := gpu.vk_bind_group_layout_get_impl(layout)
    testing.expect_value(t, layout_impl.borrows, u32(0))

    // The child layout must still release cleanly after the failed attempt.
    gpu.bind_group_layout_release(layout)
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.bind_group_layouts,
            gpu.unpack_handle(gpu.VK_Bind_Group_Layout_Handle, layout.handle),
        ),
        "a failed pipeline layout must not keep the bind group layout alive",
    )
}

@(test)
test_vk_pipeline_layout_internal_impl_rejects_stale_handles :: proc(t: ^testing.T) {
    testing.expect(
        t,
        gpu.vk_pipeline_layout_get_internal_impl({}) == nil,
        "an empty layout handle must resolve to nil",
    )

    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, layout != {}, "failed to create the pipeline layout")
    if layout == {} {
        return
    }
    gpu.pipeline_layout_release(layout)
    testing.expect(
        t,
        gpu.vk_pipeline_layout_get_internal_impl(layout) == nil,
        "a released layout handle must resolve to nil",
    )
}

@(test)
test_vk_pipeline_layout_label_roundtrip :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    layout := gpu.device_create_pipeline_layout(fixture.device, {
        label = "initial",
    })
    testing.expect(t, layout != {}, "failed to create the pipeline layout")
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)

    testing.expect_value(t, gpu.pipeline_layout_get_label(layout), "initial")
    gpu.pipeline_layout_set_label(layout, "renamed")
    testing.expect_value(t, gpu.pipeline_layout_get_label(layout), "renamed")
}
