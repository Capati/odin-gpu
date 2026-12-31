#+vet explicit-allocators
package gpu

import "core:fmt"

/*
Pipeline layout lifetime and creation.

A `Pipeline_Layout` maps bind group slots and optional immediate data for
pipelines. This file owns descriptor validation and dispatch while backends
allocate and borrow the native layout objects.
*/

/*
Handle to a pipeline layout.

A `Pipeline_Layout` describes the available binding groups of a pipeline. It
can be created with `device_create_pipeline_layout`.

Corresponds to [WebGPU
`GPUPipelineLayout`](https://gpuweb.github.io/gpuweb/#gpupipelinelayout).
*/
Pipeline_Layout :: distinct Handle

/*
Describes a `Pipeline_Layout`.

For use with `device_create_pipeline_layout`.

Corresponds to [WebGPU `GPUPipelineLayoutDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpupipelinelayoutdescriptor).
*/
Pipeline_Layout_Descriptor :: struct {
    // Debug label of the pipeline layout. This will show up in graphics
    // debuggers for easy identification.
    label:              string,
    // Bind groups that this pipeline uses. The first entry provides all the
    // bindings for "set = 0", the second for "set = 1", and so on.
    bind_group_layouts: []Bind_Group_Layout,
    // The number of bytes of immediate data allocated for shader use. The
    // `var<immediate>`s in the shader attached to this pipeline must be equal
    // to or smaller than this size.
    //
    // If this value is non-zero, `Immediates` must be enabled.
    immediate_size:     u32,
}

/*
Advanced options for use when a pipeline is compiled.
*/
Pipeline_Compilation_Options :: struct {
    // Specifies pipeline-overridable constant values in the shader module.
    //
    // If an `@id` attribute was specified on the declaration, the key must be
    // the pipeline constant ID as a decimal ASCII number; otherwise it is the
    // constant's identifier name. If a constant is specified more than once,
    // the last value wins. Values may represent any concrete scalar type.
    constants:                        []Constant_Entry,
    // Whether workgroup-scoped memory is zero-initialized for this stage.
    //
    // Required by the WebGPU spec, but may impose overhead that cross-platform
    // applications can avoid.
    zero_initialize_workgroup_memory: bool,
}

/*
A key-value pair used to override a pipeline-overridable constant in a shader.

Corresponds to [`GPUConstantEntry`](https://www.w3.org/TR/webgpu/#dictdef-gpuconstantentry)
(the entry type of the `constants` dictionary).
*/
Constant_Entry :: struct {
    // Name of the pipeline-overridable constant as declared in the shader
    // (the identifier after `@id` or the explicit override name).
    key:   string,
    // Value to assign to the constant. Converted to the constant's shader type
    // (bool, i32, u32, f32, or f16).
    value: f64,
}

/*
Reports the first duplicate key in a pipeline constant list.

Inputs:

- `constants`: Requested pipeline constant entries.

Returns:

- The duplicated key and `true`, or an empty string and `false`.

Note:

- WebGPU models `constants` as a record, so duplicate keys cannot occur there.
  This slice-based API rejects them instead of silently choosing one value.
*/
pipeline_constants_duplicate_key :: proc(constants: []Constant_Entry) -> (key: string, duplicate: bool) {
    seen := make(map[string]bool, context.temp_allocator)
    for constant in constants {
        if seen[constant.key] {
            return constant.key, true
        }
        seen[constant.key] = true
    }
    return "", false
}

/*
Validates that a pipeline constant list has no duplicate keys.

Returns `true` when the list is valid. On a duplicate, reports a validation
error through `device` and returns `false`.
*/
pipeline_constants_validate_unique :: proc(
    device: Device,
    constants: []Constant_Entry,
    loc := #caller_location,
) -> bool {
    key, duplicate := pipeline_constants_duplicate_key(constants)
    return gpu_validate(
        device,
        !duplicate,
        fmt.tprintf("pipeline constant '%s' is specified more than once", key),
        loc,
    )
}

/*
Validates that every required override key is present in the supplied list.

Required keys are statically used overrides without a default value. Reports a
validation error and returns `false` when one is missing.
*/
pipeline_constants_validate_required :: proc(
    device: Device,
    required_keys: []string,
    constants: []Constant_Entry,
    loc := #caller_location,
) -> bool {
    supplied := make(map[string]bool, context.temp_allocator)
    for constant in constants {
        supplied[constant.key] = true
    }
    for key in required_keys {
        if !supplied[key] {
            return gpu_validate(
                device,
                false,
                fmt.tprintf(
                    "pipeline overridable constant '%s' has no default and was not supplied",
                    key,
                ),
                loc,
            )
        }
    }
    return true
}

