package glslgen

import "core:fmt"
import "core:strings"

import d "../../diag"
import ir "../../ir"

Type_Shape_Kind :: enum u8 {
    Scalar,
    Vector,
    Matrix,
    Other,
}

Type_Shape :: struct {
    kind:    Type_Shape_Kind,
    scalar:  ir.Scalar_Kind,
    size:    u8,
    columns: u8,
    rows:    u8,
}

get_type_shape :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> (shape: Type_Shape, ok: bool) {
    if int(ty) >= len(m.types) {
        return {}, false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Scalar_Type:
        return Type_Shape{kind = .Scalar, scalar = inner.kind}, true
    case ir.Vector_Type:
        return Type_Shape{kind = .Vector, scalar = inner.scalar, size = inner.size}, true
    case ir.Matrix_Type:
        return Type_Shape {
                kind    = .Matrix,
                scalar  = inner.scalar,
                columns = inner.columns,
                rows    = inner.rows,
            }, true
    }
    return {}, false
}

type_scalar_kind :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> (kind: ir.Scalar_Kind, ok: bool) {
    shape, shape_ok := get_type_shape(m, ty)
    if !shape_ok || shape.kind == .Matrix {
        return .Bool, false
    }
    return shape.scalar, true
}

scalar_kind_supported_glsl :: proc(kind: ir.Scalar_Kind) -> bool {
    return kind == .Bool || kind == .I32 || kind == .U32 || kind == .F32
}

scalar_kind_name_text :: proc(kind: ir.Scalar_Kind) -> string {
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

type_is_tight_matrix :: proc(
    m: ^ir.Module,
    ty: ir.Type_Handle,
) -> (
    mat: ir.Matrix_Type,
    ok: bool,
) {
    if int(ty) >= len(m.types) {
        return {}, false
    }
    inner, is_mat := ir.type_get(m, ty).inner.(ir.Matrix_Type)
    if !is_mat {
        return {}, false
    }
    return inner, inner.rows == 2
}

type_contains_atomic :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Atomic_Type:
        return true
    case ir.Pointer_Type:
        return type_contains_atomic(m, inner.base)
    case ir.Array_Type:
        return type_contains_atomic(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_atomic(m, member.ty) {
                return true
            }
        }
    }
    return false
}

type_contains_runtime_array :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Array_Type:
        if _, is_dynamic := inner.size.(ir.Array_Dynamic); is_dynamic {
            return true
        }
        return type_contains_runtime_array(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_runtime_array(m, member.ty) {
                return true
            }
        }
    case ir.Pointer_Type:
        return type_contains_runtime_array(m, inner.base)
    }
    return false
}

type_contains_nested_array :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Array_Type:
        if int(inner.base) < len(m.types) {
            if _, base_is_array := ir.type_get(m, inner.base).inner.(ir.Array_Type);
               base_is_array {
                return true
            }
        }
        return type_contains_nested_array(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_nested_array(m, member.ty) {
                return true
            }
        }
    case ir.Pointer_Type:
        return type_contains_nested_array(m, inner.base)
    }
    return false
}

type_contains_unsupported_scalar :: proc(
    m: ^ir.Module,
    ty: ir.Type_Handle,
) -> (
    kind: ir.Scalar_Kind,
    found: bool,
) {
    if int(ty) >= len(m.types) {
        return .Bool, false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Scalar_Type:
        if !scalar_kind_supported_glsl(inner.kind) {
            return inner.kind, true
        }
    case ir.Vector_Type:
        if !scalar_kind_supported_glsl(inner.scalar) {
            return inner.scalar, true
        }
    case ir.Matrix_Type:
        if !scalar_kind_supported_glsl(inner.scalar) {
            return inner.scalar, true
        }
    case ir.Atomic_Type:
        if !scalar_kind_supported_glsl(inner.scalar) {
            return inner.scalar, true
        }
    case ir.Pointer_Type:
        return type_contains_unsupported_scalar(m, inner.base)
    case ir.Array_Type:
        return type_contains_unsupported_scalar(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if k, ok := type_contains_unsupported_scalar(m, member.ty); ok {
                return k, true
            }
        }
    }
    return .Bool, false
}

