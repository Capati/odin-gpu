package shader
import "core:fmt"
import "core:strings"

/*
Type mapping and layout primitives for the HLSL backend.

This file owns the parts of the backend that answer "what HLSL type and what
size does this WGSL type have": scalar kinds and their HLSL spellings, the
transposed matrix names HLSL needs, array declaration syntax, zero value
construction, image and sampler type names, and the small classifiers the
other HLSL files use to reject types they cannot emit.

WGSL and HLSL disagree on matrix dimensions. WGSL `matCxR` indexes columns
while HLSL indexes rows, so declarations are transposed (`mat3x2<f32>` becomes
`float3x2`) and the runtime value keeps the same memory. `matCx2` and every f16
matrix additionally need the decomposed block layout described in
`back_hlsl_ubo_block.odin`.
*/

/*
Classification of a value type for the HLSL emitter.

`hlsl_get_type_shape` only reports `.Scalar`, `.Vector` and `.Matrix`; `.Other`
is reserved for aggregates and never comes back with `ok == true`.
*/
Hlsl_Type_Shape_Kind :: enum u8 {
    // Single component value.
    Scalar,
    // 2-4 component vector.
    Vector,
    // Column-major matrix; HLSL declarations transpose its dimensions.
    Matrix,
    // Aggregate or otherwise non-numeric value.
    Other,
}

/*
Shape of a value type: what kind it is, its element scalar and its dimensions.

Note:

- `size` is only set for vectors and `columns`/`rows` only for matrices, so
  scalars report zero for all three.
*/
Hlsl_Type_Shape :: struct {
    // Scalar, vector or matrix classification.
    kind:    Hlsl_Type_Shape_Kind,
    // Element scalar kind; valid whenever the shape query succeeded.
    scalar:  Ir_Scalar_Kind,
    // Component count of a vector, 0 for scalars and matrices.
    size:    u8,
    // Column count of a matrix, 0 for every other kind.
    columns: u8,
    // Row count of a matrix, 0 for every other kind.
    rows:    u8,
}

/*
Classifies a value type as a scalar, vector or matrix.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to classify.

Returns:

- The shape and true for scalars, vectors and matrices; `{}` and false for
  aggregates, atomics, pointers and out-of-range handles.
*/
hlsl_get_type_shape :: proc(
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
) -> (
    shape: Hlsl_Type_Shape,
    ok: bool,
) {
    if int(ty) >= len(m.types) {
        return {}, false
    }
    // Only scalars, vectors and matrices have a shape; aggregates report
    // false so callers can reject them.
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Scalar_Type:
        return Hlsl_Type_Shape{kind = .Scalar, scalar = inner.kind}, true
    case Ir_Vector_Type:
        return Hlsl_Type_Shape{kind = .Vector, scalar = inner.scalar, size = inner.size}, true
    case Ir_Matrix_Type:
        return Hlsl_Type_Shape {
                kind    = .Matrix,
                scalar  = inner.scalar,
                columns = inner.columns,
                rows    = inner.rows,
            }, true
    }
    return {}, false
}

/*
Returns the element scalar kind of a scalar or vector type.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect.

Returns:

- The scalar kind and true for scalars and vectors. Matrix types report false
  because the shape query classifies them separately.
*/
hlsl_type_scalar_kind :: proc(
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    ok: bool,
) {
    // The shape query already rejects aggregates, so only matrices are left out.
    shape, shape_ok := hlsl_get_type_shape(m, ty)
    if !shape_ok || shape.kind == .Matrix {
        return .Bool, false
    }
    return shape.scalar, true
}

/*
Reports whether a scalar kind has an HLSL spelling at all.

Inputs:

- `kind`: scalar kind to test.

Returns:

- True for bool, i32, u32, f32, f16, i64, u64 and f64.

Note:

- This is independent of the shader model; `hlsl_scalar_kind_supported_for_target`
  applies the DXC and shader model limits on top.
*/
hlsl_scalar_kind_supported_hlsl :: proc(kind: Ir_Scalar_Kind) -> bool {
    #partial switch kind {
    // Every scalar kind the IR can produce has an HLSL spelling.
    case .Bool, .I32, .U32, .F32, .F16, .I64, .U64, .F64:
        return true
    }
    return false
}

/*
Returns the byte width of a scalar kind.

Inputs:

- `kind`: scalar kind to measure.

Returns:

- 4 for the 32-bit kinds and bool, 2 for f16, 8 for the 64-bit kinds.
*/
hlsl_scalar_kind_width :: proc(kind: Ir_Scalar_Kind) -> u32 {
    switch kind {
    // Bool is stored as a 32-bit word in HLSL constants and buffers.
    case .Bool, .I32, .U32, .F32:
        return 4
    case .F16:
        return 2
    case .I64, .U64, .F64:
        return 8
    }
    return 4
}