/*
Creates a pipeline layout.

`bind_group_layouts` maps group 0, 1, ... to their layouts; a null handle
occupies its slot without requiring a bind group. `immediate_size` must be
4-byte aligned, within `max_immediate_size`, and zero unless the `Immediates`
feature is enabled.

Inputs:

- `device`: Device that will own the pipeline layout.
- `descriptor`: Public pipeline-layout description to validate.

Returns:

- The new `Pipeline_Layout`, or `{}` when the descriptor is invalid or creation
  fails.

Note:

- Child bind group layouts must be live and owned by the same device; a released
  layout cannot be used to create a new pipeline layout.
*/
device_create_pipeline_layout :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> Pipeline_Layout {
    api := _device_get_device_api_impl(device, loc)

    // Validate child layout liveness, group/immediate limits and aggregated
    // per-stage resource budgets before any backend builds native state.
    if !_validate_pipeline_layout_descriptor(device, descriptor, loc) {
        return {}
    }
    return api.create_pipeline_layout(device, descriptor, loc)
}

/*
Returns the pipeline layout's debug label.

The string is owned by the pipeline layout and stays valid until the next
`pipeline_layout_set_label()` or until the pipeline layout is released.

Inputs:

- `pipeline_layout`: Pipeline layout whose label is queried.

Returns:

- The layout's current debug label.
*/
pipeline_layout_get_label :: proc(
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> string {
    api := _device_get_device_api_impl(pipeline_layout.device, loc)
    // The backend owns the label storage for the layout.
    return api.pipeline_layout_get_label(pipeline_layout, loc)
}

/*
Sets the pipeline layout's debug label.

The pipeline layout keeps its own copy of `label`, so the caller may release
its copy immediately after this call.

Inputs:

- `pipeline_layout`: Pipeline layout whose label is updated.
- `label`: New debug label.
*/
pipeline_layout_set_label :: proc(
    pipeline_layout: Pipeline_Layout,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(pipeline_layout.device, loc)
    // Let the backend copy the label into layout-owned storage.
    api.pipeline_layout_set_label(pipeline_layout, label, loc)
}

/*
Increments the pipeline layout's reference count.

Inputs:

- `pipeline_layout`: Pipeline layout receiving another reference.

Note:

- Every `pipeline_layout_add_ref()` call must be balanced by a release.
*/
pipeline_layout_add_ref :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    api := _device_get_device_api_impl(pipeline_layout.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.pipeline_layout_add_ref(pipeline_layout, loc)
}

/*
Decrements the pipeline layout's reference count, destroying it at zero.

Inputs:

- `pipeline_layout`: Pipeline layout whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
pipeline_layout_release :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if pipeline_layout == {} {
        return
    }
    api := _device_get_device_api_impl(pipeline_layout.device, loc)
    // Let the backend drop its reference and free at zero.
    api.pipeline_layout_release(pipeline_layout, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared pipeline-layout state embedded at the start of every native implementation.
*/
_Pipeline_Layout_Impl :: struct {
    // Backend device that owns the layout.
    device: Device,
    ref:    Ref_Count_Type,
    // Number of declared bind group slots in the layout, including null slots.
    bind_group_layout_count: u32,
}

/*
Resolves a pipeline layout to its shared metadata header.

Inputs:

- `pipeline_layout`: Public pipeline-layout handle to resolve.

Returns:

- The shared layout header, or `nil` when the handle is not live.
*/
_pipeline_layout_get_internal_impl :: #force_inline proc "contextless" (
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^_Pipeline_Layout_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if pipeline_layout == {} || pipeline_layout.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(pipeline_layout.device, loc)
    return api.pipeline_layout_get_internal_impl(pipeline_layout, loc)
}

