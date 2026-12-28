#+vet explicit-allocators
package gpu

import "base:runtime"
import "core:slice"

/*
Shared bind group, layout and pipeline-slot validation.

Every backend funnels bind group creation through these helpers so descriptor
normalization, entry-kind feature gates, per-stage binding budgets, dynamic
offset shape and layout equivalence stay identical across backends.
*/

/*
Options describing which layout forms a backend supports.

Shared validation handles the WebGPU rules for bind group layout entries; the
backend supplies capability switches and messages for entry kinds it cannot
represent natively.
*/
_Bind_Group_Layout_Validate_Options :: struct {
    // Whether the backend can represent unbounded binding arrays.
    allow_unbounded_arrays:                    bool,
    // Whether the backend can represent external texture bindings.
    allow_external_textures:                   bool,
    // Whether the backend can represent acceleration-structure bindings.
    allow_acceleration_structures:             bool,
    // Backend cap applied when resolving an unbounded array to a concrete count.
    unbounded_array_cap:                       u32,
    // Error reported when unbounded arrays are unsupported.
    unbounded_unsupported_message:             string,
    // Error reported when external textures are unsupported.
    external_texture_unsupported_message:      string,
    // Error reported when acceleration structures are unsupported.
    acceleration_structure_unsupported_message: string,
}

/*
Returns whether `visibility` includes the shader stage at `stage` (0 vertex,
1 fragment, 2 compute).

Inputs:

- `visibility`: Stage bit set declared on a layout entry.
- `stage`: Stage index to test.

Returns:

- `true` when the stage is present in `visibility`.
*/
_bind_group_stage_visible :: proc "contextless" (
    visibility: Shader_Stages,
    stage: int,
) -> bool {
    // Map the dense stage index used by the budget arrays back to the bit set.
    switch stage {
    case 0:
        return .Vertex in visibility
    case 1:
        return .Fragment in visibility
    case 2:
        return .Compute in visibility
    }
    return false
}

