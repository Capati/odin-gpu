package shader
import "core:fmt"
import "core:strings"

/*
IR type classification and GLSL ES 3.00 type spelling.

GLSL ES 3.00 only has `bool`/`int`/`uint`/`float` scalars, `vecN`/`ivecN`/
`uvecN`/`bvecN` vectors, `matCxR` float matrices and fixed-size arrays of
those. This file answers "what is this IR type?" (shape queries, feature
guards such as `glsl_type_contains_atomic`) and writes the corresponding GLSL
spelling, zero value and sampler type. Anything the target cannot express is
reported with `glsl_emit_unsupported` instead of emitting an invalid type
name.
*/

/*
Coarse classification of an IR type used by the expression emitter to pick
between scalar, component-wise vector and matrix code paths.
*/
Glsl_Type_Shape_Kind :: enum u8 {
    Scalar,
    Vector,
    Matrix,
    Other,
}

/*
Shape of a scalar, vector or matrix IR type.
*/
Glsl_Type_Shape :: struct {
    kind:    Glsl_Type_Shape_Kind,
    scalar:  Ir_Scalar_Kind,
    size:    u8,
    columns: u8,
    rows:    u8,
}

/*
Classifies a type handle as scalar, vector or matrix.

Inputs:

- `m`: module.
- `ty`: type handle.

Returns:

- The shape and whether the type is one of the three kinds; arrays, structs,
  pointers and invalid handles yield `ok == false`.
*/
glsl_get_type_shape :: proc(
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
) -> (
    shape: Glsl_Type_Shape,
    ok: bool,
) {
    // Out-of-range handles are treated as "not this kind".
    if int(ty) >= len(m.types) {
        return {}, false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Scalar_Type:
        return Glsl_Type_Shape{kind = .Scalar, scalar = inner.kind}, true
    case Ir_Vector_Type:
        return Glsl_Type_Shape{kind = .Vector, scalar = inner.scalar, size = inner.size}, true
    case Ir_Matrix_Type:
        return Glsl_Type_Shape {
                kind    = .Matrix,
                scalar  = inner.scalar,
                columns = inner.columns,
                rows    = inner.rows,
            }, true
    }
    return {}, false
}

/*
Returns the scalar element kind of a scalar or vector type.

Inputs:

- `m`: module.
- `ty`: type handle.

Returns:

- The element kind, or `ok == false` for matrices, aggregates and invalid
  handles.
*/
glsl_type_scalar_kind :: proc(
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    ok: bool,
) {
    // Matrices have an element kind but are not scalar-or-vector values.
    shape, shape_ok := glsl_get_type_shape(m, ty)
    if !shape_ok || shape.kind == .Matrix {
        return .Bool, false
    }
    return shape.scalar, true
}

/*
Reports whether GLSL ES 3.00 can spell this scalar kind.

Inputs:

- `kind`: scalar kind.

Returns:

- True for `bool`, `i32`, `u32` and `f32` only.
*/
glsl_scalar_kind_supported_glsl :: proc(kind: Ir_Scalar_Kind) -> bool {
    // GLSL ES 3.00 has no f16 and no 64-bit scalars.
    return kind == .Bool || kind == .I32 || kind == .U32 || kind == .F32
}

