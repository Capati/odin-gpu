package hlslgen

import "core:fmt"
import "core:strings"

import ir "../../ir"

write_shape_type_name :: proc(sb: ^strings.Builder, shape: Type_Shape, scalar: ir.Scalar_Kind) {
    if shape.kind == .Matrix {
        _ = write_matrix_type_name(sb, shape.columns, shape.rows, scalar)
        return
    }
    if shape.kind == .Scalar {
        _ = write_scalar_type(sb, scalar)
        return
    }
    _ = write_vector_type_name(sb, scalar, shape.size)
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
    if !write_vector_type_name(sb, scalar, shape.size) {
        return
    }
    strings.write_byte(sb, '(')
    for i in 0 ..< int(shape.size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        write_scalar_literal(sb, scalar, value)
    }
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
                if ubo_index, found := e.ubo_by_global[kind.global];
                   found && !e.ubos[ubo_index].uses_block_repr {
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
            if !found || e.ubos[ubo_index].uses_block_repr {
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
    if !write_matrix_type_name(sb, info.mat.columns, info.mat.rows, info.mat.scalar) {
        return false
    }
    strings.write_byte(sb, '(')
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
    strings.write_string(sb, compose_ctor_name(ty))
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
    if g.address_space != .Uniform && g.address_space != .Immediate {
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

pointer_index_root_global :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
) -> (
    gh: ir.Global_Handle,
    ok: bool,
) {
    if int(handle) >= len(e.m.expressions) {
        return {}, false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        return kind.global, true
    case ir.Expr_Access:
        return pointer_index_root_global(e, kind.base)
    case ir.Expr_Access_Index:
        return pointer_index_root_global(e, kind.base)
    case ir.Expr_Load:
        return pointer_index_root_global(e, kind.pointer)
    }
    return {}, false
}

indexable_container_length :: proc(e: ^Emitter, ty: ir.Type_Handle) -> u32 {
    if int(ty) >= len(e.m.types) {
        return 0
    }
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Array_Type:
        count, ok := array_count(e.m, ty)
        return ok ? count : 0
    case ir.Vector_Type:
        return u32(inner.size)
    case ir.Matrix_Type:
        return u32(inner.columns)
    }
    return 0
}

pointer_index_needs_restriction :: proc(
    e: ^Emitter,
    base: ir.Expr_Handle,
    space: ir.Address_Space,
) -> bool {
    if !e.options.restrict_indexing {
        return false
    }
    switch space {
    case .Storage, .Handle:
        return false
    case .Uniform:
        root, ok := pointer_index_root_global(e, base)
        if !ok || int(root) >= len(e.m.globals) {
            return false
        }
        rb, has_binding := e.m.globals[int(root)].binding.?
        if !has_binding {
            return false
        }
        target, has_target := e.options.binding_map[rb]
        return has_target && target.restrict_indexing
    case .Function, .Private, .Work_Group, .Immediate:
        return true
    case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
        return false
    }
    return false
}

write_restricted_index :: proc(e: ^Emitter, index: ir.Expr_Handle, limit: u32, restrict: bool) {
    sb := e.sb
    if restrict && limit > 0 {
        strings.write_string(sb, "min(uint(")
        write_expr(e, index)
        fmt.sbprintf(sb, "), %du)", limit - 1)
    } else {
        write_expr(e, index)
    }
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
        case .Work_Group:
            strings.write_string(sb, e.global_names[kind.global])
            return true
        case .Storage:
            emit_error(e, expr.span, "internal error: storage lvalue emitted directly")
            return false
        case .Immediate:
            emit_unsupported(
                e,
                expr.span,
                "HLSL immediate variables are read-only and cannot be used as lvalues",
            )
            return false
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
                    "HLSL uniform matCx2 variables cannot be used as a single lvalue",
                )
                return false
            }
            if ubo.uses_block_repr {
                emit_unsupported(
                    e,
                    expr.span,
                    "HLSL uniform block variables cannot be used as lvalues",
                )
                return false
            }
            strings.write_string(sb, ubo.instance_name)
            return true
        case:
            emit_unsupported(e, expr.span, "unsupported global lvalue in HLSL")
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
                "HLSL uniform matCx2 members cannot be used as a single lvalue",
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
        emit_unsupported(e, expr.span, "unsupported member lvalue in HLSL")
        return false
    case ir.Expr_Access_Index:
        if info, ok := resolve_ubo_tight_matrix_ptr(e, kind.base); ok {
            if value, eval_ok := eval_const_i64(e.m, kind.index); eval_ok {
                return write_ubo_tight_column_lvalue(e, info, int(value))
            }
            emit_unsupported(
                e,
                expr.span,
                "dynamic indexing of a HLSL uniform matCx2 column cannot be used as an lvalue",
            )
            return false
        }
        base_expr := &e.m.expressions[int(kind.base)]
        base_limit: u32
        base_restrict := false
        if base_ptr, is_ptr := ir.type_get(e.m, base_expr.ty).inner.(ir.Pointer_Type); is_ptr {
            base_limit = indexable_container_length(e, base_ptr.base)
            base_restrict = pointer_index_needs_restriction(e, kind.base, base_ptr.address_space)
        }
        if !write_lvalue(e, kind.base) {
            return false
        }
        strings.write_byte(sb, '[')
        write_restricted_index(e, kind.index, base_limit, base_restrict)
        strings.write_byte(sb, ']')
        return !e.failed
    case ir.Expr_Load:
        return write_lvalue(e, kind.pointer)
    }
    emit_unsupported(e, expr.span, "expression is not assignable in the HLSL backend")
    return false
}

