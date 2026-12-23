package spirvgen

import d "../../diag"
import ir "../../ir"

// -----------------------------------------------------------------------------
// Buffer layout and raw word access helpers
// -----------------------------------------------------------------------------

@(private = "file")
buffer_round_up :: proc(value, align: u32) -> u32 {
    if align <= 1 {
        return value
    }
    return (value + align - 1) & ~(align - 1)
}

buffer_type_size_align :: proc(b: ^Module, handle: ir.Type_Handle) -> (size, align: u32) {
    if int(handle) >= len(b.m.types) {
        return 0, 1
    }
    #partial switch inner in ir.type_get(b.m, handle).inner {
    case ir.Scalar_Type:
        s := ir.scalar_kind_size(inner.kind)
        return s, s
    case ir.Vector_Type:
        elem := ir.scalar_kind_size(inner.scalar)
        factor: u32 = inner.size == 2 ? 2 : 4
        return u32(inner.size) * elem, factor * elem
    case ir.Matrix_Type:
        stride := matrix_column_stride(inner)
        elem := ir.scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        return u32(inner.columns) * stride, col_align
    case ir.Array_Type:
        base_size, base_align := buffer_type_size_align(b, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = buffer_round_up(base_size, base_align)
        }
        count: u32 = 0
        if c, is_const := inner.size.(ir.Array_Const); is_const {
            count = c.count
        }
        return count * stride, base_align
    case ir.Struct_Type:
        return inner.size, inner.alignment
    case ir.Pointer_Type:
        return 8, 8
    }
    return 0, 1
}

