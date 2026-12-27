#+build !js
package vulkan_tests

// Core
import "core:math"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

// Vendor
import vk "vendor:vulkan"

// Local
import gpu "../../gpu"

// Backend tests that need a live Vulkan device, plus cache bookkeeping that
// does not. Device-backed tests return quietly when no Vulkan adapter exists.

VK_Test_Fixture :: struct {
    instance: gpu.Instance,
    adapter:  gpu.Adapter,
    device:   gpu.Device,
}

vk_test_swallow_error :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {}

vk_test_fixture :: proc() -> (VK_Test_Fixture, bool) {
    fixture: VK_Test_Fixture
    fixture.instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if fixture.instance == nil {
        return fixture, false
    }
    fixture.adapter = gpu.instance_create_adapter(fixture.instance, {})
    if fixture.adapter == {} {
        gpu.instance_release(fixture.instance)
        return fixture, false
    }
    descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    fixture.device = gpu.adapter_create_device(fixture.adapter, descriptor)
    if fixture.device == nil {
        gpu.adapter_release(fixture.adapter)
        gpu.instance_release(fixture.instance)
        return fixture, false
    }
    return fixture, true
}

vk_test_fixture_destroy :: proc(fixture: VK_Test_Fixture) {
    if fixture.device != nil {
        gpu.device_release(fixture.device)
    }
    if fixture.adapter != {} {
        gpu.adapter_release(fixture.adapter)
    }
    if fixture.instance != nil {
        gpu.instance_release(fixture.instance)
    }
}

VK_Test_Pop_Error :: struct {
    status:      gpu.Pop_Error_Scope_Status,
    type:        gpu.Error_Type,
    message_buf: [256]u8,
    message_len: int,
}

VK_Test_Lost_State :: struct {
    calls:       int,
    reason:      gpu.Device_Lost_Reason,
    message_buf: [128]u8,
    message_len: int,
}

vk_test_lost_callback :: proc "contextless" (
    device: ^gpu.Device,
    reason: gpu.Device_Lost_Reason,
    message: string,
    userdata1, userdata2: rawptr,
) {
    state := cast(^VK_Test_Lost_State)userdata1
    state.calls += 1
    state.reason = reason
    n := min(len(message), len(state.message_buf))
    for i in 0 ..< n {
        state.message_buf[i] = message[i]
    }
    state.message_len = n
}

vk_test_error_pop_callback :: proc "contextless" (
    status: gpu.Pop_Error_Scope_Status,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    result := cast(^VK_Test_Pop_Error)userdata1
    result.status = status
    result.type = type
    n := min(len(message), len(result.message_buf))
    for i in 0 ..< n {
        result.message_buf[i] = message[i]
    }
    result.message_len = n
}

vk_test_pop_error_scope :: proc(device: gpu.Device) -> VK_Test_Pop_Error {
    result: VK_Test_Pop_Error
    info := gpu.Pop_Error_Scope_Callback_Info {
        callback  = vk_test_error_pop_callback,
        userdata1 = &result,
    }
    _ = gpu.device_pop_error_scope(device, info)
    return result
}

vk_test_pop_error_message :: proc(result: ^VK_Test_Pop_Error) -> string {
    return string(result.message_buf[:result.message_len])
}

@(test)
test_vk_descriptor_allocator_reuses_pools :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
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
    testing.expect_value(t, result, vk.Result.SUCCESS)
    if result != .SUCCESS {
        return
    }
    defer device_impl.fp.DestroyDescriptorSetLayout(device_impl.vk_device, raw_layout, nil)

    layout := gpu.VK_Descriptor_Layout_Info {
        raw = raw_layout,
        desc_count = {uniform_buffer = 1},
    }
    allocator: gpu.VK_Descriptor_Allocator
    gpu.vk_descriptor_allocator_init(&allocator, fixture.device, 0, context.allocator)
    defer gpu.vk_descriptor_allocator_uninit(&allocator)
    gpu.vk_descriptor_allocator_register_layout(&allocator, layout)
    defer gpu.vk_descriptor_allocator_unregister_layout(&allocator, layout)

    key := gpu.vk_bind_group_layout_bucket_key(layout)
    bucket := &allocator.buckets[key]
    pools_before := len(bucket.pools)
    capacity := bucket.pools[0].capacity
    testing.expect_value(t, pools_before, 1)

    first := gpu.vk_descriptor_allocator_alloc(&allocator, layout)
    testing.expect_value(t, bucket.allocated_sets, 1)
    gpu.vk_descriptor_allocator_free(&allocator, first)
    testing.expect_value(t, bucket.allocated_sets, 0)
    testing.expect_value(t, bucket.available_sets, capacity)

    second := gpu.vk_descriptor_allocator_alloc(&allocator, layout)
    testing.expect_value(t, len(bucket.pools), pools_before)
    testing.expect_value(t, second.pool_index, first.pool_index)
    gpu.vk_descriptor_allocator_free(&allocator, second)
    testing.expect_value(t, bucket.pools[0].allocs_since_reset, u32(2))

    // After a full capacity worth of allocation churn, freeing the pool's
    // last set should reset it proactively without recreating pools.
    for _ in 0 ..< int(capacity) - 2 {
        set := gpu.vk_descriptor_allocator_alloc(&allocator, layout)
        testing.expect_value(t, set.pool_index, 0)
        gpu.vk_descriptor_allocator_free(&allocator, set)
    }
    testing.expect_value(t, len(bucket.pools), pools_before)
    testing.expect_value(t, bucket.pools[0].allocs_since_reset, u32(0))
    testing.expect_value(t, bucket.pools[0].available, capacity)
    testing.expect_value(t, bucket.available_sets, capacity)
}

@(test)
test_vk_adapter_cooperative_matrix_gating :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    adapter_impl := gpu.vk_adapter_get_impl(fixture.adapter)
    supported := gpu.adapter_has_feature(fixture.adapter, .Cooperative_Matrix)
    if !supported {
        testing.expect_value(t, len(adapter_impl.cooperative_matrix_properties), 0)
        return
    }
    testing.expect(
        t,
        adapter_impl.vk_properties.apiVersion >= vk.API_VERSION_1_3,
        "cooperative matrix requires Vulkan 1.3+",
    )
    testing.expect(
        t,
        len(adapter_impl.cooperative_matrix_properties) > 0,
        "advertised cooperative matrix must expose a usable configuration",
    )
    if !gpu.adapter_has_feature(fixture.adapter, .Shader_F16) {
        for property in adapter_impl.cooperative_matrix_properties {
            testing.expect(
                t,
                property.AType != .FLOAT16 &&
                property.BType != .FLOAT16 &&
                property.CType != .FLOAT16 &&
                property.ResultType != .FLOAT16,
                "f16 cooperative matrix configurations require Shader_F16",
            )
        }
    }
}

@(test)
test_vk_passthrough_subgroup_size_validation :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    full_entry := gpu.Passthrough_Shader_Entry_Point {
        name           = "main",
        workgroup_size = {128, 1, 1},
        subgroup_size  = gpu.SUBGROUP_SIZE_FULL,
    }
    module := gpu.device_create_shader_module_spirv(fixture.device, {
        source       = COMPUTE_TEST_SPIRV,
        entry_points = []gpu.Passthrough_Shader_Entry_Point{full_entry},
    })
    testing.expect(
        t,
        module == {},
        "subgroup size control must be rejected without the [Subgroup_Size_Control] feature",
    )
    if module != {} {
        gpu.shader_module_release(module)
    }

    auto_entry := full_entry
    auto_entry.subgroup_size = gpu.SUBGROUP_SIZE_AUTO
    module = gpu.device_create_shader_module_spirv(fixture.device, {
        source       = COMPUTE_TEST_SPIRV,
        entry_points = []gpu.Passthrough_Shader_Entry_Point{auto_entry},
    })
    testing.expect(t, module != {}, "Auto subgroup size metadata should not require the feature")
    if module != {} {
        gpu.shader_module_release(module)
    }

    if !gpu.adapter_has_feature(fixture.adapter, .Subgroup_Size_Control) {
        return
    }
    device_descriptor := gpu.Device_Descriptor {
        required_features = {.Subgroup_Size_Control},
        required_limits   = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    device_descriptor.uncaptured_error_callback_info = {
        callback = vk_test_record_error,
    }
    device := gpu.adapter_create_device(fixture.adapter, device_descriptor)
    if device == nil {
        return
    }
    defer gpu.device_release(device)

    adapter_impl := gpu.vk_adapter_get_impl(fixture.adapter)
    subgroup_props, have_subgroup_props := adapter_impl.vk_properties.subgroup_size_control.?
    if !have_subgroup_props {
        return
    }
    min_size := subgroup_props.minSubgroupSize
    max_size := subgroup_props.maxSubgroupSize

    vk_test_error_message = ""
    conflicting := [2]gpu.Passthrough_Shader_Entry_Point {
        full_entry,
        auto_entry,
    }
    module = gpu.device_create_shader_module_spirv(device, {
        source       = COMPUTE_TEST_SPIRV,
        entry_points = conflicting[:],
    })
    testing.expectf(
        t,
        module == {} && strings.contains(vk_test_error_message, "different subgroup sizes"),
        "conflicting subgroup sizes should be rejected: %s",
        vk_test_error_message,
    )
    if module != {} {
        gpu.shader_module_release(module)
    }

    for bad_size in ([4]u32{min_size / 2, max_size * 2, 3, 0}) {
        vk_test_error_message = ""
        bad_entry := full_entry
        bad_entry.subgroup_size = gpu.subgroup_size_fixed(bad_size)
        module = gpu.device_create_shader_module_spirv(device, {
            source       = COMPUTE_TEST_SPIRV,
            entry_points = []gpu.Passthrough_Shader_Entry_Point{bad_entry},
        })
        testing.expectf(
            t,
            module == {} && strings.contains(vk_test_error_message, "power of two"),
            "fixed subgroup size %d should be rejected: %s",
            bad_size,
            vk_test_error_message,
        )
        if module != {} {
            gpu.shader_module_release(module)
        }
    }

    vk_test_error_message = ""
    bad_workgroup := full_entry
    bad_workgroup.workgroup_size = {max_size + 1, 1, 1}
    module = gpu.device_create_shader_module_spirv(device, {
        source       = COMPUTE_TEST_SPIRV,
        entry_points = []gpu.Passthrough_Shader_Entry_Point{bad_workgroup},
    })
    testing.expectf(
        t,
        module == {} && strings.contains(vk_test_error_message, "non-zero multiple"),
        "non-multiple workgroup size should be rejected: %s",
        vk_test_error_message,
    )
    if module != {} {
        gpu.shader_module_release(module)
    }

    // Valid metadata is stored and translated into stage create flags.
    vk_test_error_message = ""
    fixed_entry := full_entry
    fixed_entry.workgroup_size = {max_size, 1, 1}
    fixed_entry.subgroup_size = gpu.subgroup_size_fixed(max_size)
    raw_module := gpu.device_create_shader_module_spirv(device, {
        source       = COMPUTE_TEST_SPIRV,
        entry_points = []gpu.Passthrough_Shader_Entry_Point{fixed_entry},
    })
    testing.expectf(
        t,
        raw_module != {},
        "valid passthrough subgroup metadata was rejected: %s",
        vk_test_error_message,
    )
    if raw_module == {} {
        return
    }
    defer gpu.shader_module_release(raw_module)

    options, options_ok := gpu.vk_subgroup_stage_options(device, raw_module, "main", .Compute, {})
    testing.expect(t, options_ok, "fixed subgroup stage options should validate")
    testing.expect(t, options.required_size == max_size, "fixed size should be propagated")
    testing.expect(t, options.flags == {.REQUIRE_FULL_SUBGROUPS})

    full_entry_for_pipeline := full_entry
    full_entry_for_pipeline.workgroup_size = {max_size, 1, 1}
    full_module := gpu.device_create_shader_module_spirv(device, {
        source       = COMPUTE_TEST_SPIRV,
        entry_points = []gpu.Passthrough_Shader_Entry_Point{full_entry_for_pipeline},
    })
    testing.expectf(
        t,
        full_module != {},
        "valid full-subgroup metadata was rejected: %s",
        vk_test_error_message,
    )
    if full_module != {} {
        defer gpu.shader_module_release(full_module)
        full_options, full_ok := gpu.vk_subgroup_stage_options(
            device,
            full_module,
            "main",
            .Compute,
            {},
        )
        testing.expect(t, full_ok, "full subgroup stage options should validate")
        testing.expect(
            t,
            full_options.flags == {.REQUIRE_FULL_SUBGROUPS, .ALLOW_VARYING_SUBGROUP_SIZE},
        )
        testing.expect_value(t, full_options.required_size, u32(0))
    }

    vk_test_error_message = ""
    _, unsupported_ok := gpu.vk_subgroup_stage_options(device, raw_module, "main", .Vertex, {})
    testing.expectf(
        t,
        !unsupported_ok && strings.contains(vk_test_error_message, "not supported"),
        "fixed subgroup size should be rejected in vertex stage: %s",
        vk_test_error_message,
    )
}

