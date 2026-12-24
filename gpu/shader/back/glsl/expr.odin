package glslgen

import "core:fmt"
import "core:strings"

import ir "../../ir"

write_shape_type_name :: proc(sb: ^strings.Builder, shape: Type_Shape, scalar: ir.Scalar_Kind) {
    if shape.kind == .Scalar {
        switch scalar {
        case .Bool:
            strings.write_string(sb, "bool")
        case .I32:
            strings.write_string(sb, "int")
        case .U32:
            strings.write_string(sb, "uint")
        case .F32:
            strings.write_string(sb, "float")
        case .F16, .I64, .U64, .F64:
            strings.write_string(sb, "float")
        }
        return
    }
    switch scalar {
    case .Bool:
        strings.write_string(sb, "bvec")
    case .I32:
        strings.write_string(sb, "ivec")
    case .U32:
        strings.write_string(sb, "uvec")
    case .F32:
        strings.write_string(sb, "vec")
    case .F16, .I64, .U64, .F64:
        strings.write_string(sb, "vec")
    }
    fmt.sbprintf(sb, "%d", shape.size)
}

write_shape_constructor_prefix :: proc(
    sb: ^strings.Builder,
    shape: Type_Shape,
    scalar: ir.Scalar_Kind,
) {
    write_shape_type_name(sb, shape, scalar)
    strings.write_byte(sb, '(')
}

write_typed_splat_value :: proc(
    sb: ^strings.Builder,
    shape: Type_Shape,
    scalar: ir.Scalar_Kind,
    value: ir.Scalar_Value,
) {
    if shape.kind == .Scalar {
        write_scalar_literal(sb, scalar, value)
        return
    }
    write_shape_type_name(sb, shape, scalar)
    strings.write_byte(sb, '(')
    write_scalar_literal(sb, scalar, value)
    strings.write_byte(sb, ')')
}

write_ones_value :: proc(sb: ^strings.Builder, shape: Type_Shape, scalar: ir.Scalar_Kind) {
    value: ir.Scalar_Value
    switch scalar {
    case .Bool:
        value = true
    case .I32:
        value = i32(1)
    case .U32:
        value = u32(1)
    case .F32:
        value = f32(1)
    case .F16:
        value = f16(1)
    case .I64:
        value = i64(1)
    case .U64:
        value = u64(1)
    case .F64:
        value = f64(1)
    }
    write_typed_splat_value(sb, shape, scalar, value)
}

write_component_access :: proc(sb: ^strings.Builder, component: int) {
    components := [4]u8{'x', 'y', 'z', 'w'}
    fmt.sbprintf(sb, ".%c", components[min(max(component, 0), 3)])
}

write_swizzle_components :: proc(sb: ^strings.Builder, components: [4]u8, size: u8) {
    letters := [4]u8{'x', 'y', 'z', 'w'}
    strings.write_byte(sb, '.')
    for i in 0 ..< int(size) {
        idx := min(int(components[i]), 3)
        strings.write_byte(sb, letters[idx])
    }
}

Tight_Ubo_Info :: struct {
    ubo_index:    int,
    has_member:   bool,
    member_index: int,
    mat:          ir.Matrix_Type,
}

resolve_ubo_tight_matrix_ptr :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
) -> (
    info: Tight_Ubo_Info,
    ok: bool,
) {
    if int(handle) >= len(e.m.expressions) {
        return {}, false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        g := &e.m.globals[int(kind.global)]
        if g.address_space == .Uniform {
            if mat, tight := type_is_tight_matrix(e.m, g.ty); tight {
                if ubo_index, found := e.ubo_by_global[kind.global]; found {
                    return Tight_Ubo_Info {
                            ubo_index  = ubo_index,
                            has_member = false,
                            mat        = mat,
                        }, true
                }
            }
        }
    case ir.Expr_Access:
        base := &e.m.expressions[int(kind.base)]
        if global_kind, is_global := base.kind.(ir.Expr_Global_Reference); is_global {
            g := &e.m.globals[int(global_kind.global)]
            if g.address_space != .Uniform {
                return {}, false
            }
            ubo_index, found := e.ubo_by_global[global_kind.global]
            if !found {
                return {}, false
            }
            st, is_struct := ir.type_get(e.m, g.ty).inner.(ir.Struct_Type)
            if !is_struct || int(kind.index) >= len(st.members) {
                return {}, false
            }
            mat, tight := type_is_tight_matrix(e.m, st.members[int(kind.index)].ty)
            if !tight {
                return {}, false
            }
            return Tight_Ubo_Info {
                    ubo_index    = ubo_index,
                    has_member   = true,
                    member_index = int(kind.index),
                    mat          = mat,
                }, true
        }
    }
    return {}, false
}

write_ubo_tight_matrix_value :: proc(e: ^Emitter, info: Tight_Ubo_Info) -> bool {
    sb := e.sb
    ubo := e.ubos[info.ubo_index]
    fmt.sbprintf(sb, "mat%dx%d(", info.mat.columns, info.mat.rows)
    for c in 0 ..< int(info.mat.columns) {
        if c > 0 {
            strings.write_string(sb, ", ")
        }
        if info.has_member {
            strings.write_string(sb, ubo.instance_name)
            fmt.sbprintf(sb, ".oda_col_%d_%d", info.member_index, c)
        } else {
            fmt.sbprintf(sb, "oda_col_0_%d", c)
        }
    }
    strings.write_byte(sb, ')')
    return true
}

write_ubo_tight_column_lvalue :: proc(e: ^Emitter, info: Tight_Ubo_Info, column: int) -> bool {
    if column < 0 || column >= int(info.mat.columns) {
        emit_error(e, e.ep.span, "uniform matrix column index out of range")
        return false
    }
    sb := e.sb
    ubo := e.ubos[info.ubo_index]
    if info.has_member {
        strings.write_string(sb, ubo.instance_name)
        fmt.sbprintf(sb, ".oda_col_%d_%d", info.member_index, column)
    } else {
        fmt.sbprintf(sb, "oda_col_0_%d", column)
    }
    return true
}

write_ubo_struct_value :: proc(e: ^Emitter, global: ir.Global_Handle, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    st, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type)
    if !is_struct {
        return false
    }
    ubo_index, found := e.ubo_by_global[global]
    if !found {
        emit_error(e, ir.type_get(e.m, ty).span, "internal error: missing uniform buffer info")
        return false
    }
    ubo := e.ubos[ubo_index]
    sb := e.sb
    if !write_value_type_name(e, sb, ty) {
        return false
    }
    strings.write_byte(sb, '(')
    for member, idx in st.members {
        if idx > 0 {
            strings.write_string(sb, ", ")
        }
        if mat, tight := type_is_tight_matrix(e.m, member.ty); tight {
            info := Tight_Ubo_Info {
                ubo_index    = ubo_index,
                has_member   = true,
                member_index = idx,
                mat          = mat,
            }
            if !write_ubo_tight_matrix_value(e, info) {
                return false
            }
        } else {
            strings.write_string(sb, ubo.instance_name)
            strings.write_byte(sb, '.')
            strings.write_string(sb, struct_field_name(e, ty, idx))
        }
    }
    strings.write_byte(sb, ')')
    return true
}

try_write_ubo_struct_load :: proc(e: ^Emitter, pointer_handle: ir.Expr_Handle) -> bool {
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(pointer_handle)]
    global_ref, is_global := expr.kind.(ir.Expr_Global_Reference)
    if !is_global || int(global_ref.global) >= len(e.m.globals) {
        return false
    }
    g := &e.m.globals[int(global_ref.global)]
    if g.address_space != .Uniform {
        return false
    }
    if _, is_struct := ir.type_get(e.m, g.ty).inner.(ir.Struct_Type); !is_struct {
        return false
    }
    return write_ubo_struct_value(e, global_ref.global, g.ty)
}