/*
Returns whether two resolved bind group layouts describe the same bindings.

Layouts are immutable, so identity short-circuits the walk. Otherwise every
entry must exist at the same binding with matching visibility, count and
concrete resource layout type.

Inputs:

- `a`: First resolved layout implementation.
- `b`: Second resolved layout implementation.

Returns:

- `true` when both layouts declare the same binding surface.
*/
_bind_group_layout_equivalent :: proc(
    a, b: ^_Bind_Group_Layout_Impl,
) -> bool {
    // Same layout object or both identical, immutable layouts.
    if a == b {
        return true
    }
    // Missing layouts or different binding counts cannot be equivalent.
    if a == nil || b == nil || len(a.entries) != len(b.entries) {
        return false
    }
    for binding, a_entry in a.entries {
        // Every binding in `a` must exist at the same index in `b`.
        b_entry, found := b.entries[binding]
        if !found {
            return false
        }
        // Visibility and array counts must match before comparing resource types.
        if a_entry.visibility != b_entry.visibility || a_entry.count != b_entry.count {
            return false
        }
        // Compare the concrete variant payload; mismatched variants fail.
        #partial switch a_type in a_entry.type {
        case Buffer_Binding_Layout:
            b_type, ok := b_entry.type.(Buffer_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case Sampler_Binding_Layout:
            b_type, ok := b_entry.type.(Sampler_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case Texture_Binding_Layout:
            b_type, ok := b_entry.type.(Texture_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case Storage_Texture_Binding_Layout:
            b_type, ok := b_entry.type.(Storage_Texture_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case Acceleration_Structure_Binding_Layout:
            b_type, ok := b_entry.type.(Acceleration_Structure_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case External_Texture_Binding_Layout:
            // The layout variant carries no comparable binding state.
            _, ok := b_entry.type.(External_Texture_Binding_Layout)
            if !ok {
                return false
            }
        case:
            return false
        }
    }
    return true
}

/*
Validates the number of resources provided for one bind group layout entry.

`layout_count == 0` requires the single-resource form; a non-zero count requires
the exact count unless `Partially_Bound_Binding_Array` allows fewer (including
none).

Inputs:

- `device`: Device whose features and error reporting are used.
- `layout_count`: Array element count declared by the layout entry.
- `provided`: Number of resources supplied by the bind group entry.
- `is_array_resource`: Whether the supplied entry uses an array resource type.

Returns:

- `true` when the supplied resource count matches the layout rules.
*/
_bind_group_entry_array_count_validate :: proc(
    device: Device,
    layout_count: u32,
    provided: int,
    is_array_resource: bool,
    loc := #caller_location,
) -> bool {
    // Count zero means a single-resource binding, not an array.
    if layout_count == 0 {
        if is_array_resource {
            gpu_report_validation_error(
                device,
                "bind group entry kind does not match the layout",
                loc,
            )
            return false
        }
        return true
    }
    // Empty arrays are allowed only with partially bound binding arrays.
    if provided == 0 {
        if device_has_feature(device, .Partially_Bound_Binding_Array) {
            return true
        }
        gpu_report_validation_error(
            device,
            "a binding array must provide at least one resource",
            loc,
        )
        return false
    }
    // Providing more entries than the layout declares is always invalid.
    if provided > int(layout_count) {
        gpu_report_validation_error(
            device,
            "binding array has more resources than the layout declares",
            loc,
        )
        return false
    }
    // Fewer resources than declared needs partially bound array support.
    if provided != int(layout_count) &&
       !device_has_feature(device, .Partially_Bound_Binding_Array) {
        gpu_report_validation_error(device, "binding array size does not match the layout", loc)
        return false
    }
    return true
}

/*
Normalizes and validates a bind group layout descriptor.

Entries are normalized into a temp-allocator slice: undefined texture view
dimensions default to 2D, and unbounded arrays resolve to the device's element
limit when the backend supports them. The WebGPU layout rules are checked for
every entry and the per-stage and pipeline-layout-wide budgets, with unsupported
entry kinds reported through the options.

Inputs:

- `device`: Device whose limits, features and format capabilities are checked.
- `descriptor`: Public layout descriptor to copy and normalize.
- `ta`: Temp allocator that owns the returned normalized entries.
- `options`: Backend capability switches and unsupported-kind messages.

Returns:

- `entries`: Normalized entries valid for the lifetime of `ta`.
- `ok`: `true` when every entry and aggregate budget passed validation.

Note:

- Payload checks such as duplicate bindings, feature gates, format support and
  per-stage budgets all run here; callers only allocate native layout state.
*/
_bind_group_layout_entries_validate :: proc(
    device: Device,
    descriptor: Bind_Group_Layout_Descriptor,
    ta: runtime.Allocator,
    options: _Bind_Group_Layout_Validate_Options,
    loc := #caller_location,
) -> (
    entries: []Bind_Group_Layout_Entry,
    ok: bool,
) {
    limits := _device_get_internal_impl(device, loc).limits
    valid := true

    // Work on a caller-owned copy so defaults are applied without mutating
    // the public descriptor.
    entries = make([]Bind_Group_Layout_Entry, len(descriptor.entries), ta)
    copy(entries, descriptor.entries)

    // Normalize defaults and resolve unbounded arrays to concrete counts.
    for &entry in entries {
        #partial switch &t in entry.type {
        case Texture_Binding_Layout:
            // An unspecified view dimension defaults to 2D.
            if t.view_dimension == .Undefined {
                t.view_dimension = .D2
                entry.type = t
            }
        case Storage_Texture_Binding_Layout:
            // Storage textures use the same 2D default.
            if t.view_dimension == .Undefined {
                t.view_dimension = .D2
                entry.type = t
            }
        }
        // Unbounded arrays need backend support and resolve to the device cap.
        if entry.count == BINDING_ARRAY_UNBOUNDED {
            if !options.allow_unbounded_arrays {
                gpu_report_validation_error(
                    device,
                    options.unbounded_unsupported_message,
                    loc,
                )
                valid = false
                continue
            }
            valid &= gpu_validate(
                device,
                device_has_feature(device, .Partially_Bound_Binding_Array),
                "unbounded binding arrays require Partially_Bound_Binding_Array",
                loc,
            )
            // Sampler arrays have their own element limit.
            max_count := limits.max_binding_array_elements_per_shader_stage
            if _, is_sampler := entry.type.(Sampler_Binding_Layout); is_sampler {
                max_count = limits.max_binding_array_sampler_elements_per_shader_stage
            }
            // Apply the backend cap and require a usable concrete bound.
            max_count = min(max_count, options.unbounded_array_cap)
            if !gpu_validate(
                device,
                max_count > 0 && max_count != BINDING_ARRAY_UNBOUNDED,
                "device does not expose a usable binding-array element limit",
                loc,
            ) {
                max_count = 1
            }
            entry.count = max_count
        }
    }

    // The whole layout is capped independently of per-stage budgets.
    valid &= gpu_validate(
        device,
        u64(len(entries)) <= u64(limits.max_bindings_per_bind_group),
        "bind group layout has more entries than max_bindings_per_bind_group",
        loc,
    )

    // Binding arrays impose layout-wide dynamic-offset and uniform restrictions.
    has_binding_array: bool
    for entry in entries {
        if entry.count != 0 {
            has_binding_array = true
            break
        }
    }

    // Per-stage budgets and duplicate-binding detection.
    seen := make([dynamic]u32, 0, len(entries), ta)
    uniform_counts: [3]u64
    storage_counts: [3]u64
    sampled_counts: [3]u64
    sampler_counts: [3]u64
    storage_texture_counts: [3]u64
    array_elements: [3]u64
    array_sampler_elements: [3]u64
    dynamic_uniform: u64
    dynamic_storage: u64

    // Validate every normalized entry and add its uses to the stage budgets.
    for entry in entries {
        // Unsupported unbounded entries were already reported during normalization.
        if !options.allow_unbounded_arrays && entry.count == BINDING_ARRAY_UNBOUNDED {
            continue
        }
        // A single binding counts as one element; arrays count by element.
        array_count := u64(entry.count == 0 ? 1 : entry.count)

        // Detect a binding number declared more than once in this layout.
        for previous in seen {
            if previous == entry.binding {
                gpu_report_validation_error(
                    device,
                    "bind group layout declares a binding twice",
                    loc,
                )
                valid = false
            }
        }
        append(&seen, entry.binding)

        // Binding numbers must fit the device table and name a visible stage.
        valid &= gpu_validate(
            device,
            entry.binding < limits.max_bindings_per_bind_group,
            "binding index exceeds max_bindings_per_bind_group",
            loc,
        )
        valid &= gpu_validate(
            device,
            entry.visibility != {},
            "bind group layout entry is not visible from any stage",
            loc,
        )

        // Mesh and ray-tracing visibility require their respective features.
        if .Task in entry.visibility || .Mesh in entry.visibility {
            valid &= gpu_validate(
                device,
                device_has_feature(device, .Mesh_Shader),
                "task and mesh shader visibility requires the [Mesh_Shader] feature",
                loc,
            )
        }
        if .Ray_Generation in entry.visibility ||
           .Ray_Miss in entry.visibility ||
           .Ray_Any_Hit in entry.visibility ||
           .Ray_Closest_Hit in entry.visibility {
            valid &= gpu_validate(
                device,
                device_has_feature(device, .Ray_Tracing_Pipelines),
                "ray tracing shader visibility requires the [Ray_Tracing_Pipelines] feature",
                loc,
            )
        }

        // Switch on the concrete resource layout for format, feature and budget checks.
        #partial switch t in entry.type {
        case Storage_Texture_Binding_Layout:
            // Undefined storage format/access defaults to RGBA8 unorm write-only.
            format := t.format
            if format == .Undefined {
                format = .RGBA8_Unorm
            }
            access := t.access
            if access == .Undefined {
                access = .Write_Only
            }
            features, format_ok := device_describe_format_features(device, format, loc)
            supported := format_ok && .Storage_Binding in features.allowed_usages
            #partial switch access {
            case .Read_Only:
                supported = supported && .Storage_Read_Only in features.flags
            case .Write_Only:
                supported = supported && .Storage_Write_Only in features.flags
            case .Read_Write:
                supported = supported && .Storage_Read_Write in features.flags
            case .Atomic:
                supported =
                    supported &&
                    .Storage_Atomic in features.flags &&
                    device_has_feature(device, .Texture_Atomic)
            case:
                supported = false
            }
            valid &= gpu_validate(
                device,
                supported,
                "storage texture format/access is not supported by this device",
                loc,
            )
            // Storage textures cannot use cube view dimensions.
            valid &= gpu_validate(
                device,
                t.view_dimension != .Cube && t.view_dimension != .Cube_Array,
                "a cube view cannot be a storage texture",
                loc,
            )
            // Writable storage from the vertex stage needs an explicit feature.
            if .Vertex in entry.visibility && access != .Read_Only {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Vertex_Writable_Storage),
                    "a writable storage texture visible from the vertex stage requires " +
                    "Vertex_Writable_Storage",
                    loc,
                )
            }
            // Arrays of storage textures need both array feature gates.
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Binding_Array),
                    "storage texture arrays require the Texture_Binding_Array feature",
                    loc,
                )
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Storage_Resource_Binding_Array),
                    "storage texture arrays require the Storage_Resource_Binding_Array feature",
                    loc,
                )
            }
            // Arrays use the binding-array budget; single bindings count as
            // storage textures toward the type-specific stage budget.
            for stage in 0 ..< 3 {
                if _bind_group_stage_visible(entry.visibility, stage) {
                    if entry.count != 0 {
                        array_elements[stage] += array_count
                    } else {
                        storage_texture_counts[stage] += array_count
                    }
                }
            }

        case Texture_Binding_Layout:
            // Multisampled sampled textures must be 2D and cannot be filtered floats.
            if t.multisampled {
                valid &= gpu_validate(
                    device,
                    t.view_dimension == .D2,
                    "a multisampled texture binding must be 2D",
                    loc,
                )
                valid &= gpu_validate(
                    device,
                    t.sample_type != .Float,
                    "a multisampled texture binding cannot be filtered float",
                    loc,
                )
            }
            // Arrays need the sampled texture array feature.
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Binding_Array),
                    "texture binding arrays require the Texture_Binding_Array feature",
                    loc,
                )
            }
            // Arrays use the binding-array budget; single bindings count as
            // sampled textures toward the type-specific stage budget.
            for stage in 0 ..< 3 {
                if _bind_group_stage_visible(entry.visibility, stage) {
                    if entry.count != 0 {
                        array_elements[stage] += array_count
                    } else {
                        sampled_counts[stage] += array_count
                    }
                }
            }

        case Sampler_Binding_Layout:
            // Sampler arrays share the texture binding array feature gate.
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Binding_Array),
                    "sampler binding arrays require the Texture_Binding_Array feature",
                    loc,
                )
            }
            // Arrays use the sampler binding-array budget; single samplers
            // count toward the sampler-specific stage budget.
            for stage in 0 ..< 3 {
                if _bind_group_stage_visible(entry.visibility, stage) {
                    if entry.count != 0 {
                        array_sampler_elements[stage] += array_count
                    } else {
                        sampler_counts[stage] += array_count
                    }
                }
            }

        case Buffer_Binding_Layout:
            // A buffer layout must name uniform or storage binding type.
            valid &= gpu_validate(
                device,
                t.type != .Undefined && t.type != .Binding_Not_Used,
                "buffer binding layout must name a buffer type",
                loc,
            )
            // Writable storage buffers from the vertex stage need a feature gate.
            if .Vertex in entry.visibility && t.type == .Storage {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Vertex_Writable_Storage),
                    "a writable storage buffer visible from the vertex stage requires " +
                    "Vertex_Writable_Storage",
                    loc,
                )
            }
            // Buffer arrays have separate feature gates for storage buffers.
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Buffer_Binding_Array),
                    "buffer binding arrays require the Buffer_Binding_Array feature",
                    loc,
                )
                if t.type == .Storage || t.type == .Read_Only_Storage {
                    valid &= gpu_validate(
                        device,
                        device_has_feature(device, .Storage_Resource_Binding_Array),
                        "storage buffer arrays require the Storage_Resource_Binding_Array feature",
                        loc,
                    )
                }
            }
            // Binding arrays in a layout disallow dynamic offsets and uniform buffers.
            if has_binding_array {
                valid &= gpu_validate(
                    device,
                    !t.has_dynamic_offset,
                    "a layout with a binding array cannot use dynamic offsets",
                    loc,
                )
                if entry.count == 0 {
                    valid &= gpu_validate(
                        device,
                        t.type != .Uniform,
                        "a layout with a binding array cannot use uniform buffers",
                        loc,
                    )
                }
            }
            if entry.count != 0 {
                // Arrays use the binding-array budget instead of the
                // type-specific per-stage budgets.
                for stage in 0 ..< 3 {
                    if _bind_group_stage_visible(entry.visibility, stage) {
                        array_elements[stage] += array_count
                    }
                }
            } else {
                // Count dynamic offsets toward the pipeline-layout budget.
                if t.has_dynamic_offset {
                    if t.type == .Uniform {
                        dynamic_uniform += array_count
                    } else {
                        dynamic_storage += array_count
                    }
                }
                // Charge uniform/storage buffers to every stage that can see them.
                for stage in 0 ..< 3 {
                    if _bind_group_stage_visible(entry.visibility, stage) {
                        if t.type == .Uniform {
                            uniform_counts[stage] += array_count
                        } else {
                            storage_counts[stage] += array_count
                        }
                    }
                }
            }

        case External_Texture_Binding_Layout:
            // External textures are always single bindings, never arrays.
            valid &= gpu_validate(
                device,
                entry.count == 0,
                "external texture bindings cannot be arrays",
                loc,
            )
            if !options.allow_external_textures {
                gpu_report_validation_error(
                    device,
                    options.external_texture_unsupported_message,
                    loc,
                )
                valid = false
            } else {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .External_Texture),
                    "external texture bindings require the External_Texture feature",
                    loc,
                )
                // An external texture occupies three sampled textures and one uniform.
                for stage in 0 ..< 3 {
                    if _bind_group_stage_visible(entry.visibility, stage) {
                        sampled_counts[stage] += 3
                        uniform_counts[stage] += 1
                    }
                }
            }

        case Acceleration_Structure_Binding_Layout:
            // Backends without acceleration structures report the supplied message.
            if !options.allow_acceleration_structures {
                gpu_report_validation_error(
                    device,
                    options.acceleration_structure_unsupported_message,
                    loc,
                )
                valid = false
            } else {
                valid &= gpu_validate(
                    device,
                    device_supports_acceleration_structures(device),
                    "acceleration structure bindings require [Ray_Query] or " +
                    "[Ray_Tracing_Pipelines]",
                    loc,
                )
                // Arrays need the acceleration-structure array feature and count as elements.
                if entry.count != 0 {
                    valid &= gpu_validate(
                        device,
                        device_has_feature(device, .Acceleration_Structure_Binding_Array),
                        "acceleration structure binding arrays require " +
                        "Acceleration_Structure_Binding_Array",
                        loc,
                    )
                    for stage in 0 ..< 3 {
                        if _bind_group_stage_visible(entry.visibility, stage) {
                            array_elements[stage] += array_count
                        }
                    }
                }
            }

        case:
            gpu_report_validation_error(device, "bind group layout entry has no binding type", loc)
            valid = false
        }
    }

    // Per-stage aggregate limits for array elements.
    for stage in 0 ..< 3 {
        valid &= gpu_validate_budget(
            device,
            array_elements[stage],
            u64(limits.max_binding_array_elements_per_shader_stage),
            "too many binding array elements for a shader stage",
            "max_binding_array_elements_per_shader_stage",
            stage,
            loc,
        )
        valid &= gpu_validate_budget(
            device,
            array_sampler_elements[stage],
            u64(limits.max_binding_array_sampler_elements_per_shader_stage),
            "too many sampler binding array elements for a shader stage",
            "max_binding_array_sampler_elements_per_shader_stage",
            stage,
            loc,
        )
    }
    // Per-stage aggregate limits for uniform, storage, sampled and storage textures.
    for stage in 0 ..< 3 {
        valid &= gpu_validate_budget(
            device,
            uniform_counts[stage],
            u64(limits.max_uniform_buffers_per_shader_stage),
            "too many uniform buffers for a shader stage",
            "max_uniform_buffers_per_shader_stage",
            stage,
            loc,
        )
        valid &= gpu_validate_budget(
            device,
            storage_counts[stage],
            u64(limits.max_storage_buffers_per_shader_stage),
            "too many storage buffers for a shader stage",
            "max_storage_buffers_per_shader_stage",
            stage,
            loc,
        )
        valid &= gpu_validate_budget(
            device,
            sampled_counts[stage],
            u64(limits.max_sampled_textures_per_shader_stage),
            "too many sampled textures for a shader stage",
            "max_sampled_textures_per_shader_stage",
            stage,
            loc,
        )
        valid &= gpu_validate_budget(
            device,
            sampler_counts[stage],
            u64(limits.max_samplers_per_shader_stage),
            "too many samplers for a shader stage",
            "max_samplers_per_shader_stage",
            stage,
            loc,
        )
        valid &= gpu_validate_budget(
            device,
            storage_texture_counts[stage],
            u64(limits.max_storage_textures_per_shader_stage),
            "too many storage textures for a shader stage",
            "max_storage_textures_per_shader_stage",
            stage,
            loc,
        )
    }
    valid &= gpu_validate_budget(
        device,
        dynamic_uniform,
        u64(limits.max_dynamic_uniform_buffers_per_pipeline_layout),
        "too many dynamic uniform buffers",
        "max_dynamic_uniform_buffers_per_pipeline_layout",
        -1,
        loc,
    )
    valid &= gpu_validate_budget(
        device,
        dynamic_storage,
        u64(limits.max_dynamic_storage_buffers_per_pipeline_layout),
        "too many dynamic storage buffers",
        "max_dynamic_storage_buffers_per_pipeline_layout",
        -1,
        loc,
    )

    return entries, valid
}