/*
Returns the IR spelling of a scalar kind for diagnostics.

Inputs:

- `kind`: scalar kind.

Returns:

- `"bool"`, `"i32"`, ... or `"unknown"` for out-of-range values.
*/
glsl_scalar_kind_name_text :: proc(kind: Ir_Scalar_Kind) -> string {
    // Map every IR scalar kind to its IR spelling.
    switch kind {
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
Recognises the 2-row matrix case that std140 pads differently.

Inputs:

- `m`: module.
- `ty`: type handle.

Returns:

- The `Ir_Matrix_Type` and whether it has exactly 2 rows. std140 gives every
  matrix column a 16-byte stride, so a `mat2x2` in a uniform block occupies 32
  bytes instead of the tightly packed 16 the IR layout may assume; the emitter
  rewrites such loads into component extraction.
*/
glsl_type_is_tight_matrix :: proc(
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
) -> (
    mat: Ir_Matrix_Type,
    ok: bool,
) {
    if int(ty) >= len(m.types) {
        return {}, false
    }
    // Only matrix types are interesting here.
    inner, is_mat := ir_type_get(m, ty).inner.(Ir_Matrix_Type)
    if !is_mat {
        return {}, false
    }
    // Two rows is the std140 padding special case.
    return inner, inner.rows == 2
}

/*
Reports whether a type contains an atomic anywhere below it.

Inputs:

- `m`: module.
- `ty`: type handle.

Returns:

- True when the type is, or transitively contains, an `Ir_Atomic_Type` (through
  pointers, arrays or struct members). GLSL ES 3.00 has no atomics, so such
  types must be rejected by the validator.
*/
glsl_type_contains_atomic :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    // Atomics themselves, then everything that can contain one.
    case Ir_Atomic_Type:
        return true
    case Ir_Pointer_Type:
        // Pointers are transparent: look at the pointee type.
        return glsl_type_contains_atomic(m, inner.base)
    case Ir_Array_Type:
        // Arrays are transparent too: look at the element type.
        return glsl_type_contains_atomic(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if glsl_type_contains_atomic(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether a type contains a runtime-sized (dynamic) array.

Inputs:

- `m`: module.
- `ty`: type handle.

Returns:

- True for a dynamic array or for any aggregate that contains one.

Note:

- GLSL ES 3.00 has no unsized arrays, so the validator rejects these.
*/
glsl_type_contains_runtime_array :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    // Only a dynamic array fails; fixed-size arrays defer to their element.
    case Ir_Array_Type:
        if _, is_dynamic := inner.size.(Ir_Array_Dynamic); is_dynamic {
            return true
        }
        return glsl_type_contains_runtime_array(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if glsl_type_contains_runtime_array(m, member.ty) {
                return true
            }
        }
    case Ir_Pointer_Type:
        return glsl_type_contains_runtime_array(m, inner.base)
    }
    return false
}

/*
Reports whether a type contains an array of arrays.

Inputs:

- `m`: module.
- `ty`: type handle.

Returns:

- True when an array element is itself an array, or when an aggregate contains
  such an array. GLSL ES 3.00 forbids arrays of arrays.
*/
glsl_type_contains_nested_array :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Array_Type:
        if int(inner.base) < len(m.types) {
            if _, base_is_array := ir_type_get(m, inner.base).inner.(Ir_Array_Type);
               base_is_array {
                return true
            }
        }
        // The element is not an array itself: keep descending.
        return glsl_type_contains_nested_array(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if glsl_type_contains_nested_array(m, member.ty) {
                return true
            }
        }
    case Ir_Pointer_Type:
        return glsl_type_contains_nested_array(m, inner.base)
    }
    return false
}

/*
Finds the first scalar kind a type uses that GLSL ES 3.00 cannot express.

Inputs:

- `m`: module.
- `ty`: type handle.

Returns:

- The offending scalar kind and `found == true`, or `found == false` when
  every scalar reachable through the type is supported.
*/
glsl_type_contains_unsupported_scalar :: proc(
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
    // Check the scalar of every composite kind.
    case Ir_Scalar_Type:
        if !glsl_scalar_kind_supported_glsl(inner.kind) {
            return inner.kind, true
        }
    case Ir_Vector_Type:
        if !glsl_scalar_kind_supported_glsl(inner.scalar) {
            return inner.scalar, true
        }
    case Ir_Matrix_Type:
        if !glsl_scalar_kind_supported_glsl(inner.scalar) {
            return inner.scalar, true
        }
    case Ir_Atomic_Type:
        if !glsl_scalar_kind_supported_glsl(inner.scalar) {
            return inner.scalar, true
        }
    case Ir_Pointer_Type:
        return glsl_type_contains_unsupported_scalar(m, inner.base)
    case Ir_Array_Type:
        return glsl_type_contains_unsupported_scalar(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if k, ok := glsl_type_contains_unsupported_scalar(m, member.ty); ok {
                return k, true
            }
        }
    }
    return .Bool, false
}

/*
Marks a type (and everything it depends on) as needing a declaration.

Inputs:

- `e`: emitter.
- `ty`: type handle.

Note:

- Struct type names are only emitted for marked types, see
  `glsl_emit_struct_declarations`. Idempotent.
*/
glsl_mark_type_required :: proc(e: ^Glsl_Emitter, ty: Ir_Type_Handle) {
    if int(ty) >= len(e.m.types) {
        return
    }
    if e.marked_types[ty] {
        return
    }
    // Record first so the recursion terminates on recursive types.
    e.marked_types[ty] = true
    // Remember the discovery order for declaration emission.
    append(&e.required_types, ty)
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Pointer_Type:
        glsl_mark_type_required(e, inner.base)
    case Ir_Array_Type:
        glsl_mark_type_required(e, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            glsl_mark_type_required(e, member.ty)
        }
    }
}

