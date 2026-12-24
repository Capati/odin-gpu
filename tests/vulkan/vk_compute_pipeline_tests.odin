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
Regression tests for Vulkan compute pipeline handle validation, failure
rollback, teardown order and bind group layout queries.

The device-backed tests use the shared Vulkan fixture and return quietly when
no adapter is available.
*/

@(private = "file")
vk_compute_pipeline_test_fail_create :: proc "system" (
    device: vk.Device,
    pipeline_cache: vk.PipelineCache,
    create_info_count: u32,
    create_infos: [^]vk.ComputePipelineCreateInfo,
    allocator: ^vk.AllocationCallbacks,
    pipelines: [^]vk.Pipeline,
) -> vk.Result {
    return .ERROR_OUT_OF_HOST_MEMORY
}

@(private = "file")
vk_compute_pipeline_test_destroy_log: [4]int

@(private = "file")
vk_compute_pipeline_test_destroy_log_len: int

@(private = "file")
vk_compute_pipeline_test_original_destroy_pipeline: vk.ProcDestroyPipeline

@(private = "file")
vk_compute_pipeline_test_original_destroy_layout: vk.ProcDestroyPipelineLayout

@(private = "file")
vk_compute_pipeline_test_destroy_pipeline :: proc "system" (
    device: vk.Device,
    pipeline: vk.Pipeline,
    allocator: ^vk.AllocationCallbacks,
) {
    if vk_compute_pipeline_test_destroy_log_len < len(vk_compute_pipeline_test_destroy_log) {
        vk_compute_pipeline_test_destroy_log[vk_compute_pipeline_test_destroy_log_len] = 1
    }
    vk_compute_pipeline_test_destroy_log_len += 1
    vk_compute_pipeline_test_original_destroy_pipeline(device, pipeline, allocator)
}

@(private = "file")
vk_compute_pipeline_test_destroy_layout :: proc "system" (
    device: vk.Device,
    layout: vk.PipelineLayout,
    allocator: ^vk.AllocationCallbacks,
) {
    if vk_compute_pipeline_test_destroy_log_len < len(vk_compute_pipeline_test_destroy_log) {
        vk_compute_pipeline_test_destroy_log[vk_compute_pipeline_test_destroy_log_len] = 2
    }
    vk_compute_pipeline_test_destroy_log_len += 1
    vk_compute_pipeline_test_original_destroy_layout(device, layout, allocator)
}

@(private = "file")
vk_compute_pipeline_test_make_second_device :: proc(
    fixture: VK_Test_Fixture,
) -> gpu.Device {
    descriptor := gpu.Device_Descriptor {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    return gpu.adapter_create_device(fixture.adapter, descriptor)
}

@(private = "file")
vk_compute_pipeline_test_make_simple_module :: proc(device: gpu.Device) -> gpu.Shader_Module {
    return gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL {
            code = `
@compute @workgroup_size(1)
fn main() {}
`,
        },
    })
}

@(test)
test_vk_compute_pipeline_rejects_stale_cross_device_module :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    second_device := vk_compute_pipeline_test_make_second_device(fixture)
    testing.expect(t, second_device != nil, "failed to create the second device")
    if second_device == nil {
        return
    }
    defer gpu.device_release(second_device)

    own_module := gpu.device_create_shader_module_spirv(fixture.device, {
        source = COMPUTE_TEST_SPIRV,
    })
    testing.expect(t, own_module != {}, "failed to create the first device's module")
    if own_module == {} {
        return
    }
    defer gpu.shader_module_release(own_module)

    other_module := gpu.device_create_shader_module_spirv(second_device, {
        source = COMPUTE_TEST_SPIRV,
    })
    testing.expect(t, other_module != {}, "failed to create the second device's module")
    if other_module == {} {
        return
    }
    // Both module tables start empty, so each first module shares a slot and
    // generation even though the devices differ.
    testing.expect_value(t, own_module.handle, other_module.handle)

    // A live module from another device is rejected cleanly.
    live_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module      = other_module,
        entry_point = "main",
    })
    testing.expect(t, live_pipeline == {}, "a module from another device must be rejected")
    if live_pipeline != {} {
        gpu.compute_pipeline_release(live_pipeline)
    }

    // Releasing it leaves a handle that is stale on its own device while its
    // packed slot still names the live local module. Validation must reject it
    // without resolving through the other device's table and panicking.
    gpu.shader_module_release(other_module)

    stale_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module      = other_module,
        entry_point = "main",
    })
    testing.expect(t, stale_pipeline == {}, "a stale module from another device must be rejected")
    if stale_pipeline != {} {
        gpu.compute_pipeline_release(stale_pipeline)
    }
}