/*
Validates one buffer binding against its layout and the bound buffer's shared
state, resolving `WHOLE_SIZE` to the remaining visible bytes.

Inputs:

- `device`: Device whose limits and dynamic features apply.
- `layout`: Buffer binding layout declared by the bind group layout.
- `binding`: Buffer handle, offset and size supplied by the bind group.
- `visible_size`: Buffer size the binding may address, in bytes.
- `public_usage`: Public usage flags of the bound buffer.

Returns:

- The effective bound size after resolving `WHOLE_SIZE`, and whether the
  binding is valid.
*/
_bind_group_buffer_binding_validate :: proc(
    device: Device,
    layout: Buffer_Binding_Layout,
    binding: Buffer_Binding,
    visible_size: u64,
    public_usage: Buffer_Usages,
    loc := #caller_location,
) -> (
    effective_size: u64,
    ok: bool,
) {
    device_impl := _device_get_internal_impl(device, loc)
    limits := device_impl.limits
    valid := true

    // The layout type dictates the usage flag the bound buffer must carry.
    required_usage: Buffer_Usages
    #partial switch layout.type {
    case .Uniform:
        required_usage = {.Uniform}
    case .Storage, .Read_Only_Storage:
        required_usage = {.Storage}
    case .Undefined, .Binding_Not_Used:
        gpu_report_validation_error(device, "invalid buffer binding layout", loc)
        return 0, false
    }
    if (public_usage & required_usage) != required_usage {
        gpu_report_validation_error(
            device,
            "bind group buffer is missing the required usage",
            loc,
        )
        valid = false
    }

    // Uniform and storage bindings use their own minimum offset alignments.
    alignment := u64(limits.min_uniform_buffer_offset_alignment)
    if layout.type == .Storage || layout.type == .Read_Only_Storage {
        alignment = u64(limits.min_storage_buffer_offset_alignment)
    }
    if alignment > 0 && binding.offset % alignment != 0 {
        gpu_report_validation_error(device, "bind group buffer offset is not aligned", loc)
        valid = false
    }
    // The base offset itself must fall inside the visible buffer.
    if binding.offset > visible_size {
        gpu_report_validation_error(
            device,
            "bind group buffer offset is outside the buffer",
            loc,
        )
        return 0, false
    }

    // Resolve the requested size: zero is invalid, WHOLE_SIZE consumes the rest.
    effective_size = visible_size - binding.offset
    if binding.size == 0 {
        gpu_report_validation_error(device, "bind group buffer size must not be zero", loc)
        valid = false
    } else if binding.size != WHOLE_SIZE {
        if binding.size > effective_size {
            gpu_report_validation_error(
                device,
                "bind group buffer range is outside the buffer",
                loc,
            )
            return 0, false
        }
        effective_size = binding.size
    }

    // Storage bindings must be sized in whole 4-byte words.
    is_storage := layout.type == .Storage || layout.type == .Read_Only_Storage
    if is_storage && effective_size % u64(STORAGE_BINDING_SIZE_ALIGNMENT) != 0 {
        gpu_report_validation_error(
            device,
            "storage buffer binding size must be a multiple of 4",
            loc,
        )
        valid = false
    }
    // Uniform bindings need 16-byte sizes unless the downlevel relaxation applies.
    if layout.type == .Uniform &&
       binding.size != WHOLE_SIZE &&
       binding.size % 16 != 0 &&
       .Buffer_Bindings_Not_16_Byte_Aligned not_in device_impl.dl_features {
        gpu_report_validation_error(
            device,
            "uniform buffer binding size must be a multiple of 16 bytes",
            loc,
        )
        valid = false
    }
    if layout.min_binding_size != 0 && effective_size < layout.min_binding_size {
        gpu_report_validation_error(
            device,
            "bind group buffer range is under min_binding_size",
            loc,
        )
        valid = false
    }
    // Select the matching maximum binding size for the buffer type.
    max_binding_size := limits.max_storage_buffer_binding_size
    if layout.type == .Uniform {
        max_binding_size = limits.max_uniform_buffer_binding_size
    }
    if max_binding_size != 0 && effective_size > max_binding_size {
        gpu_report_validation_error(
            device,
            "bind group buffer range exceeds the binding-size limit",
            loc,
        )
        valid = false
    }
    return effective_size, valid
}