try_write_ubo_tight_load :: proc(e: ^Emitter, pointer_handle: ir.Expr_Handle) -> bool {
    if info, ok := resolve_ubo_tight_matrix_ptr(e, pointer_handle); ok {
        return write_ubo_tight_matrix_value(e, info)
    }
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(pointer_handle)]
    access_index, is_access_index := expr.kind.(ir.Expr_Access_Index)
    if !is_access_index {
        return false
    }
    info, ok := resolve_ubo_tight_matrix_ptr(e, access_index.base)
    if !ok {
        return false
    }
    if value, eval_ok := eval_const_i64(e.m, access_index.index); eval_ok {
        col := int(value)
        return write_ubo_tight_column_lvalue(e, info, col)
    }
    // Dynamic read of a matCx2 column: reconstruct the matrix and index it.
    strings.write_byte(e.sb, '(')
    if !write_ubo_tight_matrix_value(e, info) {
        return false
    }
    strings.write_string(e.sb, ")[")
    write_expr(e, access_index.index)
    strings.write_byte(e.sb, ']')
    return !e.failed
}

write_lvalue :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> bool {
    if e.failed || int(handle) >= len(e.m.expressions) {
        return !e.failed
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        g := &e.m.globals[int(kind.global)]
        #partial switch g.address_space {
        case .Private:
            strings.write_string(sb, e.global_names[kind.global])
            return true
        case .Uniform:
            ubo_index, ok := e.ubo_by_global[kind.global]
            if !ok {
                emit_error(e, expr.span, "internal error: missing uniform buffer info")
                return false
            }
            ubo := e.ubos[ubo_index]
            if ubo.is_tight_matrix {
                emit_unsupported(
                    e,
                    expr.span,
                    "GLSL ES 3.00 uniform matCx2 variables cannot be used as a single lvalue",
                )
                return false
            }
            strings.write_string(sb, ubo.instance_name)
            return true
        case:
            emit_unsupported(e, expr.span, "unsupported global lvalue in GLSL ES 3.00")
            return false
        }
    case ir.Expr_Local_Variable:
        strings.write_string(sb, local_name(e, kind.local))
        return true
    case ir.Expr_Function_Argument:
        if int(kind.index) >= len(e.cur_arg_names) || len(e.cur_arg_names[int(kind.index)]) == 0 {
            emit_error(e, expr.span, "invalid function argument lvalue")
            return false
        }
        strings.write_string(sb, e.cur_arg_names[int(kind.index)])
        return true
    case ir.Expr_Access:
        base_ptr_ty := e.m.expressions[int(kind.base)].ty
        ptr, is_ptr := ir.type_get(e.m, base_ptr_ty).inner.(ir.Pointer_Type)
        if !is_ptr {
            emit_error(e, expr.span, "internal error: struct member access on non-pointer")
            return false
        }
        if _, is_tight := resolve_ubo_tight_matrix_ptr(e, handle); is_tight {
            emit_unsupported(
                e,
                expr.span,
                "GLSL ES 3.00 uniform matCx2 members cannot be used as a single lvalue",
            )
            return false
        }
        if !write_lvalue(e, kind.base) {
            return false
        }
        base_inner := ir.type_get(e.m, ptr.base).inner
        #partial switch base in base_inner {
        case ir.Struct_Type:
            strings.write_byte(sb, '.')
            strings.write_string(sb, struct_field_name(e, ptr.base, int(kind.index)))
            return true
        case ir.Vector_Type:
            write_component_access(sb, int(kind.index))
            return true
        case ir.Matrix_Type, ir.Array_Type:
            fmt.sbprintf(sb, "[%d]", kind.index)
            return true
        }
        emit_unsupported(e, expr.span, "unsupported member lvalue in GLSL ES 3.00")
        return false
    case ir.Expr_Access_Index:
        if info, ok := resolve_ubo_tight_matrix_ptr(e, kind.base); ok {
            if value, eval_ok := eval_const_i64(e.m, kind.index); eval_ok {
                return write_ubo_tight_column_lvalue(e, info, int(value))
            }
            emit_unsupported(
                e,
                expr.span,
                "dynamic indexing of a GLSL ES uniform matCx2 column cannot be used as an lvalue",
            )
            return false
        }
        if !write_lvalue(e, kind.base) {
            return false
        }
        strings.write_byte(sb, '[')
        write_expr(e, kind.index)
        strings.write_byte(sb, ']')
        return !e.failed
    case ir.Expr_Load:
        return write_lvalue(e, kind.pointer)
    }
    emit_unsupported(e, expr.span, "expression is not assignable in the GLSL ES backend")
    return false
}

