#+build !js
package vulkan_tests

// Core
import intr "base:intrinsics"
import "core:strings"
import "core:testing"

// Vendor
import vk "vendor:vulkan"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan ray tracing pipeline handle validation, failure
rollback, release ordering, bind group layout queries and device dispatch.

Device-backed tests return quietly when the adapter lacks ray tracing pipeline
support.
*/

@(private = "file")
vk_rt_followup_shader_source :: `
enable ray_tracing_pipeline;

@ray_generation
fn ray_gen() {}

@miss
fn miss() {}
`

@(private = "file")
vk_rt_followup_make_fixture :: proc() -> (
    fixture: VK_Test_Fixture,
    ok: bool,
) {
    fixture.instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if fixture.instance == nil {
        return
    }
    fixture.adapter = gpu.instance_create_adapter(fixture.instance, {})
    if fixture.adapter == {} {
        gpu.instance_release(fixture.instance)
        fixture.instance = nil
        return
    }
    if !gpu.adapter_has_features(fixture.adapter, []gpu.Feature_Name{.Ray_Tracing_Pipelines}) {
        gpu.adapter_release(fixture.adapter)
        fixture.adapter = {}
        gpu.instance_release(fixture.instance)
        fixture.instance = nil
        return
    }
    descriptor := gpu.Device_Descriptor {
        required_features = []gpu.Feature_Name{.Ray_Tracing_Pipelines},
        required_limits   = gpu.adapter_get_limits(fixture.adapter),
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    fixture.device = gpu.adapter_create_device(fixture.adapter, descriptor)
    if fixture.device == nil {
        gpu.adapter_release(fixture.adapter)
        fixture.adapter = {}
        gpu.instance_release(fixture.instance)
        fixture.instance = nil
        return
    }
    ok = true
    return
}

@(private = "file")
vk_rt_followup_make_second_device :: proc(fixture: VK_Test_Fixture) -> gpu.Device {
    descriptor := gpu.Device_Descriptor {
        required_features = []gpu.Feature_Name{.Ray_Tracing_Pipelines},
        required_limits   = gpu.adapter_get_limits(fixture.adapter),
    }
    descriptor.uncaptured_error_callback_info = {
        callback = vk_test_swallow_error,
    }
    return gpu.adapter_create_device(fixture.adapter, descriptor)
}

@(private = "file")
vk_rt_followup_make_module :: proc(device: gpu.Device) -> gpu.Shader_Module {
    return gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = vk_rt_followup_shader_source},
    })
}

@(private = "file")
vk_rt_followup_make_pipeline :: proc(
    device: gpu.Device,
    module: gpu.Shader_Module,
    layout: gpu.Pipeline_Layout = {},
) -> gpu.Ray_Tracing_Pipeline {
    return gpu.device_create_ray_tracing_pipeline(device, {
        layout              = layout,
        ray_generation      = {module = module, entry_point = "ray_gen"},
        miss                = {module = module, entry_point = "miss"},
        max_recursion_depth = 1,
    })
}

@(private = "file")
vk_rt_followup_fail_create :: proc "system" (
    device: vk.Device,
    deferred_operation: vk.DeferredOperationKHR,
    pipeline_cache: vk.PipelineCache,
    create_info_count: u32,
    create_infos: [^]vk.RayTracingPipelineCreateInfoKHR,
    allocator: ^vk.AllocationCallbacks,
    pipelines: [^]vk.Pipeline,
) -> vk.Result {
    return .ERROR_OUT_OF_HOST_MEMORY
}

@(private = "file")
vk_rt_followup_fail_group_handles :: proc "system" (
    device: vk.Device,
    pipeline: vk.Pipeline,
    first_group: u32,
    group_count: u32,
    data_size: int,
    data: rawptr,
) -> vk.Result {
    return .ERROR_OUT_OF_HOST_MEMORY
}

@(private = "file")
vk_rt_followup_failure_destroy_count: int