@(test)
test_vk_compute_pipeline_rejects_stale_cross_device_layout :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    second_device := vk_compute_pipeline_test_make_second_device(fixture)
    testing.expect(t, second_device != nil, "failed to create the second device")
    if second_device == nil {
        return
    }
    defer gpu.device_release(second_device)

    own_layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, own_layout != {}, "failed to create the first device's layout")
    if own_layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(own_layout)

    other_layout := gpu.device_create_pipeline_layout(second_device, {})
    testing.expect(t, other_layout != {}, "failed to create the second device's layout")
    if other_layout == {} {
        return
    }
    // Both layout tables start empty, so the first layout on each device shares
    // a slot and generation even though the devices differ.
    testing.expect_value(t, own_layout.handle, other_layout.handle)

    module := gpu.device_create_shader_module_spirv(fixture.device, {
        source = COMPUTE_TEST_SPIRV,
    })
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        gpu.pipeline_layout_release(other_layout)
        return
    }
    defer gpu.shader_module_release(module)

    // A live layout from another device is rejected cleanly.
    live_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = other_layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, live_pipeline == {}, "a layout from another device must be rejected")
    if live_pipeline != {} {
        gpu.compute_pipeline_release(live_pipeline)
    }

    // Releasing it makes the handle stale on its own device while its packed
    // slot still matches the live local layout; validation must not panic.
    gpu.pipeline_layout_release(other_layout)

    stale_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = other_layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, stale_pipeline == {}, "a stale layout from another device must be rejected")
    if stale_pipeline != {} {
        gpu.compute_pipeline_release(stale_pipeline)
    }
}

@(test)
test_vk_compute_pipeline_rejects_released_layout_borrowed_by_pipeline :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_compute_pipeline_test_make_simple_module(fixture.device)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, layout != {}, "failed to create the pipeline layout")
    if layout == {} {
        return
    }

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, pipeline != {}, "failed to create the first compute pipeline")
    if pipeline == {} {
        gpu.pipeline_layout_release(layout)
        return
    }

    layout_impl := gpu.vk_pipeline_layout_get_impl(layout)
    testing.expect_value(t, layout_impl.borrows, u32(1))
    gpu.pipeline_layout_release(layout)

    // The pipeline borrow keeps the layout entry alive after the public handle
    // is released, but that released handle must not create another pipeline.
    device_impl := gpu.vk_device_get_impl(fixture.device)
    testing.expect(
        t,
        gpu.dhm_is_valid(
            &device_impl.pipeline_layouts,
            gpu.unpack_handle(gpu.VK_Pipeline_Layout_Handle, layout.handle),
        ),
        "the pipeline borrow should keep the layout entry live",
    )
    second := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, second == {}, "a released layout must not create a second pipeline")
    if second != {} {
        gpu.compute_pipeline_release(second)
    }

    // Releasing the last pipeline drops the borrow and retires the layout.
    gpu.compute_pipeline_release(pipeline)
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.pipeline_layouts,
            gpu.unpack_handle(gpu.VK_Pipeline_Layout_Handle, layout.handle),
        ),
        "releasing the pipeline should retire the borrowed layout",
    )
}

