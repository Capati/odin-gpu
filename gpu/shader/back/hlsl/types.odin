package hlslgen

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

scalar_kind_supported_hlsl :: proc(kind: ir.Scalar_Kind) -> bool {
    #partial switch kind {
    case .Bool, .I32, .U32, .F32, .F16, .I64, .U64, .F64:
        return true
    }
    return false
}

scalar_kind_width :: proc(kind: ir.Scalar_Kind) -> u32 {
    switch kind {
    case .Bool, .I32, .U32, .F32:
        return 4
    case .F16:
        return 2
    case .I64, .U64, .F64:
        return 8
    }
    return 4
}

scalar_kind_align :: proc(kind: ir.Scalar_Kind) -> u32 {
    return scalar_kind_width(kind)
}

scalar_kind_supported_for_target :: proc(e: ^Emitter, kind: ir.Scalar_Kind) -> bool {
    is_dxc := e.options.compiler != .Fxc && e.options.shader_model >= .V6_0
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

scalar_kind_type_name :: proc(kind: ir.Scalar_Kind) -> string {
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

write_scalar_type :: proc(sb: ^strings.Builder, kind: ir.Scalar_Kind) -> bool {
    if !scalar_kind_supported_hlsl(kind) {
        return false
    }
    strings.write_string(sb, scalar_kind_type_name(kind))
    return true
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

// Matrices that cannot be laid out as a plain HLSL `row_major` field:
// f32 matCx2 matrices pad rows to 16 bytes in HLSL while WGSL columns are
// 8 bytes; f16 matrices pad HLSL rows to 16 bytes while WGSL columns are
// 4 or 8 bytes. These are emitted as explicit column vectors.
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
    return inner, (inner.rows == 2 && inner.scalar == .F32) || inner.scalar == .F16
}

type_contains_f16 :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Scalar_Type:
        return inner.kind == .F16
    case ir.Vector_Type:
        return inner.scalar == .F16
    case ir.Matrix_Type:
        return inner.scalar == .F16
    case ir.Array_Type:
        return type_contains_f16(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_f16(m, member.ty) {
                return true
            }
        }
    }
    return false
}

// Canonical column stride and scalar width for a wrapped matrix.
tight_matrix_column_stride :: proc(mat: ir.Matrix_Type) -> u32 {
    width := scalar_kind_width(mat.scalar)
    col_align := (mat.rows == 2 ? u32(2) : u32(4)) * width
    return round_up_glsl(u32(mat.rows) * width, col_align)
}

tight_matrix_column_count :: proc(mat: ir.Matrix_Type) -> int {
    return int(mat.columns)
}