@(test)
test_vk_fence_bookkeeping :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    for kind in ([2]gpu.VK_Fence_Kind{.Fence_Pool, .Timeline_Semaphore}) {
        fence: gpu.VK_Fence
        gpu.vk_fence_init(&fence, fixture.device, kind)
        testing.expect_value(t, gpu.vk_fence_get_value(&fence), u64(0))

        signals: gpu.VK_Semaphore_List
        signals.mode = .Signal
        raw := gpu.vk_fence_arm_submission(&fence, 1, &signals)

        if kind == .Fence_Pool {
            testing.expect(t, raw != {}, "the pool arm should return a VkFence")
            testing.expect_value(t, len(fence.active), 1)
            testing.expect_value(t, fence.active[0].value, u64(1))
            testing.expect_value(t, gpu.vk_fence_get_value(&fence), u64(0))
        } else {
            testing.expect(t, raw == {}, "the timeline arm signals a semaphore")
            testing.expect_value(t, len(signals.semaphores), 1)
            testing.expect_value(t, signals.values[0], u64(1))
            testing.expect_value(t, signals.semaphores[0], fence.timeline)
        }
        gpu.vk_fence_destroy(&fence)
    }
}

@(test)
test_vk_framebuffer_cache_insert_semantics :: proc(t: ^testing.T) {
    device_impl := new(gpu.VK_Device_Impl)
    defer free(device_impl)
    buf := &device_impl.submitter.buffers[0]
    buf.framebuffer_cache.allocator = context.allocator
    defer delete(buf.framebuffer_cache)

    key := gpu.VK_Framebuffer_Key{}
    first := gpu.VK_Framebuffer_Cache {
        key            = key,
        vk_framebuffer = vk.Framebuffer(uintptr(0x1000)),
    }
    second := gpu.VK_Framebuffer_Cache {
        key            = key,
        vk_framebuffer = vk.Framebuffer(uintptr(0x2000)),
    }

    result, inserted := gpu.vk_framebuffer_cache_insert_if_absent(device_impl, buf, &first)
    testing.expect(t, inserted, "first insertion should win")
    testing.expect_value(t, result, first.vk_framebuffer)

    result, inserted = gpu.vk_framebuffer_cache_insert_if_absent(device_impl, buf, &second)
    testing.expect(t, !inserted, "an equivalent key should not replace the entry")
    testing.expect_value(t, result, first.vk_framebuffer)

    idle := buf.framebuffer_cache[key]
    idle.idle_resets = 5
    buf.framebuffer_cache[key] = idle
    cached, found := gpu.vk_framebuffer_cache_lookup(device_impl, buf, &key)
    testing.expect(t, found, "the inserted key should be found")
    testing.expect_value(t, cached, first.vk_framebuffer)
    testing.expect_value(t, buf.framebuffer_cache[key].idle_resets, u8(0))
    testing.expect_value(t, len(buf.framebuffer_cache), 1)
}

@(test)
test_vk_framebuffer_cache_eviction :: proc(t: ^testing.T) {
    device_impl := new(gpu.VK_Device_Impl)
    defer free(device_impl)
    buf := &device_impl.submitter.buffers[0]
    buf.framebuffer_cache.allocator = context.allocator
    defer delete(buf.framebuffer_cache)

    removed_view := gpu.new_handle_packed(gpu.Texture_View, gpu.Device(nil), gpu.Handle_Packed(1))
    other_view := gpu.new_handle_packed(gpu.Texture_View, gpu.Device(nil), gpu.Handle_Packed(2))

    removed_key := gpu.VK_Framebuffer_Key {
        width            = 1,
        height           = 1,
        attachment_count = 1,
    }
    removed_key.texture_views[0].texture_view = removed_view
    other_key := gpu.VK_Framebuffer_Key {
        width            = 2,
        height           = 2,
        attachment_count = 1,
    }
    other_key.texture_views[0].texture_view = other_view

    buf.framebuffer_cache[removed_key] = {
        key            = removed_key,
        vk_framebuffer = vk.Framebuffer(uintptr(0x1000)),
    }
    buf.framebuffer_cache[other_key] = {
        key            = other_key,
        vk_framebuffer = vk.Framebuffer(uintptr(0x2000)),
    }

    matched: [dynamic]vk.Framebuffer
    matched.allocator = context.allocator
    defer delete(matched)
    gpu.vk_framebuffer_cache_remove_view(device_impl, removed_view, &matched)

    testing.expect_value(t, len(matched), 1)
    testing.expect_value(t, matched[0], vk.Framebuffer(uintptr(0x1000)))
    testing.expect_value(t, len(buf.framebuffer_cache), 1)
    _, removed_still_cached := buf.framebuffer_cache[removed_key]
    _, other_still_cached := buf.framebuffer_cache[other_key]
    testing.expect(t, !removed_still_cached, "the evicted view's entry should be removed")
    testing.expect(t, other_still_cached, "an unrelated view's entry should stay cached")
}

@(test)
test_vk_render_pass_cache_is_bounded :: proc(t: ^testing.T) {
    device_impl := new(gpu.VK_Device_Impl)
    defer free(device_impl)
    device_impl.render_pass_cache.allocator = context.allocator
    defer delete(device_impl.render_pass_cache)

    for i in 0 ..< gpu.VK_RENDER_PASS_CACHE_MAX + 1 {
        key := gpu.VK_Render_Pass_Key {
            sample_count = u32(i + 1),
        }
        _, inserted, evicted := gpu.vk_render_pass_cache_insert_if_absent(
            device_impl,
            &key,
            vk.RenderPass(uintptr(0x1000 + i)),
        )
        testing.expect(t, inserted, "a new key should insert")
        if i < gpu.VK_RENDER_PASS_CACHE_MAX {
            testing.expect_value(t, evicted, vk.RenderPass{})
        } else {
            testing.expect(t, evicted != {}, "the cache must evict once it exceeds its bound")
        }
    }
    testing.expect_value(t, len(device_impl.render_pass_cache), gpu.VK_RENDER_PASS_CACHE_MAX)
    testing.expect_value(t, device_impl.render_pass_cache_order_len, gpu.VK_RENDER_PASS_CACHE_MAX)
}

@(test)
test_vk_barrier_batching :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    buffers: [4]gpu.Buffer
    for &buffer in buffers {
        buffer = gpu.device_create_buffer(fixture.device, {
            size  = 256,
            usage = {.Copy_Dst, .Uniform},
        })
        testing.expect(t, buffer != {}, "failed to create a barrier test buffer")
    }
    defer for buffer in buffers {
        if buffer != {} {
            gpu.buffer_release(buffer)
        }
    }

    record :: proc(device: gpu.Device, buffers: []gpu.Buffer) -> u64 {
        device_impl := gpu.vk_device_get_impl(device)
        transitions := make([]gpu.Buffer_State_Transition, len(buffers), context.temp_allocator)
        for buffer, index in buffers {
            transitions[index] = {
                buffer = buffer,
                from   = gpu.BUFFER_USES_UNIFORM,
                to     = gpu.BUFFER_USES_COPY_DST,
            }
        }

        before := device_impl.barrier_calls
        encoder := gpu.device_create_command_encoder(device)
        gpu._command_encoder_transition_buffers(encoder, transitions)
        command_buffer := gpu.command_encoder_finish(encoder)
        if command_buffer != {} {
            gpu.command_buffer_release(command_buffer)
        }
        gpu.command_encoder_release(encoder)
        return device_impl.barrier_calls - before
    }

    single_calls := record(fixture.device, buffers[0:1])
    many_calls := record(fixture.device, buffers[:])
    testing.expect(t, single_calls > 0, "a transition request must emit a barrier")
    testing.expect_value(t, many_calls, single_calls)
}

@(test)
test_vk_surface_view_formats_srgb_only :: proc(t: ^testing.T) {
    base := gpu.Texture_Format.RGBA8_Unorm
    testing.expect(
        t,
        gpu.vk_surface_view_formats_valid(base, nil),
        "no view formats must be valid",
    )
    testing.expect(
        t,
        gpu.vk_surface_view_formats_valid(base, []gpu.Texture_Format{base}),
        "the base format may repeat",
    )
    testing.expect(
        t,
        gpu.vk_surface_view_formats_valid(base, []gpu.Texture_Format{.RGBA8_Unorm_Srgb}),
        "the sRGB variant is the allowed surface view format",
    )
    testing.expect(
        t,
        !gpu.vk_surface_view_formats_valid(base, []gpu.Texture_Format{.RGBA8_Snorm}),
        "a non-sRGB variant is not a legal surface view format",
    )
}

@(test)
test_vk_new_advertised_features_create_devices :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    features := []gpu.Feature_Name {
        .Ray_Tracing_Pipelines,
        .Ray_Hit_Vertex_Return,
        .Extended_Acceleration_Structure_Vertex_Formats,
        .Mesh_Shader,
        .Mesh_Shader_Points,
        .Mesh_Shader_Multiview,
        .Vulkan_External_Memory_Fd,
        .Vulkan_External_Memory_Win32,
        .Vulkan_External_Memory_Dma_Buf,
        .Vulkan_Google_Display_Timing,
        .Conservative_Rasterization,
        .Multi_Draw_Indirect_Count,
    }

    for feature in features {
        if !gpu.adapter_has_feature(fixture.adapter, feature) {
            continue
        }
        descriptor := gpu.Device_Descriptor {
            required_features = []gpu.Feature_Name{feature},
            required_limits   = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        }
        descriptor.uncaptured_error_callback_info = {
            callback = vk_test_swallow_error,
        }
        device := gpu.adapter_create_device(fixture.adapter, descriptor)
        testing.expectf(
            t,
            device != nil,
            "advertised feature %v could not create a device",
            feature,
        )
        if device != nil {
            gpu.device_release(device)
        }
    }
}

@(test)
test_vk_device_label_self_assignment :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    gpu.device_set_label(fixture.device, "self-assigned-device")
    current := gpu.device_get_label(fixture.device)
    gpu.device_set_label(fixture.device, current)
    testing.expect_value(t, gpu.device_get_label(fixture.device), "self-assigned-device")
}

@(test)
test_vk_device_lost_callback_reports_reason_and_message :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    state: VK_Test_Lost_State
    descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.lost_callback_info = {
        callback  = vk_test_lost_callback,
        userdata1 = &state,
    }
    device := gpu.adapter_create_device(fixture.adapter, descriptor)
    if device == nil {
        return
    }
    defer gpu.device_release(device)

    future := gpu.device_get_lost_future(device)
    testing.expect(t, future.id != 0, "the lost future was not registered")
    gpu.vk_device_note_lost(device, .Unknown, "test device loss")

    testing.expect_value(t, state.calls, 1)
    testing.expect_value(t, state.reason, gpu.Device_Lost_Reason.Unknown)
    testing.expect_value(t, string(state.message_buf[:state.message_len]), "test device loss")
}

@(test)
test_vk_queue_write_buffer_host_visible_direct :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16,
    })
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    values := [4]u32{11, 22, 33, 44}
    gpu.queue_write_buffer_raw(
        gpu.device_get_queue(fixture.device),
        buffer,
        0,
        rawptr(&values[0]),
        uint(size_of(values)),
    )

    // A staged write is only copied by the next submission, so reading before
    // any submit proves the host-visible direct path ran.
    future := gpu.buffer_map_async(buffer, .Read, 0, 16, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(fixture.instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "the readback mapping did not resolve")

    ptr := gpu.buffer_get_const_mapped_range(buffer, 0, 16)
    testing.expect(t, ptr != nil, "the readback mapping is empty")
    if ptr != nil {
        readback := cast([^]u32)ptr
        for value, index in values {
            testing.expectf(
                t,
                readback[index] == value,
                "host-visible write mismatch at %d: got %d, want %d",
                index,
                readback[index],
                value,
            )
        }
    }
}