@(private = "file")
vk_rt_followup_failure_original_destroy_pipeline: vk.ProcDestroyPipeline

@(private = "file")
vk_rt_followup_failure_track_destroy_pipeline :: proc "system" (
    device: vk.Device,
    pipeline: vk.Pipeline,
    allocator: ^vk.AllocationCallbacks,
) {
    vk_rt_followup_failure_destroy_count += 1
    vk_rt_followup_failure_original_destroy_pipeline(device, pipeline, allocator)
}

@(private = "file")
vk_rt_followup_destroy_log: [4]u8

@(private = "file")
vk_rt_followup_destroy_count: int

@(private = "file")
vk_rt_followup_original_destroy_pipeline: vk.ProcDestroyPipeline

@(private = "file")
vk_rt_followup_original_destroy_layout: vk.ProcDestroyPipelineLayout

@(private = "file")
vk_rt_followup_track_destroy_pipeline :: proc "system" (
    device: vk.Device,
    pipeline: vk.Pipeline,
    allocator: ^vk.AllocationCallbacks,
) {
    if vk_rt_followup_destroy_count < len(vk_rt_followup_destroy_log) {
        vk_rt_followup_destroy_log[vk_rt_followup_destroy_count] = 1
    }
    vk_rt_followup_destroy_count += 1
    vk_rt_followup_original_destroy_pipeline(device, pipeline, allocator)
}

@(private = "file")
vk_rt_followup_track_destroy_layout :: proc "system" (
    device: vk.Device,
    layout: vk.PipelineLayout,
    allocator: ^vk.AllocationCallbacks,
) {
    if vk_rt_followup_destroy_count < len(vk_rt_followup_destroy_log) {
        vk_rt_followup_destroy_log[vk_rt_followup_destroy_count] = 2
    }
    vk_rt_followup_destroy_count += 1
    vk_rt_followup_original_destroy_layout(device, layout, allocator)
}

@(test)
test_vk_ray_tracing_pipeline_rejects_stale_cross_device_module :: proc(t: ^testing.T) {
    fixture, ok := vk_rt_followup_make_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    // Empty stage module handles are rejected before any table probe.
    gpu.device_push_error_scope(fixture.device, .Validation)
    empty := vk_rt_followup_make_pipeline(fixture.device, {})
    popped := vk_test_pop_error_scope(fixture.device)
    testing.expect(t, empty == {}, "an empty shader module must be rejected")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "not live"),
        "the validation error should name the module as not live",
    )

    own_module := vk_rt_followup_make_module(fixture.device)
    testing.expect(t, own_module != {}, "failed to create the first device's module")
    if own_module == {} {
        return
    }
    defer gpu.shader_module_release(own_module)

    second_device := vk_rt_followup_make_second_device(fixture)
    testing.expect(t, second_device != nil, "failed to create the second device")
    if second_device == nil {
        return
    }
    defer gpu.device_release(second_device)

    other_module := vk_rt_followup_make_module(second_device)
    testing.expect(t, other_module != {}, "failed to create the second device's module")
    if other_module == {} {
        return
    }
    testing.expect_value(t, own_module.handle, other_module.handle)

    // A live module from another device is rejected cleanly.
    gpu.device_push_error_scope(fixture.device, .Validation)
    live := vk_rt_followup_make_pipeline(fixture.device, other_module)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect(t, live == {}, "a module from another device must be rejected")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "another device"),
        "the validation error should name the device mismatch",
    )

    // Releasing it leaves a stale handle whose slot still matches the live local
    // module; validation must reject it without probing the wrong device table.
    gpu.shader_module_release(other_module)
    gpu.device_push_error_scope(fixture.device, .Validation)
    stale_cross := vk_rt_followup_make_pipeline(fixture.device, other_module)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect(t, stale_cross == {}, "a stale cross-device module must be rejected")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)

    // A stale handle on the local device is rejected by the single-probe table
    // lookup instead of panicking.
    stale_module := vk_rt_followup_make_module(fixture.device)
    testing.expect(t, stale_module != {}, "failed to create the stale module")
    if stale_module == {} {
        return
    }
    gpu.shader_module_release(stale_module)
    gpu.device_push_error_scope(fixture.device, .Validation)
    stale := vk_rt_followup_make_pipeline(fixture.device, stale_module)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect(t, stale == {}, "a stale local module must be rejected")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "not live"),
        "the stale module rejection should report a not-live error",
    )

    // A module entry kept alive after its public reference was released is
    // still rejected when its refcount is zero.
    module_impl := gpu.vk_shader_module_get_impl(own_module)
    intr.atomic_store_explicit(&module_impl.ref, 0, .Relaxed)
    gpu.device_push_error_scope(fixture.device, .Validation)
    released := vk_rt_followup_make_pipeline(fixture.device, own_module)
    popped = vk_test_pop_error_scope(fixture.device)
    intr.atomic_store_explicit(&module_impl.ref, 1, .Relaxed)
    testing.expect(t, released == {}, "a released module must be rejected")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "has been released"),
        "the released module rejection should report a released error",
    )
}