/*
Returns the alignment of a scalar kind in bytes.

Inputs:

- `kind`: scalar kind to measure.

Returns:

- The same value as `hlsl_scalar_kind_width`; every HLSL scalar is aligned to
  its own width in uniform and storage layouts.
*/
hlsl_scalar_kind_align :: proc(kind: Ir_Scalar_Kind) -> u32 {
    // Every HLSL scalar is aligned to its own width.
    return hlsl_scalar_kind_width(kind)
}

/*
Reports whether the selected compiler and shader model can express a scalar
kind.

Inputs:

- `e`: emitter holding the compile options.
- `kind`: scalar kind to test.

Returns:

- True when the target supports the kind.

Note:

- F16 needs DXC with shader model 6.2, 64-bit integers need DXC, and f64
  is available everywhere because the backend lowers it to `double` or to a pair
  of 32-bit words.
*/
hlsl_scalar_kind_supported_for_target :: proc(e: ^Hlsl_Emitter, kind: Ir_Scalar_Kind) -> bool {
    is_dxc := e.options.compiler != .Fxc && e.options.shader_model >= .V6_0
    // Native 16-bit and 64-bit types require DXC and a recent shader model.
    #partial switch kind {
    case .F16:
        return is_dxc && e.options.shader_model >= .V6_2
    case .I64, .U64:
        return is_dxc
    case .F64:
        return true
    }
    return true
}

/*
Returns the HLSL keyword for a scalar kind.

Inputs:

- `kind`: scalar kind to spell.

Returns:

- The HLSL type name, for example `float` for f32 or `half` for f16.
*/
hlsl_scalar_kind_type_name :: proc(kind: Ir_Scalar_Kind) -> string {
    // Names match the HLSL keywords used throughout the generated shader.
    switch kind {
    case .Bool:
        return "bool"
    case .I32:
        return "int"
    case .U32:
        return "uint"
    case .F32:
        return "float"
    case .F16:
        return "half"
    case .I64:
        return "int64_t"
    case .U64:
        return "uint64_t"
    case .F64:
        return "double"
    }
    return "unknown"
}

/*
Writes the HLSL type name of a scalar kind.

Inputs:

- `sb`: builder receiving the name.
- `kind`: scalar kind to spell.

Returns:

- False when the kind has no HLSL spelling; nothing is written in that case.
*/
hlsl_write_scalar_type :: proc(sb: ^strings.Builder, kind: Ir_Scalar_Kind) -> bool {
    if !hlsl_scalar_kind_supported_hlsl(kind) {
        return false
    }
    // The keyword is only written for a kind HLSL can spell.
    strings.write_string(sb, hlsl_scalar_kind_type_name(kind))
    return true
}

/*
Returns the WGSL spelling of a scalar kind for diagnostics.

Inputs:

- `kind`: scalar kind to name.

Returns:

- The WGSL type name (`i32`, `f16`, ...) used in error messages so that they
  match the source language instead of the generated HLSL.
*/
hlsl_scalar_kind_name_text :: proc(kind: Ir_Scalar_Kind) -> string {
    switch kind {
    // Diagnostics quote the WGSL spelling, not the HLSL keyword.
    case .Bool:
        return "bool"
    case .I32:
        return "i32"
    case .U32:
        return "u32"
    case .F32:
        return "f32"
    case .F16:
        return "f16"
    case .I64:
        return "i64"
    case .U64:
        return "u64"
    case .F64:
        return "f64"
    }
    return "unknown"
}

/*
Matrices that cannot be laid out as a plain HLSL `row_major` field:
f32 matCx2 matrices pad rows to 16 bytes in HLSL while WGSL columns are
8 bytes; f16 matrices pad HLSL rows to 16 bytes while WGSL columns are
4 or 8 bytes. These are emitted as explicit column vectors.
*/
hlsl_type_is_tight_matrix :: proc(
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
) -> (
    mat: Ir_Matrix_Type,
    ok: bool,
) {
    if int(ty) >= len(m.types) {
        return {}, false
    }
    inner, is_mat := ir_type_get(m, ty).inner.(Ir_Matrix_Type)
    if !is_mat {
        return {}, false
    }
    // f32 matCx2 columns are 8 bytes in WGSL, and every f16 shape packs
    // differently from HLSL's 16-byte row padding.
    return inner, (inner.rows == 2 && inner.scalar == .F32) || inner.scalar == .F16
}