// The synchronous form must give the same guarantee as `buffer_map_async`: a
// read mapping observes work already submitted against the buffer. Without it
// the mapping hands back host memory before the queued copy has landed, and the
// reader sees whatever was there before.
//
// The transfer has to be device-side - a staged `queue_write_buffer` into a
// host-visible buffer takes the direct-write path and would show the right bytes
// either way. The image is large enough that the queue is still busy when the
// mapping is requested; `still_busy` reports whether that held, so a failure
// says whether the run had anything to prove.
@(test)
test_vk_buffer_map_sync_observes_queued_copies :: proc(t: ^testing.T) {
    MAP_SYNC_COPY_SIZE :: 2048

    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    if queue == {} {
        return
    }
    defer gpu.queue_release(queue)

    size := MAP_SYNC_COPY_SIZE
    row_bytes := u32(size * 4)
    extent := gpu.Extent_3D {
        width                 = u32(size),
        height                = u32(size),
        depth_or_array_layers = 1,
    }

    texture := gpu.device_create_texture(fixture.device, {
        usage  = {.Copy_Src, .Copy_Dst},
        size   = extent,
        format = .RGBA8_Unorm,
    })
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    pixels := make([]u8, int(row_bytes) * size)
    defer delete(pixels)
    for index in 0 ..< len(pixels) {
        pixels[index] = u8(index % 251)
    }

    gpu.queue_write_texture(
        queue,
        {texture = texture},
        pixels,
        {bytes_per_row = row_bytes, rows_per_image = u32(size)},
        extent,
    )

    buffer_size := u64(row_bytes) * u64(size)
    buffer := gpu.device_create_buffer(fixture.device, {
            usage = {.Map_Read, .Copy_Dst},
            size  = buffer_size,
        })
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    gpu.command_encoder_copy_texture_to_buffer(encoder, {texture = texture}, {
            buffer = buffer,
            layout = {offset = 0, bytes_per_row = row_bytes, rows_per_image = u32(size)},
        }, extent)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if command_buffer == {} {
        return
    }
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)

    still_busy := !gpu.device_poll(fixture.device, false, nil)

    // No explicit wait, no poll on this path: `buffer_map_sync` owns the ordering.
    ptr := gpu.buffer_map_sync(buffer, .Read, 0, uint(buffer_size))
    testing.expect(t, ptr != nil, "the readback mapping is empty")
    if ptr == nil {
        return
    }
    defer gpu.buffer_unmap(buffer)

    source := cast([^]u8)ptr
    samples := [?]int{0, 1, 2, 3, 255, 4096, len(pixels) / 2, len(pixels) - 1}
    for sample in samples {
        testing.expectf(
            t,
            source[sample] == pixels[sample],
            "map_sync readback mismatch at byte %d (queue busy at map: %v): got %d, want %d",
            sample,
            still_busy,
            source[sample],
            pixels[sample],
        )
    }
}

@(test)
test_vk_staging_buffer_host_memory_and_roundtrip :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    staging := gpu.device_create_buffer(fixture.device, {
        label = "host-only staging",
        size  = 64,
        usage = {.Map_Write, .Copy_Src},
    })
    readback := gpu.device_create_buffer(fixture.device, {
        label = "cached readback",
        size  = 64,
        usage = {.Map_Read, .Copy_Dst},
    })
    defer if staging != {} {gpu.buffer_release(staging)}
    defer if readback != {} {gpu.buffer_release(readback)}
    testing.expect(t, staging != {} && readback != {}, "failed to create staging/readback buffers")
    if staging == {} || readback == {} {
        return
    }

    staging_impl := gpu.vk_buffer_get_impl(staging)
    readback_impl := gpu.vk_buffer_get_impl(readback)
    testing.expect(
        t,
        .HOST_VISIBLE in staging_impl.alloc_memory_properties &&
        .HOST_COHERENT in staging_impl.alloc_memory_properties,
        "staging buffer did not receive coherent host-visible memory",
    )
    testing.expect(
        t,
        .HOST_VISIBLE in readback_impl.alloc_memory_properties &&
        .HOST_COHERENT in readback_impl.alloc_memory_properties,
        "readback buffer did not receive coherent host-visible memory",
    )
    if device_impl.host_only_memory_types != 0 {
        testing.expect(
            t,
            .DEVICE_LOCAL not_in staging_impl.alloc_memory_properties,
            "staging buffer should prefer non-device-local host memory",
        )
    }

    ptr := gpu.buffer_map_sync(staging, .Write, 0, 64)
    testing.expect(t, ptr != nil, "staging buffer write mapping failed")
    if ptr == nil {
        return
    }
    values := cast(^[16]u32)ptr
    for i in 0 ..< 16 {
        values[i] = u32(100 + i)
    }
    gpu.buffer_unmap(staging)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)
    encoder := gpu.device_create_command_encoder(fixture.device)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, staging, 0, readback, 0, 64)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {
        return
    }
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    gpu.command_buffer_release(cmdbuf)

    read_ptr := gpu.buffer_map_sync(readback, .Read, 0, 64)
    testing.expect(t, read_ptr != nil, "readback buffer mapping failed")
    if read_ptr == nil {
        return
    }
    result := cast(^[16]u32)read_ptr
    for i in 0 ..< 16 {
        testing.expectf(
            t,
            result[i] == u32(100 + i),
            "roundtrip mismatch at word %d: got %d, want %d",
            i,
            result[i],
            u32(100 + i),
        )
    }
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_deferred_write_visible_after_map_async :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        usage              = {.Map_Read, .Copy_Dst},
        size               = 16,
        mapped_at_creation = true,
    })
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    // Unmapping the mapped-at-creation buffer records a staging copy into the
    // deferred batch. `queue_write_buffer_raw` then bails out of the
    // host-visible fast path because the buffer already has a pending write,
    // so the write below is definitely staged.
    gpu.buffer_unmap(buffer)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    values := [4]u32{11, 22, 33, 44}
    gpu.queue_write_buffer_raw(queue, buffer, 0, rawptr(&values[0]), uint(size_of(values)))

    // No `queue_submit`: resolving the mapping has to flush the queued writes
    // first, otherwise this reads stale memory.
    future := gpu.buffer_map_async(buffer, .Read, 0, 16, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(fixture.instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "the readback mapping did not resolve")

    ptr := gpu.buffer_get_const_mapped_range(buffer, 0, 16)
    testing.expect(t, ptr != nil, "the readback mapping is empty")
    if ptr != nil {
        readback := cast([^]u32)ptr
        for value, index in values {
            testing.expectf(
                t,
                readback[index] == value,
                "deferred write mismatch at %d: got %d, want %d",
                index,
                readback[index],
                value,
            )
        }
    }
}

@(test)
test_vk_deferred_write_destroy_before_submit :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        usage = {.Copy_Dst, .Copy_Src},
        size  = 16,
    })
    if buffer == {} {
        return
    }

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    values := [4]u32{1, 2, 3, 4}
    gpu.queue_write_buffer_raw(queue, buffer, 0, rawptr(&values[0]), uint(size_of(values)))

    // Destroy and release while the write is still queued. The raw buffer must
    // stay alive until the submission that consumes it retires.
    gpu.buffer_destroy(buffer)
    gpu.buffer_release(buffer)

    gpu.queue_submit(queue, nil)
    testing.expect(
        t,
        gpu.device_poll(fixture.device, true, nil),
        "waiting for the queued write failed",
    )

    // The empty submit drives the deferred deleter after the first submission
    // has retired.
    gpu.queue_submit(queue, nil)
}

@(test)
test_vk_buffer_mapped_range_access_mode :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    read_buffer := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Map_Read, .Copy_Dst},
    })
    if read_buffer == {} {
        return
    }
    defer gpu.buffer_release(read_buffer)

    read_ptr := gpu.buffer_map_sync(read_buffer, .Read, 0, 16)
    testing.expect(t, read_ptr != nil, "the read mapping failed")
    testing.expect(
        t,
        gpu.buffer_get_mapped_range(read_buffer, 0, 8) == nil,
        "the writable getter accepted a read-only mapping",
    )

    // Overlapping const ranges are allowed; the API does not track views.
    const_a := gpu.buffer_get_const_mapped_range(read_buffer, 0, 8)
    const_b := gpu.buffer_get_const_mapped_range(read_buffer, 0, 8)
    testing.expect(t, const_a != nil && const_b != nil, "overlapping const ranges were rejected")

    values := [2]u32{11, 22}
    testing.expect_value(
        t,
        gpu.buffer_write_mapped_range(read_buffer, 0, rawptr(&values[0]), 8),
        gpu.Status.Error,
    )
    out: [2]u32
    testing.expect_value(
        t,
        gpu.buffer_read_mapped_range(read_buffer, 0, rawptr(&out[0]), 8),
        gpu.Status.Success,
    )

    gpu.buffer_unmap(read_buffer)
    testing.expect_value(t, gpu.buffer_get_map_state(read_buffer), gpu.Buffer_Map_State.Unmapped)

    write_buffer := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Map_Write},
    })
    if write_buffer == {} {
        return
    }
    defer gpu.buffer_release(write_buffer)

    write_ptr := gpu.buffer_map_sync(write_buffer, .Write, 0, 16)
    testing.expect(t, write_ptr != nil, "the write mapping failed")

    mutable_a := gpu.buffer_get_mapped_range(write_buffer, 0, 8)
    mutable_b := gpu.buffer_get_mapped_range(write_buffer, 0, 8)
    testing.expect(t, mutable_a != nil, "the first writable range was rejected")
    testing.expect(t, mutable_b != nil, "the overlapping writable range was rejected")
    testing.expect(
        t,
        gpu.buffer_get_const_mapped_range(write_buffer, 0, 8) != nil,
        "a const range was rejected on a writable mapping",
    )

    written := [2]u32{33, 44}
    testing.expect_value(
        t,
        gpu.buffer_write_mapped_range(write_buffer, 0, rawptr(&written[0]), 8),
        gpu.Status.Success,
    )
    readback: [2]u32
    testing.expect_value(
        t,
        gpu.buffer_read_mapped_range(write_buffer, 0, rawptr(&readback[0]), 8),
        gpu.Status.Success,
    )
    testing.expect_value(t, readback[0], u32(33))
    testing.expect_value(t, readback[1], u32(44))

    gpu.buffer_unmap(write_buffer)
    testing.expect_value(t, gpu.buffer_get_map_state(write_buffer), gpu.Buffer_Map_State.Unmapped)
}

vk_test_error_message: string

vk_test_record_error :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    vk_test_error_message = message
}

@(test)
test_vk_sampler_binding_array_update_after_bind :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    if !gpu.adapter_has_feature(fixture.adapter, .Texture_Binding_Array) {
        return
    }

    limits := gpu.adapter_get_limits(fixture.adapter)
    if limits.max_binding_array_sampler_elements_per_shader_stage < 4 {
        return
    }

    descriptor := gpu.Device_Descriptor {
        required_features = {.Texture_Binding_Array},
        required_limits   = limits,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_record_error,
    }
    device := gpu.adapter_create_device(fixture.adapter, descriptor)
    if device == nil {
        return
    }
    defer gpu.device_release(device)

    entries := [1]gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Fragment},
            type       = gpu.Sampler_Binding_Layout{},
            count      = 4,
        },
    }
    vk_test_error_message = ""
    layout := gpu.device_create_bind_group_layout(device, {entries = entries[:]})
    testing.expectf(
        t,
        layout != {},
        "failed to create a sampler array layout: %s",
        vk_test_error_message,
    )
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    samplers: [4]gpu.Sampler
    for &sampler in samplers {
        sampler = gpu.device_create_sampler(device, gpu.DEFAULT_SAMPLER_DESCRIPTOR)
        if sampler == {} {
            return
        }
    }
    defer for sampler in samplers {
        gpu.sampler_release(sampler)
    }

    group_entries := [1]gpu.Bind_Group_Entry {
        {binding = 0, resource = samplers[:]},
    }
    vk_test_error_message = ""
    group := gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = group_entries[:],
    })
    testing.expectf(
        t,
        group != {},
        "failed to create a sampler array bind group: %s",
        vk_test_error_message,
    )
    if group != {} {
        gpu.bind_group_release(group)
    }
}

