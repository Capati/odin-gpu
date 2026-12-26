package shader
import "core:fmt"
import "core:strings"

/*
Uniform-buffer block representation for the HLSL backend.

WGSL uniform buffers and HLSL `cbuffer` blocks disagree on two layouts: the
WGSL columns of an f32 `matCx2` are 8-byte aligned while HLSL pads every
`row_major` row to 16 bytes, and native 16-bit `cbuffer` packing aligns `half`
vectors differently from WGSL. When such a matrix appears inside a nested
struct or an array, the block cannot be expressed with a plain HLSL matrix
field, so this file builds a parallel "block type" (`oda_ublk_<type>`) made of
explicit column vectors and padding fields, plus `oda_ublk_from_<type>`
helpers that rebuild the regular HLSL value type when the block is read.
Like Naga, the generated shader only ever sees the regular value type.

The rest of the backend uses `hlsl_ubo_needs_block_repr` and
`hlsl_mark_block_type_required` to decide what a uniform buffer needs,
`hlsl_emit_block_declarations` to declare the block structs and wrappers,
`hlsl_emit_block_helpers` for the conversions and
`hlsl_write_block_ubo_pointer_value` to read through a block instance.
*/

/*
Reports whether a type needs the decomposed block representation because it
contains a matrix that HLSL `cbuffer` packing cannot reproduce.

Inputs:

- `e`: emitter holding the module being generated.
- `ty`: type handle to inspect; arrays, structs and pointers are searched
  recursively.

Returns:

- True when the type is, or transitively contains, an f32 `matCx2` matrix.

Note:

- F16 matrices need decomposition as well but are detected through
  `hlsl_type_contains_f16` and `hlsl_type_is_f16_struct_aggregate`, because
  every f16 matrix shape is affected rather than only `matCx2`.
*/
hlsl_type_contains_tight_matrix :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    #partial switch inner in ir_type_get(e.m, ty).inner {
    // Only f32 matCx2 is detected here; f16 shapes are covered by the
    // aggregate predicate below.
    case Ir_Matrix_Type:
        return inner.rows == 2 && inner.scalar == .F32
    case Ir_Array_Type:
        return hlsl_type_contains_tight_matrix(e, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_tight_matrix(e, member.ty) {
                return true
            }
        }
    case Ir_Pointer_Type:
        return hlsl_type_contains_tight_matrix(e, inner.base)
    }
    return false
}

/*
A struct containing f16 needs a dedicated padded block type when it is
nested inside a uniform block or array: HLSL's native 16-bit cbuffer
alignment for half2/half3 differs from WGSL's required alignment and member
offsets. Arrays of such structs inherit the need.
*/
hlsl_type_is_f16_struct_aggregate :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    #partial switch inner in ir_type_get(e.m, ty).inner {
    // Only aggregates are rewritten; bare f16 scalars and vectors keep their
    // natural HLSL type.
    case Ir_Struct_Type:
        return hlsl_type_contains_f16(e.m, ty)
    case Ir_Array_Type:
        return hlsl_type_is_f16_struct_aggregate(e, inner.base)
    }
    return false
}

