package shader
import "core:fmt"
import "core:strings"

/*
Expression emission for the HLSL backend.

`hlsl_write_expr` is the single entry point: it writes any lowered expression into the emitter's
builder. The helpers around it cover the pieces HLSL spells differently from WGSL:

- type shapes, splats and conversions (`hlsl_write_shape_type_name`, `hlsl_emit_as_expr`,
`hlsl_emit_compose_expr`), - uniform buffers, including `matCx2` columns that must be split and
uniform blocks that need a wrapper struct, - lvalues and index restriction (`hlsl_write_lvalue`,
`hlsl_pointer_index_needs_restriction`), - the bit, pack and math builtins without a matching
HLSL intrinsic, and - textures: sampling, loads, queries and gathers, with the external texture
lowering driven by `back_hlsl_external_texture.odin`.

Note:

- Expressions that need statements (workgroup uniform loads) are hoisted through `e.hoist`;
  everything else is written purely into `e.sb`. Every failure is reported through
  `hlsl_emit_unsupported` or `hlsl_emit_error`, which stops the emitter, so callers can check
  `e.failed` instead of threading errors back.
*/

/*
Writes the HLSL type name of a scalar, vector or matrix shape.

Inputs:

- `sb`: output builder.
- `shape`: the shape to name.
- `scalar`: element scalar kind.

Note:

- Write failures are ignored here, because the shape is known to be spellable in the places this
  is used; callers that have to report them use `hlsl_write_shape_type_name_checked`.
*/
hlsl_write_shape_type_name :: proc(
    sb: ^strings.Builder,
    shape: Hlsl_Type_Shape,
    scalar: Ir_Scalar_Kind,
) {
    // Matrices and scalars have their own name writers; anything else is a vector.
    if shape.kind == .Matrix {
        _ = hlsl_write_matrix_type_name(sb, shape.columns, shape.rows, scalar)
        return
    }
    if shape.kind == .Scalar {
        _ = hlsl_write_scalar_type(sb, scalar)
        return
    }
    _ = hlsl_write_vector_type_name(sb, scalar, shape.size)
}

/*
Writes a type name followed by '(' to start a constructor call.

Inputs:

- `sb`: output builder.
- `shape`: the shape to construct.
- `scalar`: element scalar kind.

Note:

- The caller writes the closing ')' once the operands are in.
*/
hlsl_write_shape_constructor_prefix :: proc(
    sb: ^strings.Builder,
    shape: Hlsl_Type_Shape,
    scalar: Ir_Scalar_Kind,
) {
    // The type name is followed by the parenthesis the caller will close.
    hlsl_write_shape_type_name(sb, shape, scalar)
    strings.write_byte(sb, '(')
}

/*
Writes a scalar value splatted to a scalar or vector shape.

Inputs:

- `sb`: output builder.
- `shape`: target shape; a vector repeats the value in every component.
- `scalar`: element scalar kind the value is written as.
- `value`: the scalar to repeat.
*/
hlsl_write_typed_splat_value :: proc(
    sb: ^strings.Builder,
    shape: Hlsl_Type_Shape,
    scalar: Ir_Scalar_Kind,
    value: Ir_Scalar_Value,
) {
    // A scalar shape is the literal itself; a vector repeats it per component.
    if shape.kind == .Scalar {
        hlsl_write_scalar_literal(sb, scalar, value)
        return
    }
    if !hlsl_write_vector_type_name(sb, scalar, shape.size) {
        return
    }
    strings.write_byte(sb, '(')
    for i in 0 ..< int(shape.size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        hlsl_write_scalar_literal(sb, scalar, value)
    }
    strings.write_byte(sb, ')')
}

/*
Writes the constant one of a shape, typed by its element kind.

Inputs:

- `sb`: output builder.
- `shape`: the shape to write.
- `scalar`: element scalar kind; bool writes true, every other kind writes 1.
*/
hlsl_write_ones_value :: proc(
    sb: ^strings.Builder,
    shape: Hlsl_Type_Shape,
    scalar: Ir_Scalar_Kind,
) {
    // The one of each kind: true for bools, the integer one for the rest.
    value: Ir_Scalar_Value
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
    hlsl_write_typed_splat_value(sb, shape, scalar, value)
}

/*
Writes a `.x` style component access for one lane.

Inputs:

- `sb`: output builder.
- `component`: lane index; indices outside 0..3 are clamped so the access stays well formed.
*/
hlsl_write_component_access :: proc(sb: ^strings.Builder, component: int) {
    // Clamp out-of-range lanes so the swizzle stays valid.
    components := [4]u8{'x', 'y', 'z', 'w'}
    fmt.sbprintf(sb, ".%c", components[min(max(component, 0), 3)])
}

/*
Writes a swizzle such as `.xy` for a list of lanes.

Inputs:

- `sb`: output builder.
- `components`: lane indices to select.
- `size`: number of lanes to write, at most four.

Note:

- Each lane index is clamped to 0..3, so a malformed swizzle still produces a valid expression
  instead of an out-of-range read.
*/
hlsl_write_swizzle_components :: proc(sb: ^strings.Builder, components: [4]u8, size: u8) {
    // Write the dot and one letter per requested lane.
    letters := [4]u8{'x', 'y', 'z', 'w'}
    strings.write_byte(sb, '.')
    for i in 0 ..< int(size) {
        idx := min(int(components[i]), 3)
        strings.write_byte(sb, letters[idx])
    }
}

/*
Description of a `matCx2` uniform stored as separate column variables.

Note:

- A `matCx2` in a uniform buffer needs a two-component stride, which HLSL cannot express for a
  matrix member, so every column is emitted as its own variable and the matrix is rebuilt from
  those columns where it is used.
*/
Hlsl_Tight_Ubo_Info :: struct {
    // Index of the uniform in Hlsl_Emitter.ubos.
    ubo_index:    int,
    // True when the matrix is a member of a uniform struct.
    has_member:   bool,
    // Member index inside that struct, when has_member is set.
    member_index: int,
    // Matrix type the column variables belong to.
    mat:          Ir_Matrix_Type,
}

/*
Resolves a pointer expression to the tight `matCx2` uniform it refers to.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the uniform itself or of a member access on a uniform struct.

Returns:

- The tight matrix description and true, or an empty description and false when the expression
  does not denote a `matCx2` uniform.

Note:

- Uniforms with a block representation are excluded: those are addressed through their wrapper
  struct instead of single column variables.
*/
hlsl_resolve_ubo_tight_matrix_ptr :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
) -> (
    info: Hlsl_Tight_Ubo_Info,
    ok: bool,
) {
    // Either the uniform itself, or one member of a uniform struct.
    if int(handle) >= len(e.m.expressions) {
        return {}, false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        g := &e.m.globals[int(kind.global)]
        if g.address_space == .Uniform {
            if mat, tight := hlsl_type_is_tight_matrix(e.m, g.ty); tight {
                if ubo_index, found := e.ubo_by_global[kind.global];
                   found && !e.ubos[ubo_index].uses_block_repr {
                    return Hlsl_Tight_Ubo_Info {
                            ubo_index  = ubo_index,
                            has_member = false,
                            mat        = mat,
                        }, true
                }
            }
        }
    case Ir_Expr_Access:
        base := &e.m.expressions[int(kind.base)]
        if global_kind, is_global := base.kind.(Ir_Expr_Global_Reference); is_global {
            g := &e.m.globals[int(global_kind.global)]
            if g.address_space != .Uniform {
                return {}, false
            }
            ubo_index, found := e.ubo_by_global[global_kind.global]
            if !found || e.ubos[ubo_index].uses_block_repr {
                return {}, false
            }
            st, is_struct := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type)
            if !is_struct || int(kind.index) >= len(st.members) {
                return {}, false
            }
            mat, tight := hlsl_type_is_tight_matrix(e.m, st.members[int(kind.index)].ty)
            if !tight {
                return {}, false
            }
            return Hlsl_Tight_Ubo_Info {
                    ubo_index    = ubo_index,
                    has_member   = true,
                    member_index = int(kind.index),
                    mat          = mat,
                }, true
        }
    }
    return {}, false
}

/*
Writes a tight `matCx2` uniform as a matrix rebuilt from its columns.

Inputs:

- `e`: HLSL emitter.
- `info`: the tight matrix to rebuild.

Returns:

- true on success; false when the matrix type cannot be named in HLSL.
*/
hlsl_write_ubo_tight_matrix_value :: proc(e: ^Hlsl_Emitter, info: Hlsl_Tight_Ubo_Info) -> bool {
    // Each WGSL column variable is one HLSL row of the transposed matrix.
    sb := e.sb
    ubo := e.ubos[info.ubo_index]
    if !hlsl_write_matrix_type_name(sb, info.mat.columns, info.mat.rows, info.mat.scalar) {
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

/*
Writes the column variable of a tight `matCx2` uniform.

Inputs:

- `e`: HLSL emitter; an out-of-range column is reported on it.
- `info`: the tight matrix to address.
- `column`: column index to address.

Returns:

- true when the column was written; false after reporting the error.
*/
hlsl_write_ubo_tight_column_lvalue :: proc(
    e: ^Hlsl_Emitter,
    info: Hlsl_Tight_Ubo_Info,
    column: int,
) -> bool {
    // Column variables are named after the member (if any) and the column.
    if column < 0 || column >= int(info.mat.columns) {
        hlsl_emit_error(e, e.ep.span, "uniform matrix column index out of range")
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

/*
Writes a uniform struct value as a constructor call over its block members.

Inputs:

- `e`: HLSL emitter.
- `global`: global handle of the uniform.
- `ty`: type handle of the uniform struct.

Returns:

- true on success; false after reporting a diagnostic when the uniform has no recorded buffer
  layout or a member cannot be written.
*/
hlsl_write_ubo_struct_value :: proc(
    e: ^Hlsl_Emitter,
    global: Ir_Global_Handle,
    ty: Ir_Type_Handle,
) -> bool {
    // Rebuild the struct from the block's members, in declaration order.
    if int(ty) >= len(e.m.types) {
        return false
    }
    st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type)
    if !is_struct {
        return false
    }
    ubo_index, found := e.ubo_by_global[global]
    if !found {
        hlsl_emit_error(e, ir_type_get(e.m, ty).span, "internal error: missing uniform buffer info")
        return false
    }
    ubo := e.ubos[ubo_index]
    sb := e.sb
    strings.write_string(sb, hlsl_compose_ctor_name(ty))
    strings.write_byte(sb, '(')
    for member, idx in st.members {
        if idx > 0 {
            strings.write_string(sb, ", ")
        }
        if mat, tight := hlsl_type_is_tight_matrix(e.m, member.ty); tight {
            info := Hlsl_Tight_Ubo_Info {
                ubo_index    = ubo_index,
                has_member   = true,
                member_index = idx,
                mat          = mat,
            }
            if !hlsl_write_ubo_tight_matrix_value(e, info) {
                return false
            }
        } else {
            strings.write_string(sb, ubo.instance_name)
            strings.write_byte(sb, '.')
            strings.write_string(sb, hlsl_struct_field_name(e, ty, idx))
        }
    }
    strings.write_byte(sb, ')')
    return true
}

/*
Tries to write a load of a whole uniform struct.

Inputs:

- `e`: HLSL emitter.
- `pointer_handle`: expression handle of the loaded pointer.

Returns:

- true when the load was written as a constructor; false when the pointer is not a uniform or
  immediate struct, so the caller keeps using the lvalue path.
*/
hlsl_try_write_ubo_struct_load :: proc(e: ^Hlsl_Emitter, pointer_handle: Ir_Expr_Handle) -> bool {
    // Only uniform and immediate structs have a constructor form.
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(pointer_handle)]
    global_ref, is_global := expr.kind.(Ir_Expr_Global_Reference)
    if !is_global || int(global_ref.global) >= len(e.m.globals) {
        return false
    }
    g := &e.m.globals[int(global_ref.global)]
    if g.address_space != .Uniform && g.address_space != .Immediate {
        return false
    }
    if _, is_struct := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type); !is_struct {
        return false
    }
    return hlsl_write_ubo_struct_value(e, global_ref.global, g.ty)
}

/*
Tries to write a load of a tight `matCx2` uniform or of one of its columns.

Inputs:

- `e`: HLSL emitter.
- `pointer_handle`: expression handle of the loaded pointer.

Returns:

- true when the load was written; false when the pointer is not a tight matrix, so the caller
  falls back to the plain lvalue path.

Note:

- A constant column index becomes the column variable itself; a dynamic index rebuilds the
  matrix and indexes it.
*/
hlsl_try_write_ubo_tight_load :: proc(e: ^Hlsl_Emitter, pointer_handle: Ir_Expr_Handle) -> bool {
    // A constant column index names the column variable directly; a dynamic
    // one rebuilds the matrix and indexes it.
    if info, ok := hlsl_resolve_ubo_tight_matrix_ptr(e, pointer_handle); ok {
        return hlsl_write_ubo_tight_matrix_value(e, info)
    }
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(pointer_handle)]
    access_index, is_access_index := expr.kind.(Ir_Expr_Access_Index)
    if !is_access_index {
        return false
    }
    info, ok := hlsl_resolve_ubo_tight_matrix_ptr(e, access_index.base)
    if !ok {
        return false
    }
    if value, eval_ok := hlsl_eval_const_i64(e.m, access_index.index); eval_ok {
        col := int(value)
        return hlsl_write_ubo_tight_column_lvalue(e, info, col)
    }
    // Dynamic read of a matCx2 column: reconstruct the matrix and index it.
    strings.write_byte(e.sb, '(')
    if !hlsl_write_ubo_tight_matrix_value(e, info) {
        return false
    }
    strings.write_string(e.sb, ")[")
    hlsl_write_expr(e, access_index.index)
    strings.write_byte(e.sb, ']')
    return !e.failed
}