@(private = "file")
buffer_type_fixed_footprint :: proc(b: ^Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(b.m.types) {
        return false
    }
    #partial switch inner in ir.type_get(b.m, handle).inner {
    case ir.Scalar_Type, ir.Vector_Type, ir.Matrix_Type:
        return true
    case ir.Array_Type:
        if _, is_const := inner.size.(ir.Array_Const); !is_const {
            return false
        }
        return buffer_type_fixed_footprint(b, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if !buffer_type_fixed_footprint(b, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

@(private = "file")
buffer_u32_add :: proc(ctx: ^Func_Ctx, a, b_id: u32) -> u32 {
    if a == 0 {
        return b_id
    }
    if b_id == 0 {
        return a
    }
    nd := ctx.b
    u32_ty := scalar_type_id(nd, .U32)
    out := new_id(nd)
    fctx_emit_typed(ctx, Op_IAdd, u32_ty, out, a, b_id)
    return out
}

@(private = "file")
buffer_u32_add_const :: proc(ctx: ^Func_Ctx, offset: u32, delta: u32) -> u32 {
    if delta == 0 {
        return offset
    }
    return buffer_u32_add(ctx, offset, u32_constant(ctx.b, delta))
}

@(private = "file")
buffer_u32_mul_const :: proc(ctx: ^Func_Ctx, value: u32, factor: u32) -> u32 {
    if factor == 1 {
        return value
    }
    nd := ctx.b
    out := new_id(nd)
    fctx_emit_typed(ctx, Op_IMul, scalar_type_id(nd, .U32), out, value, u32_constant(nd, factor))
    return out
}

@(private = "file")
buffer_u64_const :: proc(b: ^Module, value: u64) -> u32 {
    return scalar_constant_kind(b, .U64, ir.Scalar_Value(value))
}

@(private = "file")
buffer_load_word :: proc(ctx: ^Func_Ctx, info: Ptr_Info, byte_offset: u32, span: d.Span) -> u32 {
    b := ctx.b
    if info.buffer_root_ptr == 0 {
        report_error(b, span, "buffer view has no root buffer pointer")
        return u32_constant(b, 0)
    }
    u32_ty := scalar_type_id(b, .U32)
    word_index := new_id(b)
    fctx_emit_typed(ctx, Op_ShiftRightLogical, u32_ty, word_index, byte_offset, u32_constant(b, 2))
    ptr_ty := spirv_pointer_type(b, u32_ty, info.buffer_root_class)
    word_ptr := new_id(b)
    if info.buffer_root_is_struct {
        fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty,
            word_ptr,
            info.buffer_root_ptr,
            u32_constant(b, 0),
            word_index,
        )
    } else {
        fctx_emit_typed(ctx, Op_AccessChain, ptr_ty, word_ptr, info.buffer_root_ptr, word_index)
    }
    out := new_id(b)
    fctx_emit_typed(ctx, Op_Load, u32_ty, out, word_ptr)
    return out
}

@(private = "file")
buffer_store_word :: proc(
    ctx: ^Func_Ctx,
    info: Ptr_Info,
    byte_offset, value: u32,
    span: d.Span,
) -> bool {
    b := ctx.b
    if info.buffer_root_ptr == 0 {
        report_error(b, span, "buffer view has no root buffer pointer")
        return false
    }
    u32_ty := scalar_type_id(b, .U32)
    word_index := new_id(b)
    fctx_emit_typed(ctx, Op_ShiftRightLogical, u32_ty, word_index, byte_offset, u32_constant(b, 2))
    ptr_ty := spirv_pointer_type(b, u32_ty, info.buffer_root_class)
    word_ptr := new_id(b)
    if info.buffer_root_is_struct {
        fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty,
            word_ptr,
            info.buffer_root_ptr,
            u32_constant(b, 0),
            word_index,
        )
    } else {
        fctx_emit_typed(ctx, Op_AccessChain, ptr_ty, word_ptr, info.buffer_root_ptr, word_index)
    }
    fctx_emit(ctx, Op_Store, word_ptr, value)
    return true
}

@(private = "file")
buffer_load_scalar :: proc(
    ctx: ^Func_Ctx,
    info: Ptr_Info,
    byte_offset: u32,
    kind: ir.Scalar_Kind,
    span: d.Span,
) -> u32 {
    b := ctx.b
    u32_ty := scalar_type_id(b, .U32)
    #partial switch kind {
    case .U32:
        return buffer_load_word(ctx, info, byte_offset, span)
    case .I32, .F32:
        raw := buffer_load_word(ctx, info, byte_offset, span)
        out := new_id(b)
        fctx_emit_typed(ctx, Op_Bitcast, scalar_type_id(b, kind), out, raw)
        return out
    case .F16:
        word := buffer_load_word(ctx, info, byte_offset, span)
        rem := new_id(b)
        fctx_emit_typed(ctx, Op_BitwiseAnd, u32_ty, rem, byte_offset, u32_constant(b, 3))
        shift := new_id(b)
        fctx_emit_typed(ctx, Op_ShiftLeftLogical, u32_ty, shift, rem, u32_constant(b, 3))
        shifted := new_id(b)
        fctx_emit_typed(ctx, Op_ShiftRightLogical, u32_ty, shifted, word, shift)
        masked := new_id(b)
        fctx_emit_typed(ctx, Op_BitwiseAnd, u32_ty, masked, shifted, u32_constant(b, 0xFFFF))
        u16v := new_id(b)
        fctx_emit_typed(ctx, Op_UConvert, u16_type_id(b), u16v, masked)
        out := new_id(b)
        fctx_emit_typed(ctx, Op_Bitcast, scalar_type_id(b, .F16), out, u16v)
        return out
    case .I64, .U64, .F64:
        lo := buffer_load_word(ctx, info, byte_offset, span)
        hi_off := buffer_u32_add_const(ctx, byte_offset, 4)
        hi := buffer_load_word(ctx, info, hi_off, span)
        u64_ty := scalar_type_id(b, .U64)
        lo64 := new_id(b)
        fctx_emit_typed(ctx, Op_UConvert, u64_ty, lo64, lo)
        hi64 := new_id(b)
        fctx_emit_typed(ctx, Op_UConvert, u64_ty, hi64, hi)
        shifted := new_id(b)
        fctx_emit_typed(ctx, Op_ShiftLeftLogical, u64_ty, shifted, hi64, buffer_u64_const(b, 32))
        bits := new_id(b)
        fctx_emit_typed(ctx, Op_BitwiseOr, u64_ty, bits, lo64, shifted)
        if kind == .U64 {
            return bits
        }
        out := new_id(b)
        fctx_emit_typed(ctx, Op_Bitcast, scalar_type_id(b, kind), out, bits)
        return out
    }
    report_unsupported(b, span, "unsupported scalar type in buffer view")
    return u32_constant(b, 0)
}

