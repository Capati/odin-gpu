#+vet explicit-allocators
package gpu

import "core:fmt"
import intr "base:intrinsics"

/*
Shared render-pass binding, draw and target validation.

Backends resolve the handles and metadata objects, then call these helpers so
vertex/index/indirect range checks, pipeline-target compatibility and timestamp
write rules stay identical across backends.
*/

/*
Returns whether one vertex slot's byte span fits in `bound_size`.

The last vertex starts at `stride * (count - 1)` and its attributes extend
`last` bytes. Uses 128-bit arithmetic so large counts cannot wrap.

Inputs:

- `stride`: Vertex stride in bytes.
- `last`: Offset of the last byte read by the slot's attributes.
- `count`: Number of vertices or instances.
- `bound_size`: Bound vertex-buffer size in bytes.

Returns:

- `true` when the accessed span fits in `bound_size`.
*/
_render_pass_vertex_range_fits :: proc "contextless" (
    stride, last: u64,
    count: u64,
    bound_size: u64,
) -> bool {
    // A zero count reads nothing.
    if count == 0 {
        return true
    }
    span := u128(stride) * u128(count - 1) + u128(last)
    return span <= u128(bound_size)
}

/*
Returns whether `index_count` indices starting at `first_index` fit in an
index buffer of `index_buffer_size` bytes with `index_format`.

Inputs:

- `index_format`: Index element format.
- `index_buffer_size`: Bound index-buffer size in bytes.
- `index_count`: Number of indices read.
- `first_index`: First index offset.

Returns:

- `true` when the index range fits in the buffer.
*/
_render_pass_index_range_fits :: proc "contextless" (
    index_format: Index_Format,
    index_buffer_size: u64,
    index_count: u32,
    first_index: u32,
) -> bool {
    index_size := u64(index_format == .Uint16 ? 2 : 4)
    available := index_buffer_size / index_size
    return u64(index_count) + u64(first_index) <= available
}

/*
Reports whether every pipeline vertex slot the draw reads fits its bound
vertex-buffer range.

Inputs:

- `pipeline`: Pipeline whose vertex slots are checked.
- `vertex_sizes`: Bound vertex-buffer size per slot.
- `first_vertex`: First vertex index for the draw.
- `vertex_count`: Number of vertices for the draw.
- `first_instance`: First instance index for the draw.
- `instance_count`: Number of instances for the draw.
- `check_vertex`: Whether vertex-step slots need a range check.

Returns:

- `true` when every used slot fits its bound buffer.
*/
@(require_results)
_render_pass_vertex_ranges_fit :: proc(
    pipeline: ^_Render_Pipeline_Impl,
    vertex_sizes: []u64,
    first_vertex, vertex_count, first_instance, instance_count: u32,
    check_vertex: bool,
) -> bool {
    for slot in 0 ..< MAX_VERTEX_BUFFERS {
        // Skip slots the pipeline never reads.
        if (pipeline.vertex_mask & (u32(1) << u32(slot))) == 0 {
            continue
        }
        count: u64
        if pipeline.vertex_step[slot] == .Vertex {
            // Vertex-step slots follow the draw's vertex range.
            if !check_vertex {
                continue
            }
            count = u64(first_vertex) + u64(vertex_count)
        } else {
            // Instance-step slots follow the draw's instance range.
            count = u64(first_instance) + u64(instance_count)
        }
        bound_size := slot < len(vertex_sizes) ? vertex_sizes[slot] : 0
        if !_render_pass_vertex_range_fits(
            pipeline.vertex_stride[slot],
            pipeline.vertex_last[slot],
            count,
            bound_size,
        ) {
            return false
        }
    }
    return true
}