/*
Finds the global a pointer expression is rooted in.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the pointer; loads are looked through.

Returns:

- The global handle and true, or a zero handle and false when the pointer is not rooted in a
  global.
*/
hlsl_pointer_index_root_global :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
) -> (
    gh: Ir_Global_Handle,
    ok: bool,
) {
    // Loads, member accesses and indexing are transparent: only the root
    // global matters.
    if int(handle) >= len(e.m.expressions) {
        return {}, false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        return kind.global, true
    case Ir_Expr_Access:
        return hlsl_pointer_index_root_global(e, kind.base)
    case Ir_Expr_Access_Index:
        return hlsl_pointer_index_root_global(e, kind.base)
    case Ir_Expr_Load:
        return hlsl_pointer_index_root_global(e, kind.pointer)
    }
    return {}, false
}

/*
Returns the static length of an indexable container type.

Inputs:

- `e`: HLSL emitter.
- `ty`: type handle of an array, vector or matrix.

Returns:

- The element count of an array, the width of a vector or the column count of a matrix; zero for
  any other type and for an array of unknown length.

Note:

- A matrix contributes its column count, which is the number of indexable rows in the transposed
  HLSL representation.
*/
hlsl_indexable_container_length :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) -> u32 {
    // Arrays contribute their element count, vectors their width and matrices
    // their column count.
    if int(ty) >= len(e.m.types) {
        return 0
    }
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Array_Type:
        count, ok := hlsl_array_count(e.m, ty)
        return ok ? count : 0
    case Ir_Vector_Type:
        return u32(inner.size)
    case Ir_Matrix_Type:
        return u32(inner.columns)
    }
    return 0
}

/*
Reports whether a dynamic index into a pointer has to be clamped.

Inputs:

- `e`: HLSL emitter; `options.restrict_indexing` must be on for any clamping.
- `base`: expression handle of the indexed pointer.
- `space`: address space of that pointer.

Returns:

- true when the index has to be clamped to the static bound.

Note:

- Storage and handle buffers rely on the backend's own bounds handling, a uniform buffer is only
  clamped when the explicit binding map asked for it, and local, private, workgroup and
  immediate memory is always clamped.
*/
hlsl_pointer_index_needs_restriction :: proc(
    e: ^Hlsl_Emitter,
    base: Ir_Expr_Handle,
    space: Ir_Address_Space,
) -> bool {
    // Storage and handle buffers have their own bounds handling; a uniform
    // buffer is only clamped when its binding map entry asked for it.
    if !e.options.restrict_indexing {
        return false
    }
    switch space {
    case .Storage, .Handle:
        return false
    case .Uniform:
        root, ok := hlsl_pointer_index_root_global(e, base)
        if !ok || int(root) >= len(e.m.globals) {
            return false
        }
        rb, has_binding := e.m.globals[int(root)].binding.?
        if !has_binding {
            return false
        }
        target, has_target := e.options.binding_map[rb]
        return has_target && target.restrict_indexing
    case .Ir_Function, .Private, .Work_Group, .Immediate:
        return true
    case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
        return false
    }
    return false
}

/*
Writes an index expression, clamped to a static bound when requested.

Inputs:

- `e`: HLSL emitter.
- `index`: expression handle of the index.
- `limit`: number of elements; zero disables clamping.
- `restrict`: true when the index has to be clamped.

Note:

- The clamped form is `min(uint(index), limit - 1)`, matching Naga's index check.
*/
hlsl_write_restricted_index :: proc(
    e: ^Hlsl_Emitter,
    index: Ir_Expr_Handle,
    limit: u32,
    restrict: bool,
) {
    // Clamping to limit - 1 keeps the index inside the container.
    sb := e.sb
    if restrict && limit > 0 {
        strings.write_string(sb, "min(uint(")
        hlsl_write_expr(e, index)
        fmt.sbprintf(sb, "), %du)", limit - 1)
    } else {
        hlsl_write_expr(e, index)
    }
}

/*
Writes an expression as an assignable HLSL lvalue.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the lvalue.

Returns:

- true when the lvalue was written; false after reporting a diagnostic.

Note:

- Globals are written by name or through their uniform instance, tight `matCx2` matrices and
  block-represented uniforms are refused because HLSL has no single lvalue for them, and storage
  pointers are expected to be lowered by the storage writer before they reach here.
*/
hlsl_write_lvalue :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle) -> bool {
    // Every assignable shape in one place, so member access and indexing share
    // the same handling.
    if e.failed || int(handle) >= len(e.m.expressions) {
        return !e.failed
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        g := &e.m.globals[int(kind.global)]
        #partial switch g.address_space {
        case .Private:
            strings.write_string(sb, e.global_names[kind.global])
            return true
        case .Work_Group:
            strings.write_string(sb, e.global_names[kind.global])
            return true
        case .Storage:
            hlsl_emit_error(e, expr.span, "internal error: storage lvalue emitted directly")
            return false
        case .Immediate:
            hlsl_emit_unsupported(
                e,
                expr.span,
                "HLSL immediate variables are read-only and cannot be used as lvalues",
            )
            return false
        case .Uniform:
            ubo_index, ok := e.ubo_by_global[kind.global]
            if !ok {
                hlsl_emit_error(e, expr.span, "internal error: missing uniform buffer info")
                return false
            }
            ubo := e.ubos[ubo_index]
            if ubo.is_tight_matrix {
                hlsl_emit_unsupported(
                    e,
                    expr.span,
                    "HLSL uniform matCx2 variables cannot be used as a single lvalue",
                )
                return false
            }
            if ubo.uses_block_repr {
                hlsl_emit_unsupported(
                    e,
                    expr.span,
                    "HLSL uniform block variables cannot be used as lvalues",
                )
                return false
            }
            strings.write_string(sb, ubo.instance_name)
            return true
        case:
            hlsl_emit_unsupported(e, expr.span, "unsupported global lvalue in HLSL")
            return false
        }
    case Ir_Expr_Local_Variable:
        strings.write_string(sb, hlsl_local_name(e, kind.local))
        return true
    case Ir_Expr_Function_Argument:
        if int(kind.index) >= len(e.cur_arg_names) || len(e.cur_arg_names[int(kind.index)]) == 0 {
            hlsl_emit_error(e, expr.span, "invalid function argument lvalue")
            return false
        }
        strings.write_string(sb, e.cur_arg_names[int(kind.index)])
        return true
    case Ir_Expr_Access:
        base_ptr_ty := e.m.expressions[int(kind.base)].ty
        ptr, is_ptr := ir_type_get(e.m, base_ptr_ty).inner.(Ir_Pointer_Type)
        if !is_ptr {
            hlsl_emit_error(e, expr.span, "internal error: struct member access on non-pointer")
            return false
        }
        if _, is_tight := hlsl_resolve_ubo_tight_matrix_ptr(e, handle); is_tight {
            hlsl_emit_unsupported(
                e,
                expr.span,
                "HLSL uniform matCx2 members cannot be used as a single lvalue",
            )
            return false
        }
        if !hlsl_write_lvalue(e, kind.base) {
            return false
        }
        base_inner := ir_type_get(e.m, ptr.base).inner
        #partial switch base in base_inner {
        case Ir_Struct_Type:
            strings.write_byte(sb, '.')
            strings.write_string(sb, hlsl_struct_field_name(e, ptr.base, int(kind.index)))
            return true
        case Ir_Vector_Type:
            hlsl_write_component_access(sb, int(kind.index))
            return true
        case Ir_Matrix_Type, Ir_Array_Type:
            fmt.sbprintf(sb, "[%d]", kind.index)
            return true
        }
        hlsl_emit_unsupported(e, expr.span, "unsupported member lvalue in HLSL")
        return false
    case Ir_Expr_Access_Index:
        if info, ok := hlsl_resolve_ubo_tight_matrix_ptr(e, kind.base); ok {
            if value, eval_ok := hlsl_eval_const_i64(e.m, kind.index); eval_ok {
                return hlsl_write_ubo_tight_column_lvalue(e, info, int(value))
            }
            hlsl_emit_unsupported(
                e,
                expr.span,
                "dynamic indexing of a HLSL uniform matCx2 column cannot be used as an lvalue",
            )
            return false
        }
        base_expr := &e.m.expressions[int(kind.base)]
        base_limit: u32
        base_restrict := false
        if base_ptr, is_ptr := ir_type_get(e.m, base_expr.ty).inner.(Ir_Pointer_Type); is_ptr {
            base_limit = hlsl_indexable_container_length(e, base_ptr.base)
            base_restrict = hlsl_pointer_index_needs_restriction(
                e,
                kind.base,
                base_ptr.address_space,
            )
        }
        if !hlsl_write_lvalue(e, kind.base) {
            return false
        }
        strings.write_byte(sb, '[')
        hlsl_write_restricted_index(e, kind.index, base_limit, base_restrict)
        strings.write_byte(sb, ']')
        return !e.failed
    case Ir_Expr_Load:
        return hlsl_write_lvalue(e, kind.pointer)
    }
    hlsl_emit_unsupported(e, expr.span, "expression is not assignable in the HLSL backend")
    return false
}

