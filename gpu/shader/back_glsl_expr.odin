package shader
import "core:fmt"
import "core:strings"

/*
Expression emission for the GLSL ES 3.00 backend.

`glsl_write_expr` turns one IR expression into GLSL, dispatching to the
`glsl_emit_*` helpers in this file for the composite cases: constructors,
unary and binary operators, `select`, `as`, bitcasts, math builtins and the
texture operations. Assignment targets go through `glsl_write_lvalue`, and
uniform blocks need their own paths because std140 padding and `matCx2`
columns mean a block member is not always one GLSL member.

Everything the target cannot express reports `glsl-unsupported` through
`glsl_emit_unsupported` instead of writing GLSL that would not compile.
*/

/*
Writes the GLSL keyword of a type shape (`float`, `vec3`, `bvec2`, ...).

Inputs:

- `sb`: destination builder.
- `shape`: shape to spell; only the kind and component count are read.
- `scalar`: component kind of the shape.

Note:

- Kinds GLSL ES 3.00 does not have (`f16`, `i64`, `u64`, `f64`) fall back to
  their `float`/`vecN` spelling; the validator rejects them before emission.
*/
glsl_write_shape_type_name :: proc(
    sb: ^strings.Builder,
    shape: Glsl_Type_Shape,
    scalar: Ir_Scalar_Kind,
) {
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
    // Vector spellings are a component-kind prefix plus the lane count.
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

/*
Writes a shape type name followed by `(`, ready for the argument list.
*/
glsl_write_shape_constructor_prefix :: proc(
    sb: ^strings.Builder,
    shape: Glsl_Type_Shape,
    scalar: Ir_Scalar_Kind,
) {
    // The type name is followed directly by the argument list, e.g. `vec2(`.
    glsl_write_shape_type_name(sb, shape, scalar)
    strings.write_byte(sb, '(')
}

/*
Writes a scalar constant splatted into a shape.

Inputs:

- `sb`: destination builder.
- `shape`: target shape; a plain scalar writes just the literal.
- `scalar`: component kind to spell the value with.
- `value`: scalar constant to splat.

Note:

- GLSL has no scalar-to-vector initializer, so vectors become `vecN(v)`.
*/
glsl_write_typed_splat_value :: proc(
    sb: ^strings.Builder,
    shape: Glsl_Type_Shape,
    scalar: Ir_Scalar_Kind,
    value: Ir_Scalar_Value,
) {
    // A scalar writes the bare literal; vectors need `vecN(literal)`.
    if shape.kind == .Scalar {
        glsl_write_scalar_literal(sb, scalar, value)
        return
    }
    glsl_write_shape_type_name(sb, shape, scalar)
    strings.write_byte(sb, '(')
    glsl_write_scalar_literal(sb, scalar, value)
    strings.write_byte(sb, ')')
}

/*
Writes the all-ones constant of a shape, used by `saturate` and `sign(u32)`.
*/
glsl_write_ones_value :: proc(
    sb: ^strings.Builder,
    shape: Glsl_Type_Shape,
    scalar: Ir_Scalar_Kind,
) {
    // Build the one literal of the component kind, then splat it to the shape.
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
    glsl_write_typed_splat_value(sb, shape, scalar, value)
}

/*
Writes `.x`..`.w` for a component index, clamping to the four valid lanes.
*/
glsl_write_component_access :: proc(sb: ^strings.Builder, component: int) {
    components := [4]u8{'x', 'y', 'z', 'w'}
    // Clamp the lane so a bad IR index cannot spell an invalid swizzle.
    fmt.sbprintf(sb, ".%c", components[min(max(component, 0), 3)])
}

/*
Writes a `.xyzw` swizzle from IR component indices.

Inputs:

- `sb`: destination builder.
- `components`: up to four lane indices to select.
- `size`: number of lanes to write; each index is clamped to `0..3`.
*/
glsl_write_swizzle_components :: proc(sb: ^strings.Builder, components: [4]u8, size: u8) {
    // One dot, then one letter per selected lane.
    letters := [4]u8{'x', 'y', 'z', 'w'}
    strings.write_byte(sb, '.')
    for i in 0 ..< int(size) {
        idx := min(int(components[i]), 3)
        strings.write_byte(sb, letters[idx])
    }
}

/*
Describes one uniform `matCx2` whose std140 columns live in separate block
members (`oda_col_<member>_<column>`).
*/
Glsl_Tight_Ubo_Info :: struct {
    // Index of the uniform block in `Glsl_Emitter.ubos`.
    ubo_index:    int,
    // True when the matrix is a member of the block struct rather than the block.
    has_member:   bool,
    // Member index inside the block struct; only read when `has_member`.
    member_index: int,
    // Matrix type whose columns the block stores separately.
    mat:          Ir_Matrix_Type,
}

/*
Resolves an expression handle to the uniform `matCx2` it refers to.

Inputs:

- `e`: emitter.
- `handle`: expression handle to inspect: either a uniform global itself or
  one member access into a uniform struct.

Returns:

- The block/member description of the matrix and whether the handle really
  names a tight matrix.
*/
glsl_resolve_ubo_tight_matrix_ptr :: proc(
    e: ^Glsl_Emitter,
    handle: Ir_Expr_Handle,
) -> (
    info: Glsl_Tight_Ubo_Info,
    ok: bool,
) {
    // An out-of-range handle resolves to "not a tight matrix" like any other miss.
    if int(handle) >= len(e.m.expressions) {
        return {}, false
    }
    // A tight matrix is either a whole uniform block or one member of it.
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        g := &e.m.globals[int(kind.global)]
        if g.address_space == .Uniform {
            if mat, tight := glsl_type_is_tight_matrix(e.m, g.ty); tight {
                // Only blocks prepared by `glsl_prepare_uniform_buffers` have an index.
                if ubo_index, found := e.ubo_by_global[kind.global]; found {
                    return Glsl_Tight_Ubo_Info {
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
            if !found {
                return {}, false
            }
            // A member access names a matrix only when the block struct exists.
            st, is_struct := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type)
            if !is_struct || int(kind.index) >= len(st.members) {
                return {}, false
            }
            mat, tight := glsl_type_is_tight_matrix(e.m, st.members[int(kind.index)].ty)
            if !tight {
                return {}, false
            }
            return Glsl_Tight_Ubo_Info {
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
Rebuilds a uniform `matCx2` as `matCx2(col0, col1, ...)` from its block members.
*/
glsl_write_ubo_tight_matrix_value :: proc(e: ^Glsl_Emitter, info: Glsl_Tight_Ubo_Info) -> bool {
    sb := e.sb
    ubo := e.ubos[info.ubo_index]
    // Each column lives in its own block member, named after the member and column.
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

/*
Writes the lvalue of one column of a uniform `matCx2` block member.

Inputs:

- `e`: emitter.
- `info`: tight matrix description resolved from the pointer expression.
- `column`: column index; out-of-range columns are reported as an error.
*/
glsl_write_ubo_tight_column_lvalue :: proc(
    e: ^Glsl_Emitter,
    info: Glsl_Tight_Ubo_Info,
    column: int,
) -> bool {
    // Only the columns the block actually declares can be addressed.
    if column < 0 || column >= int(info.mat.columns) {
        glsl_emit_error(e, e.ep.span, "uniform matrix column index out of range")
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
Writes a uniform block struct as a value constructor reading every member.

Inputs:

- `e`: emitter.
- `global`: global handle of the uniform buffer variable.
- `ty`: struct type of the buffer contents.

Note:

- `matCx2` members are read through `glsl_write_ubo_tight_matrix_value`,
  every other member is read by its mangled block field name.
*/
glsl_write_ubo_struct_value :: proc(
    e: ^Glsl_Emitter,
    global: Ir_Global_Handle,
    ty: Ir_Type_Handle,
) -> bool {
    // Only struct blocks can be rebuilt member by member.
    if int(ty) >= len(e.m.types) {
        return false
    }
    st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type)
    if !is_struct {
        return false
    }
    ubo_index, found := e.ubo_by_global[global]
    if !found {
        glsl_emit_error(e, ir_type_get(e.m, ty).span, "internal error: missing uniform buffer info")
        return false
    }
    ubo := e.ubos[ubo_index]
    sb := e.sb
    if !glsl_write_value_type_name(e, sb, ty) {
        return false
    }
    strings.write_byte(sb, '(')
    // Members are read in declaration order so the constructor matches the struct.
    for member, idx in st.members {
        if idx > 0 {
            strings.write_string(sb, ", ")
        }
        // Tight `matCx2` members are rebuilt from their per-column members.
        if mat, tight := glsl_type_is_tight_matrix(e.m, member.ty); tight {
            info := Glsl_Tight_Ubo_Info {
                ubo_index    = ubo_index,
                has_member   = true,
                member_index = idx,
                mat          = mat,
            }
            if !glsl_write_ubo_tight_matrix_value(e, info) {
                return false
            }
        } else {
            strings.write_string(sb, ubo.instance_name)
            strings.write_byte(sb, '.')
            strings.write_string(sb, glsl_struct_field_name(e, ty, idx))
        }
    }
    strings.write_byte(sb, ')')
    return true
}

/*
Writes a whole uniform struct value when `pointer_handle` is a uniform global.

Returns:

- True when the value was written; false when the handle is not a uniform
  struct reference and the caller should fall back to a plain lvalue.
*/
glsl_try_write_ubo_struct_load :: proc(e: ^Glsl_Emitter, pointer_handle: Ir_Expr_Handle) -> bool {
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(pointer_handle)]
    // Only a load of a module-scope uniform struct qualifies.
    global_ref, is_global := expr.kind.(Ir_Expr_Global_Reference)
    if !is_global || int(global_ref.global) >= len(e.m.globals) {
        return false
    }
    g := &e.m.globals[int(global_ref.global)]
    if g.address_space != .Uniform {
        return false
    }
    if _, is_struct := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type); !is_struct {
        return false
    }
    return glsl_write_ubo_struct_value(e, global_ref.global, g.ty)
}

/*
Writes a uniform `matCx2`, or one of its columns, from its block members.

Note:

- A constant column index becomes a direct `oda_col_*` read, a dynamic index
  rebuilds the matrix and indexes it.
*/
glsl_try_write_ubo_tight_load :: proc(e: ^Glsl_Emitter, pointer_handle: Ir_Expr_Handle) -> bool {
    if info, ok := glsl_resolve_ubo_tight_matrix_ptr(e, pointer_handle); ok {
        return glsl_write_ubo_tight_matrix_value(e, info)
    }
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(pointer_handle)]
    access_index, is_access_index := expr.kind.(Ir_Expr_Access_Index)
    if !is_access_index {
        return false
    }
    info, ok := glsl_resolve_ubo_tight_matrix_ptr(e, access_index.base)
    if !ok {
        return false
    }
    if value, eval_ok := glsl_eval_const_i64(e.m, access_index.index); eval_ok {
        col := int(value)
        return glsl_write_ubo_tight_column_lvalue(e, info, col)
    }
    // Dynamic read of a matCx2 column: reconstruct the matrix and index it.
    strings.write_byte(e.sb, '(')
    if !glsl_write_ubo_tight_matrix_value(e, info) {
        return false
    }
    strings.write_string(e.sb, ")[")
    glsl_write_expr(e, access_index.index)
    strings.write_byte(e.sb, ']')
    return !e.failed
}

/*
Writes an assignable GLSL expression for an IR pointer expression.

Inputs:

- `e`: emitter.
- `handle`: pointer-typed expression handle to write.

Returns:

- True when the lvalue was written; false after a diagnostic (uniform
  `matCx2` columns, non-pointer member access, unassignable expressions).

Note:

- Locals, globals, function arguments, member chains and index chains are
  supported; whole uniform `matCx2` values cannot be single lvalues because
  their columns are separate block members.
*/
glsl_write_lvalue :: proc(e: ^Glsl_Emitter, handle: Ir_Expr_Handle) -> bool {
    if e.failed || int(handle) >= len(e.m.expressions) {
        return !e.failed
    }
    expr := &e.m.expressions[int(handle)]
    // Every expression kind either names a storage location or is rejected.
    sb := e.sb
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        // Only private globals and uniform blocks name a storage location.
        g := &e.m.globals[int(kind.global)]
        #partial switch g.address_space {
        case .Private, .Immediate, .Work_Group:
            strings.write_string(sb, e.global_names[kind.global])
            return true
        case .Uniform:
            // A uniform global is addressed through its block instance name.
            ubo_index, ok := e.ubo_by_global[kind.global]
            if !ok {
                glsl_emit_error(e, expr.span, "internal error: missing uniform buffer info")
                return false
            }
            ubo := e.ubos[ubo_index]
            if ubo.is_tight_matrix {
                glsl_emit_unsupported(
                    e,
                    expr.span,
                    "GLSL ES 3.00 uniform matCx2 variables cannot be used as a single lvalue",
                )
                return false
            }
            strings.write_string(sb, ubo.instance_name)
            return true
        case .Storage:
            ssbo_index, ok := e.ssbo_by_global[kind.global]
            if !ok {
                glsl_emit_error(e, expr.span, "internal error: missing storage buffer info")
                return false
            }
            strings.write_string(sb, e.ssbos[ssbo_index].instance_name)
            return true
        case:
            glsl_emit_unsupported(e, expr.span, "unsupported global lvalue in GLSL ES 3.00")
            return false
        }
    case Ir_Expr_Local_Variable:
        strings.write_string(sb, glsl_local_name(e, kind.local))
        return true
    case Ir_Expr_Function_Argument:
        if int(kind.index) >= len(e.cur_arg_names) || len(e.cur_arg_names[int(kind.index)]) == 0 {
            glsl_emit_error(e, expr.span, "invalid function argument lvalue")
            return false
        }
        strings.write_string(sb, e.cur_arg_names[int(kind.index)])
        return true
    // Member access walks a pointer expression; its base decides the syntax.
    case Ir_Expr_Access:
        base_ptr_ty := e.m.expressions[int(kind.base)].ty
        ptr, is_ptr := ir_type_get(e.m, base_ptr_ty).inner.(Ir_Pointer_Type)
        if !is_ptr {
            glsl_emit_error(e, expr.span, "internal error: struct member access on non-pointer")
            return false
        }
        if _, is_tight := glsl_resolve_ubo_tight_matrix_ptr(e, handle); is_tight {
            glsl_emit_unsupported(
                e,
                expr.span,
                "GLSL ES 3.00 uniform matCx2 members cannot be used as a single lvalue",
            )
            return false
        }
        if !glsl_write_lvalue(e, kind.base) {
            return false
        }
        // Structs use a field name, vectors a lane letter, matrices and arrays an index.
        base_inner := ir_type_get(e.m, ptr.base).inner
        #partial switch base in base_inner {
        case Ir_Struct_Type:
            strings.write_byte(sb, '.')
            strings.write_string(sb, glsl_struct_field_name(e, ptr.base, int(kind.index)))
            return true
        case Ir_Vector_Type:
            glsl_write_component_access(sb, int(kind.index))
            return true
        case Ir_Matrix_Type, Ir_Array_Type:
            fmt.sbprintf(sb, "[%d]", kind.index)
            return true
        }
        glsl_emit_unsupported(e, expr.span, "unsupported member lvalue in GLSL ES 3.00")
        return false
    // A tight matrix column can only be an lvalue with a constant index.
    case Ir_Expr_Access_Index:
        if info, ok := glsl_resolve_ubo_tight_matrix_ptr(e, kind.base); ok {
            if value, eval_ok := glsl_eval_const_i64(e.m, kind.index); eval_ok {
                return glsl_write_ubo_tight_column_lvalue(e, info, int(value))
            }
            glsl_emit_unsupported(
                e,
                expr.span,
                "dynamic indexing of a GLSL ES uniform matCx2 column cannot be used as an lvalue",
            )
            return false
        }
        if !glsl_write_lvalue(e, kind.base) {
            return false
        }
        strings.write_byte(sb, '[')
        glsl_write_expr(e, kind.index)
        strings.write_byte(sb, ']')
        return !e.failed
    // The storage location of a load is the location its pointer names.
    case Ir_Expr_Load:
        return glsl_write_lvalue(e, kind.pointer)
    }
    glsl_emit_unsupported(e, expr.span, "expression is not assignable in the GLSL ES backend")
    return false
}

/*
Writes one IR expression as GLSL, dispatching on the expression kind.

Inputs:

- `e`: emitter; `e.failed` aborts emission.
- `handle`: expression handle to write.

Note:

- Everything GLSL ES 3.00 cannot express (storage textures, atomics,
  subgroups, `arrayLength`, workgroup loads, gathers) is reported through
  `glsl_emit_unsupported` instead of emitting invalid code.
*/
glsl_write_expr :: proc(e: ^Glsl_Emitter, handle: Ir_Expr_Handle) {
    if e.failed || int(handle) >= len(e.m.expressions) {
        if !e.failed {
            glsl_emit_error(e, {}, "expression handle out of range in GLSL ES backend")
        }
        return
    }
    expr := &e.m.expressions[int(handle)]
    // Dispatch on the expression kind; each branch writes into `e.sb`.
    sb := e.sb
    #partial switch kind in expr.kind {
    case Ir_Expr_Literal:
        // A scalar literal is spelled from its own kind, not from the union field.
        shape, shape_ok := glsl_get_type_shape(e.m, expr.ty)
        if shape_ok && shape.kind == .Scalar {
            glsl_write_scalar_literal(sb, shape.scalar, kind.value)
        } else {
            #partial switch v in kind.value {
            case bool:
                glsl_write_scalar_literal(sb, .Bool, v)
            case i32:
                glsl_write_scalar_literal(sb, .I32, v)
            case u32:
                glsl_write_scalar_literal(sb, .U32, v)
            case f32:
                glsl_write_scalar_literal(sb, .F32, v)
            case f16:
                glsl_write_scalar_literal(sb, .F32, f32(v))
            case i64:
                glsl_write_scalar_literal(sb, .I32, i32(v))
            case u64:
                glsl_write_scalar_literal(sb, .U32, u32(v))
            case f64:
                glsl_write_scalar_literal(sb, .F32, f32(v))
            }
        }
    case Ir_Expr_Zero_Value:
        glsl_write_zero_value(e, sb, expr.ty)
    case Ir_Expr_Constant:
        // Names are allocated up front; allocate lazily if the scan missed one.
        name, ok := e.constant_names[kind.constant]
        if !ok {
            name = glsl_ensure_constant_name(e, kind.constant)
        }
        strings.write_string(sb, name)
    case Ir_Expr_Override:
        name, ok := e.override_names[kind.handle]
        if !ok {
            name = glsl_ensure_override_name(e, kind.handle)
        }
        strings.write_string(sb, name)
    case Ir_Expr_Global_Reference:
        g := &e.m.globals[int(kind.global)]
        if g.address_space == .Handle {
            #partial switch _ in ir_type_get(e.m, g.ty).inner {
            case Ir_Image_Type:
                if img_index, is_storage := e.image_by_global[kind.global]; is_storage {
                    strings.write_string(sb, e.images[img_index].name)
                    return
                }
                if name, ok := e.texture_sampler_name[kind.global]; ok {
                    strings.write_string(sb, name)
                } else {
                    glsl_emit_error(
                        e,
                        expr.span,
                        "internal error: missing combined sampler uniform for texture '%s'",
                        g.name,
                    )
                }
            case Ir_Sampler_Type:
                glsl_emit_unsupported(
                    e,
                    expr.span,
                    "sampler values cannot be emitted directly in GLSL ES 3.00",
                )
            case:
                glsl_emit_error(e, expr.span, "unsupported handle global '%s'", g.name)
            }
            return
        }
        glsl_write_lvalue(e, handle)
    case Ir_Expr_Local_Variable:
        strings.write_string(sb, glsl_local_name(e, kind.local))
    case Ir_Expr_Function_Argument:
        if int(kind.index) >= len(e.cur_arg_names) || len(e.cur_arg_names[int(kind.index)]) == 0 {
            glsl_emit_error(e, expr.span, "invalid function argument index")
            return
        }
        strings.write_string(sb, e.cur_arg_names[int(kind.index)])
    case Ir_Expr_Load:
        // A uniform block has to be read member by member, not through a pointer.
        if glsl_try_write_ubo_struct_load(e, kind.pointer) {
            return
        }
        if !glsl_try_write_ubo_tight_load(e, kind.pointer) {
            glsl_write_lvalue(e, kind.pointer)
        }
    case Ir_Expr_Access:
        glsl_write_lvalue(e, handle)
    case Ir_Expr_Access_Index:
        glsl_write_lvalue(e, handle)
    case Ir_Expr_Access_Value:
        // Value member access mirrors lvalue access but starts from a value.
        base_expr := &e.m.expressions[int(kind.base)]
        glsl_write_expr(e, kind.base)
        #partial switch _ in ir_type_get(e.m, base_expr.ty).inner {
        case Ir_Struct_Type:
            strings.write_byte(sb, '.')
            strings.write_string(sb, glsl_struct_field_name(e, base_expr.ty, int(kind.index)))
        case Ir_Vector_Type:
            glsl_write_component_access(sb, int(kind.index))
        case Ir_Matrix_Type, Ir_Array_Type:
            fmt.sbprintf(sb, "[%d]", kind.index)
        case:
            glsl_emit_unsupported(e, expr.span, "unsupported value member access in GLSL ES 3.00")
        }
    case Ir_Expr_Access_Index_Value:
        glsl_write_expr(e, kind.base)
        strings.write_byte(sb, '[')
        glsl_write_expr(e, kind.index)
        strings.write_byte(sb, ']')
    case Ir_Expr_Swizzle:
        glsl_write_expr(e, kind.base)
        glsl_write_swizzle_components(sb, kind.components, kind.size)
    case Ir_Expr_Splat:
        if !glsl_write_value_type_name(e, sb, expr.ty) {
            return
        }
        strings.write_byte(sb, '(')
        glsl_write_expr(e, kind.value)
        strings.write_byte(sb, ')')
    case Ir_Expr_Compose:
        glsl_emit_compose_expr(e, kind, expr.ty)
    case Ir_Expr_Unary:
        glsl_emit_unary_expr(e, kind, expr.ty)
    case Ir_Expr_Binary:
        glsl_emit_binary_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Select:
        glsl_emit_select_expr(e, kind, expr.ty)
    case Ir_Expr_Call_Result:
        if name, ok := e.call_results[handle]; ok {
            strings.write_string(sb, name)
        } else {
            glsl_emit_error(e, expr.span, "call result used before call statement")
        }
    case Ir_Expr_Math:
        glsl_emit_math_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Relational:
        // `all`/`any` over a scalar argument is the bool itself, so no call is needed.
        arg_expr := &e.m.expressions[int(kind.argument)]
        arg_shape, arg_ok := glsl_get_type_shape(e.m, arg_expr.ty)
        if arg_ok && arg_shape.kind == .Scalar {
            glsl_write_expr(e, kind.argument)
        } else {
            strings.write_string(sb, kind.fun == .All ? "all(" : "any(")
            glsl_write_expr(e, kind.argument)
            strings.write_byte(sb, ')')
        }
    case Ir_Expr_Derivative:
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
        glsl_write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
    case Ir_Expr_As:
        glsl_emit_as_expr(e, kind, expr.ty)
    case Ir_Expr_Bitcast:
        glsl_emit_bitcast_expr(e, kind, expr.ty)
    case Ir_Expr_Array_Length:
        glsl_emit_unsupported(e, expr.span, "GLSL ES 3.00 does not support arrayLength")
    case Ir_Expr_Image_Sample:
        glsl_emit_image_sample_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Image_Load:
        glsl_emit_image_load_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Image_Query:
        glsl_emit_image_query_expr(e, handle, kind, expr.ty)
    case Ir_Expr_Atomic_Result:
        glsl_emit_unsupported(e, expr.span, "GLSL ES 3.00 does not support atomics")
    case Ir_Expr_Workgroup_Uniform_Load:
        glsl_emit_unsupported(e, expr.span, "GLSL ES 3.00 does not support workgroupUniformLoad")
    case Ir_Expr_Image_Gather:
        glsl_emit_unsupported(e, expr.span, "GLSL ES 3.00 (WebGL2) does not support textureGather")
    case Ir_Expr_Subgroup_Collective,
         Ir_Expr_Subgroup_Ballot,
         Ir_Expr_Subgroup_Elect,
         Ir_Expr_Subgroup_Gather:
        glsl_emit_unsupported(
            e,
            expr.span,
            "GLSL ES 3.00 (WebGL2) does not support subgroup operations",
        )
    }
}

