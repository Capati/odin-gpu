#+vet explicit-allocators
package gpu

// Core
import "base:runtime"

import shader "shader"

/*
Shape of a numeric shader IO value.
*/
Shader_Io_Dimension :: enum u8 {
    // One scalar component.
    Scalar,
    // Two to four vector components.
    Vector,
    // A column-major matrix.
    Matrix,
}

/*
Normalized numeric type of one user-defined shader IO value.
*/
Shader_Io_Type :: struct {
    // Scalar, vector or matrix shape.
    dimension: Shader_Io_Dimension,
    // Scalar element type.
    scalar:    shader.Ir_Scalar_Kind,
    // Vector width or matrix column count; 1 for scalars.
    columns:   u8,
    // Matrix row count; 1 for scalars and vectors.
    rows:      u8,
}

/*
One flattened entry-point input or output variable.
*/
Shader_Io_Var :: struct {
    // Whether the variable uses a `@builtin` binding.
    is_builtin:    bool,
    // Builtin identity when `is_builtin` is true.
    builtin:       shader.Ir_Builtin,
    // `@location` index when `is_builtin` is false.
    location:      u32,
    // Whether `@invariant` was present.
    invariant:     bool,
    // Whether `@per_primitive` was present.
    per_primitive: bool,
    // `@blend_src` index, when present.
    blend_src:     Maybe(u32),
    // Explicit `@interpolate` attributes, when present.
    interpolation: Maybe(shader.Ir_Interpolation),
    // Numeric type used for stage-interface compatibility checks.
    ty:            Shader_Io_Type,
    // Constant array length for array-valued builtins, or 0 when not an array.
    array_size:    u32,
}

/*
Flattened input and output interface of one shader entry point.
*/
Shader_Entry_Point_Io :: struct {
    // True when the backend supplied reflection metadata for this entry point.
    valid:   bool,
    // Flattened stage inputs; empty when the entry point has none.
    inputs:  []Shader_Io_Var,
    // Flattened stage outputs; empty when the entry point has none.
    outputs: []Shader_Io_Var,
}

/*
Result of querying a shader module for entry-point interface metadata.
*/
Shader_Io_Query_Result :: enum u8 {
    // The module has no interface metadata (for example raw SPIR-V or DXBC).
    Unavailable,
    // The requested entry point was found and its interface was copied.
    Found,
    // The module has interface metadata but no matching entry point.
    NotFound,
}

/*
Maps an IR entry-point stage to the public shader-stage enum.

Inputs:

- `stage`: IR shader stage to map.

Returns:

- The matching public stage and `true`, or zero and `false` for unsupported
  stages.
*/
shader_io_stage_from_ir :: proc(stage: shader.Ir_Shader_Stage) -> (Shader_Stage, bool) {
    switch stage {
    case .Vertex:
        return .Vertex, true
    case .Fragment:
        return .Fragment, true
    case .Compute:
        return .Compute, true
    case .Mesh:
        return .Mesh, true
    case .Task:
        return .Task, true
    case .Ray_Generation:
        return .Ray_Generation, true
    case .Miss:
        return .Ray_Miss, true
    case .Any_Hit:
        return .Ray_Any_Hit, true
    case .Closest_Hit:
        return .Ray_Closest_Hit, true
    }
    return {}, false
}

/*
Extracts the normalized numeric type of an IR type used by entry-point IO.

Inputs:

- `m`: module owning the type table.
- `handle`: type handle to classify.
- `per_vertex`: whether a fragment per-vertex array should be unwrapped to its
  element type.

Returns:

- `ty`: scalar, vector or matrix shape and scalar kind.
- `array_size`: constant array length when the type is an array, else 0.
- `ok`: `true` when the type is a scalar, vector, matrix or array of them.
*/
shader_io_type_from_ir :: proc(
    m: ^shader.Ir_Module,
    handle: shader.Ir_Type_Handle,
    per_vertex := false,
) -> (
    ty: Shader_Io_Type,
    array_size: u32,
    ok: bool,
) {
    if m == nil || int(handle) < 0 || int(handle) >= len(m.types) {
        return {}, 0, false
    }
    inner := shader.ir_type_get(m, handle).inner
    if per_vertex {
        if arr, is_arr := inner.(shader.Ir_Array_Type); is_arr {
            count, is_const := arr.size.(shader.Ir_Array_Const)
            if !is_const || count.count != 3 {
                return {}, 0, false
            }
            return shader_io_type_from_ir(m, arr.base, false)
        }
    }
    #partial switch kind in inner {
    case shader.Ir_Array_Type:
        base_ty, _, base_ok := shader_io_type_from_ir(m, kind.base, false)
        if !base_ok {
            return {}, 0, false
        }
        count: u32
        if size, is_const := kind.size.(shader.Ir_Array_Const); is_const {
            count = size.count
        }
        return base_ty, count, true
    case shader.Ir_Scalar_Type:
        return Shader_Io_Type{
            dimension = .Scalar,
            scalar    = kind.kind,
            columns   = 1,
            rows      = 1,
        }, 0, true
    case shader.Ir_Vector_Type:
        return Shader_Io_Type{
            dimension = .Vector,
            scalar    = kind.scalar,
            columns   = kind.size,
            rows      = 1,
        }, 0, true
    case shader.Ir_Matrix_Type:
        return Shader_Io_Type{
            dimension = .Matrix,
            scalar    = kind.scalar,
            columns   = kind.columns,
            rows      = kind.rows,
        }, 0, true
    }
    return {}, 0, false
}

