#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:slice"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan pipeline layouts: validated creation, child-layout ownership and lifetime.

A `Pipeline_Layout` pairs one `vk.PipelineLayout` with the child bind group
layouts it references. Creation validates per-stage and dynamic-offset budgets
across every child, builds the descriptor-set-layout array with the device's
shared empty layout for null slots, and maps `immediate_size` to a single
all-stage push-constant range when non-zero.

The layout borrows each non-null child layout so the Vulkan pipeline layout
stays valid even if the application releases its public handles. Layouts
inferred from shader reflection also own a creation-time reference to their
generated children. Pipelines using an explicit layout increment its borrow
count; once public references and borrows both reach zero, the Vulkan object is
handed to the device deferred deletion queue and the label and handle entry are
removed.
*/

/*
Handle into the device's pipeline-layout table.

The generation-tagged handle maps a public `Pipeline_Layout` to its
`VK_Pipeline_Layout_Impl` entry; stale handles are rejected when resolving the
implementation.
*/
VK_Pipeline_Layout_Handle :: distinct hm.Handle64

/*
Vulkan backend state for one live `Pipeline_Layout`.

The embedded `base` carries the device and shared reference count. The
remaining fields describe the Vulkan pipeline layout, the child bind group
layouts it keeps alive, the cached child implementations used by validation and
draw-time binding, and the borrow count that protects layouts used by pipelines.
*/
VK_Pipeline_Layout_Impl :: struct {
    // Shared device and reference count.
    using base:              _Pipeline_Layout_Impl,
    // Vulkan pipeline layout used by pipeline creation and descriptor binding.
    raw:                     vk.PipelineLayout,
    // Creation-time child layouts; null slots stay zero.
    bind_group_layouts:      [MAX_BIND_GROUPS]Bind_Group_Layout,
    // Number of declared group slots in `bind_group_layouts`.
    bind_group_layout_count: u32,
    // Push-constant bytes exposed by this layout.
    immediate_size:          u32,
    // True for pipeline layouts inferred from shader reflection: the layout
    // keeps creation-time references on its child bind group layouts so they
    // remain usable through `pipeline_get_bind_group_layout`.
    owns_bind_group_layouts: bool,
    // Bitset of the set indexes whose child layout declares at least one entry.
    // A slot outside this mask never requires a bind group, so the per-draw
    // flush skips resolving its child layout.
    nonempty_slots_mask:     u32,
    // Resolved impls of `bind_group_layouts`, filled once at creation; null
    // slots remain nil.
    bind_group_layout_impls: [MAX_BIND_GROUPS]^VK_Bind_Group_Layout_Impl,
    // Handle-table key used for labels and removal.
    handle:                  VK_Pipeline_Layout_Handle,
    // Number of pipelines currently borrowing this layout.
    borrows:                 u32,
}

/*
Resolves `pipeline_layout` to its Vulkan implementation.

Panics for a zero handle, an invalid device or a handle that is no longer live.

Inputs:

- `pipeline_layout`: Public pipeline-layout handle to resolve.
- `loc`: Caller location reported by the lookup assertion.

Returns:

- The live `VK_Pipeline_Layout_Impl` for `pipeline_layout`.
*/
@(require_results)
vk_pipeline_layout_get_impl :: #force_inline proc "contextless" (
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^VK_Pipeline_Layout_Impl {
    // Resolve the owning device once and probe its pipeline-layout table.
    device_impl := vk_device_get_impl(pipeline_layout.device, loc)
    return get_handle_impl(&device_impl.pipeline_layouts, pipeline_layout.handle, loc)
}

