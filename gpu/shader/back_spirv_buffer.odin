package shader

/*
Byte-addressed buffer views on top of the canonical SPIR-V buffer pointers.

A WGSL `buffer<T>` is a SPIR-V pointer to a runtime-sized array of 32-bit
words, and a buffer view is that pointer plus a byte offset, an offset inside
the view and an optional size. Because SPIR-V has no pointer casts, every view
load and store is lowered to word accesses on the root pointer in this file,
using the WGSL memory layout rules (`spirv_buffer_type_size_align`) to place
fields, array elements, matrix columns and vector components.
*/

/*
Rounds a byte count up to an alignment.

Inputs:

- `value`: Byte count to round.
- `align`: Alignment, a power of two. Values of one or less leave `value` alone.

Returns:

- `rounded`: Smallest multiple of `align` that is at least `value`.
*/
@(private = "file")
spirv_buffer_round_up :: proc(value, align: u32) -> u32 {
    // Alignments are powers of two, so the round-up is a mask.
    if align <= 1 {
        return value
    }
    return (value + align - 1) & ~(align - 1)
}

/*
Computes the WGSL memory size and alignment of a type.

The layout rules are the ones shared by uniform and storage address spaces:
vectors align to their component count (two-element vectors to two elements),
matrix columns align like their column vector, arrays stride by their element
size rounded to the element alignment, and structs use the size and alignment
recorded by type lowering.

Inputs:

- `b`: Module being generated.
- `handle`: IR type to measure.

Returns:

- `size`: Size in bytes; zero for a runtime-sized array.
- `align`: Required alignment in bytes.

Note:

- An out-of-range handle yields a zero size and alignment one so callers can
  keep going without dividing by zero.
*/
spirv_buffer_type_size_align :: proc(
    b: ^Spirv_Module,
    handle: Ir_Type_Handle,
) -> (size, align: u32) {
    // Measure the type following the WGSL uniform/storage layout rules;
    // structs already carry the size and alignment computed by type lowering.
    if int(handle) >= len(b.m.types) {
        return 0, 1
    }
    #partial switch inner in ir_type_get(b.m, handle).inner {
    case Ir_Scalar_Type:
        s := ir_scalar_kind_size(inner.kind)
        return s, s
    case Ir_Vector_Type:
        elem := ir_scalar_kind_size(inner.scalar)
        factor: u32 = inner.size == 2 ? 2 : 4
        return u32(inner.size) * elem, factor * elem
    case Ir_Matrix_Type:
        stride := spirv_matrix_column_stride(inner)
        elem := ir_scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        return u32(inner.columns) * stride, col_align
    case Ir_Array_Type:
        base_size, base_align := spirv_buffer_type_size_align(b, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = spirv_buffer_round_up(base_size, base_align)
        }
        count: u32 = 0
        if c, is_const := inner.size.(Ir_Array_Const); is_const {
            count = c.count
        }
        return count * stride, base_align
    case Ir_Struct_Type:
        return inner.size, inner.alignment
    case Ir_Pointer_Type:
        return 8, 8
    }
    return 0, 1
}