/*
Core pipeline-layout descriptor validation.

Checks the bind-group count and immediate-data constraints, resolves every
non-null child layout through the safe lookup, and aggregates per-stage resource
budgets and dynamic-offset counts across all children.

Inputs:

- `device`: Device whose limits, features and child layout tables are checked.
- `descriptor`: Public pipeline-layout description to validate.

Returns:

- `true` when every child layout and aggregate budget is valid.

Note:

- Null group slots are legal and still occupy their index.
- A released child layout stays live while borrowed, but cannot be used to
  create a new pipeline layout.
*/
_validate_pipeline_layout_descriptor :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> bool {
    device_impl := _device_get_internal_impl(device, loc)
    limits := device_impl.limits
    valid := true

    // Backend child-layout arrays are fixed-size, so cap the group count by
    // both the negotiated limit and the shared maximum.
    max_groups := min(limits.max_bind_groups, u32(MAX_BIND_GROUPS))
    valid &= gpu_validate(
        device,
        u32(len(descriptor.bind_group_layouts)) <= max_groups,
        "pipeline layout exceeds max_bind_groups",
        loc,
    )

    // Push constants are a 4-byte-aligned range bounded by the device limit and
    // only usable when the feature was enabled.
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

    // Aggregate per-stage resource and pipeline-layout-wide dynamic budgets
    // across every child layout.
    uniform_counts: [3]u64
    storage_counts: [3]u64
    sampled_counts: [3]u64
    sampler_counts: [3]u64
    storage_texture_counts: [3]u64
    dynamic_uniform: u64
    dynamic_storage: u64

    for bgl in descriptor.bind_group_layouts {
        // Null slots are legal and simply occupy their group index.
        if bgl == {} {
            continue
        }
        // Reject malformed, foreign and stale handles without panicking.
        if bgl.device == nil {
            gpu_report_validation_error(
                device,
                "pipeline layout names a non-live bind group layout",
                loc,
            )
            valid = false
            continue
        }
        if bgl.device != device {
            gpu_report_validation_error(device, "bind group layout belongs to another device", loc)
            valid = false
            continue
        }
        layout_impl := _bind_group_layout_get_impl(bgl, loc)
        if layout_impl == nil {
            gpu_report_validation_error(
                device,
                "pipeline layout names a non-live bind group layout",
                loc,
            )
            valid = false
            continue
        }
        for _, entry in layout_impl.entries {
            // Binding arrays count each element against every visible stage.
            array_count := u64(entry.count == 0 ? 1 : entry.count)
            #partial switch t in entry.type {
            case Buffer_Binding_Layout:
                if t.has_dynamic_offset {
                    if t.type == .Uniform {
                        dynamic_uniform += array_count
                    } else {
                        dynamic_storage += array_count
                    }
                }
                for stage in 0 ..< 3 {
                    if _bind_group_stage_visible(entry.visibility, stage) {
                        if t.type == .Uniform {
                            uniform_counts[stage] += array_count
                        } else {
                            storage_counts[stage] += array_count
                        }
                    }
                }
            case Texture_Binding_Layout:
                for stage in 0 ..< 3 {
                    if _bind_group_stage_visible(entry.visibility, stage) {
                        sampled_counts[stage] += array_count
                    }
                }
            case Sampler_Binding_Layout:
                for stage in 0 ..< 3 {
                    if _bind_group_stage_visible(entry.visibility, stage) {
                        sampler_counts[stage] += array_count
                    }
                }
            case Storage_Texture_Binding_Layout:
                for stage in 0 ..< 3 {
                    if _bind_group_stage_visible(entry.visibility, stage) {
                        storage_texture_counts[stage] += array_count
                    }
                }
            case External_Texture_Binding_Layout:
                for stage in 0 ..< 3 {
                    if _bind_group_stage_visible(entry.visibility, stage) {
                        sampled_counts[stage] += 3
                        uniform_counts[stage] += 1
                    }
                }
            case Acceleration_Structure_Binding_Layout:
            }
        }
    }

    for stage in 0 ..< 3 {
        valid &= gpu_validate_budget(
            device,
            uniform_counts[stage],
            u64(limits.max_uniform_buffers_per_shader_stage),
            "pipeline layout has too many uniform buffers for a stage",
            "max_uniform_buffers_per_shader_stage",
            stage,
            loc,
        )
        valid &= gpu_validate_budget(
            device,
            storage_counts[stage],
            u64(limits.max_storage_buffers_per_shader_stage),
            "pipeline layout has too many storage buffers for a stage",
            "max_storage_buffers_per_shader_stage",
            stage,
            loc,
        )
        valid &= gpu_validate_budget(
            device,
            sampled_counts[stage],
            u64(limits.max_sampled_textures_per_shader_stage),
            "pipeline layout has too many sampled textures for a stage",
            "max_sampled_textures_per_shader_stage",
            stage,
            loc,
        )
        valid &= gpu_validate_budget(
            device,
            sampler_counts[stage],
            u64(limits.max_samplers_per_shader_stage),
            "pipeline layout has too many samplers for a stage",
            "max_samplers_per_shader_stage",
            stage,
            loc,
        )
        valid &= gpu_validate_budget(
            device,
            storage_texture_counts[stage],
            u64(limits.max_storage_textures_per_shader_stage),
            "pipeline layout has too many storage textures for a stage",
            "max_storage_textures_per_shader_stage",
            stage,
            loc,
        )
    }
    valid &= gpu_validate_budget(
        device,
        dynamic_uniform,
        u64(limits.max_dynamic_uniform_buffers_per_pipeline_layout),
        "pipeline layout has too many dynamic uniform buffers",
        "max_dynamic_uniform_buffers_per_pipeline_layout",
        -1,
        loc,
    )
    valid &= gpu_validate_budget(
        device,
        dynamic_storage,
        u64(limits.max_dynamic_storage_buffers_per_pipeline_layout),
        "pipeline layout has too many dynamic storage buffers",
        "max_dynamic_storage_buffers_per_pipeline_layout",
        -1,
        loc,
    )
    return valid
}
