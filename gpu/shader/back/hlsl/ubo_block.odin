package hlslgen

import "core:fmt"
import "core:strings"

import ir "../../ir"

// General support for WGSL matCx2 matrices inside uniform buffers. HLSL
// cbuffers pad every row of a row_major floatCx2 matrix to 16 bytes, while
// WGSL lays out each vec2 column with 8-byte alignment. Like Naga, uniform
// blocks containing matCx2 in nested/array positions use a separate block
// representation made of float2 columns, plus conversion helpers that rebuild
// the normal HLSL value type on load.

type_contains_tight_matrix :: proc(e: ^Emitter, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Matrix_Type:
        return inner.rows == 2 && inner.scalar == .F32
    case ir.Array_Type:
        return type_contains_tight_matrix(e, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_tight_matrix(e, member.ty) {
                return true
            }
        }
    case ir.Pointer_Type:
        return type_contains_tight_matrix(e, inner.base)
    }
    return false
}

// A struct containing f16 needs a dedicated padded block type when it is
// nested inside a uniform block or array: HLSL's native 16-bit cbuffer
// alignment for half2/half3 differs from WGSL's required alignment and member
// offsets. Arrays of such structs inherit the need.
type_is_f16_struct_aggregate :: proc(e: ^Emitter, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Struct_Type:
        return type_contains_f16(e.m, ty)
    case ir.Array_Type:
        return type_is_f16_struct_aggregate(e, inner.base)
    }
    return false
}

ubo_needs_block_repr :: proc(e: ^Emitter, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Array_Type:
        return type_contains_tight_matrix(e, ty) || type_is_f16_struct_aggregate(e, ty)
    case ir.Struct_Type:
        for member in inner.members {
            if _, tight := type_is_tight_matrix(e.m, member.ty); tight {
                continue
            }
            if type_contains_tight_matrix(e, member.ty) ||
               type_is_f16_struct_aggregate(e, member.ty) {
                return true
            }
        }
    }
    return false
}

mark_block_type_required :: proc(e: ^Emitter, ty: ir.Type_Handle) {
    if int(ty) >= len(e.m.types) {
        return
    }
    if _, tight := type_is_tight_matrix(e.m, ty); tight {
        return
    }
    if !type_contains_tight_matrix(e, ty) && !type_is_f16_struct_aggregate(e, ty) {
        return
    }
    if e.block_required[ty] {
        return
    }
    e.block_required[ty] = true
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Array_Type:
        mark_block_type_required(e, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if _, tight := type_is_tight_matrix(e.m, member.ty); tight {
                continue
            }
            if type_contains_tight_matrix(e, member.ty) ||
               type_is_f16_struct_aggregate(e, member.ty) {
                mark_block_type_required(e, member.ty)
            }
        }
    }
}

// Tight matrices are decomposed into explicit column-vector fields. f32
// matCx2 matrices keep their existing `oda_blk_matCx2` wrapper names; f16
// matrices of any shape use scalar/row-qualified names.
block_mat_type_name :: proc(mat: ir.Matrix_Type) -> string {
    if mat.scalar == .F32 && mat.rows == 2 {
        return fmt.aprintf("oda_blk_mat%dx2", mat.columns, allocator = context.temp_allocator)
    }
    return fmt.aprintf(
        "oda_blk_mat_%s_%dx%d",
        scalar_kind_name_text(mat.scalar),
        mat.columns,
        mat.rows,
        allocator = context.temp_allocator,
    )
}

block_type_name :: proc(e: ^Emitter, ty: ir.Type_Handle) -> string {
    if int(ty) < len(e.m.types) {
        if mat, tight := type_is_tight_matrix(e.m, ty); tight {
            return block_mat_type_name(mat)
        }
    }
    return fmt.aprintf("oda_ublk_%d", u32(ty), allocator = context.temp_allocator)
}