/*
Validates a sampler binding's comparison and filtering mode against its layout.

Inputs:

- `device`: Device used to report validation errors.
- `layout`: Sampler binding layout declared by the bind group layout.
- `comparison`: Whether the bound sampler is a comparison sampler.
- `filtering`: Whether the bound sampler enables linear filtering.

Returns:

- `true` when the sampler mode satisfies the layout.
*/
_bind_group_sampler_entry_validate :: proc(
    device: Device,
    layout: Sampler_Binding_Layout,
    comparison, filtering: bool,
    loc := #caller_location,
) -> bool {
    valid := true
    #partial switch layout.type {
    case .Comparison:
        // Comparison layouts require a comparison sampler.
        if !comparison {
            gpu_report_validation_error(
                device,
                "comparison sampler layout requires a comparison sampler",
                loc,
            )
            valid = false
        }
    case .Non_Filtering:
        // Non-filtering layouts reject both comparison and filtering samplers.
        if comparison {
            gpu_report_validation_error(
                device,
                "a non-filtering sampler layout cannot use a comparison sampler",
                loc,
            )
            valid = false
        } else if filtering {
            gpu_report_validation_error(
                device,
                "a non-filtering sampler layout cannot use a filtering sampler",
                loc,
            )
            valid = false
        }
    case:
        // Filtering and general layouts accept anything except comparison samplers.
        if comparison {
            gpu_report_validation_error(
                device,
                "a sampler with comparison enabled requires a comparison layout",
                loc,
            )
            valid = false
        }
    }
    return valid
}