/*
Reports whether a type is, or contains, an f16 value.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; arrays and structs are searched recursively.

Returns:

- True when any scalar, vector or matrix in the type has the f16 scalar kind.
*/
hlsl_type_contains_f16 :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    // A single f16 matrix, vector or scalar is enough to trigger the padded
    // uniform block representation.
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Scalar_Type:
        return inner.kind == .F16
    case Ir_Vector_Type:
        return inner.scalar == .F16
    case Ir_Matrix_Type:
        return inner.scalar == .F16
    case Ir_Array_Type:
        return hlsl_type_contains_f16(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_f16(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Canonical column stride and scalar width for a wrapped matrix.
*/
hlsl_tight_matrix_column_stride :: proc(mat: Ir_Matrix_Type) -> u32 {
    width := hlsl_scalar_kind_width(mat.scalar)
    // A two-row column aligns to two components, a taller one to four.
    col_align := (mat.rows == 2 ? u32(2) : u32(4)) * width
    return hlsl_round_up_glsl(u32(mat.rows) * width, col_align)
}

/*
Returns the number of columns of a tight matrix.

Inputs:

- `mat`: matrix type to measure.

Returns:

- Its column count as an int.
*/
hlsl_tight_matrix_column_count :: proc(mat: Ir_Matrix_Type) -> int {
    // The WGSL columns are the indexable dimension of the wrapped matrix.
    return int(mat.columns)
}

/*
Reports whether a type handle names a matrix.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to test.

Returns:

- True for matrix types, false for everything else including out-of-range
  handles.
*/
hlsl_type_is_matrix :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    // Only a direct matrix type counts; aggregates are classified elsewhere.
    _, is_mat := ir_type_get(m, ty).inner.(Ir_Matrix_Type)
    return is_mat
}

/*
Reports whether a type is, or contains, an atomic type.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; pointers, arrays and structs are searched
  recursively.

Returns:

- True when an atomic type is reached.
*/
hlsl_type_contains_atomic :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    // Pointers, arrays and struct members are searched so callers can reject
    // whole aggregates.
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Atomic_Type:
        return true
    case Ir_Pointer_Type:
        return hlsl_type_contains_atomic(m, inner.base)
    case Ir_Array_Type:
        return hlsl_type_contains_atomic(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_atomic(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether a type is, or contains, a runtime-sized array.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; arrays, structs and pointers are searched
  recursively.

Returns:

- True when an `array<T>` without a size is reached. Such values cannot be
  loaded or stored as a whole by the storage buffer helpers.
*/
hlsl_type_contains_runtime_array :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    // Only the outermost array needs checking before recursing into the
    // element type.
    case Ir_Array_Type:
        if _, is_dynamic := inner.size.(Ir_Array_Dynamic); is_dynamic {
            return true
        }
        return hlsl_type_contains_runtime_array(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_runtime_array(m, member.ty) {
                return true
            }
        }
    case Ir_Pointer_Type:
        return hlsl_type_contains_runtime_array(m, inner.base)
    }
    return false
}

/*
Reports whether a type is, or contains, an array of arrays.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; structs and pointers are searched recursively.

Returns:

- True when an array element is itself an array.
*/
hlsl_type_contains_nested_array :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    // Arrays of arrays need the extra dimension suffix in declarations.
    case Ir_Array_Type:
        if int(inner.base) < len(m.types) {
            if _, base_is_array := ir_type_get(m, inner.base).inner.(Ir_Array_Type);
               base_is_array {
                return true
            }
        }
        return hlsl_type_contains_nested_array(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_nested_array(m, member.ty) {
                return true
            }
        }
    case Ir_Pointer_Type:
        return hlsl_type_contains_nested_array(m, inner.base)
    }
    return false
}

/*
Finds the first scalar kind in a type that HLSL cannot spell at all.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; pointers, arrays and structs are searched
  recursively.

Returns:

- The offending scalar kind and true, or the zero kind and false.
*/
hlsl_type_contains_unsupported_scalar :: proc(
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    found: bool,
) {
    if int(ty) >= len(m.types) {
        return .Bool, false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    // Every composite type recurses into its element or member types.
    case Ir_Scalar_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.kind) {
            return inner.kind, true
        }
    case Ir_Vector_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            return inner.scalar, true
        }
    case Ir_Matrix_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            return inner.scalar, true
        }
    case Ir_Atomic_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            return inner.scalar, true
        }
    case Ir_Pointer_Type:
        return hlsl_type_contains_unsupported_scalar(m, inner.base)
    case Ir_Array_Type:
        return hlsl_type_contains_unsupported_scalar(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if k, ok := hlsl_type_contains_unsupported_scalar(m, member.ty); ok {
                return k, true
            }
        }
    }
    return .Bool, false
}