@(test)
test_vk_bind_group_descriptor_budget_failure_rolls_back :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    if !gpu.adapter_has_feature(fixture.adapter, .Texture_Binding_Array) {
        return
    }

    limits := gpu.adapter_get_limits(fixture.adapter)
    if limits.max_binding_array_sampler_elements_per_shader_stage < 4 {
        return
    }

    descriptor := gpu.Device_Descriptor {
        required_features = {.Texture_Binding_Array},
        required_limits   = limits,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_record_error,
    }
    device := gpu.adapter_create_device(fixture.adapter, descriptor)
    if device == nil {
        return
    }
    defer gpu.device_release(device)

    entries := [1]gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Fragment},
            type       = gpu.Sampler_Binding_Layout{},
            count      = 4,
        },
    }
    vk_test_error_message = ""
    layout := gpu.device_create_bind_group_layout(device, {entries = entries[:]})
    testing.expectf(
        t,
        layout != {},
        "failed to create a sampler array layout: %s",
        vk_test_error_message,
    )
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    samplers: [4]gpu.Sampler
    for &sampler in samplers {
        sampler = gpu.device_create_sampler(device, gpu.DEFAULT_SAMPLER_DESCRIPTOR)
        if sampler == {} {
            return
        }
    }
    defer for sampler in samplers {
        gpu.sampler_release(sampler)
    }

    // Exhaust the update-after-bind descriptor budget so the next allocation
    // fails before the bind group is published.
    device_impl := gpu.vk_device_get_impl(device)
    layout_impl := gpu.vk_bind_group_layout_get_impl(layout)
    saved_max := device_impl.descriptor.max_update_after_bind
    device_impl.descriptor.max_update_after_bind = device_impl.descriptor.update_after_bind
    defer device_impl.descriptor.max_update_after_bind = saved_max

    group_entries := [1]gpu.Bind_Group_Entry {
        {binding = 0, resource = samplers[:]},
    }
    vk_test_error_message = ""
    groups_before := gpu.dhm_len(&device_impl.bind_groups)
    group := gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = group_entries[:],
    })
    testing.expect(t, group == {}, "bind group creation should fail when the budget is exhausted")
    testing.expect(
        t,
        strings.contains(vk_test_error_message, "budget exhausted"),
        "the exhausted budget should be reported",
    )
    testing.expect_value(t, layout_impl.borrows, u32(0))
    testing.expect_value(t, gpu.dhm_len(&device_impl.bind_groups), groups_before)

    // With the budget restored, the unchanged layout must still create groups.
    device_impl.descriptor.max_update_after_bind = saved_max
    group = gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = group_entries[:],
    })
    testing.expect(t, group != {}, "the layout stayed unusable after the failed creation")
    if group != {} {
        gpu.bind_group_release(group)
    }
}

@(test)
test_vk_queue_timestamp_period :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    testing.expect(t, queue != {}, "failed to get the default queue")
    if queue == {} {
        return
    }
    defer gpu.queue_release(queue)
    testing.expect(
        t,
        gpu.queue_get_timestamp_period(queue) > 0,
        "the Vulkan queue must report a positive timestamp period",
    )
}

@(test)
test_create_instance_respects_backend_mask :: proc(t: ^testing.T) {
    instance := gpu.create_instance(context.allocator, {
            backends = {.DX12},
        })
    testing.expect(
        t,
        instance == nil,
        "a non-Vulkan backend request must not create a Vulkan instance",
    )
    if instance != nil {
        gpu.instance_release(instance)
    }
}

@(test)
test_vk_multiplanar_plane_views :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    if !gpu.adapter_has_feature(fixture.adapter, .Texture_Format_Nv12) {
        return
    }
    descriptor := gpu.Device_Descriptor {
        required_features = []gpu.Feature_Name{.Texture_Format_Nv12},
        required_limits   = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    device := gpu.adapter_create_device(fixture.adapter, descriptor)
    testing.expect(t, device != nil, "failed to create an NV12 device")
    if device == nil {
        return
    }
    defer gpu.device_release(device)

    texture := gpu.device_create_texture(device, {
        usage = {.Texture_Binding},
        dimension = .D2,
        format = .NV12,
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count = 1,
    })
    testing.expect(t, texture != {}, "failed to create an NV12 texture")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    plane0 := gpu.texture_create_view(texture, {aspect = .Plane0})
    plane1 := gpu.texture_create_view(texture, {aspect = .Plane1})
    testing.expect(t, plane0 != {}, "failed to create the NV12 plane-0 view")
    testing.expect(t, plane1 != {}, "failed to create the NV12 plane-1 view")
    if plane0 != {} {
        defer gpu.texture_view_release(plane0)
    }
    if plane1 != {} {
        defer gpu.texture_view_release(plane1)
    }
}

@(test)
test_vk_buffer_self_write_barrier :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        size  = 64,
        usage = {.Copy_Dst, .Uniform},
    })
    testing.expect(t, buffer != {}, "failed to create a self-barrier test buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    record :: proc(device: gpu.Device, buffer: gpu.Buffer, uses: gpu.Buffer_Uses) -> u64 {
        device_impl := gpu.vk_device_get_impl(device)
        transitions := [1]gpu.Buffer_State_Transition {
            {
                buffer = buffer,
                from   = uses,
                to     = uses,
            },
        }
        before := device_impl.barrier_calls
        encoder := gpu.device_create_command_encoder(device)
        gpu._command_encoder_transition_buffers(encoder, transitions[:])
        command_buffer := gpu.command_encoder_finish(encoder)
        if command_buffer != {} {
            gpu.command_buffer_release(command_buffer)
        }
        gpu.command_encoder_release(encoder)
        return device_impl.barrier_calls - before
    }

    write_calls := record(fixture.device, buffer, gpu.BUFFER_USES_COPY_DST)
    read_calls := record(fixture.device, buffer, gpu.BUFFER_USES_UNIFORM)
    testing.expect(t, write_calls > 0, "a same-state write transition must still emit a barrier")
    testing.expect_value(t, read_calls, 0)
}

@(test)
test_vk_buffer_mapped_at_creation_initialized :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    rows := [6]struct {
        usage:              gpu.Buffer_Usages,
        mapped_at_creation: bool,
        what:               string,
    } {
        {{.Map_Write, .Copy_Src}, true, "mapped-at-creation Map_Write"},
        {{.Map_Write, .Copy_Src}, false, "unmapped Map_Write"},
        {{.Map_Read, .Copy_Dst}, false, "unmapped Map_Read"},
        {{.Copy_Src, .Copy_Dst}, false, "unmapped non-mappable"},
        {{.Map_Write}, true, "mapped-at-creation Map_Write only"},
        {{.Map_Write}, false, "unmapped Map_Write only"},
    }

    for row in rows {
        buffer := gpu.device_create_buffer(fixture.device, {
            size               = 16,
            usage              = row.usage,
            mapped_at_creation = row.mapped_at_creation,
        })
        testing.expect(t, buffer != {}, row.what)
        if buffer == {} {
            continue
        }
        buffer_impl := gpu.vk_buffer_get_impl(buffer)
        if row.mapped_at_creation || .Map_Write in row.usage || .Map_Read in row.usage {
            testing.expect(
                t,
                len(buffer_impl.init.uninitialized) == 0,
                "CPU-visible buffers should start initialized",
            )
        } else {
            testing.expect(
                t,
                len(buffer_impl.init.uninitialized) == 1,
                "GPU-only buffers should start uninitialized",
            )
        }
        gpu.buffer_release(buffer)
    }
}

@(test)
test_vk_pipeline_layout_null_slot :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = nil,
    })
    testing.expect(t, layout != {}, "failed to create the bind group layout")
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    layouts := [2]gpu.Bind_Group_Layout{{}, layout}
    pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = layouts[:],
    })
    testing.expect(
        t,
        pipeline_layout != {},
        "a null bind-group-layout slot should use the shared empty layout",
    )
    if pipeline_layout != {} {
        gpu.pipeline_layout_release(pipeline_layout)
    }
}

@(test)
test_vk_empty_bind_group_layout_lazy_pool :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = nil,
    })
    testing.expect(t, layout != {}, "failed to create the empty bind group layout")
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    layout_impl := gpu.vk_bind_group_layout_get_impl(layout)
    key := gpu.VK_Descriptor_Bucket_Key {
        counts = layout_impl.desc_count,
    }
    bucket, found := device_impl.descriptor.buckets[key]
    testing.expect(t, found, "empty layout did not register its bucket")
    if found {
        testing.expect_value(t, len(bucket.pools), 0)
    }

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = layout,
        entries = nil,
    })
    testing.expect(t, group != {}, "failed to create an empty bind group")
    if group != {} {
        defer gpu.bind_group_release(group)
    }
    bucket_after, found_after := device_impl.descriptor.buckets[key]
    testing.expect(t, found_after, "empty layout bucket disappeared")
    if found_after {
        testing.expect(
            t,
            len(bucket_after.pools) == 1,
            "the first empty bind group should create its pool lazily",
        )
    }
}

@(test)
test_vk_buffer_map_read_records_host_barrier :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    source := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Src, .Copy_Dst},
    })
    destination := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Map_Read, .Copy_Dst},
    })
    testing.expect(t, source != {} && destination != {}, "failed to create map-barrier buffers")
    if source == {} || destination == {} {
        return
    }
    defer gpu.buffer_release(source)
    defer gpu.buffer_release(destination)

    values := [4]u32{5, 6, 7, 8}
    gpu.queue_write_buffer_raw(queue, source, 0, rawptr(&values[0]), uint(size_of(values)))
    encoder := gpu.device_create_command_encoder(fixture.device)
    gpu.command_encoder_copy_buffer_to_buffer(
        encoder,
        source,
        0,
        destination,
        0,
        u64(size_of(values)),
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    testing.expect(t, command_buffer != {}, "failed to finish the copy command buffer")
    if command_buffer == {} {
        return
    }
    gpu.queue_submit(queue, []gpu.Command_Buffer{command_buffer})
    gpu.command_buffer_release(command_buffer)
    _ = gpu.device_poll(fixture.device, true, nil)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    before_barriers := device_impl.barrier_calls
    ptr := gpu.buffer_map_sync(destination, .Read, 0, uint(size_of(values)))
    testing.expect(t, ptr != nil, "the read mapping failed")
    testing.expect(
        t,
        device_impl.barrier_calls > before_barriers,
        "mapping for host read did not submit a host-read barrier",
    )
    if ptr != nil {
        mapped := cast(^[4]u32)ptr
        testing.expect_value(t, mapped^, values)
        gpu.buffer_unmap(destination)
    }
}

@(test)
test_vk_buffer_visible_size_padding :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    index := gpu.device_create_buffer(fixture.device, {
        size  = 4,
        usage = {.Index, .Copy_Dst},
    })
    testing.expect(t, index != {}, "failed to create the index buffer")
    if index != {} {
        defer gpu.buffer_release(index)
        testing.expect_value(t, gpu.buffer_get_size(index), u64(4))
        testing.expect_value(t, gpu.vk_buffer_get_impl(index).vk_size, vk.DeviceSize(4))
    }

    vertex := gpu.device_create_buffer(fixture.device, {
        size  = 4,
        usage = {.Vertex, .Copy_Dst},
    })
    testing.expect(t, vertex != {}, "failed to create the vertex buffer")
    if vertex != {} {
        defer gpu.buffer_release(vertex)
        testing.expect_value(t, gpu.buffer_get_size(vertex), u64(4))
        testing.expect(
            t,
            gpu.vk_buffer_get_impl(vertex).vk_size >= 8,
            "a vertex buffer needs the trailing byte before alignment",
        )
    }
}