/*
Writes a value constructor for a composite expression.

Inputs:

- `e`: emitter.
- `kind`: compose expression with its component handles.
- `result_ty`: type of the constructed value.

Note:

- Scalars, vectors, matrices and structs become `type(a, b, ...)`, arrays
  become `T[N](...)` with zero padding for missing components.
*/
glsl_emit_compose_expr :: proc(e: ^Glsl_Emitter, kind: Ir_Expr_Compose, result_ty: Ir_Type_Handle) {
    sb := e.sb
    // A bad type handle would otherwise emit a constructor with no type name.
    if int(result_ty) >= len(e.m.types) {
        glsl_emit_error(e, e.ep.span, "invalid compose result type")
        return
    }
    shape, shape_ok := glsl_get_type_shape(e.m, result_ty)
    if shape_ok && (shape.kind == .Vector || shape.kind == .Matrix || shape.kind == .Scalar) {
        if !glsl_write_value_type_name(e, sb, result_ty) {
            return
        }
        strings.write_byte(sb, '(')
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            glsl_write_expr(e, comp)
        }
        strings.write_byte(sb, ')')
        return
    }
    // Aggregates: structs list their members, arrays list their elements.
    inner := ir_type_get(e.m, result_ty).inner
    #partial switch t in inner {
    case Ir_Struct_Type:
        if !glsl_write_value_type_name(e, sb, result_ty) {
            return
        }
        strings.write_byte(sb, '(')
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            glsl_write_expr(e, comp)
        }
        strings.write_byte(sb, ')')
    case Ir_Array_Type:
        // Array constructors need a compile-time element count.
        count, ok := glsl_array_count(e.m, result_ty)
        if !ok {
            glsl_emit_unsupported(
                e,
                ir_type_get(e.m, result_ty).span,
                "GLSL ES 3.00 does not support unresolved array constructors",
            )
            return
        }
        if !glsl_write_value_type_name(e, sb, t.base) {
            return
        }
        fmt.sbprintf(sb, "[%d](", count)
        for i in 0 ..< int(count) {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if i < len(kind.components) {
                glsl_write_expr(e, kind.components[i])
            } else {
                glsl_write_zero_value(e, sb, t.base)
            }
        }
        strings.write_byte(sb, ')')
    case:
        glsl_emit_unsupported(
            e,
            ir_type_get(e.m, result_ty).span,
            "unsupported constructor type in GLSL ES 3.00",
        )
    }
}