/*
Finds the first scalar kind in a type that the selected target cannot express.

Inputs:

- `e`: emitter holding the compile options.
- `ty`: type handle to inspect; pointers, arrays and structs are searched
  recursively.

Returns:

- The offending scalar kind and true, or the zero kind and false.
*/
hlsl_type_contains_target_unsupported_scalar :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    found: bool,
) {
    if int(ty) >= len(e.m.types) {
        return .Bool, false
    }
    // Mirrors hlsl_type_contains_unsupported_scalar but applies the
    // compiler and shader model limits of the current target.
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Scalar_Type:
        if !hlsl_scalar_kind_supported_for_target(e, inner.kind) {
            return inner.kind, true
        }
    case Ir_Vector_Type:
        if !hlsl_scalar_kind_supported_for_target(e, inner.scalar) {
            return inner.scalar, true
        }
    case Ir_Matrix_Type:
        if !hlsl_scalar_kind_supported_for_target(e, inner.scalar) {
            return inner.scalar, true
        }
    case Ir_Atomic_Type:
        if !hlsl_scalar_kind_supported_for_target(e, inner.scalar) {
            return inner.scalar, true
        }
    case Ir_Pointer_Type:
        return hlsl_type_contains_target_unsupported_scalar(e, inner.base)
    case Ir_Array_Type:
        return hlsl_type_contains_target_unsupported_scalar(e, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if k, ok := hlsl_type_contains_target_unsupported_scalar(e, member.ty); ok {
                return k, true
            }
        }
    }
    return .Bool, false
}

/*
Records that a type must be declared in the generated shader.

Inputs:

- `e`: emitter collecting the required types.
- `ty`: type handle reached from a used expression, local, argument or global.

Note:

- The type and everything it embeds are appended to `e.required_types`
  exactly once, which drives struct declaration and layout validation.
*/
hlsl_mark_type_required :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) {
    if int(ty) >= len(e.m.types) {
        return
    }
    // Each type is recorded once, which also stops the recursion on cycles.
    if e.marked_types[ty] {
        return
    }
    e.marked_types[ty] = true
    append(&e.required_types, ty)
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Pointer_Type:
        hlsl_mark_type_required(e, inner.base)
    case Ir_Array_Type:
        hlsl_mark_type_required(e, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            hlsl_mark_type_required(e, member.ty)
        }
    }
}

/*
Writes the HLSL vector type name for a scalar kind and component count.

Inputs:

- `sb`: builder receiving the name.
- `scalar`: element scalar kind.
- `size`: component count, 2 to 4.

Returns:

- False when the scalar kind has no HLSL spelling.
*/
hlsl_write_vector_type_name :: proc(
    sb: ^strings.Builder,
    scalar: Ir_Scalar_Kind,
    size: u8,
) -> bool {
    if !hlsl_scalar_kind_supported_hlsl(scalar) {
        return false
    }
    strings.write_string(sb, hlsl_scalar_kind_type_name(scalar))
    // The component count follows the scalar keyword.
    fmt.sbprintf(sb, "%d", size)
    return true
}

/*
WGSL and HLSL disagree on matrix indexing: WGSL m[i] is a column while HLSL
m[i] is a row. Like Naga/Tint, HLSL declarations transpose the dimensions
(WGSL matCxR becomes HLSL floatCxR) so the WGSL column becomes an HLSL row.
*/
hlsl_write_matrix_type_name :: proc(
    sb: ^strings.Builder,
    columns: u8,
    rows: u8,
    scalar: Ir_Scalar_Kind = .F32,
) -> bool {
    // The dimensions are already transposed by the caller, so the spelling is
    // simply the scalar name followed by CxR.
    if !hlsl_scalar_kind_supported_hlsl(scalar) {
        return false
    }
    fmt.sbprintf(sb, "%s%dx%d", hlsl_scalar_kind_type_name(scalar), columns, rows)
    return true
}