@(test)
test_vk_framebuffer_key_includes_render_pass :: proc(t: ^testing.T) {
    device_impl := new(gpu.VK_Device_Impl)
    defer free(device_impl)
    buf := &device_impl.submitter.buffers[0]
    buf.framebuffer_cache.allocator = context.allocator
    defer delete(buf.framebuffer_cache)

    first_key := gpu.VK_Framebuffer_Key {
        render_pass = vk.RenderPass(uintptr(0x10)),
        width       = 8,
        height      = 8,
    }
    second_key := gpu.VK_Framebuffer_Key {
        render_pass = vk.RenderPass(uintptr(0x20)),
        width       = 8,
        height      = 8,
    }
    first_entry := gpu.VK_Framebuffer_Cache {
        key            = first_key,
        vk_framebuffer = vk.Framebuffer(uintptr(0x1000)),
    }
    _, _ = gpu.vk_framebuffer_cache_insert_if_absent(device_impl, buf, &first_entry)
    second_entry := gpu.VK_Framebuffer_Cache {
        key            = second_key,
        vk_framebuffer = vk.Framebuffer(uintptr(0x2000)),
    }
    _, _ = gpu.vk_framebuffer_cache_insert_if_absent(device_impl, buf, &second_entry)
    testing.expect_value(t, len(buf.framebuffer_cache), 2)
}

@(test)
test_vk_query_statistics_requires_entries :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    set := gpu.device_create_query_set(fixture.device, {
        type  = .Pipeline_Statistics,
        count = 1,
    })
    testing.expect(t, set == {}, "an empty pipeline-statistics query set should be refused")
    if set != {} {
        gpu.query_set_release(set)
    }
}

COMPUTE_TEST_SPIRV :: []u32 {
    0x07230203,
    0x00010000,
    0x00000000,
    0x00000005,
    0x00000000,
    0x00020011,
    1,
    0x0003000E,
    0,
    1,
    0x0005000F,
    5,
    3,
    0x6E69616D,
    0,
    0x00060010,
    3,
    17,
    1,
    1,
    1,
    0x00020013,
    1,
    0x00030021,
    2,
    1,
    0x00050036,
    1,
    3,
    0,
    2,
    0x000200F8,
    4,
    0x000100FD,
    0x00010038,
}

Async_Status :: struct {
    status:   gpu.Create_Pipeline_Async_Status,
    pipeline: gpu.Compute_Pipeline,
}

async_status_callback :: proc "contextless" (
    status: gpu.Create_Pipeline_Async_Status,
    pipeline: gpu.Compute_Pipeline,
    message: string,
    userdata1, userdata2: rawptr,
) {
    result := cast(^Async_Status)userdata1
    result.status = status
    result.pipeline = pipeline
}

@(test)
test_vk_async_pipeline_status_and_ownership :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_SPIRV{code = COMPUTE_TEST_SPIRV},
    })
    testing.expect(t, module != {}, "failed to create the compute shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    descriptor := gpu.Compute_Pipeline_Descriptor {
        module      = module,
        entry_point = "main",
    }

    // A nil callback must not leak the pipeline.
    _ = gpu.device_create_compute_pipeline_async(fixture.device, descriptor, {})

    // An invalid descriptor must report validation, not success.
    result: Async_Status
    info := gpu.Create_Compute_Pipeline_Async_Callback_Info {
        callback  = async_status_callback,
        userdata1 = &result,
    }
    _ = gpu.device_create_compute_pipeline_async(fixture.device, {
            module      = {},
            entry_point = "main",
        }, info)
    testing.expect_value(t, result.status, gpu.Create_Pipeline_Async_Status.Validation_Error)
    testing.expect_value(t, result.pipeline, gpu.Compute_Pipeline{})
}

@(test)
test_vk_device_create_shader_module_trusted :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    descriptor := gpu.Shader_Module_Descriptor {
        source = gpu.Shader_Source_SPIRV {
            code = COMPUTE_TEST_SPIRV,
        },
    }
    module := gpu.device_create_shader_module_trusted(
        fixture.device,
        descriptor,
        {.Bounds_Checks},
    )
    testing.expect(t, module != {}, "trusted shader module creation failed")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)
}

@(test)
test_vk_pipeline_creation_failure_keeps_device_usable :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    wgsl_runtime_test_errors = 0
    wgsl_runtime_test_error_len = 0
    gpu.device_set_uncaptured_error_callback(fixture.device, {
        callback = wgsl_runtime_error_cb,
    })

    // A driver rejecting pipeline creation reports an internal error naming
    // the command and Vulkan result; it does not lose the device.
    gpu.device_push_error_scope(fixture.device, .Internal)
    before := wgsl_runtime_test_errors
    err := gpu.vk_try(fixture.device, .ERROR_INITIALIZATION_FAILED, "vkCreateComputePipelines")
    testing.expect_value(t, err, gpu.Error_Type.Internal)
    testing.expect_value(t, wgsl_runtime_test_errors, before)
    popped := vk_test_pop_error_scope(fixture.device)
    testing.expect_value(t, popped.status, gpu.Pop_Error_Scope_Status.Success)
    testing.expect_value(t, popped.type, gpu.Error_Type.Internal)
    testing.expectf(
        t,
        strings.contains(
            vk_test_pop_error_message(&popped),
            "vkCreateComputePipelines failed: ERROR_INITIALIZATION_FAILED",
        ),
        "unexpected pipeline error message: %s",
        vk_test_pop_error_message(&popped),
    )

    // Real OOM and validation results keep their existing taxonomy.
    gpu.device_push_error_scope(fixture.device, .Out_Of_Memory)
    err = gpu.vk_try(fixture.device, .ERROR_OUT_OF_DEVICE_MEMORY, "vkCreateGraphicsPipelines")
    testing.expect_value(t, err, gpu.Error_Type.Out_Of_Memory)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect_value(t, popped.type, gpu.Error_Type.Out_Of_Memory)
    testing.expectf(
        t,
        strings.contains(
            vk_test_pop_error_message(&popped),
            "vkCreateGraphicsPipelines failed: ERROR_OUT_OF_DEVICE_MEMORY",
        ),
        "unexpected OOM message: %s",
        vk_test_pop_error_message(&popped),
    )

    gpu.device_push_error_scope(fixture.device, .Validation)
    err = gpu.vk_try(fixture.device, .ERROR_VALIDATION_FAILED, "vkCreateShaderModule")
    testing.expect_value(t, err, gpu.Error_Type.Validation)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expectf(
        t,
        strings.contains(
            vk_test_pop_error_message(&popped),
            "vkCreateShaderModule failed: ERROR_VALIDATION_FAILED",
        ),
        "unexpected validation message: %s",
        vk_test_pop_error_message(&popped),
    )

    module := gpu.device_create_shader_module(fixture.device, {
            source = gpu.Shader_Source_SPIRV{code = COMPUTE_TEST_SPIRV},
        })
    testing.expect(t, module != {}, "failed to create the compute shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    // Raw SPIR-V bypasses reflection entry-point validation, so this reaches
    // vkCreateComputePipelines and is rejected by the driver/layer.
    wgsl_runtime_test_errors = 0
    wgsl_runtime_test_error_len = 0
    bad_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module      = module,
        entry_point = "missing",
    })
    if bad_pipeline != {} {
        gpu.compute_pipeline_release(bad_pipeline)
    }
    testing.expect(t, bad_pipeline == {}, "pipeline with a missing entry point was accepted")
    testing.expectf(
        t,
        wgsl_runtime_test_errors > 0,
        "driver-rejected pipeline did not report an error",
    )
    testing.expectf(
        t,
        strings.contains(wgsl_runtime_error_text(), "vkCreateComputePipelines failed:"),
        "driver rejection did not name the command and result: %s",
        wgsl_runtime_error_text(),
    )

    wgsl_runtime_test_errors = 0
    wgsl_runtime_test_error_len = 0
    valid_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
            module      = module,
            entry_point = "main",
        })
    testing.expectf(
        t,
        valid_pipeline != {} && wgsl_runtime_test_errors == 0,
        "device was unusable after pipeline rejection: %s",
        wgsl_runtime_error_text(),
    )
    if valid_pipeline != {} {
        gpu.compute_pipeline_release(valid_pipeline)
    }
}

@(test)
test_vk_workarounds_caps_exposed :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    adapter_impl := gpu.vk_adapter_get_impl(fixture.adapter)
    device_impl := gpu.vk_device_get_impl(fixture.device)
    testing.expect_value(t, device_impl.caps.workarounds, adapter_impl.caps.workarounds)
}

@(test)
test_vk_sampler_defaults :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    descriptor := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler := gpu.device_create_sampler(fixture.device, descriptor)
    testing.expect(t, sampler != {}, "failed to create the default sampler")
    if sampler != {} {
        sampler_impl := gpu.vk_sampler_get_impl(sampler)
        testing.expect_value(t, sampler_impl.create_info.maxLod, f32(32))
        gpu.sampler_release(sampler)
    }

    descriptor = gpu.DEFAULT_SAMPLER_DESCRIPTOR
    descriptor.address_mode_u = .Clamp_To_Border
    descriptor.border_color = .Opaque_White
    sampler = gpu.device_create_sampler(fixture.device, descriptor)
    testing.expect(
        t,
        sampler == {},
        "Clamp_To_Border must require the Address_Mode_Clamp_To_Border feature",
    )
    if sampler != {} {
        gpu.sampler_release(sampler)
    }

    descriptor = gpu.DEFAULT_SAMPLER_DESCRIPTOR
    descriptor.lod_max_clamp = math.inf_f32(1)
    sampler = gpu.device_create_sampler(fixture.device, descriptor)
    testing.expect(t, sampler == {}, "non-finite LOD clamps should be refused")
    if sampler != {} {
        gpu.sampler_release(sampler)
    }
}

@(test)
test_vk_texture_view_d2_array_promotion :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        usage = {.Texture_Binding},
        dimension = .D2,
        format = .RGBA8_Unorm,
        size = {width = 4, height = 4, depth_or_array_layers = 2},
        mip_level_count = 1,
        sample_count = 1,
    })
    testing.expect(t, texture != {}, "failed to create the array texture")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, {
        dimension         = .D2,
        array_layer_count = 2,
    })
    testing.expect(t, view != {}, "failed to create the D2-array view")
    if view != {} {
        view_impl := gpu.vk_texture_view_get_impl(view)
        testing.expect_value(t, view_impl.dimension, gpu.Texture_View_Dimension.D2_Array)
        gpu.texture_view_release(view)
    }
}

@(test)
test_vk_buffer_mapping_usage_conflict :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Map_Read, .Map_Write},
    })
    testing.expect(t, buffer == {}, "Map_Read and Map_Write together should be refused")
    if buffer != {} {
        gpu.buffer_release(buffer)
    }
}

@(test)
test_vk_texture_descriptor_defaults :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        usage = {.Texture_Binding},
        format = .RGBA8_Unorm,
        size = {width = 4, height = 4, depth_or_array_layers = 1},
    })
    testing.expect(t, texture != {}, "a texture should default to 2D with one array layer")
    if texture != {} {
        gpu.texture_release(texture)
    }
}

@(test)
test_vk_bind_group_entry_coverage :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    entries := [2]gpu.Bind_Group_Layout_Entry {
        {binding = 0, visibility = {.Fragment}, type = gpu.Sampler_Binding_Layout{}},
        {binding = 1, visibility = {.Fragment}, type = gpu.Sampler_Binding_Layout{}},
    }
    layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = entries[:],
    })
    testing.expect(t, layout != {}, "failed to create the layout")
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    sampler := gpu.device_create_sampler(fixture.device, gpu.DEFAULT_SAMPLER_DESCRIPTOR)
    testing.expect(t, sampler != {}, "failed to create the sampler")
    if sampler == {} {
        return
    }
    defer gpu.sampler_release(sampler)

    duplicate_entries := [2]gpu.Bind_Group_Entry {
        {binding = 0, resource = sampler},
        {binding = 0, resource = sampler},
    }
    group := gpu.device_create_bind_group(fixture.device, {
        layout  = layout,
        entries = duplicate_entries[:],
    })
    testing.expect(t, group == {}, "duplicate bindings and missing coverage must be refused")
    if group != {} {
        gpu.bind_group_release(group)
    }
}

@(test)
test_vk_bind_group_layout_array_budget :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    limit := gpu.device_get_limits(fixture.device).max_storage_buffers_per_shader_stage
    entries := [1]gpu.Bind_Group_Layout_Entry {
        {
            binding = 0,
            visibility = {.Compute},
            type = gpu.Buffer_Binding_Layout{type = .Storage},
            count = limit + 1,
        },
    }
    layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = entries[:],
    })
    testing.expect(
        t,
        layout == {},
        "an array binding must count every element against the stage budget",
    )
    if layout != {} {
        gpu.bind_group_layout_release(layout)
    }
}