mark_type_required :: proc(e: ^Emitter, ty: ir.Type_Handle) {
    if int(ty) >= len(e.m.types) {
        return
    }
    if e.marked_types[ty] {
        return
    }
    e.marked_types[ty] = true
    append(&e.required_types, ty)
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Pointer_Type:
        mark_type_required(e, inner.base)
    case ir.Array_Type:
        mark_type_required(e, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            mark_type_required(e, member.ty)
        }
    }
}

write_scalar_type :: proc(sb: ^strings.Builder, kind: ir.Scalar_Kind) -> bool {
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

write_value_type_name :: proc(e: ^Emitter, sb: ^strings.Builder, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Scalar_Type:
        return write_scalar_type(sb, inner.kind)
    case ir.Vector_Type:
        if !scalar_kind_supported_glsl(inner.scalar) {
            return false
        }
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
    case ir.Matrix_Type:
        if inner.scalar != .F32 {
            return false
        }
        fmt.sbprintf(sb, "mat%dx%d", inner.columns, inner.rows)
        return true
    case ir.Struct_Type:
        ensure_struct_names(e, ty)
        name, ok := e.struct_names[ty]
        if !ok {
            return false
        }
        strings.write_string(sb, name)
        return true
    case ir.Pointer_Type:
        return write_value_type_name(e, sb, inner.base)
    }
    return false
}

write_array_size_suffix :: proc(e: ^Emitter, sb: ^strings.Builder, ty: ir.Type_Handle) -> bool {
    arr, is_arr := ir.type_get(e.m, ty).inner.(ir.Array_Type)
    if !is_arr {
        return false
    }
    _ = arr
    count, count_ok := array_count(e.m, ty)
    if !count_ok {
        emit_unsupported(
            e,
            ir.type_get(e.m, ty).span,
            "GLSL ES 3.00 does not support runtime-sized arrays",
        )
        return false
    }
    fmt.sbprintf(sb, "[%d]", count)
    return true
}

// Writes a declaration type and name, e.g. `float foo[4]` or `S foo`.
write_type_decl :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    ty: ir.Type_Handle,
    name: string,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    inner := ir.type_get(e.m, ty).inner
    if arr, is_arr := inner.(ir.Array_Type); is_arr {
        if int(arr.base) < len(e.m.types) {
            if _, nested := ir.type_get(e.m, arr.base).inner.(ir.Array_Type); nested {
                emit_unsupported(
                    e,
                    ir.type_get(e.m, ty).span,
                    "GLSL ES 3.00 does not support arrays of arrays",
                )
                return false
            }
        }
        if !write_value_type_name(e, sb, arr.base) {
            emit_unsupported(e, ir.type_get(e.m, ty).span, "unsupported GLSL ES 3.00 type")
            return false
        }
        strings.write_byte(sb, ' ')
        strings.write_string(sb, name)
        return write_array_size_suffix(e, sb, ty)
    }
    if !write_value_type_name(e, sb, ty) {
        emit_unsupported(e, ir.type_get(e.m, ty).span, "unsupported GLSL ES 3.00 type")
        return false
    }
    if len(name) > 0 {
        strings.write_byte(sb, ' ')
        strings.write_string(sb, name)
    }
    return true
}

// Writes a return type. GLSL places array bounds after the element type for
// array return types: `float[4] fn(...)`.
write_return_type :: proc(e: ^Emitter, sb: ^strings.Builder, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    inner := ir.type_get(e.m, ty).inner
    if arr, is_arr := inner.(ir.Array_Type); is_arr {
        if !write_value_type_name(e, sb, arr.base) {
            emit_unsupported(e, ir.type_get(e.m, ty).span, "unsupported GLSL ES 3.00 return type")
            return false
        }
        return write_array_size_suffix(e, sb, ty)
    }
    if !write_value_type_name(e, sb, ty) {
        emit_unsupported(e, ir.type_get(e.m, ty).span, "unsupported GLSL ES 3.00 return type")
        return false
    }
    return true
}