/*
Reports whether a uniform buffer with this root type must be emitted through
the decomposed block representation instead of plain `cbuffer` fields.

Inputs:

- `e`: emitter holding the module being generated.
- `ty`: type of the uniform global, typically a struct or an array.

Returns:

- True when the block contains a tight matrix or an aggregate holding f16
  values in a position that needs padding.

Note:

- A direct tight-matrix member of the root struct is skipped here. Those
  members are padded inline by `hlsl_write_uniform_block_contents`, so they do
  not force a block type on their own.
*/
hlsl_ubo_needs_block_repr :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Array_Type:
        return hlsl_type_contains_tight_matrix(e, ty) || hlsl_type_is_f16_struct_aggregate(e, ty)
    case Ir_Struct_Type:
        for member in inner.members {
            // A matrix stored directly at this offset is handled inline, so
            // it does not need a block type of its own.
            if _, tight := hlsl_type_is_tight_matrix(e.m, member.ty); tight {
                continue
            }
            if hlsl_type_contains_tight_matrix(e, member.ty) ||
               hlsl_type_is_f16_struct_aggregate(e, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Marks a type, and every block-relevant type it contains, as needing an
`oda_ublk_*` declaration and conversion helper.

Inputs:

- `e`: emitter holding the module being generated.
- `ty`: root type of a uniform buffer that uses the block representation.
*/
hlsl_mark_block_type_required :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) {
    if int(ty) >= len(e.m.types) {
        return
    }
    if _, tight := hlsl_type_is_tight_matrix(e.m, ty); tight {
        return
    }
    if !hlsl_type_contains_tight_matrix(e, ty) && !hlsl_type_is_f16_struct_aggregate(e, ty) {
        return
    }
    if e.block_required[ty] {
        return
    }
    e.block_required[ty] = true
    // The nested block types are marked as well, so the declaration walk can
    // emit them before the block type that embeds them.
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Array_Type:
        hlsl_mark_block_type_required(e, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if _, tight := hlsl_type_is_tight_matrix(e.m, member.ty); tight {
                continue
            }
            if hlsl_type_contains_tight_matrix(e, member.ty) ||
               hlsl_type_is_f16_struct_aggregate(e, member.ty) {
                hlsl_mark_block_type_required(e, member.ty)
            }
        }
    }
}

/*
Returns the shared wrapper struct name for one tight-matrix shape.

Inputs:

- `mat`: matrix type being decomposed.

Returns:

- `oda_blk_mat<columns>x2` for f32 `matCx2`, keeping the established wrapper
  names, and a name qualified by scalar kind and both dimensions for every f16
  matrix shape.
*/
hlsl_block_mat_type_name :: proc(mat: Ir_Matrix_Type) -> string {
    if mat.scalar == .F32 && mat.rows == 2 {
        return fmt.aprintf("oda_blk_mat%dx2", mat.columns, allocator = context.temp_allocator)
    }
    // Other shapes, and every f16 matrix, are keyed by scalar and shape.
    return fmt.aprintf(
        "oda_blk_mat_%s_%dx%d",
        hlsl_scalar_kind_name_text(mat.scalar),
        mat.columns,
        mat.rows,
        allocator = context.temp_allocator,
    )
}

/*
Returns the block-representation type name for a uniform type.

Inputs:

- `e`: emitter holding the module being generated.
- `ty`: type handle being described.

Returns:

- The shared `oda_blk_mat*` wrapper name when `ty` is a tight matrix, otherwise
  the per-type `oda_ublk_<handle>` name.
*/
hlsl_block_type_name :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) -> string {
    if int(ty) < len(e.m.types) {
        if mat, tight := hlsl_type_is_tight_matrix(e.m, ty); tight {
            return hlsl_block_mat_type_name(mat)
        }
    }
    // Every other type gets a block struct of its own.
    return fmt.aprintf("oda_ublk_%d", u32(ty), allocator = context.temp_allocator)
}