@(test)
test_vk_compute_pipeline_failed_create_releases_borrow_and_owned_layout :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    original_create := device_impl.fp.CreateComputePipelines
    defer device_impl.fp.CreateComputePipelines = original_create
    device_impl.fp.CreateComputePipelines = vk_compute_pipeline_test_fail_create

    spirv_module := gpu.device_create_shader_module_spirv(fixture.device, {
        source = COMPUTE_TEST_SPIRV,
    })
    testing.expect(t, spirv_module != {}, "failed to create the SPIR-V shader module")
    if spirv_module == {} {
        return
    }
    defer gpu.shader_module_release(spirv_module)

    layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, layout != {}, "failed to create the pipeline layout")
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)
    layout_impl := gpu.vk_pipeline_layout_get_impl(layout)

    // An explicit layout is borrowed only while creation is in progress, so a
    // failed Vulkan call must drop the borrow again.
    failed_explicit := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = layout,
        module      = spirv_module,
        entry_point = "main",
    })
    testing.expect(t, failed_explicit == {}, "a failed explicit-layout create must return {}")
    if failed_explicit != {} {
        gpu.compute_pipeline_release(failed_explicit)
    }
    testing.expect_value(t, layout_impl.borrows, u32(0))

    // An inferred layout is owned by creation; failing to create the native
    // pipeline must release and remove it from the device table.
    wgsl_module := vk_compute_pipeline_test_make_simple_module(fixture.device)
    testing.expect(t, wgsl_module != {}, "failed to create the WGSL shader module")
    if wgsl_module == {} {
        return
    }
    defer gpu.shader_module_release(wgsl_module)

    layouts_before := gpu.dhm_len(&device_impl.pipeline_layouts)
    failed_inferred := gpu.device_create_compute_pipeline(fixture.device, {
        module      = wgsl_module,
        entry_point = "main",
    })
    testing.expect(t, failed_inferred == {}, "a failed inferred-layout create must return {}")
    if failed_inferred != {} {
        gpu.compute_pipeline_release(failed_inferred)
    }
    testing.expect_value(t, gpu.dhm_len(&device_impl.pipeline_layouts), layouts_before)
}

@(test)
test_vk_compute_pipeline_subgroup_failure_preserves_layout_borrow :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    if !gpu.adapter_has_feature(fixture.adapter, .Subgroup_Size_Control) {
        return
    }
    descriptor := gpu.Device_Descriptor {
        required_features = {.Subgroup_Size_Control},
        required_limits   = gpu.DEFAULT_DOWNLEVEL_LIMITS,
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    device := gpu.adapter_create_device(fixture.adapter, descriptor)
    testing.expect(t, device != nil, "failed to create the subgroup device")
    if device == nil {
        return
    }
    defer gpu.device_release(device)

    module := vk_compute_pipeline_test_make_simple_module(device)
    testing.expect(t, module != {}, "failed to create the simple shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_pipeline_layout(device, {})
    testing.expect(t, layout != {}, "failed to create the pipeline layout")
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)

    pipeline := gpu.device_create_compute_pipeline(device, {
        layout      = layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, pipeline != {}, "failed to create the baseline compute pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    layout_impl := gpu.vk_pipeline_layout_get_impl(layout)
    testing.expect_value(t, layout_impl.borrows, u32(1))

    // Override-dependent subgroup sizes are not supported yet, so pipeline
    // creation fails after layout resolution but before taking the explicit
    // layout borrow. The existing pipeline's borrow must remain untouched.
    bad_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL {
            code = `
enable subgroup_size_control;
override group_size: u32 = 4u;

@compute @workgroup_size(16) @subgroup_size(group_size)
fn main() {}
`,
        },
    })
    testing.expect(t, bad_module != {}, "failed to create the override subgroup module")
    if bad_module == {} {
        return
    }
    defer gpu.shader_module_release(bad_module)

    gpu.device_push_error_scope(device, .Validation)
    bad_pipeline := gpu.device_create_compute_pipeline(device, {
        layout      = layout,
        module      = bad_module,
        entry_point = "main",
    })
    popped := vk_test_pop_error_scope(device)
    testing.expect(t, bad_pipeline == {}, "an override subgroup size should be rejected")
    if bad_pipeline != {} {
        gpu.compute_pipeline_release(bad_pipeline)
    }
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "override-dependent"),
        "the validation error should name the override-dependent subgroup size",
    )
    testing.expect_value(t, layout_impl.borrows, u32(1))
}

