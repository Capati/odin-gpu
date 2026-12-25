#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan compute pipelines: validation, creation, labels and lifetime.

A compute pipeline pairs one compute shader stage with a Vulkan pipeline
layout. An empty descriptor layout is inferred from shader reflection and owned
by the pipeline; an explicit layout is validated against reflection and
borrowed for as long as the pipeline lives. Creation validates the descriptor
before compiling specialization constants or touching Vulkan, and failed
creation rolls back any inferred layout or borrow it acquired.

Release parks the native pipeline on the device deferred queue before releasing
its layout, so Vulkan dependency order holds even when teardown drains
immediately. The descriptor's `cache` handle is not consulted yet; creation
uses the device's shared pipeline cache.
*/

/*
Handle into the device's compute-pipeline table.

The generation-tagged handle maps a public `Compute_Pipeline` to its
`VK_Compute_Pipeline_Impl` entry; stale handles are rejected when an
implementation is resolved through the table.
*/
VK_Compute_Pipeline_Handle :: distinct hm.Handle64

/*
Vulkan backend state for one live `Compute_Pipeline`.

The embedded `base` carries the shared device, resolved layout, reference count
and empty-layout flag. The remaining fields keep the native Vulkan pipeline,
whether the pipeline owns a reflection-inferred layout, and the handle-table key
used for labels and removal.
*/
VK_Compute_Pipeline_Impl :: struct {
    // Shared device, layout, reference count and empty-layout flag.
    using base:  _Compute_Pipeline_Impl,
    // Native Vulkan pipeline created from the compute stage.
    vk_pipeline: vk.Pipeline,
    // True when the pipeline owns an inferred layout that must be released on
    // destruction; explicit layouts are borrowed instead.
    owns_layout: bool,
    // Handle-table key used for labels and removal.
    handle:      VK_Compute_Pipeline_Handle,
}