write_expr :: proc(e: ^Emitter, handle: ir.Expr_Handle) {
    if e.failed || int(handle) >= len(e.m.expressions) {
        if !e.failed {
            emit_error(e, {}, "expression handle out of range in GLSL ES backend")
        }
        return
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    #partial switch kind in expr.kind {
    case ir.Expr_Literal:
        shape, shape_ok := get_type_shape(e.m, expr.ty)
        if shape_ok && shape.kind == .Scalar {
            write_scalar_literal(sb, shape.scalar, kind.value)
        } else {
            #partial switch v in kind.value {
            case bool:
                write_scalar_literal(sb, .Bool, v)
            case i32:
                write_scalar_literal(sb, .I32, v)
            case u32:
                write_scalar_literal(sb, .U32, v)
            case f32:
                write_scalar_literal(sb, .F32, v)
            case f16:
                write_scalar_literal(sb, .F32, f32(v))
            case i64:
                write_scalar_literal(sb, .I32, i32(v))
            case u64:
                write_scalar_literal(sb, .U32, u32(v))
            case f64:
                write_scalar_literal(sb, .F32, f32(v))
            }
        }
    case ir.Expr_Zero_Value:
        write_zero_value(e, sb, expr.ty)
    case ir.Expr_Constant:
        name, ok := e.constant_names[kind.constant]
        if !ok {
            name = ensure_constant_name(e, kind.constant)
        }
        strings.write_string(sb, name)
    case ir.Expr_Override:
        name, ok := e.override_names[kind.handle]
        if !ok {
            name = ensure_override_name(e, kind.handle)
        }
        strings.write_string(sb, name)
    case ir.Expr_Global_Reference:
        g := &e.m.globals[int(kind.global)]
        if g.address_space == .Handle {
            #partial switch _ in ir.type_get(e.m, g.ty).inner {
            case ir.Image_Type:
                if name, ok := e.texture_sampler_name[kind.global]; ok {
                    strings.write_string(sb, name)
                } else {
                    emit_error(
                        e,
                        expr.span,
                        "internal error: missing combined sampler uniform for texture '%s'",
                        g.name,
                    )
                }
            case ir.Sampler_Type:
                emit_unsupported(
                    e,
                    expr.span,
                    "sampler values cannot be emitted directly in GLSL ES 3.00",
                )
            case:
                emit_error(e, expr.span, "unsupported handle global '%s'", g.name)
            }
            return
        }
        write_lvalue(e, handle)
    case ir.Expr_Local_Variable:
        strings.write_string(sb, local_name(e, kind.local))
    case ir.Expr_Function_Argument:
        if int(kind.index) >= len(e.cur_arg_names) || len(e.cur_arg_names[int(kind.index)]) == 0 {
            emit_error(e, expr.span, "invalid function argument index")
            return
        }
        strings.write_string(sb, e.cur_arg_names[int(kind.index)])
    case ir.Expr_Load:
        if try_write_ubo_struct_load(e, kind.pointer) {
            return
        }
        if !try_write_ubo_tight_load(e, kind.pointer) {
            write_lvalue(e, kind.pointer)
        }
    case ir.Expr_Access:
        write_lvalue(e, handle)
    case ir.Expr_Access_Index:
        write_lvalue(e, handle)
    case ir.Expr_Access_Value:
        base_expr := &e.m.expressions[int(kind.base)]
        write_expr(e, kind.base)
        #partial switch _ in ir.type_get(e.m, base_expr.ty).inner {
        case ir.Struct_Type:
            strings.write_byte(sb, '.')
            strings.write_string(sb, struct_field_name(e, base_expr.ty, int(kind.index)))
        case ir.Vector_Type:
            write_component_access(sb, int(kind.index))
        case ir.Matrix_Type, ir.Array_Type:
            fmt.sbprintf(sb, "[%d]", kind.index)
        case:
            emit_unsupported(e, expr.span, "unsupported value member access in GLSL ES 3.00")
        }
    case ir.Expr_Access_Index_Value:
        write_expr(e, kind.base)
        strings.write_byte(sb, '[')
        write_expr(e, kind.index)
        strings.write_byte(sb, ']')
    case ir.Expr_Swizzle:
        write_expr(e, kind.base)
        write_swizzle_components(sb, kind.components, kind.size)
    case ir.Expr_Splat:
        if !write_value_type_name(e, sb, expr.ty) {
            return
        }
        strings.write_byte(sb, '(')
        write_expr(e, kind.value)
        strings.write_byte(sb, ')')
    case ir.Expr_Compose:
        emit_compose_expr(e, kind, expr.ty)
    case ir.Expr_Unary:
        emit_unary_expr(e, kind, expr.ty)
    case ir.Expr_Binary:
        emit_binary_expr(e, handle, kind, expr.ty)
    case ir.Expr_Select:
        emit_select_expr(e, kind, expr.ty)
    case ir.Expr_Call_Result:
        if name, ok := e.call_results[handle]; ok {
            strings.write_string(sb, name)
        } else {
            emit_error(e, expr.span, "call result used before call statement")
        }
    case ir.Expr_Math:
        emit_math_expr(e, handle, kind, expr.ty)
    case ir.Expr_Relational:
        arg_expr := &e.m.expressions[int(kind.argument)]
        arg_shape, arg_ok := get_type_shape(e.m, arg_expr.ty)
        if arg_ok && arg_shape.kind == .Scalar {
            write_expr(e, kind.argument)
        } else {
            strings.write_string(sb, kind.fun == .All ? "all(" : "any(")
            write_expr(e, kind.argument)
            strings.write_byte(sb, ')')
        }
    case ir.Expr_Derivative:
        name: string
        _ = kind.control
        #partial switch kind.axis {
        case .X:
            name = "dFdx"
        case .Y:
            name = "dFdy"
        case .Width:
            name = "fwidth"
        }
        strings.write_string(sb, name)
        strings.write_byte(sb, '(')
        write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
    case ir.Expr_As:
        emit_as_expr(e, kind, expr.ty)
    case ir.Expr_Bitcast:
        emit_bitcast_expr(e, kind, expr.ty)
    case ir.Expr_Array_Length:
        emit_unsupported(e, expr.span, "GLSL ES 3.00 does not support arrayLength")
    case ir.Expr_Image_Sample:
        emit_image_sample_expr(e, handle, kind, expr.ty)
    case ir.Expr_Image_Load:
        emit_image_load_expr(e, handle, kind, expr.ty)
    case ir.Expr_Image_Query:
        emit_image_query_expr(e, handle, kind, expr.ty)
    case ir.Expr_Atomic_Result:
        emit_unsupported(e, expr.span, "GLSL ES 3.00 does not support atomics")
    case ir.Expr_Workgroup_Uniform_Load:
        emit_unsupported(e, expr.span, "GLSL ES 3.00 does not support workgroupUniformLoad")
    case ir.Expr_Image_Gather:
        emit_unsupported(e, expr.span, "GLSL ES 3.00 (WebGL2) does not support textureGather")
    case ir.Expr_Subgroup_Collective,
         ir.Expr_Subgroup_Ballot,
         ir.Expr_Subgroup_Elect,
         ir.Expr_Subgroup_Gather:
        emit_unsupported(
            e,
            expr.span,
            "GLSL ES 3.00 (WebGL2) does not support subgroup operations",
        )
    }
}

emit_compose_expr :: proc(e: ^Emitter, kind: ir.Expr_Compose, result_ty: ir.Type_Handle) {
    sb := e.sb
    if int(result_ty) >= len(e.m.types) {
        emit_error(e, e.ep.span, "invalid compose result type")
        return
    }
    shape, shape_ok := get_type_shape(e.m, result_ty)
    if shape_ok && (shape.kind == .Vector || shape.kind == .Matrix || shape.kind == .Scalar) {
        if !write_value_type_name(e, sb, result_ty) {
            return
        }
        strings.write_byte(sb, '(')
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            write_expr(e, comp)
        }
        strings.write_byte(sb, ')')
        return
    }
    inner := ir.type_get(e.m, result_ty).inner
    #partial switch t in inner {
    case ir.Struct_Type:
        if !write_value_type_name(e, sb, result_ty) {
            return
        }
        strings.write_byte(sb, '(')
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            write_expr(e, comp)
        }
        strings.write_byte(sb, ')')
    case ir.Array_Type:
        count, ok := array_count(e.m, result_ty)
        if !ok {
            emit_unsupported(
                e,
                ir.type_get(e.m, result_ty).span,
                "GLSL ES 3.00 does not support unresolved array constructors",
            )
            return
        }
        if !write_value_type_name(e, sb, t.base) {
            return
        }
        fmt.sbprintf(sb, "[%d](", count)
        for i in 0 ..< int(count) {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if i < len(kind.components) {
                write_expr(e, kind.components[i])
            } else {
                write_zero_value(e, sb, t.base)
            }
        }
        strings.write_byte(sb, ')')
    case:
        emit_unsupported(
            e,
            ir.type_get(e.m, result_ty).span,
            "unsupported constructor type in GLSL ES 3.00",
        )
    }
}

emit_unary_expr :: proc(e: ^Emitter, kind: ir.Expr_Unary, result_ty: ir.Type_Handle) {
    sb := e.sb
    _ = result_ty
    #partial switch kind.op {
    case .Negate:
        strings.write_string(sb, "-(")
        write_expr(e, kind.operand)
        strings.write_byte(sb, ')')
    case .Logical_Not:
        operand_expr := &e.m.expressions[int(kind.operand)]
        shape, shape_ok := get_type_shape(e.m, operand_expr.ty)
        if shape_ok && shape.kind == .Vector {
            strings.write_string(sb, "not(")
            write_expr(e, kind.operand)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "!(")
            write_expr(e, kind.operand)
            strings.write_byte(sb, ')')
        }
    case .Bitwise_Not:
        strings.write_string(sb, "~(")
        write_expr(e, kind.operand)
        strings.write_byte(sb, ')')
    }
}

write_splatted_operand :: proc(e: ^Emitter, handle: ir.Expr_Handle, target: Type_Shape) {
    operand_expr := &e.m.expressions[int(handle)]
    shape, ok := get_type_shape(e.m, operand_expr.ty)
    if ok && shape.kind == .Scalar && target.kind == .Vector {
        // Use the vector shape and the operand's scalar kind.
        write_shape_type_name(e.sb, target, shape.scalar)
        strings.write_byte(e.sb, '(')
        write_expr(e, handle)
        strings.write_byte(e.sb, ')')
    } else {
        write_expr(e, handle)
    }
}