/*
Writes a unary expression: `-(x)`, `!(x)`/`not(x)` and `~(x)`.

Note:

- Vector logical not has no `!` in GLSL, so it becomes `not(v)`.
*/
glsl_emit_unary_expr :: proc(e: ^Glsl_Emitter, kind: Ir_Expr_Unary, result_ty: Ir_Type_Handle) {
    sb := e.sb
    _ = result_ty
    #partial switch kind.op {
    case .Negate:
        strings.write_string(sb, "-(")
        glsl_write_expr(e, kind.operand)
        strings.write_byte(sb, ')')
    case .Logical_Not:
        // GLSL has no `!` for bool vectors; scalars keep the plain operator.
        operand_expr := &e.m.expressions[int(kind.operand)]
        shape, shape_ok := glsl_get_type_shape(e.m, operand_expr.ty)
        if shape_ok && shape.kind == .Vector {
            strings.write_string(sb, "not(")
            glsl_write_expr(e, kind.operand)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "!(")
            glsl_write_expr(e, kind.operand)
            strings.write_byte(sb, ')')
        }
    case .Bitwise_Not:
        strings.write_string(sb, "~(")
        glsl_write_expr(e, kind.operand)
        strings.write_byte(sb, ')')
    }
}

/*
Writes an operand, splatting scalar values into the target vector shape.

Note:

- GLSL does not promote scalars to vectors, so mixed-shape operators must be
  rewritten as `vecN(scalar)` before they are combined.
*/
glsl_write_splatted_operand :: proc(
    e: ^Glsl_Emitter,
    handle: Ir_Expr_Handle,
    target: Glsl_Type_Shape,
) {
    operand_expr := &e.m.expressions[int(handle)]
    shape, ok := glsl_get_type_shape(e.m, operand_expr.ty)
    if ok && shape.kind == .Scalar && target.kind == .Vector {
        // Use the vector shape and the operand's scalar kind.
        glsl_write_shape_type_name(e.sb, target, shape.scalar)
        strings.write_byte(e.sb, '(')
        glsl_write_expr(e, handle)
        strings.write_byte(e.sb, ')')
    } else {
        glsl_write_expr(e, handle)
    }
}