write_expr :: proc(e: ^Emitter, handle: ir.Expr_Handle) {
    if e.failed || int(handle) >= len(e.m.expressions) {
        if !e.failed {
            emit_error(e, {}, "expression handle out of range in HLSL backend")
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
            if name, ok := e.global_names[kind.global]; ok {
                strings.write_string(sb, name)
            } else {
                emit_error(e, expr.span, "internal error: missing handle global '%s'", g.name)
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
        if try_write_immediate_load(e, kind.pointer, expr.ty) {
            return
        }
        if try_write_storage_load(e, kind.pointer, expr.ty) {
            return
        }
        if try_write_workgroup_load(e, kind.pointer, expr.ty) {
            return
        }
        if try_write_ubo_block_load(e, kind.pointer, expr.ty) {
            return
        }
        if try_write_ubo_struct_load(e, kind.pointer) {
            return
        }
        if !try_write_ubo_tight_load(e, kind.pointer) {
            if !write_lvalue(e, kind.pointer) {
                return
            }
        }
    case ir.Expr_Access:
        if !write_lvalue(e, handle) {
            return
        }
    case ir.Expr_Access_Index:
        if !write_lvalue(e, handle) {
            return
        }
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
            emit_unsupported(e, expr.span, "unsupported value member access in HLSL")
        }
    case ir.Expr_Access_Index_Value:
        base_expr := &e.m.expressions[int(kind.base)]
        write_expr(e, kind.base)
        strings.write_byte(sb, '[')
        write_restricted_index(
            e,
            kind.index,
            indexable_container_length(e, base_expr.ty),
            e.options.restrict_indexing,
        )
        strings.write_byte(sb, ']')
    case ir.Expr_Swizzle:
        write_expr(e, kind.base)
        write_swizzle_components(sb, kind.components, kind.size)
    case ir.Expr_Splat:
        strings.write_byte(sb, '(')
        write_expr(e, kind.value)
        strings.write_string(sb, ").")
        shape, shape_ok := get_type_shape(e.m, expr.ty)
        if shape_ok && shape.kind == .Vector {
            letters := [4]u8{'x', 'x', 'x', 'x'}
            for i in 0 ..< int(shape.size) {
                strings.write_byte(sb, letters[i])
            }
        } else {
            strings.write_byte(sb, 'x')
        }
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
        name := "ddx"
        if kind.axis == .Width && (kind.control == .Coarse || kind.control == .Fine) {
            suffix := kind.control == .Coarse ? "_coarse" : "_fine"
            strings.write_string(sb, "(abs(ddx")
            strings.write_string(sb, suffix)
            strings.write_byte(sb, '(')
            write_expr(e, kind.expr)
            strings.write_string(sb, ") + abs(ddy")
            strings.write_string(sb, suffix)
            strings.write_byte(sb, '(')
            write_expr(e, kind.expr)
            strings.write_string(sb, ")))")
            return
        }
        switch kind.axis {
        case .X:
            name = "ddx"
        case .Y:
            name = "ddy"
        case .Width:
            name = "fwidth"
        }
        if kind.control == .Coarse {
            name = strings.concatenate({name, "_coarse"}, context.temp_allocator)
        } else if kind.control == .Fine {
            name = strings.concatenate({name, "_fine"}, context.temp_allocator)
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
        emit_unsupported(e, expr.span, "HLSL does not support arrayLength")
    case ir.Expr_Image_Sample:
        emit_image_sample_expr(e, handle, kind, expr.ty)
    case ir.Expr_Image_Load:
        emit_image_load_expr(e, handle, kind, expr.ty)
    case ir.Expr_Image_Query:
        emit_image_query_expr(e, handle, kind, expr.ty)
    case ir.Expr_Atomic_Result:
        if name, ok := e.call_results[handle]; ok {
            strings.write_string(sb, name)
        } else {
            emit_error(e, expr.span, "atomic result used before atomic statement")
        }
    case ir.Expr_Workgroup_Uniform_Load:
        emit_workgroup_uniform_load_expr(e, handle, kind, expr.ty)
    case ir.Expr_Image_Gather:
        emit_image_gather_expr(e, handle, kind, expr.ty)
    case ir.Expr_Subgroup_Collective,
         ir.Expr_Subgroup_Ballot,
         ir.Expr_Subgroup_Elect,
         ir.Expr_Subgroup_Gather:
        emit_unsupported(e, expr.span, "HLSL backend does not support subgroup operations")
    }
}

emit_workgroup_uniform_load_expr :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Workgroup_Uniform_Load,
    result_ty: ir.Type_Handle,
) {
    span := e.m.expressions[int(handle)].span
    if e.hoist == nil {
        emit_unsupported(e, span, "workgroupUniformLoad requires a statement context in HLSL")
        return
    }
    if int(kind.pointer) >= len(e.m.expressions) {
        emit_error(e, span, "invalid workgroupUniformLoad pointer expression")
        return
    }
    ptr_ty := e.m.expressions[int(kind.pointer)].ty
    ptr, is_ptr := ir.type_get(e.m, ptr_ty).inner.(ir.Pointer_Type)
    if !is_ptr || ptr.address_space != .Work_Group {
        emit_unsupported(e, span, "HLSL workgroupUniformLoad requires a workgroup pointer")
        return
    }
    workgroup_offset := ""
    if e.workgroup_flat {
        off, off_ok := workgroup_offset_text(e, kind.pointer)
        if !off_ok {
            emit_unsupported(
                e,
                span,
                "HLSL cannot compute the workgroup memory offset for workgroupUniformLoad",
            )
            return
        }
        workgroup_offset = off
    }
    result_sb := e.sb
    e.sb = e.hoist
    defer e.sb = result_sb
    sb := e.sb
    indent := e.cur_indent

    temp := fresh_temp(e, "oda_wgload_")
    write_indent_n(sb, indent)
    strings.write_string(sb, "GroupMemoryBarrierWithGroupSync();\n")
    atomic, is_atomic := ir.type_get(e.m, ptr.base).inner.(ir.Atomic_Type)
    if is_atomic {
        if atomic.scalar != .I32 && atomic.scalar != .U32 {
            emit_unsupported(
                e,
                span,
                "HLSL workgroupUniformLoad only supports i32 and u32 atomics",
            )
            return
        }
        zero_text := atomic_zero_literal(atomic.scalar)
        write_indent_n(sb, indent)
        if !write_scalar_type(sb, atomic.scalar) {
            return
        }
        fmt.sbprintf(sb, " %s = %s;\n", temp, zero_text)
        write_indent_n(sb, indent)
        strings.write_string(sb, "InterlockedOr(")
        if e.workgroup_flat {
            fmt.sbprintf(sb, "oda_wg_mem[((%s) >> 2u)]", workgroup_offset)
        } else if !write_lvalue(e, kind.pointer) {
            return
        }
        fmt.sbprintf(sb, ", %s, %s);\n", zero_text, temp)
    } else {
        write_indent_n(sb, indent)
        if !write_type_decl(e, sb, result_ty, temp) {
            return
        }
        strings.write_string(sb, " = ")
        if e.workgroup_flat {
            if !write_workgroup_load_value(e, result_ty, workgroup_offset) {
                emit_unsupported(e, span, "HLSL cannot load this type from workgroup memory")
                return
            }
        } else if !write_lvalue(e, kind.pointer) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    write_indent_n(sb, indent)
    strings.write_string(sb, "GroupMemoryBarrierWithGroupSync();\n")
    if e.failed {
        return
    }
    e.call_results[handle] = temp
    strings.write_string(result_sb, temp)
}

emit_compose_expr :: proc(e: ^Emitter, kind: ir.Expr_Compose, result_ty: ir.Type_Handle) {
    sb := e.sb
    if int(result_ty) >= len(e.m.types) {
        emit_error(e, e.ep.span, "invalid compose result type")
        return
    }
    inner := ir.type_get(e.m, result_ty).inner
    #partial switch t in inner {
    case ir.Scalar_Type:
        if len(kind.components) > 0 {
            write_expr(e, kind.components[0])
        } else {
            write_zero_scalar(sb, t.kind)
        }
        return
    case ir.Vector_Type:
        if len(kind.components) == 1 {
            comp_shape, comp_ok := get_type_shape(e.m, e.m.expressions[int(kind.components[0])].ty)
            if comp_ok && comp_shape.kind == .Scalar {
                strings.write_byte(sb, '(')
                write_expr(e, kind.components[0])
                strings.write_string(sb, ").")
                for _ in 0 ..< int(t.size) {
                    strings.write_byte(sb, 'x')
                }
                return
            }
        }
        if !write_vector_type_name(sb, t.scalar, t.size) {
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
    case ir.Matrix_Type:
        cols := int(t.columns)
        rows := int(t.rows)
        all_scalars := len(kind.components) == cols * rows
        if all_scalars {
            for comp in kind.components {
                cs, cok := get_type_shape(e.m, e.m.expressions[int(comp)].ty)
                if !cok || cs.kind != .Scalar {
                    all_scalars = false
                    break
                }
            }
        }
        if !write_matrix_type_name(sb, t.columns, t.rows, t.scalar) {
            return
        }
        strings.write_byte(sb, '(')
        if all_scalars {
            for c in 0 ..< cols {
                if c > 0 {
                    strings.write_string(sb, ", ")
                }
                if !write_vector_type_name(sb, t.scalar, t.rows) {
                    return
                }
                strings.write_byte(sb, '(')
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    write_expr(e, kind.components[c * rows + r])
                }
                strings.write_byte(sb, ')')
            }
        } else if len(kind.components) == 1 {
            comp := kind.components[0]
            for c in 0 ..< cols {
                if c > 0 {
                    strings.write_string(sb, ", ")
                }
                if !write_vector_type_name(sb, t.scalar, t.rows) {
                    return
                }
                strings.write_byte(sb, '(')
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    strings.write_byte(sb, '(')
                    write_expr(e, comp)
                    strings.write_string(sb, ").")
                    for _ in 0 ..< rows {
                        strings.write_byte(sb, 'x')
                    }
                }
                strings.write_byte(sb, ')')
            }
        } else if len(kind.components) == cols {
            for comp, i in kind.components {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                write_expr(e, comp)
            }
        } else {
            for comp, i in kind.components {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                write_expr(e, comp)
            }
        }
        strings.write_byte(sb, ')')
        return
    case ir.Struct_Type:
        strings.write_string(sb, compose_ctor_name(result_ty))
        strings.write_byte(sb, '(')
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            write_expr(e, comp)
        }
        strings.write_byte(sb, ')')
        return
    case ir.Array_Type:
        count, ok := array_count(e.m, result_ty)
        if !ok {
            emit_unsupported(
                e,
                ir.type_get(e.m, result_ty).span,
                "HLSL does not support unresolved array constructors",
            )
            return
        }
        strings.write_string(sb, compose_ctor_name(result_ty))
        strings.write_byte(sb, '(')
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
        return
    }
    emit_unsupported(e, ir.type_get(e.m, result_ty).span, "unsupported constructor type in HLSL")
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
            if !write_vector_type_name(sb, .Bool, shape.size) {
                return
            }
            strings.write_byte(sb, '(')
            for lane in 0 ..< int(shape.size) {
                if lane > 0 {
                    strings.write_string(sb, ", ")
                }
                strings.write_byte(sb, '!')
                write_expr_for_lane(e, kind.operand, lane, shape.size)
            }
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
        strings.write_byte(e.sb, '(')
        write_expr(e, handle)
        strings.write_string(e.sb, ").")
        for _ in 0 ..< int(target.size) {
            strings.write_byte(e.sb, 'x')
        }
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
            "binary operation on unsupported aggregate type in HLSL",
        )
        return
    }
    scalar := left_shape.scalar

    #partial switch kind.op {
    case .Equal, .Not_Equal, .Less, .Less_Equal, .Greater, .Greater_Equal:
        if left_shape.kind == .Vector || right_shape.kind == .Vector {
            target: Type_Shape
            if left_shape.kind == .Vector {
                target = left_shape
            } else {
                target = right_shape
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
            if target.scalar == .Bool {
                write_shape_type_name(sb, result_shape, .Bool)
                strings.write_byte(sb, '(')
                for lane in 0 ..< int(target.size) {
                    if lane > 0 {
                        strings.write_string(sb, ", ")
                    }
                    strings.write_byte(sb, '(')
                    write_expr_for_lane(e, kind.left, lane, target.size)
                    fmt.sbprintf(sb, " %s ", op)
                    write_expr_for_lane(e, kind.right, lane, target.size)
                    strings.write_byte(sb, ')')
                }
                strings.write_byte(sb, ')')
                return
            }
            strings.write_byte(sb, '(')
            write_splatted_operand(e, kind.left, target)
            fmt.sbprintf(sb, " %s ", op)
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
        op := "&"
        #partial switch kind.op {
        case .Logical_Or, .Or:
            op = "|"
        case .Xor:
            op = "^"
        }
        strings.write_byte(sb, '(')
        if result_shape.kind == .Vector {
            write_splatted_operand(e, kind.left, result_shape)
            fmt.sbprintf(sb, " %s ", op)
            write_splatted_operand(e, kind.right, result_shape)
        } else {
            write_expr(e, kind.left)
            fmt.sbprintf(sb, " %s ", op)
            write_expr(e, kind.right)
        }
        strings.write_byte(sb, ')')
        return
    }

    if kind.op == .Modulo {
        if scalar == .F32 || scalar == .F16 {
            strings.write_string(sb, "fmod(")
            if result_shape.kind == .Vector {
                write_splatted_operand(e, kind.left, result_shape)
                strings.write_string(sb, ", ")
                write_splatted_operand(e, kind.right, result_shape)
            } else {
                write_expr(e, kind.left)
                strings.write_string(sb, ", ")
                write_expr(e, kind.right)
            }
            strings.write_byte(sb, ')')
        } else {
            strings.write_byte(sb, '(')
            if result_shape.kind == .Vector {
                write_splatted_operand(e, kind.left, result_shape)
                strings.write_string(sb, " % ")
                write_splatted_operand(e, kind.right, result_shape)
            } else {
                write_expr(e, kind.left)
                strings.write_string(sb, " % ")
                write_expr(e, kind.right)
            }
            strings.write_byte(sb, ')')
        }
        return
    }

    if kind.op == .Multiply &&
       (left_shape.kind == .Matrix || right_shape.kind == .Matrix) &&
       left_shape.kind != .Scalar &&
       right_shape.kind != .Scalar {
        strings.write_string(sb, "mul(")
        write_expr(e, kind.right)
        strings.write_string(sb, ", ")
        write_expr(e, kind.left)
        strings.write_byte(sb, ')')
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
        if result_shape.kind == .Vector {
            write_splatted_operand(e, kind.left, result_shape)
            fmt.sbprintf(sb, " %s ", op)
            write_splatted_operand(e, kind.right, result_shape)
        } else {
            write_expr(e, kind.left)
            fmt.sbprintf(sb, " %s ", op)
            write_expr(e, kind.right)
        }
    } else {
        write_expr(e, kind.left)
        fmt.sbprintf(sb, " %s ", op)
        write_expr(e, kind.right)
    }
    strings.write_byte(sb, ')')
}