/*
Writes one expression in HLSL.

Inputs:

- `e`: HLSL emitter; the text goes to `e.sb` and diagnostics are reported on it.
- `handle`: expression handle to write.

Note:

- A load is tried against the immediate, storage, workgroup, uniform block, uniform struct and
  tight matrix writers in that order before the plain lvalue path is used, so a pointer
  expression never needs an explicit dereference.
*/
hlsl_write_expr :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle) {
    // Loads are tried against each memory kind first, so a pointer never needs
    // an explicit dereference in the generated source.
    if e.failed || int(handle) >= len(e.m.expressions) {
        if !e.failed {
            hlsl_emit_error(e, {}, "expression handle out of range in HLSL backend")
        }
        return
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    #partial switch kind in expr.kind {
    case Ir_Expr_Literal:
        shape, shape_ok := hlsl_get_type_shape(e.m, expr.ty)
        if shape_ok && shape.kind == .Scalar {
            hlsl_write_scalar_literal(sb, shape.scalar, kind.value)
        } else {
            #partial switch v in kind.value {
            case bool:
                hlsl_write_scalar_literal(sb, .Bool, v)
            case i32:
                hlsl_write_scalar_literal(sb, .I32, v)
            case u32:
                hlsl_write_scalar_literal(sb, .U32, v)
            case f32:
                hlsl_write_scalar_literal(sb, .F32, v)
            case f16:
                hlsl_write_scalar_literal(sb, .F32, f32(v))
            case i64:
                hlsl_write_scalar_literal(sb, .I32, i32(v))
            case u64:
                hlsl_write_scalar_literal(sb, .U32, u32(v))
            case f64:
                hlsl_write_scalar_literal(sb, .F32, f32(v))
            }
        }
    case Ir_Expr_Zero_Value:
        hlsl_write_zero_value(e, sb, expr.ty)
    case Ir_Expr_Constant:
        name, ok := e.constant_names[kind.constant]
        if !ok {
            name = hlsl_ensure_constant_name(e, kind.constant)
        }
        strings.write_string(sb, name)
    case Ir_Expr_Override:
        name, ok := e.override_names[kind.handle]
        if !ok {
            name = hlsl_ensure_override_name(e, kind.handle)
        }
        strings.write_string(sb, name)
    case Ir_Expr_Global_Reference:
        g := &e.m.globals[int(kind.global)]
        if g.address_space == .Handle {
            if name, ok := e.global_names[kind.global]; ok {
                strings.write_string(sb, name)
            } else {
                hlsl_emit_error(e, expr.span, "internal error: missing handle global '%s'", g.name)
            }
            return
        }
        hlsl_write_lvalue(e, handle)
    case Ir_Expr_Local_Variable:
        strings.write_string(sb, hlsl_local_name(e, kind.local))
    case Ir_Expr_Function_Argument:
        if int(kind.index) >= len(e.cur_arg_names) || len(e.cur_arg_names[int(kind.index)]) == 0 {
            hlsl_emit_error(e, expr.span, "invalid function argument index")
            return
        }
        strings.write_string(sb, e.cur_arg_names[int(kind.index)])
    case Ir_Expr_Load:
        if hlsl_try_write_immediate_load(e, kind.pointer, expr.ty) {
            return
        }
        if hlsl_try_write_storage_load(e, kind.pointer, expr.ty) {
            return
        }
        if hlsl_try_write_workgroup_load(e, kind.pointer, expr.ty) {
            return
        }
        if hlsl_try_write_ubo_block_load(e, kind.pointer, expr.ty) {
            return
        }
        if hlsl_try_write_ubo_struct_load(e, kind.pointer) {
            return
        }
        if !hlsl_try_write_ubo_tight_load(e, kind.pointer) {
            if !hlsl_write_lvalue(e, kind.pointer) {
                return
            }
        }
    case Ir_Expr_Access:
        if !hlsl_write_lvalue(e, handle) {
            return
        }
    case Ir_Expr_Access_Index:
        if !hlsl_write_lvalue(e, handle) {
            return
        }
    case Ir_Expr_Access_Value:
        base_expr := &e.m.expressions[int(kind.base)]
        hlsl_write_expr(e, kind.base)
        #partial switch _ in ir_type_get(e.m, base_expr.ty).inner {
        case Ir_Struct_Type:
            strings.write_byte(sb, '.')
            strings.write_string(sb, hlsl_struct_field_name(e, base_expr.ty, int(kind.index)))
        case Ir_Vector_Type:
            hlsl_write_component_access(sb, int(kind.index))
        case Ir_Matrix_Type, Ir_Array_Type:
            fmt.sbprintf(sb, "[%d]", kind.index)
        case:
            hlsl_emit_unsupported(e, expr.span, "unsupported value member access in HLSL")
        }
    case Ir_Expr_Access_Index_Value:
        base_expr := &e.m.expressions[int(kind.base)]
        hlsl_write_expr(e, kind.base)
        strings.write_byte(sb, '[')
        hlsl_write_restricted_index(
            e,
            kind.index,
            hlsl_indexable_container_length(e, base_expr.ty),
            e.options.restrict_indexing,
        )
        strings.write_byte(sb, ']')
    case Ir_Expr_Swizzle:
        hlsl_write_expr(e, kind.base)
        hlsl_write_swizzle_components(sb, kind.components, kind.size)
    case Ir_Expr_Splat:
        strings.write_byte(sb, '(')
        hlsl_write_expr(e, kind.value)
        strings.write_string(sb, ").")
        shape, shape_ok := hlsl_get_type_shape(e.m, expr.ty)
        if shape_ok && shape.kind == .Vector {
            letters := [4]u8{'x', 'x', 'x', 'x'}
            for i in 0 ..< int(shape.size) {
                strings.write_byte(sb, letters[i])
            }
        } else {
            strings.write_byte(sb, 'x')
        }
    case Ir_Expr_Compose:
        hlsl_emit_compose_expr(e, kind, expr.ty)
    case Ir_Expr_Unary:
        hlsl_emit_unary_expr(e, kind, expr.ty)
    case Ir_Expr_Binary:
        hlsl_emit_binary_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Select:
        hlsl_emit_select_expr(e, kind, expr.ty)
    case Ir_Expr_Call_Result:
        if name, ok := e.call_results[handle]; ok {
            strings.write_string(sb, name)
        } else {
            hlsl_emit_error(e, expr.span, "call result used before call statement")
        }
    case Ir_Expr_Math:
        hlsl_emit_math_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Relational:
        arg_expr := &e.m.expressions[int(kind.argument)]
        arg_shape, arg_ok := hlsl_get_type_shape(e.m, arg_expr.ty)
        if arg_ok && arg_shape.kind == .Scalar {
            hlsl_write_expr(e, kind.argument)
        } else {
            strings.write_string(sb, kind.fun == .All ? "all(" : "any(")
            hlsl_write_expr(e, kind.argument)
            strings.write_byte(sb, ')')
        }
    case Ir_Expr_Derivative:
        name := "ddx"
        if kind.axis == .Width && (kind.control == .Coarse || kind.control == .Fine) {
            suffix := kind.control == .Coarse ? "_coarse" : "_fine"
            strings.write_string(sb, "(abs(ddx")
            strings.write_string(sb, suffix)
            strings.write_byte(sb, '(')
            hlsl_write_expr(e, kind.expr)
            strings.write_string(sb, ")) + abs(ddy")
            strings.write_string(sb, suffix)
            strings.write_byte(sb, '(')
            hlsl_write_expr(e, kind.expr)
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
        hlsl_write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
    case Ir_Expr_As:
        hlsl_emit_as_expr(e, kind, expr.ty)
    case Ir_Expr_Bitcast:
        hlsl_emit_bitcast_expr(e, kind, expr.ty)
    case Ir_Expr_Array_Length:
        hlsl_emit_unsupported(e, expr.span, "HLSL does not support arrayLength")
    case Ir_Expr_Image_Sample:
        hlsl_emit_image_sample_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Image_Load:
        hlsl_emit_image_load_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Image_Query:
        hlsl_emit_image_query_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Atomic_Result:
        if name, ok := e.call_results[handle]; ok {
            strings.write_string(sb, name)
        } else {
            hlsl_emit_error(e, expr.span, "atomic result used before atomic statement")
        }
    case Ir_Expr_Workgroup_Uniform_Load:
        hlsl_emit_workgroup_uniform_load_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Image_Gather:
        hlsl_emit_image_gather_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Subgroup_Collective,
         Ir_Expr_Subgroup_Ballot,
         Ir_Expr_Subgroup_Elect,
         Ir_Expr_Subgroup_Gather:
        hlsl_emit_unsupported(e, expr.span, "HLSL backend does not support subgroup operations")
    }
}

/*
Lowers `workgroupUniformLoad` to two barriers and a hoisted temporary.

Inputs:

- `e`: HLSL emitter; `e.hoist` must be set, because the load needs statements.
- `handle`: expression handle of the whole expression, used as the temporary key.
- `kind`: the workgroup uniform load to lower.
- `result_ty`: type of the loaded value.

Note:

- The barriers are what makes the load uniform across the workgroup: every thread must have
  written before any reads, and the read must finish before anyone writes again. The statements
  go to `e.hoist` while the expression itself becomes the temporary's name, which is how an
  expression that needs statements can still be part of a larger expression.
*/
hlsl_emit_workgroup_uniform_load_expr :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Workgroup_Uniform_Load,
    result_ty: Ir_Type_Handle,
) {
    // The statements cannot be part of an expression, so they go to the hoist
    // builder while the expression itself becomes the temporary's name.
    span := e.m.expressions[int(handle)].span
    if e.hoist == nil {
        hlsl_emit_unsupported(e, span, "workgroupUniformLoad requires a statement context in HLSL")
        return
    }
    if int(kind.pointer) >= len(e.m.expressions) {
        hlsl_emit_error(e, span, "invalid workgroupUniformLoad pointer expression")
        return
    }
    ptr_ty := e.m.expressions[int(kind.pointer)].ty
    ptr, is_ptr := ir_type_get(e.m, ptr_ty).inner.(Ir_Pointer_Type)
    if !is_ptr || ptr.address_space != .Work_Group {
        hlsl_emit_unsupported(e, span, "HLSL workgroupUniformLoad requires a workgroup pointer")
        return
    }
    workgroup_offset := ""
    if e.workgroup_flat {
        off, off_ok := hlsl_workgroup_offset_text(e, kind.pointer)
        if !off_ok {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL cannot compute the workgroup memory offset for workgroupUniformLoad",
            )
            return
        }
        workgroup_offset = off
    }
    result_sb := e.sb
    // Switching the builder redirects every nested write into the hoist buffer.
    // The barriers make the value uniform across the workgroup.
    e.sb = e.hoist
    defer e.sb = result_sb
    sb := e.sb
    indent := e.cur_indent

    temp := hlsl_fresh_temp(e, "oda_wgload_")
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "GroupMemoryBarrierWithGroupSync();\n")
    atomic, is_atomic := ir_type_get(e.m, ptr.base).inner.(Ir_Atomic_Type)
    if is_atomic {
        if atomic.scalar != .I32 && atomic.scalar != .U32 {
            hlsl_emit_unsupported(
                e,
                span,
                "HLSL workgroupUniformLoad only supports i32 and u32 atomics",
            )
            return
        }
        zero_text := hlsl_atomic_zero_literal(atomic.scalar)
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_scalar_type(sb, atomic.scalar) {
            return
        }
        fmt.sbprintf(sb, " %s = %s;\n", temp, zero_text)
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "InterlockedOr(")
        if e.workgroup_flat {
            fmt.sbprintf(sb, "oda_wg_mem[((%s) >> 2u)]", workgroup_offset)
        } else if !hlsl_write_lvalue(e, kind.pointer) {
            return
        }
        fmt.sbprintf(sb, ", %s, %s);\n", zero_text, temp)
    } else {
        hlsl_write_indent_n(sb, indent)
        if !hlsl_write_type_decl(e, sb, result_ty, temp) {
            return
        }
        strings.write_string(sb, " = ")
        if e.workgroup_flat {
            if !hlsl_write_workgroup_load_value(e, result_ty, workgroup_offset) {
                hlsl_emit_unsupported(e, span, "HLSL cannot load this type from workgroup memory")
                return
            }
        } else if !hlsl_write_lvalue(e, kind.pointer) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "GroupMemoryBarrierWithGroupSync();\n")
    if e.failed {
        return
    }
    e.call_results[handle] = temp
    strings.write_string(result_sb, temp)
}