/*
Writes a binary expression in its GLSL ES 3.00 equivalent form.

Inputs:

- `e`: emitter.
- `handle`: handle of the binary expression (used for diagnostics).
- `kind`: binary expression with operator and operands.
- `result_ty`: result type of the operation.

Note:

- Vector comparisons use `equal`/`notEqual`/`lessThan` family calls, bool
  vectors are combined lane by lane, float modulo becomes
  `a - b * trunc(a / b)` and integer modulo `a - b * (a / b)`, matching WGSL.
*/
glsl_emit_binary_expr :: proc(
    e: ^Glsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Binary,
    result_ty: Ir_Type_Handle,
) {
    sb := e.sb
    left_expr := &e.m.expressions[int(kind.left)]
    right_expr := &e.m.expressions[int(kind.right)]
    left_shape, left_ok := glsl_get_type_shape(e.m, left_expr.ty)
    right_shape, right_ok := glsl_get_type_shape(e.m, right_expr.ty)
    result_shape, result_ok := glsl_get_type_shape(e.m, result_ty)
    if !left_ok || !right_ok || !result_ok {
        glsl_emit_unsupported(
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
            target: Glsl_Type_Shape
            if left_shape.kind == .Vector {
                target = left_shape
            } else {
                target = right_shape
            }
            if target.scalar == .Bool {
                op := kind.op == .Equal ? " == " : " != "
                glsl_write_shape_type_name(sb, result_shape, .Bool)
                strings.write_byte(sb, '(')
                for lane in 0 ..< int(target.size) {
                    if lane > 0 {
                        strings.write_string(sb, ", ")
                    }
                    strings.write_byte(sb, '(')
                    glsl_write_expr_for_lane(e, kind.left, lane, target.size)
                    strings.write_string(sb, op)
                    glsl_write_expr_for_lane(e, kind.right, lane, target.size)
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
            glsl_write_splatted_operand(e, kind.left, target)
            strings.write_string(sb, ", ")
            glsl_write_splatted_operand(e, kind.right, target)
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
        glsl_write_expr(e, kind.left)
        fmt.sbprintf(sb, " %s ", op)
        glsl_write_expr(e, kind.right)
        strings.write_byte(sb, ')')
        return
    case .Logical_And, .Logical_Or, .And, .Or, .Xor:
        if scalar == .Bool {
            if result_shape.kind == .Vector {
                glsl_emit_vector_bool_binary(e, kind, result_shape)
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
            glsl_write_expr(e, kind.left)
            fmt.sbprintf(sb, " %s ", op)
            glsl_write_expr(e, kind.right)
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
            glsl_write_splatted_operand(e, kind.left, target)
            fmt.sbprintf(sb, " %s ", op)
            glsl_write_splatted_operand(e, kind.right, target)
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
        glsl_write_expr(e, kind.left)
        fmt.sbprintf(sb, " %s ", op)
        glsl_write_expr(e, kind.right)
        strings.write_byte(sb, ')')
        return
    }

    // Modulo requires special handling in GLSL.
    if kind.op == .Modulo {
        if scalar == .F32 || scalar == .F16 {
            // WGSL float modulo matches fmod/truncated remainder.
            strings.write_byte(sb, '(')
            glsl_write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " - ")
            glsl_write_splatted_operand(e, kind.right, result_shape)
            strings.write_string(sb, " * trunc(")
            glsl_write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " / ")
            glsl_write_splatted_operand(e, kind.right, result_shape)
            strings.write_string(sb, "))")
        } else if scalar == .I32 {
            strings.write_byte(sb, '(')
            glsl_write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " - ")
            glsl_write_splatted_operand(e, kind.right, result_shape)
            strings.write_string(sb, " * (")
            glsl_write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " / ")
            glsl_write_splatted_operand(e, kind.right, result_shape)
            strings.write_string(sb, "))")
        } else {
            strings.write_byte(sb, '(')
            glsl_write_splatted_operand(e, kind.left, result_shape)
            strings.write_string(sb, " % ")
            glsl_write_splatted_operand(e, kind.right, result_shape)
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
        glsl_write_splatted_operand(e, kind.left, result_shape)
        fmt.sbprintf(sb, " %s ", op)
        glsl_write_splatted_operand(e, kind.right, result_shape)
    } else {
        glsl_write_expr(e, kind.left)
        fmt.sbprintf(sb, " %s ", op)
        glsl_write_expr(e, kind.right)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a component-wise boolean operation on `bvecN` values.

Note:

- GLSL has no `&&`/`||` for boolean vectors and no `^^` at all, so each lane
  is selected with a ternary and reassembled into a `bvecN` constructor.
*/
glsl_emit_vector_bool_binary :: proc(
    e: ^Glsl_Emitter,
    kind: Ir_Expr_Binary,
    result_shape: Glsl_Type_Shape,
) {
    sb := e.sb
    right_shape, _ := glsl_get_type_shape(e.m, e.m.expressions[int(kind.right)].ty)
    _ = right_shape
    // Rebuild a bool vector from one ternary per lane.
    glsl_write_shape_type_name(sb, result_shape, .Bool)
    strings.write_byte(sb, '(')
    for lane in 0 ..< int(result_shape.size) {
        if lane > 0 {
            strings.write_string(sb, ", ")
        }
        strings.write_byte(sb, '(')
        // WGSL logical/logical-or/xor map to GLSL `&&`, `||` and `!=` on bools.
        glsl_write_expr_for_lane(e, kind.left, lane, result_shape.size)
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
        glsl_write_expr_for_lane(e, kind.right, lane, result_shape.size)
        strings.write_byte(sb, ')')
    }
    strings.write_byte(sb, ')')
}

/*
Writes the value of one vector lane, parenthesizing the base expression.

Note:

- A scalar operand is written unchanged; every lane then reads the same
  value, which is how splatting operands behave.
*/
glsl_write_expr_for_lane :: proc(e: ^Glsl_Emitter, handle: Ir_Expr_Handle, lane: int, size: u8) {
    expr := &e.m.expressions[int(handle)]
    shape, ok := glsl_get_type_shape(e.m, expr.ty)
    if ok && shape.kind == .Vector {
        strings.write_byte(e.sb, '(')
        // Parenthesize vector expression before selecting a component.
        glsl_write_expr(e, handle)
        strings.write_byte(e.sb, ')')
        glsl_write_component_access(e.sb, lane)
    } else {
        _ = size
        glsl_write_expr(e, handle)
    }
}

/*
Writes a `select` as a ternary, `mix` or per-lane ternary.

Inputs:

- `e`: emitter.
- `kind`: select expression with condition, accept and reject operands.
- `result_ty`: type of the selected value.

Note:

- Float vectors use `mix(reject, accept, condition)`; other vector types
  select lane by lane because GLSL has no boolean-vector ternary.
*/
glsl_emit_select_expr :: proc(e: ^Glsl_Emitter, kind: Ir_Expr_Select, result_ty: Ir_Type_Handle) {
    sb := e.sb
    cond_expr := &e.m.expressions[int(kind.condition)]
    cond_shape, cond_ok := glsl_get_type_shape(e.m, cond_expr.ty)
    result_shape, result_ok := glsl_get_type_shape(e.m, result_ty)
    if !result_ok {
        glsl_emit_unsupported(
            e,
            e.ep.span,
            "select with unsupported aggregate type in GLSL ES 3.00",
        )
        return
    }
    // A scalar condition selects whole values, which a GLSL ternary expresses.
    if !cond_ok || cond_shape.kind == .Scalar {
        strings.write_byte(sb, '(')
        glsl_write_expr(e, kind.condition)
        strings.write_string(sb, " ? ")
        glsl_write_expr(e, kind.accept)
        strings.write_string(sb, " : ")
        glsl_write_expr(e, kind.reject)
        strings.write_byte(sb, ')')
        return
    }
    // Vector selects: `mix` for floats, one ternary per lane otherwise.
    if cond_shape.kind == .Vector && result_shape.kind == .Vector {
        if result_shape.scalar == .F32 || result_shape.scalar == .F16 {
            strings.write_string(sb, "mix(")
            glsl_write_expr(e, kind.reject)
            strings.write_string(sb, ", ")
            glsl_write_expr(e, kind.accept)
            strings.write_string(sb, ", ")
            glsl_write_expr(e, kind.condition)
            strings.write_byte(sb, ')')
            return
        }
        glsl_write_shape_type_name(sb, result_shape, result_shape.scalar)
        strings.write_byte(sb, '(')
        for lane in 0 ..< int(result_shape.size) {
            if lane > 0 {
                strings.write_string(sb, ", ")
            }
            strings.write_byte(sb, '(')
            glsl_write_expr_for_lane(e, kind.condition, lane, result_shape.size)
            strings.write_string(sb, " ? ")
            glsl_write_expr_for_lane(e, kind.accept, lane, result_shape.size)
            strings.write_string(sb, " : ")
            glsl_write_expr_for_lane(e, kind.reject, lane, result_shape.size)
            strings.write_byte(sb, ')')
        }
        strings.write_byte(sb, ')')
        return
    }
    strings.write_byte(sb, '(')
    glsl_write_expr(e, kind.condition)
    strings.write_string(sb, " ? ")
    glsl_write_expr(e, kind.accept)
    strings.write_string(sb, " : ")
    glsl_write_expr(e, kind.reject)
    strings.write_byte(sb, ')')
}

/*
Writes an `as` conversion: constructors, `!= 0` for bool and `notEqual`.

Note:

- Same-shape conversions are a no-op, matrices convert through a constructor
  and bool conversions compare against the zero literal of the source kind.
*/
glsl_emit_as_expr :: proc(e: ^Glsl_Emitter, kind: Ir_Expr_As, result_ty: Ir_Type_Handle) {
    sb := e.sb
    operand_expr := &e.m.expressions[int(kind.expr)]
    src_shape, src_ok := glsl_get_type_shape(e.m, operand_expr.ty)
    dst_shape, dst_ok := glsl_get_type_shape(e.m, result_ty)
    if !src_ok || !dst_ok {
        glsl_write_expr(e, kind.expr)
        return
    }
    // Identical shapes need no conversion at all.
    if src_shape.kind == dst_shape.kind &&
       src_shape.size == dst_shape.size &&
       src_shape.columns == dst_shape.columns &&
       src_shape.rows == dst_shape.rows &&
       src_shape.scalar == dst_shape.scalar {
        glsl_write_expr(e, kind.expr)
        return
    }
    // Matrix conversions go through a constructor, which also resizes the shape.
    if src_shape.kind == .Matrix || dst_shape.kind == .Matrix {
        glsl_write_shape_type_name(sb, dst_shape, dst_shape.scalar)
        strings.write_byte(sb, '(')
        glsl_write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
        return
    }
    // Conversions to bool compare against zero: `!= 0` or `notEqual(v, vecN(0.0))`.
    if dst_shape.scalar == .Bool {
        if src_shape.scalar == .Bool {
            glsl_write_expr(e, kind.expr)
            return
        }
        if src_shape.kind == .Scalar {
            strings.write_byte(sb, '(')
            glsl_write_expr(e, kind.expr)
            strings.write_string(sb, " != ")
            glsl_write_scalar_literal(
                sb,
                src_shape.scalar,
                glsl_scalar_zero_value(src_shape.scalar),
            )
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "notEqual(")
            glsl_write_expr(e, kind.expr)
            strings.write_string(sb, ", ")
            glsl_write_shape_type_name(sb, src_shape, src_shape.scalar)
            strings.write_byte(sb, '(')
            glsl_write_scalar_literal(
                sb,
                src_shape.scalar,
                glsl_scalar_zero_value(src_shape.scalar),
            )
            strings.write_string(sb, "))")
        }
        return
    }
    if src_shape.scalar == .Bool {
        glsl_write_shape_type_name(sb, dst_shape, dst_shape.scalar)
        strings.write_byte(sb, '(')
        glsl_write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
        return
    }
    glsl_write_shape_type_name(sb, dst_shape, dst_shape.scalar)
    strings.write_byte(sb, '(')
    glsl_write_expr(e, kind.expr)
    strings.write_byte(sb, ')')
}

/*
Writes a bitcast through `floatBitsToInt`/`intBitsToFloat`/`uintBitsToFloat`.

Note:

- Only 32-bit scalar and vector bitcasts of the same shape exist in GLSL ES
  3.00; `int`/`uint` pairs become a constructor, anything else is rejected.
*/
glsl_emit_bitcast_expr :: proc(e: ^Glsl_Emitter, kind: Ir_Expr_Bitcast, result_ty: Ir_Type_Handle) {
    sb := e.sb
    operand_expr := &e.m.expressions[int(kind.expr)]
    src_shape, src_ok := glsl_get_type_shape(e.m, operand_expr.ty)
    dst_shape, dst_ok := glsl_get_type_shape(e.m, result_ty)
    if !src_ok ||
       !dst_ok ||
       src_shape.kind == .Matrix ||
       dst_shape.kind == .Matrix ||
       src_shape.size != dst_shape.size ||
       src_shape.kind != dst_shape.kind {
        glsl_emit_unsupported(e, e.ep.span, "GLSL ES 3.00 does not support this bitcast")
        return
    }
    // Same component kind: the bit pattern is already what the result wants.
    if src_shape.scalar == dst_shape.scalar {
        glsl_write_expr(e, kind.expr)
        return
    }
    // GLSL only bit-casts float <-> int/uint; int <-> uint is a constructor.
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
        glsl_write_shape_type_name(sb, dst_shape, dst_shape.scalar)
        strings.write_byte(sb, '(')
        glsl_write_expr(e, kind.expr)
        strings.write_byte(sb, ')')
        return
    }
    if len(name) == 0 {
        glsl_emit_unsupported(e, e.ep.span, "GLSL ES 3.00 does not support this bitcast")
        return
    }
    strings.write_string(sb, name)
    strings.write_byte(sb, '(')
    glsl_write_expr(e, kind.expr)
    strings.write_byte(sb, ')')
}

/*
Writes `name(arg, arg, ...)` for a GLSL builtin call.

Inputs:

- `e`: emitter.
- `name`: GLSL function name to call.
- `args`: argument handles to write in order.
*/
glsl_write_math_call :: proc(e: ^Glsl_Emitter, name: string, args: []Ir_Expr_Handle) {
    sb := e.sb
    // Plain `name(arg, ...)`: arguments are already typed GLSL expressions.
    strings.write_string(sb, name)
    strings.write_byte(sb, '(')
    for arg, i in args {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        glsl_write_expr(e, arg)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a comma-separated argument list for the given handles.
*/
glsl_write_call_arg_handles :: proc(e: ^Glsl_Emitter, args: []Ir_Expr_Handle) {
    // An empty argument list writes nothing, so callers can always call this.
    sb := e.sb
    for arg, i in args {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        glsl_write_expr(e, arg)
    }
}

/*
Writes a WGSL builtin from `Ir_Expr_Math` as its GLSL counterpart.

Inputs:

- `e`: emitter.
- `handle`: handle of the math expression (used for diagnostics).
- `kind`: math expression with builtin id and argument handles.
- `result_ty`: type of the result, which picks the helper and shape.

Note:

- Builtins without a direct GLSL equivalent are lowered here: `saturate` to
  `clamp(x, 0, 1)`, integer `clamp` to `min(max(...))`, `ldexp` to
  `x * exp2(float(e))`, `fma` to `a * b + c`, and the bit helpers to the
  emitted `oda_*` functions.
*/
glsl_emit_math_expr :: proc(
    e: ^Glsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Math,
    result_ty: Ir_Type_Handle,
) {
    sb := e.sb
    if kind.fun == .Frexp {
        strings.write_string(sb, glsl_frexp_helper_name(result_ty))
        strings.write_byte(sb, '(')
        if len(kind.args) > 0 {
            glsl_write_expr(e, kind.args[0])
        }
        strings.write_byte(sb, ')')
        return
    }
    if kind.fun == .Modf {
        strings.write_string(sb, glsl_modf_helper_name(result_ty))
        strings.write_byte(sb, '(')
        if len(kind.args) > 0 {
            glsl_write_expr(e, kind.args[0])
        }
        strings.write_byte(sb, ')')
        return
    }
    res_shape, res_ok := glsl_get_type_shape(e.m, result_ty)
    if !res_ok {
        glsl_emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "math builtin on unsupported result type in GLSL ES 3.00",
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
        glsl_write_math_call(e, "acos", kind.args[:1])
    case .Acosh:
        glsl_write_math_call(e, "acosh", kind.args[:1])
    case .Asin:
        glsl_write_math_call(e, "asin", kind.args[:1])
    case .Asinh:
        glsl_write_math_call(e, "asinh", kind.args[:1])
    case .Atan:
        glsl_write_math_call(e, "atan", kind.args[:1])
    case .Atanh:
        glsl_write_math_call(e, "atanh", kind.args[:1])
    case .Atan2:
        glsl_write_math_call(e, "atan", kind.args[:2])
    case .Ceil:
        glsl_write_math_call(e, "ceil", kind.args[:1])
    case .Cos:
        glsl_write_math_call(e, "cos", kind.args[:1])
    case .Cosh:
        glsl_write_math_call(e, "cosh", kind.args[:1])
    case .Degrees:
        glsl_write_math_call(e, "degrees", kind.args[:1])
    case .Exp:
        glsl_write_math_call(e, "exp", kind.args[:1])
    case .Exp2:
        glsl_write_math_call(e, "exp2", kind.args[:1])
    case .Floor:
        glsl_write_math_call(e, "floor", kind.args[:1])
    case .Fract:
        glsl_write_math_call(e, "fract", kind.args[:1])
    case .Inverse_Sqrt:
        glsl_write_math_call(e, "inversesqrt", kind.args[:1])
    case .Log:
        glsl_write_math_call(e, "log", kind.args[:1])
    case .Log2:
        glsl_write_math_call(e, "log2", kind.args[:1])
    case .Radians:
        glsl_write_math_call(e, "radians", kind.args[:1])
    case .Round:
        glsl_write_math_call(e, "roundEven", kind.args[:1])
    case .Sin:
        glsl_write_math_call(e, "sin", kind.args[:1])
    case .Sinh:
        glsl_write_math_call(e, "sinh", kind.args[:1])
    case .Sqrt:
        glsl_write_math_call(e, "sqrt", kind.args[:1])
    case .Tan:
        glsl_write_math_call(e, "tan", kind.args[:1])
    case .Tanh:
        glsl_write_math_call(e, "tanh", kind.args[:1])
    case .Trunc:
        glsl_write_math_call(e, "trunc", kind.args[:1])
    case .Pow:
        glsl_write_math_call(e, "pow", kind.args[:2])
    case .Step:
        glsl_write_math_call(e, "step", kind.args[:2])
    case .Smooth_Step:
        glsl_write_math_call(e, "smoothstep", kind.args[:3])
    case .Fma:
        strings.write_byte(sb, '(')
        glsl_write_expr(e, arg0)
        strings.write_string(sb, " * ")
        glsl_write_expr(e, arg1)
        strings.write_string(sb, " + ")
        glsl_write_expr(e, arg2)
        strings.write_byte(sb, ')')
    case .Ldexp:
        exp_shape, exp_ok := glsl_get_type_shape(e.m, e.m.expressions[int(arg1)].ty)
        strings.write_byte(sb, '(')
        glsl_write_expr(e, arg0)
        strings.write_string(sb, " * exp2(")
        if exp_ok && exp_shape.kind == .Vector {
            fmt.sbprintf(sb, "vec%d(", exp_shape.size)
            glsl_write_expr(e, arg1)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "float(")
            glsl_write_expr(e, arg1)
            strings.write_byte(sb, ')')
        }
        strings.write_string(sb, "))")
    case .Mix:
        strings.write_string(sb, "mix(")
        glsl_write_expr(e, arg0)
        strings.write_string(sb, ", ")
        glsl_write_expr(e, arg1)
        strings.write_string(sb, ", ")
        scale_shape, scale_ok := glsl_get_type_shape(e.m, e.m.expressions[int(arg2)].ty)
        if res_shape.kind == .Vector && scale_ok && scale_shape.kind == .Scalar {
            glsl_write_shape_type_name(sb, res_shape, res_shape.scalar)
            strings.write_byte(sb, '(')
            glsl_write_expr(e, arg2)
            strings.write_byte(sb, ')')
        } else {
            glsl_write_expr(e, arg2)
        }
        strings.write_byte(sb, ')')
    case .Saturate:
        strings.write_string(sb, "clamp(")
        glsl_write_expr(e, arg0)
        strings.write_string(sb, ", ")
        glsl_write_zero_value(e, sb, result_ty)
        strings.write_string(sb, ", ")
        glsl_write_ones_value(sb, res_shape, scalar)
        strings.write_byte(sb, ')')
    case .Abs:
        if scalar == .U32 {
            glsl_write_expr(e, arg0)
        } else {
            glsl_write_math_call(e, "abs", kind.args[:1])
        }
    case .Sign:
        if scalar == .U32 {
            strings.write_string(sb, "min(")
            glsl_write_expr(e, arg0)
            strings.write_string(sb, ", ")
            glsl_write_ones_value(sb, res_shape, .U32)
            strings.write_byte(sb, ')')
        } else {
            glsl_write_math_call(e, "sign", kind.args[:1])
        }
    case .Clamp:
        if scalar == .F32 || scalar == .F16 {
            glsl_write_math_call(e, "clamp", kind.args[:3])
        } else {
            strings.write_string(sb, "min(max(")
            glsl_write_expr(e, arg0)
            strings.write_string(sb, ", ")
            glsl_write_expr(e, arg1)
            strings.write_string(sb, "), ")
            glsl_write_expr(e, arg2)
            strings.write_byte(sb, ')')
        }
    case .Max:
        glsl_write_math_call(e, "max", kind.args[:2])
    case .Min:
        glsl_write_math_call(e, "min", kind.args[:2])
    case .Dot:
        arg0_shape, arg0_ok := glsl_get_type_shape(e.m, e.m.expressions[int(arg0)].ty)
        if arg0_ok && arg0_shape.kind == .Vector && arg0_shape.scalar != .F32 {
            // Integer dot product polyfill.
            strings.write_byte(sb, '(')
            for lane in 0 ..< int(arg0_shape.size) {
                if lane > 0 {
                    strings.write_string(sb, " + ")
                }
                strings.write_byte(sb, '(')
                glsl_write_expr_for_lane(e, arg0, lane, arg0_shape.size)
                strings.write_string(sb, " * ")
                glsl_write_expr_for_lane(e, arg1, lane, arg0_shape.size)
                strings.write_byte(sb, ')')
            }
            strings.write_byte(sb, ')')
        } else {
            glsl_write_math_call(e, "dot", kind.args[:2])
        }
    case .Dot4_I8_Packed:
        glsl_write_math_call(e, "oda_dot4_i8_packed", kind.args[:2])
    case .Dot4_U8_Packed:
        glsl_write_math_call(e, "oda_dot4_u8_packed", kind.args[:2])
    case .Cross:
        glsl_write_math_call(e, "cross", kind.args[:2])
    case .Length:
        glsl_write_math_call(e, "length", kind.args[:1])
    case .Distance:
        glsl_write_math_call(e, "distance", kind.args[:2])
    case .Normalize:
        glsl_write_math_call(e, "normalize", kind.args[:1])
    case .Reflect:
        glsl_write_math_call(e, "reflect", kind.args[:2])
    case .Refract:
        glsl_write_math_call(e, "refract", kind.args[:3])
    case .Face_Forward:
        glsl_write_math_call(e, "faceforward", kind.args[:3])
    case .Determinant:
        glsl_write_math_call(e, "determinant", kind.args[:1])
    case .Transpose:
        glsl_write_math_call(e, "transpose", kind.args[:1])
    case .Quantize_To_F16:
        glsl_emit_quantize_to_f16(e, arg0, res_shape)
    case .Count_One_Bits:
        glsl_write_math_call(e, "oda_bit_count", kind.args[:1])
    case .Reverse_Bits:
        glsl_write_math_call(e, "oda_reverse_bits", kind.args[:1])
    case .Count_Trailing_Zeros:
        glsl_emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .Count_Leading_Zeros:
        glsl_emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .First_Trailing_Bit:
        glsl_emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .First_Leading_Bit:
        glsl_emit_count_zeros_or_bits(e, kind, res_shape, arg0, result_ty)
    case .Extract_Bits:
        strings.write_string(sb, "oda_bitfield_extract(")
        glsl_write_expr(e, arg0)
        strings.write_string(sb, ", int(min(")
        glsl_write_expr(e, arg1)
        strings.write_string(sb, ", 32u)), int(min(")
        glsl_write_expr(e, arg2)
        strings.write_string(sb, ", 32u)))")
    case .Insert_Bits:
        strings.write_string(sb, "oda_bitfield_insert(")
        glsl_write_expr(e, arg0)
        strings.write_string(sb, ", ")
        glsl_write_expr(e, arg1)
        strings.write_string(sb, ", int(min(")
        glsl_write_expr(e, arg2)
        strings.write_string(sb, ", 32u)), int(min(")
        glsl_write_expr(e, arg3)
        strings.write_string(sb, ", 32u)))")
    case .Pack4x8_Snorm:
        glsl_write_math_call(e, "oda_pack_snorm4x8", kind.args[:1])
    case .Pack4x8_Unorm:
        glsl_write_math_call(e, "oda_pack_unorm4x8", kind.args[:1])
    case .Unpack4x8_Snorm:
        glsl_write_math_call(e, "oda_unpack_snorm4x8", kind.args[:1])
    case .Unpack4x8_Unorm:
        glsl_write_math_call(e, "oda_unpack_unorm4x8", kind.args[:1])
    case .Pack2x16_Snorm:
        glsl_write_math_call(e, "packSnorm2x16", kind.args[:1])
    case .Pack2x16_Unorm:
        glsl_write_math_call(e, "packUnorm2x16", kind.args[:1])
    case .Pack2x16_Float:
        glsl_write_math_call(e, "packHalf2x16", kind.args[:1])
    case .Unpack2x16_Snorm:
        glsl_write_math_call(e, "unpackSnorm2x16", kind.args[:1])
    case .Unpack2x16_Unorm:
        glsl_write_math_call(e, "unpackUnorm2x16", kind.args[:1])
    case .Unpack2x16_Float:
        glsl_write_math_call(e, "unpackHalf2x16", kind.args[:1])
    case .Frexp, .Modf:
    // Handled above.
    }
}

/*
Writes `countTrailingZeros`, `countLeadingZeros` and the first-bit builtins.

Inputs:

- `e`: emitter.
- `kind`: math expression; the builtin id picks the helper.
- `res_shape`: result shape, whose signedness decides on a wrapper.
- `arg0`: operand handle.
- `result_ty`: result type (unused, kept for symmetry).

Note:

- The helpers return signed `int`, so unsigned results wrap the call in a
  `uvecN(...)`/`uint(...)` constructor.
*/
glsl_emit_count_zeros_or_bits :: proc(
    e: ^Glsl_Emitter,
    kind: Ir_Expr_Math,
    res_shape: Glsl_Type_Shape,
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
        glsl_write_shape_constructor_prefix(sb, res_shape, .U32)
    }
    strings.write_string(sb, call_name)
    strings.write_byte(sb, '(')
    glsl_write_arg_as_uint_shape(e, arg0, res_shape)
    strings.write_byte(sb, ')')
    if wrap_unsigned {
        strings.write_byte(sb, ')')
    }
    _ = result_ty
}

/*
Writes an operand coerced to an unsigned shape, adding a constructor if needed.
*/
glsl_write_arg_as_uint_shape :: proc(
    e: ^Glsl_Emitter,
    handle: Ir_Expr_Handle,
    shape: Glsl_Type_Shape,
) {
    sb := e.sb
    expr := &e.m.expressions[int(handle)]
    // An operand that is already the right unsigned shape passes through.
    arg_shape, ok := glsl_get_type_shape(e.m, expr.ty)
    if ok && arg_shape.kind == shape.kind && arg_shape.scalar == .U32 {
        glsl_write_expr(e, handle)
        return
    }
    glsl_write_shape_constructor_prefix(sb, shape, .U32)
    glsl_write_expr(e, handle)
    strings.write_byte(sb, ')')
}

/*
Writes `quantizeToF16` as a `packHalf2x16`/`unpackHalf2x16` round trip.

Note:

- GLSL ES 3.00 has no f16 type, so the round trip through the packed half
  format is the only portable way to reproduce the rounding.
*/
glsl_emit_quantize_to_f16 :: proc(e: ^Glsl_Emitter, arg: Ir_Expr_Handle, shape: Glsl_Type_Shape) {
    // The packed half round trip works on pairs, so odd lane counts are padded.
    sb := e.sb
    switch shape.kind {
    case .Scalar:
        strings.write_string(sb, "unpackHalf2x16(packHalf2x16(vec2(")
        glsl_write_expr(e, arg)
        strings.write_string(sb, "))).x")
    case .Vector:
        if shape.size == 2 {
            strings.write_string(sb, "unpackHalf2x16(packHalf2x16(")
            glsl_write_expr(e, arg)
            strings.write_string(sb, "))")
        } else if shape.size == 3 {
            strings.write_string(sb, "vec3(unpackHalf2x16(packHalf2x16((")
            glsl_write_expr(e, arg)
            strings.write_string(sb, ").xy)), unpackHalf2x16(packHalf2x16((")
            glsl_write_expr(e, arg)
            strings.write_string(sb, ").zz)).x)")
        } else {
            strings.write_string(sb, "vec4(unpackHalf2x16(packHalf2x16((")
            glsl_write_expr(e, arg)
            strings.write_string(sb, ").xy)), unpackHalf2x16(packHalf2x16((")
            glsl_write_expr(e, arg)
            strings.write_string(sb, ").zw)))")
        }
    case .Matrix, .Other:
        glsl_emit_unsupported(e, e.ep.span, "unsupported quantizeToF16 shape")
    }
}

/*
Resolves where a texture operand comes from, using an empty scan context.

Note:

- Used while emitting: the current function context of the emitter decides
  whether a parameter index resolves to a caller argument name.
*/
glsl_resolve_image_origin :: proc(e: ^Glsl_Emitter, handle: Ir_Expr_Handle) -> Glsl_Sampler_Source {
    // The emitter's current variant binds handle parameters to globals.
    ctx := Glsl_Scan_Ctx {
        e        = e,
        fn       = e.cur_fn,
        fn_id    = e.cur_fn_id,
        variant  = e.cur_variant,
        bindings = e.cur_bindings,
    }
    return glsl_resolve_handle_origin(&ctx, handle)
}

/*
Writes the combined sampler operand for a load or query expression.

Returns:

- True when a sampler name was written; false after a diagnostic.

Note:

- The image operand must resolve to a module-scope texture, either directly or
  through the current helper variant's handle bindings. Loads and queries on a
  texture with multiple samplers reuse the last recorded pair uniform.
*/
glsl_write_image_sampler_operand :: proc(e: ^Glsl_Emitter, image_handle: Ir_Expr_Handle) -> bool {
    sb := e.sb
    origin := glsl_resolve_image_origin(e, image_handle)
    if origin.kind == .Global {
        if img_index, is_storage := e.image_by_global[origin.global]; is_storage {
            strings.write_string(sb, e.images[img_index].name)
            return true
        }
        name, ok := e.texture_sampler_name[origin.global]
        if !ok {
            glsl_emit_error(
                e,
                e.m.expressions[int(image_handle)].span,
                "internal error: missing combined sampler uniform",
            )
            return false
        }
        strings.write_string(sb, name)
        return true
    }
    glsl_emit_error(
        e,
        e.m.expressions[int(image_handle)].span,
        "texture operand is not a module-scope texture handle",
    )
    return false
}

/*
Writes the combined sampler operand of a `textureSample` call.

Inputs:

- `e`: emitter.
- `image_handle`: expression that produced the sampled texture.
- `sampler_handle`: expression that produced the sampler.

Returns:

- True when a sampler uniform name was written; false after a diagnostic.

Note:

- Both operands must resolve to module-scope handles. Specialized helper
  variants bind their texture and sampler parameters to globals, so the exact
  `(texture, sampler)` pair is known at every sample expression.
*/
glsl_write_sample_sampler_operand :: proc(
    e: ^Glsl_Emitter,
    image_handle: Ir_Expr_Handle,
    sampler_handle: Ir_Expr_Handle,
) -> bool {
    sb := e.sb
    image_origin := glsl_resolve_image_origin(e, image_handle)
    if image_origin.kind == .Global {
        if img_index, is_storage := e.image_by_global[image_origin.global]; is_storage {
            strings.write_string(sb, e.images[img_index].name)
            return true
        }
    }
    if image_origin.kind != .Global {
        glsl_emit_error(
            e,
            e.m.expressions[int(image_handle)].span,
            "texture operand is not a module-scope texture handle",
        )
        return false
    }
    sampler_origin := glsl_resolve_image_origin(e, sampler_handle)
    if sampler_origin.kind != .Global {
        glsl_emit_error(
            e,
            e.m.expressions[int(image_handle)].span,
            "sampler operand is not a module-scope sampler handle",
        )
        return false
    }
    key := Glsl_Sampler_Pair_Key {
        texture = image_origin.global,
        sampler = sampler_origin.global,
    }
    name, ok := e.sampler_pair_names[key]
    if !ok {
        glsl_emit_error(
            e,
            e.m.expressions[int(image_handle)].span,
            "internal error: missing combined sampler uniform for texture '%s'",
            e.m.globals[int(image_origin.global)].name,
        )
        return false
    }
    strings.write_string(sb, name)
    return true
}

/*
Writes an array layer index as `float(...)`, as GLSL array coordinates want.
*/
glsl_write_image_array_index_float :: proc(e: ^Glsl_Emitter, handle: Ir_Expr_Handle) {
    // GLSL array layer coordinates are floats even though the IR uses u32.
    strings.write_string(e.sb, "float(")
    glsl_write_expr(e, handle)
    strings.write_byte(e.sb, ')')
}

/*
Writes a texture sample in its `texture*` GLSL form.

Inputs:

- `e`: emitter.
- `handle`: handle of the sample expression (used for diagnostics).
- `kind`: sample expression with image, sampler, coordinate, level, offset,
  array index and depth reference operands.
- `result_ty`: type of the sampled value (unused, kept for symmetry).

Note:

- The GLSL function comes from the sample level and offset: `texture`,
  `textureOffset`, `textureLod`, `textureLodOffset`, `textureGrad`,
  `textureGradOffset`, or the bias forms. Shadow samplers pack the reference
  into the coordinate vector while it still fits in four components; the
  explicit-LOD forms of array/cube shadows become `textureGrad` with zero
  gradients because GLSL ES 3.00 has no `textureLod` for them.
*/
glsl_emit_image_sample_expr :: proc(
    e: ^Glsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Sample,
    result_ty: Ir_Type_Handle,
) {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type)
    if !is_image {
        glsl_emit_error(
            e,
            e.m.expressions[int(handle)].span,
            "textureSample operand is not a texture",
        )
        return
    }
    _ = result_ty
    is_depth := image.class == .Depth
    has_depth_ref := kind.depth_ref != nil
    is_compare := is_depth && has_depth_ref

    // Determine the base function and any level-specific arguments.
    level_kind: Ir_Sample_Level = kind.level

    has_offset := kind.offset != nil
    workaround_shadow_lod := false
    if is_compare && (image.dimension == .D2_Array || image.dimension == .Cube) {
        #partial switch l in level_kind {
        case Ir_Sample_Zero, Ir_Sample_Base_Clamp:
            workaround_shadow_lod = true
        case Ir_Sample_One:
            glsl_emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "GLSL ES 3.00 does not support explicit LOD sampling of shadow array/cube textures",
            )
            return
        case Ir_Sample_Exact:
            level_is_zero := false
            if value, ok := glsl_eval_const_scalar_expr(e.m, l.expr); ok {
                if f, f_ok := glsl_scalar_value_as_f64(value); f_ok && f == 0.0 {
                    level_is_zero = true
                }
            }
            if level_is_zero {
                workaround_shadow_lod = true
            } else {
                glsl_emit_unsupported(
                    e,
                    e.m.expressions[int(handle)].span,
                    "GLSL ES 3.00 does not support explicit LOD sampling of shadow " +
                    "array/cube textures",
                )
                return
            }
        case:
        }
    }
    if has_offset && is_compare && image.dimension == .D2_Array {
        glsl_emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "GLSL ES 3.00 does not support texture offsets on 2D array shadow textures",
        )
        return
    }

    base_name: string
    #partial switch l in level_kind {
    case Ir_Sample_Auto:
        base_name = "texture"
    case Ir_Sample_Bias:
        base_name = "texture"
    case Ir_Sample_Gradient:
        base_name = "textureGrad"
    case Ir_Sample_Zero, Ir_Sample_One, Ir_Sample_Base_Clamp, Ir_Sample_Exact:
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
    if !glsl_write_sample_sampler_operand(e, kind.image, kind.sampler) {
        return
    }
    strings.write_string(sb, ", ")

    // Coordinate vector, including array layer and compare reference where
    // required by GLSL.
    coord_shape, coord_ok := glsl_get_type_shape(e.m, e.m.expressions[int(kind.coordinate)].ty)
    coord_dims: int = 2
    #partial switch image.dimension {
    case .D2, .D2_Array:
        coord_dims = 2
    case .D3, .Cube, .Cube_Array:
        coord_dims = 3
    case .D1:
        coord_dims = 1
    case .D2_Multisampled:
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
    glsl_write_expr(e, kind.coordinate)
    if has_array {
        if idx, has := kind.array_index.?; has {
            strings.write_string(sb, ", ")
            glsl_write_image_array_index_float(e, idx)
        }
    }
    if merge_compare_ref {
        if dref, has := kind.depth_ref.?; has {
            strings.write_string(sb, ", ")
            glsl_write_expr(e, dref)
        }
    }
    if coord_components > 1 {
        strings.write_byte(sb, ')')
    }
    if is_compare && !merge_compare_ref {
        if dref, has := kind.depth_ref.?; has {
            strings.write_string(sb, ", ")
            glsl_write_expr(e, dref)
        }
    }

    // Level-specific arguments.
    offset_handle, has_offset_value := kind.offset.?
    #partial switch l in level_kind {
    case Ir_Sample_Auto:
        if has_offset_value {
            strings.write_string(sb, ", ")
            glsl_write_expr(e, offset_handle)
        }
    case Ir_Sample_Bias:
        if has_offset_value {
            strings.write_string(sb, ", ")
            glsl_write_expr(e, offset_handle)
        }
        strings.write_string(sb, ", ")
        glsl_write_expr(e, l.expr)
    case Ir_Sample_Zero, Ir_Sample_Base_Clamp:
        if workaround_shadow_lod {
            grad_dim := image.dimension == .Cube ? 3 : 2
            fmt.sbprintf(sb, ", vec%d(0.0), vec%d(0.0)", grad_dim, grad_dim)
        } else {
            strings.write_string(sb, ", 0.0")
        }
        if has_offset_value {
            strings.write_string(sb, ", ")
            glsl_write_expr(e, offset_handle)
        }
    case Ir_Sample_One:
        strings.write_string(sb, ", 1.0")
        if has_offset_value {
            strings.write_string(sb, ", ")
            glsl_write_expr(e, offset_handle)
        }
    case Ir_Sample_Exact:
        if workaround_shadow_lod {
            grad_dim := image.dimension == .Cube ? 3 : 2
            fmt.sbprintf(sb, ", vec%d(0.0), vec%d(0.0)", grad_dim, grad_dim)
        } else {
            strings.write_string(sb, ", ")
            if image.class == .Depth {
                strings.write_string(sb, "float(")
                glsl_write_expr(e, l.expr)
                strings.write_byte(sb, ')')
            } else {
                glsl_write_expr(e, l.expr)
            }
        }
        if has_offset_value {
            strings.write_string(sb, ", ")
            glsl_write_expr(e, offset_handle)
        }
    case Ir_Sample_Gradient:
        strings.write_string(sb, ", ")
        glsl_write_expr(e, l.dx)
        strings.write_string(sb, ", ")
        glsl_write_expr(e, l.dy)
        if has_offset_value {
            strings.write_string(sb, ", ")
            glsl_write_expr(e, offset_handle)
        }
    }
    strings.write_byte(sb, ')')
    if wrapped_depth {
        strings.write_string(sb, ").x")
    }
}

