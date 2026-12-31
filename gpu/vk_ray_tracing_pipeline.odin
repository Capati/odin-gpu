#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import hm "core:container/handle_map"
import "core:strings"

// Vendor
import vk "vendor:vulkan"

import shader "shader"

/*
Vulkan ray tracing pipelines.

Creates native ray tracing pipelines from reflected WGSL or raw SPIR-V stages,
resolves or infers the pipeline layout, and builds the shader binding table
with one ray-generation group, one miss group and a hit group per intersection.
The pipeline owns its SBT buffer and any inferred bind group layouts while it is
alive and releases both through the device's deferred-deletion queue.
*/

/*
Handle identifying a ray tracing pipeline in the device table.

The handle is distinct from other handle-map keys so it cannot be confused with
another Vulkan resource.
*/
VK_Ray_Tracing_Pipeline_Handle :: distinct hm.Handle64

/*
Recorded state for one Vulkan ray tracing pipeline.

The implementation owns the native pipeline, the shader binding table buffer and
device address, and whether it owns an inferred pipeline layout or borrowed an
explicit one. The base struct carries the shared pipeline fields.
*/
VK_Ray_Tracing_Pipeline_Impl :: struct {
    // Shared pipeline fields: device, layout, empty-layout flag and refcount.
    using base:  _Ray_Tracing_Pipeline_Impl,
    // Native Vulkan ray tracing pipeline.
    vk_pipeline: vk.Pipeline,
    // Whether `layout` is an inferred layout owned by this pipeline.
    owns_layout: bool,
    // Key of this pipeline in the device's ray tracing pipeline table.
    handle:      VK_Ray_Tracing_Pipeline_Handle,

    // Internal shader binding table. The pipeline owns it and `trace_rays`
    // fills the regions from these fields.
    // Host-visible buffer holding the shader group handles.
    sbt:                      VK_Accel_Buffer,
    // Device address aligned to the SBT base alignment.
    sbt_address:              vk.DeviceAddress,
    // Aligned byte stride between shader group handles.
    sbt_stride:               u32,
    // Byte offset of the miss group from `sbt_address`.
    miss_offset:              u64,
    // Byte offset of the first intersection group from `sbt_address`.
    intersection_offset:      u64,
    // Number of intersection hit groups stored in the SBT.
    intersection_group_count: u32,
}

/*
Rounds `value` up to the next multiple of `alignment`.

Inputs:

- `value`: Value to align.
- `alignment`: Alignment; values of zero or one leave `value` unchanged.

Returns:

- `value` rounded up to `alignment`.

Note:

- Assumes `alignment` is a power of two when greater than one.
- Private file helper.
*/
@(private = "file")
vk_align_up_u64 :: proc(value, alignment: u64) -> u64 {
    // Alignment zero or one leaves the value unchanged.
    if alignment <= 1 {
        return value
    }
    return (value + alignment - 1) & ~(alignment - 1)
}

/*
Maps an IR shader stage to its Vulkan ray tracing stage flag.

Inputs:

- `expected`: IR shader stage expected for the pipeline stage.

Returns:

- The matching `vk.ShaderStageFlags` bit for ray generation, miss, any-hit or
  closest-hit; empty for stages without a ray tracing stage mapping.

Note:

- Private file helper.
*/
@(private = "file")
vk_rt_stage_flags :: proc(expected: shader.Ir_Shader_Stage) -> (flags: vk.ShaderStageFlags) {
    // Map only stages that have a Vulkan ray tracing stage bit.
    #partial switch expected {
    case .Ray_Generation:
        return {.RAYGEN_KHR}
    case .Miss:
        return {.MISS_KHR}
    case .Any_Hit:
        return {.ANY_HIT_KHR}
    case .Closest_Hit:
        return {.CLOSEST_HIT_KHR}
    }
    return
}