/*
Validates a texture view binding against a sampled or storage texture layout.

The parent texture's public usage and sample count are passed separately so
backends can share this check without exposing their texture structs.

Inputs:

- `device`: Device whose features drive sample-type resolution.
- `layout_type`: Concrete texture binding layout declared by the layout.
- `view_impl`: Resolved texture view implementation being bound.
- `texture_usage`: Public usage flags of the parent texture.
- `texture_sample_count`: Sample count of the parent texture.

Returns:

- `true` when the view satisfies every usage, format, dimension and sampling
  rule of the layout.

Note:

- Both the view and its parent texture must carry the usage flag the binding
  requires; one without it is rejected before backend translation.
*/
_bind_group_texture_binding_validate :: proc(
    device: Device,
    layout_type: Binding_Type,
    view_impl: ^_Texture_View_Impl,
    texture_usage: Texture_Usages,
    texture_sample_count: u32,
    loc := #caller_location,
) -> bool {
    valid := true
    #partial switch layout in layout_type {
    case Texture_Binding_Layout:
        // Sampled bindings require Texture_Binding on both view and parent texture.
        if .Texture_Binding not_in view_impl.public_usage {
            gpu_report_validation_error(
                device,
                "texture view is missing the [Texture_Binding] usage",
                loc,
            )
            valid = false
        }
        if .Texture_Binding not_in texture_usage {
            gpu_report_validation_error(
                device,
                "texture is missing the [Texture_Binding] usage",
                loc,
            )
            valid = false
        }
        // The view dimension must match the layout once resolved.
        if layout.view_dimension != .Undefined &&
           view_impl.dimension != layout.view_dimension {
            gpu_report_validation_error(
                device,
                "texture view dimension does not match the layout",
                loc,
            )
            valid = false
        }
        // Multisampled status must agree with the parent texture's sample count.
        if (texture_sample_count > 1) != layout.multisampled {
            gpu_report_validation_error(
                device,
                "texture multisampling does not match the layout",
                loc,
            )
            valid = false
        }
        // Resolve the actual sample kind and compare it with the layout request.
        features := device_get_features(device, loc)
        actual := texture_format_sample_type(
            view_impl.format,
            view_impl.aspect,
            features[:],
            loc,
        )
        sample_ok := false
        #partial switch layout.sample_type {
        case .Float:
            sample_ok = actual == .Float
        case .Unfilterable_Float:
            sample_ok =
                actual == .Float || actual == .Unfilterable_Float || actual == .Depth
        case .Sint, .Uint, .Depth:
            sample_ok = actual == layout.sample_type
        case:
            sample_ok = true
        }
        if !sample_ok {
            gpu_report_validation_error(
                device,
                "texture sample type does not match the layout",
                loc,
            )
            valid = false
        }

    case Storage_Texture_Binding_Layout:
        // Storage bindings require Storage_Binding on both view and parent texture.
        if .Storage_Binding not_in view_impl.public_usage {
            gpu_report_validation_error(
                device,
                "texture view is missing the [Storage_Binding] usage",
                loc,
            )
            valid = false
        }
        if .Storage_Binding not_in texture_usage {
            gpu_report_validation_error(
                device,
                "texture is missing the [Storage_Binding] usage",
                loc,
            )
            valid = false
        }
        // Undefined storage format defaults to RGBA8 unorm.
        format := layout.format
        if format == .Undefined {
            format = .RGBA8_Unorm
        }
        if view_impl.format != format {
            gpu_report_validation_error(
                device,
                "storage texture format does not match the layout",
                loc,
            )
            valid = false
        }
        // Storage views must cover exactly one mip level.
        if view_impl.selector.mip_count != 1 {
            gpu_report_validation_error(
                device,
                "storage texture binding must cover one mip level",
                loc,
            )
            valid = false
        }
        // Component swizzles are not supported for storage textures.
        if view_impl.swizzle != {} {
            gpu_report_validation_error(
                device,
                "storage texture binding cannot use a component swizzle",
                loc,
            )
            valid = false
        }
        // Dimension must match the storage layout.
        if layout.view_dimension != .Undefined &&
           view_impl.dimension != layout.view_dimension {
            gpu_report_validation_error(
                device,
                "storage texture dimension does not match the layout",
                loc,
            )
            valid = false
        }
        // Multisampled storage textures do not exist.
        if texture_sample_count > 1 {
            gpu_report_validation_error(device, "storage textures cannot be multisampled", loc)
            valid = false
        }
        // Cube views are rejected for storage textures.
        if view_impl.dimension == .Cube || view_impl.dimension == .Cube_Array {
            gpu_report_validation_error(
                device,
                "a cube view cannot be a storage texture",
                loc,
            )
            valid = false
        }

    case:
        // Any other layout kind cannot accept a texture view entry.
        gpu_report_validation_error(
            device,
            "bind group entry kind does not match the layout",
            loc,
        )
        return false
    }
    return valid
}