/*
Reports whether a type has a size known at compile time.

Inputs:

- `b`: Module being generated.
- `handle`: IR type to inspect.

Returns:

- `fixed`: `true` when the type is host-shareable scalars, vectors or matrices
  or an aggregate of fixed-size types; `false` for runtime-sized or
  override-sized arrays, pointers and unknown types.

Note:

- Only fixed-footprint values can be loaded or stored through a view, because
  each load builds an `OpCompositeConstruct` of the whole value.
*/
@(private = "file")
spirv_buffer_type_fixed_footprint :: proc(b: ^Spirv_Module, handle: Ir_Type_Handle) -> bool {
    // Aggregates are only fixed when every part is; runtime-sized and
    // override-sized arrays depend on runtime values.
    if int(handle) >= len(b.m.types) {
        return false
    }
    #partial switch inner in ir_type_get(b.m, handle).inner {
    case Ir_Scalar_Type, Ir_Vector_Type, Ir_Matrix_Type:
        return true
    case Ir_Array_Type:
        if _, is_const := inner.size.(Ir_Array_Const); !is_const {
            return false
        }
        return spirv_buffer_type_fixed_footprint(b, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if !spirv_buffer_type_fixed_footprint(b, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Adds two byte offsets, treating zero as the static offset zero.

Inputs:

- `ctx`: Function being generated.
- `a`: First byte offset id, or 0 for a known zero offset.
- `b_id`: Second byte offset id, or 0 for a known zero offset.

Returns:

- `sum`: Id of the summed offset, or the other operand when one is zero.
*/
@(private = "file")
spirv_buffer_u32_add :: proc(ctx: ^Spirv_Func_Ctx, a, b_id: u32) -> u32 {
    // Zero stands for the statically known zero offset, so no add is needed.
    if a == 0 {
        return b_id
    }
    if b_id == 0 {
        return a
    }
    nd := ctx.b
    u32_ty := spirv_scalar_type_id(nd, .U32)
    out := spirv_new_id(nd)
    spirv_fctx_emit_typed(ctx, Op_IAdd, u32_ty, out, a, b_id)
    return out
}

/*
Adds a constant byte delta to a byte offset.

Inputs:

- `ctx`: Function being generated.
- `offset`: Byte offset id, or 0 for a known zero offset.
- `delta`: Constant byte delta to add.

Returns:

- `sum`: Offset id with `delta` folded in.
*/
@(private = "file")
spirv_buffer_u32_add_const :: proc(ctx: ^Spirv_Func_Ctx, offset: u32, delta: u32) -> u32 {
    // A zero delta leaves the offset id untouched.
    if delta == 0 {
        return offset
    }
    return spirv_buffer_u32_add(ctx, offset, spirv_u32_constant(ctx.b, delta))
}

/*
Scales a byte count by a constant factor.

Inputs:

- `ctx`: Function being generated.
- `value`: Value id to scale.
- `factor`: Constant factor.

Returns:

- `product`: `value * factor`, which is `value` itself when `factor` is one.
*/
@(private = "file")
spirv_buffer_u32_mul_const :: proc(ctx: ^Spirv_Func_Ctx, value: u32, factor: u32) -> u32 {
    // Scaling by one is the identity and needs no instruction.
    if factor == 1 {
        return value
    }
    nd := ctx.b
    out := spirv_new_id(nd)
    spirv_fctx_emit_typed(
        ctx,
        Op_IMul,
        spirv_scalar_type_id(nd, .U32),
        out,
        value,
        spirv_u32_constant(nd, factor),
    )
    return out
}

/*
Builds a 64-bit unsigned constant.

Inputs:

- `b`: Module being generated.
- `value`: Constant value.

Returns:

- `id`: Id of the `u64` constant, shared through the scalar constant cache.
*/
@(private = "file")
spirv_buffer_u64_const :: proc(b: ^Spirv_Module, value: u64) -> u32 {
    // 64-bit kinds share the scalar constant cache with every other width.
    return spirv_scalar_constant_kind(b, .U64, Ir_Scalar_Value(value))
}

/*
Loads one 32-bit word from the root buffer.

The byte offset is turned into a word index (`offset >> 2`) and the word is
accessed through an `OpAccessChain` on the root pointer: one index for a struct
root, whose member 0 is the word array, and one index for a runtime-array root.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata naming the root pointer and its storage class.
- `byte_offset`: Byte offset from the start of the root buffer.
- `span`: Source span for diagnostics.

Returns:

- `word`: Id of the loaded word, or zero when the root pointer is missing.
*/
@(private = "file")
spirv_buffer_load_word :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    byte_offset: u32,
    span: Diag_Span,
) -> u32 {
    // Word index from the byte offset, then an access chain on the root pointer.
    // A struct root reaches the word array through member 0.
    // A runtime-array root is indexed directly.
    b := ctx.b
    if info.buffer_root_ptr == 0 {
        spirv_report_error(b, span, "buffer view has no root buffer pointer")
        return spirv_u32_constant(b, 0)
    }
    u32_ty := spirv_scalar_type_id(b, .U32)
    word_index := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_ShiftRightLogical,
        u32_ty,
        word_index,
        byte_offset,
        spirv_u32_constant(b, 2),
    )
    ptr_ty := spirv_pointer_type(b, u32_ty, info.buffer_root_class)
    word_ptr := spirv_new_id(b)
    if info.buffer_root_is_struct {
        spirv_fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty,
            word_ptr,
            info.buffer_root_ptr,
            spirv_u32_constant(b, 0),
            word_index,
        )
    } else {
        spirv_fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty,
            word_ptr,
            info.buffer_root_ptr,
            word_index,
        )
    }
    out := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, u32_ty, out, word_ptr)
    return out
}

/*
Stores one 32-bit word into the root buffer.

Uses the same word index and access chain shape as `spirv_buffer_load_word`.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata naming the root pointer and its storage class.
- `byte_offset`: Byte offset from the start of the root buffer.
- `value`: Id of the word to store.
- `span`: Source span for diagnostics.

Returns:

- `ok`: `false` when the root pointer is missing, after reporting an error.
*/
@(private = "file")
spirv_buffer_store_word :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    byte_offset, value: u32,
    span: Diag_Span,
) -> bool {
    // Same addressing as `spirv_buffer_load_word`, then a plain store.
    // A struct root reaches the word array through member 0.
    // A runtime-array root is indexed directly.
    b := ctx.b
    if info.buffer_root_ptr == 0 {
        spirv_report_error(b, span, "buffer view has no root buffer pointer")
        return false
    }
    u32_ty := spirv_scalar_type_id(b, .U32)
    word_index := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_ShiftRightLogical,
        u32_ty,
        word_index,
        byte_offset,
        spirv_u32_constant(b, 2),
    )
    ptr_ty := spirv_pointer_type(b, u32_ty, info.buffer_root_class)
    word_ptr := spirv_new_id(b)
    if info.buffer_root_is_struct {
        spirv_fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty,
            word_ptr,
            info.buffer_root_ptr,
            spirv_u32_constant(b, 0),
            word_index,
        )
    } else {
        spirv_fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty,
            word_ptr,
            info.buffer_root_ptr,
            word_index,
        )
    }
    spirv_fctx_emit(ctx, Op_Store, word_ptr, value)
    return true
}