emit_binary_expr :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Binary,
    result_ty: ir.Type_Handle,
) {
    sb := e.sb
    left_expr := &e.m.expressions[int(kind.left)]
    right_expr := &e.m.expressions[int(kind.right)]
    left_shape, left_ok := get_type_shape(e.m, left_expr.ty)
    right_shape, right_ok := get_type_shape(e.m, right_expr.ty)
    result_shape, result_ok := get_type_shape(e.m, result_ty)
    if !left_ok || !right_ok || !result_ok {
        emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "binary operation on unsupported aggregate type in GLSL ES 3.00",
        )
        return
    }
    scalar := left_shape.scalar
    if left_shape.kind == .Scalar && right_ok {
        scalar = left_shape.scalar
    }

    // Comparisons.
    #partial switch kind.op {
    case .Equal, .Not_Equal, .Less, .Less_Equal, .Greater, .Greater_Equal:
        if left_shape.kind == .Vector || right_shape.kind == .Vector {
            target: Type_Shape
            if left_shape.kind == .Vector {
                target = left_shape
            } else {
                target = right_shape
            }
            if target.scalar == .Bool {
                op := kind.op == .Equal ? " == " : " != "
                write_shape_type_name(sb, result_shape, .Bool)
                strings.write_byte(sb, '(')
                for lane in 0 ..< int(target.size) {
                    if lane > 0 {
                        strings.write_string(sb, ", ")
                    }
                    strings.write_byte(sb, '(')
                    write_expr_for_lane(e, kind.left, lane, target.size)
                    strings.write_string(sb, op)
                    write_expr_for_lane(e, kind.right, lane, target.size)
                    strings.write_byte(sb, ')')
                }
                strings.write_byte(sb, ')')
                return
            }
            name: string
            #partial switch kind.op {
            case .Equal:
                name = "equal"
            case .Not_Equal:
                name = "notEqual"
            case .Less:
                name = "lessThan"
            case .Less_Equal:
                name = "lessThanEqual"
            case .Greater:
                name = "greaterThan"
            case .Greater_Equal:
                name = "greaterThanEqual"
            }
            strings.write_string(sb, name)
            strings.write_byte(sb, '(')
            write_splatted_operand(e, kind.left, target)
            strings.write_string(sb, ", ")
            write_splatted_operand(e, kind.right, target)
            strings.write_byte(sb, ')')
            return
        }
        op := "=="
        #partial switch kind.op {
        case .Not_Equal:
            op = "!="
        case .Less:
            op = "<"
        case .Less_Equal:
            op = "<="
        case .Greater:
            op = ">"
        case .Greater_Equal:
            op = ">="
        }
        strings.write_byte(sb, '(')
        write_expr(e, kind.left)
        fmt.sbprintf(sb, " %s ", op)
        write_expr(e, kind.right)
        strings.write_byte(sb, ')')
        return
    case .Logical_And, .Logical_Or, .And, .Or, .Xor:
        if scalar == .Bool {
            if result_shape.kind == .Vector {
                emit_vector_bool_binary(e, kind, result_shape)
                return
            }
            op := "&&"
            #partial switch kind.op {
            case .Logical_Or, .Or:
                op = "||"
            case .Xor:
                op = "!="
            }
            strings.write_byte(sb, '(')
            write_expr(e, kind.left)
            fmt.sbprintf(sb, " %s ", op)
            write_expr(e, kind.right)
            strings.write_byte(sb, ')')
            return
        }
        if result_shape.kind == .Vector {
            target := result_shape
            op := "&"
            #partial switch kind.op {
            case .Logical_Or, .Or:
                op = "|"
            case .Xor:
                op = "^"
            }
            strings.write_byte(sb, '(')
            write_splatted_operand(e, kind.left, target)
            fmt.sbprintf(sb, " %s ", op)
            write_splatted_operand(e, kind.right, target)
            strings.write_byte(sb, ')')
            return
        }
        op := "&"
        #partial switch kind.op {
        case .Logical_Or, .Or:
            op = "|"
        case .Xor:
            op = "^"
        }
        strings.write_byte(sb, '(')
        write_expr(e, kind.left)
        fmt.sbprintf(sb, " %s ", op)
        write_expr(e, kind.right)
        strings.write_byte(sb, ')')
        return
    }

    // Modulo requires special handling in GLSL.
    if kind.op == .Modulo {
        if scalar == .F32 || scalar == .F16 {
            // WGSL float modulo matches fmod/truncated remainder.
            strings.write_byte(sb, '(')
            write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " - ")
            write_splatted_operand(e, kind.right, result_shape)
            strings.write_string(sb, " * trunc(")
            write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " / ")
            write_splatted_operand(e, kind.right, result_shape)
            strings.write_string(sb, "))")
        } else if scalar == .I32 {
            strings.write_byte(sb, '(')
            write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " - ")
            write_splatted_operand(e, kind.right, result_shape)
            strings.write_string(sb, " * (")
            write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " / ")
            write_splatted_operand(e, kind.right, result_shape)
            strings.write_string(sb, "))")
        } else {
            strings.write_byte(sb, '(')
            write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " % ")
            write_splatted_operand(e, kind.right, result_shape)
            strings.write_byte(sb, ')')
        }
        return
    }

    op := "+"
    #partial switch kind.op {
    case .Add:
        op = "+"
    case .Subtract:
        op = "-"
    case .Multiply:
        op = "*"
    case .Divide:
        op = "/"
    case .Shift_Left:
        op = "<<"
    case .Shift_Right:
        op = ">>"
    }
    strings.write_byte(sb, '(')
    if kind.op == .Shift_Left || kind.op == .Shift_Right {
        // GLSL requires integer shift operands; both signedness combinations
        // are accepted by ES 3.00, but mixed scalar/vector shapes are splatted.
        write_splatted_operand(e, kind.left, result_shape)
        fmt.sbprintf(sb, " %s ", op)
        write_splatted_operand(e, kind.right, result_shape)
    } else {
        write_expr(e, kind.left)
        fmt.sbprintf(sb, " %s ", op)
        write_expr(e, kind.right)
    }
    strings.write_byte(sb, ')')
}

emit_vector_bool_binary :: proc(e: ^Emitter, kind: ir.Expr_Binary, result_shape: Type_Shape) {
    sb := e.sb
    right_shape, _ := get_type_shape(e.m, e.m.expressions[int(kind.right)].ty)
    _ = right_shape
    write_shape_type_name(sb, result_shape, .Bool)
    strings.write_byte(sb, '(')
    for lane in 0 ..< int(result_shape.size) {
        if lane > 0 {
            strings.write_string(sb, ", ")
        }
        strings.write_byte(sb, '(')
        write_expr_for_lane(e, kind.left, lane, result_shape.size)
        op := "&&"
        #partial switch kind.op {
        case .Logical_Or, .Or:
            op = "||"
        case .Xor:
            op = "!="
        case .Logical_And, .And:
            op = "&&"
        }
        fmt.sbprintf(sb, " %s ", op)
        write_expr_for_lane(e, kind.right, lane, result_shape.size)
        strings.write_byte(sb, ')')
    }
    strings.write_byte(sb, ')')
}

write_expr_for_lane :: proc(e: ^Emitter, handle: ir.Expr_Handle, lane: int, size: u8) {
    expr := &e.m.expressions[int(handle)]
    shape, ok := get_type_shape(e.m, expr.ty)
    if ok && shape.kind == .Vector {
        strings.write_byte(e.sb, '(')
        // Parenthesize vector expression before selecting a component.
        write_expr(e, handle)
        strings.write_byte(e.sb, ')')
        write_component_access(e.sb, lane)
    } else {
        _ = size
        write_expr(e, handle)
    }
}

