#+build !js
package vulkan_tests

// Core
import "core:strings"
import "core:testing"

// Vendor
import vk "vendor:vulkan"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan bind group layout validation, unbounded array
resolution and creation failure cleanup.
*/

/*
Returns a Vulkan failure result so tests can exercise descriptor set layout
creation cleanup without needing a real driver failure.
*/
@(private = "file")
vk_bind_group_layout_fail_create :: proc "system" (
    device: vk.Device,
    create_info: ^vk.DescriptorSetLayoutCreateInfo,
    allocator: ^vk.AllocationCallbacks,
    layout: ^vk.DescriptorSetLayout,
) -> vk.Result {
    return .ERROR_OUT_OF_HOST_MEMORY
}

/*
Creates an instance, adapter and device that enable `required`, or returns
`ok == false` when the adapter does not expose them.
*/
@(private = "file")
vk_bgl_test_make_device :: proc(
    t: ^testing.T,
    required: []gpu.Feature_Name,
) -> (
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
    ok: bool,
) {
    instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {
        return
    }
    adapter = gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        return
    }
    if !gpu.adapter_has_features(adapter, required) {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }

    descriptor := gpu.Device_Descriptor {
        required_features = required,
        required_limits   = gpu.adapter_get_limits(adapter),
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    device = gpu.adapter_create_device(adapter, descriptor)
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    ok = true
    return
}

/*
Releases the instance, adapter and device from `vk_bgl_test_make_device`.
*/
@(private = "file")
vk_bgl_test_destroy_device :: proc(
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
) {
    if device != nil {
        gpu.device_release(device)
    }
    if adapter != {} {
        gpu.adapter_release(adapter)
    }
    if instance != nil {
        gpu.instance_release(instance)
    }
}

@(test)
test_vk_bind_group_layout_failed_create_leaves_no_entry :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    entries := [1]gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Fragment},
            type       = gpu.Sampler_Binding_Layout{},
        },
    }

    // Force vkCreateDescriptorSetLayout to fail and make sure the failed
    // creation leaves neither a table entry nor a registered layout behind.
    original_create := device_impl.fp.CreateDescriptorSetLayout
    defer device_impl.fp.CreateDescriptorSetLayout = original_create
    device_impl.fp.CreateDescriptorSetLayout = vk_bind_group_layout_fail_create

    layouts_before := gpu.dhm_len(&device_impl.bind_group_layouts)
    layout := gpu.device_create_bind_group_layout(fixture.device, {entries = entries[:]})
    testing.expect(t, layout == {}, "a failed vkCreateDescriptorSetLayout call must return {}")
    if layout != {} {
        gpu.bind_group_layout_release(layout)
    }
    testing.expect_value(t, gpu.dhm_len(&device_impl.bind_group_layouts), layouts_before)
}

@(test)
test_vk_bind_group_layout_unbounded_array_resolves_to_device_limit :: proc(t: ^testing.T) {
    required := []gpu.Feature_Name {
        .Texture_Binding_Array,
        .Partially_Bound_Binding_Array,
    }
    instance, adapter, device, ok := vk_bgl_test_make_device(t, required)
    if !ok {
        return
    }
    defer vk_bgl_test_destroy_device(instance, adapter, device)

    limits := gpu.device_get_limits(device)
    if limits.max_binding_array_elements_per_shader_stage == 0 ||
       limits.max_binding_array_sampler_elements_per_shader_stage == 0 {
        return
    }

    entries := [2]gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Compute},
            type       = gpu.Texture_Binding_Layout{},
            count      = gpu.BINDING_ARRAY_UNBOUNDED,
        },
        {
            binding    = 1,
            visibility = {.Compute},
            type       = gpu.Sampler_Binding_Layout{},
            count      = gpu.BINDING_ARRAY_UNBOUNDED,
        },
    }
    layout := gpu.device_create_bind_group_layout(device, {entries = entries[:]})
    testing.expect(t, layout != {}, "failed to create the unbounded binding array layout")
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    // Every unbounded entry resolves to the device limit clamped to the
    // backend's fixed descriptor capacity.
    layout_impl := gpu.vk_bind_group_layout_get_impl(layout)
    testing.expect_value(t, len(layout_impl.binding_map), 2)
    expected_texture := min(limits.max_binding_array_elements_per_shader_stage, u32(4096))
    expected_sampler := min(limits.max_binding_array_sampler_elements_per_shader_stage, u32(4096))
    testing.expect_value(t, layout_impl.binding_map[0].key, u32(0))
    testing.expect_value(t, layout_impl.binding_map[0].binding_array_size, expected_texture)
    testing.expect_value(t, layout_impl.binding_map[1].key, u32(1))
    testing.expect_value(t, layout_impl.binding_map[1].binding_array_size, expected_sampler)
}

