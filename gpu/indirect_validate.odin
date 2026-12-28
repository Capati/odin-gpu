#+vet explicit-allocators
package gpu

// Core
import "core:mem"

/*
Shared CPU-side validation for indirect draw and dispatch arguments.

Backends use these helpers to turn invalid indirect calls into no-ops before
issuing native commands, once they have CPU-readable argument bytes.
*/

/*
Reports whether `device` enables indirect call content validation.

Inputs:

- `device`: Device to inspect.

Returns:

- `true` when the owning instance carries `Validation_Indirect_Call`.
*/
@(require_results)
_device_validation_indirect_call_enabled :: proc(device: Device) -> bool {
    if device == nil {
        return false
    }
    device_impl := _device_get_internal_impl(device)
    if device_impl.instance == nil {
        return false
    }
    return .Validation_Indirect_Call in _instance_get_internal_impl(device_impl.instance).flags
}

/*
Decodes little-endian 32-bit words from raw argument bytes.

Inputs:

- `data`: Raw indirect argument bytes.
- `out`: Destination word slice.

Returns:

- `true` when `data` holds at least `len(out)` words.
*/
@(require_results)
_indirect_decode_args :: proc(data: []u8, out: []u32) -> bool {
    byte_count := len(out) * size_of(u32)
    if len(data) < byte_count {
        return false
    }
    if byte_count > 0 {
        mem.copy(rawptr(raw_data(out)), rawptr(raw_data(data)), byte_count)
    }
    return true
}

/*
Validates one indirect draw argument record against the bound pipeline state.

The argument layout is `{vertex_count, instance_count, first_vertex,
first_instance}` for non-indexed draws and `{index_count, instance_count,
first_index, base_vertex, first_instance}` for indexed draws.

Inputs:

- `pipeline`: Active render pipeline whose vertex layout is checked.
- `vertex_sizes`: Bound byte size of each vertex buffer slot.
- `has_index_buffer`: Whether an index buffer is bound.
- `index_format`: Bound index element format.
- `index_buffer_size`: Bound index buffer size in bytes.
- `indexed`: Whether the record uses the indexed layout.
- `indirect_first_instance`: Whether non-zero `first_instance` is supported.
- `args`: Decoded argument words for one draw.

Returns:

- `true` when the draw arguments fit the bound buffers and feature set.
*/
@(require_results)
_indirect_draw_args_valid :: proc(
    pipeline: ^_Render_Pipeline_Impl,
    vertex_sizes: []u64,
    has_index_buffer: bool,
    index_format: Index_Format,
    index_buffer_size: u64,
    indexed: bool,
    indirect_first_instance: bool,
    args: []u32,
) -> bool {
    if pipeline == nil {
        return false
    }
    required_words := 4 if !indexed else 5
    if len(args) < required_words {
        return false
    }

    vertex_or_index_count := args[0]
    instance_count := args[1]
    first_vertex_or_index := args[2]
    first_instance := args[4] if indexed else args[3]

    // Non-zero `first_instance` requires the device feature.
    if !indirect_first_instance && first_instance != 0 {
        return false
    }

    // Every instance-stepped slot must cover the requested instance range.
    instance_total := u64(first_instance) + u64(instance_count)
    for slot in 0 ..< MAX_VERTEX_BUFFERS {
        if (pipeline.vertex_mask & (u32(1) << u32(slot))) == 0 {
            continue
        }
        if pipeline.vertex_step[slot] != .Instance {
            continue
        }
        bound_size := slot < len(vertex_sizes) ? vertex_sizes[slot] : 0
        if !_render_pass_vertex_range_fits(
            pipeline.vertex_stride[slot],
            pipeline.vertex_last[slot],
            instance_total,
            bound_size,
        ) {
            return false
        }
    }

    if indexed {
        // The index range is the only geometry range validated for indexed
        // indirect draws.
        bound_index_size := has_index_buffer ? index_buffer_size : 0
        return _render_pass_index_range_fits(
            index_format,
            bound_index_size,
            vertex_or_index_count,
            first_vertex_or_index,
        )
    }

    // Every vertex-stepped slot must cover the requested vertex range.
    vertex_total := u64(first_vertex_or_index) + u64(vertex_or_index_count)
    for slot in 0 ..< MAX_VERTEX_BUFFERS {
        if (pipeline.vertex_mask & (u32(1) << u32(slot))) == 0 {
            continue
        }
        if pipeline.vertex_step[slot] != .Vertex {
            continue
        }
        bound_size := slot < len(vertex_sizes) ? vertex_sizes[slot] : 0
        if !_render_pass_vertex_range_fits(
            pipeline.vertex_stride[slot],
            pipeline.vertex_last[slot],
            vertex_total,
            bound_size,
        ) {
            return false
        }
    }
    return true
}

/*
Validates one indirect dispatch argument record.

Inputs:

- `args`: Decoded argument words `{x, y, z}`.
- `max_workgroups`: Device per-dimension workgroup limit.

Returns:

- `true` when all three dimensions are within the limit.
*/
@(require_results)
_indirect_dispatch_args_valid :: proc(args: []u32, max_workgroups: u32) -> bool {
    if len(args) < 3 {
        return false
    }
    return(
        args[0] <= max_workgroups &&
        args[1] <= max_workgroups &&
        args[2] <= max_workgroups \
    )
}