@(test)
test_vk_ray_tracing_pipeline_rejects_stale_cross_device_and_released_layout :: proc(
    t: ^testing.T,
) {
    fixture, ok := vk_rt_followup_make_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_rt_followup_make_module(fixture.device)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    second_device := vk_rt_followup_make_second_device(fixture)
    testing.expect(t, second_device != nil, "failed to create the second device")
    if second_device == nil {
        return
    }
    defer gpu.device_release(second_device)

    own_layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, own_layout != {}, "failed to create the first layout")
    if own_layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(own_layout)

    other_layout := gpu.device_create_pipeline_layout(second_device, {})
    testing.expect(t, other_layout != {}, "failed to create the second layout")
    if other_layout == {} {
        return
    }
    // Both layout tables started empty, so the first layout on each device
    // shares a slot and generation even though the devices differ.
    testing.expect_value(t, own_layout.handle, other_layout.handle)

    // A live layout from another device is rejected cleanly.
    gpu.device_push_error_scope(fixture.device, .Validation)
    live_cross := vk_rt_followup_make_pipeline(fixture.device, module, other_layout)
    popped := vk_test_pop_error_scope(fixture.device)
    testing.expect(t, live_cross == {}, "a layout from another device must be rejected")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "another device"),
        "the validation error should name the device mismatch",
    )

    // Releasing it makes the handle stale on its own device while its packed
    // slot still matches the live local layout.
    gpu.pipeline_layout_release(other_layout)
    gpu.device_push_error_scope(fixture.device, .Validation)
    stale_cross := vk_rt_followup_make_pipeline(fixture.device, module, other_layout)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect(t, stale_cross == {}, "a released cross-device layout must be rejected")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)

    // A stale layout on the local device is rejected before reflection.
    stale_layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, stale_layout != {}, "failed to create the stale layout")
    if stale_layout == {} {
        return
    }
    gpu.pipeline_layout_release(stale_layout)
    gpu.device_push_error_scope(fixture.device, .Validation)
    stale := vk_rt_followup_make_pipeline(fixture.device, module, stale_layout)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect(t, stale == {}, "a stale local layout must be rejected")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "not live"),
        "the stale layout rejection should report a not-live error",
    )

    // A layout whose public references are gone can stay live while another
    // pipeline borrows it, but it must not create new pipelines.
    borrowed_layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, borrowed_layout != {}, "failed to create the borrowed layout")
    if borrowed_layout == {} {
        return
    }
    pipeline_one := vk_rt_followup_make_pipeline(fixture.device, module, borrowed_layout)
    testing.expect(t, pipeline_one != {}, "failed to create the borrowing pipeline")
    if pipeline_one == {} {
        gpu.pipeline_layout_release(borrowed_layout)
        return
    }
    layout_impl := gpu.vk_pipeline_layout_get_impl(borrowed_layout)
    testing.expect_value(t, layout_impl.borrows, u32(1))
    gpu.pipeline_layout_release(borrowed_layout)

    gpu.device_push_error_scope(fixture.device, .Validation)
    pipeline_two := vk_rt_followup_make_pipeline(fixture.device, module, borrowed_layout)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect(t, pipeline_two == {}, "a released layout must be rejected")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "has been released"),
        "the released layout rejection should report a released error",
    )
    if pipeline_two != {} {
        gpu.ray_tracing_pipeline_release(pipeline_two)
    }
    testing.expect_value(t, layout_impl.borrows, u32(1))

    gpu.ray_tracing_pipeline_release(pipeline_one)
    device_impl := gpu.vk_device_get_impl(fixture.device)
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.pipeline_layouts,
            gpu.unpack_handle(gpu.VK_Pipeline_Layout_Handle, borrowed_layout.handle),
        ),
        "releasing the pipeline should retire the borrowed layout",
    )
}