/*
Writes the HLSL type name of a value type, without a declared name.

Inputs:

- `e`: emitter holding the module and struct names.
- `sb`: builder receiving the name.
- `ty`: type handle to spell.

Returns:

- False for type kinds HLSL cannot name directly, such as arrays (they need a
  declarator) or out-of-range handles.
*/
hlsl_write_value_type_name :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    // Arrays are declared by the caller because HLSL puts the dimensions after
    // the name; pointers use their pointee type.
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Scalar_Type:
        return hlsl_write_scalar_type(sb, inner.kind)
    case Ir_Vector_Type:
        return hlsl_write_vector_type_name(sb, inner.scalar, inner.size)
    case Ir_Matrix_Type:
        return hlsl_write_matrix_type_name(sb, inner.columns, inner.rows, inner.scalar)
    case Ir_Struct_Type:
        hlsl_ensure_struct_names(e, ty)
        name, ok := e.struct_names[ty]
        if !ok {
            return false
        }
        strings.write_string(sb, name)
        return true
    case Ir_Pointer_Type:
        return hlsl_write_value_type_name(e, sb, inner.base)
    case Ir_Atomic_Type:
        return hlsl_write_scalar_type(sb, inner.scalar)
    }
    return false
}

/*
Writes the `[count]` suffix of a fixed-size array type.

Inputs:

- `e`: emitter holding the module.
- `sb`: builder receiving the suffix.
- `ty`: type handle expected to be an array.

Returns:

- False when `ty` is not an array or its size is runtime sized; an unsupported
  feature diagnostic is emitted in that case.
*/
hlsl_write_array_size_suffix :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
) -> bool {
    arr, is_arr := ir_type_get(e.m, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return false
    }
    _ = arr
    // The element type is written by the caller; only the extent is emitted.
    count, count_ok := hlsl_array_count(e.m, ty)
    if !count_ok {
        hlsl_emit_unsupported(
            e,
            ir_type_get(e.m, ty).span,
            "HLSL does not support runtime-sized arrays here",
        )
        return false
    }
    fmt.sbprintf(sb, "[%d]", count)
    return true
}

/*
Returns the typedef name used to declare and return an array type.

Inputs:

- `ty`: array type handle.

Returns:

- The name `oda_arr_<handle>`, unique per array type.
*/
hlsl_array_typedef_name :: proc(ty: Ir_Type_Handle) -> string {
    // The type handle keeps the typedef unique per array type.
    return fmt.aprintf("oda_arr_%d", u32(ty), allocator = context.temp_allocator)
}

/*
Returns the zero-constructor helper name of a type.

Inputs:

- `ty`: type handle.

Returns:

- The name `oda_zero_<handle>`.
*/
hlsl_zero_ctor_name :: proc(ty: Ir_Type_Handle) -> string {
    // One zero constructor per type handle.
    return fmt.aprintf("oda_zero_%d", u32(ty), allocator = context.temp_allocator)
}

/*
Returns the composition helper name used to rebuild a struct or array value.

Inputs:

- `ty`: type handle.

Returns:

- The name `oda_ctor_<handle>`.
*/
hlsl_compose_ctor_name :: proc(ty: Ir_Type_Handle) -> string {
    // One composition helper per type handle.
    return fmt.aprintf("oda_ctor_%d", u32(ty), allocator = context.temp_allocator)
}

/*
Strips array nesting and returns the element type of an array type.

Inputs:

- `e`: emitter holding the module.
- `ty`: type handle to unwrap.

Returns:

- The innermost non-array type and true, or the handle reached when the nesting
  exceeds the safety limit and false.
*/
hlsl_array_base_type :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
) -> (
    base: Ir_Type_Handle,
    ok: bool,
) {
    cur := ty
    for _ in 0 ..< 64 {
        if int(cur) >= len(e.m.types) {
            return cur, false
        }
        // The first non-array type is the element type HLSL declares.
        arr, is_arr := ir_type_get(e.m, cur).inner.(Ir_Array_Type)
        if !is_arr {
            return cur, true
        }
        cur = arr.base
    }
    return cur, false
}

/*
Writes the dimension suffixes of a (possibly nested) array type.

Inputs:

- `e`: emitter holding the module.
- `sb`: builder receiving the suffixes.
- `ty`: array type handle.

Returns:

- False when `ty` is not an array or its size is runtime sized.
*/
hlsl_write_array_dims :: proc(e: ^Hlsl_Emitter, sb: ^strings.Builder, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    arr, is_arr := ir_type_get(e.m, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return false
    }
    count, ok := hlsl_array_count(e.m, ty)
    if !ok {
        hlsl_emit_unsupported(
            e,
            ir_type_get(e.m, ty).span,
            "HLSL does not support runtime-sized arrays here",
        )
        return false
    }
    fmt.sbprintf(sb, "[%d]", count)
    // Nested arrays append the inner dimensions after the outer extent, which
    // is the order HLSL declarators use.
    if int(arr.base) < len(e.m.types) {
        if _, nested := ir_type_get(e.m, arr.base).inner.(Ir_Array_Type); nested {
            return hlsl_write_array_dims(e, sb, arr.base)
        }
    }
    return true
}