/*
Validates vertex-rate and instance-rate ranges for every slot the pipeline
reads. Vertex-step slots use the vertex range when `check_vertex` is true;
instance-step slots always use the instance range.

Inputs:

- `device`: Device used to report validation errors.
- `pipeline`: Pipeline whose vertex slots are checked.
- `vertex_sizes`: Bound vertex-buffer size per slot.
- `first_vertex`: First vertex index for the draw.
- `vertex_count`: Number of vertices for the draw.
- `first_instance`: First instance index for the draw.
- `instance_count`: Number of instances for the draw.
- `check_vertex`: Whether vertex-step slots need a range check.

Returns:

- `true` when every used slot fits its bound buffer.
*/
_render_pass_vertex_ranges_validate :: proc(
    device: Device,
    pipeline: ^_Render_Pipeline_Impl,
    vertex_sizes: []u64,
    first_vertex, vertex_count, first_instance, instance_count: u32,
    check_vertex: bool,
    loc := #caller_location,
) -> bool {
    if !_render_pass_vertex_ranges_fit(
        pipeline,
        vertex_sizes,
        first_vertex,
        vertex_count,
        first_instance,
        instance_count,
        check_vertex,
    ) {
        gpu_report_validation_error(
            device,
            "draw reads past the bound vertex buffer",
            loc,
        )
        return false
    }
    return true
}

/*
Validates that the pipeline's sample count, color targets, depth/stencil
presence and formats, and read-only aspects match the active render pass.

Inputs:

- `device`: Device used to report validation errors.
- `pass`: Active render-pass implementation.
- `pipeline`: Pipeline to check against the pass.

Returns:

- `true` when the pipeline is compatible with the pass targets.
*/
_render_pass_pipeline_targets_validate :: proc(
    device: Device,
    pass: ^_Render_Pass_Impl,
    pipeline: ^_Render_Pipeline_Impl,
    loc := #caller_location,
) -> bool {
    // Sample count must match the attachment sample count.
    if pipeline.sample_count != pass.sample_count {
        gpu_report_validation_error(
            device,
            "pipeline sample count does not match the render pass",
            loc,
        )
        return false
    }
    pass_color_count := u32(len(pass.color_formats))
    if pipeline.color_count != pass_color_count {
        gpu_report_validation_error(
            device,
            "pipeline color target count does not match the render pass",
            loc,
        )
        return false
    }
    // Each color target format must match the pass attachment format.
    for i in 0 ..< pass_color_count {
        if pipeline.color_formats[i] != pass.color_formats[i] {
            gpu_report_validation_error(
                device,
                "pipeline color target format does not match the render pass",
                loc,
            )
            return false
        }
    }
    // Depth/stencil presence and format must agree when the pass has one.
    if pipeline.has_depth_stencil != pass.has_depth_stencil {
        gpu_report_validation_error(
            device,
            "pipeline depth/stencil compatibility does not match the render pass",
            loc,
        )
        return false
    }
    if pass.has_depth_stencil {
        depth_format := pass.depth_stencil.depth_stencil_format
        if pipeline.depth_format != depth_format {
            gpu_report_validation_error(
                device,
                "pipeline depth/stencil format does not match the render pass",
                loc,
            )
            return false
        }
        aspects := texture_format_aspects_from(depth_format)
        // A read-only attachment cannot be written by the pipeline.
        if .Depth in aspects &&
           pass.depth_stencil.depth_read_only &&
           !pipeline.depth_read_only {
            gpu_report_validation_error(
                device,
                "pipeline writes depth while the attachment is read-only",
                loc,
            )
            return false
        }
        if .Stencil in aspects &&
           pass.depth_stencil.stencil_read_only &&
           !pipeline.stencil_read_only {
            gpu_report_validation_error(
                device,
                "pipeline writes stencil while the attachment is read-only",
                loc,
            )
            return false
        }
    }
    return true
}

/*
Validates that `slot` is a valid vertex buffer slot for `device`.

Inputs:

- `device`: Device whose vertex-buffer limits apply.
- `slot`: Vertex buffer slot index.

Returns:

- `true` when the slot is within device limits.
*/
_render_pass_vertex_slot_validate :: proc(
    device: Device,
    slot: u32,
    loc := #caller_location,
) -> bool {
    limits := _device_get_internal_impl(device, loc).limits
    if slot >= limits.max_vertex_buffers || slot >= MAX_VERTEX_BUFFERS {
        gpu_report_validation_error(device, "vertex buffer slot exceeds the limit", loc)
        return false
    }
    return true
}