/*
Writes the GLSL keyword of a scalar type.

Inputs:

- `sb`: destination builder.
- `kind`: scalar kind.

Returns:

- True when written; false for kinds GLSL ES 3.00 does not have (`f16`, `i64`,
  `u64`, `f64`), leaving `sb` untouched.
*/
glsl_write_scalar_type :: proc(sb: ^strings.Builder, kind: Ir_Scalar_Kind) -> bool {
    // GLSL ES 3.00 keyword per supported IR scalar kind.
    switch kind {
    case .Bool:
        strings.write_string(sb, "bool")
        return true
    case .I32:
        strings.write_string(sb, "int")
        return true
    case .U32:
        strings.write_string(sb, "uint")
        return true
    case .F32:
        strings.write_string(sb, "float")
        return true
    case .F16, .I64, .U64, .F64:
        return false
    }
    return false
}

/*
Writes the GLSL type name of a value type.

Inputs:

- `e`: emitter (for struct type names)
- `sb`: destination builder.
- `ty`: type handle.

Returns:

- True when a name was written. Pointers are transparent (their base type is
  written); scalars, vectors, matrices and named structs are spelled as
  `float`, `vec3`, `mat4x2`, `u_struct_S`, ...; anything else (arrays,
  textures, atomics) returns false.
*/
glsl_write_value_type_name :: proc(
    e: ^Glsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Scalar_Type:
        return glsl_write_scalar_type(sb, inner.kind)
    // Vectors use a kind prefix plus the component count.
    case Ir_Vector_Type:
        if !glsl_scalar_kind_supported_glsl(inner.scalar) {
            return false
        }
        // Prefix per scalar kind: bvec/ivec/uvec/vec.
        switch inner.scalar {
        case .Bool:
            strings.write_string(sb, "bvec")
        case .I32:
            strings.write_string(sb, "ivec")
        case .U32:
            strings.write_string(sb, "uvec")
        case .F32:
            strings.write_string(sb, "vec")
        case .F16, .I64, .U64, .F64:
            return false
        }
        fmt.sbprintf(sb, "%d", inner.size)
        return true
    // Matrices are always float and written as mat<cols>x<rows>.
    case Ir_Matrix_Type:
        if inner.scalar != .F32 {
            return false
        }
        fmt.sbprintf(sb, "mat%dx%d", inner.columns, inner.rows)
        return true
    case Ir_Struct_Type:
        // Struct names come from the emitter's module name table.
        glsl_ensure_struct_names(e, ty)
        name, ok := e.struct_names[ty]
        if !ok {
            return false
        }
        strings.write_string(sb, name)
        return true
    case Ir_Pointer_Type:
        return glsl_write_value_type_name(e, sb, inner.base)
    }
    return false
}

/*
Appends the `[N]` suffix of a fixed-size array type.

Inputs:

- `e`: emitter.
- `sb`: destination builder.
- `ty`: type handle.

Returns:

- True when the suffix was written. Runtime-sized arrays are reported as
  unsupported (`glsl-unsupported`) and yield false.
*/
glsl_write_array_size_suffix :: proc(
    e: ^Glsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
) -> bool {
    arr, is_arr := ir_type_get(e.m, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return false
    }
    _ = arr
    // GLSL needs a compile-time size.
    count, count_ok := glsl_array_count(e.m, ty)
    if !count_ok {
        glsl_emit_unsupported(
            e,
            ir_type_get(e.m, ty).span,
            "GLSL ES 3.00 does not support runtime-sized arrays",
        )
        return false
    }
    // Appends the constant size.
    fmt.sbprintf(sb, "[%d]", count)
    return true
}