@(private = "file")
buffer_store_scalar :: proc(
    ctx: ^Func_Ctx,
    info: Ptr_Info,
    byte_offset: u32,
    value: u32,
    kind: ir.Scalar_Kind,
    span: d.Span,
) -> bool {
    b := ctx.b
    u32_ty := scalar_type_id(b, .U32)
    #partial switch kind {
    case .U32:
        return buffer_store_word(ctx, info, byte_offset, value, span)
    case .I32, .F32:
        bits := new_id(b)
        fctx_emit_typed(ctx, Op_Bitcast, u32_ty, bits, value)
        return buffer_store_word(ctx, info, byte_offset, bits, span)
    case .F16:
        u16v := new_id(b)
        fctx_emit_typed(ctx, Op_Bitcast, u16_type_id(b), u16v, value)
        bits := new_id(b)
        fctx_emit_typed(ctx, Op_UConvert, u32_ty, bits, u16v)
        rem := new_id(b)
        fctx_emit_typed(ctx, Op_BitwiseAnd, u32_ty, rem, byte_offset, u32_constant(b, 3))
        shift := new_id(b)
        fctx_emit_typed(ctx, Op_ShiftLeftLogical, u32_ty, shift, rem, u32_constant(b, 3))
        shifted := new_id(b)
        fctx_emit_typed(ctx, Op_ShiftLeftLogical, u32_ty, shifted, bits, shift)
        shifted_mask := new_id(b)
        fctx_emit_typed(
            ctx,
            Op_ShiftLeftLogical,
            u32_ty,
            shifted_mask,
            u32_constant(b, 0xFFFF),
            shift,
        )
        keep_mask := new_id(b)
        fctx_emit_typed(ctx, Op_Not, u32_ty, keep_mask, shifted_mask)
        word := buffer_load_word(ctx, info, byte_offset, span)
        kept := new_id(b)
        fctx_emit_typed(ctx, Op_BitwiseAnd, u32_ty, kept, word, keep_mask)
        merged := new_id(b)
        fctx_emit_typed(ctx, Op_BitwiseOr, u32_ty, merged, kept, shifted)
        return buffer_store_word(ctx, info, byte_offset, merged, span)
    case .I64, .U64, .F64:
        u64_ty := scalar_type_id(b, .U64)
        bits: u32
        if kind == .U64 {
            bits = value
        } else {
            bits = new_id(b)
            fctx_emit_typed(ctx, Op_Bitcast, u64_ty, bits, value)
        }
        lo := new_id(b)
        fctx_emit_typed(ctx, Op_UConvert, u32_ty, lo, bits)
        hi64 := new_id(b)
        fctx_emit_typed(ctx, Op_ShiftRightLogical, u64_ty, hi64, bits, buffer_u64_const(b, 32))
        hi := new_id(b)
        fctx_emit_typed(ctx, Op_UConvert, u32_ty, hi, hi64)
        if !buffer_store_word(ctx, info, byte_offset, lo, span) {
            return false
        }
        hi_off := buffer_u32_add_const(ctx, byte_offset, 4)
        return buffer_store_word(ctx, info, hi_off, hi, span)
    }
    report_unsupported(b, span, "unsupported scalar type in buffer view")
    return false
}

@(private = "file")
buffer_emit_construct :: proc(ctx: ^Func_Ctx, ty_id: u32, comps: []u32) -> u32 {
    b := ctx.b
    out := new_id(b)
    start := inst_begin(&ctx.body, Op_CompositeConstruct)
    inst_word(&ctx.body, ty_id)
    inst_word(&ctx.body, out)
    for c in comps {
        inst_word(&ctx.body, c)
    }
    inst_end(&ctx.body, start)
    return out
}