/*
Returns whether `group_index` is a usable bind group slot for `device`.

Inputs:

- `device`: Device whose bind-group limit applies.
- `group_index`: Bind group slot index to test.

Returns:

- `true` when the slot is below both the hard cap and the device limit.
*/
_bind_group_index_validate :: proc(
    device: Device,
    group_index: u32,
    loc := #caller_location,
) -> bool {
    limits := _device_get_internal_impl(device, loc).limits
    // Respect the fixed array cap as well as the device limit.
    if group_index >= MAX_BIND_GROUPS || group_index >= limits.max_bind_groups {
        gpu_report_validation_error(device, "bind group index exceeds max_bind_groups", loc)
        return false
    }
    return true
}

/*
Validates the dynamic offset list shape for a bind group binding.

A null bind group requires an empty offset list; a live group requires one
offset per dynamic binding.

Inputs:

- `device`: Device used to report validation errors.
- `expected`: Number of dynamic bindings the live bind group declares.
- `provided`: Number of dynamic offsets supplied by the caller.
- `is_null_group`: Whether the bind group handle is null.

Returns:

- `true` when the offset count matches the bind group state.
*/
_bind_group_dynamic_offset_count_validate :: proc(
    device: Device,
    expected: int,
    provided: int,
    is_null_group: bool,
    loc := #caller_location,
) -> bool {
    // Null groups have no layout, so they accept no dynamic offsets.
    if is_null_group {
        if provided != 0 {
            gpu_report_validation_error(
                device,
                "a null bind group cannot have dynamic offsets",
                loc,
            )
            return false
        }
        return true
    }
    // A live group needs exactly one offset per dynamic binding.
    if provided != expected {
        gpu_report_validation_error(
            device,
            "dynamic offset count does not match the bind group",
            loc,
        )
        return false
    }
    return true
}