/*
Loads one scalar of any supported kind from raw buffer bytes.

`u32` is a plain word, `i32`/`f32` are the same word bit-cast to their type,
`f16` is extracted from the half-word selected by the offset, and the 64-bit
kinds are assembled from the low and high words.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata for the root buffer.
- `byte_offset`: Byte offset of the scalar.
- `kind`: Scalar kind to load.
- `span`: Source span for diagnostics.

Returns:

- `value`: Id of the loaded scalar, or zero for unsupported kinds.

Note:

- `bool` is not host-shareable and falls into the unsupported path.
*/
@(private = "file")
spirv_buffer_load_scalar :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    byte_offset: u32,
    kind: Ir_Scalar_Kind,
    span: Diag_Span,
) -> u32 {
    // Load the raw bits for the kind: word-sized kinds are bit-cast, f16 is
    // shifted out of its half-word, and 64-bit kinds are built from two words.
    // 64-bit kinds: low word first, then the high word shifted into place.
    b := ctx.b
    u32_ty := spirv_scalar_type_id(b, .U32)
    #partial switch kind {
    case .U32:
        return spirv_buffer_load_word(ctx, info, byte_offset, span)
    case .I32, .F32:
        raw := spirv_buffer_load_word(ctx, info, byte_offset, span)
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Bitcast, spirv_scalar_type_id(b, kind), out, raw)
        return out
    case .F16:
        word := spirv_buffer_load_word(ctx, info, byte_offset, span)
        rem := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_BitwiseAnd,
            u32_ty,
            rem,
            byte_offset,
            spirv_u32_constant(b, 3),
        )
        shift := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_ShiftLeftLogical,
            u32_ty,
            shift,
            rem,
            spirv_u32_constant(b, 3),
        )
        shifted := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_ShiftRightLogical, u32_ty, shifted, word, shift)
        masked := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_BitwiseAnd,
            u32_ty,
            masked,
            shifted,
            spirv_u32_constant(b, 0xFFFF),
        )
        u16v := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_UConvert, spirv_u16_type_id(b), u16v, masked)
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Bitcast, spirv_scalar_type_id(b, .F16), out, u16v)
        return out
    case .I64, .U64, .F64:
        lo := spirv_buffer_load_word(ctx, info, byte_offset, span)
        hi_off := spirv_buffer_u32_add_const(ctx, byte_offset, 4)
        hi := spirv_buffer_load_word(ctx, info, hi_off, span)
        u64_ty := spirv_scalar_type_id(b, .U64)
        lo64 := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_UConvert, u64_ty, lo64, lo)
        hi64 := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_UConvert, u64_ty, hi64, hi)
        shifted := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_ShiftLeftLogical,
            u64_ty,
            shifted,
            hi64,
            spirv_buffer_u64_const(b, 32),
        )
        bits := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_BitwiseOr, u64_ty, bits, lo64, shifted)
        if kind == .U64 {
            return bits
        }
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Bitcast, spirv_scalar_type_id(b, kind), out, bits)
        return out
    }
    spirv_report_unsupported(b, span, "unsupported scalar type in buffer view")
    return spirv_u32_constant(b, 0)
}

/*
Stores one scalar of any supported kind into raw buffer bytes.

The inverse of `spirv_buffer_load_scalar`: `i32`/`f32` are bit-cast to a word, `f16`
is merged into the half-word selected by the offset with a read-modify-write of
the containing word, and the 64-bit kinds are split into low and high words.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata for the root buffer.
- `byte_offset`: Byte offset of the scalar.
- `value`: Id of the value to store.
- `kind`: Scalar kind being stored.
- `span`: Source span for diagnostics.

Returns:

- `ok`: `false` when the root pointer is missing or the kind is unsupported.
*/
@(private = "file")
spirv_buffer_store_scalar :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    byte_offset: u32,
    value: u32,
    kind: Ir_Scalar_Kind,
    span: Diag_Span,
) -> bool {
    // Mirror of `spirv_buffer_load_scalar`: narrow the value to raw bits, then store
    // the words that cover it.
    // f16 shares its word with another value, so merge it with a
    // read-modify-write.
    // 64-bit kinds are split into a low and a high word.
    b := ctx.b
    u32_ty := spirv_scalar_type_id(b, .U32)
    #partial switch kind {
    case .U32:
        return spirv_buffer_store_word(ctx, info, byte_offset, value, span)
    case .I32, .F32:
        bits := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Bitcast, u32_ty, bits, value)
        return spirv_buffer_store_word(ctx, info, byte_offset, bits, span)
    case .F16:
        u16v := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Bitcast, spirv_u16_type_id(b), u16v, value)
        bits := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_UConvert, u32_ty, bits, u16v)
        rem := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_BitwiseAnd,
            u32_ty,
            rem,
            byte_offset,
            spirv_u32_constant(b, 3),
        )
        shift := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_ShiftLeftLogical,
            u32_ty,
            shift,
            rem,
            spirv_u32_constant(b, 3),
        )
        shifted := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_ShiftLeftLogical, u32_ty, shifted, bits, shift)
        shifted_mask := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_ShiftLeftLogical,
            u32_ty,
            shifted_mask,
            spirv_u32_constant(b, 0xFFFF),
            shift,
        )
        keep_mask := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Not, u32_ty, keep_mask, shifted_mask)
        word := spirv_buffer_load_word(ctx, info, byte_offset, span)
        kept := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_BitwiseAnd, u32_ty, kept, word, keep_mask)
        merged := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_BitwiseOr, u32_ty, merged, kept, shifted)
        return spirv_buffer_store_word(ctx, info, byte_offset, merged, span)
    case .I64, .U64, .F64:
        u64_ty := spirv_scalar_type_id(b, .U64)
        bits: u32
        if kind == .U64 {
            bits = value
        } else {
            bits = spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_Bitcast, u64_ty, bits, value)
        }
        lo := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_UConvert, u32_ty, lo, bits)
        hi64 := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_ShiftRightLogical,
            u64_ty,
            hi64,
            bits,
            spirv_buffer_u64_const(b, 32),
        )
        hi := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_UConvert, u32_ty, hi, hi64)
        if !spirv_buffer_store_word(ctx, info, byte_offset, lo, span) {
            return false
        }
        hi_off := spirv_buffer_u32_add_const(ctx, byte_offset, 4)
        return spirv_buffer_store_word(ctx, info, hi_off, hi, span)
    }
    spirv_report_unsupported(b, span, "unsupported scalar type in buffer view")
    return false
}