write_zero_scalar :: proc(sb: ^strings.Builder, kind: ir.Scalar_Kind) {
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

write_zero_value :: proc(e: ^Emitter, sb: ^strings.Builder, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir.type_get(e.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        if !scalar_kind_supported_glsl(inner.kind) {
            emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 does not support scalar type '%s'",
                scalar_kind_name_text(inner.kind),
            )
            return false
        }
        write_zero_scalar(sb, inner.kind)
        return true
    case ir.Vector_Type:
        if !scalar_kind_supported_glsl(inner.scalar) {
            emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 does not support vector scalar type '%s'",
                scalar_kind_name_text(inner.scalar),
            )
            return false
        }
        if !write_value_type_name(e, sb, ty) {
            return false
        }
        strings.write_byte(sb, '(')
        write_zero_scalar(sb, inner.scalar)
        strings.write_byte(sb, ')')
        return true
    case ir.Matrix_Type:
        if inner.scalar != .F32 {
            emit_unsupported(e, t.span, "GLSL ES 3.00 does not support this matrix element type")
            return false
        }
        if !write_value_type_name(e, sb, ty) {
            return false
        }
        strings.write_string(sb, "(0.0)")
        return true
    case ir.Array_Type:
        count, ok := array_count(e.m, ty)
        if !ok {
            emit_unsupported(e, t.span, "GLSL ES 3.00 does not support runtime-sized arrays")
            return false
        }
        if count == 0 {
            emit_unsupported(e, t.span, "GLSL ES 3.00 does not support zero-sized arrays")
            return false
        }
        if !write_value_type_name(e, sb, inner.base) {
            return false
        }
        fmt.sbprintf(sb, "[%d](", count)
        for i in 0 ..< count {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if !write_zero_value(e, sb, inner.base) {
                return false
            }
        }
        strings.write_byte(sb, ')')
        return true
    case ir.Struct_Type:
        if !write_value_type_name(e, sb, ty) {
            return false
        }
        strings.write_byte(sb, '(')
        for member, i in inner.members {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if !write_zero_value(e, sb, member.ty) {
                return false
            }
        }
        strings.write_byte(sb, ')')
        return true
    }
    emit_unsupported(e, t.span, "value of this type cannot be zero-initialized in GLSL ES 3.00")
    return false
}

// Writes the GLSL sampler type for an image type used with a sampler. When
// `comparison` is true and the image is a depth texture this yields a shadow
// sampler type; otherwise it yields a regular sampler type.
write_sampler_type :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    image: ir.Image_Type,
    comparison: bool,
    span: d.Span,
) -> bool {
    if image.class == .Storage {
        emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support storage textures")
        return false
    }
    if image.class == .External {
        emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support external textures")
        return false
    }
    if image.class == .Sampled && comparison {
        emit_error(e, span, "comparison sampler used with a non-depth texture")
        return false
    }
    if image.class == .Depth && image.dimension == .D3 {
        emit_unsupported(e, span, "GLSL ES 3.00 does not support 3D depth textures")
        return false
    }

    scalar_kind: ir.Scalar_Kind = .F32
    if image.class == .Sampled {
        if image.scalar != .F32 && image.scalar != .I32 && image.scalar != .U32 {
            emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 does not support this sampled texture element type",
            )
            return false
        }
        scalar_kind = image.scalar
    }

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
        emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support 1D textures")
        return false
    case .Cube_Array:
        emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support cube array textures")
        return false
    case .D2_Multisampled:
        emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support multisampled textures")
        return false
    }

    if image.class == .Sampled {
        switch scalar_kind {
        case .I32:
            strings.write_byte(sb, 'i')
        case .U32:
            strings.write_byte(sb, 'u')
        case .F32, .Bool, .F16, .I64, .U64, .F64:
        }
    }
    strings.write_string(sb, "sampler")
    strings.write_string(sb, dim_name)
    if image.class == .Depth && comparison {
        strings.write_string(sb, "Shadow")
    }
    return true
}