/*
Validates one ray tracing shader stage and builds its Vulkan stage info.

Inputs:

- `device`: Device that will own the pipeline.
- `device_impl`: Device implementation whose shader module table is queried.
- `stage`: Ray tracing shader stage descriptor.
- `expected`: IR shader stage the entry point must match.
- `public_stage`: Public shader stage stored on the reflected result.
- `temp`: Temporary allocator for cloned entry-point names.

Returns:

- `reflected`: Reflected stage metadata for layout validation and inference.
- `create_info`: Vulkan shader stage create info for pipeline creation.
- `ok`: `true` when the stage is valid and built; `false` after reporting a
  validation error.

Note:

- Rejects empty modules, modules from another device, released modules, empty
  entry-point names and entry points with a mismatched stage.
- Specialization info and the entry-point cstring come from the caller's
  temporary allocator and stay valid through pipeline creation.
- Private file helper.
*/
@(private = "file")
vk_rt_stage_build :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    stage: Ray_Tracing_Stage,
    expected: shader.Ir_Shader_Stage,
    public_stage: Shader_Stage,
    temp: runtime.Allocator,
    loc: runtime.Source_Code_Location,
) -> (
    reflected: VK_Reflected_Stage,
    create_info: vk.PipelineShaderStageCreateInfo,
    ok: bool,
) {
    // Check the handle's device field before probing this device's table, then
    // resolve it once without panicking on stale or recycled handles.
    if stage.module == {} || stage.module.device == nil {
        gpu_report_validation_error(device, "ray tracing pipeline shader module is not live", loc)
        return
    }
    if stage.module.device != device {
        gpu_report_validation_error(
            device,
            "ray tracing pipeline shader module belongs to another device",
            loc,
        )
        return
    }
    module_impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(VK_Shader_Module_Handle, stage.module.handle),
    )
    if module_impl == nil {
        gpu_report_validation_error(device, "ray tracing pipeline shader module is not live", loc)
        return
    }
    if module_impl.device != device {
        gpu_report_validation_error(
            device,
            "ray tracing pipeline shader module belongs to another device",
            loc,
        )
        return
    }
    // A released module can stay live while something still holds it, but it
    // cannot be used for a new pipeline.
    if intr.atomic_load_explicit(&module_impl.ref, .Relaxed) == 0 {
        gpu_report_validation_error(
            device,
            "ray tracing pipeline shader module has been released",
            loc,
        )
        return
    }
    if stage.entry_point == "" {
        gpu_report_validation_error(device, "ray tracing pipeline entry point is empty", loc)
        return
    }

    // Find the entry point and validate its stage against the requested role.
    reflected, ok = vk_reflected_stage_find(
        stage.module,
        stage.entry_point,
        expected,
        public_stage,
        loc,
    )
    if !ok {
        return
    }

    // Build override specialization from the module reflection and options.
    stage_module, specialization_info, specialization_ok :=
        vk_prepare_pipeline_stage_constants(
            device,
            module_impl,
            stage.compilation_options,
            expected,
            public_stage,
            stage.entry_point,
            &reflected,
            loc,
        )
    if !specialization_ok {
        ok = false
        return
    }

    // Clone the entry-point name into temp storage for the Vulkan call.
    create_info = vk.PipelineShaderStageCreateInfo {
        sType               = .PIPELINE_SHADER_STAGE_CREATE_INFO,
        stage               = vk_rt_stage_flags(expected),
        module              = stage_module,
        pName               = strings.clone_to_cstring(stage.entry_point, temp),
        pSpecializationInfo = specialization_info,
    }
    ok = true
    return
}

/*
Validates that an explicit pipeline layout handle can be used for a new pipeline.

Inputs:

- `device`: Device that will own the pipeline.
- `device_impl`: Device implementation whose layout table is queried.
- `layout`: Explicit layout handle; an empty handle is accepted.

Returns:

- `true` when `layout` is empty or names a live pipeline layout on `device`.
- `false` after reporting a validation error for a nil, cross-device, stale or
  released layout.

Note:

- A layout can stay live while another pipeline borrows it; it still cannot be
  used for a new pipeline after its public references were released.
- Private file helper.
*/
@(private = "file")
vk_rt_explicit_layout_ok :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    layout: Pipeline_Layout,
    loc: runtime.Source_Code_Location,
) -> bool {
    // An empty handle asks for an inferred layout or the shared empty layout.
    if layout == {} {
        return true
    }
    // A malformed handle with no device cannot name a live layout.
    if layout.device == nil {
        gpu_report_validation_error(device, "ray tracing pipeline layout is not live", loc)
        return false
    }
    // Reject handles from other devices before touching this device's table.
    if layout.device != device {
        gpu_report_validation_error(
            device,
            "ray tracing pipeline layout belongs to another device",
            loc,
        )
        return false
    }
    // Single lock and probe so liveness and lookup cannot race each other.
    layout_impl := dhm_get_if_valid(
        &device_impl.pipeline_layouts,
        unpack_handle(VK_Pipeline_Layout_Handle, layout.handle),
    )
    if layout_impl == nil {
        gpu_report_validation_error(device, "ray tracing pipeline layout is not live", loc)
        return false
    }
    if layout_impl.device != device {
        gpu_report_validation_error(
            device,
            "ray tracing pipeline layout belongs to another device",
            loc,
        )
        return false
    }
    // A layout can stay live while another pipeline borrows it after its public
    // references were released; it still must not be used for a new pipeline.
    if intr.atomic_load_explicit(&layout_impl.ref, .Relaxed) == 0 {
        gpu_report_validation_error(
            device,
            "ray tracing pipeline layout has been released",
            loc,
        )
        return false
    }
    return true
}