/*
Writes a declaration of a named value, for example `float foo[4]` or `S foo`.

Inputs:

- `e`: emitter holding the module.
- `sb`: builder receiving the declaration.
- `ty`: declared type.
- `name`: declared name; may be empty when only the type is needed.

Returns:

- False when the type cannot be declared in HLSL; an unsupported feature
  diagnostic is emitted.
*/
hlsl_write_type_decl :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
    name: string,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    inner := ir_type_get(e.m, ty).inner
    // HLSL puts array dimensions after the declarator name, so arrays are
    // written as `<element> <name>[N]`.
    if _, is_arr := inner.(Ir_Array_Type); is_arr {
        base_ty, base_ok := hlsl_array_base_type(e, ty)
        if !base_ok || !hlsl_write_value_type_name(e, sb, base_ty) {
            hlsl_emit_unsupported(e, ir_type_get(e.m, ty).span, "unsupported HLSL type")
            return false
        }
        strings.write_byte(sb, ' ')
        strings.write_string(sb, name)
        return hlsl_write_array_dims(e, sb, ty)
    }
    if !hlsl_write_value_type_name(e, sb, ty) {
        hlsl_emit_unsupported(e, ir_type_get(e.m, ty).span, "unsupported HLSL type")
        return false
    }
    if len(name) > 0 {
        strings.write_byte(sb, ' ')
        strings.write_string(sb, name)
    }
    return true
}

/*
Writes a return type. HLSL arrays cannot be returned directly; they need a
typedef emitted by the preamble (`typedef base oda_arr_N[count]`).
*/
hlsl_write_return_type :: proc(e: ^Hlsl_Emitter, sb: ^strings.Builder, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    inner := ir_type_get(e.m, ty).inner
    // HLSL has no array return types, so arrays are returned through the
    // typedef emitted for them in the preamble.
    if _, is_arr := inner.(Ir_Array_Type); is_arr {
        strings.write_string(sb, hlsl_array_typedef_name(ty))
        return true
    }
    if !hlsl_write_value_type_name(e, sb, ty) {
        hlsl_emit_unsupported(e, ir_type_get(e.m, ty).span, "unsupported HLSL return type")
        return false
    }
    return true
}

/*
Writes the zero literal of a scalar kind.

Inputs:

- `sb`: builder receiving the literal.
- `kind`: scalar kind to zero.

Note:

- The literals carry the HLSL suffix that matches the type (`0u`, `0.0h`,
  `0ULL`, ...) so the generated code compiles without implicit conversions.
*/
hlsl_write_zero_scalar :: proc(sb: ^strings.Builder, kind: Ir_Scalar_Kind) {
    switch kind {
    // Each literal matches the HLSL keyword of the scalar kind.
    case .Bool:
        strings.write_string(sb, "false")
    case .I32:
        strings.write_string(sb, "0")
    case .U32:
        strings.write_string(sb, "0u")
    case .F32:
        strings.write_string(sb, "0.0")
    case .F16:
        strings.write_string(sb, "0.0h")
    case .I64:
        strings.write_string(sb, "0LL")
    case .U64:
        strings.write_string(sb, "0ULL")
    case .F64:
        strings.write_string(sb, "0.0L")
    }
}