/*
Validates a vertex-buffer binding against shared usage, alignment, and range
rules. Returns the effective bound size, resolving `WHOLE_SIZE` to the rest
of the buffer.

Inputs:

- `device`: Device used to report validation errors.
- `visible_size`: Accessible buffer size in bytes.
- `public_usage`: Public buffer usage flags.
- `offset`: Binding byte offset.
- `size`: Requested binding size, or `WHOLE_SIZE`.

Returns:

- Effective bound size and whether the binding is valid.
*/
_render_pass_vertex_binding_validate :: proc(
    device: Device,
    visible_size: u64,
    public_usage: Buffer_Usages,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> (
    effective_size: u64,
    ok: bool,
) {
    // Vertex buffers must carry the Vertex usage and 4-byte alignment.
    if .Vertex not_in public_usage {
        gpu_report_validation_error(device, "vertex buffer requires the [Vertex] usage", loc)
        return 0, false
    }
    if offset % 4 != 0 {
        gpu_report_validation_error(device, "vertex buffer offset must be 4-byte aligned", loc)
        return 0, false
    }
    if offset > visible_size {
        gpu_report_validation_error(device, "vertex buffer offset is outside the buffer", loc)
        return 0, false
    }
    remaining := visible_size - offset
    // WHOLE_SIZE covers everything from the offset to the end.
    if size == WHOLE_SIZE {
        return remaining, true
    }
    if size > remaining {
        gpu_report_validation_error(device, "vertex buffer range is outside the buffer", loc)
        return 0, false
    }
    return size, true
}

/*
Validates an index-buffer binding against format, usage, alignment, and range
rules. Returns the effective bound size, resolving `WHOLE_SIZE`.

Inputs:

- `device`: Device used to report validation errors.
- `format`: Index element format.
- `visible_size`: Accessible buffer size in bytes.
- `public_usage`: Public buffer usage flags.
- `offset`: Binding byte offset.
- `size`: Requested binding size, or `WHOLE_SIZE`.

Returns:

- Effective bound size and whether the binding is valid.
*/
_render_pass_index_binding_validate :: proc(
    device: Device,
    format: Index_Format,
    visible_size: u64,
    public_usage: Buffer_Usages,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> (
    effective_size: u64,
    ok: bool,
) {
    // Index buffers must use a supported element format, carry Index usage and
    // align to the element size.
    if format != .Uint16 && format != .Uint32 {
        gpu_report_validation_error(device, "index format must be Uint16 or Uint32", loc)
        return 0, false
    }
    if .Index not_in public_usage {
        gpu_report_validation_error(device, "index buffer requires the [Index] usage", loc)
        return 0, false
    }
    index_size := u64(format == .Uint16 ? 2 : 4)
    if offset % index_size != 0 {
        gpu_report_validation_error(
            device,
            "index buffer offset must be aligned to the index size",
            loc,
        )
        return 0, false
    }
    if offset > visible_size {
        gpu_report_validation_error(device, "index buffer offset is outside the buffer", loc)
        return 0, false
    }
    remaining := visible_size - offset
    // WHOLE_SIZE covers everything from the offset to the end.
    if size == WHOLE_SIZE {
        return remaining, true
    }
    if size > remaining {
        gpu_report_validation_error(device, "index buffer range is outside the buffer", loc)
        return 0, false
    }
    return size, true
}

/*
Validates an indirect-argument buffer binding against shared usage,
alignment, and range rules.

Inputs:

- `device`: Device used to report validation errors.
- `visible_size`: Accessible buffer size in bytes.
- `public_usage`: Public buffer usage flags.
- `offset`: Binding byte offset.
- `arguments_size`: Size of the indirect argument data in bytes.

Returns:

- `true` when the indirect binding is valid.
*/
_render_pass_indirect_binding_validate :: proc(
    device: Device,
    visible_size: u64,
    public_usage: Buffer_Usages,
    offset: u64,
    arguments_size: u64,
    loc := #caller_location,
) -> bool {
    // Indirect arguments need the Indirect usage and 4-byte alignment.
    if .Indirect not_in public_usage {
        gpu_report_validation_error(device, "indirect buffer requires the [Indirect] usage", loc)
        return false
    }
    if offset % 4 != 0 {
        gpu_report_validation_error(device, "indirect buffer offset must be 4-byte aligned", loc)
        return false
    }
    if offset > visible_size || arguments_size > visible_size - offset {
        gpu_report_validation_error(device, "indirect arguments do not fit in the buffer", loc)
        return false
    }
    return true
}

/*
Validates that a draw supplies the blend constant when its pipeline uses one.

Inputs:

- `device`: Device used to report validation errors.
- `pipeline`: Active pipeline implementation.
- `blend_constant_set`: Whether the render pass has received a blend constant.

Returns:

- `true` when the pipeline does not need the constant or it has been set.
*/
_render_pass_blend_constant_validate :: proc(
    device: Device,
    pipeline: ^_Render_Pipeline_Impl,
    blend_constant_set: bool,
    loc := #caller_location,
) -> bool {
    if pipeline.requires_blend_constant && !blend_constant_set {
        gpu_report_validation_error(
            device,
            "blend constant must be set before drawing with a pipeline that uses it",
            loc,
        )
        return false
    }
    return true
}

/*
Validates that an indexed draw's index range lies inside the bound index
buffer.

Inputs:

- `device`: Device used to report validation errors.
- `index_format`: Index element format.
- `index_buffer_size`: Bound index-buffer size in bytes.
- `index_count`: Number of indices read.
- `first_index`: First index offset.

Returns:

- `true` when the index range fits.
*/
_render_pass_index_range_validate :: proc(
    device: Device,
    index_format: Index_Format,
    index_buffer_size: u64,
    index_count: u32,
    first_index: u32,
    loc := #caller_location,
) -> bool {
    if !_render_pass_index_range_fits(index_format, index_buffer_size, index_count, first_index) {
        gpu_report_validation_error(device, "drawIndexed index range is out of bounds", loc)
        return false
    }
    return true
}

/*
Validates that a bound strip pipeline's primitive restart format matches the
bound index buffer format. A missing index buffer imposes no strip-format rule.

Inputs:

- `device`: Device used to report validation errors.
- `pipeline`: Active pipeline implementation.
- `has_index_buffer`: Whether an index buffer is bound.
- `index_format`: Bound index-buffer format.

Returns:

- `true` when the strip index format matches or no strip is active.
*/
_render_pass_strip_index_validate :: proc(
    device: Device,
    pipeline: ^_Render_Pipeline_Impl,
    has_index_buffer: bool,
    index_format: Index_Format,
    loc := #caller_location,
) -> bool {
    // Without an index buffer there is nothing to compare.
    if !has_index_buffer {
        return true
    }
    is_strip := pipeline.topology == .Triangle_Strip || pipeline.topology == .Line_Strip
    if is_strip &&
       (pipeline.strip_index_format == .Undefined ||
           pipeline.strip_index_format != index_format) {
        gpu_report_validation_error(
            device,
            "index format does not match the pipeline's strip index format",
            loc,
        )
        return false
    }
    return true
}

/*
Returns the number of bind group slots occupied up to the highest bound group,
counting empty gaps below it.
*/
@(require_results)
_render_pass_bind_group_space_used :: proc(bound_groups: []Bind_Group) -> u32 {
    for i := len(bound_groups) - 1; i >= 0; i -= 1 {
        if bound_groups[i] != {} {
            return u32(i + 1)
        }
    }
    return 0
}

/*
Returns the number of vertex buffer slots occupied up to the highest bound
slot, counting empty gaps below it.
*/
@(require_results)
_render_pass_vertex_buffer_space_used :: proc(bound_slots: []bool) -> u32 {
    for i := len(bound_slots) - 1; i >= 0; i -= 1 {
        if bound_slots[i] {
            return u32(i + 1)
        }
    }
    return 0
}

/*
Returns the number of slots occupied up to the highest set bit in `mask`.
*/
@(require_results)
_render_pass_slot_mask_space_used :: proc(mask: u32) -> u32 {
    return 32 - intr.count_leading_zeros(mask)
}

/*
Reports whether the highest used bind group and vertex buffer slots exceed the
device's `max_bind_groups_plus_vertex_buffers` limit.
*/
@(require_results)
_render_pass_bind_groups_plus_vertex_buffers_exceeded :: proc(
    device: Device,
    bind_group_space_used: u32,
    vertex_buffer_space_used: u32,
) -> bool {
    device_impl := _device_get_internal_impl(device)
    total := u64(bind_group_space_used) + u64(vertex_buffer_space_used)
    return total > u64(device_impl.limits.max_bind_groups_plus_vertex_buffers)
}

/*
Reports the slot limit violation and returns `false`.
*/
@(require_results)
_render_pass_bind_groups_plus_vertex_buffers_reject :: proc(
    device: Device,
    loc := #caller_location,
) -> bool {
    gpu_report_validation_error(
        device,
        "draw uses more bind group plus vertex buffer slots than max_bind_groups_plus_vertex_buffers allows",
        loc,
    )
    return false
}

/*
Validates the state every non-mesh draw shares: every pipeline vertex slot
is bound, the used bind group plus vertex buffer slots fit the device limit,
indexed draws have an index buffer when required, and bound strip pipelines
use a matching index format.

Inputs:

- `device`: Device used to report validation errors.
- `pipeline`: Active pipeline implementation.
- `bound_vertex_slots`: Per-slot binding flags.
- `slot_limit_exceeded`: Whether the used bind group plus vertex buffer slots
  exceed the device limit.
- `has_index_buffer`: Whether an index buffer is bound.
- `index_format`: Bound index-buffer format.
- `indexed`: Whether the draw is indexed.
- `require_index`: Whether an indexed draw must have an index buffer.

Returns:

- `true` when the draw slots and index state are valid.
*/
@(require_results)
_render_pass_draw_slots_validate :: #force_inline proc(
    device: Device,
    pipeline: ^_Render_Pipeline_Impl,
    bound_vertex_slots: []bool,
    slot_limit_exceeded: bool,
    has_index_buffer: bool,
    index_format: Index_Format,
    indexed: bool,
    require_index: bool,
    loc := #caller_location,
) -> bool {
    // Every vertex slot the pipeline declares must have a bound buffer.
    for slot in 0 ..< MAX_VERTEX_BUFFERS {
        if (pipeline.vertex_mask & (u32(1) << u32(slot))) == 0 {
            continue
        }
        if slot >= len(bound_vertex_slots) || !bound_vertex_slots[slot] {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "draw requires vertex buffer slot %d to be bound",
                    slot,
                ),
                loc,
            )
            return false
        }
    }
    if slot_limit_exceeded {
        return _render_pass_bind_groups_plus_vertex_buffers_reject(device, loc)
    }
    if indexed {
        // Some indexed draws require an index buffer; strip draws also need a
        // matching strip index format.
        if require_index && !has_index_buffer {
            gpu_report_validation_error(device, "drawIndexed requires an index buffer", loc)
            return false
        }
        if !_render_pass_strip_index_validate(
            device,
            pipeline,
            has_index_buffer,
            index_format,
            loc,
        ) {
            return false
        }
    }
    return true
}