/*
Writes a WGSL constructor expression.

Inputs:

- `e`: HLSL emitter.
- `kind`: the compose expression with its component operands.
- `result_ty`: type being constructed.

Note:

- Each case follows the HLSL constructor shape: a scalar splat becomes `(v).xxxx`, matrix
  construction keeps the transposed row layout described in `hlsl_write_const_matrix`, and
  structs and arrays call the generated constructors because HLSL has no literal form for them.
*/
hlsl_emit_compose_expr :: proc(e: ^Hlsl_Emitter, kind: Ir_Expr_Compose, result_ty: Ir_Type_Handle) {
    // Splats, matrix construction and aggregate constructors are spelled
    // differently in HLSL, so each has its own case.
    sb := e.sb
    if int(result_ty) >= len(e.m.types) {
        hlsl_emit_error(e, e.ep.span, "invalid compose result type")
        return
    }
    inner := ir_type_get(e.m, result_ty).inner
    #partial switch t in inner {
    case Ir_Scalar_Type:
        if len(kind.components) > 0 {
            hlsl_write_expr(e, kind.components[0])
        } else {
            hlsl_write_zero_scalar(sb, t.kind)
        }
        return
    case Ir_Vector_Type:
        if len(kind.components) == 1 {
            comp_expr := &e.m.expressions[int(kind.components[0])]
            comp_shape, comp_ok := hlsl_get_type_shape(e.m, comp_expr.ty)
            if comp_ok && comp_shape.kind == .Scalar {
                strings.write_byte(sb, '(')
                hlsl_write_expr(e, kind.components[0])
                strings.write_string(sb, ").")
                for _ in 0 ..< int(t.size) {
                    strings.write_byte(sb, 'x')
                }
                return
            }
        }
        if !hlsl_write_vector_type_name(sb, t.scalar, t.size) {
            return
        }
        strings.write_byte(sb, '(')
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            hlsl_write_expr(e, comp)
        }
        strings.write_byte(sb, ')')
        return
    case Ir_Matrix_Type:
        cols := int(t.columns)
        rows := int(t.rows)
        all_scalars := len(kind.components) == cols * rows
        if all_scalars {
            for comp in kind.components {
                cs, cok := hlsl_get_type_shape(e.m, e.m.expressions[int(comp)].ty)
                if !cok || cs.kind != .Scalar {
                    all_scalars = false
                    break
                }
            }
        }
        if !hlsl_write_matrix_type_name(sb, t.columns, t.rows, t.scalar) {
            return
        }
        strings.write_byte(sb, '(')
        if all_scalars {
            for c in 0 ..< cols {
                if c > 0 {
                    strings.write_string(sb, ", ")
                }
                if !hlsl_write_vector_type_name(sb, t.scalar, t.rows) {
                    return
                }
                strings.write_byte(sb, '(')
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    hlsl_write_expr(e, kind.components[c * rows + r])
                }
                strings.write_byte(sb, ')')
            }
        } else if len(kind.components) == 1 {
            comp := kind.components[0]
            for c in 0 ..< cols {
                if c > 0 {
                    strings.write_string(sb, ", ")
                }
                if !hlsl_write_vector_type_name(sb, t.scalar, t.rows) {
                    return
                }
                strings.write_byte(sb, '(')
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    strings.write_byte(sb, '(')
                    hlsl_write_expr(e, comp)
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
                hlsl_write_expr(e, comp)
            }
        } else {
            for comp, i in kind.components {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                hlsl_write_expr(e, comp)
            }
        }
        strings.write_byte(sb, ')')
        return
    case Ir_Struct_Type:
        strings.write_string(sb, hlsl_compose_ctor_name(result_ty))
        strings.write_byte(sb, '(')
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            hlsl_write_expr(e, comp)
        }
        strings.write_byte(sb, ')')
        return
    case Ir_Array_Type:
        count, ok := hlsl_array_count(e.m, result_ty)
        if !ok {
            hlsl_emit_unsupported(
                e,
                ir_type_get(e.m, result_ty).span,
                "HLSL does not support unresolved array constructors",
            )
            return
        }
        strings.write_string(sb, hlsl_compose_ctor_name(result_ty))
        strings.write_byte(sb, '(')
        for i in 0 ..< int(count) {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if i < len(kind.components) {
                hlsl_write_expr(e, kind.components[i])
            } else {
                hlsl_write_zero_value(e, sb, t.base)
            }
        }
        strings.write_byte(sb, ')')
        return
    }
    hlsl_emit_unsupported(
        e,
        ir_type_get(e.m, result_ty).span,
        "unsupported constructor type in HLSL",
    )
}

/*
Writes a unary operator expression.

Inputs:

- `e`: HLSL emitter.
- `kind`: the unary expression to write.
- `result_ty`: type of the result; unused.

Note:

- A vector logical not is expanded lane by lane, because HLSL has no component-wise logical
  negation for bool vectors.
*/
hlsl_emit_unary_expr :: proc(e: ^Hlsl_Emitter, kind: Ir_Expr_Unary, result_ty: Ir_Type_Handle) {
    // Negation and bitwise not are parenthesised; a vector logical not has to
    // be expanded per lane.
    sb := e.sb
    _ = result_ty
    #partial switch kind.op {
    case .Negate:
        strings.write_string(sb, "-(")
        hlsl_write_expr(e, kind.operand)
        strings.write_byte(sb, ')')
    case .Logical_Not:
        operand_expr := &e.m.expressions[int(kind.operand)]
        shape, shape_ok := hlsl_get_type_shape(e.m, operand_expr.ty)
        if shape_ok && shape.kind == .Vector {
            if !hlsl_write_vector_type_name(sb, .Bool, shape.size) {
                return
            }
            strings.write_byte(sb, '(')
            for lane in 0 ..< int(shape.size) {
                if lane > 0 {
                    strings.write_string(sb, ", ")
                }
                strings.write_byte(sb, '!')
                hlsl_write_expr_for_lane(e, kind.operand, lane, shape.size)
            }
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "!(")
            hlsl_write_expr(e, kind.operand)
            strings.write_byte(sb, ')')
        }
    case .Bitwise_Not:
        strings.write_string(sb, "~(")
        hlsl_write_expr(e, kind.operand)
        strings.write_byte(sb, ')')
    }
}

/*
Writes an operand, broadcasting a scalar to the target vector shape.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the operand.
- `target`: shape the operator works in.

Note:

- The broadcast is written out as a swizzle so the operand's type is explicit in the generated
  source.
*/
hlsl_write_splatted_operand :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    target: Hlsl_Type_Shape,
) {
    // A scalar operand is broadcast to the vector shape explicitly.
    operand_expr := &e.m.expressions[int(handle)]
    shape, ok := hlsl_get_type_shape(e.m, operand_expr.ty)
    if ok && shape.kind == .Scalar && target.kind == .Vector {
        strings.write_byte(e.sb, '(')
        hlsl_write_expr(e, handle)
        strings.write_string(e.sb, ").")
        for _ in 0 ..< int(target.size) {
            strings.write_byte(e.sb, 'x')
        }
    } else {
        hlsl_write_expr(e, handle)
    }
}