emit_select_expr :: proc(e: ^Emitter, kind: ir.Expr_Select, result_ty: ir.Type_Handle) {
    sb := e.sb
    cond_expr := &e.m.expressions[int(kind.condition)]
    cond_shape, cond_ok := get_type_shape(e.m, cond_expr.ty)
    result_shape, result_ok := get_type_shape(e.m, result_ty)
    if !result_ok {
        emit_unsupported(e, e.ep.span, "select with unsupported aggregate type in GLSL ES 3.00")
        return
    }
    if !cond_ok || cond_shape.kind == .Scalar {
        strings.write_byte(sb, '(')
        write_expr(e, kind.condition)
        strings.write_string(sb, " ? ")
        write_expr(e, kind.accept)
        strings.write_string(sb, " : ")
        write_expr(e, kind.reject)
        strings.write_byte(sb, ')')
        return
    }
    if cond_shape.kind == .Vector && result_shape.kind == .Vector {
        if result_shape.scalar == .F32 || result_shape.scalar == .F16 {
            strings.write_string(sb, "mix(")
            write_expr(e, kind.reject)
            strings.write_string(sb, ", ")
            write_expr(e, kind.accept)
            strings.write_string(sb, ", ")
            write_expr(e, kind.condition)
            strings.write_byte(sb, ')')
            return
        }
        write_shape_type_name(sb, result_shape, result_shape.scalar)
        strings.write_byte(sb, '(')
        for lane in 0 ..< int(result_shape.size) {
            if lane > 0 {
                strings.write_string(sb, ", ")
            }
            strings.write_byte(sb, '(')
            write_expr_for_lane(e, kind.condition, lane, result_shape.size)
            strings.write_string(sb, " ? ")
            write_expr_for_lane(e, kind.accept, lane, result_shape.size)
            strings.write_string(sb, " : ")
            write_expr_for_lane(e, kind.reject, lane, result_shape.size)
            strings.write_byte(sb, ')')
        }
        strings.write_byte(sb, ')')
        return
    }
    strings.write_byte(sb, '(')
    write_expr(e, kind.condition)
    strings.write_string(sb, " ? ")
    write_expr(e, kind.accept)
    strings.write_string(sb, " : ")
    write_expr(e, kind.reject)
    strings.write_byte(sb, ')')
}

emit_as_expr :: proc(e: ^Emitter, kind: ir.Expr_As, result_ty: ir.Type_Handle) {
    sb := e.sb
    operand_expr := &e.m.expressions[int(kind.expr)]
    src_shape, src_ok := get_type_shape(e.m, operand_expr.ty)
    dst_shape, dst_ok := get_type_shape(e.m, result_ty)
    if !src_ok || !dst_ok {
        write_expr(e, kind.expr)
        return
    }
    if src_shape.kind == dst_shape.kind &&
       src_shape.size == dst_shape.size &&
       src_shape.columns == dst_shape.columns &&
       src_shape.rows == dst_shape.rows &&
       src_shape.scalar == dst_shape.scalar {
        write_expr(e, kind.expr)
        return
    }
    if src_shape.kind == .Matrix || dst_shape.kind == .Matrix {
        write_shape_type_name(sb, dst_shape, dst_shape.scalar)
        strings.write_byte(sb, '(')
        write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
        return
    }
    if dst_shape.scalar == .Bool {
        if src_shape.scalar == .Bool {
            write_expr(e, kind.expr)
            return
        }
        if src_shape.kind == .Scalar {
            strings.write_byte(sb, '(')
            write_expr(e, kind.expr)
            strings.write_string(sb, " != ")
            write_scalar_literal(sb, src_shape.scalar, scalar_zero_value(src_shape.scalar))
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "notEqual(")
            write_expr(e, kind.expr)
            strings.write_string(sb, ", ")
            write_shape_type_name(sb, src_shape, src_shape.scalar)
            strings.write_byte(sb, '(')
            write_scalar_literal(sb, src_shape.scalar, scalar_zero_value(src_shape.scalar))
            strings.write_string(sb, "))")
        }
        return
    }
    if src_shape.scalar == .Bool {
        write_shape_type_name(sb, dst_shape, dst_shape.scalar)
        strings.write_byte(sb, '(')
        write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
        return
    }
    write_shape_type_name(sb, dst_shape, dst_shape.scalar)
    strings.write_byte(sb, '(')
    write_expr(e, kind.expr)
    strings.write_byte(sb, ')')
}

emit_bitcast_expr :: proc(e: ^Emitter, kind: ir.Expr_Bitcast, result_ty: ir.Type_Handle) {
    sb := e.sb
    operand_expr := &e.m.expressions[int(kind.expr)]
    src_shape, src_ok := get_type_shape(e.m, operand_expr.ty)
    dst_shape, dst_ok := get_type_shape(e.m, result_ty)
    if !src_ok ||
       !dst_ok ||
       src_shape.kind == .Matrix ||
       dst_shape.kind == .Matrix ||
       src_shape.size != dst_shape.size ||
       src_shape.kind != dst_shape.kind {
        emit_unsupported(e, e.ep.span, "GLSL ES 3.00 does not support this bitcast")
        return
    }
    if src_shape.scalar == dst_shape.scalar {
        write_expr(e, kind.expr)
        return
    }
    name := ""
    constructor := false
    #partial switch src_shape.scalar {
    case .F32:
        if dst_shape.scalar == .I32 {
            name = "floatBitsToInt"
        } else if dst_shape.scalar == .U32 {
            name = "floatBitsToUint"
        }
    case .I32:
        if dst_shape.scalar == .F32 {
            name = "intBitsToFloat"
        } else if dst_shape.scalar == .U32 {
            constructor = true
        }
    case .U32:
        if dst_shape.scalar == .F32 {
            name = "uintBitsToFloat"
        } else if dst_shape.scalar == .I32 {
            constructor = true
        }
    }
    if constructor {
        write_shape_type_name(sb, dst_shape, dst_shape.scalar)
        strings.write_byte(sb, '(')
        write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
        return
    }
    if len(name) == 0 {
        emit_unsupported(e, e.ep.span, "GLSL ES 3.00 does not support this bitcast")
        return
    }
    strings.write_string(sb, name)
    strings.write_byte(sb, '(')
    write_expr(e, kind.expr)
    strings.write_byte(sb, ')')
}

write_math_call :: proc(e: ^Emitter, name: string, args: []ir.Expr_Handle) {
    sb := e.sb
    strings.write_string(sb, name)
    strings.write_byte(sb, '(')
    for arg, i in args {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        write_expr(e, arg)
    }
    strings.write_byte(sb, ')')
}

write_call_arg_handles :: proc(e: ^Emitter, args: []ir.Expr_Handle) {
    sb := e.sb
    for arg, i in args {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        write_expr(e, arg)
    }
}

