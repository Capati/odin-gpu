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
Regression tests for the Vulkan descriptor pool allocator: pool teardown with
live sets and the reset/replace fallback for fragmented pools.
*/

/*
Returns a fragmentation error so tests can exercise the allocator's pool
reset and replacement paths without needing a real driver failure.
*/
@(private = "file")
vk_descriptor_test_fail_allocate :: proc "system" (
    device: vk.Device,
    allocate_info: ^vk.DescriptorSetAllocateInfo,
    descriptor_sets: [^]vk.DescriptorSet,
) -> vk.Result {
    return .ERROR_FRAGMENTED_POOL
}

/*
Creates a raw descriptor set layout with one uniform buffer binding.
*/
@(private = "file")
vk_descriptor_test_make_layout :: proc(device: gpu.Device) -> vk.DescriptorSetLayout {
    device_impl := gpu.vk_device_get_impl(device)
    binding := vk.DescriptorSetLayoutBinding {
        binding         = 0,
        descriptorType  = .UNIFORM_BUFFER,
        descriptorCount = 1,
        stageFlags      = {.VERTEX},
    }
    create_info := vk.DescriptorSetLayoutCreateInfo {
        sType        = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        bindingCount = 1,
        pBindings    = &binding,
    }
    raw_layout: vk.DescriptorSetLayout
    result := device_impl.fp.CreateDescriptorSetLayout(
        device_impl.vk_device,
        &create_info,
        nil,
        &raw_layout,
    )
    if result != .SUCCESS {
        return {}
    }
    return raw_layout
}

@(test)
test_vk_descriptor_allocator_destroy_all_drops_live_sets :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    raw_layout := vk_descriptor_test_make_layout(fixture.device)
    testing.expect(t, raw_layout != {}, "failed to create the raw descriptor set layout")
    if raw_layout == {} {
        return
    }
    defer device_impl.fp.DestroyDescriptorSetLayout(device_impl.vk_device, raw_layout, nil)

    layout := gpu.VK_Descriptor_Layout_Info {
        raw        = raw_layout,
        desc_count = {uniform_buffer = 1},
    }
    allocator: gpu.VK_Descriptor_Allocator
    gpu.vk_descriptor_allocator_init(&allocator, fixture.device, 0, context.allocator)
    defer gpu.vk_descriptor_allocator_uninit(&allocator)
    gpu.vk_descriptor_allocator_register_layout(&allocator, layout)

    // Leave the set allocated: destroy_all must still drop the pool.
    set := gpu.vk_descriptor_allocator_alloc(&allocator, layout)
    testing.expect(t, set.raw != {}, "failed to allocate a descriptor set")
    if set.raw == {} {
        return
    }

    gpu.vk_descriptor_allocator_destroy_all(&allocator)
    testing.expect_value(t, len(allocator.buckets), 0)
    testing.expect_value(t, allocator.update_after_bind, u32(0))
}

@(test)
test_vk_descriptor_allocator_replaces_fragmented_empty_pool :: proc(t: ^testing.T) {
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

    device_impl := gpu.vk_device_get_impl(device)
    raw_layout := vk_descriptor_test_make_layout(device)
    testing.expect(t, raw_layout != {}, "failed to create the raw descriptor set layout")
    if raw_layout == {} {
        return
    }
    defer device_impl.fp.DestroyDescriptorSetLayout(device_impl.vk_device, raw_layout, nil)

    layout := gpu.VK_Descriptor_Layout_Info {
        raw        = raw_layout,
        desc_count = {uniform_buffer = 1},
    }
    allocator: gpu.VK_Descriptor_Allocator
    gpu.vk_descriptor_allocator_init(&allocator, device, 0, context.allocator)
    defer gpu.vk_descriptor_allocator_uninit(&allocator)
    gpu.vk_descriptor_allocator_register_layout(&allocator, layout)
    defer gpu.vk_descriptor_allocator_unregister_layout(&allocator, layout)

    // Fail every allocation so the empty pool is reset, replaced in place and
    // then reported as exhausted.
    original_allocate := device_impl.fp.AllocateDescriptorSets
    defer device_impl.fp.AllocateDescriptorSets = original_allocate
    device_impl.fp.AllocateDescriptorSets = vk_descriptor_test_fail_allocate

    vk_test_error_message = ""
    failed := gpu.vk_descriptor_allocator_alloc(&allocator, layout)
    testing.expect(t, failed.raw == {}, "fragmented allocations must fail")
    testing.expectf(
        t,
        strings.contains(vk_test_error_message, "replacement pool"),
        "the replacement pool failure should be reported: %s",
        vk_test_error_message,
    )

    // The replacement pool took the empty pool's slot and counts as fully
    // available again.
    key := gpu.vk_bind_group_layout_bucket_key(layout)
    bucket := &allocator.buckets[key]
    testing.expect_value(t, len(bucket.pools), 1)
    testing.expect_value(t, bucket.allocated_sets, u32(0))
    testing.expect_value(t, bucket.pools[0].available, bucket.pools[0].capacity)
    testing.expect_value(t, bucket.available_sets, bucket.pools[0].capacity)

    // With the driver restored, the replacement pool serves allocations.
    device_impl.fp.AllocateDescriptorSets = original_allocate
    set := gpu.vk_descriptor_allocator_alloc(&allocator, layout)
    testing.expect(t, set.raw != {}, "the replacement pool should serve allocations")
    if set.raw != {} {
        gpu.vk_descriptor_allocator_free(&allocator, set)
    }
    testing.expect_value(t, bucket.allocated_sets, u32(0))
    testing.expect_value(t, bucket.pools[0].available, bucket.pools[0].capacity)
}