/*
Writes a binary operator expression.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the whole expression, used for spans.
- `kind`: the binary expression to write.
- `result_ty`: type of the result.

Note:

- Matrix multiplication is emitted as `mul(right, left)` because WGSL matrices are stored as
  their HLSL transpose, floating point modulo becomes `fmod`, and a comparison of vectors
  expands per lane when the result is a bool vector.
*/
hlsl_emit_binary_expr :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Binary,
    result_ty: Ir_Type_Handle,
) {
    // Comparisons and logical operators first, then the arithmetic forms that
    // need a special spelling.
    sb := e.sb
    left_expr := &e.m.expressions[int(kind.left)]
    right_expr := &e.m.expressions[int(kind.right)]
    left_shape, left_ok := hlsl_get_type_shape(e.m, left_expr.ty)
    right_shape, right_ok := hlsl_get_type_shape(e.m, right_expr.ty)
    result_shape, result_ok := hlsl_get_type_shape(e.m, result_ty)
    if !left_ok || !right_ok || !result_ok {
        hlsl_emit_unsupported(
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
            target: Hlsl_Type_Shape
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
                hlsl_write_shape_type_name(sb, result_shape, .Bool)
                strings.write_byte(sb, '(')
                for lane in 0 ..< int(target.size) {
                    if lane > 0 {
                        strings.write_string(sb, ", ")
                    }
                    strings.write_byte(sb, '(')
                    hlsl_write_expr_for_lane(e, kind.left, lane, target.size)
                    fmt.sbprintf(sb, " %s ", op)
                    hlsl_write_expr_for_lane(e, kind.right, lane, target.size)
                    strings.write_byte(sb, ')')
                }
                strings.write_byte(sb, ')')
                return
            }
            strings.write_byte(sb, '(')
            hlsl_write_splatted_operand(e, kind.left, target)
            fmt.sbprintf(sb, " %s ", op)
            hlsl_write_splatted_operand(e, kind.right, target)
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
        hlsl_write_expr(e, kind.left)
        fmt.sbprintf(sb, " %s ", op)
        hlsl_write_expr(e, kind.right)
        strings.write_byte(sb, ')')
        return
    case .Logical_And, .Logical_Or, .And, .Or, .Xor:
        if scalar == .Bool {
            if result_shape.kind == .Vector {
                hlsl_emit_vector_bool_binary(e, kind, result_shape)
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
            hlsl_write_expr(e, kind.left)
            fmt.sbprintf(sb, " %s ", op)
            hlsl_write_expr(e, kind.right)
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
            hlsl_write_splatted_operand(e, kind.left, result_shape)
            fmt.sbprintf(sb, " %s ", op)
            hlsl_write_splatted_operand(e, kind.right, result_shape)
        } else {
            hlsl_write_expr(e, kind.left)
            fmt.sbprintf(sb, " %s ", op)
            hlsl_write_expr(e, kind.right)
        }
        strings.write_byte(sb, ')')
        return
    }

    if kind.op == .Modulo {
        if scalar == .F32 || scalar == .F16 || scalar == .F64 {
            strings.write_string(sb, "fmod(")
            if result_shape.kind == .Vector {
                hlsl_write_splatted_operand(e, kind.left, result_shape)
                strings.write_string(sb, ", ")
                hlsl_write_splatted_operand(e, kind.right, result_shape)
            } else {
                hlsl_write_expr(e, kind.left)
                strings.write_string(sb, ", ")
                hlsl_write_expr(e, kind.right)
            }
            strings.write_byte(sb, ')')
        } else {
            strings.write_byte(sb, '(')
            if result_shape.kind == .Vector {
                hlsl_write_splatted_operand(e, kind.left, result_shape)
                strings.write_string(sb, " % ")
                hlsl_write_splatted_operand(e, kind.right, result_shape)
            } else {
                hlsl_write_expr(e, kind.left)
                strings.write_string(sb, " % ")
                hlsl_write_expr(e, kind.right)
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
        hlsl_write_expr(e, kind.right)
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, kind.left)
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
            hlsl_write_splatted_operand(e, kind.left, result_shape)
            fmt.sbprintf(sb, " %s ", op)
            hlsl_write_splatted_operand(e, kind.right, result_shape)
        } else {
            hlsl_write_expr(e, kind.left)
            fmt.sbprintf(sb, " %s ", op)
            hlsl_write_expr(e, kind.right)
        }
    } else {
        hlsl_write_expr(e, kind.left)
        fmt.sbprintf(sb, " %s ", op)
        hlsl_write_expr(e, kind.right)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a logical operator on bool vectors, lane by lane.

Inputs:

- `e`: HLSL emitter.
- `kind`: the binary expression; only the logical, and/or/xor forms reach here.
- `result_shape`: shape of the result vector.
*/
hlsl_emit_vector_bool_binary :: proc(
    e: ^Hlsl_Emitter,
    kind: Ir_Expr_Binary,
    result_shape: Hlsl_Type_Shape,
) {
    // HLSL has no component-wise logical operator for bool vectors, so every
    // lane gets its own parenthesised operator.
    sb := e.sb
    if !hlsl_write_vector_type_name(sb, .Bool, result_shape.size) {
        return
    }
    strings.write_byte(sb, '(')
    for lane in 0 ..< int(result_shape.size) {
        if lane > 0 {
            strings.write_string(sb, ", ")
        }
        strings.write_byte(sb, '(')
        hlsl_write_expr_for_lane(e, kind.left, lane, result_shape.size)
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
        hlsl_write_expr_for_lane(e, kind.right, lane, result_shape.size)
        strings.write_byte(sb, ')')
    }
    strings.write_byte(sb, ')')
}

/*
Writes one lane of a vector expression.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the operand.
- `lane`: lane index to select.
- `size`: lane count of the enclosing vector; unused, kept because every call site has it at
  hand.

Note:

- A scalar operand is written unchanged, which is how a scalar is broadcast inside a per-lane
  expansion.
*/
hlsl_write_expr_for_lane :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle, lane: int, size: u8) {
    // The operand is parenthesised before the swizzle so a compound expression
    // keeps its meaning.
    expr := &e.m.expressions[int(handle)]
    shape, ok := hlsl_get_type_shape(e.m, expr.ty)
    if ok && shape.kind == .Vector {
        strings.write_byte(e.sb, '(')
        hlsl_write_expr(e, handle)
        strings.write_byte(e.sb, ')')
        hlsl_write_component_access(e.sb, lane)
    } else {
        _ = size
        hlsl_write_expr(e, handle)
    }
}

/*
Writes a WGSL `select(reject, accept, condition)`.

Inputs:

- `e`: HLSL emitter.
- `kind`: the select expression.
- `result_ty`: type of the selected value.

Note:

- A scalar condition becomes a ternary. A bool vector condition is expanded lane by lane,
  because the HLSL conditional operator needs a scalar condition. Aggregate results are refused:
  HLSL cannot select between structs or arrays.
*/
hlsl_emit_select_expr :: proc(e: ^Hlsl_Emitter, kind: Ir_Expr_Select, result_ty: Ir_Type_Handle) {
    sb := e.sb
    result_shape, result_ok := hlsl_get_type_shape(e.m, result_ty)
    // HLSL has no conditional form for structs or arrays.
    if !result_ok {
        hlsl_emit_unsupported(
            e,
            e.m.expressions[int(kind.accept)].span,
            "HLSL cannot select between struct or array values",
        )
        return
    }
    cond_expr := &e.m.expressions[int(kind.condition)]
    cond_shape, cond_ok := hlsl_get_type_shape(e.m, cond_expr.ty)
    // A scalar condition is a plain ternary, which is all HLSL allows.
    if !cond_ok ||
       cond_shape.kind != .Vector ||
       result_shape.kind != .Vector ||
       cond_shape.size != result_shape.size {
        strings.write_byte(sb, '(')
        hlsl_write_expr(e, kind.condition)
        strings.write_string(sb, " ? ")
        hlsl_write_expr(e, kind.accept)
        strings.write_string(sb, " : ")
        hlsl_write_expr(e, kind.reject)
        strings.write_byte(sb, ')')
        return
    }
    // A bool vector condition selects component-wise, so expand it per lane.
    if !hlsl_write_vector_type_name(sb, result_shape.scalar, result_shape.size) {
        return
    }
    strings.write_byte(sb, '(')
    for lane in 0 ..< int(result_shape.size) {
        if lane > 0 {
            strings.write_string(sb, ", ")
        }
        strings.write_byte(sb, '(')
        hlsl_write_expr_for_lane(e, kind.condition, lane, result_shape.size)
        strings.write_string(sb, " ? ")
        hlsl_write_expr_for_lane(e, kind.accept, lane, result_shape.size)
        strings.write_string(sb, " : ")
        hlsl_write_expr_for_lane(e, kind.reject, lane, result_shape.size)
        strings.write_byte(sb, ')')
    }
    strings.write_byte(sb, ')')
}

/*
Writes a WGSL conversion expression.

Inputs:

- `e`: HLSL emitter.
- `kind`: the conversion to write.
- `result_ty`: destination type.

Note:

- Identity conversions write the operand alone, conversions to bool compare against the zero of
  the source type, and the remaining conversions become an HLSL constructor call, which converts
  and truncates the way WGSL does.
*/
hlsl_emit_as_expr :: proc(e: ^Hlsl_Emitter, kind: Ir_Expr_As, result_ty: Ir_Type_Handle) {
    // Identity conversions, then matrices, then the bool cases, and finally a
    // constructor call for the remaining numeric conversions.
    sb := e.sb
    operand_expr := &e.m.expressions[int(kind.expr)]
    src_shape, src_ok := hlsl_get_type_shape(e.m, operand_expr.ty)
    dst_shape, dst_ok := hlsl_get_type_shape(e.m, result_ty)
    if !src_ok || !dst_ok {
        hlsl_write_expr(e, kind.expr)
        return
    }
    if src_shape.kind == dst_shape.kind &&
       src_shape.size == dst_shape.size &&
       src_shape.columns == dst_shape.columns &&
       src_shape.rows == dst_shape.rows &&
       src_shape.scalar == dst_shape.scalar {
        hlsl_write_expr(e, kind.expr)
        return
    }
    if src_shape.kind == .Matrix || dst_shape.kind == .Matrix {
        hlsl_write_expr(e, kind.expr)
        return
    }
    if dst_shape.scalar == .Bool {
        if src_shape.scalar == .Bool {
            hlsl_write_expr(e, kind.expr)
            return
        }
        strings.write_byte(sb, '(')
        hlsl_write_expr(e, kind.expr)
        strings.write_string(sb, " != ")
        hlsl_write_zero_scalar(sb, src_shape.scalar)
        strings.write_byte(sb, ')')
        return
    }
    if !hlsl_write_shape_type_name_checked(sb, dst_shape, dst_shape.scalar) {
        return
    }
    strings.write_byte(sb, '(')
    hlsl_write_expr(e, kind.expr)
    strings.write_byte(sb, ')')
}

/*
Writes the HLSL type name of a shape, reporting whether it is expressible.

Inputs:

- `sb`: output builder.
- `shape`: the shape to name.
- `scalar`: element scalar kind.

Returns:

- true when a type name was written; false for a shape or element type HLSL cannot spell.
*/
hlsl_write_shape_type_name_checked :: proc(
    sb: ^strings.Builder,
    shape: Hlsl_Type_Shape,
    scalar: Ir_Scalar_Kind,
) -> bool {
    // A shape HLSL cannot name in one word is refused instead of written wrong.
    if shape.kind == .Scalar {
        return hlsl_write_scalar_type(sb, scalar)
    }
    if shape.kind == .Vector {
        return hlsl_write_vector_type_name(sb, scalar, shape.size)
    }
    if shape.kind == .Matrix {
        return hlsl_write_matrix_type_name(sb, shape.columns, shape.rows, scalar)
    }
    return false
}

/*
Writes a WGSL `bitcast`.

Inputs:

- `e`: HLSL emitter.
- `kind`: the bitcast expression.
- `result_ty`: destination type.

Note:

- 32-bit bitcasts use the `asfloat`, `asint` and `asuint` intrinsics, 64-bit float bitcasts call
  the generated helpers, and 64-bit integer to integer bitcasts are a plain constructor because
  same-width integer conversion keeps the bits. Every other width or shape combination is
  refused.
*/
hlsl_emit_bitcast_expr :: proc(e: ^Hlsl_Emitter, kind: Ir_Expr_Bitcast, result_ty: Ir_Type_Handle) {
    sb := e.sb
    operand_expr := &e.m.expressions[int(kind.expr)]
    src_shape, src_ok := hlsl_get_type_shape(e.m, operand_expr.ty)
    dst_shape, dst_ok := hlsl_get_type_shape(e.m, result_ty)
    if !src_ok ||
       !dst_ok ||
       src_shape.kind == .Matrix ||
       dst_shape.kind == .Matrix ||
       src_shape.size != dst_shape.size ||
       src_shape.kind != dst_shape.kind {
        hlsl_emit_unsupported(e, e.ep.span, "HLSL does not support this bitcast")
        return
    }
    if src_shape.scalar == dst_shape.scalar {
        hlsl_write_expr(e, kind.expr)
        return
    }
    src_width := hlsl_scalar_kind_width(src_shape.scalar)
    dst_width := hlsl_scalar_kind_width(dst_shape.scalar)
    if src_width != dst_width {
        hlsl_emit_unsupported(e, e.ep.span, "HLSL does not support this bitcast")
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
            hlsl_emit_unsupported(e, e.ep.span, "HLSL does not support this bitcast")
            return
        }
        strings.write_string(sb, name)
        strings.write_byte(sb, '(')
        hlsl_write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
        return
    }
    if src_width == 8 {
        is_float_src := src_shape.scalar == .F64
        is_float_dst := dst_shape.scalar == .F64
        if !is_float_src && !is_float_dst {
            if !hlsl_write_shape_type_name_checked(sb, dst_shape, dst_shape.scalar) {
                return
            }
            strings.write_byte(sb, '(')
            hlsl_write_expr(e, kind.expr)
            strings.write_byte(sb, ')')
            return
        }
        if is_float_src && is_float_dst {
            hlsl_write_expr(e, kind.expr)
            return
        }
        if !hlsl_scalar_kind_supported_for_target(e, .I64) {
            hlsl_emit_unsupported(e, e.ep.span, "HLSL target does not support 64-bit bitcasts")
            return
        }
        // f64 <-> i64/u64 helpers use asuint(double, out uint, out uint) and
        // asdouble(uint, uint), both available in FXC and DXC.
        // Dedicated scalar helper calls; vector forms are refused below.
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
            hlsl_write_expr(e, kind.expr)
            strings.write_byte(sb, ')')
            return
        }
        hlsl_emit_unsupported(e, e.ep.span, "HLSL does not support this vector bitcast")
        return
    }
    hlsl_emit_unsupported(e, e.ep.span, "HLSL does not support this bitcast")
}