/*
Writes an integer coordinate vector for an image load or store.
*/
glsl_write_image_integer_coord :: proc(
    e: ^Glsl_Emitter,
    image: Ir_Image_Type,
    coordinate: Ir_Expr_Handle,
    array_index: Maybe(Ir_Expr_Handle),
) -> bool {
    sb := e.sb
    #partial switch image.dimension {
    case .D1:
        strings.write_string(sb, "int(")
        glsl_write_expr(e, coordinate)
        strings.write_byte(sb, ')')
        return !e.failed
    case .D2:
        strings.write_string(sb, "ivec2(")
        glsl_write_expr(e, coordinate)
        strings.write_byte(sb, ')')
        return !e.failed
    case .D2_Array:
        strings.write_string(sb, "ivec3(ivec2(")
        glsl_write_expr(e, coordinate)
        strings.write_string(sb, "), int(")
        if idx, has := array_index.?; has {
            glsl_write_expr(e, idx)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
        return !e.failed
    case .D3:
        strings.write_string(sb, "ivec3(")
        glsl_write_expr(e, coordinate)
        strings.write_byte(sb, ')')
        return !e.failed
    }
    glsl_emit_unsupported(
        e,
        e.m.expressions[int(coordinate)].span,
        "unsupported image coordinate dimension",
    )
    return false
}