@(test)
test_vk_compute_pipeline_get_bind_group_layout_reports_limit_error :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_compute_pipeline_test_make_simple_module(fixture.device)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, pipeline != {}, "failed to create the compute pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    // An index past the layout's declared groups is empty but not an error.
    gpu.device_push_error_scope(fixture.device, .Validation)
    missing := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    popped := vk_test_pop_error_scope(fixture.device)
    testing.expect(t, missing == {}, "a pipeline without groups should return an empty layout")
    testing.expect_value(t, popped.type, gpu.Error_Type.No_Error)

    // An index at or above max_bind_groups is a validation error.
    limits := gpu.device_get_limits(fixture.device)
    gpu.device_push_error_scope(fixture.device, .Validation)
    out_of_range := gpu.compute_pipeline_get_bind_group_layout(pipeline, limits.max_bind_groups)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect(
        t,
        out_of_range == {},
        "an out-of-range group index should return an empty layout",
    )
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "max_bind_groups"),
        "the validation error should mention max_bind_groups",
    )
}

@(test)
test_vk_compute_pipeline_release_accepts_null_and_stale_handles :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    // Null handles are ignored so callers can release unconditionally.
    gpu.compute_pipeline_release({})

    module := vk_compute_pipeline_test_make_simple_module(fixture.device)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, pipeline != {}, "failed to create the compute pipeline")
    if pipeline == {} {
        return
    }

    gpu.compute_pipeline_release(pipeline)

    // The first release retires the handle and layout; releasing the stale
    // handle again must be a no-op instead of a lookup panic.
    gpu.compute_pipeline_release(pipeline)
    device_impl := gpu.vk_device_get_impl(fixture.device)
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.compute_pipelines,
            gpu.unpack_handle(gpu.VK_Compute_Pipeline_Handle, pipeline.handle),
        ),
        "a released compute pipeline handle should no longer resolve",
    )
}

@(test)
test_vk_compute_pipeline_destroys_pipeline_before_layout :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_compute_pipeline_test_make_simple_module(fixture.device)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, layout != {}, "failed to create the pipeline layout")
    if layout == {} {
        return
    }

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = layout,
        module      = module,
        entry_point = "main",
    })
    testing.expect(t, pipeline != {}, "failed to create the compute pipeline")
    if pipeline == {} {
        gpu.pipeline_layout_release(layout)
        return
    }

    // Release the public layout handle first so the pipeline's borrow is the
    // only thing still holding the layout alive.
    gpu.pipeline_layout_release(layout)

    // No submission has been acquired, so deferred teardown drains immediately
    // on release. Hook both destroy entry points to record their order.
    device_impl := gpu.vk_device_get_impl(fixture.device)
    original_destroy_pipeline := device_impl.fp.DestroyPipeline
    original_destroy_layout := device_impl.fp.DestroyPipelineLayout
    defer device_impl.fp.DestroyPipeline = original_destroy_pipeline
    defer device_impl.fp.DestroyPipelineLayout = original_destroy_layout
    vk_compute_pipeline_test_original_destroy_pipeline = original_destroy_pipeline
    vk_compute_pipeline_test_original_destroy_layout = original_destroy_layout
    device_impl.fp.DestroyPipeline = vk_compute_pipeline_test_destroy_pipeline
    device_impl.fp.DestroyPipelineLayout = vk_compute_pipeline_test_destroy_layout
    vk_compute_pipeline_test_destroy_log_len = 0

    gpu.compute_pipeline_release(pipeline)

    // The pipeline must be destroyed before the layout it was created with.
    testing.expect_value(t, vk_compute_pipeline_test_destroy_log_len, 2)
    testing.expect_value(t, vk_compute_pipeline_test_destroy_log[0], 1)
    testing.expect_value(t, vk_compute_pipeline_test_destroy_log[1], 2)
}