/*
Writes a call to one intrinsic or helper with a fixed argument list.

Inputs:

- `e`: HLSL emitter.
- `name`: HLSL intrinsic or helper name.
- `args`: expression handles passed in order.
*/
hlsl_write_math_call :: proc(e: ^Hlsl_Emitter, name: string, args: []Ir_Expr_Handle) {
    // Name and argument list are written as given; the caller chooses both.
    sb := e.sb
    strings.write_string(sb, name)
    strings.write_byte(sb, '(')
    for arg, i in args {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        hlsl_write_expr(e, arg)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a comma-separated argument list.

Inputs:

- `e`: HLSL emitter.
- `args`: expression handles to write in order.

Note:

- Nothing in the HLSL backend calls this; `hlsl_write_math_call` covers the call sites that
  exist.
*/
hlsl_write_call_arg_handles :: proc(e: ^Hlsl_Emitter, args: []Ir_Expr_Handle) {
    // Write the handles in order, separated by commas.
    sb := e.sb
    for arg, i in args {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        hlsl_write_expr(e, arg)
    }
}

/*
Writes a WGSL math builtin.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the whole expression, used for spans.
- `kind`: the math expression and its argument handles.
- `result_ty`: type of the result.

Note:

- The builtins HLSL has no direct intrinsic for are expanded here: the inverse hyperbolic
  functions, the integer dot product, the bit scan and bitfield family, the pack family and the
  quantize step. `frexp` and `modf` call the generated wrappers instead, because HLSL returns
  their second result through an out parameter.
*/
hlsl_emit_math_expr :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Math,
    result_ty: Ir_Type_Handle,
) {
    sb := e.sb
    if kind.fun == .Frexp {
        strings.write_string(sb, hlsl_frexp_helper_name(result_ty))
        strings.write_byte(sb, '(')
        if len(kind.args) > 0 {
            hlsl_write_expr(e, kind.args[0])
        }
        strings.write_byte(sb, ')')
        return
    }
    if kind.fun == .Modf {
        strings.write_string(sb, hlsl_modf_helper_name(result_ty))
        strings.write_byte(sb, '(')
        if len(kind.args) > 0 {
            hlsl_write_expr(e, kind.args[0])
        }
        strings.write_byte(sb, ')')
        return
    }
    res_shape, res_ok := hlsl_get_type_shape(e.m, result_ty)
    if !res_ok {
        hlsl_emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "math builtin on unsupported result type in HLSL",
        )
        return
    }
    arg0 := len(kind.args) > 0 ? kind.args[0] : Ir_Expr_Handle(0)
    arg1 := len(kind.args) > 1 ? kind.args[1] : Ir_Expr_Handle(0)
    arg2 := len(kind.args) > 2 ? kind.args[2] : Ir_Expr_Handle(0)
    arg3 := len(kind.args) > 3 ? kind.args[3] : Ir_Expr_Handle(0)
    scalar := res_shape.scalar

    switch kind.fun {
    case .Acos:
        hlsl_write_math_call(e, "acos", kind.args[:1])
    case .Acosh:
        strings.write_string(sb, "log((")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ") + sqrt((")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ") * (")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ") - 1.0))")
    case .Asin:
        hlsl_write_math_call(e, "asin", kind.args[:1])
    case .Asinh:
        strings.write_string(sb, "sign(")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ") * log(abs(")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ") + sqrt((")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ") * (")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ") + 1.0))")
    case .Atan:
        hlsl_write_math_call(e, "atan", kind.args[:1])
    case .Atanh:
        strings.write_string(sb, "0.5 * log((1.0 + (")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ")) / (1.0 - (")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ")))")
    case .Atan2:
        hlsl_write_math_call(e, "atan2", kind.args[:2])
    case .Ceil:
        hlsl_write_math_call(e, "ceil", kind.args[:1])
    case .Cos:
        hlsl_write_math_call(e, "cos", kind.args[:1])
    case .Cosh:
        hlsl_write_math_call(e, "cosh", kind.args[:1])
    case .Degrees:
        hlsl_write_math_call(e, "degrees", kind.args[:1])
    case .Exp:
        hlsl_write_math_call(e, "exp", kind.args[:1])
    case .Exp2:
        hlsl_write_math_call(e, "exp2", kind.args[:1])
    case .Floor:
        hlsl_write_math_call(e, "floor", kind.args[:1])
    case .Fract:
        hlsl_write_math_call(e, "frac", kind.args[:1])
    case .Inverse_Sqrt:
        hlsl_write_math_call(e, "rsqrt", kind.args[:1])
    case .Log:
        hlsl_write_math_call(e, "log", kind.args[:1])
    case .Log2:
        hlsl_write_math_call(e, "log2", kind.args[:1])
    case .Radians:
        hlsl_write_math_call(e, "radians", kind.args[:1])
    case .Round:
        hlsl_write_math_call(e, "round", kind.args[:1])
    case .Sin:
        hlsl_write_math_call(e, "sin", kind.args[:1])
    case .Sinh:
        hlsl_write_math_call(e, "sinh", kind.args[:1])
    case .Sqrt:
        hlsl_write_math_call(e, "sqrt", kind.args[:1])
    case .Tan:
        hlsl_write_math_call(e, "tan", kind.args[:1])
    case .Tanh:
        hlsl_write_math_call(e, "tanh", kind.args[:1])
    case .Trunc:
        hlsl_write_math_call(e, "trunc", kind.args[:1])
    case .Pow:
        hlsl_write_math_call(e, "pow", kind.args[:2])
    case .Step:
        hlsl_write_math_call(e, "step", kind.args[:2])
    case .Smooth_Step:
        hlsl_write_math_call(e, "smoothstep", kind.args[:3])
    case .Fma:
        strings.write_string(sb, "mad(")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, arg1)
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, arg2)
        strings.write_byte(sb, ')')
    case .Ldexp:
        exp_shape, exp_ok := hlsl_get_type_shape(e.m, e.m.expressions[int(arg1)].ty)
        strings.write_byte(sb, '(')
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, " * exp2(")
        if exp_ok && exp_shape.kind == .Vector {
            if !hlsl_write_vector_type_name(sb, .F32, exp_shape.size) {
                return
            }
            strings.write_byte(sb, '(')
            hlsl_write_expr(e, arg1)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "float(")
            hlsl_write_expr(e, arg1)
            strings.write_byte(sb, ')')
        }
        strings.write_string(sb, "))")
    case .Mix:
        strings.write_string(sb, "lerp(")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, arg1)
        strings.write_string(sb, ", ")
        scale_shape, scale_ok := hlsl_get_type_shape(e.m, e.m.expressions[int(arg2)].ty)
        if res_shape.kind == .Vector && scale_ok && scale_shape.kind == .Scalar {
            hlsl_write_splatted_operand(e, arg2, res_shape)
        } else {
            hlsl_write_expr(e, arg2)
        }
        strings.write_byte(sb, ')')
    case .Saturate:
        strings.write_string(sb, "saturate(")
        hlsl_write_expr(e, arg0)
        strings.write_byte(sb, ')')
    case .Abs:
        if scalar == .U32 {
            hlsl_write_expr(e, arg0)
        } else {
            hlsl_write_math_call(e, "abs", kind.args[:1])
        }
    case .Sign:
        if scalar == .U32 {
            strings.write_string(sb, "min(")
            hlsl_write_expr(e, arg0)
            strings.write_string(sb, ", ")
            hlsl_write_ones_value(sb, res_shape, .U32)
            strings.write_byte(sb, ')')
        } else {
            hlsl_write_math_call(e, "sign", kind.args[:1])
        }
    case .Clamp:
        if scalar == .F32 || scalar == .F16 {
            hlsl_write_math_call(e, "clamp", kind.args[:3])
        } else {
            strings.write_string(sb, "min(max(")
            hlsl_write_expr(e, arg0)
            strings.write_string(sb, ", ")
            hlsl_write_expr(e, arg1)
            strings.write_string(sb, "), ")
            hlsl_write_expr(e, arg2)
            strings.write_byte(sb, ')')
        }
    case .Max:
        hlsl_write_math_call(e, "max", kind.args[:2])
    case .Min:
        hlsl_write_math_call(e, "min", kind.args[:2])
    case .Dot:
        arg0_shape, arg0_ok := hlsl_get_type_shape(e.m, e.m.expressions[int(arg0)].ty)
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
                hlsl_write_expr_for_lane(e, arg0, lane, arg0_shape.size)
                strings.write_string(sb, " * ")
                hlsl_write_expr_for_lane(e, arg1, lane, arg0_shape.size)
                strings.write_byte(sb, ')')
            }
            strings.write_byte(sb, ')')
        } else {
            hlsl_write_math_call(e, "dot", kind.args[:2])
        }
    case .Dot4_I8_Packed:
        hlsl_write_math_call(e, "oda_dot4_i8_packed", kind.args[:2])
    case .Dot4_U8_Packed:
        hlsl_write_math_call(e, "oda_dot4_u8_packed", kind.args[:2])
    case .Cross:
        hlsl_write_math_call(e, "cross", kind.args[:2])
    case .Length:
        hlsl_write_math_call(e, "length", kind.args[:1])
    case .Distance:
        hlsl_write_math_call(e, "distance", kind.args[:2])
    case .Normalize:
        hlsl_write_math_call(e, "normalize", kind.args[:1])
    case .Reflect:
        hlsl_write_math_call(e, "reflect", kind.args[:2])
    case .Refract:
        hlsl_write_math_call(e, "refract", kind.args[:3])
    case .Face_Forward:
        hlsl_write_math_call(e, "faceforward", kind.args[:3])
    case .Determinant:
        hlsl_write_math_call(e, "determinant", kind.args[:1])
    case .Transpose:
        hlsl_write_math_call(e, "transpose", kind.args[:1])
    case .Quantize_To_F16:
        hlsl_emit_quantize_to_f16(e, arg0, res_shape)
    case .Count_One_Bits:
        hlsl_write_math_call(e, "oda_bit_count", kind.args[:1])
    case .Reverse_Bits:
        hlsl_write_math_call(e, "oda_reverse_bits", kind.args[:1])
    case .Count_Trailing_Zeros:
        hlsl_emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .Count_Leading_Zeros:
        hlsl_emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .First_Trailing_Bit:
        hlsl_emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .First_Leading_Bit:
        hlsl_emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .Extract_Bits:
        strings.write_string(sb, "oda_bitfield_extract(")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ", int(min(")
        hlsl_write_expr(e, arg1)
        strings.write_string(sb, ", 32u)), int(min(")
        hlsl_write_expr(e, arg2)
        strings.write_string(sb, ", 32u)))")
    case .Insert_Bits:
        strings.write_string(sb, "oda_bitfield_insert(")
        hlsl_write_expr(e, arg0)
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, arg1)
        strings.write_string(sb, ", int(min(")
        hlsl_write_expr(e, arg2)
        strings.write_string(sb, ", 32u)), int(min(")
        hlsl_write_expr(e, arg3)
        strings.write_string(sb, ", 32u)))")
    case .Pack4x8_Snorm:
        hlsl_write_math_call(e, "oda_pack_snorm4x8", kind.args[:1])
    case .Pack4x8_Unorm:
        hlsl_write_math_call(e, "oda_pack_unorm4x8", kind.args[:1])
    case .Unpack4x8_Snorm:
        hlsl_write_math_call(e, "oda_unpack_snorm4x8", kind.args[:1])
    case .Unpack4x8_Unorm:
        hlsl_write_math_call(e, "oda_unpack_unorm4x8", kind.args[:1])
    case .Pack2x16_Snorm:
        hlsl_write_math_call(e, "oda_pack_snorm2x16", kind.args[:1])
    case .Pack2x16_Unorm:
        hlsl_write_math_call(e, "oda_pack_unorm2x16", kind.args[:1])
    case .Pack2x16_Float:
        hlsl_write_math_call(e, "oda_pack_float2x16", kind.args[:1])
    case .Unpack2x16_Snorm:
        hlsl_write_math_call(e, "oda_unpack_snorm2x16", kind.args[:1])
    case .Unpack2x16_Unorm:
        hlsl_write_math_call(e, "oda_unpack_unorm2x16", kind.args[:1])
    case .Unpack2x16_Float:
        hlsl_write_math_call(e, "oda_unpack_float2x16", kind.args[:1])
    case .Frexp, .Modf:
    // Handled above.
    }
}