/*
Creates a compute pipeline from `descriptor`.

Validation checks the entry point, that the shader module and any explicit
pipeline layout are live on `device`, and that an explicit layout has not been
released. The entry point is then resolved against the module's reflection,
specialization constants are encoded from `compilation_options`, and the
pipeline layout is either inferred from reflection or borrowed from the
descriptor. Subgroup stage options are resolved before the native pipeline is
created.

If `vkCreateComputePipelines` fails, the inferred layout or explicit layout
borrow acquired above is released before reporting the Vulkan error and
returning `{}`.

Inputs:

- `device`: Device that owns the new pipeline.
- `descriptor`: Public compute-pipeline description to validate and create.
- `loc`: Caller location forwarded to validation, creation and cleanup.

Returns:

- The new `Compute_Pipeline` handle, or `{}` when validation or creation fails.
*/
@(require_results)
vk_create_compute_pipeline :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    loc := #caller_location,
) -> Compute_Pipeline {
    impl := vk_device_get_impl(device, loc)

    // Validate the stage name and handles before allocating temp storage.
    valid := true
    valid &= gpu_validate(
        device,
        descriptor.entry_point != "",
        "compute shader entry point is empty",
        loc,
    )

    // Check the handle's device field before probing this device's table, then
    // resolve it once without panicking on stale or recycled handles.
    module_impl: ^VK_Shader_Module_Impl
    if descriptor.module == {} {
        gpu_report_validation_error(device, "compute pipeline shader module is not live", loc)
        valid = false
    } else if descriptor.module.device != device {
        gpu_report_validation_error(
            device,
            "compute pipeline shader module belongs to another device",
            loc,
        )
        valid = false
    } else {
        module_impl = dhm_get_if_valid(
            &impl.shader_modules,
            unpack_handle(VK_Shader_Module_Handle, descriptor.module.handle),
        )
        if module_impl == nil {
            gpu_report_validation_error(
                device,
                "compute pipeline shader module is not live",
                loc,
            )
            valid = false
        } else if module_impl.device != device {
            gpu_report_validation_error(
                device,
                "compute pipeline shader module belongs to another device",
                loc,
            )
            valid = false
        } else if intr.atomic_load_explicit(&module_impl.ref, .Relaxed) == 0 {
            gpu_report_validation_error(
                device,
                "compute pipeline shader module has been released",
                loc,
            )
            valid = false
        }
    }

    // An explicit layout can stay live while a borrow holds it after its public
    // handle is released, so probe it single-shot and reject a zero refcount.
    if descriptor.layout != {} {
        if descriptor.layout.device != device {
            gpu_report_validation_error(
                device,
                "compute pipeline layout belongs to another device",
                loc,
            )
            valid = false
        } else {
            layout_impl := dhm_get_if_valid(
                &impl.pipeline_layouts,
                unpack_handle(VK_Pipeline_Layout_Handle, descriptor.layout.handle),
            )
            if layout_impl == nil {
                gpu_report_validation_error(device, "compute pipeline layout is not live", loc)
                valid = false
            } else if layout_impl.device != device {
                gpu_report_validation_error(
                    device,
                    "compute pipeline layout belongs to another device",
                    loc,
                )
                valid = false
            } else if intr.atomic_load_explicit(&layout_impl.ref, .Relaxed) == 0 {
                gpu_report_validation_error(
                    device,
                    "compute pipeline layout has been released",
                    loc,
                )
                valid = false
            }
        }
    }
    if !valid {
        return {}
    }

    // The stage cstring, specialization data and any inferred layout all use
    // temp storage that lives until this procedure returns.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Find the requested entry point in compiled WGSL reflection; raw SPIR-V
    // modules pass through with an empty reflection stage.
    reflected, reflected_ok := vk_reflected_stage_find(
        descriptor.module,
        descriptor.entry_point,
        .Compute,
        .Compute,
        loc,
    )
    if !reflected_ok {
        return {}
    }

    // Encode pipeline overrides into Vulkan specialization constants.
    specialization_info, specialization_ok := vk_build_specialization_info(
        device,
        module_impl.compiled.reflection,
        descriptor.compilation_options,
    )
    if !specialization_ok {
        return {}
    }

    // Explicit layouts are validated against reflection; an empty layout is
    // inferred from reflection, or falls back to the shared empty layout when a
    // raw SPIR-V module has no reflection.
    resolved_layout, owns_layout, use_fallback, layout_ok :=
        vk_pipeline_layout_resolve_reflected(
            device,
            descriptor.layout,
            {reflected},
            descriptor.label,
            loc,
        )
    if !layout_ok {
        return {}
    }

    subgroup_options, subgroup_ok := vk_subgroup_stage_options(
        device      = device,
        module      = descriptor.module,
        entry_point = descriptor.entry_point,
        stage       = .Compute,
        reflected   = reflected,
        loc         = loc,
    )
    if !subgroup_ok {
        // Only an inferred layout has been acquired so far; explicit layout
        // borrows are taken after subgroup validation succeeds.
        if owns_layout {
            vk_pipeline_layout_release(resolved_layout, loc)
        }
        return {}
    }
    subgroup_info: vk.PipelineShaderStageRequiredSubgroupSizeCreateInfo
    has_subgroup_info := subgroup_options.required_size != 0
    if has_subgroup_info {
        subgroup_info = vk.PipelineShaderStageRequiredSubgroupSizeCreateInfo {
            sType                = .PIPELINE_SHADER_STAGE_REQUIRED_SUBGROUP_SIZE_CREATE_INFO,
            requiredSubgroupSize = subgroup_options.required_size,
        }
    }

    // Clone the stage name into temp storage for the duration of pipeline
    // creation and chain optional required-subgroup info through `pNext`.
    stage := vk.PipelineShaderStageCreateInfo {
        sType               = .PIPELINE_SHADER_STAGE_CREATE_INFO,
        flags               = subgroup_options.flags,
        stage               = {.COMPUTE},
        module              = module_impl.vk_shader_module,
        pName               = strings.clone_to_cstring(descriptor.entry_point, ta),
        pSpecializationInfo = specialization_info,
    }
    if has_subgroup_info {
        stage.pNext = &subgroup_info
    }

    vk_pipeline_layout: vk.PipelineLayout
    if use_fallback {
        vk_pipeline_layout = impl.vk_empty_pipeline_layout
    } else {
        layout_impl := vk_pipeline_layout_get_impl(resolved_layout, loc)
        vk_pipeline_layout = layout_impl.raw
        if !owns_layout {
            // Keep an explicit layout alive across a public release while this
            // pipeline still references it.
            vk_pipeline_layout_borrow(descriptor.layout, loc)
        }
    }

    create_info := vk.ComputePipelineCreateInfo {
        sType  = .COMPUTE_PIPELINE_CREATE_INFO,
        flags  = {},
        stage  = stage,
        layout = vk_pipeline_layout,
    }

    vk_pipeline: vk.Pipeline
    if res := impl.fp.CreateComputePipelines(
        impl.vk_device,
        impl.pipeline_cache,
        1,
        &create_info,
        nil,
        &vk_pipeline,
    ); res != .SUCCESS {
        // Drop the inferred layout reference or explicit layout borrow taken
        // above before reporting the failed Vulkan call.
        if owns_layout {
            vk_pipeline_layout_release(resolved_layout, loc)
        } else if !use_fallback {
            vk_pipeline_layout_drop_borrow(descriptor.layout, loc)
        }
        vk_try(device, res, "vkCreateComputePipelines", loc)
        return {}
    }

    // Publish the pipeline in the device table now that the native object exists.
    _, compute_pipeline_handle := add_impl(&impl.compute_pipelines, VK_Compute_Pipeline_Impl {
        device          = device,
        layout          = resolved_layout,
        vk_pipeline     = vk_pipeline,
        is_empty_layout = use_fallback,
        owns_layout     = owns_layout,
    })

    // Labels are cloned into the device store, so `descriptor.label` stays
    // borrowed.
    vk_label_set(
        &impl.labels,
        .Compute_Pipeline,
        pack_handle(compute_pipeline_handle),
        descriptor.label,
    )

    return new_handle(Compute_Pipeline, device, compute_pipeline_handle)
}