/*
Writes a declaration type and name, e.g. `float foo[4]` or `S foo`.
*/
glsl_write_type_decl :: proc(
    e: ^Glsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
    name: string,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    inner := ir_type_get(e.m, ty).inner
    // Arrays put the size after the declarator: `float foo[4]`.
    if arr, is_arr := inner.(Ir_Array_Type); is_arr {
        if int(arr.base) < len(e.m.types) {
            // GLSL ES 3.00 has no arrays of arrays.
            if _, nested := ir_type_get(e.m, arr.base).inner.(Ir_Array_Type); nested {
                glsl_emit_unsupported(
                    e,
                    ir_type_get(e.m, ty).span,
                    "GLSL ES 3.00 does not support arrays of arrays",
                )
                return false
            }
        }
        if !glsl_write_value_type_name(e, sb, arr.base) {
            glsl_emit_unsupported(e, ir_type_get(e.m, ty).span, "unsupported GLSL ES 3.00 type")
            return false
        }
        strings.write_byte(sb, ' ')
        strings.write_string(sb, name)
        return glsl_write_array_size_suffix(e, sb, ty)
    }
    if !glsl_write_value_type_name(e, sb, ty) {
        glsl_emit_unsupported(e, ir_type_get(e.m, ty).span, "unsupported GLSL ES 3.00 type")
        return false
    }
    if len(name) > 0 {
        strings.write_byte(sb, ' ')
        strings.write_string(sb, name)
    }
    return true
}

/*
Writes a return type. GLSL places array bounds after the element type for
array return types: `float[4] fn(...)`.
*/
glsl_write_return_type :: proc(e: ^Glsl_Emitter, sb: ^strings.Builder, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    inner := ir_type_get(e.m, ty).inner
    // Array returns carry the size on the type: `float[4] fn(...)`.
    if arr, is_arr := inner.(Ir_Array_Type); is_arr {
        if !glsl_write_value_type_name(e, sb, arr.base) {
            glsl_emit_unsupported(
                e,
                ir_type_get(e.m, ty).span,
                "unsupported GLSL ES 3.00 return type",
            )
            return false
        }
        return glsl_write_array_size_suffix(e, sb, ty)
    }
    if !glsl_write_value_type_name(e, sb, ty) {
        glsl_emit_unsupported(e, ir_type_get(e.m, ty).span, "unsupported GLSL ES 3.00 return type")
        return false
    }
    return true
}

/*
Writes the GLSL literal for the zero value of a scalar kind.

Inputs:

- `sb`: destination builder.
- `kind`: scalar kind.

Note:

- Callers must have rejected unsupported kinds already; the 64-bit/f16 arms
  only keep the switch exhaustive and write a plain `0`.
*/
glsl_write_zero_scalar :: proc(sb: ^strings.Builder, kind: Ir_Scalar_Kind) {
    // Literal forms that keep the GLSL type: `0u` is uint, `0.0` is float.
    switch kind {
    case .Bool:
        strings.write_string(sb, "false")
    case .I32:
        strings.write_string(sb, "0")
    case .U32:
        strings.write_string(sb, "0u")
    case .F32:
        strings.write_string(sb, "0.0")
    case .F16, .I64, .U64, .F64:
        strings.write_string(sb, "0")
    }
}