/*
Emits an `OpCompositeConstruct` from already loaded components.

Inputs:

- `ctx`: Function being generated.
- `ty_id`: SPIR-V type id of the composite being built.
- `comps`: Component ids in construction order.

Returns:

- `id`: Id of the constructed composite.
*/
@(private = "file")
spirv_buffer_emit_construct :: proc(ctx: ^Spirv_Func_Ctx, ty_id: u32, comps: []u32) -> u32 {
    // OpCompositeConstruct is: opcode, result type, result id, components.
    b := ctx.b
    out := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
    spirv_inst_word(&ctx.body, ty_id)
    spirv_inst_word(&ctx.body, out)
    for c in comps {
        spirv_inst_word(&ctx.body, c)
    }
    spirv_inst_end(&ctx.body, start)
    return out
}

/*
Loads a vector component by component from the buffer.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata for the root buffer.
- `byte_offset`: Byte offset of the vector.
- `rows`: Component count.
- `kind`: Component scalar kind.
- `span`: Source span for diagnostics.

Returns:

- `id`: Id of the constructed vector value.
*/
@(private = "file")
spirv_buffer_load_vector_parts :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    byte_offset: u32,
    rows: u8,
    kind: Ir_Scalar_Kind,
    span: Diag_Span,
) -> u32 {
    // Load each component at its own byte offset and rebuild the vector.
    b := ctx.b
    elem_size := ir_scalar_kind_size(kind)
    comps := make([dynamic]u32, 0, int(rows), b.allocator)
    for i in 0 ..< int(rows) {
        off := spirv_buffer_u32_add_const(ctx, byte_offset, u32(i) * elem_size)
        comp := spirv_buffer_load_scalar(ctx, info, off, kind, span)
        append(&comps, comp)
    }
    return spirv_buffer_emit_construct(ctx, spirv_vector_type_id(b, rows, kind), comps[:])
}

/*
Stores a vector component by component into the buffer.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata for the root buffer.
- `byte_offset`: Byte offset of the vector.
- `vector_id`: Id of the vector value to store.
- `rows`: Component count.
- `kind`: Component scalar kind.
- `span`: Source span for diagnostics.

Returns:

- `ok`: `false` when a component store failed.
*/
@(private = "file")
spirv_buffer_store_vector_parts :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    byte_offset: u32,
    vector_id: u32,
    rows: u8,
    kind: Ir_Scalar_Kind,
    span: Diag_Span,
) -> bool {
    // Extract each component and store it at its own byte offset.
    b := ctx.b
    elem_size := ir_scalar_kind_size(kind)
    scalar_ty := spirv_scalar_type_id(b, kind)
    for i in 0 ..< int(rows) {
        comp := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_CompositeExtract, scalar_ty, comp, vector_id, u32(i))
        off := spirv_buffer_u32_add_const(ctx, byte_offset, u32(i) * elem_size)
        if !spirv_buffer_store_scalar(ctx, info, off, comp, kind, span) {
            return false
        }
    }
    return true
}