@(test)
test_vk_ray_tracing_pipeline_failed_create_releases_borrow_and_owned_layout :: proc(
    t: ^testing.T,
) {
    fixture, ok := vk_rt_followup_make_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    original_create := device_impl.fp.CreateRayTracingPipelinesKHR
    defer device_impl.fp.CreateRayTracingPipelinesKHR = original_create
    device_impl.fp.CreateRayTracingPipelinesKHR = vk_rt_followup_fail_create

    module := vk_rt_followup_make_module(fixture.device)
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
    defer gpu.pipeline_layout_release(layout)
    layout_impl := gpu.vk_pipeline_layout_get_impl(layout)

    // An explicit layout is borrowed only while creation is in progress, so a
    // failed Vulkan call must drop the borrow again.
    failed_explicit := vk_rt_followup_make_pipeline(fixture.device, module, layout)
    testing.expect(t, failed_explicit == {}, "a failed explicit-layout create must return {}")
    if failed_explicit != {} {
        gpu.ray_tracing_pipeline_release(failed_explicit)
    }
    testing.expect_value(t, layout_impl.borrows, u32(0))

    // An inferred layout is owned by creation; failing to create the native
    // pipeline must release and remove it from the device table.
    layouts_before := gpu.dhm_len(&device_impl.pipeline_layouts)
    failed_inferred := vk_rt_followup_make_pipeline(fixture.device, module)
    testing.expect(t, failed_inferred == {}, "a failed inferred-layout create must return {}")
    if failed_inferred != {} {
        gpu.ray_tracing_pipeline_release(failed_inferred)
    }
    testing.expect_value(t, gpu.dhm_len(&device_impl.pipeline_layouts), layouts_before)
}