@(test)
test_vk_texture_view_swizzle_requires_feature :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        usage = {.Texture_Binding},
        dimension = .D2,
        format = .RGBA8_Unorm,
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count = 1,
    })
    testing.expect(t, texture != {}, "failed to create the texture")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, {
        swizzle = {r = .One, g = .Zero, b = .B, a = .A},
    })
    testing.expect(
        t,
        view == {},
        "swizzle without an enabled [Texture_Component_Swizzle] feature should be refused",
    )
    if view != {} {
        gpu.texture_view_release(view)
    }
}

@(test)
test_vk_render_bundle_failed_encoder_is_tombstone :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    encoder := gpu.device_create_render_bundle_encoder(fixture.device, {})
    testing.expect(
        t,
        encoder != {},
        "a refused bundle descriptor should still return a valid encoder handle",
    )
    if encoder == {} {
        return
    }
    bundle := gpu.render_bundle_encoder_finish(encoder, {})
    testing.expect(t, bundle == {}, "a failed encoder should finish as an empty bundle")
    if bundle != {} {
        gpu.render_bundle_release(bundle)
    }
    gpu.render_bundle_encoder_release(encoder)
}

@(test)
test_vk_borrow_keeps_layouts_alive :: proc(t: ^testing.T) {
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

    pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = []gpu.Bind_Group_Layout{layout},
    })
    testing.expect(t, pipeline_layout != {}, "failed to create the pipeline layout")
    if pipeline_layout == {} {
        gpu.bind_group_layout_release(layout)
        return
    }

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_SPIRV{code = COMPUTE_TEST_SPIRV},
    })
    testing.expect(t, module != {}, "failed to create the shader module")

    // The pipeline layout borrows the released layout; both remain usable.
    gpu.bind_group_layout_release(layout)
    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = pipeline_layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(
        t,
        pipeline != {},
        "a borrowed bind group layout should stay alive for the pipeline layout",
    )
    if pipeline != {} {
        gpu.compute_pipeline_release(pipeline)
    }
    gpu.pipeline_layout_release(pipeline_layout)
    if module != {} {
        gpu.shader_module_release(module)
    }
}

@(test)
test_vk_released_layout_is_not_a_public_handle :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    entries := [1]gpu.Bind_Group_Layout_Entry {
        {binding = 0, visibility = {.Fragment}, type = gpu.Sampler_Binding_Layout{}},
    }
    layout := gpu.device_create_bind_group_layout(fixture.device, {entries = entries[:]})
    testing.expect(t, layout != {}, "failed to create the bind group layout")
    if layout == {} {
        return
    }
    sampler := gpu.device_create_sampler(fixture.device, gpu.DEFAULT_SAMPLER_DESCRIPTOR)
    testing.expect(t, sampler != {}, "failed to create the sampler")
    if sampler == {} {
        gpu.bind_group_layout_release(layout)
        return
    }

    group_entries := [1]gpu.Bind_Group_Entry{{binding = 0, resource = sampler}}
    group := gpu.device_create_bind_group(fixture.device, {
        layout  = layout,
        entries = group_entries[:],
    })
    testing.expect(t, group != {}, "failed to create the bind group")
    gpu.bind_group_layout_release(layout)

    // The live group borrows the layout, but the released handle cannot create
    // another group.
    group2 := gpu.device_create_bind_group(fixture.device, {
        layout  = layout,
        entries = group_entries[:],
    })
    testing.expect(t, group2 == {}, "a released layout handle must not be reusable")
    if group2 != {} {
        gpu.bind_group_release(group2)
    }

    if group != {} {
        gpu.bind_group_release(group)
    }
    gpu.sampler_release(sampler)
}

@(test)
test_vk_memory_init_buffer_clear :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    buffer := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Src, .Copy_Dst},
    })
    testing.expect(t, buffer != {}, "failed to create the buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    buffer_impl := gpu.vk_buffer_get_impl(buffer)
    testing.expect(
        t,
        len(buffer_impl.init.uninitialized) == 1,
        "a fresh buffer should start fully uninitialized",
    )

    encoder := gpu.device_create_command_encoder(fixture.device)
    testing.expect(t, encoder != {}, "failed to create the command encoder")
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    encoder_impl := gpu.vk_command_encoder_get_impl(encoder)
    cmdbuf := encoder_impl.cmdbuf
    gpu.tracker_record_buffer_init(
        &cmdbuf.tracker,
        buffer,
        {start = 0, end = 16},
        .Needs_Initialized_Memory,
    )

    device_impl := gpu.vk_device_get_impl(fixture.device)
    clear_buffer := gpu.vk_apply_pending_init_actions_at_submit(device_impl, cmdbuf)
    testing.expect(t, clear_buffer != {}, "the init action should produce a clear buffer")
    testing.expect_value(t, len(cmdbuf.tracker.buffer_init_actions), 0)
    testing.expect(
        t,
        len(buffer_impl.init.uninitialized) == 0,
        "applying the clear should mark the buffer initialized",
    )
}

@(test)
test_vk_memory_init_texture_clear_layout :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        format = .RGBA8_Unorm,
        usage = {.Texture_Binding, .Storage_Binding},
    })
    testing.expect(t, texture != {}, "failed to create the texture")
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    texture_impl := gpu.vk_texture_get_impl(texture)
    range := gpu.Texture_Init_Range {
        mip_start   = 0,
        mip_end     = 1,
        layer_start = 0,
        layer_end   = 1,
    }
    testing.expect(
        t,
        !gpu.texture_init_tracker_check_is_initialized(&texture_impl.init, range),
        "a fresh texture should start uninitialized",
    )

    encoder := gpu.device_create_command_encoder(fixture.device)
    testing.expect(t, encoder != {}, "failed to create the command encoder")
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    encoder_impl := gpu.vk_command_encoder_get_impl(encoder)
    cmdbuf := encoder_impl.cmdbuf
    gpu.tracker_record_init(&cmdbuf.tracker, texture, range, .Needs_Initialized_Memory)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    clear_buffer := gpu.vk_apply_pending_init_actions_at_submit(device_impl, cmdbuf)
    testing.expect(t, clear_buffer != {}, "the texture init action should produce a clear buffer")
    testing.expect(
        t,
        gpu.texture_init_tracker_check_is_initialized(&texture_impl.init, range),
        "applying the clear should mark the texture initialized",
    )
    testing.expect_value(
        t,
        gpu.device_texture_tracker_state_at(
            &device_impl.trackers.textures,
            texture_impl.tracker_index,
            texture,
        ),
        gpu.TEXTURE_USES_COPY_DST,
    )
}

@(test)
test_vk_adapter_label_roundtrip :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    testing.expect_value(t, gpu.adapter_get_label(fixture.adapter), "")

    gpu.adapter_set_label(fixture.adapter, "test adapter")
    testing.expect_value(t, gpu.adapter_get_label(fixture.adapter), "test adapter")

    gpu.adapter_set_label(fixture.adapter, "renamed")
    testing.expect_value(t, gpu.adapter_get_label(fixture.adapter), "renamed")

    // Passing the current label back must clone before freeing the old value.
    gpu.adapter_set_label(fixture.adapter, gpu.adapter_get_label(fixture.adapter))
    testing.expect_value(t, gpu.adapter_get_label(fixture.adapter), "renamed")

    gpu.adapter_set_label(fixture.adapter, "")
    testing.expect_value(t, gpu.adapter_get_label(fixture.adapter), "")
}

@(test)
test_vk_adapter_info_subgroup_range :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    info := gpu.adapter_get_info(fixture.adapter, context.allocator)
    defer gpu.adapter_info_free_members(info, context.allocator)

    testing.expect(t, len(info.name) > 0, "adapter name should not be empty")
    testing.expect_value(t, info.backend, gpu.Backend_Type.Vulkan)
    testing.expect(t, info.subgroup_min_size > 0, "subgroup minimum must be reported")
    testing.expect(
        t,
        info.subgroup_max_size >= info.subgroup_min_size,
        "subgroup maximum is smaller than its minimum",
    )

    adapter_impl := gpu.vk_adapter_get_impl(fixture.adapter)
    testing.expect(
        t,
        adapter_impl.alignments.uniform_bounds_check_alignment > 0,
        "uniform bounds alignment must stay non-zero",
    )
}

@(test)
test_vk_adapter_format_capabilities_gating :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    nv12_caps := gpu.vk_adapter_texture_format_capabilities(fixture.adapter, .NV12)
    if .Color_Attachment not_in nv12_caps {
        testing.expect(
            t,
            .Multisample_Resolve not_in nv12_caps,
            "non-renderable formats must not claim multisample resolve",
        )
    }

    rgba_caps := gpu.vk_adapter_texture_format_capabilities(fixture.adapter, .RGBA8_Unorm)
    if .Storage_Read_Write in rgba_caps {
        testing.expect(
            t,
            .Storage_Atomic not_in rgba_caps,
            "RGBA8_Unorm must not claim storage atomics",
        )
    }
}

@(test)
test_vk_format_capabilities_sample_counts :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    adapter_impl := gpu.vk_adapter_get_impl(fixture.adapter)
    fake: gpu.VK_Adapter_Impl
    fake.vk_physical_device = adapter_impl.vk_physical_device
    fake.vk_properties.properties = adapter_impl.vk_properties.properties
    fake.caps = adapter_impl.caps

    // Combined depth/stencil formats need a sample count supported by both
    // aspects and by both attachment and sampling limits.
    limits := adapter_impl.vk_properties.properties.limits
    limits.framebufferDepthSampleCounts = {._2, ._4}
    limits.sampledImageDepthSampleCounts = {._2, ._4}
    limits.framebufferStencilSampleCounts = {._2}
    limits.sampledImageStencilSampleCounts = {._2, ._4}
    fake.vk_properties.properties.limits = limits

    ds_caps := gpu.vk_adapter_compute_format_capabilities(&fake, .Depth24Plus_Stencil8)
    testing.expect(t, .Multisample_X2 in ds_caps)
    testing.expect(
        t,
        .Multisample_X4 not_in ds_caps,
        "combined depth/stencil must intersect aspect sample counts",
    )

    bc_caps := gpu.vk_adapter_compute_format_capabilities(&fake, .BC1RGBA_Unorm)
    testing.expect(
        t,
        bc_caps & {.Multisample_X2, .Multisample_X4, .Multisample_Resolve} == {},
        "compressed formats cannot be multisampled",
    )
}

@(test)
test_vk_surface_label_before_configure :: proc(t: ^testing.T) {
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
    testing.expect_value(t, gpu.vk_surface_get_label(surface), "")

    gpu.vk_surface_set_label(surface, "offscreen")
    testing.expect_value(t, gpu.vk_surface_get_label(surface), "offscreen")

    // Passing the current label back must clone before freeing the old value.
    gpu.vk_surface_set_label(surface, gpu.vk_surface_get_label(surface))
    testing.expect_value(t, gpu.vk_surface_get_label(surface), "offscreen")

    gpu.vk_surface_set_label(surface, "")
    testing.expect_value(t, gpu.vk_surface_get_label(surface), "")
}

@(test)
test_vk_instance_label_roundtrip :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    testing.expect_value(t, gpu.instance_get_label(fixture.instance), "")

    gpu.instance_set_label(fixture.instance, "test instance")
    testing.expect_value(t, gpu.instance_get_label(fixture.instance), "test instance")

    gpu.instance_set_label(fixture.instance, "renamed")
    testing.expect_value(t, gpu.instance_get_label(fixture.instance), "renamed")

    // Passing the current label back must clone before freeing the old value.
    gpu.instance_set_label(fixture.instance, gpu.instance_get_label(fixture.instance))
    testing.expect_value(t, gpu.instance_get_label(fixture.instance), "renamed")

    gpu.instance_set_label(fixture.instance, "")
    testing.expect_value(t, gpu.instance_get_label(fixture.instance), "")
}

@(test)
test_vk_queue_submit_for_index :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer != {} {
        defer gpu.command_buffer_release(command_buffer)
    }

    index := gpu.queue_submit_for_index(queue, {command_buffer})
    testing.expect(t, index != 0, "a submission must report an index")
}