/*
Returns the shared `_Pipeline_Layout_Impl` portion of a pipeline layout.

This is the hook wired into the generic instance dispatch, giving core code
access to the device and reference count without exposing Vulkan-specific
fields. Returns `nil` for empty, stale, or publicly released handles so generic
validation can reject them without panicking.
*/
@(require_results)
vk_pipeline_layout_get_internal_impl :: proc "contextless" (
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^_Pipeline_Layout_Impl {
    if pipeline_layout == {} || pipeline_layout.device == nil {
        return nil
    }
    device_impl := vk_device_get_impl(pipeline_layout.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.pipeline_layouts,
        unpack_handle(VK_Pipeline_Layout_Handle, pipeline_layout.handle),
    )
    if impl == nil || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Checks `descriptor` against the device limits and the live child layouts.

The bind group count must fit both the requested device limit and the backend's
fixed `MAX_BIND_GROUPS` slots. Null slots are allowed and still occupy their
index. Non-null entries must be live on `device` and not released, and their
entries are aggregated across layouts to enforce per-stage resource budgets and
pipeline-layout-wide dynamic-offset budgets. The immediate size must be
4-byte-aligned, within `max_immediate_size`, and zero unless the `Immediates`
feature was enabled on the device.

Inputs:

- `device`: Device receiving the pipeline layout.
- `device_impl`: Implementation of `device`, used for its limits and layout table.
- `descriptor`: Public pipeline-layout description to validate.
- `loc`: Caller location attached to validation reports.

Returns:

- `true` when the descriptor can be turned into a Vulkan pipeline layout.
*/
@(require_results)
vk_pipeline_layout_validate :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> bool {
    valid := true
    limits := device_impl.limits

    // The backend stores child layouts in fixed `MAX_BIND_GROUPS` slots, so
    // cap the count at both the device limit and the storage capacity.
    max_groups := min(limits.max_bind_groups, u32(MAX_BIND_GROUPS))
    valid &= gpu_validate(
        device,
        u32(len(descriptor.bind_group_layouts)) <= max_groups,
        "pipeline layout exceeds max_bind_groups",
        loc,
    )

    // Push constants are a 4-byte-aligned byte range bounded by the device
    // limit, and exist only when the application enabled the feature.
    valid &= gpu_validate(
        device,
        descriptor.immediate_size % 4 == 0,
        "pipeline layout immediate size must be 4-byte aligned",
        loc,
    )
    valid &= gpu_validate(
        device,
        descriptor.immediate_size <= limits.max_immediate_size,
        "pipeline layout immediate size exceeds max_immediate_size",
        loc,
    )
    valid &= gpu_validate(
        device,
        descriptor.immediate_size == 0 || device_has_feature(device, .Immediates),
        "pipeline layout immediate size requires the [Immediates] feature",
        loc,
    )

    // Aggregate resource and dynamic-offset counts across every child layout.
    uniform_counts: [3]u32
    storage_counts: [3]u32
    sampled_counts: [3]u32
    sampler_counts: [3]u32
    storage_texture_counts: [3]u32
    dynamic_uniform: u32
    dynamic_storage: u32

    for bgl in descriptor.bind_group_layouts {
        // A null slot is legal and still occupies its group index.
        if bgl == {} {
            continue
        }
        // Reject handles from other devices before touching this device's table;
        // equal slot/generation values in two tables must not alias.
        if bgl.device != device {
            gpu_report_validation_error(device, "bind group layout belongs to another device", loc)
            valid = false
            continue
        }
        // Single lock and probe: liveness and lookup must not race each other or
        // panic on a handle released between two separate checks.
        layout_impl := dhm_get_if_valid(
            &device_impl.bind_group_layouts,
            unpack_handle(VK_Bind_Group_Layout_Handle, bgl.handle),
        )
        if layout_impl == nil {
            gpu_report_validation_error(
                device,
                "pipeline layout names a non-live bind group layout",
                loc,
            )
            valid = false
            continue
        }
        // A released layout can stay live while a borrow holds it, but it cannot
        // be used to create a new pipeline layout.
        if intr.atomic_load_explicit(&layout_impl.ref, .Relaxed) == 0 {
            gpu_report_validation_error(
                device,
                "pipeline layout names a released bind group layout",
                loc,
            )
            valid = false
            continue
        }
        // `entries` is keyed by binding number; a binding array counts its
        // elements individually against every limit its visibility reaches.
        for _, entry in layout_impl.entries {
            array_count := entry.count == 0 ? 1 : entry.count
            #partial switch t in entry.type {
            case Buffer_Binding_Layout:
                // Dynamic offsets count toward the pipeline-layout-wide limit.
                if t.has_dynamic_offset {
                    if t.type == .Uniform {
                        dynamic_uniform += array_count
                    } else {
                        dynamic_storage += array_count
                    }
                }
                for stage in 0 ..< 3 {
                    if vk_stage_visible(entry.visibility, stage) {
                        if t.type == .Uniform {
                            uniform_counts[stage] += array_count
                        } else {
                            storage_counts[stage] += array_count
                        }
                    }
                }
            case Texture_Binding_Layout:
                for stage in 0 ..< 3 {
                    if vk_stage_visible(entry.visibility, stage) {
                        sampled_counts[stage] += array_count
                    }
                }
            case Sampler_Binding_Layout:
                for stage in 0 ..< 3 {
                    if vk_stage_visible(entry.visibility, stage) {
                        sampler_counts[stage] += array_count
                    }
                }
            case Storage_Texture_Binding_Layout:
                for stage in 0 ..< 3 {
                    if vk_stage_visible(entry.visibility, stage) {
                        storage_texture_counts[stage] += array_count
                    }
                }
            case:
            }
        }
    }

    // Check the aggregate per-stage budgets.
    for stage in 0 ..< 3 {
        valid &= gpu_validate(
            device,
            uniform_counts[stage] <= limits.max_uniform_buffers_per_shader_stage,
            "pipeline layout has too many uniform buffers for a stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            storage_counts[stage] <= limits.max_storage_buffers_per_shader_stage,
            "pipeline layout has too many storage buffers for a stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampled_counts[stage] <= limits.max_sampled_textures_per_shader_stage,
            "pipeline layout has too many sampled textures for a stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampler_counts[stage] <= limits.max_samplers_per_shader_stage,
            "pipeline layout has too many samplers for a stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            storage_texture_counts[stage] <= limits.max_storage_textures_per_shader_stage,
            "pipeline layout has too many storage textures for a stage",
            loc,
        )
    }
    // Dynamic offsets share one budget for the whole pipeline layout.
    valid &= gpu_validate(
        device,
        dynamic_uniform <= limits.max_dynamic_uniform_buffers_per_pipeline_layout,
        "pipeline layout has too many dynamic uniform buffers",
        loc,
    )
    valid &= gpu_validate(
        device,
        dynamic_storage <= limits.max_dynamic_storage_buffers_per_pipeline_layout,
        "pipeline layout has too many dynamic storage buffers",
        loc,
    )

    return valid
}

/*
Creates a Vulkan pipeline layout from `descriptor`.

The descriptor is validated first, then each non-null child layout is resolved
to its `vk.DescriptorSetLayout` and borrowed so it outlives the caller's public
handle. Null slots reuse the device's shared empty descriptor-set layout. When
`immediate_size` is non-zero the layout gets one push-constant range covering
all shader stages.

If `vkCreatePipelineLayout` fails, the child borrows taken above are dropped
before returning `{}`.

Inputs:

- `device`: Device that will own the pipeline layout.
- `descriptor`: Public pipeline-layout description.
- `loc`: Caller location forwarded to validation, borrowing and error reports.

Returns:

- The new `Pipeline_Layout` handle, or `{}` when validation or creation fails.
*/
@(require_results)
vk_create_pipeline_layout :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> Pipeline_Layout {
    impl := vk_device_get_impl(device, loc)

    // Reject invalid descriptors before touching Vulkan or borrowing children.
    if !vk_pipeline_layout_validate(device, impl, descriptor, loc) {
        return {}
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Build the descriptor-set-layout array, using the shared empty layout for
    // null slots so every declared group has a valid Vulkan set layout.
    vk_set_layouts := make([]vk.DescriptorSetLayout, len(descriptor.bind_group_layouts), ta)
    nonempty_slots_mask: u32
    for bgl, i in descriptor.bind_group_layouts {
        if bgl == {} {
            vk_set_layouts[i] = impl.vk_empty_descriptor_set_layout
            continue
        }
        bgl_impl := vk_bind_group_layout_get_impl(bgl, loc)
        vk_set_layouts[i] = bgl_impl.raw
        // Only layouts with entries require a bind group at draw time.
        if len(bgl_impl.entries) > 0 {
            nonempty_slots_mask |= u32(1) << u32(i)
        }
        // Keep the child alive even if the caller releases its public handle.
        vk_bind_group_layout_borrow(bgl, loc)
    }

    // A non-zero immediate size becomes one push-constant range covering every
    // stage; the temporary range lives until the Vulkan call below completes.
    push_constant_ranges: []vk.PushConstantRange
    push_constant_range: vk.PushConstantRange
    if descriptor.immediate_size != 0 {
        push_constant_range = vk.PushConstantRange {
            stageFlags = vk.ShaderStageFlags_ALL,
            offset     = 0,
            size       = descriptor.immediate_size,
        }
        push_constant_ranges = slice.from_ptr(&push_constant_range, 1)
    }

    vk_info := vk.PipelineLayoutCreateInfo {
        sType                  = .PIPELINE_LAYOUT_CREATE_INFO,
        flags                  = {},
        setLayoutCount         = u32(len(vk_set_layouts)),
        pSetLayouts            = raw_data(vk_set_layouts),
        pushConstantRangeCount = u32(len(push_constant_ranges)),
        pPushConstantRanges    = raw_data(push_constant_ranges),
    }

    vk_layout: vk.PipelineLayout
    if res := impl.fp.CreatePipelineLayout(impl.vk_device, &vk_info, nil, &vk_layout);
       res != .SUCCESS {
        // No layout exists to own the child borrows, so release them now.
        for bgl in descriptor.bind_group_layouts {
            if bgl != {} {
                vk_bind_group_layout_drop_borrow(bgl, loc)
            }
        }
        vk_try(device, res, "vkCreatePipelineLayout", loc)
        return {}
    }

    layout_impl, pl_handle := add_impl(&impl.pipeline_layouts, VK_Pipeline_Layout_Impl {
        device                  = device,
        raw                     = vk_layout,
        bind_group_layout_count = u32(len(descriptor.bind_group_layouts)),
        immediate_size          = descriptor.immediate_size,
        nonempty_slots_mask     = nonempty_slots_mask,
    })
    copy(layout_impl.bind_group_layouts[:], descriptor.bind_group_layouts)

    // Resolve the child-layout impls once here: the creation loop above
    // already probed each non-null child for its descriptor set layout, and
    // the borrow keeps them alive for this layout's lifetime, so the per-draw
    // validation and flush paths never need to.
    for i in 0 ..< layout_impl.bind_group_layout_count {
        child := layout_impl.bind_group_layouts[i]
        if child != {} {
            layout_impl.bind_group_layout_impls[i] = vk_bind_group_layout_get_impl(child, loc)
        }
    }

    // Store the public label and wrap the table handle for the caller.
    vk_label_set(&impl.labels, .Pipeline_Layout, pack_handle(pl_handle), descriptor.label)
    return new_handle(Pipeline_Layout, device, pl_handle)
}

/*
Returns the pipeline layout's debug label.

The string lives in the device label table keyed by the layout handle
generation, so it stays valid until the next `vk_pipeline_layout_set_label` on
this layout or until the layout is released.
*/
vk_pipeline_layout_get_label :: proc(
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> string {
    impl := vk_pipeline_layout_get_impl(pipeline_layout, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Read the label entry owned by this handle generation.
    return vk_label_get(&device_impl.labels, .Pipeline_Layout, pack_handle(impl.handle))
}

/*
Replaces the pipeline layout's debug label.

The label table clones `label`, and the same text is mirrored onto the Vulkan
pipeline layout for debug utils when that extension is available.
*/
vk_pipeline_layout_set_label :: proc(
    pipeline_layout: Pipeline_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := vk_pipeline_layout_get_impl(pipeline_layout, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Update the host-side label store, then mirror it onto the Vulkan object.
    vk_label_set(&device_impl.labels, .Pipeline_Layout, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .PIPELINE_LAYOUT, impl.raw, label, loc)
}

/*
Increments the pipeline layout's shared reference count.

The reference keeps the handle-table entry alive so callers can share a
`Pipeline_Layout` without copying its implementation.
*/
vk_pipeline_layout_add_ref :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    impl := vk_pipeline_layout_get_impl(pipeline_layout, loc)
    // The shared refcount keeps the handle-table entry alive.
    add_ref(impl, loc)
}

/*
Registers a non-owning borrow that keeps the pipeline layout alive.

Pipelines created with an explicit layout call this while they exist and drop
the borrow when they are destroyed. Null handles are ignored because pipelines
without a layout use the device's shared empty layout instead.
*/
vk_pipeline_layout_borrow :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    // A null layout handle has nothing to borrow or release.
    if pipeline_layout == {} {
        return
    }
    impl := vk_pipeline_layout_get_impl(pipeline_layout, loc)
    // Keep the layout alive across a public release by its creator.
    impl.borrows += 1
}

/*
Destroys the pipeline layout if no public references or borrows remain.

The Vulkan pipeline layout is queued on the device deferred deletion path before
child borrows are dropped and, for layouts inferred from shader reflection, the
creation-time child references are released. Queueing first keeps dependency
order intact even when the deferred queue destroys the layout synchronously.
The label and handle-table entry are removed after the children are released.
*/
vk_pipeline_layout_destroy_if_unused :: proc(
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) {
    impl := vk_pipeline_layout_get_impl(pipeline_layout, loc)
    // Keep the layout alive while any public reference or pipeline borrow remains.
    if intr.atomic_load_explicit(&impl.ref, .Relaxed) > 0 || impl.borrows > 0 {
        return
    }
    device_impl := vk_device_get_impl(impl.device, loc)

    // Queue the Vulkan layout first so it is destroyed before the child layouts
    // it names, including the synchronous no-submission path.
    resource: VK_Deferred_Resource = impl.raw
    vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)

    // Release every non-null child layout: drop the borrow taken at creation and
    // release the creation-time reference owned by inferred layouts.
    for bgl in impl.bind_group_layouts[:impl.bind_group_layout_count] {
        if bgl == {} {
            continue
        }
        vk_bind_group_layout_drop_borrow(bgl, loc)
        if impl.owns_bind_group_layouts {
            vk_bind_group_layout_release(bgl, loc)
        }
    }
    vk_label_remove(&device_impl.labels, .Pipeline_Layout, pack_handle(impl.handle))
    remove_handle_impl(&device_impl.pipeline_layouts, impl.handle)
}

/*
Drops one pipeline-layout borrow and destroys the layout if it became unused.

Null handles are ignored so pipeline teardown can call this unconditionally. The
borrow counter is clamped at zero to avoid underflow.
*/
vk_pipeline_layout_drop_borrow :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    // A null layout handle was never borrowed.
    if pipeline_layout == {} {
        return
    }
    impl := vk_pipeline_layout_get_impl(pipeline_layout, loc)
    // Ignore unbalanced drops instead of wrapping the unsigned counter.
    if impl.borrows > 0 {
        impl.borrows -= 1
    }
    // The last remaining reference or borrow may have just gone away.
    vk_pipeline_layout_destroy_if_unused(pipeline_layout, loc)
}

/*
Drops one public reference to the pipeline layout.

When the last public reference goes away, the label is cleared and teardown runs
through `vk_pipeline_layout_destroy_if_unused`; remaining pipeline borrows can
keep the layout alive until they are dropped.
*/
vk_pipeline_layout_release :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    impl := vk_pipeline_layout_get_impl(pipeline_layout, loc)
    // Only the final public reference clears the label and checks for teardown.
    if release_ref(impl) {
        device_impl := vk_device_get_impl(impl.device, loc)
        vk_label_remove(&device_impl.labels, .Pipeline_Layout, pack_handle(impl.handle))
        vk_pipeline_layout_destroy_if_unused(pipeline_layout, loc)
    }
}