/*
Emits the shared struct that backs one tight-matrix shape inside a block.

Inputs:

- `sb`: builder receiving the declaration.
- `mat`: matrix type whose columns are decomposed.

Note:

- Each column becomes one vector field followed by padding up to the WGSL
  column stride, so f32 `matCx2` columns land 8 bytes apart and f16 columns land
  at 4- or 8-byte strides.
*/
hlsl_emit_block_matrix_wrapper :: proc(sb: ^strings.Builder, mat: Ir_Matrix_Type) {
    fmt.sbprintf(sb, "struct %s {{\n", hlsl_block_mat_type_name(mat))
    stride := hlsl_tight_matrix_column_stride(mat)
    col_size := u32(mat.rows) * hlsl_scalar_kind_width(mat.scalar)
    // One vector field per column, followed by the padding needed to reach
    // the WGSL column stride.
    for c in 0 ..< int(mat.columns) {
        fmt.sbprintf(sb, "    ")
        if !hlsl_write_vector_type_name(sb, mat.scalar, mat.rows) {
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

/*
Builds the map key that identifies a tight-matrix wrapper shape.

Inputs:

- `mat`: matrix type to identify.

Returns:

- A packed key combining the scalar kind, the column count and the row count.
*/
hlsl_block_matrix_wrapper_key :: proc(mat: Ir_Matrix_Type) -> u64 {
    // The shape alone identifies the wrapper, so equal shapes share one.
    return (u64(mat.scalar) << 32) | (u64(mat.columns) << 16) | u64(mat.rows)
}

/*
Emits a tight-matrix wrapper at most once per distinct shape.

Inputs:

- `sb`: builder receiving the declaration.
- `mat`: matrix type whose wrapper is required.
- `emitted_wrappers`: set keyed by `hlsl_block_matrix_wrapper_key` holding the
  shapes already written.

Note:

- HLSL declarations are module scoped, so every block type that embeds the
  same matrix shape shares a single wrapper struct.
*/
hlsl_ensure_block_matrix_wrapper :: proc(
    sb: ^strings.Builder,
    mat: Ir_Matrix_Type,
    emitted_wrappers: ^map[u64]bool,
) {
    key := hlsl_block_matrix_wrapper_key(mat)
    // Skip shapes that already have a wrapper in this shader.
    if emitted_wrappers[key] {
        return
    }
    emitted_wrappers[key] = true
    hlsl_emit_block_matrix_wrapper(sb, mat)
}

/*
Emits every block type, matrix wrapper and array typedef required by the
uniform buffers of the current entry point.

Inputs:

- `e`: emitter holding the module being generated; the needed types are
  recorded in `e.block_required`. Failed emission stops the walk.
*/
hlsl_emit_block_declarations :: proc(e: ^Hlsl_Emitter) {
    if len(e.block_required) == 0 {
        return
    }
    // Wrappers are shared between block types, so they are tracked once for
    // the whole walk while `state` only guards the recursion.
    emitted_wrappers := make(map[u64]bool, 8, context.temp_allocator)
    state := make([]u8, len(e.m.types), context.temp_allocator)
    for i in 0 ..< len(e.m.types) {
        if e.failed {
            return
        }
        ty := Ir_Type_Handle(i)
        if !e.block_required[ty] {
            continue
        }
        hlsl_emit_block_decl_rec(e, ty, state, &emitted_wrappers)
    }
}

/*
Emits the block declaration of one type after its dependencies.

Inputs:

- `e`: emitter holding the module being generated.
- `ty`: type to declare; types not marked in `e.block_required` are skipped.
- `state`: per-type recursion state (0 unvisited, 1 in progress, 2 done).
- `emitted_wrappers`: shared set of matrix wrappers already emitted.

Note:

- Structs are padded to the WGSL structure size so array elements and
  following members keep the offsets the generated shader expects.
*/
hlsl_emit_block_decl_rec :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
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
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Array_Type:
        count, ok := hlsl_array_count(e.m, ty)
        if !ok {
            return
        }
        // Emit the element block type first (if it is an aggregate/struct).
        if int(inner.base) < len(e.m.types) {
            if mat, tight := hlsl_type_is_tight_matrix(e.m, inner.base); tight {
                hlsl_ensure_block_matrix_wrapper(sb, mat, emitted_wrappers)
            } else if e.block_required[inner.base] {
                hlsl_emit_block_decl_rec(e, inner.base, state, emitted_wrappers)
            }
        }
        fmt.sbprintf(
            sb,
            "typedef %s %s[%d];\n",
            hlsl_block_type_name(e, inner.base),
            hlsl_block_type_name(e, ty),
            count,
        )
    case Ir_Struct_Type:
        for member in inner.members {
            if int(member.ty) >= len(e.m.types) {
                continue
            }
            if mat, tight := hlsl_type_is_tight_matrix(e.m, member.ty); tight {
                hlsl_ensure_block_matrix_wrapper(sb, mat, emitted_wrappers)
            } else if e.block_required[member.ty] {
                hlsl_emit_block_decl_rec(e, member.ty, state, emitted_wrappers)
            }
        }
        fmt.sbprintf(sb, "struct %s {{\n", hlsl_block_type_name(e, ty))
        cursor: u32 = 0
        for member, idx in inner.members {
            mi, ok := hlsl_std140_type_info(e, member.ty, false, true, member.span)
            if !ok {
                return
            }
            // Place the field exactly at the WGSL member offset, padding the
            // gap when HLSL would align it earlier.
            aligned := hlsl_round_up_glsl(cursor, mi.align)
            if member.offset > cursor {
                if !hlsl_write_padding_fields(sb, cursor, member.offset) {
                    hlsl_emit_unsupported(
                        e,
                        member.span,
                        "HLSL uniform block cannot represent padding before member '%s'",
                        member.name,
                    )
                    return
                }
            } else if member.offset != aligned && member.offset < cursor {
                hlsl_emit_unsupported(
                    e,
                    member.span,
                    "HLSL uniform block cannot place member '%s' at offset %d",
                    member.name,
                    member.offset,
                )
                return
            }
            strings.write_string(sb, "    ")
            field := hlsl_struct_field_name(e, ty, idx)
            if mat, tight := hlsl_type_is_tight_matrix(e.m, member.ty); tight {
                fmt.sbprintf(sb, "%s %s;\n", hlsl_block_mat_type_name(mat), field)
            } else if e.block_required[member.ty] || hlsl_type_contains_tight_matrix(e, member.ty) {
                fmt.sbprintf(sb, "%s %s;\n", hlsl_block_type_name(e, member.ty), field)
            } else {
                if !hlsl_write_matrix_aware_decl(e, sb, member.ty, field) {
                    return
                }
                strings.write_string(sb, ";\n")
            }
            cursor = member.offset + mi.size
        }
        // Pad the block struct to the uniform structure size so offsets of
        // following members and array elements match WGSL layout.
        end := hlsl_std140_struct_size(e, ty)
        if end > cursor && (end - cursor) % 2 == 0 {
            if !hlsl_write_padding_fields(sb, cursor, end) {
                return
            }
        }
        strings.write_string(sb, "};\n\n")
    }
    state[int(ty)] = 2
}

/*
Returns the size of a struct as it must appear inside a uniform block.

Inputs:

- `e`: emitter holding the module being generated.
- `ty`: type handle expected to resolve to a struct.

Returns:

- The WGSL structure size rounded up to the 16-byte std140 granularity, or 0
  when `ty` is not a struct.
*/
hlsl_std140_struct_size :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) -> u32 {
    if int(ty) >= len(e.m.types) {
        return 0
    }
    st, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type)
    if !is_struct {
        return 0
    }
    // Round up to the std140 array-element granularity.
    return hlsl_round_up_glsl(st.size, 16)
}