/*
Loads a whole fixed-footprint value from the buffer.

Matrices are loaded column by column with the column stride of the layout,
arrays element by element with their element stride, and structs member by
member at their layout offsets. Every composite is rebuilt with
`OpCompositeConstruct` from the parts.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata for the root buffer.
- `byte_offset`: Byte offset of the value.
- `ty`: IR type of the value.
- `span`: Source span for diagnostics.

Returns:

- `value`: Id of the loaded value, or a zero constant after reporting an error.
*/
@(private = "file")
spirv_buffer_load_value :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    byte_offset: u32,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> u32 {
    // Dispatch on the kind of value and rebuild it with OpCompositeConstruct.
    // Matrix columns use the column stride of the layout.
    // Arrays need a constant element count; each element is loaded in place.
    // Struct members are stored at their recorded layout offsets.
    b := ctx.b
    if int(ty) >= len(b.m.types) {
        spirv_report_error(b, span, "invalid type in buffer view load")
        return spirv_u32_constant(b, 0)
    }
    #partial switch inner in ir_type_get(b.m, ty).inner {
    case Ir_Scalar_Type:
        return spirv_buffer_load_scalar(ctx, info, byte_offset, inner.kind, span)
    case Ir_Vector_Type:
        return spirv_buffer_load_vector_parts(
            ctx,
            info,
            byte_offset,
            inner.size,
            inner.scalar,
            span,
        )
    case Ir_Matrix_Type:
        elem_size := ir_scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem_size
        col_stride := spirv_buffer_round_up(u32(inner.rows) * elem_size, col_align)
        cols := make([dynamic]u32, 0, int(inner.columns), b.allocator)
        for col in 0 ..< int(inner.columns) {
            off := spirv_buffer_u32_add_const(ctx, byte_offset, u32(col) * col_stride)
            cv := spirv_buffer_load_vector_parts(ctx, info, off, inner.rows, inner.scalar, span)
            append(&cols, cv)
        }
        return spirv_buffer_emit_construct(
            ctx,
            spirv_matrix_type_id(b, inner.columns, inner.rows, inner.scalar),
            cols[:],
        )
    case Ir_Array_Type:
        count, is_const := inner.size.(Ir_Array_Const)
        if !is_const {
            spirv_report_unsupported(b, span, "cannot load runtime-sized array through buffer view")
            return spirv_u32_constant(b, 0)
        }
        base_size, base_align := spirv_buffer_type_size_align(b, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = spirv_buffer_round_up(base_size, base_align)
        }
        comps := make([dynamic]u32, 0, int(count.count), b.allocator)
        for i in 0 ..< int(count.count) {
            off := spirv_buffer_u32_add_const(ctx, byte_offset, u32(i) * stride)
            comp := spirv_buffer_load_value(ctx, info, off, inner.base, span)
            append(&comps, comp)
        }
        return spirv_buffer_emit_construct(ctx, spirv_type_id(b, ty), comps[:])
    case Ir_Struct_Type:
        comps := make([dynamic]u32, 0, len(inner.members), b.allocator)
        for member in inner.members {
            off := spirv_buffer_u32_add_const(ctx, byte_offset, member.offset)
            comp := spirv_buffer_load_value(ctx, info, off, member.ty, span)
            append(&comps, comp)
        }
        return spirv_buffer_emit_construct(ctx, spirv_type_id(b, ty), comps[:])
    }
    spirv_report_unsupported(b, span, "unsupported type in buffer view load")
    return spirv_u32_constant(b, 0)
}

/*
Stores a whole fixed-footprint value into the buffer.

The inverse of `spirv_buffer_load_value`: composites are taken apart with
`OpCompositeExtract` and each part is stored at its layout offset.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata for the root buffer.
- `byte_offset`: Byte offset of the value.
- `value`: Id of the value to store.
- `ty`: IR type of the value.
- `span`: Source span for diagnostics.

Returns:

- `ok`: `false` after reporting an error or when a part could not be stored.
*/
@(private = "file")
spirv_buffer_store_value :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    byte_offset: u32,
    value: u32,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> bool {
    // Mirror of `spirv_buffer_load_value`: take the value apart and store each part.
    // Matrix columns are extracted and stored with the column stride.
    // Arrays need a constant element count; each element is stored in place.
    // Struct members are extracted and stored at their layout offsets.
    b := ctx.b
    if int(ty) >= len(b.m.types) {
        spirv_report_error(b, span, "invalid type in buffer view store")
        return false
    }
    #partial switch inner in ir_type_get(b.m, ty).inner {
    case Ir_Scalar_Type:
        return spirv_buffer_store_scalar(ctx, info, byte_offset, value, inner.kind, span)
    case Ir_Vector_Type:
        return spirv_buffer_store_vector_parts(
            ctx,
            info,
            byte_offset,
            value,
            inner.size,
            inner.scalar,
            span,
        )
    case Ir_Matrix_Type:
        elem_size := ir_scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem_size
        col_stride := spirv_buffer_round_up(u32(inner.rows) * elem_size, col_align)
        col_ty := spirv_vector_type_id(b, inner.rows, inner.scalar)
        for col in 0 ..< int(inner.columns) {
            col_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, col_id, value, u32(col))
            off := spirv_buffer_u32_add_const(ctx, byte_offset, u32(col) * col_stride)
            if !spirv_buffer_store_vector_parts(
                ctx,
                info,
                off,
                col_id,
                inner.rows,
                inner.scalar,
                span,
            ) {
                return false
            }
        }
        return true
    case Ir_Array_Type:
        count, is_const := inner.size.(Ir_Array_Const)
        if !is_const {
            spirv_report_unsupported(
                b,
                span,
                "cannot store runtime-sized array through buffer view",
            )
            return false
        }
        base_size, base_align := spirv_buffer_type_size_align(b, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = spirv_buffer_round_up(base_size, base_align)
        }
        elem_ty := spirv_type_id(b, inner.base)
        for i in 0 ..< int(count.count) {
            comp := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_CompositeExtract, elem_ty, comp, value, u32(i))
            off := spirv_buffer_u32_add_const(ctx, byte_offset, u32(i) * stride)
            if !spirv_buffer_store_value(ctx, info, off, comp, inner.base, span) {
                return false
            }
        }
        return true
    case Ir_Struct_Type:
        for member, i in inner.members {
            member_ty := spirv_type_id(b, member.ty)
            comp := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_CompositeExtract, member_ty, comp, value, u32(i))
            off := spirv_buffer_u32_add_const(ctx, byte_offset, member.offset)
            if !spirv_buffer_store_value(ctx, info, off, comp, member.ty, span) {
                return false
            }
        }
        return true
    }
    spirv_report_unsupported(b, span, "unsupported type in buffer view store")
    return false
}