emit_math_expr :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Math,
    result_ty: ir.Type_Handle,
) {
    sb := e.sb
    if kind.fun == .Frexp {
        strings.write_string(sb, frexp_helper_name(result_ty))
        strings.write_byte(sb, '(')
        if len(kind.args) > 0 {
            write_expr(e, kind.args[0])
        }
        strings.write_byte(sb, ')')
        return
    }
    if kind.fun == .Modf {
        strings.write_string(sb, modf_helper_name(result_ty))
        strings.write_byte(sb, '(')
        if len(kind.args) > 0 {
            write_expr(e, kind.args[0])
        }
        strings.write_byte(sb, ')')
        return
    }
    res_shape, res_ok := get_type_shape(e.m, result_ty)
    if !res_ok {
        emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "math builtin on unsupported result type in GLSL ES 3.00",
        )
        return
    }
    arg0 := len(kind.args) > 0 ? kind.args[0] : ir.Expr_Handle(0)
    arg1 := len(kind.args) > 1 ? kind.args[1] : ir.Expr_Handle(0)
    arg2 := len(kind.args) > 2 ? kind.args[2] : ir.Expr_Handle(0)
    arg3 := len(kind.args) > 3 ? kind.args[3] : ir.Expr_Handle(0)
    scalar := res_shape.scalar

    switch kind.fun {
    case .Acos:
        write_math_call(e, "acos", kind.args[:1])
    case .Acosh:
        write_math_call(e, "acosh", kind.args[:1])
    case .Asin:
        write_math_call(e, "asin", kind.args[:1])
    case .Asinh:
        write_math_call(e, "asinh", kind.args[:1])
    case .Atan:
        write_math_call(e, "atan", kind.args[:1])
    case .Atanh:
        write_math_call(e, "atanh", kind.args[:1])
    case .Atan2:
        write_math_call(e, "atan", kind.args[:2])
    case .Ceil:
        write_math_call(e, "ceil", kind.args[:1])
    case .Cos:
        write_math_call(e, "cos", kind.args[:1])
    case .Cosh:
        write_math_call(e, "cosh", kind.args[:1])
    case .Degrees:
        write_math_call(e, "degrees", kind.args[:1])
    case .Exp:
        write_math_call(e, "exp", kind.args[:1])
    case .Exp2:
        write_math_call(e, "exp2", kind.args[:1])
    case .Floor:
        write_math_call(e, "floor", kind.args[:1])
    case .Fract:
        write_math_call(e, "fract", kind.args[:1])
    case .Inverse_Sqrt:
        write_math_call(e, "inversesqrt", kind.args[:1])
    case .Log:
        write_math_call(e, "log", kind.args[:1])
    case .Log2:
        write_math_call(e, "log2", kind.args[:1])
    case .Radians:
        write_math_call(e, "radians", kind.args[:1])
    case .Round:
        write_math_call(e, "roundEven", kind.args[:1])
    case .Sin:
        write_math_call(e, "sin", kind.args[:1])
    case .Sinh:
        write_math_call(e, "sinh", kind.args[:1])
    case .Sqrt:
        write_math_call(e, "sqrt", kind.args[:1])
    case .Tan:
        write_math_call(e, "tan", kind.args[:1])
    case .Tanh:
        write_math_call(e, "tanh", kind.args[:1])
    case .Trunc:
        write_math_call(e, "trunc", kind.args[:1])
    case .Pow:
        write_math_call(e, "pow", kind.args[:2])
    case .Step:
        write_math_call(e, "step", kind.args[:2])
    case .Smooth_Step:
        write_math_call(e, "smoothstep", kind.args[:3])
    case .Fma:
        strings.write_byte(sb, '(')
        write_expr(e, arg0)
        strings.write_string(sb, " * ")
        write_expr(e, arg1)
        strings.write_string(sb, " + ")
        write_expr(e, arg2)
        strings.write_byte(sb, ')')
    case .Ldexp:
        exp_shape, exp_ok := get_type_shape(e.m, e.m.expressions[int(arg1)].ty)
        strings.write_byte(sb, '(')
        write_expr(e, arg0)
        strings.write_string(sb, " * exp2(")
        if exp_ok && exp_shape.kind == .Vector {
            fmt.sbprintf(sb, "vec%d(", exp_shape.size)
            write_expr(e, arg1)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "float(")
            write_expr(e, arg1)
            strings.write_byte(sb, ')')
        }
        strings.write_string(sb, "))")
    case .Mix:
        strings.write_string(sb, "mix(")
        write_expr(e, arg0)
        strings.write_string(sb, ", ")
        write_expr(e, arg1)
        strings.write_string(sb, ", ")
        scale_shape, scale_ok := get_type_shape(e.m, e.m.expressions[int(arg2)].ty)
        if res_shape.kind == .Vector && scale_ok && scale_shape.kind == .Scalar {
            write_shape_type_name(sb, res_shape, res_shape.scalar)
            strings.write_byte(sb, '(')
            write_expr(e, arg2)
            strings.write_byte(sb, ')')
        } else {
            write_expr(e, arg2)
        }
        strings.write_byte(sb, ')')
    case .Saturate:
        strings.write_string(sb, "clamp(")
        write_expr(e, arg0)
        strings.write_string(sb, ", ")
        write_zero_value(e, sb, result_ty)
        strings.write_string(sb, ", ")
        write_ones_value(sb, res_shape, scalar)
        strings.write_byte(sb, ')')
    case .Abs:
        if scalar == .U32 {
            write_expr(e, arg0)
        } else {
            write_math_call(e, "abs", kind.args[:1])
        }
    case .Sign:
        if scalar == .U32 {
            strings.write_string(sb, "min(")
            write_expr(e, arg0)
            strings.write_string(sb, ", ")
            write_ones_value(sb, res_shape, .U32)
            strings.write_byte(sb, ')')
        } else {
            write_math_call(e, "sign", kind.args[:1])
        }
    case .Clamp:
        if scalar == .F32 || scalar == .F16 {
            write_math_call(e, "clamp", kind.args[:3])
        } else {
            strings.write_string(sb, "min(max(")
            write_expr(e, arg0)
            strings.write_string(sb, ", ")
            write_expr(e, arg1)
            strings.write_string(sb, "), ")
            write_expr(e, arg2)
            strings.write_byte(sb, ')')
        }
    case .Max:
        write_math_call(e, "max", kind.args[:2])
    case .Min:
        write_math_call(e, "min", kind.args[:2])
    case .Dot:
        arg0_shape, arg0_ok := get_type_shape(e.m, e.m.expressions[int(arg0)].ty)
        if arg0_ok && arg0_shape.kind == .Vector && arg0_shape.scalar != .F32 {
            // Integer dot product polyfill.
            strings.write_byte(sb, '(')
            for lane in 0 ..< int(arg0_shape.size) {
                if lane > 0 {
                    strings.write_string(sb, " + ")
                }
                strings.write_byte(sb, '(')
                write_expr_for_lane(e, arg0, lane, arg0_shape.size)
                strings.write_string(sb, " * ")
                write_expr_for_lane(e, arg1, lane, arg0_shape.size)
                strings.write_byte(sb, ')')
            }
            strings.write_byte(sb, ')')
        } else {
            write_math_call(e, "dot", kind.args[:2])
        }
    case .Dot4_I8_Packed:
        write_math_call(e, "oda_dot4_i8_packed", kind.args[:2])
    case .Dot4_U8_Packed:
        write_math_call(e, "oda_dot4_u8_packed", kind.args[:2])
    case .Cross:
        write_math_call(e, "cross", kind.args[:2])
    case .Length:
        write_math_call(e, "length", kind.args[:1])
    case .Distance:
        write_math_call(e, "distance", kind.args[:2])
    case .Normalize:
        write_math_call(e, "normalize", kind.args[:1])
    case .Reflect:
        write_math_call(e, "reflect", kind.args[:2])
    case .Refract:
        write_math_call(e, "refract", kind.args[:3])
    case .Face_Forward:
        write_math_call(e, "faceforward", kind.args[:3])
    case .Determinant:
        write_math_call(e, "determinant", kind.args[:1])
    case .Transpose:
        write_math_call(e, "transpose", kind.args[:1])
    case .Quantize_To_F16:
        emit_quantize_to_f16(e, arg0, res_shape)
    case .Count_One_Bits:
        write_math_call(e, "oda_bit_count", kind.args[:1])
    case .Reverse_Bits:
        write_math_call(e, "oda_reverse_bits", kind.args[:1])
    case .Count_Trailing_Zeros:
        emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .Count_Leading_Zeros:
        emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .First_Trailing_Bit:
        emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .First_Leading_Bit:
        emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .Extract_Bits:
        strings.write_string(sb, "oda_bitfield_extract(")
        write_expr(e, arg0)
        strings.write_string(sb, ", int(min(")
        write_expr(e, arg1)
        strings.write_string(sb, ", 32u)), int(min(")
        write_expr(e, arg2)
        strings.write_string(sb, ", 32u)))")
    case .Insert_Bits:
        strings.write_string(sb, "oda_bitfield_insert(")
        write_expr(e, arg0)
        strings.write_string(sb, ", ")
        write_expr(e, arg1)
        strings.write_string(sb, ", int(min(")
        write_expr(e, arg2)
        strings.write_string(sb, ", 32u)), int(min(")
        write_expr(e, arg3)
        strings.write_string(sb, ", 32u)))")
    case .Pack4x8_Snorm:
        write_math_call(e, "oda_pack_snorm4x8", kind.args[:1])
    case .Pack4x8_Unorm:
        write_math_call(e, "oda_pack_unorm4x8", kind.args[:1])
    case .Unpack4x8_Snorm:
        write_math_call(e, "oda_unpack_snorm4x8", kind.args[:1])
    case .Unpack4x8_Unorm:
        write_math_call(e, "oda_unpack_unorm4x8", kind.args[:1])
    case .Pack2x16_Snorm:
        write_math_call(e, "packSnorm2x16", kind.args[:1])
    case .Pack2x16_Unorm:
        write_math_call(e, "packUnorm2x16", kind.args[:1])
    case .Pack2x16_Float:
        write_math_call(e, "packHalf2x16", kind.args[:1])
    case .Unpack2x16_Snorm:
        write_math_call(e, "unpackSnorm2x16", kind.args[:1])
    case .Unpack2x16_Unorm:
        write_math_call(e, "unpackUnorm2x16", kind.args[:1])
    case .Unpack2x16_Float:
        write_math_call(e, "unpackHalf2x16", kind.args[:1])
    case .Frexp, .Modf:
    // Handled above.
    }
}