type_is_matrix :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    _, is_mat := ir.type_get(m, ty).inner.(ir.Matrix_Type)
    return is_mat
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
        if !scalar_kind_supported_hlsl(inner.kind) {
            return inner.kind, true
        }
    case ir.Vector_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) {
            return inner.scalar, true
        }
    case ir.Matrix_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) {
            return inner.scalar, true
        }
    case ir.Atomic_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) {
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

type_contains_target_unsupported_scalar :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
) -> (
    kind: ir.Scalar_Kind,
    found: bool,
) {
    if int(ty) >= len(e.m.types) {
        return .Bool, false
    }
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Scalar_Type:
        if !scalar_kind_supported_for_target(e, inner.kind) {
            return inner.kind, true
        }
    case ir.Vector_Type:
        if !scalar_kind_supported_for_target(e, inner.scalar) {
            return inner.scalar, true
        }
    case ir.Matrix_Type:
        if !scalar_kind_supported_for_target(e, inner.scalar) {
            return inner.scalar, true
        }
    case ir.Atomic_Type:
        if !scalar_kind_supported_for_target(e, inner.scalar) {
            return inner.scalar, true
        }
    case ir.Pointer_Type:
        return type_contains_target_unsupported_scalar(e, inner.base)
    case ir.Array_Type:
        return type_contains_target_unsupported_scalar(e, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if k, ok := type_contains_target_unsupported_scalar(e, member.ty); ok {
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

write_vector_type_name :: proc(sb: ^strings.Builder, scalar: ir.Scalar_Kind, size: u8) -> bool {
    if !scalar_kind_supported_hlsl(scalar) {
        return false
    }
    strings.write_string(sb, scalar_kind_type_name(scalar))
    fmt.sbprintf(sb, "%d", size)
    return true
}

// WGSL and HLSL disagree on matrix indexing: WGSL m[i] is a column while HLSL
// m[i] is a row. Like Naga/Tint, HLSL declarations transpose the dimensions
// (WGSL matCxR becomes HLSL floatCxR) so the WGSL column becomes an HLSL row.
write_matrix_type_name :: proc(
    sb: ^strings.Builder,
    columns: u8,
    rows: u8,
    scalar: ir.Scalar_Kind = .F32,
) -> bool {
    if !scalar_kind_supported_hlsl(scalar) {
        return false
    }
    fmt.sbprintf(sb, "%s%dx%d", scalar_kind_type_name(scalar), columns, rows)
    return true
}

write_value_type_name :: proc(e: ^Emitter, sb: ^strings.Builder, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Scalar_Type:
        return write_scalar_type(sb, inner.kind)
    case ir.Vector_Type:
        return write_vector_type_name(sb, inner.scalar, inner.size)
    case ir.Matrix_Type:
        return write_matrix_type_name(sb, inner.columns, inner.rows, inner.scalar)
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
    case ir.Atomic_Type:
        return write_scalar_type(sb, inner.scalar)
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
            "HLSL does not support runtime-sized arrays here",
        )
        return false
    }
    fmt.sbprintf(sb, "[%d]", count)
    return true
}

array_typedef_name :: proc(ty: ir.Type_Handle) -> string {
    return fmt.aprintf("oda_arr_%d", u32(ty), allocator = context.temp_allocator)
}

zero_ctor_name :: proc(ty: ir.Type_Handle) -> string {
    return fmt.aprintf("oda_zero_%d", u32(ty), allocator = context.temp_allocator)
}

compose_ctor_name :: proc(ty: ir.Type_Handle) -> string {
    return fmt.aprintf("oda_ctor_%d", u32(ty), allocator = context.temp_allocator)
}

// Writes a declaration type and name, e.g. `float foo[4]` or `S foo`.
array_base_type :: proc(e: ^Emitter, ty: ir.Type_Handle) -> (base: ir.Type_Handle, ok: bool) {
    cur := ty
    for _ in 0 ..< 64 {
        if int(cur) >= len(e.m.types) {
            return cur, false
        }
        arr, is_arr := ir.type_get(e.m, cur).inner.(ir.Array_Type)
        if !is_arr {
            return cur, true
        }
        cur = arr.base
    }
    return cur, false
}

write_array_dims :: proc(e: ^Emitter, sb: ^strings.Builder, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    arr, is_arr := ir.type_get(e.m, ty).inner.(ir.Array_Type)
    if !is_arr {
        return false
    }
    count, ok := array_count(e.m, ty)
    if !ok {
        emit_unsupported(
            e,
            ir.type_get(e.m, ty).span,
            "HLSL does not support runtime-sized arrays here",
        )
        return false
    }
    fmt.sbprintf(sb, "[%d]", count)
    if int(arr.base) < len(e.m.types) {
        if _, nested := ir.type_get(e.m, arr.base).inner.(ir.Array_Type); nested {
            return write_array_dims(e, sb, arr.base)
        }
    }
    return true
}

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
    if _, is_arr := inner.(ir.Array_Type); is_arr {
        base_ty, base_ok := array_base_type(e, ty)
        if !base_ok || !write_value_type_name(e, sb, base_ty) {
            emit_unsupported(e, ir.type_get(e.m, ty).span, "unsupported HLSL type")
            return false
        }
        strings.write_byte(sb, ' ')
        strings.write_string(sb, name)
        return write_array_dims(e, sb, ty)
    }
    if !write_value_type_name(e, sb, ty) {
        emit_unsupported(e, ir.type_get(e.m, ty).span, "unsupported HLSL type")
        return false
    }
    if len(name) > 0 {
        strings.write_byte(sb, ' ')
        strings.write_string(sb, name)
    }
    return true
}

// Writes a return type. HLSL arrays cannot be returned directly; they need a
// typedef emitted by the preamble (`typedef base oda_arr_N[count]`).
write_return_type :: proc(e: ^Emitter, sb: ^strings.Builder, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    inner := ir.type_get(e.m, ty).inner
    if _, is_arr := inner.(ir.Array_Type); is_arr {
        strings.write_string(sb, array_typedef_name(ty))
        return true
    }
    if !write_value_type_name(e, sb, ty) {
        emit_unsupported(e, ir.type_get(e.m, ty).span, "unsupported HLSL return type")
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

// HLSL numeric constructors reject a single scalar splat (`float4(0.0)`), so
// splats are emitted with repeated components or a scalar swizzle.
write_repeated_vector :: proc(
    sb: ^strings.Builder,
    scalar: ir.Scalar_Kind,
    size: u8,
    value_text: string,
) {
    if !write_vector_type_name(sb, scalar, size) {
        return
    }
    strings.write_byte(sb, '(')
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        strings.write_string(sb, value_text)
    }
    strings.write_byte(sb, ')')
}

write_zero_vector :: proc(sb: ^strings.Builder, scalar: ir.Scalar_Kind, size: u8) {
    if !write_vector_type_name(sb, scalar, size) {
        return
    }
    strings.write_byte(sb, '(')
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        write_zero_scalar(sb, scalar)
    }
    strings.write_byte(sb, ')')
}