/*
Writes a GLSL expression evaluating to the zero value of a type.

Inputs:

- `e`: emitter (diagnostic sink)
- `sb`: destination builder.
- `ty`: type handle.

Returns:

- True when the expression was written. Scalars become literals,
  vectors/matrices a constructor such as `vec3(0.0)`, arrays and structs an
  element-wise constructor.

Note:

- Used wherever GLSL has no universal zero initializer (local declarations,
  out-parameters, struct members); unsupported types yield a diagnostic.
*/
glsl_write_zero_value :: proc(e: ^Glsl_Emitter, sb: ^strings.Builder, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    // Scalar, vector, matrix, array and struct zero values.
    case Ir_Scalar_Type:
        if !glsl_scalar_kind_supported_glsl(inner.kind) {
            glsl_emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 does not support scalar type '%s'",
                glsl_scalar_kind_name_text(inner.kind),
            )
            return false
        }
        glsl_write_zero_scalar(sb, inner.kind)
        return true
    case Ir_Vector_Type:
        if !glsl_scalar_kind_supported_glsl(inner.scalar) {
            glsl_emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 does not support vector scalar type '%s'",
                glsl_scalar_kind_name_text(inner.scalar),
            )
            return false
        }
        if !glsl_write_value_type_name(e, sb, ty) {
            return false
        }
        strings.write_byte(sb, '(')
        glsl_write_zero_scalar(sb, inner.scalar)
        strings.write_byte(sb, ')')
        return true
    case Ir_Matrix_Type:
        if inner.scalar != .F32 {
            glsl_emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 does not support this matrix element type",
            )
            return false
        }
        if !glsl_write_value_type_name(e, sb, ty) {
            return false
        }
        strings.write_string(sb, "(0.0)")
        return true
    case Ir_Array_Type:
        count, ok := glsl_array_count(e.m, ty)
        if !ok {
            glsl_emit_unsupported(e, t.span, "GLSL ES 3.00 does not support runtime-sized arrays")
            return false
        }
        // Zero-length arrays cannot be constructed in GLSL.
        if count == 0 {
            glsl_emit_unsupported(e, t.span, "GLSL ES 3.00 does not support zero-sized arrays")
            return false
        }
        if !glsl_write_value_type_name(e, sb, inner.base) {
            return false
        }
        // `T[N](zero, zero, ...)` array constructor.
        fmt.sbprintf(sb, "[%d](", count)
        for i in 0 ..< count {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if !glsl_write_zero_value(e, sb, inner.base) {
                return false
            }
        }
        strings.write_byte(sb, ')')
        return true
    case Ir_Struct_Type:
        if !glsl_write_value_type_name(e, sb, ty) {
            return false
        }
        // Struct constructors list every member in order.
        strings.write_byte(sb, '(')
        for member, i in inner.members {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if !glsl_write_zero_value(e, sb, member.ty) {
                return false
            }
        }
        strings.write_byte(sb, ')')
        return true
    }
    glsl_emit_unsupported(
        e,
        t.span,
        "value of this type cannot be zero-initialized in GLSL ES 3.00",
    )
    return false
}

/*
Writes the GLSL sampler type for an image type used with a sampler. When
`comparison` is true and the image is a depth texture this yields a shadow
sampler type; otherwise it yields a regular sampler type.
*/
glsl_write_sampler_type :: proc(
    e: ^Glsl_Emitter,
    sb: ^strings.Builder,
    image: Ir_Image_Type,
    comparison: bool,
    span: Diag_Span,
) -> bool {
    // Textures that are not sampled textures have no ES 3.00 sampler.
    if image.class == .Storage {
        glsl_emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support storage textures")
        return false
    }
    if image.class == .External {
        glsl_emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support external textures")
        return false
    }
    // A non-depth texture cannot be used as a shadow sampler.
    if image.class == .Sampled && comparison {
        glsl_emit_error(e, span, "comparison sampler used with a non-depth texture")
        return false
    }
    if image.class == .Depth && image.dimension == .D3 {
        glsl_emit_unsupported(e, span, "GLSL ES 3.00 does not support 3D depth textures")
        return false
    }

    // Depth textures always sample as float.
    scalar_kind: Ir_Scalar_Kind = .F32
    if image.class == .Sampled {
        if image.scalar != .F32 && image.scalar != .I32 && image.scalar != .U32 {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 does not support this sampled texture element type",
            )
            return false
        }
        scalar_kind = image.scalar
    }

    // Sampler dimension keyword.
    dim_name: string
    switch image.dimension {
    case .D2:
        dim_name = "2D"
    case .D2_Array:
        dim_name = "2DArray"
    case .D3:
        dim_name = "3D"
    case .Cube:
        dim_name = "Cube"
    case .D1:
        if glsl_target_is_es(e.target) {
            glsl_emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support 1D textures")
            return false
        }
        dim_name = "1D"
    case .Cube_Array:
        if !glsl_target_supports_cube_array(e.target) {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 (WebGL2) does not support cube array textures",
            )
            return false
        }
        dim_name = "CubeArray"
    case .D2_Multisampled:
        if !glsl_target_supports_multisampled_textures(e.target) {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 (WebGL2) does not support multisampled textures",
            )
            return false
        }
        dim_name = "2DMS"
    }

    // `i`/`u` prefixes select integer samplers.
    if image.class == .Sampled {
        switch scalar_kind {
        case .I32:
            strings.write_byte(sb, 'i')
        case .U32:
            strings.write_byte(sb, 'u')
        case .F32, .Bool, .F16, .I64, .U64, .F64:
        }
    }
    // Assemble `[i|u]sampler<dim>[Shadow]`.
    strings.write_string(sb, "sampler")
    strings.write_string(sb, dim_name)
    if image.class == .Depth && comparison {
        strings.write_string(sb, "Shadow")
    }
    return true
}