@(test)
test_vk_instance_metadata_and_filters :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    testing.expect_value(t, gpu.instance_backend(fixture.instance), gpu.Backend_Type.Vulkan)
    testing.expect(t, !gpu.instance_is_embedded(fixture.instance))

    report := gpu.generate_report(fixture.instance)
    testing.expect_value(t, report.surfaces.num_allocated, 0)

    features := gpu.device_get_features(fixture.device)
    testing.expect_value(t, len(features), 0)

    options: gpu.Request_Adapter_Options
    options.backend_type = .D3D12
    testing.expect(t, gpu.instance_create_adapter(fixture.instance, options) == {})

    testing.expect(
        t,
        gpu.instance_enumerate_adapters(fixture.instance, {backends = {.GL}}, context.allocator) ==
        nil,
    )
}

@(test)
test_vk_instance_wait_any_work_done :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    size := u64(64 << 20)
    src := gpu.device_create_buffer(fixture.device, {size = size, usage = {.Copy_Src}})
    if src == {} {
        return
    }
    defer gpu.buffer_release(src)
    dst := gpu.device_create_buffer(fixture.device, {size = size, usage = {.Copy_Dst}})
    if dst == {} {
        return
    }
    defer gpu.buffer_release(dst)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    gpu.command_encoder_copy_buffer_to_buffer(encoder, src, 0, dst, 0, size)
    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer != {} {
        defer gpu.command_buffer_release(command_buffer)
    }

    gpu.queue_submit(queue, {command_buffer})
    future := gpu.queue_on_submitted_work_done(queue, {})

    wait_info := [1]gpu.Future_Wait_Info{{future = future}}
    wait_ptrs := [1]^gpu.Future_Wait_Info{&wait_info[0]}
    status := gpu.instance_wait_any(fixture.instance, wait_ptrs[:])
    testing.expect_value(t, status, gpu.Wait_Status.Success)
    testing.expect(t, wait_info[0].completed, "the waited future was not completed")
}

@(test)
test_vk_instance_wait_any_lost_and_work_done :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)
    defer gpu.device_destroy(fixture.device)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    size := u64(64 << 20)
    src := gpu.device_create_buffer(fixture.device, {
        size  = size,
        usage = {.Copy_Src},
    })
    if src == {} {
        return
    }
    defer gpu.buffer_release(src)
    dst := gpu.device_create_buffer(fixture.device, {
        size  = size,
        usage = {.Copy_Dst},
    })
    if dst == {} {
        return
    }
    defer gpu.buffer_release(dst)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    gpu.command_encoder_copy_buffer_to_buffer(encoder, src, 0, dst, 0, size)
    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer != {} {
        defer gpu.command_buffer_release(command_buffer)
    }

    lost_future := gpu.device_get_lost_future(fixture.device)
    testing.expect(t, lost_future.id != 0, "the device lost future was not registered")
    if lost_future.id == 0 {
        return
    }

    gpu.queue_submit(queue, {command_buffer})
    work_future := gpu.queue_on_submitted_work_done(queue, {})
    if work_future.id == 0 {
        return
    }

    // Put the blocking lost-device wait first: wait_any must not sleep behind it
    // and miss the work-done future on the same device.
    wait_info := [2]gpu.Future_Wait_Info {
        {
            future = lost_future,
        },
        {
            future = work_future,
        },
    }
    wait_ptrs := [2]^gpu.Future_Wait_Info{&wait_info[0], &wait_info[1]}
    start := time.tick_now()
    status := gpu.instance_wait_any(fixture.instance, wait_ptrs[:], u64(10 * time.Second))
    testing.expect_value(t, status, gpu.Wait_Status.Success)
    testing.expect(t, wait_info[1].completed, "the work-done future was not completed")
    testing.expect(
        t,
        time.tick_since(start) < 5 * time.Second,
        "wait_any blocked behind the lost-device future",
    )
}

Lost_Destroy_Job :: struct {
    device: gpu.Device,
}

lost_destroy_worker :: proc(raw: rawptr) {
    job := cast(^Lost_Destroy_Job)raw
    time.sleep(20 * time.Millisecond)
    gpu.device_destroy(job.device)
}

@(test)
test_vk_instance_wait_any_lost_wakes :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    future := gpu.device_get_lost_future(fixture.device)
    testing.expect(t, future.id != 0, "the device lost future was not registered")
    if future.id == 0 {
        return
    }

    wait_info := [1]gpu.Future_Wait_Info{{future = future}}
    wait_ptrs := [1]^gpu.Future_Wait_Info{&wait_info[0]}

    job := Lost_Destroy_Job {
        device = fixture.device,
    }
    destroy_thread := thread.create_and_start_with_poly_data(rawptr(&job), lost_destroy_worker)
    defer {
        thread.join(destroy_thread)
        thread.destroy(destroy_thread)
    }

    start := time.tick_now()
    status := gpu.instance_wait_any(fixture.instance, wait_ptrs[:], u64(10 * time.Second))
    elapsed := time.tick_since(start)

    testing.expect_value(t, status, gpu.Wait_Status.Success)
    testing.expect(t, wait_info[0].completed, "the lost future was not completed")
    testing.expect(t, elapsed < 10 * time.Second, "the lost wait timed out")
}

@(test)
test_vk_instance_wait_any_lost_timeout :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    future := gpu.device_get_lost_future(fixture.device)
    testing.expect(t, future.id != 0, "the device lost future was not registered")
    if future.id == 0 {
        return
    }

    wait_info := [1]gpu.Future_Wait_Info{{future = future}}
    wait_ptrs := [1]^gpu.Future_Wait_Info{&wait_info[0]}
    status := gpu.instance_wait_any(fixture.instance, wait_ptrs[:], u64(1 * time.Millisecond))

    testing.expect_value(t, status, gpu.Wait_Status.Timed_Out)
    testing.expect(t, !wait_info[0].completed, "the lost future completed before loss")

    gpu.device_destroy(fixture.device)
}

@(test)
test_vk_instance_wait_any_multiple_devices :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    device2 := gpu.adapter_create_device(fixture.adapter, descriptor)
    if device2 == nil {
        return
    }
    defer gpu.device_release(device2)

    queue1 := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue1)
    queue2 := gpu.device_get_queue(device2)
    defer gpu.queue_release(queue2)

    size := u64(16 << 20)
    src1 := gpu.device_create_buffer(fixture.device, {size = size, usage = {.Copy_Src}})
    if src1 == {} {
        return
    }
    defer gpu.buffer_release(src1)
    dst1 := gpu.device_create_buffer(fixture.device, {size = size, usage = {.Copy_Dst}})
    if dst1 == {} {
        return
    }
    defer gpu.buffer_release(dst1)
    src2 := gpu.device_create_buffer(device2, {size = size, usage = {.Copy_Src}})
    if src2 == {} {
        return
    }
    defer gpu.buffer_release(src2)
    dst2 := gpu.device_create_buffer(device2, {size = size, usage = {.Copy_Dst}})
    if dst2 == {} {
        return
    }
    defer gpu.buffer_release(dst2)

    encoder1 := gpu.device_create_command_encoder(fixture.device)
    if encoder1 == {} {
        return
    }
    defer gpu.command_encoder_release(encoder1)
    gpu.command_encoder_copy_buffer_to_buffer(encoder1, src1, 0, dst1, 0, size)
    command_buffer1 := gpu.command_encoder_finish(encoder1)
    if command_buffer1 != {} {
        defer gpu.command_buffer_release(command_buffer1)
    }

    encoder2 := gpu.device_create_command_encoder(device2)
    if encoder2 == {} {
        return
    }
    defer gpu.command_encoder_release(encoder2)
    gpu.command_encoder_copy_buffer_to_buffer(encoder2, src2, 0, dst2, 0, size)
    command_buffer2 := gpu.command_encoder_finish(encoder2)
    if command_buffer2 != {} {
        defer gpu.command_buffer_release(command_buffer2)
    }

    gpu.queue_submit(queue1, {command_buffer1})
    future1 := gpu.queue_on_submitted_work_done(queue1, {})
    gpu.queue_submit(queue2, {command_buffer2})
    future2 := gpu.queue_on_submitted_work_done(queue2, {})

    wait_info := [2]gpu.Future_Wait_Info{{future = future1}, {future = future2}}
    wait_ptrs := [2]^gpu.Future_Wait_Info{&wait_info[0], &wait_info[1]}

    status := gpu.instance_wait_any(fixture.instance, wait_ptrs[:], u64(10 * time.Second))
    testing.expect_value(t, status, gpu.Wait_Status.Success)
    testing.expect(
        t,
        wait_info[0].completed || wait_info[1].completed,
        "no future completed across the two devices",
    )

    if !wait_info[0].completed || !wait_info[1].completed {
        status = gpu.instance_wait_any(fixture.instance, wait_ptrs[:])
        testing.expect_value(t, status, gpu.Wait_Status.Success)
    }
    testing.expect(t, wait_info[0].completed, "the first device's future did not complete")
    testing.expect(t, wait_info[1].completed, "the second device's future did not complete")
}

@(test)
test_vk_device_poll :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    size := u64(64 << 20)
    src := gpu.device_create_buffer(fixture.device, {size = size, usage = {.Copy_Src}})
    if src == {} {
        return
    }
    defer gpu.buffer_release(src)
    dst := gpu.device_create_buffer(fixture.device, {size = size, usage = {.Copy_Dst}})
    if dst == {} {
        return
    }
    defer gpu.buffer_release(dst)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    gpu.command_encoder_copy_buffer_to_buffer(encoder, src, 0, dst, 0, size)
    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer != {} {
        defer gpu.command_buffer_release(command_buffer)
    }

    index := gpu.queue_submit_for_index(queue, {command_buffer})
    testing.expect(t, index != 0, "the submission did not report an index")
    testing.expect(
        t,
        gpu.device_poll(fixture.device, true, &index),
        "waiting poll did not complete",
    )
    testing.expect(
        t,
        gpu.device_poll(fixture.device, false, &index),
        "completed submission was not idle",
    )
    testing.expect(t, gpu.device_poll(fixture.device, false, nil), "the device was not idle")
    testing.expect(
        t,
        !gpu.device_start_graphics_debugger_capture(fixture.device),
        "Vulkan unexpectedly reported a capture",
    )
    gpu.device_stop_graphics_debugger_capture(fixture.device)
}

@(test)
test_vk_texture_binding_view_dimension :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        usage = {.Texture_Binding},
        dimension = .D2,
        format = .RGBA8_Unorm,
        size = {width = 4, height = 4, depth_or_array_layers = 2},
        mip_level_count = 1,
        sample_count = 1,
    })
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    testing.expect_value(
        t,
        gpu.texture_get_texture_binding_view_dimension(texture),
        gpu.Texture_View_Dimension.D2_Array,
    )
    testing.expect(t, gpu.texture_get_native_metal_texture(texture) == nil)
}

@(test)
test_vk_texture_view_formats_ownership :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    formats := make([]gpu.Texture_Format, 1, context.allocator)
    formats[0] = .RGBA8_Unorm_Srgb

    texture := gpu.device_create_texture(fixture.device, {
        usage = {.Texture_Binding},
        dimension = .D2,
        format = .RGBA8_Unorm,
        size = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count = 1,
        view_formats = formats,
    })
    // The texture must own a copy, so freeing the input cannot invalidate it.
    delete(formats)
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    descriptor := gpu.texture_get_descriptor(texture)
    testing.expect_value(t, len(descriptor.view_formats), 1)
    testing.expect_value(t, descriptor.view_formats[0], gpu.Texture_Format.RGBA8_Unorm_Srgb)
}

@(test)
test_vk_texture_view_default_descriptor :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        usage = {.Texture_Binding},
        dimension = .D2,
        format = .RGBA8_Unorm,
        size = {width = 8, height = 8, depth_or_array_layers = 1},
        mip_level_count = 3,
        sample_count = 1,
    })
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    testing.expect(t, view != {}, "default descriptor did not create a view")
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    view_impl := gpu.vk_texture_view_get_impl(view)
    testing.expect_value(t, view_impl.selector.mip_count, u32(3))
    testing.expect_value(t, view_impl.selector.layer_count, u32(1))

    d3_texture := gpu.device_create_texture(fixture.device, {
        usage = {.Texture_Binding},
        dimension = .D3,
        format = .RGBA8_Unorm,
        size = {width = 4, height = 4, depth_or_array_layers = 4},
    })
    if d3_texture != {} {
        defer gpu.texture_release(d3_texture)
        d3_view := gpu.texture_create_view(d3_texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
        if d3_view != {} {
            defer gpu.texture_view_release(d3_view)
            testing.expect_value(
                t,
                gpu.vk_texture_view_get_impl(d3_view).dimension,
                gpu.Texture_View_Dimension.D3,
            )
        }
    }
}