/*
Converts one reflected IO entry into a normalized interface variable.

Inputs:

- `m`: module owning the reflected types.
- `info`: reflected flattened input or output.

Returns:

- The normalized variable and `true`, or a zero variable and `false` when the
  value type is not a supported numeric type.
*/
shader_io_var_from_reflect :: proc(
    m: ^shader.Ir_Module,
    info: shader.Reflect_Io_Info,
) -> (
    out: Shader_Io_Var,
    ok: bool,
) {
    #partial switch binding in info.binding {
    case shader.Ir_Io_Location:
        per_vertex := false
        if interp, has_interp := binding.interpolation.?; has_interp {
            per_vertex = interp.type == .Per_Vertex
        }
        ty, _, ty_ok := shader_io_type_from_ir(m, info.ty, per_vertex)
        if !ty_ok {
            return {}, false
        }
        return Shader_Io_Var {
            is_builtin    = false,
            location      = binding.location,
            invariant     = binding.invariant,
            per_primitive = binding.per_primitive,
            blend_src     = binding.blend_src,
            interpolation = binding.interpolation,
            ty            = ty,
        }, true
    case shader.Ir_Io_Builtin:
        ty, array_size, ty_ok := shader_io_type_from_ir(m, info.ty, false)
        return Shader_Io_Var {
            is_builtin = true,
            builtin    = binding.builtin,
            invariant  = binding.invariant,
            ty         = ty_ok ? ty : Shader_Io_Type{},
            array_size = array_size,
        }, true
    }
    return {}, false
}

/*
Appends the flattened inputs and outputs of one reflected entry point to the
provided arrays.

Inputs:

- `m`: module owning the reflected types.
- `entry`: reflected entry point.
- `inputs`: destination for flattened inputs.
- `outputs`: destination for flattened outputs.

Returns:

- `true` when every IO value converted to a normalized variable.
*/
shader_io_append_entry_from_reflection :: proc(
    m: ^shader.Ir_Module,
    entry: shader.Reflect_Entry_Point_Info,
    inputs: ^[dynamic]Shader_Io_Var,
    outputs: ^[dynamic]Shader_Io_Var,
) -> bool {
    for info in entry.inputs {
        var, ok := shader_io_var_from_reflect(m, info)
        if !ok {
            return false
        }
        append(inputs, var)
    }
    for info in entry.outputs {
        var, ok := shader_io_var_from_reflect(m, info)
        if !ok {
            return false
        }
        append(outputs, var)
    }
    return true
}

/*
Builds an owned interface snapshot for one reflected entry point.

Inputs:

- `m`: module owning the reflected types.
- `entry`: reflected entry point.
- `allocator`: allocator owning the returned input and output slices.

Returns:

- A valid interface snapshot, or an invalid empty snapshot when conversion
  fails. Release valid snapshots with `shader_io_entry_destroy`.
*/
shader_io_entry_from_reflection :: proc(
    m: ^shader.Ir_Module,
    entry: shader.Reflect_Entry_Point_Info,
    allocator: runtime.Allocator,
) -> Shader_Entry_Point_Io {
    inputs := make([dynamic]Shader_Io_Var, 0, len(entry.inputs), allocator)
    outputs := make([dynamic]Shader_Io_Var, 0, len(entry.outputs), allocator)
    if !shader_io_append_entry_from_reflection(m, entry, &inputs, &outputs) {
        delete(inputs)
        delete(outputs)
        return {}
    }
    return Shader_Entry_Point_Io {
        valid   = true,
        inputs  = inputs[:],
        outputs = outputs[:],
    }
}

/*
Frees the slices owned by an interface snapshot.

Inputs:

- `io`: snapshot to release; reset to the empty value afterwards.
- `allocator`: allocator that created the input and output slices.
*/
shader_io_entry_destroy :: proc(io: ^Shader_Entry_Point_Io, allocator: runtime.Allocator) {
    if io == nil {
        return
    }
    if io.inputs != nil {
        delete(io.inputs, allocator)
    }
    if io.outputs != nil {
        delete(io.outputs, allocator)
    }
    io^ = {}
}

/*
Finds a reflected entry point by stage and name.

Inputs:

- `reflection`: module reflection to search.
- `stage`: required shader stage.
- `entry_point`: requested name; an empty name selects the first entry point
  matching `stage`.

Returns:

- A pointer into `reflection.entry_points`, or `nil` when no entry matches.
*/
shader_io_find_reflected_entry :: proc(
    reflection: ^shader.Reflect_Reflection,
    stage: Shader_Stage,
    entry_point: string,
) -> ^shader.Reflect_Entry_Point_Info {
    if reflection == nil {
        return nil
    }
    for &entry in reflection.entry_points {
        mapped, ok := shader_io_stage_from_ir(entry.stage)
        if !ok || mapped != stage {
            continue
        }
        if entry_point == "" || entry.name == entry_point {
            return &entry
        }
    }
    return nil
}
