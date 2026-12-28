#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"

import shader "shader"

/*
Queries one entry point's stage interface from the active backend.

Inputs:

- `module_handle`: Shader module to inspect.
- `stage`: Required shader stage.
- `entry_point`: Entry-point name to find.
- `inputs`, `outputs`: Destination lists for the flattened interface values.
- `allocator`: Allocator used for list growth.
- `loc`: Caller location for diagnostics.

Returns:

- The backend query result, or `.Unavailable` when the backend has no
  reflection hook.
*/
@(private = "file")
_render_pipeline_query_entry_point_io :: proc(
    module_handle: Shader_Module,
    stage: Shader_Stage,
    entry_point: string,
    inputs: ^[dynamic]Shader_Io_Var,
    outputs: ^[dynamic]Shader_Io_Var,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Shader_Io_Query_Result {
    if module_handle == {} || module_handle.device == nil {
        return .Unavailable
    }
    api := _device_get_device_api_impl(module_handle.device, loc)
    if api == nil || api.shader_module_get_entry_point_io == nil {
        return .Unavailable
    }
    return api.shader_module_get_entry_point_io(
        module_handle,
        stage,
        entry_point,
        inputs,
        outputs,
        allocator,
        loc,
    )
}

/*
Normalized interpolation state of a stage IO variable.

The frontend defaults float vertex outputs and fragment inputs to perspective
interpolation with center sampling when no `@interpolate` attribute is present.
*/
Shader_Io_Interpolation_State :: struct {
    // Whether an interpolation type applies.
    has_type:     bool,
    // Effective interpolation type.
    type:         shader.Ir_Interpolation_Type,
    // Whether an explicit or default sampling mode applies.
    has_sampling: bool,
    // Effective sampling mode.
    sampling:     shader.Ir_Interpolation_Sampling,
}

/*
Returns the effective interpolation and sampling state of one IO variable.

Inputs:

- `var`: Normalized IO variable to inspect.

Returns:

- The normalized interpolation state used for cross-stage comparison.
*/
_render_pipeline_io_interpolation_state :: proc(
    var: Shader_Io_Var,
) -> Shader_Io_Interpolation_State {
    if interp, has_interp := var.interpolation.?; has_interp {
        state := Shader_Io_Interpolation_State {
            has_type = true,
            type     = interp.type,
        }
        if interp.sampling != .Default {
            state.has_sampling = true
            state.sampling = interp.sampling
        }
        return state
    }
    // Naga applies perspective/center defaults to float location IO that omits
    // @interpolate. Integer IO must specify flat explicitly.
    if var.ty.scalar == .F32 || var.ty.scalar == .F16 || var.ty.scalar == .F64 {
        return Shader_Io_Interpolation_State {
            has_type     = true,
            type         = .Perspective,
            has_sampling = true,
            sampling     = .Center,
        }
    }
    return {}
}

/*
Reports whether two normalized IO type shapes are identical.
*/
@(private = "file")
_render_pipeline_io_types_equal :: proc(a, b: Shader_Io_Type) -> bool {
    return(
        a.dimension == b.dimension &&
        a.scalar == b.scalar &&
        a.columns == b.columns &&
        a.rows == b.rows \
    )
}

/*
Validates vertex-to-fragment stage interface compatibility for one pipeline.

Inputs:

- `device`: Device used to report validation errors.
- `descriptor`: Render-pipeline descriptor being validated.
- `vertex_io`: Reflected vertex-entry-point interface.
- `fragment_io`: Reflected fragment-entry-point interface, when available.
- `loc`: Caller location for diagnostics.

Returns:

- `true` when every stage interface rule holds.
*/
@(private = "file")
_render_pipeline_stage_io_validate :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    vertex_io: Shader_Entry_Point_Io,
    fragment_io: Shader_Entry_Point_Io,
    loc := #caller_location,
) -> bool {
    if !vertex_io.valid {
        return true
    }

    valid := true
    limits := _device_get_internal_impl(device, loc).limits
    max_inter := limits.max_inter_stage_shader_variables

    // Vertex outputs reserve slots for point-list primitives and clip distances.
    vertex_var_deduction: u32
    vertex_location_deduction: u32
    if descriptor.primitive.topology == .Point_List {
        vertex_var_deduction += 1
    }
    for output in vertex_io.outputs {
        if output.is_builtin && output.builtin == .Clip_Distances {
            slots := (output.array_size + 3) / 4
            vertex_var_deduction += slots
            vertex_location_deduction += slots
            break
        }
    }
    max_vertex_vars :=
        max_inter > vertex_var_deduction ? max_inter - vertex_var_deduction : 0
    max_vertex_locations :=
        max_inter > vertex_location_deduction ? max_inter - vertex_location_deduction : 0
    vertex_output_count: u32
    for output in vertex_io.outputs {
        if output.is_builtin {
            continue
        }
        vertex_output_count += 1
        valid &= gpu_validate(
            device,
            output.location < max_vertex_locations,
            fmt.tprintf(
                "vertex shader output location %d exceeds max_inter_stage_shader_variables",
                output.location,
            ),
            loc,
        )
    }
    valid &= gpu_validate(
        device,
        vertex_output_count <= max_vertex_vars,
        "vertex shader output count exceeds max_inter_stage_shader_variables",
        loc,
    )

    // Fragment inputs reserve variables for standard inter-stage builtins.
    fragment_var_deduction: u32
    for input in fragment_io.inputs {
        if !input.is_builtin {
            continue
        }
        #partial switch input.builtin {
        case .Front_Facing,
             .Sample_Index,
             .Sample_Mask,
             .Primitive_Index,
             .Subgroup_Size,
             .Subgroup_Invocation_Id,
             .View_Index,
             .Point_Coord:
            fragment_var_deduction += 1
        }
    }
    max_fragment_vars :=
        max_inter > fragment_var_deduction ? max_inter - fragment_var_deduction : 0
    fragment_input_count: u32
    has_per_vertex := false
    for input in fragment_io.inputs {
        if input.is_builtin {
            continue
        }
        fragment_input_count += 1
        valid &= gpu_validate(
            device,
            input.location < max_inter,
            fmt.tprintf(
                "fragment shader input location %d exceeds max_inter_stage_shader_variables",
                input.location,
            ),
            loc,
        )
        if interp, has_interp := input.interpolation.?; has_interp &&
           interp.type == .Per_Vertex {
            has_per_vertex = true
        }
    }
    valid &= gpu_validate(
        device,
        fragment_input_count <= max_fragment_vars,
        "fragment shader input count exceeds max_inter_stage_shader_variables",
        loc,
    )

    // Per-vertex fragment inputs are only defined for triangle topologies.
    if has_per_vertex {
        topology := descriptor.primitive.topology
        valid &= gpu_validate(
            device,
            topology == .Triangle_List || topology == .Triangle_Strip,
            "per-vertex fragment inputs require a triangle primitive topology",
            loc,
        )
    }

    if !fragment_io.valid {
        return valid
    }

    // Compare each fragment input against the vertex output at the same location.
    for input in fragment_io.inputs {
        if input.is_builtin {
            continue
        }
        provided: Maybe(Shader_Io_Var)
        for output in vertex_io.outputs {
            if !output.is_builtin && output.location == input.location {
                provided = output
                break
            }
        }
        if output, has_output := provided.?; !has_output {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "fragment input location %d is not provided by the vertex stage",
                    input.location,
                ),
                loc,
            )
            valid = false
            continue
        } else {
            if !_render_pipeline_io_types_equal(input.ty, output.ty) {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "fragment input location %d type does not match the vertex output",
                        input.location,
                    ),
                    loc,
                )
                valid = false
            }
            input_interp := _render_pipeline_io_interpolation_state(input)
            output_interp := _render_pipeline_io_interpolation_state(output)
            if input_interp.has_type != output_interp.has_type ||
               input_interp.type != output_interp.type {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "fragment input location %d interpolation does not match the vertex output",
                        input.location,
                    ),
                    loc,
                )
                valid = false
            }
            if input_interp.has_sampling != output_interp.has_sampling ||
               input_interp.sampling != output_interp.sampling {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "fragment input location %d sampling does not match the vertex output",
                        input.location,
                    ),
                    loc,
                )
                valid = false
            }
            if input.per_primitive != output.per_primitive {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "fragment input location %d per_primitive does not match the vertex output",
                        input.location,
                    ),
                    loc,
                )
                valid = false
            }
        }
    }
    return valid
}