/*
Creates a compute pipeline asynchronously.

Vulkan pipeline creation is synchronous, so the pipeline is created right away.
When `callback_info.callback` is set it receives the pipeline and status before
the empty, already-resolved future is returned. Without a callback the pipeline
is released instead of leaked.

Inputs:

- `device`: Device that owns the new pipeline.
- `descriptor`: Public compute-pipeline description to create.
- `callback_info`: Callback and userdata invoked with the result.
- `loc`: Caller location forwarded to pipeline creation.

Returns:

- An empty `Future`; the work is already done.
*/
@(require_results)
vk_create_compute_pipeline_async :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    callback_info: Create_Compute_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    pipeline := vk_create_compute_pipeline(device, descriptor, loc)

    // Report the completed creation immediately when the caller supplied a
    // callback.
    if callback_info.callback != nil {
        status := pipeline == {} ? Create_Pipeline_Async_Status.Validation_Error : .Success
        callback_info.callback(
            status    = status,
            pipeline  = pipeline,
            message   = "",
            userdata1 = callback_info.userdata1,
            userdata2 = callback_info.userdata2,
        )
    } else if pipeline != {} {
        // No callback to hand the pipeline to; do not leak it.
        vk_compute_pipeline_release(pipeline, loc)
    }

    // Vulkan pipeline creation is synchronous here; the work is already done.
    return {}
}

/*
Resolves a public `Compute_Pipeline` to its Vulkan implementation.

Panics with `loc` for an unknown or released handle, so callers must hold a
live reference to the pipeline while using the returned pointer.

Inputs:

- `compute_pipeline`: Public compute-pipeline handle to resolve.
- `loc`: Caller location reported by the lookup assertion.

Returns:

- The live `VK_Compute_Pipeline_Impl` for `compute_pipeline`.
*/
@(require_results)
vk_compute_pipeline_get_impl :: #force_inline proc "contextless" (
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^VK_Compute_Pipeline_Impl {
    // Resolve the owning device once and probe its compute-pipeline table.
    device_impl := vk_device_get_impl(compute_pipeline.device, loc)
    return get_handle_impl(&device_impl.compute_pipelines, compute_pipeline.handle, loc)
}

/*
Returns the shared `_Compute_Pipeline_Impl` portion of a compute pipeline.

This is the hook wired into the generic instance dispatch, giving core code
access to the device, layout and reference count without exposing
Vulkan-specific fields.
*/
@(require_results)
vk_compute_pipeline_get_internal_impl :: #force_inline proc "contextless" (
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^_Compute_Pipeline_Impl {
    // The embedded base is the shared portion returned to generic code.
    return &vk_compute_pipeline_get_impl(compute_pipeline, loc).base
}