/*
Validates one dynamic offset: alignment against `alignment` and the combined
base offset + dynamic offset + bound size against the buffer's visible size.

Inputs:

- `device`: Device used to report validation errors.
- `alignment`: Required dynamic-offset alignment in bytes.
- `buffer_offset`: Base offset of the binding within the buffer.
- `bound_size`: Effective bound size of the binding.
- `visible_size`: Accessible buffer size in bytes.
- `dynamic_offset`: Dynamic offset supplied for this draw or dispatch.

Returns:

- `true` when the dynamic offset is aligned and keeps the binding in range.
*/
_bind_group_dynamic_offset_validate :: proc(
    device: Device,
    alignment: u64,
    buffer_offset: u64,
    bound_size: u64,
    visible_size: u64,
    dynamic_offset: u32,
    loc := #caller_location,
) -> bool {
    // Dynamic offsets must be aligned to the layout binding alignment.
    if alignment > 0 && u64(dynamic_offset) % alignment != 0 {
        gpu_report_validation_error(device, "dynamic offset is not aligned", loc)
        return false
    }
    // Use 128-bit arithmetic so large offsets cannot wrap past the bounds test.
    end := u128(buffer_offset) + u128(dynamic_offset) + u128(bound_size)
    if end > u128(visible_size) {
        gpu_report_validation_error(
            device,
            "dynamic offset pushes the binding past the buffer",
            loc,
        )
        return false
    }
    return true
}