emit_count_zeros_or_bits :: proc(
    e: ^Emitter,
    kind: ir.Expr_Math,
    res_shape: Type_Shape,
    arg0: ir.Expr_Handle,
    result_ty: ir.Type_Handle,
) {
    sb := e.sb
    // Helper calls return signed ints; wrap them into the WGSL result shape
    // when that result is unsigned.
    wrap_unsigned := res_shape.scalar == .U32
    call_name: string
    #partial switch kind.fun {
    case .Count_Trailing_Zeros:
        call_name = "oda_ctz_u"
    case .Count_Leading_Zeros:
        call_name = "oda_clz_u"
    case .First_Trailing_Bit:
        call_name = "oda_find_lsb_u"
    case .First_Leading_Bit:
        call_name = "oda_find_msb_u"
    case:
        call_name = "oda_find_lsb_u"
    }
    if wrap_unsigned {
        write_shape_constructor_prefix(sb, res_shape, .U32)
    }
    strings.write_string(sb, call_name)
    strings.write_byte(sb, '(')
    write_arg_as_uint_shape(e, arg0, res_shape)
    strings.write_byte(sb, ')')
    if wrap_unsigned {
        strings.write_byte(sb, ')')
    }
    _ = result_ty
}

write_arg_as_uint_shape :: proc(e: ^Emitter, handle: ir.Expr_Handle, shape: Type_Shape) {
    sb := e.sb
    expr := &e.m.expressions[int(handle)]
    arg_shape, ok := get_type_shape(e.m, expr.ty)
    if ok && arg_shape.kind == shape.kind && arg_shape.scalar == .U32 {
        write_expr(e, handle)
        return
    }
    write_shape_constructor_prefix(sb, shape, .U32)
    write_expr(e, handle)
    strings.write_byte(sb, ')')
}

emit_quantize_to_f16 :: proc(e: ^Emitter, arg: ir.Expr_Handle, shape: Type_Shape) {
    sb := e.sb
    switch shape.kind {
    case .Scalar:
        strings.write_string(sb, "unpackHalf2x16(packHalf2x16(vec2(")
        write_expr(e, arg)
        strings.write_string(sb, "))).x")
    case .Vector:
        if shape.size == 2 {
            strings.write_string(sb, "unpackHalf2x16(packHalf2x16(")
            write_expr(e, arg)
            strings.write_string(sb, "))")
        } else if shape.size == 3 {
            strings.write_string(sb, "vec3(unpackHalf2x16(packHalf2x16((")
            write_expr(e, arg)
            strings.write_string(sb, ").xy)), unpackHalf2x16(packHalf2x16((")
            write_expr(e, arg)
            strings.write_string(sb, ").zz)).x)")
        } else {
            strings.write_string(sb, "vec4(unpackHalf2x16(packHalf2x16((")
            write_expr(e, arg)
            strings.write_string(sb, ").xy)), unpackHalf2x16(packHalf2x16((")
            write_expr(e, arg)
            strings.write_string(sb, ").zw)))")
        }
    case .Matrix, .Other:
        emit_unsupported(e, e.ep.span, "unsupported quantizeToF16 shape")
    }
}

// -----------------------------------------------------------------------------
// Textures
// -----------------------------------------------------------------------------

resolve_image_origin :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> Sampler_Source {
    ctx := Scan_Ctx {
        e     = e,
        fn    = e.cur_fn,
        fn_id = e.cur_fn_id,
    }
    return resolve_handle_origin(&ctx, handle)
}

write_image_sampler_operand :: proc(e: ^Emitter, image_handle: ir.Expr_Handle) -> bool {
    sb := e.sb
    origin := resolve_image_origin(e, image_handle)
    switch origin.kind {
    case .Global:
        name, ok := e.texture_sampler_name[origin.global]
        if !ok {
            emit_error(
                e,
                e.m.expressions[int(image_handle)].span,
                "internal error: missing combined sampler uniform",
            )
            return false
        }
        strings.write_string(sb, name)
        return true
    case .Param:
        if int(origin.param) < len(e.cur_arg_names) &&
           len(e.cur_arg_names[int(origin.param)]) > 0 {
            strings.write_string(sb, e.cur_arg_names[int(origin.param)])
            return true
        }
        emit_error(e, e.m.expressions[int(image_handle)].span, "invalid texture parameter")
        return false
    case .None:
        emit_error(
            e,
            e.m.expressions[int(image_handle)].span,
            "texture operand is not a texture handle",
        )
        return false
    }
    return false
}

write_image_array_index_float :: proc(e: ^Emitter, handle: ir.Expr_Handle) {
    strings.write_string(e.sb, "float(")
    write_expr(e, handle)
    strings.write_byte(e.sb, ')')
}

