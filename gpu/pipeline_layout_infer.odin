package gpu

// Core
import "core:fmt"

/*
Shared pipeline-layout inference for backends that bake layouts when a pipeline
omits its explicit layout.

Backends translate their shader binding metadata into `Pipeline_Layout_Inferred_Stage`
lists, and this file merges duplicate cross-stage bindings, enforces group limits
and creates the inferred bind group and pipeline layouts. Vulkan, OpenGL and
Direct3D 11 all use the same layout-building path.
*/

/*
One inferred binding grouped under a bind group index.
*/
Pipeline_Layout_Inferred_Binding :: struct {
    // Bind group the binding belongs to.
    group: u32,
    // Layout entry with binding number, type and array count populated.
    // Visibility is filled from the using stage during inference.
    entry: Bind_Group_Layout_Entry,
}

/*
One shader stage's reflected bindings and immediate requirement for inference.
*/
Pipeline_Layout_Inferred_Stage :: struct {
    // Public shader stage using these bindings.
    stage:          Shader_Stage,
    // Bindings used by the stage.
    bindings:       []Pipeline_Layout_Inferred_Binding,
    // Rounded immediate-data bytes required by the stage.
    immediate_size: u32,
}

/*
Options controlling one inferred pipeline-layout creation.
*/
Pipeline_Layout_Infer_Options :: struct {
    // Debug label applied to the inferred pipeline layout.
    label: string,
    // Whether the caller keeps the creation-time child references on the
    // returned layout. Vulkan set this so its inferred layout releases the
    // children when destroyed; OpenGL and Direct3D 11 release the creation
    // references after their pipeline layout has retained the children.
    keep_child_refs: bool,
}

/*
Reports whether two binding layout types carry equivalent constraints.

Inputs:

- `a`, `b`: Binding types to compare.

Returns:

- `true` when both are the same layout variant with equal fields.
*/
@(require_results)
pipeline_layout_binding_type_equivalent :: proc(a, b: Binding_Type) -> bool {
    #partial switch ta in a {
    case Buffer_Binding_Layout:
        tb, ok := b.(Buffer_Binding_Layout)
        return ok && ta == tb
    case Sampler_Binding_Layout:
        tb, ok := b.(Sampler_Binding_Layout)
        return ok && ta == tb
    case Texture_Binding_Layout:
        tb, ok := b.(Texture_Binding_Layout)
        return ok && ta == tb
    case Storage_Texture_Binding_Layout:
        tb, ok := b.(Storage_Texture_Binding_Layout)
        return ok && ta == tb
    case Acceleration_Structure_Binding_Layout:
        tb, ok := b.(Acceleration_Structure_Binding_Layout)
        return ok && ta == tb
    case External_Texture_Binding_Layout:
        tb, ok := b.(External_Texture_Binding_Layout)
        return ok && ta == tb
    }
    return false
}

@(private = "file")
pipeline_layout_inferred_add_binding :: proc(
    groups: ^[MAX_BIND_GROUPS][dynamic]Bind_Group_Layout_Entry,
    group_used: ^[MAX_BIND_GROUPS]bool,
    max_group: ^int,
    limits: Limits,
    device: Device,
    inferred: Pipeline_Layout_Inferred_Binding,
    stage: Shader_Stage,
    loc := #caller_location,
) -> bool {
    group := inferred.group
    if group >= limits.max_bind_groups || group >= MAX_BIND_GROUPS {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "shader binding group %d exceeds the device's `max_bind_groups` limit of %d",
                group,
                limits.max_bind_groups,
            ),
            loc,
        )
        return false
    }
    entry := inferred.entry
    entry.visibility = {stage}
    g := int(group)
    group_used[g] = true
    max_group^ = max(max_group^, g)
    for &existing in groups[g] {
        if existing.binding != entry.binding {
            continue
        }
        if !pipeline_layout_binding_type_equivalent(existing.type, entry.type) ||
           existing.count != entry.count {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "shader stages declare incompatible binding types for group %d binding %d",
                    group,
                    entry.binding,
                ),
                loc,
            )
            return false
        }
        existing.visibility |= entry.visibility
        return true
    }
    append(&groups[g], entry)
    return true
}

/*
Infers a pipeline layout from backend-supplied shader binding metadata.

Duplicate bindings across stages are merged when their types and array counts
agree. Each used bind group becomes a bind group layout with entries sorted by
binding number, and a layout with no bindings still carries the inferred
immediate size.

Inputs:

- `device`: Device that will own the inferred layouts.
- `stages`: Stage binding tables to collect.
- `options`: Label and child-reference lifetime policy.
- `loc`: Caller location for validation reports.

Returns:

- The new pipeline layout, or `{}` after reporting a validation error.
*/
@(require_results)
pipeline_layout_infer :: proc(
    device: Device,
    stages: []Pipeline_Layout_Inferred_Stage,
    options: Pipeline_Layout_Infer_Options,
    loc := #caller_location,
) -> Pipeline_Layout {
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    limits := _device_get_internal_impl(device, loc).limits
    groups: [MAX_BIND_GROUPS][dynamic]Bind_Group_Layout_Entry
    for g in 0 ..< MAX_BIND_GROUPS {
        groups[g].allocator = ta
    }
    group_used: [MAX_BIND_GROUPS]bool
    max_group := -1
    immediate_size: u32

    for stage in stages {
        immediate_size = max(immediate_size, stage.immediate_size)
        for binding in stage.bindings {
            if !pipeline_layout_inferred_add_binding(
                &groups,
                &group_used,
                &max_group,
                limits,
                device,
                binding,
                stage.stage,
                loc,
            ) {
                return {}
            }
        }
    }

    group_layouts: []Bind_Group_Layout
    if max_group >= 0 {
        group_layouts = make([]Bind_Group_Layout, max_group + 1, ta)
        for group in 0 ..< max_group + 1 {
            if !group_used[group] || len(groups[group]) == 0 {
                continue
            }
            entries := groups[group][:]
            // Sort by binding number for deterministic layout creation.
            for i in 1 ..< len(entries) {
                value := entries[i]
                j := i
                for j > 0 && entries[j - 1].binding > value.binding {
                    entries[j] = entries[j - 1]
                    j -= 1
                }
                entries[j] = value
            }
            group_layouts[group] = device_create_bind_group_layout(
                device,
                {entries = entries},
                loc,
            )
            if group_layouts[group] == {} {
                for child in group_layouts {
                    if child != {} {
                        bind_group_layout_release(child, loc)
                    }
                }
                return {}
            }
        }
    }

    layout := device_create_pipeline_layout(
        device,
        {
            label              = options.label,
            bind_group_layouts = group_layouts,
            immediate_size     = immediate_size,
        },
        loc,
    )
    if layout == {} {
        for child in group_layouts {
            if child != {} {
                bind_group_layout_release(child, loc)
            }
        }
        return {}
    }
    if !options.keep_child_refs {
        for child in group_layouts {
            if child != {} {
                bind_group_layout_release(child, loc)
            }
        }
    }
    return layout
}