/*
Resolves the uniform buffer a pointer expression roots in, when that buffer
uses the block representation.

Inputs:

- `e`: emitter holding the module being generated.
- `handle`: pointer or access expression to resolve.

Returns:

- The index into `e.ubos` and whether that buffer is emitted through a block
  type. Expressions that do not root in a uniform buffer report false.
*/
hlsl_block_ubo_for_pointer :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
) -> (
    ubo_index: int,
    ok: bool,
) {
    if int(handle) >= len(e.m.expressions) {
        return 0, false
    }
    expr := &e.m.expressions[int(handle)]
    // Member, element and load chains keep the same uniform root.
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        if int(kind.global) < len(e.m.globals) {
            g := &e.m.globals[int(kind.global)]
            if g.address_space == .Uniform {
                if idx, found := e.ubo_by_global[kind.global]; found {
                    return idx, e.ubos[idx].uses_block_repr
                }
            }
        }
    case Ir_Expr_Access:
        return hlsl_block_ubo_for_pointer(e, kind.base)
    case Ir_Expr_Access_Index:
        return hlsl_block_ubo_for_pointer(e, kind.base)
    case Ir_Expr_Load:
        return hlsl_block_ubo_for_pointer(e, kind.pointer)
    }
    return 0, false
}

/*
Writes the expression that converts a block-representation value back into
its regular HLSL value type.

Inputs:

- `e`: emitter holding the module being generated.
- `sb`: builder receiving the expression.
- `ty`: value type to produce.
- `expr_text`: block-representation operand, already formatted.

Returns:

- False when `ty` is out of range or a matrix constructor cannot be named.
*/
hlsl_write_block_value_from_expr :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
    expr_text: string,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    // A tight matrix rebuilds the transposed HLSL matrix from the block
    // columns; any other aggregate calls its own conversion helper.
    if mat, tight := hlsl_type_is_tight_matrix(e.m, ty); tight {
        if !hlsl_write_matrix_type_name(sb, mat.columns, mat.rows, mat.scalar) {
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
    if e.block_required[ty] || hlsl_type_contains_tight_matrix(e, ty) {
        fmt.sbprintf(sb, "oda_ublk_from_%d(%s)", u32(ty), expr_text)
        return true
    }
    strings.write_string(sb, expr_text)
    return true
}

/*
Emits the `oda_ublk_from_<type>` helper that turns a block-representation
value into the regular HLSL value used by shader code.

Inputs:

- `e`: emitter holding the module being generated.
- `ty`: aggregate type to convert; arrays and structs are supported.
- `state`: per-type recursion state (0 unvisited, 1 in progress, 2 done).

Note:

- Element and member helpers are emitted first so the generated helper
  only calls functions that are already declared.
*/
hlsl_emit_block_conversion_for_type :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle, state: []u8) {
    if int(ty) >= len(e.m.types) || state[int(ty)] == 2 || !e.block_required[ty] {
        return
    }
    if state[int(ty)] == 1 {
        return
    }
    state[int(ty)] = 1
    sb := e.sb
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    case Ir_Array_Type:
        if int(inner.base) < len(e.m.types) && e.block_required[inner.base] {
            hlsl_emit_block_conversion_for_type(e, inner.base, state)
            if e.failed {
                return
            }
        }
        count, count_ok := hlsl_array_count(e.m, ty)
        if !count_ok {
            return
        }
        if !hlsl_write_return_type(e, sb, ty) {
            return
        }
        fmt.sbprintf(sb, " oda_ublk_from_%d(%s b) {{\n", u32(ty), hlsl_block_type_name(e, ty))
        hlsl_write_indent_n(sb, 1)
        if !hlsl_write_type_decl(e, sb, ty, "r") {
            return
        }
        strings.write_string(sb, ";\n")
        // Fill the result array element by element.
        for i in 0 ..< int(count) {
            hlsl_write_indent_n(sb, 1)
            fmt.sbprintf(sb, "r[%d] = ", i)
            elem_expr := fmt.aprintf("b[%d]", i, allocator = context.temp_allocator)
            if !hlsl_write_block_value_from_expr(e, sb, inner.base, elem_expr) {
                return
            }
            strings.write_string(sb, ";\n")
        }
        hlsl_write_indent_n(sb, 1)
        strings.write_string(sb, "return r;\n}\n\n")
    case Ir_Struct_Type:
        for member in inner.members {
            if int(member.ty) < len(e.m.types) && e.block_required[member.ty] {
                hlsl_emit_block_conversion_for_type(e, member.ty, state)
                if e.failed {
                    return
                }
            }
        }
        if !hlsl_write_return_type(e, sb, ty) {
            return
        }
        fmt.sbprintf(sb, " oda_ublk_from_%d(%s b) {{\n", u32(ty), hlsl_block_type_name(e, ty))
        hlsl_write_indent_n(sb, 1)
        if !hlsl_write_type_decl(e, sb, ty, "r") {
            return
        }
        strings.write_string(sb, ";\n")
        // Fill the result struct member by member.
        for member, idx in inner.members {
            field := hlsl_struct_field_name(e, ty, idx)
            hlsl_write_indent_n(sb, 1)
            fmt.sbprintf(sb, "r.%s = ", field)
            block_expr := fmt.aprintf("b.%s", field, allocator = context.temp_allocator)
            if !hlsl_write_block_value_from_expr(e, sb, member.ty, block_expr) {
                return
            }
            strings.write_string(sb, ";\n")
        }
        hlsl_write_indent_n(sb, 1)
        strings.write_string(sb, "return r;\n}\n\n")
    }
    state[int(ty)] = 2
}