/*
Returns the pipeline's bind group layout at `group_index`.

An index at or above the device's `max_bind_groups` limit is reported as a
validation error and returns `{}`. A pipeline created with the shared empty
layout has no bind group layouts, and an index past the layout's declared group
count returns `{}` without an error.

Inputs:

- `compute_pipeline`: Pipeline whose layout should be queried.
- `group_index`: Zero-based bind group index to look up.
- `loc`: Caller location reported for validation errors and lookups.

Returns:

- The bind group layout at `group_index`, or `{}` when out of range.
*/
@(require_results)
vk_compute_pipeline_get_bind_group_layout :: proc(
    compute_pipeline: Compute_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := vk_compute_pipeline_get_impl(compute_pipeline, loc)
    limits := _device_get_internal_impl(impl.device, loc).limits
    if group_index >= limits.max_bind_groups {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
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
Returns the compute pipeline's debug label.

The string lives in the device label table keyed by the pipeline handle
generation, so it stays valid until the next `vk_compute_pipeline_set_label` on
this pipeline or until the pipeline is released.
*/
vk_compute_pipeline_get_label :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> string {
    impl := vk_compute_pipeline_get_impl(compute_pipeline, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Read the label entry owned by this handle generation.
    return vk_label_get(&device_impl.labels, .Compute_Pipeline, pack_handle(impl.handle))
}

/*
Replaces the compute pipeline's debug label.

The label store clones `label` with the device allocator, and the same text is
mirrored onto the native `VkPipeline` for debug utils when available.
*/
vk_compute_pipeline_set_label :: proc(
    compute_pipeline: Compute_Pipeline,
    label: string,
    loc := #caller_location,
) {
    impl := vk_compute_pipeline_get_impl(compute_pipeline, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Update the host-side label store, then mirror it onto the Vulkan pipeline.
    vk_label_set(&device_impl.labels, .Compute_Pipeline, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .PIPELINE, impl.vk_pipeline, label, loc)
}

/*
Increments the compute pipeline's shared reference count.

The reference keeps the handle-table entry alive so callers can share a
`Compute_Pipeline` without copying its implementation.
*/
vk_compute_pipeline_add_ref :: proc(compute_pipeline: Compute_Pipeline, loc := #caller_location) {
    impl := vk_compute_pipeline_get_impl(compute_pipeline, loc)
    // The shared refcount keeps the handle-table entry alive.
    add_ref(impl, loc)
}

/*
Drops one reference and destroys the compute pipeline at zero.

When the last reference goes away the native `VkPipeline` is parked on the
device deferred queue before the layout reference or borrow is released, so the
pipeline is always destroyed before the layout it names. The label and
handle-table entry are removed last. A zero or already released handle is
ignored, which makes duplicate release safe.
*/
vk_compute_pipeline_release :: proc(compute_pipeline: Compute_Pipeline, loc := #caller_location) {
    // A zero handle names no live compute pipeline.
    if compute_pipeline == {} {
        return
    }
    device_impl := vk_device_get_impl(compute_pipeline.device, loc)
    // Probe once without panicking so a stale handle is treated as a no-op.
    impl := dhm_get_if_valid(
        &device_impl.compute_pipelines,
        unpack_handle(VK_Compute_Pipeline_Handle, compute_pipeline.handle),
    )
    // A released or unknown handle has no entry left to drop.
    if impl == nil {
        return
    }
    if release_ref(impl) {
        // Queue the pipeline first: immediate teardown drains the queue before
        // the layout borrow below can destroy the layout it references.
        resource: VK_Deferred_Resource = VK_Deferred_Compute_Pipeline {
            pipeline = impl.vk_pipeline,
        }
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)

        // Release an inferred layout or drop the borrow protecting an explicit
        // one, now that the pipeline itself is already scheduled for deletion.
        if impl.owns_layout {
            vk_pipeline_layout_release(impl.layout, loc)
        } else if !impl.is_empty_layout {
            vk_pipeline_layout_drop_borrow(impl.layout, loc)
        }

        // Remove the label and retire the handle-table entry.
        vk_label_remove(&device_impl.labels, .Compute_Pipeline, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.compute_pipelines, impl.handle)
    }
}