/*
Validates that `group` can occupy a pipeline slot whose layout is `required`.

Empty required layouts impose no requirement. A non-empty slot requires a bound
group whose layout is structurally equivalent to `required`.

Inputs:

- `device`: Device used to report validation errors.
- `required`: Layout required by the pipeline for this slot.
- `group`: Public bind group handle bound to the slot.
- `actual`: Resolved layout of the bound bind group.

Returns:

- `true` when the slot is empty by requirement or the layouts are equivalent.
*/
_pipeline_bind_group_slot_validate :: proc(
    device: Device,
    required: ^_Bind_Group_Layout_Impl,
    group: Bind_Group,
    actual: ^_Bind_Group_Layout_Impl,
    loc := #caller_location,
) -> bool {
    // An empty required layout leaves the slot optional.
    if required == nil || len(required.entries) == 0 {
        return true
    }
    // A required slot cannot be left empty.
    if group == {} {
        gpu_report_validation_error(
            device,
            "pipeline layout requires a bind group in this slot",
            loc,
        )
        return false
    }
    // Structural layout equivalence is enough; layout objects need not be identical.
    if !_bind_group_layout_equivalent(required, actual) {
        gpu_report_validation_error(
            device,
            "bound bind group is incompatible with the pipeline layout",
            loc,
        )
        return false
    }
    return true
}

/*
Validates that the bind group descriptor provides one entry per layout entry.

Inputs:

- `device`: Device used to report validation errors.
- `provided`: Number of entries supplied by the bind group descriptor.
- `layout_count`: Number of entries declared by the bind group layout.

Returns:

- `true` when the entry counts match.
*/
_bind_group_entry_count_validate :: proc(
    device: Device,
    provided: int,
    layout_count: int,
    loc := #caller_location,
) -> bool {
    if provided != layout_count {
        gpu_report_validation_error(
            device,
            "bind group entry count does not match the layout",
            loc,
        )
        return false
    }
    return true
}

/*
Validates one bind group entry's binding number and returns its layout entry.

Records `binding` in `seen` and reports duplicate or undeclared binding numbers;
`valid` is false when the binding is duplicated, while `found` is false when the
layout does not declare it.

Inputs:

- `device`: Device used to report validation errors.
- `layout_entries`: Layout entries keyed by binding number.
- `binding`: Binding number supplied by the bind group entry.
- `seen`: Binding numbers already provided by earlier entries.

Returns:

- The matching layout entry, whether it was found, and whether the binding
  number is not a duplicate.
*/
_bind_group_entry_binding_validate :: proc(
    device: Device,
    layout_entries: map[u32]Bind_Group_Layout_Entry,
    binding: u32,
    seen: ^[dynamic]u32,
    loc := #caller_location,
) -> (
    layout_entry: Bind_Group_Layout_Entry,
    found: bool,
    valid: bool,
) {
    valid = true
    // A binding number may appear only once in the descriptor.
    for previous in seen^ {
        if previous == binding {
            gpu_report_validation_error(device, "bind group entry names a binding twice", loc)
            valid = false
        }
    }
    append(seen, binding)
    // Look up the layout entry; missing bindings are reported but still return found=false.
    layout_entry, found = layout_entries[binding]
    if !found {
        gpu_report_validation_error(
            device,
            "bind group entry names a binding the layout does not declare",
            loc,
        )
        valid = false
    }
    return layout_entry, found, valid
}

/*
Reports any layout binding left without a provided bind group entry.

Inputs:

- `device`: Device used to report validation errors.
- `layout_entries`: Layout entries keyed by binding number.
- `seen`: Binding numbers provided by the bind group descriptor.

Returns:

- `true` when every layout binding has a corresponding bind group entry.
*/
_bind_group_entries_complete_validate :: proc(
    device: Device,
    layout_entries: map[u32]Bind_Group_Layout_Entry,
    seen: []u32,
    loc := #caller_location,
) -> bool {
    valid := true
    // Every declared layout binding must have been supplied by the descriptor.
    for binding, _ in layout_entries {
        if !slice.contains(seen, binding) {
            gpu_report_validation_error(
                device,
                "bind group does not provide an entry for every layout binding",
                loc,
            )
            valid = false
        }
    }
    return valid
}