/*
Computes the total byte length of a root buffer.

A root that already carries a length id reuses it. Otherwise the length comes
from the buffer type: a fixed size is a constant, an override size is the
specialization constant converted to `u32`, and an unsized buffer asks the
runtime array with `OpArrayLength` and multiplies the word count by four.

Inputs:

- `ctx`: Function being generated.
- `info`: Root buffer metadata.
- `span`: Source span for diagnostics.

Returns:

- `length`: Id of the buffer length in bytes, or zero after reporting an error.
*/
spirv_buffer_root_length_bytes :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    span: Diag_Span,
) -> u32 {
    // Prefer an already computed length id, otherwise derive it from the
    // buffer's declared size.
    // Override-sized buffers report their specialization constant.
    // Unsized buffers read the runtime array length and convert words to bytes.
    b := ctx.b
    if info.buffer_root_len != 0 {
        return info.buffer_root_len
    }
    if int(info.buffer_root_ty) >= len(b.m.types) {
        spirv_report_error(b, span, "buffer view has invalid root buffer type")
        return spirv_u32_constant(b, 0)
    }
    buf, is_buf := ir_type_get(b.m, info.buffer_root_ty).inner.(Ir_Buffer_Type)
    if !is_buf {
        spirv_report_error(b, span, "buffer view root is not a buffer type")
        return spirv_u32_constant(b, 0)
    }
    #partial switch size in buf.size {
    case Ir_Array_Const:
        return spirv_u32_constant(b, size.count)
    case Ir_Array_Override:
        if int(size.handle) < len(b.m.overrides) {
            o := b.m.overrides[int(size.handle)]
            id := spirv_override_value_id(b, size.handle)
            if _, ok := spirv_scalar_kind_of_type(b, o.ty); ok {
                return spirv_convert_expr_to_u32_scalar(ctx, id, o.ty)
            }
            return id
        }
        return spirv_u32_constant(b, 0)
    case Ir_Array_Dynamic:
        if !info.buffer_root_is_struct {
            spirv_report_unsupported(
                b,
                span,
                "unsized buffer requires a struct-backed root pointer",
            )
            return spirv_u32_constant(b, 0)
        }
        u32_ty := spirv_scalar_type_id(b, .U32)
        word_count := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_ArrayLength, u32_ty, word_count, info.buffer_root_ptr, 0)
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_IMul, u32_ty, out, word_count, spirv_u32_constant(b, 4))
        return out
    }
    return spirv_u32_constant(b, 0)
}

/*
Loads the value a buffer view points at.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata carrying the byte offset.
- `ty`: IR type to load.
- `span`: Source span for diagnostics.

Returns:

- `value`: Id of the loaded value, or a zero constant when the type has no
  fixed footprint.
*/
spirv_buffer_view_load :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> u32 {
    // Only whole values with a compile-time size can be loaded.
    b := ctx.b
    if !spirv_buffer_type_fixed_footprint(b, ty) {
        spirv_report_unsupported(
            b,
            span,
            "cannot load non-fixed-footprint type through buffer view",
        )
        return spirv_u32_constant(b, 0)
    }
    return spirv_buffer_load_value(ctx, info, info.buffer_offset, ty, span)
}

/*
Stores a value through a buffer view.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata carrying the byte offset.
- `value`: Id of the value to store.
- `ty`: IR type of the value.
- `span`: Source span for diagnostics.

Returns:

- `ok`: `true` when the store was emitted.

Note:

- Writes into the uniform address space are rejected, because uniform memory
  is read-only in SPIR-V.
*/
spirv_buffer_view_store :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    value: u32,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> bool {
    // Uniform memory is read-only, and the stored value must have a fixed size.
    b := ctx.b
    if info.buffer_root_class == SC_Uniform {
        spirv_report_unsupported(b, span, "writing to uniform address space is not supported")
        return false
    }
    if !spirv_buffer_type_fixed_footprint(b, ty) {
        spirv_report_unsupported(
            b,
            span,
            "cannot store non-fixed-footprint type through buffer view",
        )
        return false
    }
    return spirv_buffer_store_value(ctx, info, info.buffer_offset, value, ty, span)
}