emit_image_sample_expr :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Image_Sample,
    result_ty: ir.Type_Handle,
) {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir.type_get(e.m, image_expr.ty).inner.(ir.Image_Type)
    if !is_image {
        emit_error(e, e.m.expressions[int(handle)].span, "textureSample operand is not a texture")
        return
    }
    _ = result_ty
    is_depth := image.class == .Depth
    has_depth_ref := kind.depth_ref != nil
    is_compare := is_depth && has_depth_ref

    // Determine the base function and any level-specific arguments.
    level_kind: ir.Sample_Level = kind.level

    has_offset := kind.offset != nil
    workaround_shadow_lod := false
    if is_compare && (image.dimension == .D2_Array || image.dimension == .Cube) {
        #partial switch l in level_kind {
        case ir.Sample_Zero, ir.Sample_Base_Clamp:
            workaround_shadow_lod = true
        case ir.Sample_One:
            emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "GLSL ES 3.00 does not support explicit LOD sampling of shadow array/cube textures",
            )
            return
        case ir.Sample_Exact:
            level_is_zero := false
            if value, ok := eval_const_scalar_expr(e.m, l.expr); ok {
                if f, f_ok := scalar_value_as_f64(value); f_ok && f == 0.0 {
                    level_is_zero = true
                }
            }
            if level_is_zero {
                workaround_shadow_lod = true
            } else {
                emit_unsupported(
                    e,
                    e.m.expressions[int(handle)].span,
                    "GLSL ES 3.00 does not support explicit LOD sampling of shadow array/cube textures",
                )
                return
            }
        case:
        }
    }
    if has_offset && is_compare && image.dimension == .D2_Array {
        emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "GLSL ES 3.00 does not support texture offsets on 2D array shadow textures",
        )
        return
    }

    base_name: string
    #partial switch l in level_kind {
    case ir.Sample_Auto:
        base_name = "texture"
    case ir.Sample_Bias:
        base_name = "texture"
    case ir.Sample_Gradient:
        base_name = "textureGrad"
    case ir.Sample_Zero, ir.Sample_One, ir.Sample_Base_Clamp, ir.Sample_Exact:
        if workaround_shadow_lod {
            base_name = "textureGrad"
        } else {
            base_name = "textureLod"
        }
    }
    if has_offset {
        if base_name == "texture" {
            base_name = "textureOffset"
        } else if base_name == "textureLod" {
            base_name = "textureLodOffset"
        } else if base_name == "textureGrad" {
            base_name = "textureGradOffset"
        }
    }

    wrapped_depth := is_depth && !is_compare
    if wrapped_depth {
        strings.write_byte(sb, '(')
    }
    strings.write_string(sb, base_name)
    strings.write_byte(sb, '(')
    if !write_image_sampler_operand(e, kind.image) {
        return
    }
    strings.write_string(sb, ", ")

    // Coordinate vector, including array layer and compare reference where
    // required by GLSL.
    coord_shape, coord_ok := get_type_shape(e.m, e.m.expressions[int(kind.coordinate)].ty)
    coord_dims: int = 2
    #partial switch image.dimension {
    case .D2, .D2_Array:
        coord_dims = 2
    case .D3, .Cube, .Cube_Array:
        coord_dims = 3
    case .D1, .D2_Multisampled:
        coord_dims = 2
    }
    _ = coord_shape
    _ = coord_ok
    coord_components := coord_dims
    has_array := kind.array_index != nil
    if has_array {
        coord_components += 1
    }
    merge_compare_ref := is_compare && coord_components < 4
    if merge_compare_ref {
        coord_components += 1
    }
    if coord_components > 1 {
        fmt.sbprintf(sb, "vec%d(", coord_components)
    }
    write_expr(e, kind.coordinate)
    if has_array {
        if idx, has := kind.array_index.?; has {
            strings.write_string(sb, ", ")
            write_image_array_index_float(e, idx)
        }
    }
    if merge_compare_ref {
        if dref, has := kind.depth_ref.?; has {
            strings.write_string(sb, ", ")
            write_expr(e, dref)
        }
    }
    if coord_components > 1 {
        strings.write_byte(sb, ')')
    }
    if is_compare && !merge_compare_ref {
        if dref, has := kind.depth_ref.?; has {
            strings.write_string(sb, ", ")
            write_expr(e, dref)
        }
    }

    // Level-specific arguments.
    offset_handle, has_offset_value := kind.offset.?
    #partial switch l in level_kind {
    case ir.Sample_Auto:
        if has_offset_value {
            strings.write_string(sb, ", ")
            write_expr(e, offset_handle)
        }
    case ir.Sample_Bias:
        if has_offset_value {
            strings.write_string(sb, ", ")
            write_expr(e, offset_handle)
        }
        strings.write_string(sb, ", ")
        write_expr(e, l.expr)
    case ir.Sample_Zero, ir.Sample_Base_Clamp:
        if workaround_shadow_lod {
            grad_dim := image.dimension == .Cube ? 3 : 2
            fmt.sbprintf(sb, ", vec%d(0.0), vec%d(0.0)", grad_dim, grad_dim)
        } else {
            strings.write_string(sb, ", 0.0")
        }
        if has_offset_value {
            strings.write_string(sb, ", ")
            write_expr(e, offset_handle)
        }
    case ir.Sample_One:
        strings.write_string(sb, ", 1.0")
        if has_offset_value {
            strings.write_string(sb, ", ")
            write_expr(e, offset_handle)
        }
    case ir.Sample_Exact:
        if workaround_shadow_lod {
            grad_dim := image.dimension == .Cube ? 3 : 2
            fmt.sbprintf(sb, ", vec%d(0.0), vec%d(0.0)", grad_dim, grad_dim)
        } else {
            strings.write_string(sb, ", ")
            if image.class == .Depth {
                strings.write_string(sb, "float(")
                write_expr(e, l.expr)
                strings.write_byte(sb, ')')
            } else {
                write_expr(e, l.expr)
            }
        }
        if has_offset_value {
            strings.write_string(sb, ", ")
            write_expr(e, offset_handle)
        }
    case ir.Sample_Gradient:
        strings.write_string(sb, ", ")
        write_expr(e, l.dx)
        strings.write_string(sb, ", ")
        write_expr(e, l.dy)
        if has_offset_value {
            strings.write_string(sb, ", ")
            write_expr(e, offset_handle)
        }
    }
    strings.write_byte(sb, ')')
    if wrapped_depth {
        strings.write_string(sb, ").x")
    }
}

emit_image_load_expr :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Image_Load,
    result_ty: ir.Type_Handle,
) {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir.type_get(e.m, image_expr.ty).inner.(ir.Image_Type)
    if !is_image {
        emit_error(e, e.m.expressions[int(handle)].span, "textureLoad operand is not a texture")
        return
    }
    _ = result_ty
    if image.class == .Storage {
        emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "GLSL ES 3.00 (WebGL2) does not support storage textures",
        )
        return
    }
    if image.dimension == .D2_Multisampled ||
       image.dimension == .D1 ||
       image.dimension == .Cube ||
       image.dimension == .Cube_Array {
        emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "GLSL ES 3.00 does not support textureLoad for this texture dimension",
        )
        return
    }
    wrapped_depth := image.class == .Depth
    if wrapped_depth {
        strings.write_byte(sb, '(')
    }
    strings.write_string(sb, "texelFetch(")
    if !write_image_sampler_operand(e, kind.image) {
        return
    }
    strings.write_string(sb, ", ")

    coord_shape, coord_ok := get_type_shape(e.m, e.m.expressions[int(kind.coordinate)].ty)
    coord_size: u8 = 2
    #partial switch image.dimension {
    case .D2_Array:
        coord_size = 3
    case .D3:
        coord_size = 3
    case .D2, .D2_Multisampled:
        coord_size = 2
    }
    _ = coord_shape
    _ = coord_ok
    fmt.sbprintf(sb, "ivec%d(", coord_size)
    if image.dimension == .D2_Array {
        strings.write_string(sb, "ivec2(")
        write_expr(e, kind.coordinate)
        strings.write_string(sb, "), int(")
        if idx, has := kind.array_index.?; has {
            write_expr(e, idx)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_byte(sb, ')')
    } else {
        write_expr(e, kind.coordinate)
    }
    strings.write_string(sb, "), ")
    level_text := false
    if level, has := kind.level.?; has {
        strings.write_string(sb, "int(")
        write_expr(e, level)
        strings.write_byte(sb, ')')
        level_text = true
    }
    if !level_text {
        strings.write_string(sb, "0")
    }
    strings.write_byte(sb, ')')
    if wrapped_depth {
        strings.write_string(sb, ").x")
    }
}

emit_image_query_expr :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Image_Query,
    result_ty: ir.Type_Handle,
) {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir.type_get(e.m, image_expr.ty).inner.(ir.Image_Type)
    if !is_image {
        emit_error(e, e.m.expressions[int(handle)].span, "texture query operand is not a texture")
        return
    }
    res_shape, res_ok := get_type_shape(e.m, result_ty)
    if !res_ok {
        emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "unsupported texture query result type",
        )
        return
    }
    switch kind.kind {
    case .Size:
        write_shape_constructor_prefix(sb, res_shape, .U32)
        strings.write_string(sb, "textureSize(")
        if !write_image_sampler_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, ", ")
        is_array := image.dimension == .D2_Array || image.dimension == .Cube_Array
        if level, has := kind.level.?; has {
            strings.write_string(sb, "int(")
            write_expr(e, level)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "0")
        }
        if is_array {
            strings.write_string(sb, ").xy)")
        } else {
            strings.write_string(sb, "))")
        }
    case .Layers:
        if image.dimension != .D2_Array && image.dimension != .Cube_Array {
            emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "textureNumLayers requires an array texture",
            )
            return
        }
        strings.write_string(sb, "uint(textureSize(")
        if !write_image_sampler_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, ", 0).z)")
    case .Levels, .Samples:
        emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "GLSL ES 3.00 (WebGL2) does not support textureNumLevels/textureNumSamples",
        )
    }
}

// End of expression emission.