@(test)
test_vk_ray_tracing_pipeline_group_handle_failure_releases_resources :: proc(t: ^testing.T) {
    fixture, ok := vk_rt_followup_make_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    original_group_handles := device_impl.fp.GetRayTracingShaderGroupHandlesKHR
    defer device_impl.fp.GetRayTracingShaderGroupHandlesKHR = original_group_handles
    device_impl.fp.GetRayTracingShaderGroupHandlesKHR = vk_rt_followup_fail_group_handles

    original_destroy_pipeline := device_impl.fp.DestroyPipeline
    defer device_impl.fp.DestroyPipeline = original_destroy_pipeline
    vk_rt_followup_failure_original_destroy_pipeline = original_destroy_pipeline
    device_impl.fp.DestroyPipeline = vk_rt_followup_failure_track_destroy_pipeline
    vk_rt_followup_failure_destroy_count = 0

    module := vk_rt_followup_make_module(fixture.device)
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
    defer gpu.pipeline_layout_release(layout)
    layout_impl := gpu.vk_pipeline_layout_get_impl(layout)

    // The pipeline and SBT already exist when group handle retrieval fails, so
    // the failed create must destroy the pipeline, drop the explicit borrow and
    // release any owned inferred layout.
    failed_explicit := vk_rt_followup_make_pipeline(fixture.device, module, layout)
    testing.expect(t, failed_explicit == {}, "a failed handle fetch must return {}")
    if failed_explicit != {} {
        gpu.ray_tracing_pipeline_release(failed_explicit)
    }
    testing.expect_value(t, layout_impl.borrows, u32(0))
    testing.expect_value(t, vk_rt_followup_failure_destroy_count, 1)

    layouts_before := gpu.dhm_len(&device_impl.pipeline_layouts)
    pipelines_before := gpu.dhm_len(&device_impl.ray_tracing_pipelines)
    vk_rt_followup_failure_destroy_count = 0
    failed_inferred := vk_rt_followup_make_pipeline(fixture.device, module)
    testing.expect(t, failed_inferred == {}, "a failed inferred create must return {}")
    if failed_inferred != {} {
        gpu.ray_tracing_pipeline_release(failed_inferred)
    }
    testing.expect_value(t, gpu.dhm_len(&device_impl.pipeline_layouts), layouts_before)
    testing.expect_value(t, gpu.dhm_len(&device_impl.ray_tracing_pipelines), pipelines_before)
    testing.expect_value(t, vk_rt_followup_failure_destroy_count, 1)
}