emit_vector_bool_binary :: proc(e: ^Emitter, kind: ir.Expr_Binary, result_shape: Type_Shape) {
    sb := e.sb
    if !write_vector_type_name(sb, .Bool, result_shape.size) {
        return
    }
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
    _ = result_ty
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
        write_expr(e, kind.expr)
        return
    }
    if dst_shape.scalar == .Bool {
        if src_shape.scalar == .Bool {
            write_expr(e, kind.expr)
            return
        }
        strings.write_byte(sb, '(')
        write_expr(e, kind.expr)
        strings.write_string(sb, " != ")
        write_zero_scalar(sb, src_shape.scalar)
        strings.write_byte(sb, ')')
        return
    }
    if !write_shape_type_name_checked(sb, dst_shape, dst_shape.scalar) {
        return
    }
    strings.write_byte(sb, '(')
    write_expr(e, kind.expr)
    strings.write_byte(sb, ')')
}

write_shape_type_name_checked :: proc(
    sb: ^strings.Builder,
    shape: Type_Shape,
    scalar: ir.Scalar_Kind,
) -> bool {
    if shape.kind == .Scalar {
        return write_scalar_type(sb, scalar)
    }
    if shape.kind == .Vector {
        return write_vector_type_name(sb, scalar, shape.size)
    }
    if shape.kind == .Matrix {
        return write_matrix_type_name(sb, shape.columns, shape.rows, scalar)
    }
    return false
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
        emit_unsupported(e, e.ep.span, "HLSL does not support this bitcast")
        return
    }
    if src_shape.scalar == dst_shape.scalar {
        write_expr(e, kind.expr)
        return
    }
    src_width := scalar_kind_width(src_shape.scalar)
    dst_width := scalar_kind_width(dst_shape.scalar)
    if src_width != dst_width {
        emit_unsupported(e, e.ep.span, "HLSL does not support this bitcast")
        return
    }
    if src_width == 4 {
        name := ""
        #partial switch dst_shape.scalar {
        case .F32:
            name = "asfloat"
        case .I32:
            name = "asint"
        case .U32:
            name = "asuint"
        }
        if len(name) == 0 {
            emit_unsupported(e, e.ep.span, "HLSL does not support this bitcast")
            return
        }
        strings.write_string(sb, name)
        strings.write_byte(sb, '(')
        write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
        return
    }
    if src_width == 8 {
        is_float_src := src_shape.scalar == .F64
        is_float_dst := dst_shape.scalar == .F64
        if !is_float_src && !is_float_dst {
            if !write_shape_type_name_checked(sb, dst_shape, dst_shape.scalar) {
                return
            }
            strings.write_byte(sb, '(')
            write_expr(e, kind.expr)
            strings.write_byte(sb, ')')
            return
        }
        if is_float_src && is_float_dst {
            write_expr(e, kind.expr)
            return
        }
        if !scalar_kind_supported_for_target(e, .I64) {
            emit_unsupported(e, e.ep.span, "HLSL target does not support 64-bit bitcasts")
            return
        }
        // f64 <-> i64/u64 helpers use asuint(double, out uint, out uint) and
        // asdouble(uint, uint), both available in FXC and DXC.
        // Dedicated helper calls (scalar or vector via per-lane calls).
        if src_shape.kind == .Scalar && dst_shape.kind == .Scalar {
            if is_float_src {
                if dst_shape.scalar == .I64 {
                    e.need_bitcast_f64_i64 = true
                    strings.write_string(sb, "oda_bitcast_f64_i64(")
                } else {
                    e.need_bitcast_f64_u64 = true
                    strings.write_string(sb, "oda_bitcast_f64_u64(")
                }
            } else {
                if dst_shape.scalar == .F64 {
                    if src_shape.scalar == .I64 {
                        e.need_bitcast_i64_f64 = true
                        strings.write_string(sb, "oda_bitcast_i64_f64(")
                    } else {
                        e.need_bitcast_u64_f64 = true
                        strings.write_string(sb, "oda_bitcast_u64_f64(")
                    }
                }
            }
            write_expr(e, kind.expr)
            strings.write_byte(sb, ')')
            return
        }
        emit_unsupported(e, e.ep.span, "HLSL does not support this vector bitcast")
        return
    }
    emit_unsupported(e, e.ep.span, "HLSL does not support this bitcast")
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
            "math builtin on unsupported result type in HLSL",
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
        strings.write_string(sb, "log((")
        write_expr(e, arg0)
        strings.write_string(sb, ") + sqrt((")
        write_expr(e, arg0)
        strings.write_string(sb, ") * (")
        write_expr(e, arg0)
        strings.write_string(sb, ") - 1.0))")
    case .Asin:
        write_math_call(e, "asin", kind.args[:1])
    case .Asinh:
        strings.write_string(sb, "sign(")
        write_expr(e, arg0)
        strings.write_string(sb, ") * log(abs(")
        write_expr(e, arg0)
        strings.write_string(sb, ") + sqrt((")
        write_expr(e, arg0)
        strings.write_string(sb, ") * (")
        write_expr(e, arg0)
        strings.write_string(sb, ") + 1.0))")
    case .Atan:
        write_math_call(e, "atan", kind.args[:1])
    case .Atanh:
        strings.write_string(sb, "0.5 * log((1.0 + (")
        write_expr(e, arg0)
        strings.write_string(sb, ")) / (1.0 - (")
        write_expr(e, arg0)
        strings.write_string(sb, ")))")
    case .Atan2:
        write_math_call(e, "atan2", kind.args[:2])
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
        write_math_call(e, "frac", kind.args[:1])
    case .Inverse_Sqrt:
        write_math_call(e, "rsqrt", kind.args[:1])
    case .Log:
        write_math_call(e, "log", kind.args[:1])
    case .Log2:
        write_math_call(e, "log2", kind.args[:1])
    case .Radians:
        write_math_call(e, "radians", kind.args[:1])
    case .Round:
        write_math_call(e, "round", kind.args[:1])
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
        strings.write_string(sb, "mad(")
        write_expr(e, arg0)
        strings.write_string(sb, ", ")
        write_expr(e, arg1)
        strings.write_string(sb, ", ")
        write_expr(e, arg2)
        strings.write_byte(sb, ')')
    case .Ldexp:
        exp_shape, exp_ok := get_type_shape(e.m, e.m.expressions[int(arg1)].ty)
        strings.write_byte(sb, '(')
        write_expr(e, arg0)
        strings.write_string(sb, " * exp2(")
        if exp_ok && exp_shape.kind == .Vector {
            if !write_vector_type_name(sb, .F32, exp_shape.size) {
                return
            }
            strings.write_byte(sb, '(')
            write_expr(e, arg1)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "float(")
            write_expr(e, arg1)
            strings.write_byte(sb, ')')
        }
        strings.write_string(sb, "))")
    case .Mix:
        strings.write_string(sb, "lerp(")
        write_expr(e, arg0)
        strings.write_string(sb, ", ")
        write_expr(e, arg1)
        strings.write_string(sb, ", ")
        scale_shape, scale_ok := get_type_shape(e.m, e.m.expressions[int(arg2)].ty)
        if res_shape.kind == .Vector && scale_ok && scale_shape.kind == .Scalar {
            write_splatted_operand(e, arg2, res_shape)
        } else {
            write_expr(e, arg2)
        }
        strings.write_byte(sb, ')')
    case .Saturate:
        strings.write_string(sb, "saturate(")
        write_expr(e, arg0)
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
        if arg0_ok &&
           arg0_shape.kind == .Vector &&
           arg0_shape.scalar != .F32 &&
           arg0_shape.scalar != .F64 &&
           arg0_shape.scalar != .F16 {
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
        write_math_call(e, "oda_pack_snorm2x16", kind.args[:1])
    case .Pack2x16_Unorm:
        write_math_call(e, "oda_pack_unorm2x16", kind.args[:1])
    case .Pack2x16_Float:
        write_math_call(e, "oda_pack_float2x16", kind.args[:1])
    case .Unpack2x16_Snorm:
        write_math_call(e, "oda_unpack_snorm2x16", kind.args[:1])
    case .Unpack2x16_Unorm:
        write_math_call(e, "oda_unpack_unorm2x16", kind.args[:1])
    case .Unpack2x16_Float:
        write_math_call(e, "oda_unpack_float2x16", kind.args[:1])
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
        strings.write_string(sb, "f16tof32(f32tof16(")
        write_expr(e, arg)
        strings.write_string(sb, "))")
    case .Vector:
        if !write_vector_type_name(sb, .F32, shape.size) {
            return
        }
        strings.write_byte(sb, '(')
        for lane in 0 ..< int(shape.size) {
            if lane > 0 {
                strings.write_string(sb, ", ")
            }
            strings.write_string(sb, "f16tof32(f32tof16(")
            write_expr_for_lane(e, arg, lane, shape.size)
            strings.write_string(sb, "))")
        }
        strings.write_byte(sb, ')')
    case .Matrix, .Other:
        emit_unsupported(e, e.ep.span, "unsupported quantizeToF16 shape")
    }
}