/*
Emits the conversion helpers for every type that uses the block
representation.

Inputs:

- `e`: emitter holding the module being generated.

Note:

- Helpers are emitted in type handle order, which keeps nested helpers
  ahead of the aggregates that call them.
*/
hlsl_emit_block_helpers :: proc(e: ^Hlsl_Emitter) {
    if len(e.block_required) == 0 {
        return
    }
    state := make([]u8, len(e.m.types), context.temp_allocator)
    // Handle order keeps nested helpers ahead of the aggregates using them.
    for i in 0 ..< len(e.m.types) {
        ty := Ir_Type_Handle(i)
        if !e.block_required[ty] {
            continue
        }
        hlsl_emit_block_conversion_for_type(e, ty, state)
        if e.failed {
            return
        }
    }
}

/*
Writes an access path into a block-representation uniform buffer, converting
the buffer instance with its `oda_ublk_from_<type>` helper.

Inputs:

- `e`: emitter holding the module being generated.
- `handle`: pointer, member access, index or load expression rooted in a
  block-representation uniform buffer.

Returns:

- False when the expression does not root in such a buffer or the access path
  cannot be rebuilt.
*/
hlsl_write_block_ubo_pointer_value :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    // The block instance is converted once at the root; the remaining access
    // steps are applied to the converted value.
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        idx, ok := hlsl_block_ubo_for_pointer(e, handle)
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
    case Ir_Expr_Access:
        if !hlsl_write_block_ubo_pointer_value(e, kind.base) {
            return false
        }
        if int(kind.base) >= len(e.m.expressions) {
            return false
        }
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir_type_get(e.m, base_expr.ty).inner.(Ir_Pointer_Type)
        if !is_ptr {
            return false
        }
        #partial switch container in ir_type_get(e.m, ptr.base).inner {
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
        return false
    case Ir_Expr_Access_Index:
        // The base is converted first, then indexed into the value.
        if !hlsl_write_block_ubo_pointer_value(e, kind.base) {
            return false
        }
        if int(kind.base) >= len(e.m.expressions) {
            return false
        }
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir_type_get(e.m, base_expr.ty).inner.(Ir_Pointer_Type)
        limit: u32
        restrict := false
        if is_ptr {
            limit = hlsl_indexable_container_length(e, ptr.base)
            restrict = hlsl_pointer_index_needs_restriction(e, kind.base, ptr.address_space)
        }
        // The index is clamped to the container length only when the binding
        // metadata asks for restricted indexing.
        strings.write_byte(sb, '[')
        hlsl_write_restricted_index(e, kind.index, limit, restrict)
        strings.write_byte(sb, ']')
        return !e.failed
    case Ir_Expr_Load:
        return hlsl_write_block_ubo_pointer_value(e, kind.pointer)
    }
    return false
}

/*
Writes a load from a block-representation uniform buffer, when the pointer
roots in one.

Inputs:

- `e`: emitter holding the module being generated.
- `pointer_handle`: pointer expression being loaded.
- `result_ty`: type of the loaded value.

Returns:

- True when the load was written. False when the pointer is not rooted in a
  block-representation uniform buffer, or when the result is itself a pointer,
  so the caller can fall back to the regular load path.
*/
hlsl_try_write_ubo_block_load :: proc(
    e: ^Hlsl_Emitter,
    pointer_handle: Ir_Expr_Handle,
    result_ty: Ir_Type_Handle,
) -> bool {
    if int(result_ty) < len(e.m.types) {
        if _, is_ptr := ir_type_get(e.m, result_ty).inner.(Ir_Pointer_Type); is_ptr {
            return false
        }
    }
    // Only buffers emitted through a block type take this path.
    if _, ok := hlsl_block_ubo_for_pointer(e, pointer_handle); !ok {
        return false
    }
    return hlsl_write_block_ubo_pointer_value(e, pointer_handle)
}