/*
Undoes a layout ownership or borrow decision after pipeline creation fails.

Inputs:

- `descriptor_layout`: Explicit layout handle supplied by the descriptor.
- `resolved_layout`: Layout actually passed to pipeline creation.
- `owns_layout`: Whether `resolved_layout` is an inferred owned layout.
- `borrow_taken`: Whether an explicit borrow was taken from `descriptor_layout`.

Note:

- An owned inferred layout is released; otherwise a taken explicit borrow is
  dropped. No return value; private file helper.
*/
@(private = "file")
vk_rt_layout_cleanup :: proc(
    descriptor_layout: Pipeline_Layout,
    resolved_layout: Pipeline_Layout,
    owns_layout: bool,
    borrow_taken: bool,
    loc: runtime.Source_Code_Location,
) {
    // Release an inferred layout or drop the explicit layout borrow.
    if owns_layout {
        vk_pipeline_layout_release(resolved_layout, loc)
    } else if borrow_taken {
        vk_pipeline_layout_drop_borrow(descriptor_layout, loc)
    }
}

/*
Creates a Vulkan ray tracing pipeline from a ray tracing descriptor.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Ray generation, miss, intersection stages, layout, recursion
  depth and label.

Returns:

- A new `Ray_Tracing_Pipeline` handle, or `{}` when validation, pipeline
  creation or shader-binding-table setup fails.

Note:

- Requires the `Ray_Tracing_Pipelines` feature, the Vulkan ray tracing entry
  points and valid adapter properties.
- Builds one ray-generation stage, one miss stage and a triangle hit group per
  intersection (with optional any-hit stages), then resolves or infers the
  pipeline layout against reflection.
- The pending explicit layout borrow is dropped (or an inferred layout released)
  on every failure path after resolution.
- Allocates and fills a host-visible shader binding table buffer with shader
  group handles and copies its device address into the implementation.
*/
@(require_results)
vk_create_ray_tracing_pipeline :: proc(
    device: Device,
    descriptor: Ray_Tracing_Pipeline_Descriptor,
    loc := #caller_location,
) -> Ray_Tracing_Pipeline {
    impl := vk_device_get_impl(device, loc)

    // Validate the feature, entry points and adapter properties before building
    // stages or touching descriptor contents.
    if !gpu_validate(
        device,
        device_has_feature(device, .Ray_Tracing_Pipelines),
        "ray tracing pipelines require the [Ray_Tracing_Pipelines] feature",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        impl.fp.CreateRayTracingPipelinesKHR != nil &&
        impl.fp.GetRayTracingShaderGroupHandlesKHR != nil,
        "Vulkan ray tracing pipeline functions are unavailable",
        loc,
    ) {
        return {}
    }

    adapter_impl := vk_adapter_get_impl(impl.adapter, loc)
    props, props_ok := adapter_impl.vk_properties.ray_tracing_pipeline.?
    if !gpu_validate(
        device,
        props_ok && props.shaderGroupHandleSize > 0,
        "Vulkan ray tracing pipeline properties are unavailable",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        descriptor.max_recursion_depth > 0,
        "ray tracing pipeline max_recursion_depth must be non-zero",
        loc,
    ) {
        return {}
    }
    // Recursion depth must fit both the WebGPU and Vulkan limits.
    limits := _device_get_internal_impl(device, loc).limits
    if !gpu_validate(
        device,
        descriptor.max_recursion_depth <= limits.max_ray_recursion_depth,
        "ray tracing pipeline max_recursion_depth exceeds max_ray_recursion_depth",
        loc,
    ) {
        return {}
    }
    if !gpu_validate(
        device,
        descriptor.max_recursion_depth <= props.maxRayRecursionDepth,
        "ray tracing pipeline max_recursion_depth exceeds the device limit",
        loc,
    ) {
        return {}
    }
    // Bound the hit group count so SBT sizing cannot overflow u32.
    if !gpu_validate(
        device,
        len(descriptor.intersections) <= 1 << 24,
        "ray tracing pipeline has too many intersection groups",
        loc,
    ) {
        return {}
    }
    // Validate an explicit layout before resolving reflection so stale,
    // cross-device or released handles cannot panic inside the shared resolver.
    if !vk_rt_explicit_layout_ok(device, impl, descriptor.layout, loc) {
        return {}
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Stage and group lists live in temp storage until creation returns.
    reflected_stages: [dynamic]VK_Reflected_Stage
    reflected_stages.allocator = ta
    shader_stages: [dynamic]vk.PipelineShaderStageCreateInfo
    shader_stages.allocator = ta
    groups: [dynamic]vk.RayTracingShaderGroupCreateInfoKHR
    groups.allocator = ta

    // Build ray generation, miss and per-intersection hit groups.
    gen_reflected, gen_info, gen_ok := vk_rt_stage_build(
        device,
        impl,
        descriptor.ray_generation,
        .Ray_Generation,
        .Ray_Generation,
        ta,
        loc,
    )
    if !gen_ok {
        return {}
    }
    append(&shader_stages, gen_info)
    append(&reflected_stages, gen_reflected)

    miss_reflected, miss_info, miss_ok := vk_rt_stage_build(
        device,
        impl,
        descriptor.miss,
        .Miss,
        .Ray_Miss,
        ta,
        loc,
    )
    if !miss_ok {
        return {}
    }
    append(&shader_stages, miss_info)
    append(&reflected_stages, miss_reflected)

    append(&groups, vk.RayTracingShaderGroupCreateInfoKHR {
        sType              = .RAY_TRACING_SHADER_GROUP_CREATE_INFO_KHR,
        type               = .GENERAL,
        generalShader      = 0,
        closestHitShader   = vk.SHADER_UNUSED_KHR,
        anyHitShader       = vk.SHADER_UNUSED_KHR,
        intersectionShader = vk.SHADER_UNUSED_KHR,
    })
    append(&groups, vk.RayTracingShaderGroupCreateInfoKHR {
        sType              = .RAY_TRACING_SHADER_GROUP_CREATE_INFO_KHR,
        type               = .GENERAL,
        generalShader      = 1,
        closestHitShader   = vk.SHADER_UNUSED_KHR,
        anyHitShader       = vk.SHADER_UNUSED_KHR,
        intersectionShader = vk.SHADER_UNUSED_KHR,
    })

    for intersection in descriptor.intersections {
        closest_reflected, closest_info, closest_ok := vk_rt_stage_build(
            device,
            impl,
            intersection.closest_hit,
            .Closest_Hit,
            .Ray_Closest_Hit,
            ta,
            loc,
        )
        if !closest_ok {
            return {}
        }
        closest_index := u32(len(shader_stages))
        append(&shader_stages, closest_info)
        append(&reflected_stages, closest_reflected)

        group := vk.RayTracingShaderGroupCreateInfoKHR {
            sType              = .RAY_TRACING_SHADER_GROUP_CREATE_INFO_KHR,
            type               = .TRIANGLES_HIT_GROUP,
            generalShader      = vk.SHADER_UNUSED_KHR,
            closestHitShader   = closest_index,
            anyHitShader       = vk.SHADER_UNUSED_KHR,
            intersectionShader = vk.SHADER_UNUSED_KHR,
        }
        if any_hit, has_any_hit := intersection.any_hit.?; has_any_hit {
            any_reflected, any_info, any_ok := vk_rt_stage_build(
                device,
                impl,
                any_hit,
                .Any_Hit,
                .Ray_Any_Hit,
                ta,
                loc,
            )
            if !any_ok {
                return {}
            }
            any_index := u32(len(shader_stages))
            append(&shader_stages, any_info)
            append(&reflected_stages, any_reflected)
            group.anyHitShader = any_index
        }
        append(&groups, group)
    }

    // Resolve an explicit layout or infer one from the shader stages.
    resolved_layout, owns_layout, use_fallback, layout_ok := vk_pipeline_layout_resolve_reflected(
        device,
        descriptor.layout,
        reflected_stages[:],
        descriptor.label,
        loc,
    )
    if !layout_ok {
        return {}
    }

    // Select the native layout, taking a borrow for explicit layouts.
    vk_pipeline_layout: vk.PipelineLayout
    layout_borrow_taken := false
    if use_fallback {
        vk_pipeline_layout = impl.vk_empty_pipeline_layout
    } else {
        layout_impl := vk_pipeline_layout_get_impl(resolved_layout, loc)
        vk_pipeline_layout = layout_impl.raw
        if !owns_layout {
            vk_pipeline_layout_borrow(descriptor.layout, loc)
            layout_borrow_taken = true
        }
    }

    create_info := vk.RayTracingPipelineCreateInfoKHR {
        sType                        = .RAY_TRACING_PIPELINE_CREATE_INFO_KHR,
        flags                        = {},
        stageCount                   = u32(len(shader_stages)),
        pStages                      = raw_data(shader_stages[:]),
        groupCount                   = u32(len(groups)),
        pGroups                      = raw_data(groups[:]),
        maxPipelineRayRecursionDepth = descriptor.max_recursion_depth,
        layout                       = vk_pipeline_layout,
        basePipelineHandle           = {},
        basePipelineIndex            = -1,
    }

    // Create the native pipeline synchronously.
    vk_pipeline: vk.Pipeline
    res := impl.fp.CreateRayTracingPipelinesKHR(
        impl.vk_device,
        {},
        impl.pipeline_cache,
        1,
        &create_info,
        nil,
        &vk_pipeline,
    )
    if res != .SUCCESS {
        vk_rt_layout_cleanup(
            descriptor.layout,
            resolved_layout,
            owns_layout,
            layout_borrow_taken,
            loc,
        )
        vk_try(device, res, "vkCreateRayTracingPipelinesKHR", loc)
        return {}
    }

    // Size and align SBT sections from Vulkan group-handle properties.
    handle_size := u32(props.shaderGroupHandleSize)
    handle_alignment := max(u32(props.shaderGroupHandleAlignment), 1)
    base_alignment := max(u32(props.shaderGroupBaseAlignment), 1)
    stride := u32(vk_align_up_u64(u64(handle_size), u64(handle_alignment)))
    intersection_count := u32(len(descriptor.intersections))
    miss_offset := vk_align_up_u64(u64(stride), u64(base_alignment))
    intersection_offset := vk_align_up_u64(miss_offset + u64(stride), u64(base_alignment))
    payload_size := intersection_offset + u64(stride) * u64(intersection_count)
    sbt_size := u64(base_alignment) + payload_size

    // Allocate the SBT buffer and align its device address.
    sbt, sbt_ok := vk_accel_buffer_create(
        device,
        impl,
        vk.DeviceSize(sbt_size),
        {.SHADER_BINDING_TABLE_KHR, .SHADER_DEVICE_ADDRESS},
        true,
        descriptor.label,
        loc,
    )
    if !gpu_validate(device, sbt_ok, "failed to allocate ray tracing shader binding table", loc) {
        impl.fp.DestroyPipeline(impl.vk_device, vk_pipeline, nil)
        vk_rt_layout_cleanup(
            descriptor.layout,
            resolved_layout,
            owns_layout,
            layout_borrow_taken,
            loc,
        )
        return {}
    }

    base_address := vk_accel_buffer_device_address(impl, sbt.buffer, loc)
    if base_address == 0 {
        gpu_report_validation_error(
            device,
            "ray tracing shader binding table has no device address",
            loc,
        )
        vk_accel_buffer_destroy(impl, &sbt, loc)
        impl.fp.DestroyPipeline(impl.vk_device, vk_pipeline, nil)
        vk_rt_layout_cleanup(
            descriptor.layout,
            resolved_layout,
            owns_layout,
            layout_borrow_taken,
            loc,
        )
        return {}
    }
    sbt_address := vk.DeviceAddress(vk_align_up_u64(u64(base_address), u64(base_alignment)))
    base_skip := u64(sbt_address - base_address)
    mapped_base := uintptr(sbt.mapped) + uintptr(base_skip)

    // Zero the payload so padding between handles is deterministic.
    zero_bytes := cast([^]u8)rawptr(mapped_base)
    for i in 0 ..< int(payload_size) {
        zero_bytes[i] = 0
    }

    // Fetch each group's shader handle into its SBT slot.
    group_count := len(descriptor.intersections) + 2
    for group_index in 0 ..< group_count {
        group_offset: u64
        if group_index == 0 {
            group_offset = 0
        } else if group_index == 1 {
            group_offset = miss_offset
        } else {
            group_offset = intersection_offset + u64(stride) * u64(group_index - 2)
        }
        data_ptr := rawptr(mapped_base + uintptr(group_offset))
        handle_res := impl.fp.GetRayTracingShaderGroupHandlesKHR(
            impl.vk_device,
            vk_pipeline,
            u32(group_index),
            1,
            int(handle_size),
            data_ptr,
        )
        if handle_res != .SUCCESS {
            vk_try(device, handle_res, "vkGetRayTracingShaderGroupHandlesKHR", loc)
            vk_accel_buffer_destroy(impl, &sbt, loc)
            impl.fp.DestroyPipeline(impl.vk_device, vk_pipeline, nil)
            vk_rt_layout_cleanup(
                descriptor.layout,
                resolved_layout,
                owns_layout,
                layout_borrow_taken,
                loc,
            )
            return {}
        }
    }

    // Publish the pipeline in the device table and apply its label.
    _, pipeline_handle := add_impl(&impl.ray_tracing_pipelines, VK_Ray_Tracing_Pipeline_Impl {
            device                   = device,
            layout                   = resolved_layout,
            is_empty_layout          = use_fallback,
            vk_pipeline              = vk_pipeline,
            owns_layout              = owns_layout,
            sbt                      = sbt,
            sbt_address              = sbt_address,
            sbt_stride               = stride,
            miss_offset              = miss_offset,
            intersection_offset      = intersection_offset,
            intersection_group_count = intersection_count,
        })

    vk_label_set(
        &impl.labels,
        .Ray_Tracing_Pipeline,
        pack_handle(pipeline_handle),
        descriptor.label,
    )

    return new_handle(Ray_Tracing_Pipeline, device, pipeline_handle)
}

/*
Resolves a ray tracing pipeline handle to its Vulkan implementation.

Inputs:

- `ray_tracing_pipeline`: Pipeline handle to look up in its device table.

Returns:

- Pointer to the live `VK_Ray_Tracing_Pipeline_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
vk_ray_tracing_pipeline_get_impl :: #force_inline proc "contextless" (
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> ^VK_Ray_Tracing_Pipeline_Impl {
    // Resolve through the owning device's ray tracing pipeline table.
    device_impl := vk_device_get_impl(ray_tracing_pipeline.device, loc)
    return get_handle_impl(&device_impl.ray_tracing_pipelines, ray_tracing_pipeline.handle, loc)
}

/*
Returns the generic `_Ray_Tracing_Pipeline_Impl` portion of a pipeline.

Inputs:

- `ray_tracing_pipeline`: Pipeline handle to resolve.

Returns:

- Pointer to the shared base implementation.

Note:

- Panics through `vk_ray_tracing_pipeline_get_impl` when the handle is invalid.
*/
@(require_results)
vk_ray_tracing_pipeline_get_internal_impl :: #force_inline proc "contextless" (
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> ^_Ray_Tracing_Pipeline_Impl {
    return vk_ray_tracing_pipeline_get_impl(ray_tracing_pipeline, loc)
}

/*
Returns the bind group layout at `group_index` for the pipeline's layout.

Inputs:

- `ray_tracing_pipeline`: Pipeline whose layout is queried.
- `group_index`: Bind group slot to read.

Returns:

- The child `Bind_Group_Layout` at `group_index`, or `{}` when the pipeline
  layout is empty or does not declare that group.

Note:

- A `group_index` beyond the device's `max_bind_groups` limit reports a
  validation error before lookup.
*/
@(require_results)
vk_ray_tracing_pipeline_get_bind_group_layout :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := vk_ray_tracing_pipeline_get_impl(ray_tracing_pipeline, loc)
    // Reject an index beyond the device limit before touching the layout.
    limits := _device_get_internal_impl(impl.device, loc).limits
    if group_index >= min(limits.max_bind_groups, u32(MAX_BIND_GROUPS)) {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
    // Pipelines without a layout or with fewer groups return no layout.
    if impl.layout == {} {
        return {}
    }
    layout_impl := vk_pipeline_layout_get_impl(impl.layout, loc)
    if group_index >= layout_impl.bind_group_layout_count {
        return {}
    }
    return layout_impl.bind_group_layouts[group_index]
}

/*
Returns the pipeline's debug label from the device label store.

Inputs:

- `ray_tracing_pipeline`: Pipeline whose label is queried.

Returns:

- The current label string.
*/
vk_ray_tracing_pipeline_get_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) -> string {
    impl := vk_ray_tracing_pipeline_get_impl(ray_tracing_pipeline, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Labels live in the device label store keyed by the pipeline handle.
    return vk_label_get(&device_impl.labels, .Ray_Tracing_Pipeline, pack_handle(impl.handle))
}

/*
Replaces the pipeline's debug label and Vulkan debug-object name.

Inputs:

- `ray_tracing_pipeline`: Pipeline whose label is updated.
- `label`: New label text.
*/
vk_ray_tracing_pipeline_set_label :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    label: string,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pipeline_get_impl(ray_tracing_pipeline, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Update both the label store and the Vulkan debug object name.
    vk_label_set(&device_impl.labels, .Ray_Tracing_Pipeline, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .PIPELINE, impl.vk_pipeline, label, loc)
}

/*
Increments the ray tracing pipeline's reference count.

Inputs:

- `ray_tracing_pipeline`: Pipeline to retain.

Note:

- Balance with `vk_ray_tracing_pipeline_release`.
*/
vk_ray_tracing_pipeline_add_ref :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    impl := vk_ray_tracing_pipeline_get_impl(ray_tracing_pipeline, loc)
    // Retain the pipeline implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a ray tracing pipeline.

Inputs:

- `ray_tracing_pipeline`: Pipeline handle whose reference is dropped.

Note:

- Empty and stale handles are ignored so cleanup can release unconditionally.
- The last reference queues the native pipeline and its SBT buffer for deferred
  destruction, releases an inferred layout or drops an explicit borrow, removes
  the label and retires the device table entry.
*/
vk_ray_tracing_pipeline_release :: proc(
    ray_tracing_pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
) {
    // A zero handle names no live ray tracing pipeline.
    if ray_tracing_pipeline == {} {
        return
    }
    device_impl := vk_device_get_impl(ray_tracing_pipeline.device, loc)
    // Probe once without panicking so a stale handle is treated as a no-op.
    impl := dhm_get_if_valid(
        &device_impl.ray_tracing_pipelines,
        unpack_handle(VK_Ray_Tracing_Pipeline_Handle, ray_tracing_pipeline.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Queue the pipeline before releasing its layout so deferred teardown
        // destroys the pipeline before the layout it references, even when the
        // queue drains synchronously.
        resource: VK_Deferred_Resource = impl.vk_pipeline
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource, loc)
        sbt := impl.sbt

        // Release an inferred layout or drop the explicit layout borrow now that
        // the pipeline itself is already scheduled for deletion.
        if impl.owns_layout {
            vk_pipeline_layout_release(impl.layout, loc)
        } else if !impl.is_empty_layout {
            vk_pipeline_layout_drop_borrow(impl.layout, loc)
        }

        // Park the shader binding table on the deferred queue as well.
        resource = VK_Deferred_Internal_Buffer {
            buffer = sbt,
        }
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource, loc)
        vk_label_remove(&device_impl.labels, .Ray_Tracing_Pipeline, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.ray_tracing_pipelines, impl.handle, loc)
    }
}