@(test)
test_vk_texture_view_cube_alignment :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    texture := gpu.device_create_texture(fixture.device, {
        usage = {.Texture_Binding},
        dimension = .D2,
        format = .RGBA8_Unorm,
        size = {width = 8, height = 8, depth_or_array_layers = 12},
        mip_level_count = 1,
        sample_count = 1,
    })
    if texture == {} {
        return
    }
    defer gpu.texture_release(texture)

    valid := gpu.texture_create_view(texture, {
        dimension         = .Cube_Array,
        base_array_layer  = 6,
        array_layer_count = 6,
    })
    testing.expect(t, valid != {}, "aligned cube-array view was rejected")
    if valid != {} {
        gpu.texture_view_release(valid)
    }

    invalid := gpu.texture_create_view(texture, {
        dimension         = .Cube_Array,
        base_array_layer  = 1,
        array_layer_count = 6,
    })
    testing.expect(t, invalid == {}, "unaligned cube-array view was accepted")
    if invalid != {} {
        gpu.texture_view_release(invalid)
    }
}

@(test)
test_vk_sampler_feature_validation :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    sampler := gpu.device_create_sampler(fixture.device, gpu.DEFAULT_SAMPLER_DESCRIPTOR)
    testing.expect(t, sampler != {}, "default sampler was rejected")
    if sampler != {} {
        gpu.sampler_release(sampler)
    }

    border := gpu.device_create_sampler(fixture.device, {
        address_mode_u = .Clamp_To_Border,
    })
    testing.expect(t, border == {}, "Clamp_To_Border was accepted without the feature")
    if border != {} {
        gpu.sampler_release(border)
    }

    zero := gpu.device_create_sampler(fixture.device, {border_color = .Zero})
    testing.expect(t, zero == {}, "border color Zero was accepted without the feature")
    if zero != {} {
        gpu.sampler_release(zero)
    }

    no_anisotropy := gpu.device_create_sampler(fixture.device, {anisotropy_clamp = 0})
    testing.expect(t, no_anisotropy != {}, "zero anisotropy should resolve to the default")
    if no_anisotropy != {} {
        gpu.sampler_release(no_anisotropy)
    }
}

@(test)
test_vk_explicit_bind_group_layout_preserves_sparse_binding :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    src := `
@group(0) @binding(2) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main() {
    out[0] = 42u;
}
`
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(t, module != {}, "WGSL compile failed: %s", vk_test_error_message)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    entries := [1]gpu.Bind_Group_Layout_Entry {
        {
            binding = 2,
            visibility = {.Compute},
            type = gpu.Buffer_Binding_Layout{type = .Storage},
        },
    }
    bg_layout := gpu.device_create_bind_group_layout(fixture.device, {entries = entries[:]})
    testing.expect(t, bg_layout != {}, "sparse bind group layout creation failed")
    if bg_layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(bg_layout)

    pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = []gpu.Bind_Group_Layout{bg_layout},
    })
    testing.expect(t, pipeline_layout != {}, "sparse pipeline layout creation failed")
    if pipeline_layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(pipeline_layout)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = pipeline_layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, pipeline != {}, "sparse-binding pipeline creation failed")
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    out_buffer := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Storage, .Copy_Src},
    })
    readback := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Dst, .Map_Read},
    })
    testing.expect(t, out_buffer != {} && readback != {}, "buffer creation failed")
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bg_layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding = 2,
                resource = gpu.Buffer_Binding{buffer = out_buffer, size = gpu.WHOLE_SIZE},
            },
        },
    })
    testing.expect(t, group != {}, "sparse bind group creation failed")
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)
    encoder := gpu.device_create_command_encoder(fixture.device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out_buffer, 0, readback, 0, 16)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cb == {} {
        return
    }
    defer gpu.command_buffer_release(cb)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cb})

    future := gpu.buffer_map_async(readback, .Read, 0, 16, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(fixture.instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "readback map did not complete")
    if status == .Success {
        ptr := gpu.buffer_get_const_mapped_range(readback, 0, 4)
        if ptr != nil {
            testing.expect_value(t, (cast(^u32)ptr)^, u32(42))
            gpu.buffer_unmap(readback)
        }
    }
}

@(test)
test_vk_alpha_to_coverage_rejects_sample_mask_output :: proc(t: ^testing.T) {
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

    src := `
struct Out {
    @builtin(sample_mask) mask: u32,
    @location(0) color: vec4f,
}
@vertex fn vs() -> @builtin(position) vec4f { return vec4f(); }
@fragment fn fs_mask() -> Out { return Out(1u, vec4f()); }
@fragment fn fs_ok() -> @location(0) vec4f { return vec4f(); }
`
    vk_test_error_message = ""
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(t, module != {}, "WGSL compile failed: %s", vk_test_error_message)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    target := [1]gpu.Color_Target_State{{format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL}}
    make := proc(
        device: gpu.Device,
        module: gpu.Shader_Module,
        targets: []gpu.Color_Target_State,
        entry: string,
        a2c: bool,
    ) -> gpu.Render_Pipeline {
        fragment := gpu.Fragment_State {
            module      = module,
            entry_point = entry,
            targets     = targets,
        }
        multisample := gpu.DEFAULT_MULTISAMPLE_STATE
        multisample.count = 4
        multisample.alpha_to_coverage_enabled = a2c
        return gpu.device_create_render_pipeline(device, {
            vertex = {module = module, entry_point = "vs"},
            fragment = &fragment,
            multisample = multisample,
        })
    }

    Case :: struct {
        entry: string,
        a2c:   bool,
        fail:  bool,
        what:  string,
    }
    cases := [3]Case {
        {"fs_ok", true, false, "alpha-to-coverage with plain fragment output"},
        {"fs_mask", false, false, "sample_mask output without alpha-to-coverage"},
        {"fs_mask", true, true, "sample_mask output with alpha-to-coverage"},
    }
    for c in cases {
        vk_test_error_message = ""
        pipeline := make(device, module, target[:], c.entry, c.a2c)
        if c.fail {
            testing.expectf(
                t,
                pipeline == {} && len(vk_test_error_message) > 0,
                "%s was accepted: %s",
                c.what,
                vk_test_error_message,
            )
        } else {
            testing.expectf(
                t,
                pipeline != {},
                "%s was rejected: %s",
                c.what,
                vk_test_error_message,
            )
        }
        if pipeline != {} {
            gpu.render_pipeline_release(pipeline)
        }
    }
}

@(test)
test_vk_zero_dispatch_is_skipped_without_error :: proc(t: ^testing.T) {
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

    vk_test_error_message = ""
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL {
            code = `
@compute @workgroup_size(1)
fn main() {}
`,
        },
    })
    testing.expectf(t, module != {}, "WGSL compile failed: %s", vk_test_error_message)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)
    pipeline := gpu.device_create_compute_pipeline(device, {
        module      = module,
        entry_point = "main",
    })
    testing.expectf(
        t,
        pipeline != {},
        "compute pipeline creation failed: %s",
        vk_test_error_message,
    )
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    vk_test_error_message = ""
    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_dispatch_workgroups(pass, 0, 1, 1)
    gpu.compute_pass_end(pass)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    testing.expectf(
        t,
        cb != {} && len(vk_test_error_message) == 0,
        "zero dispatch failed: %s",
        vk_test_error_message,
    )
    if cb != {} {
        gpu.command_buffer_release(cb)
    }
}

@(test)
test_vk_command_pool_trim_window_configuration :: proc(t: ^testing.T) {
    default_window := u32(gpu.DEFAULT_VULKAN_COMMAND_POOL_TRIM_WINDOW)
    testing.expect_value(t, gpu.vk_resolve_command_pool_trim_window(0, ""), default_window)
    testing.expect_value(t, gpu.vk_resolve_command_pool_trim_window(1, ""), u32(1))
    testing.expect_value(t, gpu.vk_resolve_command_pool_trim_window(128, "7"), u32(128))
    testing.expect_value(t, gpu.vk_resolve_command_pool_trim_window(0, "7"), u32(7))
    testing.expect_value(t, gpu.vk_resolve_command_pool_trim_window(0, "0"), default_window)
    testing.expect_value(t, gpu.vk_resolve_command_pool_trim_window(0, "abc"), default_window)
    testing.expect_value(
        t,
        gpu.vk_resolve_command_pool_trim_window(0, "4294967296"),
        default_window,
    )
    testing.expect_value(t, gpu.vk_resolve_command_pool_trim_window(0, "-3"), default_window)
}

@(test)
test_vk_command_pool_trim_window_accounting :: proc(t: ^testing.T) {
    state := gpu.vk_command_pool_trim_state_init()
    testing.expect_value(t, state.min_unused, max(u32))
    testing.expect_value(t, state.resets_since_trim, u32(0))

    free_count, trim_pool := gpu.vk_command_pool_trim_record_reset(&state, 2, 3)
    testing.expect_value(t, free_count, u32(0))
    testing.expect(t, !trim_pool, "trim requested before the window elapsed")
    testing.expect_value(t, state.min_unused, u32(2))
    testing.expect_value(t, state.resets_since_trim, u32(1))

    free_count, trim_pool = gpu.vk_command_pool_trim_record_reset(&state, 4, 3)
    testing.expect_value(t, free_count, u32(0))
    testing.expect(t, !trim_pool, "trim requested before the window elapsed")
    testing.expect_value(t, state.min_unused, u32(2))
    testing.expect_value(t, state.resets_since_trim, u32(2))

    free_count, trim_pool = gpu.vk_command_pool_trim_record_reset(&state, 3, 3)
    testing.expect_value(t, free_count, u32(2))
    testing.expect(t, trim_pool, "trim was not requested after the window elapsed")
    testing.expect_value(t, state.min_unused, max(u32))
    testing.expect_value(t, state.resets_since_trim, u32(0))

    // Window one trims to the last reset; zero unused buffers needs no trim.
    free_count, trim_pool = gpu.vk_command_pool_trim_record_reset(&state, 0, 1)
    testing.expect_value(t, free_count, u32(0))
    testing.expect(t, !trim_pool, "trim requested with no unused buffers")
    testing.expect_value(t, state.min_unused, max(u32))

    free_count, trim_pool = gpu.vk_command_pool_trim_record_reset(&state, 5, 1)
    testing.expect_value(t, free_count, u32(5))
    testing.expect(t, trim_pool, "window-one unused buffers were not freed")
    testing.expect_value(t, state.min_unused, max(u32))

    // A zero window is treated as one.
    free_count, trim_pool = gpu.vk_command_pool_trim_record_reset(&state, 1, 0)
    testing.expect_value(t, free_count, u32(1))
    testing.expect(t, trim_pool, "zero trim window was not clamped to one")
}

@(test)
test_vk_command_pool_trim_after_reset :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    adapter_impl := gpu.vk_adapter_get_impl(fixture.adapter)
    instance_impl := gpu.vk_instance_get_impl(adapter_impl.instance)
    instance_impl.command_pool_trim_window = 1
    device_impl := gpu.vk_device_get_impl(fixture.device)

    queue := gpu.device_get_queue(fixture.device)
    defer gpu.queue_release(queue)

    // A compute pass splits the recording into extra command buffers.
    encoder := gpu.device_create_command_encoder(fixture.device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_end(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {
        return
    }
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    gpu.command_buffer_release(cmdbuf)
    testing.expect(
        t,
        gpu.device_poll(fixture.device, true, nil),
        "device poll after split submission failed",
    )

    pool_total := 0
    for &buf in device_impl.submitter.buffers {
        pool_total += len(buf.cmdbuf_pool)
    }
    testing.expect(t, pool_total > 0, "split command buffers were not retained after reset")

    // The next reset has no split buffers in use, so window-one frees the
    // retained pool and trims it.
    encoder = gpu.device_create_command_encoder(fixture.device)
    cmdbuf = gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {
        return
    }
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    gpu.command_buffer_release(cmdbuf)
    testing.expect(
        t,
        gpu.device_poll(fixture.device, true, nil),
        "device poll after empty submission failed",
    )

    pool_total = 0
    for &buf in device_impl.submitter.buffers {
        pool_total += len(buf.cmdbuf_pool)
    }
    testing.expect_value(t, pool_total, 0)
}