write_zero_matrix :: proc(sb: ^strings.Builder, columns, rows: u8, scalar: ir.Scalar_Kind = .F32) {
    if !write_matrix_type_name(sb, columns, rows, scalar) {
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
    for r in 0 ..< int(columns) {
        if r > 0 {
            strings.write_string(sb, ", ")
        }
        if !write_vector_type_name(sb, scalar, rows) {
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

write_zero_value :: proc(e: ^Emitter, sb: ^strings.Builder, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir.type_get(e.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        if !scalar_kind_supported_hlsl(inner.kind) {
            emit_unsupported(
                e,
                t.span,
                "HLSL does not support scalar type '%s'",
                scalar_kind_name_text(inner.kind),
            )
            return false
        }
        write_zero_scalar(sb, inner.kind)
        return true
    case ir.Vector_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) {
            emit_unsupported(
                e,
                t.span,
                "HLSL does not support vector scalar type '%s'",
                scalar_kind_name_text(inner.scalar),
            )
            return false
        }
        write_zero_vector(sb, inner.scalar, inner.size)
        return true
    case ir.Matrix_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) {
            emit_unsupported(e, t.span, "HLSL does not support this matrix element type")
            return false
        }
        write_zero_matrix(sb, inner.columns, inner.rows, inner.scalar)
        return true
    case ir.Array_Type:
        if _, ok := array_count(e.m, ty); !ok {
            emit_unsupported(e, t.span, "HLSL does not support runtime-sized array values")
            return false
        }
        strings.write_string(sb, zero_ctor_name(ty))
        strings.write_string(sb, "()")
        return true
    case ir.Struct_Type:
        strings.write_string(sb, zero_ctor_name(ty))
        strings.write_string(sb, "()")
        return true
    case ir.Atomic_Type:
        if !scalar_kind_supported_hlsl(inner.scalar) {
            emit_unsupported(
                e,
                t.span,
                "HLSL does not support atomic scalar type '%s'",
                scalar_kind_name_text(inner.scalar),
            )
            return false
        }
        write_zero_scalar(sb, inner.scalar)
        return true
    }
    emit_unsupported(e, t.span, "value of this type cannot be zero-initialized in HLSL")
    return false
}

write_image_type :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    image: ir.Image_Type,
    span: d.Span,
) -> bool {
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
        emit_unsupported(e, span, "unsupported HLSL image dimension")
        return false
    }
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
            emit_unsupported(
                e,
                span,
                "HLSL does not support texture element type '%s'",
                scalar_kind_name_text(image.scalar),
            )
            return false
        }
    case .Depth:
        element = "float"
    case .Storage:
        element = storage_texture_element_type(image.format)
        if len(element) == 0 {
            emit_unsupported(e, span, "HLSL does not support this storage texture format")
            return false
        }
    case .External:
        emit_unsupported(e, span, "HLSL does not support external textures")
        return false
    }
    if image.dimension == .D2_Multisampled {
        if image.class == .Storage {
            emit_unsupported(e, span, "HLSL does not support multisampled storage textures")
            return false
        }
        fmt.sbprintf(sb, "%sTexture%s<%s>", access, dim, element)
        return true
    }
    fmt.sbprintf(sb, "%sTexture%s<%s>", access, dim, element)
    return true
}

storage_texture_element_type :: proc(format: ir.Texel_Format) -> string {
    #partial switch format {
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

storage_texture_component_count :: proc(format: ir.Texel_Format) -> int {
    #partial switch format {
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

write_sampler_state_type :: proc(comparison: bool) -> string {
    return comparison ? "SamplerComparisonState" : "SamplerState"
}

is_flat_io_type :: proc(e: ^Emitter, ty: ir.Type_Handle) -> bool {
    shape, ok := get_type_shape(e.m, ty)
    if !ok {
        return false
    }
    return shape.scalar == .I32 || shape.scalar == .U32 || shape.scalar == .Bool
}