@(test)
test_vk_bind_group_layout_array_count_overflow_rejected :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_record_error,
    }
    device := gpu.adapter_create_device(fixture.adapter, descriptor)
    if device == nil {
        return
    }
    defer gpu.device_release(device)

    // Two array counts that sum to 2^32 must not wrap back under the stage
    // budget and slip past validation.
    entries := [2]gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Fragment},
            type       = gpu.Sampler_Binding_Layout{},
            count      = 0x8000_0000,
        },
        {
            binding    = 1,
            visibility = {.Fragment},
            type       = gpu.Sampler_Binding_Layout{},
            count      = 0x8000_0000,
        },
    }
    vk_test_error_message = ""
    layout := gpu.device_create_bind_group_layout(device, {entries = entries[:]})
    testing.expect(t, layout == {}, "overflowing array counts must be rejected")
    if layout != {} {
        gpu.bind_group_layout_release(layout)
    }
    testing.expectf(
        t,
        strings.contains(
            vk_test_error_message,
            "too many sampler binding array elements for a shader stage",
        ),
        "the wrapped binding-array budget should still be reported: %s",
        vk_test_error_message,
    )
}

@(test)
test_vk_bind_group_layout_stage_visibility_requires_feature :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_record_error,
    }
    device := gpu.adapter_create_device(fixture.adapter, descriptor)
    if device == nil {
        return
    }
    defer gpu.device_release(device)

    // This device enables none of the optional pipeline features, so
    // task/mesh and ray tracing visibility must be refused.
    mesh_entries := [1]gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Mesh},
            type       = gpu.Buffer_Binding_Layout{type = .Uniform},
        },
    }
    vk_test_error_message = ""
    mesh_layout := gpu.device_create_bind_group_layout(device, {
        entries = mesh_entries[:],
    })
    testing.expect(t, mesh_layout == {}, "mesh visibility without Mesh_Shader must be rejected")
    if mesh_layout != {} {
        gpu.bind_group_layout_release(mesh_layout)
    }
    testing.expectf(
        t,
        strings.contains(vk_test_error_message, "Mesh_Shader"),
        "mesh visibility should report the missing feature: %s",
        vk_test_error_message,
    )

    ray_entries := [1]gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Ray_Generation},
            type       = gpu.Buffer_Binding_Layout{type = .Uniform},
        },
    }
    vk_test_error_message = ""
    ray_layout := gpu.device_create_bind_group_layout(device, {
        entries = ray_entries[:],
    })
    testing.expect(
        t,
        ray_layout == {},
        "ray tracing visibility without Ray_Tracing_Pipelines must be rejected",
    )
    if ray_layout != {} {
        gpu.bind_group_layout_release(ray_layout)
    }
    testing.expectf(
        t,
        strings.contains(vk_test_error_message, "Ray_Tracing_Pipelines"),
        "ray tracing visibility should report the missing feature: %s",
        vk_test_error_message,
    )
}

@(test)
test_vk_bind_group_layout_internal_impl_rejects_stale_handles :: proc(t: ^testing.T) {
    testing.expect(
        t,
        gpu.vk_bind_group_layout_get_internal_impl({}) == nil,
        "an empty layout handle must resolve to nil",
    )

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
    gpu.bind_group_layout_release(layout)
    testing.expect(
        t,
        gpu.vk_bind_group_layout_get_internal_impl(layout) == nil,
        "a released layout handle must resolve to nil",
    )
}

@(test)
test_vk_bind_group_layout_label_roundtrip :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    layout := gpu.device_create_bind_group_layout(fixture.device, {
        label = "initial",
    })
    testing.expect(t, layout != {}, "failed to create the bind group layout")
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    testing.expect_value(t, gpu.bind_group_layout_get_label(layout), "initial")
    gpu.bind_group_layout_set_label(layout, "renamed")
    testing.expect_value(t, gpu.bind_group_layout_get_label(layout), "renamed")
}