@(private = "file")
buffer_load_vector_parts :: proc(
    ctx: ^Func_Ctx,
    info: Ptr_Info,
    byte_offset: u32,
    rows: u8,
    kind: ir.Scalar_Kind,
    span: d.Span,
) -> u32 {
    b := ctx.b
    elem_size := ir.scalar_kind_size(kind)
    comps := make([dynamic]u32, 0, int(rows), b.allocator)
    for i in 0 ..< int(rows) {
        off := buffer_u32_add_const(ctx, byte_offset, u32(i) * elem_size)
        comp := buffer_load_scalar(ctx, info, off, kind, span)
        append(&comps, comp)
    }
    return buffer_emit_construct(ctx, vector_type_id(b, rows, kind), comps[:])
}

@(private = "file")
buffer_store_vector_parts :: proc(
    ctx: ^Func_Ctx,
    info: Ptr_Info,
    byte_offset: u32,
    vector_id: u32,
    rows: u8,
    kind: ir.Scalar_Kind,
    span: d.Span,
) -> bool {
    b := ctx.b
    elem_size := ir.scalar_kind_size(kind)
    scalar_ty := scalar_type_id(b, kind)
    for i in 0 ..< int(rows) {
        comp := new_id(b)
        fctx_emit_typed(ctx, Op_CompositeExtract, scalar_ty, comp, vector_id, u32(i))
        off := buffer_u32_add_const(ctx, byte_offset, u32(i) * elem_size)
        if !buffer_store_scalar(ctx, info, off, comp, kind, span) {
            return false
        }
    }
    return true
}

@(private = "file")
buffer_load_value :: proc(
    ctx: ^Func_Ctx,
    info: Ptr_Info,
    byte_offset: u32,
    ty: ir.Type_Handle,
    span: d.Span,
) -> u32 {
    b := ctx.b
    if int(ty) >= len(b.m.types) {
        report_error(b, span, "invalid type in buffer view load")
        return u32_constant(b, 0)
    }
    #partial switch inner in ir.type_get(b.m, ty).inner {
    case ir.Scalar_Type:
        return buffer_load_scalar(ctx, info, byte_offset, inner.kind, span)
    case ir.Vector_Type:
        return buffer_load_vector_parts(ctx, info, byte_offset, inner.size, inner.scalar, span)
    case ir.Matrix_Type:
        elem_size := ir.scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem_size
        col_stride := buffer_round_up(u32(inner.rows) * elem_size, col_align)
        cols := make([dynamic]u32, 0, int(inner.columns), b.allocator)
        for col in 0 ..< int(inner.columns) {
            off := buffer_u32_add_const(ctx, byte_offset, u32(col) * col_stride)
            cv := buffer_load_vector_parts(ctx, info, off, inner.rows, inner.scalar, span)
            append(&cols, cv)
        }
        return buffer_emit_construct(
            ctx,
            matrix_type_id(b, inner.columns, inner.rows, inner.scalar),
            cols[:],
        )
    case ir.Array_Type:
        count, is_const := inner.size.(ir.Array_Const)
        if !is_const {
            report_unsupported(b, span, "cannot load runtime-sized array through buffer view")
            return u32_constant(b, 0)
        }
        base_size, base_align := buffer_type_size_align(b, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = buffer_round_up(base_size, base_align)
        }
        comps := make([dynamic]u32, 0, int(count.count), b.allocator)
        for i in 0 ..< int(count.count) {
            off := buffer_u32_add_const(ctx, byte_offset, u32(i) * stride)
            comp := buffer_load_value(ctx, info, off, inner.base, span)
            append(&comps, comp)
        }
        return buffer_emit_construct(ctx, type_id(b, ty), comps[:])
    case ir.Struct_Type:
        comps := make([dynamic]u32, 0, len(inner.members), b.allocator)
        for member in inner.members {
            off := buffer_u32_add_const(ctx, byte_offset, member.offset)
            comp := buffer_load_value(ctx, info, off, member.ty, span)
            append(&comps, comp)
        }
        return buffer_emit_construct(ctx, type_id(b, ty), comps[:])
    }
    report_unsupported(b, span, "unsupported type in buffer view load")
    return u32_constant(b, 0)
}