/*
Compiles a `bufferView` or `bufferArrayView` expression into a view pointer.

The buffer operand must be a pointer to a root buffer. The offset and optional
size are converted to `u32`, the root length is resolved once, and the result
is recorded as a pointer info with the view byte offset, the offset local to
the view and the view size.

Inputs:

- `ctx`: Function being generated.
- `handle`: Expression handle that owns the resulting pointer info.
- `buffer`: Expression of the buffer pointer operand.
- `offset`: Expression of the byte offset operand.
- `size`: Expression of the size operand, ignored unless `has_size`.
- `has_size`: Whether the expression is a `bufferArrayView`.
- `result_ty`: IR type of the view pointer.

Returns:

- `id`: Always zero; the pointer is described by the stored pointer info.
*/
spirv_compile_buffer_view_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    buffer: Ir_Expr_Handle,
    offset: Ir_Expr_Handle,
    size: Ir_Expr_Handle,
    has_size: bool,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // Compile the buffer operand and require a pointer to a root buffer.
    // Convert the byte offset and the optional view size to u32 values.
    // Resolve the root length once so array views can divide it.
    // Describe the view; the pointer has no SPIR-V id of its own.
    b := ctx.b
    span := b.m.expressions[int(handle)].span
    buffer_id := spirv_compile_expr(ctx, buffer)
    if b.failed {
        return 0
    }
    root := spirv_ptr_info_for_expr(ctx, buffer, buffer_id)
    if root.buffer_kind != .Root {
        spirv_report_unsupported(b, span, "bufferView operand must be a pointer to a buffer")
        return 0
    }
    offset_id := spirv_compile_expr(ctx, offset)
    if b.failed {
        return 0
    }
    offset_ty := b.m.expressions[int(offset)].ty
    offset_u32 := spirv_convert_expr_to_u32_scalar(ctx, offset_id, offset_ty)
    if b.failed {
        return 0
    }
    size_u32: u32
    if has_size {
        size_id := spirv_compile_expr(ctx, size)
        if b.failed {
            return 0
        }
        size_ty := b.m.expressions[int(size)].ty
        size_u32 = spirv_convert_expr_to_u32_scalar(ctx, size_id, size_ty)
        if b.failed {
            return 0
        }
    }
    root_len := spirv_buffer_root_length_bytes(ctx, root, span)
    if b.failed {
        return 0
    }
    ptr_ty, is_ptr := ir_type_get(b.m, result_ty).inner.(Ir_Pointer_Type)
    if !is_ptr {
        spirv_report_error(b, span, "bufferView result is not a pointer type")
        return 0
    }
    info := Spirv_Ptr_Info {
        ptr_id                 = 0,
        base_spirv_id          = 0,
        class                  = root.buffer_root_class,
        memory_object          = false,
        buffer_kind            = .View,
        buffer_root_ptr        = root.buffer_root_ptr,
        buffer_root_class      = root.buffer_root_class,
        buffer_root_is_struct  = root.buffer_root_is_struct,
        buffer_root_ty         = root.buffer_root_ty,
        buffer_root_len        = root_len,
        buffer_offset          = offset_u32,
        buffer_local_offset    = spirv_u32_constant(b, 0),
        buffer_view_size       = size_u32,
        buffer_has_size        = has_size,
        buffer_pointee_ty      = ptr_ty.base,
        buffer_has_root_global = root.buffer_has_root_global,
        buffer_root_global     = root.buffer_root_global,
    }
    ctx.ptr_infos[handle] = info
    return 0
}

/*
Advances a buffer view pointer by one struct member or element index.

The member or element offset is derived from the layout of the accessed type and
added to both the offset from the start of the root buffer and the offset local
to the view, so later loads, stores and array lengths see the new position.

Inputs:

- `ctx`: Function being generated.
- `handle`: Expression handle that owns the resulting pointer info.
- `base_info`: Pointer info of the view being indexed.
- `base_ir_ty`: IR type the index is applied to.
- `has_const`: Whether the index is the constant `const_index`.
- `const_index`: Constant index, when `has_const` is set.
- `index_expr`: Dynamic index expression, when `has_const` is not set.
- `span`: Source span for diagnostics.

Returns:

- `id`: Always zero; the pointer is described by the stored pointer info.
*/
spirv_compile_buffer_view_ptr_access :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    base_info: Spirv_Ptr_Info,
    base_ir_ty: Ir_Type_Handle,
    has_const: bool,
    const_index: int,
    index_expr: Ir_Expr_Handle,
    span: Diag_Span,
) -> u32 {
    // Compute the byte delta of the struct member, element, column or component.
    // Advance both the root-relative offset and the view-local offset.
    b := ctx.b
    delta: u32
    #partial switch inner in ir_type_get(b.m, base_ir_ty).inner {
    case Ir_Struct_Type:
        if !has_const {
            spirv_report_unsupported(b, span, "dynamic struct member access through buffer view")
            return 0
        }
        if const_index < 0 || const_index >= len(inner.members) {
            spirv_report_error(b, span, "struct member index out of range in buffer view access")
            return 0
        }
        delta = spirv_u32_constant(b, inner.members[const_index].offset)
    case Ir_Array_Type:
        base_size, base_align := spirv_buffer_type_size_align(b, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = spirv_buffer_round_up(base_size, base_align)
        }
        if has_const {
            delta = spirv_u32_constant(b, u32(const_index) * stride)
        } else {
            idx_id := spirv_compile_expr(ctx, index_expr)
            if b.failed {
                return 0
            }
            idx_u32 := spirv_convert_expr_to_u32_scalar(
                ctx,
                idx_id,
                b.m.expressions[int(index_expr)].ty,
            )
            if b.failed {
                return 0
            }
            delta = spirv_buffer_u32_mul_const(ctx, idx_u32, stride)
        }
    case Ir_Matrix_Type:
        col_stride := spirv_matrix_column_stride(inner)
        if has_const {
            delta = spirv_u32_constant(b, u32(const_index) * col_stride)
        } else {
            idx_id := spirv_compile_expr(ctx, index_expr)
            if b.failed {
                return 0
            }
            idx_u32 := spirv_convert_expr_to_u32_scalar(
                ctx,
                idx_id,
                b.m.expressions[int(index_expr)].ty,
            )
            if b.failed {
                return 0
            }
            delta = spirv_buffer_u32_mul_const(ctx, idx_u32, col_stride)
        }
    case Ir_Vector_Type:
        elem_size := ir_scalar_kind_size(inner.scalar)
        if has_const {
            delta = spirv_u32_constant(b, u32(const_index) * elem_size)
        } else {
            idx_id := spirv_compile_expr(ctx, index_expr)
            if b.failed {
                return 0
            }
            idx_u32 := spirv_convert_expr_to_u32_scalar(
                ctx,
                idx_id,
                b.m.expressions[int(index_expr)].ty,
            )
            if b.failed {
                return 0
            }
            delta = spirv_buffer_u32_mul_const(ctx, idx_u32, elem_size)
        }
    case:
        spirv_report_unsupported(b, span, "unsupported buffer view pointer access")
        return 0
    }
    info := base_info
    info.ptr_id = 0
    info.base_spirv_id = 0
    info.memory_object = false
    info.buffer_kind = .View
    info.buffer_offset = spirv_buffer_u32_add(ctx, base_info.buffer_offset, delta)
    info.buffer_local_offset = spirv_buffer_u32_add(ctx, base_info.buffer_local_offset, delta)
    ctx.ptr_infos[handle] = info
    return 0
}