/*
HLSL numeric constructors reject a single scalar splat (`float4(0.0)`), so
splats are emitted with repeated components or a scalar swizzle.
*/
hlsl_write_repeated_vector :: proc(
    sb: ^strings.Builder,
    scalar: Ir_Scalar_Kind,
    size: u8,
    value_text: string,
) {
    if !hlsl_write_vector_type_name(sb, scalar, size) {
        return
    }
    strings.write_byte(sb, '(')
    // HLSL rejects a single-value splat such as `float4(0.0)`, so the value is
    // repeated once per component.
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        strings.write_string(sb, value_text)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a zero-initialised vector constructor.

Inputs:

- `sb`: builder receiving the expression.
- `scalar`: element scalar kind.
- `size`: component count.
*/
hlsl_write_zero_vector :: proc(sb: ^strings.Builder, scalar: Ir_Scalar_Kind, size: u8) {
    if !hlsl_write_vector_type_name(sb, scalar, size) {
        return
    }
    strings.write_byte(sb, '(')
    // One zero literal per component, matching the scalar kind.
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        hlsl_write_zero_scalar(sb, scalar)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a zero-initialised matrix constructor in the transposed HLSL shape.

Inputs:

- `sb`: builder receiving the expression.
- `columns`: WGSL column count, which is the HLSL row count.
- `rows`: WGSL row count, which is the HLSL column count.
- `scalar`: element scalar kind.
*/
hlsl_write_zero_matrix :: proc(
    sb: ^strings.Builder,
    columns, rows: u8,
    scalar: Ir_Scalar_Kind = .F32,
) {
    if !hlsl_write_matrix_type_name(sb, columns, rows, scalar) {
        return
    }
    strings.write_byte(sb, '(')
    zero_text := "0.0"
    #partial switch scalar {
    case .F16:
        zero_text = "0.0h"
    case .F64:
        zero_text = "0.0L"
    }
    // Each of the WGSL columns becomes one zero vector row.
    for r in 0 ..< int(columns) {
        if r > 0 {
            strings.write_string(sb, ", ")
        }
        if !hlsl_write_vector_type_name(sb, scalar, rows) {
            return
        }
        strings.write_byte(sb, '(')
        for c in 0 ..< int(rows) {
            if c > 0 {
                strings.write_string(sb, ", ")
            }
            strings.write_string(sb, zero_text)
        }
        strings.write_byte(sb, ')')
    }
    strings.write_byte(sb, ')')
}

/*
Writes a zero value of any type HLSL can express.

Inputs:

- `e`: emitter holding the module.
- `sb`: builder receiving the expression.
- `ty`: type to zero-initialise.

Returns:

- False when the type cannot be zero-initialised (runtime-sized arrays) or has
  no HLSL spelling; an unsupported feature diagnostic is emitted.
*/
hlsl_write_zero_value :: proc(e: ^Hlsl_Emitter, sb: ^strings.Builder, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    // Scalars, vectors and matrices are written inline; aggregates use the
    // generated zero-constructor helpers.
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.kind) {
            hlsl_emit_unsupported(
                e,
                t.span,
                "HLSL does not support scalar type '%s'",
                hlsl_scalar_kind_name_text(inner.kind),
            )
            return false
        }
        hlsl_write_zero_scalar(sb, inner.kind)
        return true
    case Ir_Vector_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            hlsl_emit_unsupported(
                e,
                t.span,
                "HLSL does not support vector scalar type '%s'",
                hlsl_scalar_kind_name_text(inner.scalar),
            )
            return false
        }
        hlsl_write_zero_vector(sb, inner.scalar, inner.size)
        return true
    case Ir_Matrix_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            hlsl_emit_unsupported(e, t.span, "HLSL does not support this matrix element type")
            return false
        }
        hlsl_write_zero_matrix(sb, inner.columns, inner.rows, inner.scalar)
        return true
    case Ir_Array_Type:
        if _, ok := hlsl_array_count(e.m, ty); !ok {
            hlsl_emit_unsupported(e, t.span, "HLSL does not support runtime-sized array values")
            return false
        }
        strings.write_string(sb, hlsl_zero_ctor_name(ty))
        strings.write_string(sb, "()")
        return true
    case Ir_Struct_Type:
        strings.write_string(sb, hlsl_zero_ctor_name(ty))
        strings.write_string(sb, "()")
        return true
    case Ir_Atomic_Type:
        if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
            hlsl_emit_unsupported(
                e,
                t.span,
                "HLSL does not support atomic scalar type '%s'",
                hlsl_scalar_kind_name_text(inner.scalar),
            )
            return false
        }
        hlsl_write_zero_scalar(sb, inner.scalar)
        return true
    }
    hlsl_emit_unsupported(e, t.span, "value of this type cannot be zero-initialized in HLSL")
    return false
}

/*
Writes the HLSL resource type of an image, for example `Texture2D<float4>` or
`RWTexture2D<uint>`.

Inputs:

- `e`: emitter holding the module.
- `sb`: builder receiving the type name.
- `image`: image type to spell.
- `span`: source span used for diagnostics.

Returns:

- False for unsupported dimensions, storage formats and element types, and for
  external textures, which are expanded by the external texture emitter instead.
*/
hlsl_write_image_type :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    image: Ir_Image_Type,
    span: Diag_Span,
) -> bool {
    // Storage images that are not read-only become unordered-access resources.
    access := image.class == .Storage && image.access != .Read ? "RW" : ""
    dim := ""
    #partial switch image.dimension {
    case .D1:
        dim = "1D"
    case .D2:
        dim = "2D"
    case .D2_Array:
        dim = "2DArray"
    case .D3:
        dim = "3D"
    case .Cube:
        dim = "Cube"
    case .Cube_Array:
        dim = "CubeArray"
    case .D2_Multisampled:
        dim = "2DMS"
    }
    if len(dim) == 0 {
        hlsl_emit_unsupported(e, span, "unsupported HLSL image dimension")
        return false
    }
    // The element type comes from the sampled scalar kind, the depth class or
    // the storage format.
    element := "float4"
    #partial switch image.class {
    case .Sampled:
        #partial switch image.scalar {
        case .I32:
            element = "int4"
        case .U32:
            element = "uint4"
        case .F32:
            element = "float4"
        case:
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL does not support texture element type '%s'",
                hlsl_scalar_kind_name_text(image.scalar),
            )
            return false
        }
    case .Depth:
        element = "float"
    case .Storage:
        element = hlsl_storage_texture_element_type(image.format)
        if len(element) == 0 {
            hlsl_emit_unsupported(e, span, "HLSL does not support this storage texture format")
            return false
        }
    case .External:
        hlsl_emit_unsupported(e, span, "HLSL does not support external textures")
        return false
    }
    if image.dimension == .D2_Multisampled {
        if image.class == .Storage {
            hlsl_emit_unsupported(e, span, "HLSL does not support multisampled storage textures")
            return false
        }
        fmt.sbprintf(sb, "%sTexture%s<%s>", access, dim, element)
        return true
    }
    fmt.sbprintf(sb, "%sTexture%s<%s>", access, dim, element)
    return true
}