@(private = "file")
buffer_store_value :: proc(
    ctx: ^Func_Ctx,
    info: Ptr_Info,
    byte_offset: u32,
    value: u32,
    ty: ir.Type_Handle,
    span: d.Span,
) -> bool {
    b := ctx.b
    if int(ty) >= len(b.m.types) {
        report_error(b, span, "invalid type in buffer view store")
        return false
    }
    #partial switch inner in ir.type_get(b.m, ty).inner {
    case ir.Scalar_Type:
        return buffer_store_scalar(ctx, info, byte_offset, value, inner.kind, span)
    case ir.Vector_Type:
        return buffer_store_vector_parts(
            ctx,
            info,
            byte_offset,
            value,
            inner.size,
            inner.scalar,
            span,
        )
    case ir.Matrix_Type:
        elem_size := ir.scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem_size
        col_stride := buffer_round_up(u32(inner.rows) * elem_size, col_align)
        col_ty := vector_type_id(b, inner.rows, inner.scalar)
        for col in 0 ..< int(inner.columns) {
            col_id := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, col_id, value, u32(col))
            off := buffer_u32_add_const(ctx, byte_offset, u32(col) * col_stride)
            if !buffer_store_vector_parts(ctx, info, off, col_id, inner.rows, inner.scalar, span) {
                return false
            }
        }
        return true
    case ir.Array_Type:
        count, is_const := inner.size.(ir.Array_Const)
        if !is_const {
            report_unsupported(b, span, "cannot store runtime-sized array through buffer view")
            return false
        }
        base_size, base_align := buffer_type_size_align(b, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = buffer_round_up(base_size, base_align)
        }
        elem_ty := type_id(b, inner.base)
        for i in 0 ..< int(count.count) {
            comp := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, elem_ty, comp, value, u32(i))
            off := buffer_u32_add_const(ctx, byte_offset, u32(i) * stride)
            if !buffer_store_value(ctx, info, off, comp, inner.base, span) {
                return false
            }
        }
        return true
    case ir.Struct_Type:
        for member, i in inner.members {
            member_ty := type_id(b, member.ty)
            comp := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, member_ty, comp, value, u32(i))
            off := buffer_u32_add_const(ctx, byte_offset, member.offset)
            if !buffer_store_value(ctx, info, off, comp, member.ty, span) {
                return false
            }
        }
        return true
    }
    report_unsupported(b, span, "unsupported type in buffer view store")
    return false
}

// -----------------------------------------------------------------------------
// Buffer length / view expressions
// -----------------------------------------------------------------------------

buffer_root_length_bytes :: proc(ctx: ^Func_Ctx, info: Ptr_Info, span: d.Span) -> u32 {
    b := ctx.b
    if info.buffer_root_len != 0 {
        return info.buffer_root_len
    }
    if int(info.buffer_root_ty) >= len(b.m.types) {
        report_error(b, span, "buffer view has invalid root buffer type")
        return u32_constant(b, 0)
    }
    buf, is_buf := ir.type_get(b.m, info.buffer_root_ty).inner.(ir.Buffer_Type)
    if !is_buf {
        report_error(b, span, "buffer view root is not a buffer type")
        return u32_constant(b, 0)
    }
    #partial switch size in buf.size {
    case ir.Array_Const:
        return u32_constant(b, size.count)
    case ir.Array_Override:
        if int(size.handle) < len(b.m.overrides) {
            o := b.m.overrides[int(size.handle)]
            id := override_value_id(b, size.handle)
            if _, ok := scalar_kind_of_type(b, o.ty); ok {
                return convert_expr_to_u32_scalar(ctx, id, o.ty)
            }
            return id
        }
        return u32_constant(b, 0)
    case ir.Array_Dynamic:
        if !info.buffer_root_is_struct {
            report_unsupported(b, span, "unsized buffer requires a struct-backed root pointer")
            return u32_constant(b, 0)
        }
        u32_ty := scalar_type_id(b, .U32)
        word_count := new_id(b)
        fctx_emit_typed(ctx, Op_ArrayLength, u32_ty, word_count, info.buffer_root_ptr, 0)
        out := new_id(b)
        fctx_emit_typed(ctx, Op_IMul, u32_ty, out, word_count, u32_constant(b, 4))
        return out
    }
    return u32_constant(b, 0)
}