/*
Validates the query indices of a render-pass timestamp write pair.

Undefined indices skip that write; every defined index must be below
`query_count`, and two defined indices must address different slots.

Inputs:

- `device`: Device used to report validation errors.
- `writes`: Timestamp write locations to validate.
- `query_count`: Number of slots in the query set.

Returns:

- `true` when every defined timestamp write index is valid.
*/
_render_pass_timestamp_writes_validate :: proc(
    device: Device,
    writes: Render_Pass_Timestamp_Writes,
    query_count: u32,
    loc := #caller_location,
) -> bool {
    valid := true
    begin := writes.beginning_of_pass_write_index
    end := writes.end_of_pass_write_index
    // Defined write indices must fit the query set.
    if begin != QUERY_SET_INDEX_UNDEFINED && begin >= query_count {
        gpu_report_validation_error(device, "timestamp write index is out of range", loc)
        valid = false
    }
    if end != QUERY_SET_INDEX_UNDEFINED && end >= query_count {
        gpu_report_validation_error(device, "timestamp write index is out of range", loc)
        valid = false
    }
    // Beginning and end writes cannot target the same slot.
    if begin != QUERY_SET_INDEX_UNDEFINED &&
       end != QUERY_SET_INDEX_UNDEFINED &&
       begin == end {
        gpu_report_validation_error(device, "timestamp writes must use different slots", loc)
        valid = false
    }
    return valid
}