emit_block_matrix_wrapper :: proc(sb: ^strings.Builder, mat: ir.Matrix_Type) {
    fmt.sbprintf(sb, "struct %s {{\n", block_mat_type_name(mat))
    stride := tight_matrix_column_stride(mat)
    col_size := u32(mat.rows) * scalar_kind_width(mat.scalar)
    for c in 0 ..< int(mat.columns) {
        fmt.sbprintf(sb, "    ")
        if !write_vector_type_name(sb, mat.scalar, mat.rows) {
            return
        }
        fmt.sbprintf(sb, " oda_c%d;\n", c)
        if stride > col_size {
            pad := stride - col_size
            offset: u32 = 0
            for offset < pad {
                fmt.sbprintf(sb, "    half oda_cpad_%d_%d;\n", c, offset)
                offset += 2
            }
        }
    }
    strings.write_string(sb, "};\n\n")
}

block_matrix_wrapper_key :: proc(mat: ir.Matrix_Type) -> u64 {
    return (u64(mat.scalar) << 32) | (u64(mat.columns) << 16) | u64(mat.rows)
}

ensure_block_matrix_wrapper :: proc(
    sb: ^strings.Builder,
    mat: ir.Matrix_Type,
    emitted_wrappers: ^map[u64]bool,
) {
    key := block_matrix_wrapper_key(mat)
    if emitted_wrappers[key] {
        return
    }
    emitted_wrappers[key] = true
    emit_block_matrix_wrapper(sb, mat)
}

emit_block_declarations :: proc(e: ^Emitter) {
    if len(e.block_required) == 0 {
        return
    }
    emitted_wrappers := make(map[u64]bool, 8, context.temp_allocator)
    state := make([]u8, len(e.m.types), context.temp_allocator)
    for i in 0 ..< len(e.m.types) {
        if e.failed {
            return
        }
        ty := ir.Type_Handle(i)
        if !e.block_required[ty] {
            continue
        }
        emit_block_decl_rec(e, ty, state, &emitted_wrappers)
    }
}

emit_block_decl_rec :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    state: []u8,
    emitted_wrappers: ^map[u64]bool,
) {
    sb := e.sb
    if int(ty) >= len(e.m.types) || state[int(ty)] == 2 {
        return
    }
    if !e.block_required[ty] {
        return
    }
    if state[int(ty)] == 1 {
        return
    }
    state[int(ty)] = 1
    #partial switch inner in ir.type_get(e.m, ty).inner {
    case ir.Array_Type:
        count, ok := array_count(e.m, ty)
        if !ok {
            return
        }
        // Emit the element block type first (if it is an aggregate/struct).
        if int(inner.base) < len(e.m.types) {
            if mat, tight := type_is_tight_matrix(e.m, inner.base); tight {
                ensure_block_matrix_wrapper(sb, mat, emitted_wrappers)
            } else if e.block_required[inner.base] {
                emit_block_decl_rec(e, inner.base, state, emitted_wrappers)
            }
        }
        fmt.sbprintf(
            sb,
            "typedef %s %s[%d];\n",
            block_type_name(e, inner.base),
            block_type_name(e, ty),
            count,
        )
    case ir.Struct_Type:
        for member in inner.members {
            if int(member.ty) >= len(e.m.types) {
                continue
            }
            if mat, tight := type_is_tight_matrix(e.m, member.ty); tight {
                ensure_block_matrix_wrapper(sb, mat, emitted_wrappers)
            } else if e.block_required[member.ty] {
                emit_block_decl_rec(e, member.ty, state, emitted_wrappers)
            }
        }
        fmt.sbprintf(sb, "struct %s {{\n", block_type_name(e, ty))
        cursor: u32 = 0
        for member, idx in inner.members {
            mi, ok := std140_type_info(e, member.ty, false, true, member.span)
            if !ok {
                return
            }
            aligned := round_up_glsl(cursor, mi.align)
            if member.offset > cursor {
                if !write_padding_fields(sb, cursor, member.offset) {
                    emit_unsupported(
                        e,
                        member.span,
                        "HLSL uniform block cannot represent padding before member '%s'",
                        member.name,
                    )
                    return
                }
            } else if member.offset != aligned && member.offset < cursor {
                emit_unsupported(
                    e,
                    member.span,
                    "HLSL uniform block cannot place member '%s' at offset %d",
                    member.name,
                    member.offset,
                )
                return
            }
            strings.write_string(sb, "    ")
            field := struct_field_name(e, ty, idx)
            if mat, tight := type_is_tight_matrix(e.m, member.ty); tight {
                fmt.sbprintf(sb, "%s %s;\n", block_mat_type_name(mat), field)
            } else if e.block_required[member.ty] || type_contains_tight_matrix(e, member.ty) {
                fmt.sbprintf(sb, "%s %s;\n", block_type_name(e, member.ty), field)
            } else {
                if !write_matrix_aware_decl(e, sb, member.ty, field) {
                    return
                }
                strings.write_string(sb, ";\n")
            }
            cursor = member.offset + mi.size
        }
        // Pad the block struct to the uniform structure size so offsets of
        // following members and array elements match WGSL layout.
        end := std140_struct_size(e, ty)
        if end > cursor && (end - cursor) % 2 == 0 {
            if !write_padding_fields(sb, cursor, end) {
                return
            }
        }
        strings.write_string(sb, "};\n\n")
    }
    state[int(ty)] = 2
}