buffer_view_load :: proc(ctx: ^Func_Ctx, info: Ptr_Info, ty: ir.Type_Handle, span: d.Span) -> u32 {
    b := ctx.b
    if !buffer_type_fixed_footprint(b, ty) {
        report_unsupported(b, span, "cannot load non-fixed-footprint type through buffer view")
        return u32_constant(b, 0)
    }
    return buffer_load_value(ctx, info, info.buffer_offset, ty, span)
}

buffer_view_store :: proc(
    ctx: ^Func_Ctx,
    info: Ptr_Info,
    value: u32,
    ty: ir.Type_Handle,
    span: d.Span,
) -> bool {
    b := ctx.b
    if info.buffer_root_class == SC_Uniform {
        report_unsupported(b, span, "writing to uniform address space is not supported")
        return false
    }
    if !buffer_type_fixed_footprint(b, ty) {
        report_unsupported(b, span, "cannot store non-fixed-footprint type through buffer view")
        return false
    }
    return buffer_store_value(ctx, info, info.buffer_offset, value, ty, span)
}

compile_buffer_view_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    buffer: ir.Expr_Handle,
    offset: ir.Expr_Handle,
    size: ir.Expr_Handle,
    has_size: bool,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    span := b.m.expressions[int(handle)].span
    buffer_id := compile_expr(ctx, buffer)
    if b.failed {
        return 0
    }
    root := ptr_info_for_expr(ctx, buffer, buffer_id)
    if root.buffer_kind != .Root {
        report_unsupported(b, span, "bufferView operand must be a pointer to a buffer")
        return 0
    }
    offset_id := compile_expr(ctx, offset)
    if b.failed {
        return 0
    }
    offset_ty := b.m.expressions[int(offset)].ty
    offset_u32 := convert_expr_to_u32_scalar(ctx, offset_id, offset_ty)
    if b.failed {
        return 0
    }
    size_u32: u32
    if has_size {
        size_id := compile_expr(ctx, size)
        if b.failed {
            return 0
        }
        size_ty := b.m.expressions[int(size)].ty
        size_u32 = convert_expr_to_u32_scalar(ctx, size_id, size_ty)
        if b.failed {
            return 0
        }
    }
    root_len := buffer_root_length_bytes(ctx, root, span)
    if b.failed {
        return 0
    }
    ptr_ty, is_ptr := ir.type_get(b.m, result_ty).inner.(ir.Pointer_Type)
    if !is_ptr {
        report_error(b, span, "bufferView result is not a pointer type")
        return 0
    }
    info := Ptr_Info {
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
        buffer_local_offset    = u32_constant(b, 0),
        buffer_view_size       = size_u32,
        buffer_has_size        = has_size,
        buffer_pointee_ty      = ptr_ty.base,
        buffer_has_root_global = root.buffer_has_root_global,
        buffer_root_global     = root.buffer_root_global,
    }
    ctx.ptr_infos[handle] = info
    return 0
}