/*
Queries and validates the inter-stage interfaces of a render pipeline.

Inputs:

- `device`: Device used to report validation errors.
- `descriptor`: Render-pipeline descriptor being validated.
- `allocator`: Allocator for temporary interface lists.
- `loc`: Caller location for diagnostics.

Returns:

- `true` when both entry points resolve and their interfaces are compatible.
*/
_render_pipeline_validate_stage_io :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> bool {
    valid := true

    vertex_inputs := make([dynamic]Shader_Io_Var, 0, 4, allocator)
    vertex_outputs := make([dynamic]Shader_Io_Var, 0, 4, allocator)
    vertex_io := Shader_Entry_Point_Io{}
    if descriptor.mesh == nil {
        query := _render_pipeline_query_entry_point_io(
            descriptor.vertex.module,
            .Vertex,
            descriptor.vertex.entry_point,
            &vertex_inputs,
            &vertex_outputs,
            allocator,
            loc,
        )
        switch query {
        case .Found:
            vertex_io = Shader_Entry_Point_Io {
                valid   = true,
                inputs  = vertex_inputs[:],
                outputs = vertex_outputs[:],
            }
        case .NotFound:
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "vertex shader module has no entry point '%s'",
                    descriptor.vertex.entry_point,
                ),
                loc,
            )
            valid = false
        case .Unavailable:
        }
    }

    fragment_io := Shader_Entry_Point_Io{}
    if fragment := descriptor.fragment; fragment != nil {
        fragment_inputs := make([dynamic]Shader_Io_Var, 0, 4, allocator)
        fragment_outputs := make([dynamic]Shader_Io_Var, 0, 4, allocator)
        query := _render_pipeline_query_entry_point_io(
            fragment.module,
            .Fragment,
            fragment.entry_point,
            &fragment_inputs,
            &fragment_outputs,
            allocator,
            loc,
        )
        switch query {
        case .Found:
            fragment_io = Shader_Entry_Point_Io {
                valid   = true,
                inputs  = fragment_inputs[:],
                outputs = fragment_outputs[:],
            }
        case .NotFound:
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "fragment shader module has no entry point '%s'",
                    fragment.entry_point,
                ),
                loc,
            )
            valid = false
        case .Unavailable:
        }
    }

    if valid {
        valid = _render_pipeline_stage_io_validate(device, descriptor, vertex_io, fragment_io, loc)
    }
    return valid
}