// -----------------------------------------------------------------------------
// Textures
// -----------------------------------------------------------------------------

record_query_helper :: proc(
    e: ^Emitter,
    image_handle: ir.Expr_Handle,
    kind: ir.Image_Query_Kind,
    result_ty: ir.Type_Handle,
) {
    if int(image_handle) >= len(e.m.expressions) {
        return
    }
    image_ty := e.m.expressions[int(image_handle)].ty
    if int(image_ty) >= len(e.m.types) {
        return
    }
    image, is_image := ir.type_get(e.m, image_ty).inner.(ir.Image_Type)
    if !is_image || image.class == .External {
        return
    }
    key := Query_Helper_Key {
        image_ty  = image_ty,
        kind      = kind,
        result_ty = result_ty,
    }
    if key in e.query_helper_by_key {
        return
    }
    idx := len(e.query_helpers)
    e.query_helper_by_key[key] = idx
    append(&e.query_helpers, Query_Helper {
        key  = key,
        name = fmt.aprintf("oda_query_%d", idx, allocator = context.temp_allocator),
    })
}

write_sample_coordinates :: proc(
    e: ^Emitter,
    image: ir.Image_Type,
    coordinate: ir.Expr_Handle,
    array_index: Maybe(ir.Expr_Handle),
) {
    sb := e.sb
    #partial switch image.dimension {
    case .D2_Array:
        strings.write_string(sb, "float3(")
        write_expr(e, coordinate)
        strings.write_string(sb, ", ")
        if idx, has := array_index.?; has {
            strings.write_string(sb, "float(")
            write_expr(e, idx)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "0.0")
        }
        strings.write_byte(sb, ')')
    case .Cube_Array:
        strings.write_string(sb, "float4(")
        write_expr(e, coordinate)
        strings.write_string(sb, ", ")
        if idx, has := array_index.?; has {
            strings.write_string(sb, "float(")
            write_expr(e, idx)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "0.0")
        }
        strings.write_byte(sb, ')')
    case:
        write_expr(e, coordinate)
    }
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
    if image.class == .External {
        if _, is_base := kind.level.(ir.Sample_Base_Clamp); !is_base {
            emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "HLSL external textures only support textureSampleBaseClampToEdge",
            )
            return
        }
        strings.write_string(sb, "oda_external_texture_sample(")
        if !write_external_texture_parts(e, kind.image) {
            return
        }
        strings.write_string(sb, ", ")
        if !write_image_handle_operand(e, kind.sampler) {
            return
        }
        strings.write_string(sb, ", ")
        write_expr(e, kind.coordinate)
        strings.write_byte(sb, ')')
        return
    }
    is_compare := image.class == .Depth && kind.depth_ref != nil
    level_kind: ir.Sample_Level = kind.level

    method := "Sample"
    include_level := false
    if is_compare {
        #partial switch l in level_kind {
        case ir.Sample_Auto:
            method = "SampleCmp"
        case ir.Sample_Zero, ir.Sample_Base_Clamp:
            method = "SampleCmpLevelZero"
        case ir.Sample_Exact:
            method = "SampleCmpLevelZero"
            if value, ok := eval_const_scalar_expr(e.m, l.expr); ok {
                if f, fok := scalar_value_as_f64(value); !fok || f != 0.0 {
                    method = "SampleCmp"
                }
            }
        case ir.Sample_One, ir.Sample_Bias, ir.Sample_Gradient:
            emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "HLSL does not support this comparison sampling mode",
            )
            return
        }
    } else {
        #partial switch l in level_kind {
        case ir.Sample_Auto:
            method = "Sample"
        case ir.Sample_Bias:
            method = "SampleBias"
        case ir.Sample_Gradient:
            method = "SampleGrad"
        case ir.Sample_Zero, ir.Sample_One, ir.Sample_Base_Clamp, ir.Sample_Exact:
            method = "SampleLevel"
            include_level = true
        }
    }

    if !write_image_handle_operand(e, kind.image) {
        return
    }
    fmt.sbprintf(sb, ".%s(", method)
    if !write_image_handle_operand(e, kind.sampler) {
        return
    }
    strings.write_string(sb, ", ")
    write_sample_coordinates(e, image, kind.coordinate, kind.array_index)
    if is_compare {
        if dref, has := kind.depth_ref.?; has {
            strings.write_string(sb, ", ")
            write_expr(e, dref)
        }
    }
    #partial switch l in level_kind {
    case ir.Sample_Auto, ir.Sample_Zero, ir.Sample_Base_Clamp:
        if include_level {
            strings.write_string(sb, ", 0.0")
        }
    case ir.Sample_One:
        if include_level {
            strings.write_string(sb, ", 1.0")
        }
    case ir.Sample_Exact:
        if is_compare {
        } else {
            strings.write_string(sb, ", float(")
            write_expr(e, l.expr)
            strings.write_byte(sb, ')')
        }
    case ir.Sample_Bias:
        strings.write_string(sb, ", ")
        write_expr(e, l.expr)
    case ir.Sample_Gradient:
        strings.write_string(sb, ", ")
        write_expr(e, l.dx)
        strings.write_string(sb, ", ")
        write_expr(e, l.dy)
    }
    if offset, has_offset := kind.offset.?; has_offset {
        strings.write_string(sb, ", ")
        write_expr(e, offset)
    }
    strings.write_byte(sb, ')')
}