/*
Computes the element count of a runtime-sized array behind a view.

The bytes left in the view (or in the root buffer, when the view has no size)
after the array start are divided by the element stride requested by the
caller.

Inputs:

- `ctx`: Function being generated.
- `info`: View metadata carrying the offsets and optional size.
- `stride`: Element stride in bytes, from `spirv_buffer_array_stride`.
- `span`: Source span for diagnostics.

Returns:

- `length`: Id of the element count, or zero after reporting an error.
*/
spirv_compile_buffer_view_array_length :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: Spirv_Ptr_Info,
    stride: u32,
    span: Diag_Span,
) -> u32 {
    // Bytes remaining after the array start, either in the view or in the
    // whole buffer, divided by the element stride.
    b := ctx.b
    if stride == 0 {
        spirv_report_error(b, span, "runtime array has zero stride in buffer view")
        return spirv_u32_constant(b, 0)
    }
    u32_ty := spirv_scalar_type_id(b, .U32)
    remaining: u32
    if info.buffer_has_size {
        if info.buffer_view_size == 0 {
            spirv_report_error(b, span, "bufferArrayView has no size expression")
            return spirv_u32_constant(b, 0)
        }
        remaining = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_ISub,
            u32_ty,
            remaining,
            info.buffer_view_size,
            info.buffer_local_offset,
        )
    } else {
        root_len := info.buffer_root_len
        if root_len == 0 {
            root_len = spirv_buffer_root_length_bytes(ctx, info, span)
            if b.failed {
                return spirv_u32_constant(b, 0)
            }
        }
        remaining = spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_ISub, u32_ty, remaining, root_len, info.buffer_offset)
    }
    out := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_UDiv, u32_ty, out, remaining, spirv_u32_constant(b, stride))
    return out
}

/*
Returns the element stride of an array type.

Inputs:

- `b`: Module being generated.
- `arr`: Array type to measure.

Returns:

- `stride`: Stride recorded by type lowering, or the element size rounded up to
  the element alignment when the array has no explicit stride.
*/
spirv_buffer_array_stride :: proc(b: ^Spirv_Module, arr: Ir_Array_Type) -> u32 {
    // Prefer the stride recorded by type lowering.
    if arr.stride != 0 {
        return arr.stride
    }
    base_size, base_align := spirv_buffer_type_size_align(b, arr.base)
    return spirv_buffer_round_up(base_size, base_align)
}

/*
Compiles a `bufferLength` expression.

Inputs:

- `ctx`: Function being generated.
- `buffer`: Expression of the buffer operand.
- `result_ty`: IR type of the result; the length is always `u32`.

Returns:

- `length`: Id of the buffer length in bytes, or a zero constant after
  reporting an error.

Note:

- A buffer view is not a buffer: passing one is reported as an error, since
  `bufferLength` only accepts the root buffer.
*/
spirv_compile_buffer_length_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    buffer: Ir_Expr_Handle,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // The operand must be a root buffer pointer, not a view.
    b := ctx.b
    _ = result_ty
    if int(buffer) >= len(b.m.expressions) {
        return spirv_u32_constant(b, 0)
    }
    span := b.m.expressions[int(buffer)].span
    ptr_id := spirv_compile_expr(ctx, buffer)
    if b.failed {
        return 0
    }
    info := spirv_ptr_info_for_expr(ctx, buffer, ptr_id)
    if info.buffer_kind == .View {
        spirv_report_error(b, span, "bufferLength operand is a buffer view, not a buffer")
        return spirv_u32_constant(b, 0)
    }
    if info.buffer_kind != .Root {
        spirv_report_unsupported(b, span, "bufferLength operand does not reference a buffer")
        return spirv_u32_constant(b, 0)
    }
    return spirv_buffer_root_length_bytes(ctx, info, span)
}