std140_struct_size :: proc(e: ^Emitter, ty: ir.Type_Handle) -> u32 {
    if int(ty) >= len(e.m.types) {
        return 0
    }
    st, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type)
    if !is_struct {
        return 0
    }
    return round_up_glsl(st.size, 16)
}

block_ubo_for_pointer :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> (ubo_index: int, ok: bool) {
    if int(handle) >= len(e.m.expressions) {
        return 0, false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        if int(kind.global) < len(e.m.globals) {
            g := &e.m.globals[int(kind.global)]
            if g.address_space == .Uniform {
                if idx, found := e.ubo_by_global[kind.global]; found {
                    return idx, e.ubos[idx].uses_block_repr
                }
            }
        }
    case ir.Expr_Access:
        return block_ubo_for_pointer(e, kind.base)
    case ir.Expr_Access_Index:
        return block_ubo_for_pointer(e, kind.base)
    case ir.Expr_Load:
        return block_ubo_for_pointer(e, kind.pointer)
    }
    return 0, false
}

write_block_value_from_expr :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    ty: ir.Type_Handle,
    expr_text: string,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    if mat, tight := type_is_tight_matrix(e.m, ty); tight {
        if !write_matrix_type_name(sb, mat.columns, mat.rows, mat.scalar) {
            return false
        }
        strings.write_byte(sb, '(')
        for c in 0 ..< int(mat.columns) {
            if c > 0 {
                strings.write_string(sb, ", ")
            }
            fmt.sbprintf(sb, "%s.oda_c%d", expr_text, c)
        }
        strings.write_byte(sb, ')')
        return true
    }
    if e.block_required[ty] || type_contains_tight_matrix(e, ty) {
        fmt.sbprintf(sb, "oda_ublk_from_%d(%s)", u32(ty), expr_text)
        return true
    }
    strings.write_string(sb, expr_text)
    return true
}