compile_buffer_view_ptr_access :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    base_info: Ptr_Info,
    base_ir_ty: ir.Type_Handle,
    has_const: bool,
    const_index: int,
    index_expr: ir.Expr_Handle,
    span: d.Span,
) -> u32 {
    b := ctx.b
    delta: u32
    #partial switch inner in ir.type_get(b.m, base_ir_ty).inner {
    case ir.Struct_Type:
        if !has_const {
            report_unsupported(b, span, "dynamic struct member access through buffer view")
            return 0
        }
        if const_index < 0 || const_index >= len(inner.members) {
            report_error(b, span, "struct member index out of range in buffer view access")
            return 0
        }
        delta = u32_constant(b, inner.members[const_index].offset)
    case ir.Array_Type:
        base_size, base_align := buffer_type_size_align(b, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = buffer_round_up(base_size, base_align)
        }
        if has_const {
            delta = u32_constant(b, u32(const_index) * stride)
        } else {
            idx_id := compile_expr(ctx, index_expr)
            if b.failed {
                return 0
            }
            idx_u32 := convert_expr_to_u32_scalar(ctx, idx_id, b.m.expressions[int(index_expr)].ty)
            if b.failed {
                return 0
            }
            delta = buffer_u32_mul_const(ctx, idx_u32, stride)
        }
    case ir.Matrix_Type:
        col_stride := matrix_column_stride(inner)
        if has_const {
            delta = u32_constant(b, u32(const_index) * col_stride)
        } else {
            idx_id := compile_expr(ctx, index_expr)
            if b.failed {
                return 0
            }
            idx_u32 := convert_expr_to_u32_scalar(ctx, idx_id, b.m.expressions[int(index_expr)].ty)
            if b.failed {
                return 0
            }
            delta = buffer_u32_mul_const(ctx, idx_u32, col_stride)
        }
    case ir.Vector_Type:
        elem_size := ir.scalar_kind_size(inner.scalar)
        if has_const {
            delta = u32_constant(b, u32(const_index) * elem_size)
        } else {
            idx_id := compile_expr(ctx, index_expr)
            if b.failed {
                return 0
            }
            idx_u32 := convert_expr_to_u32_scalar(ctx, idx_id, b.m.expressions[int(index_expr)].ty)
            if b.failed {
                return 0
            }
            delta = buffer_u32_mul_const(ctx, idx_u32, elem_size)
        }
    case:
        report_unsupported(b, span, "unsupported buffer view pointer access")
        return 0
    }
    info := base_info
    info.ptr_id = 0
    info.base_spirv_id = 0
    info.memory_object = false
    info.buffer_kind = .View
    info.buffer_offset = buffer_u32_add(ctx, base_info.buffer_offset, delta)
    info.buffer_local_offset = buffer_u32_add(ctx, base_info.buffer_local_offset, delta)
    ctx.ptr_infos[handle] = info
    return 0
}

compile_buffer_view_array_length :: proc(
    ctx: ^Func_Ctx,
    info: Ptr_Info,
    stride: u32,
    span: d.Span,
) -> u32 {
    b := ctx.b
    if stride == 0 {
        report_error(b, span, "runtime array has zero stride in buffer view")
        return u32_constant(b, 0)
    }
    u32_ty := scalar_type_id(b, .U32)
    remaining: u32
    if info.buffer_has_size {
        if info.buffer_view_size == 0 {
            report_error(b, span, "bufferArrayView has no size expression")
            return u32_constant(b, 0)
        }
        remaining = new_id(b)
        fctx_emit_typed(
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
            root_len = buffer_root_length_bytes(ctx, info, span)
            if b.failed {
                return u32_constant(b, 0)
            }
        }
        remaining = new_id(b)
        fctx_emit_typed(ctx, Op_ISub, u32_ty, remaining, root_len, info.buffer_offset)
    }
    out := new_id(b)
    fctx_emit_typed(ctx, Op_UDiv, u32_ty, out, remaining, u32_constant(b, stride))
    return out
}


buffer_array_stride :: proc(b: ^Module, arr: ir.Array_Type) -> u32 {
    if arr.stride != 0 {
        return arr.stride
    }
    base_size, base_align := buffer_type_size_align(b, arr.base)
    return buffer_round_up(base_size, base_align)
}

compile_buffer_length_expr :: proc(
    ctx: ^Func_Ctx,
    buffer: ir.Expr_Handle,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    _ = result_ty
    if int(buffer) >= len(b.m.expressions) {
        return u32_constant(b, 0)
    }
    span := b.m.expressions[int(buffer)].span
    ptr_id := compile_expr(ctx, buffer)
    if b.failed {
        return 0
    }
    info := ptr_info_for_expr(ctx, buffer, ptr_id)
    if info.buffer_kind == .View {
        report_error(b, span, "bufferLength operand is a buffer view, not a buffer")
        return u32_constant(b, 0)
    }
    if info.buffer_kind != .Root {
        report_unsupported(b, span, "bufferLength operand does not reference a buffer")
        return u32_constant(b, 0)
    }
    return buffer_root_length_bytes(ctx, info, span)
}