/*
Writes `textureLoad` as `texelFetch`.

Note:

- Storage, cube and multisampled textures are rejected earlier; 1D textures
  are rejected on ES targets. Depth textures are wrapped in `(...).x` so the
  result stays a scalar.
*/
glsl_emit_image_load_expr :: proc(
    e: ^Glsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Load,
    result_ty: Ir_Type_Handle,
) {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type)
    if !is_image {
        glsl_emit_error(
            e,
            e.m.expressions[int(handle)].span,
            "textureLoad operand is not a texture",
        )
        return
    }
    _ = result_ty
    if image.class == .Storage {
        if !glsl_target_supports_compute(e.target) {
            glsl_emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "GLSL ES 3.00 (WebGL2) does not support storage textures",
            )
            return
        }
        strings.write_string(sb, "imageLoad(")
        if !glsl_write_image_sampler_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, ", ")
        if !glsl_write_image_integer_coord(e, image, kind.coordinate, kind.array_index) {
            return
        }
        strings.write_byte(sb, ')')
        return
    }
    if (image.dimension == .D2_Multisampled &&
        !glsl_target_supports_multisampled_textures(e.target)) ||
       (image.dimension == .D1 && glsl_target_is_es(e.target)) ||
       image.dimension == .Cube ||
       image.dimension == .Cube_Array {
        glsl_emit_unsupported(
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
    if !glsl_write_image_sampler_operand(e, kind.image) {
        return
    }
    strings.write_string(sb, ", ")

    coord_shape, coord_ok := glsl_get_type_shape(e.m, e.m.expressions[int(kind.coordinate)].ty)
    // texelFetch takes an ivec coordinate; arrays add the layer as a component
    // and 1D takes a bare integer index.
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
    if image.dimension == .D1 {
        strings.write_string(sb, "int(")
        glsl_write_expr(e, kind.coordinate)
        strings.write_byte(sb, ')')
    } else {
        fmt.sbprintf(sb, "ivec%d(", coord_size)
        if image.dimension == .D2_Array {
            // 2D array textures pack the layer next to the 2D coordinate.
            strings.write_string(sb, "ivec2(")
            glsl_write_expr(e, kind.coordinate)
            strings.write_string(sb, "), int(")
            if idx, has := kind.array_index.?; has {
                glsl_write_expr(e, idx)
            } else {
                strings.write_string(sb, "0")
            }
            strings.write_byte(sb, ')')
        } else {
            glsl_write_expr(e, kind.coordinate)
        }
        strings.write_byte(sb, ')')
    }
    strings.write_string(sb, ", ")
    if image.dimension == .D2_Multisampled {
        // Multisampled fetches take a sample index instead of a mip level.
        if sample_index, has := kind.sample_index.?; has {
            strings.write_string(sb, "int(")
            glsl_write_expr(e, sample_index)
            strings.write_byte(sb, ')')
        } else {
            strings.write_string(sb, "0")
        }
    } else {
        // WGSL textureLoad has no explicit level, so a missing one stays 0.
        level_text := false
        if level, has := kind.level.?; has {
            strings.write_string(sb, "int(")
            glsl_write_expr(e, level)
            strings.write_byte(sb, ')')
            level_text = true
        }
        if !level_text {
            strings.write_string(sb, "0")
        }
    }
    strings.write_byte(sb, ')')
    if wrapped_depth {
        strings.write_string(sb, ").x")
    }
}

/*
Writes `textureDimensions`, `textureNumLayers` and friends.

Note:

- `textureSize` returns `ivec`, so the result is wrapped in a `uvecN(...)`
  constructor; array textures drop the layer component with `.xy`, and layer
  counts read the `.z` component of a `textureSize` call.
*/
glsl_emit_image_query_expr :: proc(
    e: ^Glsl_Emitter,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Query,
    result_ty: Ir_Type_Handle,
) {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type)
    if !is_image {
        glsl_emit_error(
            e,
            e.m.expressions[int(handle)].span,
            "texture query operand is not a texture",
        )
        return
    }
    // textureSize returns `ivec`, so the result type decides the uvec wrapper.
    res_shape, res_ok := glsl_get_type_shape(e.m, result_ty)
    if !res_ok {
        glsl_emit_unsupported(
            e,
            e.m.expressions[int(handle)].span,
            "unsupported texture query result type",
        )
        return
    }
    switch kind.kind {
    case .Size:
        if image.class == .Storage {
            if !glsl_target_supports_compute(e.target) {
                glsl_emit_unsupported(
                    e,
                    e.m.expressions[int(handle)].span,
                    "GLSL ES 3.00 (WebGL2) does not support storage textures",
                )
                return
            }
            glsl_write_shape_constructor_prefix(sb, res_shape, .U32)
            strings.write_string(sb, "imageSize(")
            if !glsl_write_image_sampler_operand(e, kind.image) {
                return
            }
            strings.write_byte(sb, ')')
            if image.dimension == .D2_Array {
                strings.write_string(sb, ".xy")
            }
            strings.write_byte(sb, ')')
            return
        }
        // `textureSize` needs an explicit level except for multisampled
        // samplers; arrays drop the layer again.
        glsl_write_shape_constructor_prefix(sb, res_shape, .U32)
        strings.write_string(sb, "textureSize(")
        if !glsl_write_image_sampler_operand(e, kind.image) {
            return
        }
        is_multisample := image.dimension == .D2_Multisampled
        if !is_multisample {
            strings.write_string(sb, ", ")
            if level, has := kind.level.?; has {
                strings.write_string(sb, "int(")
                glsl_write_expr(e, level)
                strings.write_byte(sb, ')')
            } else {
                strings.write_string(sb, "0")
            }
        }
        strings.write_byte(sb, ')')
        is_array := image.dimension == .D2_Array || image.dimension == .Cube_Array
        if is_array {
            strings.write_string(sb, ".xy")
        }
        strings.write_byte(sb, ')')
    case .Layers:
        // Layer counts only exist for array textures.
        if image.dimension != .D2_Array && image.dimension != .Cube_Array {
            glsl_emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "textureNumLayers requires an array texture",
            )
            return
        }
        if image.class == .Storage {
            strings.write_string(sb, "uint(imageSize(")
            if !glsl_write_image_sampler_operand(e, kind.image) {
                return
            }
            strings.write_string(sb, ").z)")
            return
        }
        strings.write_string(sb, "uint(textureSize(")
        if !glsl_write_image_sampler_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, ", 0).z)")
    case .Samples:
        if image.dimension != .D2_Multisampled ||
           !glsl_target_supports_texture_samples(e.target) {
            glsl_emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "GLSL ES 3.00 (WebGL2) does not support textureNumSamples",
            )
            return
        }
        strings.write_string(sb, "uint(textureSamples(")
        if !glsl_write_image_sampler_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, "))")
    case .Levels:
        if !glsl_target_supports_texture_levels(e.target) {
            glsl_emit_unsupported(
                e,
                e.m.expressions[int(handle)].span,
                "GLSL ES 3.00 (WebGL2) does not support textureNumLevels",
            )
            return
        }
        strings.write_string(sb, "uint(textureQueryLevels(")
        if !glsl_write_image_sampler_operand(e, kind.image) {
            return
        }
        strings.write_string(sb, "))")
    }
}