/*
Returns the HLSL texel type of a storage texture format.

Inputs:

- `format`: texel format of the storage texture.

Returns:

- The matching HLSL scalar or vector type, or an empty string when HLSL cannot
  declare a resource with that format.
*/
hlsl_storage_texture_element_type :: proc(format: Ir_Texel_Format) -> string {
    #partial switch format {
    // Formats are grouped by channel count and element type.
    case .R32_Float, .R16_Float, .R8_Unorm, .R8_Snorm:
        return "float"
    case .R32_Uint, .R16_Uint, .R8_Uint:
        return "uint"
    case .R32_Sint, .R16_Sint, .R8_Sint:
        return "int"
    case .Rg32_Float, .Rg16_Float, .Rg8_Unorm, .Rg8_Snorm:
        return "float2"
    case .Rg32_Uint, .Rg16_Uint, .Rg8_Uint:
        return "uint2"
    case .Rg32_Sint, .Rg16_Sint, .Rg8_Sint:
        return "int2"
    case .Rgba32_Float,
         .Rgba16_Float,
         .Rgba8_Unorm,
         .Rgba8_Snorm,
         .Bgra8_Unorm,
         .Rgb10a2_Unorm,
         .Rg11b10_Ufloat:
        return "float4"
    case .Rgba32_Uint, .Rgba16_Uint, .Rgba8_Uint, .Rgb10a2_Uint:
        return "uint4"
    case .Rgba32_Sint, .Rgba16_Sint, .Rgba8_Sint:
        return "int4"
    }
    return ""
}

/*
Returns the component count of a storage texture format.

Inputs:

- `format`: texel format of the storage texture.

Returns:

- 1 or 2 for single and dual channel formats and 4 for every other format,
  including the packed formats.
*/
hlsl_storage_texture_component_count :: proc(format: Ir_Texel_Format) -> int {
    #partial switch format {
    // Only single and dual channel formats differ from the default of four.
    case .R32_Float,
         .R16_Float,
         .R8_Unorm,
         .R8_Snorm,
         .R32_Uint,
         .R16_Uint,
         .R8_Uint,
         .R32_Sint,
         .R16_Sint,
         .R8_Sint:
        return 1
    case .Rg32_Float,
         .Rg16_Float,
         .Rg8_Unorm,
         .Rg8_Snorm,
         .Rg32_Uint,
         .Rg16_Uint,
         .Rg8_Uint,
         .Rg32_Sint,
         .Rg16_Sint,
         .Rg8_Sint:
        return 2
    }
    return 4
}

/*
Returns the HLSL sampler type for a sampler comparison state.

Inputs:

- `comparison`: true for a WGSL `sampler_comparison`.

Returns:

- `SamplerComparisonState` or `SamplerState`.
*/
hlsl_write_sampler_state_type :: proc(comparison: bool) -> string {
    // Comparison samplers are sampled through the comparison state object.
    return comparison ? "SamplerComparisonState" : "SamplerState"
}

/*
Reports whether a type must be passed between stages without interpolation.

Inputs:

- `e`: emitter holding the module.
- `ty`: type handle to classify.

Returns:

- True for i32, u32 and bool scalars and vectors, which HLSL requires to be
  qualified with `nointerpolation`.
*/
hlsl_is_flat_io_type :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) -> bool {
    shape, ok := hlsl_get_type_shape(e.m, ty)
    if !ok {
        return false
    }
    // Integer and bool values have no interpolation.
    return shape.scalar == .I32 || shape.scalar == .U32 || shape.scalar == .Bool
}