emit_block_conversion_for_type :: proc(e: ^Emitter, ty: ir.Type_Handle, state: []u8) {
    if int(ty) >= len(e.m.types) || state[int(ty)] == 2 || !e.block_required[ty] {
        return
    }
    if state[int(ty)] == 1 {
        return
    }
    state[int(ty)] = 1
    sb := e.sb
    t := ir.type_get(e.m, ty)
    #partial switch inner in t.inner {
    case ir.Array_Type:
        if int(inner.base) < len(e.m.types) && e.block_required[inner.base] {
            emit_block_conversion_for_type(e, inner.base, state)
            if e.failed {
                return
            }
        }
        count, count_ok := array_count(e.m, ty)
        if !count_ok {
            return
        }
        if !write_return_type(e, sb, ty) {
            return
        }
        fmt.sbprintf(sb, " oda_ublk_from_%d(%s b) {{\n", u32(ty), block_type_name(e, ty))
        write_indent_n(sb, 1)
        if !write_type_decl(e, sb, ty, "r") {
            return
        }
        strings.write_string(sb, ";\n")
        for i in 0 ..< int(count) {
            write_indent_n(sb, 1)
            fmt.sbprintf(sb, "r[%d] = ", i)
            elem_expr := fmt.aprintf("b[%d]", i, allocator = context.temp_allocator)
            if !write_block_value_from_expr(e, sb, inner.base, elem_expr) {
                return
            }
            strings.write_string(sb, ";\n")
        }
        write_indent_n(sb, 1)
        strings.write_string(sb, "return r;\n}\n\n")
    case ir.Struct_Type:
        for member in inner.members {
            if int(member.ty) < len(e.m.types) && e.block_required[member.ty] {
                emit_block_conversion_for_type(e, member.ty, state)
                if e.failed {
                    return
                }
            }
        }
        if !write_return_type(e, sb, ty) {
            return
        }
        fmt.sbprintf(sb, " oda_ublk_from_%d(%s b) {{\n", u32(ty), block_type_name(e, ty))
        write_indent_n(sb, 1)
        if !write_type_decl(e, sb, ty, "r") {
            return
        }
        strings.write_string(sb, ";\n")
        for member, idx in inner.members {
            field := struct_field_name(e, ty, idx)
            write_indent_n(sb, 1)
            fmt.sbprintf(sb, "r.%s = ", field)
            block_expr := fmt.aprintf("b.%s", field, allocator = context.temp_allocator)
            if !write_block_value_from_expr(e, sb, member.ty, block_expr) {
                return
            }
            strings.write_string(sb, ";\n")
        }
        write_indent_n(sb, 1)
        strings.write_string(sb, "return r;\n}\n\n")
    }
    state[int(ty)] = 2
}

emit_block_helpers :: proc(e: ^Emitter) {
    if len(e.block_required) == 0 {
        return
    }
    state := make([]u8, len(e.m.types), context.temp_allocator)
    for i in 0 ..< len(e.m.types) {
        ty := ir.Type_Handle(i)
        if !e.block_required[ty] {
            continue
        }
        emit_block_conversion_for_type(e, ty, state)
        if e.failed {
            return
        }
    }
}

write_block_ubo_pointer_value :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        idx, ok := block_ubo_for_pointer(e, handle)
        if !ok {
            return false
        }
        ubo := e.ubos[idx]
        g := &e.m.globals[int(ubo.global)]
        if !e.block_required[g.ty] {
            return false
        }
        fmt.sbprintf(sb, "oda_ublk_from_%d(%s)", u32(g.ty), ubo.instance_name)
        return true
    case ir.Expr_Access:
        if !write_block_ubo_pointer_value(e, kind.base) {
            return false
        }
        if int(kind.base) >= len(e.m.expressions) {
            return false
        }
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir.type_get(e.m, base_expr.ty).inner.(ir.Pointer_Type)
        if !is_ptr {
            return false
        }
        #partial switch container in ir.type_get(e.m, ptr.base).inner {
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
        return false
    case ir.Expr_Access_Index:
        if !write_block_ubo_pointer_value(e, kind.base) {
            return false
        }
        if int(kind.base) >= len(e.m.expressions) {
            return false
        }
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir.type_get(e.m, base_expr.ty).inner.(ir.Pointer_Type)
        limit: u32
        restrict := false
        if is_ptr {
            limit = indexable_container_length(e, ptr.base)
            restrict = pointer_index_needs_restriction(e, kind.base, ptr.address_space)
        }
        strings.write_byte(sb, '[')
        write_restricted_index(e, kind.index, limit, restrict)
        strings.write_byte(sb, ']')
        return !e.failed
    case ir.Expr_Load:
        return write_block_ubo_pointer_value(e, kind.pointer)
    }
    return false
}

try_write_ubo_block_load :: proc(
    e: ^Emitter,
    pointer_handle: ir.Expr_Handle,
    result_ty: ir.Type_Handle,
) -> bool {
    if int(result_ty) < len(e.m.types) {
        if _, is_ptr := ir.type_get(e.m, result_ty).inner.(ir.Pointer_Type); is_ptr {
            return false
        }
    }
    if _, ok := block_ubo_for_pointer(e, pointer_handle); !ok {
        return false
    }
    return write_block_ubo_pointer_value(e, pointer_handle)
}