write_int_scalar_literal :: proc(sb: ^strings.Builder, kind: ir.Scalar_Kind, value: i32) {
    switch kind {
    case .F32:
        fmt.sbprintf(sb, "%d.0", value)
    case .U32:
        fmt.sbprintf(sb, "%du", value)
    case .I32:
        fmt.sbprintf(sb, "%d", value)
    case .Bool:
        strings.write_string(sb, value != 0 ? "true" : "false")
    case .F16:
        fmt.sbprintf(sb, "%d.0h", value)
    case .I64:
        fmt.sbprintf(sb, "%dLL", value)
    case .U64:
        fmt.sbprintf(sb, "%dULL", value)
    case .F64:
        fmt.sbprintf(sb, "%d.0L", value)
    }
}

write_vec4_wrap_prefix :: proc(e: ^Emitter, scalar: ir.Scalar_Kind) -> bool {
    sb := e.sb
    if !write_vector_type_name(sb, scalar, 4) {
        return false
    }
    strings.write_byte(sb, '(')
    return true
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
    if image.class == .External {
        strings.write_string(sb, "oda_external_texture_load(")
        if !write_external_texture_parts(e, kind.image) {
            return
        }
        strings.write_string(sb, ", uint2(")
        write_expr(e, kind.coordinate)
        strings.write_string(sb, "))")
        return
    }
    if image.class == .Storage {
        components := storage_texture_component_count(image.format)
        if components < 4 {
            if !write_vec4_wrap_prefix(e, image.scalar) {
                return
            }
        }
        if !write_image_handle_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, ".Load(")
        read_only := image.access == .Read
        #partial switch image.dimension {
        case .D1:
            if read_only {
                strings.write_string(sb, "int2(")
                write_expr(e, kind.coordinate)
                strings.write_string(sb, ", 0)")
            } else {
                strings.write_string(sb, "int(")
                write_expr(e, kind.coordinate)
                strings.write_byte(sb, ')')
            }
        case .D2:
            if read_only {
                strings.write_string(sb, "int3(")
                write_expr(e, kind.coordinate)
                strings.write_string(sb, ", 0)")
            } else {
                strings.write_string(sb, "int2(")
                write_expr(e, kind.coordinate)
                strings.write_byte(sb, ')')
            }
        case .D2_Array:
            if read_only {
                strings.write_string(sb, "int4(")
                write_expr(e, kind.coordinate)
                strings.write_string(sb, ", int(")
                if idx, has := kind.array_index.?; has {
                    write_expr(e, idx)
                } else {
                    strings.write_string(sb, "0")
                }
                strings.write_string(sb, "), 0)")
            } else {
                strings.write_string(sb, "int3(")
                write_expr(e, kind.coordinate)
                strings.write_string(sb, ", int(")
                if idx, has := kind.array_index.?; has {
                    write_expr(e, idx)
                } else {
                    strings.write_string(sb, "0")
                }
                strings.write_string(sb, "))")
            }
        case .D3:
            if read_only {
                strings.write_string(sb, "int4(")
                write_expr(e, kind.coordinate)
                strings.write_string(sb, ", 0)")
            } else {
                strings.write_string(sb, "int3(")
                write_expr(e, kind.coordinate)
                strings.write_byte(sb, ')')
            }
        case:
            emit_error(
                e,
                e.m.expressions[int(handle)].span,
                "unsupported storage texture dimension",
            )
            return
        }
        strings.write_byte(sb, ')')
        if components < 4 {
            missing := 4 - components
            for i in 0 ..< missing {
                strings.write_string(sb, ", ")
                if i == missing - 1 {
                    write_int_scalar_literal(sb, image.scalar, 1)
                } else {
                    write_int_scalar_literal(sb, image.scalar, 0)
                }
            }
            strings.write_byte(sb, ')')
        }
        return
    }

    if image.dimension == .D2_Multisampled {
        if !write_image_handle_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, ".Load(int2(")
        write_expr(e, kind.coordinate)
        strings.write_string(sb, "), int(")
        if sample_index, has := kind.sample_index.?; has {
            write_expr(e, sample_index)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
        return
    }
    if image.dimension == .Cube || image.dimension == .Cube_Array {
        emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "HLSL does not support textureLoad on cube textures",
        )
        return
    }
    if !write_image_handle_operand(e, kind.image) {
        return
    }
    strings.write_string(sb, ".Load(")
    level_expr: Maybe(ir.Expr_Handle) = kind.level
    #partial switch image.dimension {
    case .D1:
        strings.write_string(sb, "int2(")
        write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if lvl, has := level_expr.?; has {
            write_expr(e, lvl)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case .D2:
        strings.write_string(sb, "int3(")
        write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if lvl, has := level_expr.?; has {
            write_expr(e, lvl)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case .D2_Array:
        strings.write_string(sb, "int4(")
        write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if idx, has := kind.array_index.?; has {
            write_expr(e, idx)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "), int(")
        if lvl, has := level_expr.?; has {
            write_expr(e, lvl)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case .D3:
        strings.write_string(sb, "int4(")
        write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if lvl, has := level_expr.?; has {
            write_expr(e, lvl)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case:
        emit_unsupported(e, e.m.expressions[int(handle)].span, "unsupported textureLoad dimension")
        return
    }
    strings.write_byte(sb, ')')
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
    if image.class == .External {
        if kind.kind != .Size {
            emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "HLSL external textures only support textureDimensions",
            )
            return
        }
        strings.write_string(sb, "oda_external_texture_dimensions(")
        if !write_external_texture_parts(e, kind.image) {
            return
        }
        strings.write_byte(sb, ')')
        return
    }
    key := Query_Helper_Key {
        image_ty  = image_expr.ty,
        kind      = kind.kind,
        result_ty = result_ty,
    }
    idx, found := e.query_helper_by_key[key]
    if !found {
        record_query_helper(e, kind.image, kind.kind, result_ty)
        idx = e.query_helper_by_key[key]
    }
    helper := e.query_helpers[idx]
    strings.write_string(sb, helper.name)
    strings.write_byte(sb, '(')
    if !write_image_handle_operand(e, kind.image) {
        return
    }
    if kind.kind == .Size {
        strings.write_string(sb, ", uint(")
        if level, has := kind.level.?; has {
            write_expr(e, level)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_byte(sb, ')')
    }
    strings.write_byte(sb, ')')
    _ = image
}

emit_image_gather_expr :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Image_Gather,
    result_ty: ir.Type_Handle,
) {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir.type_get(e.m, image_expr.ty).inner.(ir.Image_Type)
    if !is_image {
        emit_error(e, e.m.expressions[int(handle)].span, "textureGather operand is not a texture")
        return
    }
    _ = result_ty
    is_compare := image.class == .Depth && kind.depth_ref != nil
    method := is_compare ? "GatherCmp" : "Gather"
    switch kind.component {
    case 1:
        method = is_compare ? "GatherCmpGreen" : "GatherGreen"
    case 2:
        method = is_compare ? "GatherCmpBlue" : "GatherBlue"
    case 3:
        method = is_compare ? "GatherCmpAlpha" : "GatherAlpha"
    }
    if !write_image_handle_operand(e, kind.image) {
        return
    }
    fmt.sbprintf(sb, ".%s(", method)
    if !write_image_handle_operand(e, kind.sampler) {
        return
    }
    strings.write_string(sb, ", ")
    write_sample_coordinates(e, image, kind.coordinate, kind.array_index)
    if is_compare {
        if dref, has := kind.depth_ref.?; has {
            strings.write_string(sb, ", ")
            write_expr(e, dref)
        }
    }
    if offset, has_offset := kind.offset.?; has_offset {
        strings.write_string(sb, ", ")
        write_expr(e, offset)
    }
    strings.write_byte(sb, ')')
}

// End of expression emission.