/*
Writes one of the bit scan builtins.

Inputs:

- `e`: HLSL emitter.
- `kind`: the math expression; its function selects the helper to call.
- `res_shape`: shape of the result.
- `arg0`: expression handle of the operand.
- `result_ty`: type of the result; unused.

Note:

- The helpers return a signed int, so an unsigned WGSL result is wrapped in a constructor of the
  right shape.
*/
hlsl_emit_count_zeros_or_bits :: proc(
    e: ^Hlsl_Emitter,
    kind: Ir_Expr_Math,
    res_shape: Hlsl_Type_Shape,
    arg0: Ir_Expr_Handle,
    result_ty: Ir_Type_Handle,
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
        hlsl_write_shape_constructor_prefix(sb, res_shape, .U32)
    }
    strings.write_string(sb, call_name)
    strings.write_byte(sb, '(')
    hlsl_write_arg_as_uint_shape(e, arg0, res_shape)
    strings.write_byte(sb, ')')
    if wrap_unsigned {
        strings.write_byte(sb, ')')
    }
    _ = result_ty
}

/*
Writes an operand converted to the unsigned shape of the result.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the operand.
- `shape`: shape to convert to.

Note:

- The operand is only rewritten when it already is an unsigned value of that shape, so the
  common case stays a plain expression.
*/
hlsl_write_arg_as_uint_shape :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    shape: Hlsl_Type_Shape,
) {
    // Only an unsigned operand of the right shape can be used unchanged.
    sb := e.sb
    expr := &e.m.expressions[int(handle)]
    arg_shape, ok := hlsl_get_type_shape(e.m, expr.ty)
    if ok && arg_shape.kind == shape.kind && arg_shape.scalar == .U32 {
        hlsl_write_expr(e, handle)
        return
    }
    hlsl_write_shape_constructor_prefix(sb, shape, .U32)
    hlsl_write_expr(e, handle)
    strings.write_byte(sb, ')')
}

/*
Writes `quantizeToF16`.

Inputs:

- `e`: HLSL emitter.
- `arg`: expression handle of the operand.
- `shape`: shape of the operand and of the result.

Note:

- HLSL has no such intrinsic, so the value is rounded to half and back through `f32tof16` and
  `f16tof32`, per lane for vectors. Matrices are refused.
*/
hlsl_emit_quantize_to_f16 :: proc(e: ^Hlsl_Emitter, arg: Ir_Expr_Handle, shape: Hlsl_Type_Shape) {
    // Rounding through half and back is what quantizeToF16 does; the vector
    // form repeats it per lane.
    sb := e.sb
    switch shape.kind {
    case .Scalar:
        strings.write_string(sb, "f16tof32(f32tof16(")
        hlsl_write_expr(e, arg)
        strings.write_string(sb, "))")
    case .Vector:
        if !hlsl_write_vector_type_name(sb, .F32, shape.size) {
            return
        }
        strings.write_byte(sb, '(')
        for lane in 0 ..< int(shape.size) {
            if lane > 0 {
                strings.write_string(sb, ", ")
            }
            strings.write_string(sb, "f16tof32(f32tof16(")
            hlsl_write_expr_for_lane(e, arg, lane, shape.size)
            strings.write_string(sb, "))")
        }
        strings.write_byte(sb, ')')
    case .Matrix, .Other:
        hlsl_emit_unsupported(e, e.ep.span, "unsupported quantizeToF16 shape")
    }
}

// Textures

/*
Records a texture query helper for a query that has none yet.

Inputs:

- `e`: HLSL emitter; the helper is appended to `query_helpers` and indexed in
  `query_helper_by_key`.
- `image_handle`: expression handle of the queried image.
- `kind`: which query the helper answers.
- `result_ty`: type of the query result.

Note:

- External textures have their own helpers and are skipped, and an image type outside the
  module's type list is ignored, so a malformed module cannot make the helper table grow.
*/
hlsl_record_query_helper :: proc(
    e: ^Hlsl_Emitter,
    image_handle: Ir_Expr_Handle,
    kind: Ir_Image_Query_Kind,
    result_ty: Ir_Type_Handle,
) {
    // The (image type, query, result type) triple is the identity of a helper.
    if int(image_handle) >= len(e.m.expressions) {
        return
    }
    image_ty := e.m.expressions[int(image_handle)].ty
    if int(image_ty) >= len(e.m.types) {
        return
    }
    image, is_image := ir_type_get(e.m, image_ty).inner.(Ir_Image_Type)
    if !is_image || image.class == .External {
        return
    }
    key := Hlsl_Query_Helper_Key {
        image_ty  = image_ty,
        kind      = kind,
        result_ty = result_ty,
    }
    if key in e.query_helper_by_key {
        return
    }
    idx := len(e.query_helpers)
    e.query_helper_by_key[key] = idx
    append(&e.query_helpers, Hlsl_Query_Helper {
        key  = key,
        name = fmt.aprintf("oda_query_%d", idx, allocator = context.temp_allocator),
    })
}

/*
Writes the coordinate argument of a sample or gather call.

Inputs:

- `e`: HLSL emitter.
- `image`: the sampled image type; arrayed textures need the layer folded into the coordinate
  vector.
- `coordinate`: expression handle of the WGSL coordinate.
- `array_index`: optional expression handle of the array layer.

Note:

- HLSL folds the array layer into the coordinate vector: float3 for 2D arrays and float4 for
  cube arrays.
*/
hlsl_write_sample_coordinates :: proc(
    e: ^Hlsl_Emitter,
    image: Ir_Image_Type,
    coordinate: Ir_Expr_Handle,
    array_index: Maybe(Ir_Expr_Handle),
) {
    // Arrayed textures fold the layer into the coordinate vector, which is what
    // the HLSL sample methods expect.
    sb := e.sb
    #partial switch image.dimension {
    case .D2_Array:
        strings.write_string(sb, "float3(")
        hlsl_write_expr(e, coordinate)
        strings.write_string(sb, ", ")
        if idx, has := array_index.?; has {
            strings.write_string(sb, "float(")
            hlsl_write_expr(e, idx)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "0.0")
        }
        strings.write_byte(sb, ')')
    case .Cube_Array:
        strings.write_string(sb, "float4(")
        hlsl_write_expr(e, coordinate)
        strings.write_string(sb, ", ")
        if idx, has := array_index.?; has {
            strings.write_string(sb, "float(")
            hlsl_write_expr(e, idx)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "0.0")
        }
        strings.write_byte(sb, ')')
    case:
        hlsl_write_expr(e, coordinate)
    }
}

/*
Writes a `textureSample` family expression.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the whole expression, used for spans.
- `kind`: the sample expression.
- `result_ty`: type of the result; unused.

Note:

- The sample method follows the WGSL level mode, which becomes `Sample`, `SampleBias`,
  `SampleGrad` or `SampleLevel`, and turns into the `SampleCmp` forms for a depth texture with a
  depth reference. External textures only support `textureSampleBaseClampToEdge` and go through
  the external texture helper.
*/
hlsl_emit_image_sample_expr :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Sample,
    result_ty: Ir_Type_Handle,
) {
    // The level mode picks the sample method: Sample, SampleBias, SampleGrad or
    // SampleLevel, with the Cmp forms for depth comparison.
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type)
    if !is_image {
        hlsl_emit_error(
            e,
            e.m.expressions[int(handle)].span,
            "textureSample operand is not a texture",
        )
        return
    }
    _ = result_ty
    if image.class == .External {
        if _, is_base := kind.level.(Ir_Sample_Base_Clamp); !is_base {
            hlsl_emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "HLSL external textures only support textureSampleBaseClampToEdge",
            )
            return
        }
        strings.write_string(sb, "oda_external_texture_sample(")
        if !hlsl_write_external_texture_parts(e, kind.image) {
            return
        }
        strings.write_string(sb, ", ")
        if !hlsl_write_image_handle_operand(e, kind.sampler) {
            return
        }
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_byte(sb, ')')
        return
    }
    is_compare := image.class == .Depth && kind.depth_ref != nil
    level_kind: Ir_Sample_Level = kind.level

    method := "Sample"
    include_level := false
    if is_compare {
        #partial switch l in level_kind {
        case Ir_Sample_Auto:
            method = "SampleCmp"
        case Ir_Sample_Zero, Ir_Sample_Base_Clamp:
            method = "SampleCmpLevelZero"
        case Ir_Sample_Exact:
            method = "SampleCmpLevelZero"
            if value, ok := hlsl_eval_const_scalar_expr(e.m, l.expr); ok {
                if f, fok := hlsl_scalar_value_as_f64(value); !fok || f != 0.0 {
                    method = "SampleCmp"
                }
            }
        case Ir_Sample_One, Ir_Sample_Bias, Ir_Sample_Gradient:
            hlsl_emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "HLSL does not support this comparison sampling mode",
            )
            return
        }
    } else {
        #partial switch l in level_kind {
        case Ir_Sample_Auto:
            method = "Sample"
        case Ir_Sample_Bias:
            method = "SampleBias"
        case Ir_Sample_Gradient:
            method = "SampleGrad"
        case Ir_Sample_Zero, Ir_Sample_One, Ir_Sample_Base_Clamp, Ir_Sample_Exact:
            method = "SampleLevel"
            include_level = true
        }
    }

    if !hlsl_write_image_handle_operand(e, kind.image) {
        return
    }
    fmt.sbprintf(sb, ".%s(", method)
    if !hlsl_write_image_handle_operand(e, kind.sampler) {
        return
    }
    strings.write_string(sb, ", ")
    hlsl_write_sample_coordinates(e, image, kind.coordinate, kind.array_index)
    if is_compare {
        if dref, has := kind.depth_ref.?; has {
            strings.write_string(sb, ", ")
            hlsl_write_expr(e, dref)
        }
    }
    #partial switch l in level_kind {
    case Ir_Sample_Auto, Ir_Sample_Zero, Ir_Sample_Base_Clamp:
        if include_level {
            strings.write_string(sb, ", 0.0")
        }
    case Ir_Sample_One:
        if include_level {
            strings.write_string(sb, ", 1.0")
        }
    case Ir_Sample_Exact:
        if is_compare {
        } else {
            strings.write_string(sb, ", float(")
            hlsl_write_expr(e, l.expr)
            strings.write_byte(sb, ')')
        }
    case Ir_Sample_Bias:
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, l.expr)
    case Ir_Sample_Gradient:
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, l.dx)
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, l.dy)
    }
    if offset, has_offset := kind.offset.?; has_offset {
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, offset)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a small integer as a literal of a given scalar kind.