@(test)
test_vk_ray_tracing_pipeline_get_bind_group_layout_reports_limit_error :: proc(t: ^testing.T) {
    fixture, ok := vk_rt_followup_make_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_rt_followup_make_module(fixture.device)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := vk_rt_followup_make_pipeline(fixture.device, module)
    testing.expect(t, pipeline != {}, "failed to create the ray tracing pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.ray_tracing_pipeline_release(pipeline)

    // An index past the layout's declared groups is empty but not an error.
    gpu.device_push_error_scope(fixture.device, .Validation)
    missing := gpu.ray_tracing_pipeline_get_bind_group_layout(pipeline, 0)
    popped := vk_test_pop_error_scope(fixture.device)
    testing.expect(
        t,
        missing == {},
        "a pipeline without groups should return an empty layout",
    )
    testing.expect_value(t, popped.type, gpu.Error_Type.No_Error)

    // The device limit is capped by the fixed backend storage; an index at the
    // cap must be reported even when the device's limit is larger.
    device_impl := gpu.vk_device_get_impl(fixture.device)
    original_limit := device_impl.limits.max_bind_groups
    defer device_impl.limits.max_bind_groups = original_limit
    device_impl.limits.max_bind_groups = u32(gpu.MAX_BIND_GROUPS) + 4

    gpu.device_push_error_scope(fixture.device, .Validation)
    capped := gpu.ray_tracing_pipeline_get_bind_group_layout(pipeline, u32(gpu.MAX_BIND_GROUPS))
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect(t, capped == {}, "an index past MAX_BIND_GROUPS should return an empty layout")
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    testing.expect(
        t,
        strings.contains(vk_test_pop_error_message(&popped), "max_bind_groups"),
        "the validation error should mention max_bind_groups",
    )

    // An index at or above the restored max_bind_groups limit is also an error.
    device_impl.limits.max_bind_groups = original_limit
    gpu.device_push_error_scope(fixture.device, .Validation)
    out_of_range := gpu.ray_tracing_pipeline_get_bind_group_layout(pipeline, original_limit)
    popped = vk_test_pop_error_scope(fixture.device)
    testing.expect(
        t,
        out_of_range == {},
        "an out-of-range group index should return an empty layout",
    )
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
}

@(test)
test_vk_ray_tracing_pipeline_release_accepts_null_and_stale_handles :: proc(t: ^testing.T) {
    fixture, ok := vk_rt_followup_make_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    // Null handles are ignored so callers can release unconditionally.
    gpu.ray_tracing_pipeline_release({})

    module := vk_rt_followup_make_module(fixture.device)
    testing.expect(t, module != {}, "failed to create the shader module")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := vk_rt_followup_make_pipeline(fixture.device, module)
    testing.expect(t, pipeline != {}, "failed to create the ray tracing pipeline")
    if pipeline == {} {
        return
    }

    gpu.ray_tracing_pipeline_release(pipeline)

    // The first release retires the handle, SBT and inferred layout; releasing
    // the stale handle again must be a no-op instead of a lookup panic.
    gpu.ray_tracing_pipeline_release(pipeline)
    device_impl := gpu.vk_device_get_impl(fixture.device)
    testing.expect(
        t,
        !gpu.dhm_is_valid(
            &device_impl.ray_tracing_pipelines,
            gpu.unpack_handle(gpu.VK_Ray_Tracing_Pipeline_Handle, pipeline.handle),
        ),
        "a released ray tracing pipeline handle should no longer resolve",
    )
}

@(test)
test_vk_ray_tracing_pipeline_destroys_pipeline_before_layout :: proc(t: ^testing.T) {
    fixture, ok := vk_rt_followup_make_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    module := vk_rt_followup_make_module(fixture.device)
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
    pipeline := vk_rt_followup_make_pipeline(fixture.device, module, layout)
    testing.expect(t, pipeline != {}, "failed to create the explicit-layout pipeline")
    if pipeline == {} {
        gpu.pipeline_layout_release(layout)
        return
    }
    // Release the public layout handle; the pipeline borrow keeps it alive.
    gpu.pipeline_layout_release(layout)

    device_impl := gpu.vk_device_get_impl(fixture.device)
    original_destroy_pipeline := device_impl.fp.DestroyPipeline
    original_destroy_layout := device_impl.fp.DestroyPipelineLayout
    defer device_impl.fp.DestroyPipeline = original_destroy_pipeline
    defer device_impl.fp.DestroyPipelineLayout = original_destroy_layout
    vk_rt_followup_original_destroy_pipeline = original_destroy_pipeline
    vk_rt_followup_original_destroy_layout = original_destroy_layout
    vk_rt_followup_destroy_count = 0
    device_impl.fp.DestroyPipeline = vk_rt_followup_track_destroy_pipeline
    device_impl.fp.DestroyPipelineLayout = vk_rt_followup_track_destroy_layout

    // No command buffer was ever acquired, so the deferred release queues drain
    // synchronously. The pipeline must be destroyed before its layout.
    gpu.ray_tracing_pipeline_release(pipeline)
    testing.expect_value(t, vk_rt_followup_destroy_count, 2)
    if vk_rt_followup_destroy_count >= 2 {
        testing.expect_value(t, vk_rt_followup_destroy_log[0], u8(1))
        testing.expect_value(t, vk_rt_followup_destroy_log[1], u8(2))
    }

    // Null and already-released handles are no-ops.
    gpu.ray_tracing_pipeline_release({})
    gpu.ray_tracing_pipeline_release(pipeline)
    testing.expect_value(t, vk_rt_followup_destroy_count, 2)

    // An inferred layout owned by the pipeline is also destroyed after the
    // pipeline itself.
    inferred := vk_rt_followup_make_pipeline(fixture.device, module)
    testing.expect(t, inferred != {}, "failed to create the inferred-layout pipeline")
    if inferred == {} {
        return
    }
    vk_rt_followup_destroy_count = 0
    gpu.ray_tracing_pipeline_release(inferred)
    testing.expect_value(t, vk_rt_followup_destroy_count, 2)
    if vk_rt_followup_destroy_count >= 2 {
        testing.expect_value(t, vk_rt_followup_destroy_log[0], u8(1))
        testing.expect_value(t, vk_rt_followup_destroy_log[1], u8(2))
    }
}