Inputs:

- `sb`: output builder.
- `kind`: scalar kind the literal has to be typed as.
- `value`: the integer; bool writes true or false.

Note:

- The suffix of each kind is what keeps the literal from being typed as int or float by default.
*/
hlsl_write_int_scalar_literal :: proc(sb: ^strings.Builder, kind: Ir_Scalar_Kind, value: i32) {
    // Each scalar kind needs its own suffix so the literal keeps its type.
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

/*
Writes `<vec4>(` so a partial load result can be padded to four components.

Inputs:

- `e`: HLSL emitter.
- `scalar`: element scalar kind of the vector.

Returns:

- true when the vector type name was written; false when the element type cannot be spelled.
*/
hlsl_write_vec4_wrap_prefix :: proc(e: ^Hlsl_Emitter, scalar: Ir_Scalar_Kind) -> bool {
    // Write the vector type followed by the opening parenthesis.
    sb := e.sb
    if !hlsl_write_vector_type_name(sb, scalar, 4) {
        return false
    }
    strings.write_byte(sb, '(')
    return true
}

/*
Writes a `textureLoad` expression.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the whole expression, used for spans.
- `kind`: the load expression.
- `result_ty`: type of the result; unused.

Note:

- Storage textures pick the read-only or read-write `Load` overload of their dimension,
  read-only ones take an extra mip level, and formats with fewer than four components are
  wrapped and padded with the components WGSL defines.
*/
hlsl_emit_image_load_expr :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Load,
    result_ty: Ir_Type_Handle,
) {
    // External, storage and sampled textures have different Load shapes, so
    // they are handled in that order.
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type)
    if !is_image {
        hlsl_emit_error(
            e,
            e.m.expressions[int(handle)].span,
            "textureLoad operand is not a texture",
        )
        return
    }
    _ = result_ty
    if image.class == .External {
        strings.write_string(sb, "oda_external_texture_load(")
        if !hlsl_write_external_texture_parts(e, kind.image) {
            return
        }
        strings.write_string(sb, ", uint2(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_string(sb, "))")
        return
    }
    if image.class == .Storage {
        components := hlsl_storage_texture_component_count(image.format)
        if components < 4 {
            if !hlsl_write_vec4_wrap_prefix(e, image.scalar) {
                return
            }
        }
        if !hlsl_write_image_handle_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, ".Load(")
        read_only := image.access == .Read
        #partial switch image.dimension {
        case .D1:
            if read_only {
                strings.write_string(sb, "int2(")
                hlsl_write_expr(e, kind.coordinate)
                strings.write_string(sb, ", 0)")
            } else {
                strings.write_string(sb, "int(")
                hlsl_write_expr(e, kind.coordinate)
                strings.write_byte(sb, ')')
            }
        case .D2:
            if read_only {
                strings.write_string(sb, "int3(")
                hlsl_write_expr(e, kind.coordinate)
                strings.write_string(sb, ", 0)")
            } else {
                strings.write_string(sb, "int2(")
                hlsl_write_expr(e, kind.coordinate)
                strings.write_byte(sb, ')')
            }
        case .D2_Array:
            if read_only {
                strings.write_string(sb, "int4(")
                hlsl_write_expr(e, kind.coordinate)
                strings.write_string(sb, ", int(")
                if idx, has := kind.array_index.?; has {
                    hlsl_write_expr(e, idx)
                } else {
                    strings.write_string(sb, "0")
                }
                strings.write_string(sb, "), 0)")
            } else {
                strings.write_string(sb, "int3(")
                hlsl_write_expr(e, kind.coordinate)
                strings.write_string(sb, ", int(")
                if idx, has := kind.array_index.?; has {
                    hlsl_write_expr(e, idx)
                } else {
                    strings.write_string(sb, "0")
                }
                strings.write_string(sb, "))")
            }
        case .D3:
            if read_only {
                strings.write_string(sb, "int4(")
                hlsl_write_expr(e, kind.coordinate)
                strings.write_string(sb, ", 0)")
            } else {
                strings.write_string(sb, "int3(")
                hlsl_write_expr(e, kind.coordinate)
                strings.write_byte(sb, ')')
            }
        case:
            hlsl_emit_error(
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
                    hlsl_write_int_scalar_literal(sb, image.scalar, 1)
                } else {
                    hlsl_write_int_scalar_literal(sb, image.scalar, 0)
                }
            }
            strings.write_byte(sb, ')')
        }
        return
    }

    if image.dimension == .D2_Multisampled {
        if !hlsl_write_image_handle_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, ".Load(int2(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_string(sb, "), int(")
        if sample_index, has := kind.sample_index.?; has {
            hlsl_write_expr(e, sample_index)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
        return
    }
    if image.dimension == .Cube || image.dimension == .Cube_Array {
        hlsl_emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "HLSL does not support textureLoad on cube textures",
        )
        return
    }
    if !hlsl_write_image_handle_operand(e, kind.image) {
        return
    }
    strings.write_string(sb, ".Load(")
    level_expr: Maybe(Ir_Expr_Handle) = kind.level
    #partial switch image.dimension {
    case .D1:
        strings.write_string(sb, "int2(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if lvl, has := level_expr.?; has {
            hlsl_write_expr(e, lvl)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case .D2:
        strings.write_string(sb, "int3(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if lvl, has := level_expr.?; has {
            hlsl_write_expr(e, lvl)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case .D2_Array:
        strings.write_string(sb, "int4(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if idx, has := kind.array_index.?; has {
            hlsl_write_expr(e, idx)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "), int(")
        if lvl, has := level_expr.?; has {
            hlsl_write_expr(e, lvl)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case .D3:
        strings.write_string(sb, "int4(")
        hlsl_write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if lvl, has := level_expr.?; has {
            hlsl_write_expr(e, lvl)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case:
        hlsl_emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "unsupported textureLoad dimension",
        )
        return
    }
    strings.write_byte(sb, ')')
}

/*
Writes a `textureDimensions`, `textureNumLayers`, `textureNumLevels` or `textureNumSamples`
expression.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the whole expression, used for spans.
- `kind`: the query expression.
- `result_ty`: type of the result.

Note:

- A sampled query becomes a call to its recorded helper, which fills a `uint4` from
  `GetDimensions` and returns the components WGSL asks for. External textures only support
  `textureDimensions` and use their own helper.
*/
hlsl_emit_image_query_expr :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Query,
    result_ty: Ir_Type_Handle,
) {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type)
    if !is_image {
        hlsl_emit_error(
            e,
            e.m.expressions[int(handle)].span,
            "texture query operand is not a texture",
        )
        return
    }
    if image.class == .External {
        if kind.kind != .Size {
            hlsl_emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "HLSL external textures only support textureDimensions",
            )
            return
        }
        strings.write_string(sb, "oda_external_texture_dimensions(")
        if !hlsl_write_external_texture_parts(e, kind.image) {
            return
        }
        strings.write_byte(sb, ')')
        return
    }
    key := Hlsl_Query_Helper_Key {
        image_ty  = image_expr.ty,
        kind      = kind.kind,
        result_ty = result_ty,
    }
    // The helper is recorded on first use and reused afterwards.
    idx, found := e.query_helper_by_key[key]
    if !found {
        hlsl_record_query_helper(e, kind.image, kind.kind, result_ty)
        idx = e.query_helper_by_key[key]
    }
    helper := e.query_helpers[idx]
    strings.write_string(sb, helper.name)
    strings.write_byte(sb, '(')
    if !hlsl_write_image_handle_operand(e, kind.image) {
        return
    }
    if kind.kind == .Size {
        strings.write_string(sb, ", uint(")
        if level, has := kind.level.?; has {
            hlsl_write_expr(e, level)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_byte(sb, ')')
    }
    strings.write_byte(sb, ')')
    _ = image
}

/*
Writes a `textureGather` expression.

Inputs:

- `e`: HLSL emitter.
- `handle`: expression handle of the whole expression, used for spans.
- `kind`: the gather expression.
- `result_ty`: type of the result; unused.

Note:

- The gathered component selects the HLSL method: `Gather` for the red channel and
  `GatherGreen`, `GatherBlue`, `GatherAlpha` for the others, each with a `Cmp` form for depth
  comparison.
*/
hlsl_emit_image_gather_expr :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Gather,
    result_ty: Ir_Type_Handle,
) {
    // The gathered component and the comparison form select the HLSL method.
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type)
    if !is_image {
        hlsl_emit_error(
            e,
            e.m.expressions[int(handle)].span,
            "textureGather operand is not a texture",
        )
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
    if !hlsl_write_image_handle_operand(e, kind.image) {
        return
    }
    fmt.sbprintf(sb, ".%s(", method)
    if !hlsl_write_image_handle_operand(e, kind.sampler) {
        return
    }
    strings.write_string(sb, ", ")
    hlsl_write_sample_coordinates(e, image, kind.coordinate, kind.array_index)
    if is_compare {
        if dref, has := kind.depth_ref.?; has {
            strings.write_string(sb, ", ")
            hlsl_write_expr(e, dref)
        }
    }
    if offset, has_offset := kind.offset.?; has_offset {
        strings.write_string(sb, ", ")
        hlsl_write_expr(e, offset)
    }
    strings.write_byte(sb, ')')
}

// End of expression emission.
