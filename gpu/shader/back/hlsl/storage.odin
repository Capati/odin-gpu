package hlslgen

import "core:fmt"
import "core:strings"

import ir "../../ir"

Storage_Base_Info :: struct {
    buf_name:   string,
    has_global: bool,
    global:     ir.Global_Handle,
    is_param:   bool,
    access:     ir.Access_Mode,
}

storage_pointer_base :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
) -> (
    info: Storage_Base_Info,
    ok: bool,
) {
    if int(handle) >= len(e.m.expressions) {
        return {}, false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        if int(kind.global) < len(e.m.globals) {
            g := &e.m.globals[int(kind.global)]
            if g.address_space == .Storage {
                name, has_name := e.global_names[kind.global]
                if !has_name {
                    name = ensure_global_name(e, kind.global)
                }
                return Storage_Base_Info {
                        buf_name   = name,
                        has_global = true,
                        global     = kind.global,
                        access     = g.access,
                    }, true
            }
        }
    case ir.Expr_Function_Argument:
        ptr, is_ptr := ir.type_get(e.m, expr.ty).inner.(ir.Pointer_Type)
        if is_ptr && ptr.address_space == .Storage {
            idx := int(kind.index)
            if idx < len(e.cur_storage_buf_names) && len(e.cur_storage_buf_names[idx]) > 0 {
                return Storage_Base_Info {
                        buf_name = e.cur_storage_buf_names[idx],
                        is_param = true,
                        access   = ptr.access,
                    }, true
            }
        }
    case ir.Expr_Access:
        return storage_pointer_base(e, kind.base)
    case ir.Expr_Access_Index:
        return storage_pointer_base(e, kind.base)
    case ir.Expr_Load:
        return storage_pointer_base(e, kind.pointer)
    }
    return {}, false
}

write_storage_offset_into :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        strings.write_string(sb, "0u")
        return true
    case ir.Expr_Function_Argument:
        idx := int(kind.index)
        if idx < len(e.cur_storage_off_names) && len(e.cur_storage_off_names[idx]) > 0 {
            strings.write_string(sb, e.cur_storage_off_names[idx])
            return true
        }
        return false
    case ir.Expr_Load:
        return write_storage_offset_into(e, kind.pointer)
    case ir.Expr_Access:
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir.type_get(e.m, base_expr.ty).inner.(ir.Pointer_Type)
        if !is_ptr {
            return false
        }
        st, is_struct := ir.type_get(e.m, ptr.base).inner.(ir.Struct_Type)
        if !is_struct || int(kind.index) >= len(st.members) {
            return false
        }
        strings.write_byte(sb, '(')
        if !write_storage_offset_into(e, kind.base) {
            return false
        }
        fmt.sbprintf(sb, " + %du)", st.members[int(kind.index)].offset)
        return true
    case ir.Expr_Access_Index:
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir.type_get(e.m, base_expr.ty).inner.(ir.Pointer_Type)
        if !is_ptr {
            return false
        }
        stride: u32 = 0
        #partial switch base_inner in ir.type_get(e.m, ptr.base).inner {
        case ir.Array_Type:
            stride = base_inner.stride
            if stride == 0 {
                stride = storage_fallback_stride(e, base_inner.base)
            }
        case ir.Vector_Type:
            stride = scalar_kind_width(base_inner.scalar)
        case ir.Matrix_Type:
            stride = storage_matrix_column_stride(base_inner.rows, base_inner.scalar)
        }
        if stride == 0 {
            return false
        }
        strings.write_byte(sb, '(')
        if !write_storage_offset_into(e, kind.base) {
            return false
        }
        strings.write_string(sb, " + uint(")
        write_expr(e, kind.index)
        fmt.sbprintf(sb, ") * %du)", stride)
        return !e.failed
    }
    return false
}

storage_offset_text :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> (string, bool) {
    temp_sb := strings.builder_make(context.temp_allocator)
    saved_sb := e.sb
    e.sb = &temp_sb
    ok := write_storage_offset_into(e, handle)
    e.sb = saved_sb
    if !ok {
        return "", false
    }
    return strings.to_string(temp_sb), true
}

storage_fallback_stride :: proc(e: ^Emitter, ty: ir.Type_Handle) -> u32 {
    if int(ty) >= len(e.m.types) {
        return 0
    }
    t := ir.type_get(e.m, ty).inner
    #partial switch inner in t {
    case ir.Scalar_Type:
        return scalar_kind_width(inner.kind)
    case ir.Vector_Type:
        return u32(inner.size) * scalar_kind_width(inner.scalar)
    case ir.Matrix_Type:
        return u32(inner.columns) * storage_matrix_column_stride(inner.rows, inner.scalar)
    case ir.Array_Type:
        return storage_fallback_stride(e, inner.base) * (array_count(e.m, ty) or_else 1)
    case ir.Struct_Type:
        return inner.size
    }
    return 0
}

storage_matrix_column_stride :: proc(rows: u8, scalar: ir.Scalar_Kind = .F32) -> u32 {
    alignment: u32 = rows == 2 ? 2 : 4
    return alignment * scalar_kind_width(scalar)
}

is_dxc_hlsl_target :: proc(e: ^Emitter) -> bool {
    return e.options.compiler != .Fxc && e.options.shader_model >= .V6_0
}

Memory_Load_Target :: enum u8 {
    Storage,
    Immediate,
    Workgroup,
}

write_memory_scalar_load :: proc(
    e: ^Emitter,
    buf_name: string,
    kind: ir.Scalar_Kind,
    offset: string,
    target: Memory_Load_Target,
) {
    sb := e.sb
    if target == .Immediate {
        switch kind {
        case .F32:
            strings.write_string(sb, "asfloat(oda_imm_word(")
            strings.write_string(sb, offset)
            strings.write_string(sb, "))")
        case .I32:
            strings.write_string(sb, "asint(oda_imm_word(")
            strings.write_string(sb, offset)
            strings.write_string(sb, "))")
        case .U32:
            strings.write_string(sb, "oda_imm_word(")
            strings.write_string(sb, offset)
            strings.write_byte(sb, ')')
        case .Bool:
            strings.write_string(sb, "(oda_imm_word(")
            strings.write_string(sb, offset)
            strings.write_string(sb, ") != 0u)")
        case .F16:
            fmt.sbprintf(
                sb,
                "asfloat16(uint16_t((oda_imm_word(%s) >> ((%s) & 3u) * 8u) & 0xFFFFu))",
                offset,
                offset,
            )
        case .I64:
            fmt.sbprintf(
                sb,
                "int64_t(uint64_t(oda_imm_word(%s)) | (uint64_t(oda_imm_word((%s) + 4u)) << 32u))",
                offset,
                offset,
            )
        case .U64:
            fmt.sbprintf(
                sb,
                "(uint64_t(oda_imm_word(%s)) | (uint64_t(oda_imm_word((%s) + 4u)) << 32u))",
                offset,
                offset,
            )
        case .F64:
            fmt.sbprintf(sb, "asdouble(oda_imm_word(%s), oda_imm_word((%s) + 4u))", offset, offset)
        }
        return
    }
    if target == .Workgroup {
        // Flat workgroup storage is a raw groupshared uint array. All access
        // sizes are derived from the WGSL layout offset.
        word := fmt.aprintf("((%s) >> 2u)", offset, allocator = context.temp_allocator)
        switch kind {
        case .F32:
            fmt.sbprintf(sb, "asfloat(%s[%s])", buf_name, word)
        case .I32:
            fmt.sbprintf(sb, "asint(%s[%s])", buf_name, word)
        case .U32:
            fmt.sbprintf(sb, "%s[%s]", buf_name, word)
        case .Bool:
            fmt.sbprintf(sb, "(%s[%s] != 0u)", buf_name, word)
        case .F16:
            fmt.sbprintf(
                sb,
                "asfloat16(uint16_t((%s[%s] >> (((%s) & 3u) * 8u)) & 0xFFFFu))",
                buf_name,
                word,
                offset,
            )
        case .F64:
            fmt.sbprintf(sb, "asdouble(%s[%s], %s[(%s) + 1u])", buf_name, word, buf_name, word)
        case .U64:
            fmt.sbprintf(
                sb,
                "(uint64_t(%s[%s]) | (uint64_t(%s[(%s) + 1u]) << 32u))",
                buf_name,
                word,
                buf_name,
                word,
            )
        case .I64:
            fmt.sbprintf(
                sb,
                "int64_t(uint64_t(%s[%s]) | (uint64_t(%s[(%s) + 1u]) << 32u))",
                buf_name,
                word,
                buf_name,
                word,
            )
        }
        return
    }
    if !is_dxc_hlsl_target(e) && scalar_kind_width(kind) != 4 {
        switch kind {
        case .F64:
        // FXC supports double arithmetic and asdouble/asuint; f64 storage is
        // lowered to a raw uint pair instead of a typed Load<double>.
        case .F16, .I64, .U64:
            emit_unsupported(
                e,
                e.ep.span,
                "HLSL storage buffers require DXC for scalar type '%s'",
                scalar_kind_name_text(kind),
            )
            return
        case .Bool, .I32, .U32, .F32:
        }
    }
    switch kind {
    case .F32:
        strings.write_string(sb, "asfloat(")
        strings.write_string(sb, buf_name)
        fmt.sbprintf(sb, ".Load(%s))", offset)
    case .I32:
        strings.write_string(sb, "asint(")
        strings.write_string(sb, buf_name)
        fmt.sbprintf(sb, ".Load(%s))", offset)
    case .U32:
        strings.write_string(sb, buf_name)
        fmt.sbprintf(sb, ".Load(%s)", offset)
    case .Bool:
        strings.write_string(sb, "(")
        strings.write_string(sb, buf_name)
        fmt.sbprintf(sb, ".Load(%s) != 0u)", offset)
    case .F64:
        if is_dxc_hlsl_target(e) {
            strings.write_string(sb, buf_name)
            fmt.sbprintf(sb, ".Load<double>(%s)", offset)
        } else {
            fmt.sbprintf(
                sb,
                "asdouble(%s.Load(%s), %s.Load((%s) + 4u))",
                buf_name,
                offset,
                buf_name,
                offset,
            )
        }
    case .F16, .I64, .U64:
        strings.write_string(sb, buf_name)
        fmt.sbprintf(sb, ".Load<%s>(%s)", scalar_kind_type_name(kind), offset)
    }
}

write_memory_vector_load :: proc(
    e: ^Emitter,
    buf_name: string,
    kind: ir.Scalar_Kind,
    size: u8,
    offset: string,
    target: Memory_Load_Target,
) {
    sb := e.sb
    write_vector_type_name(sb, kind, size)
    strings.write_byte(sb, '(')
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        comp_off := offset
        if i > 0 {
            comp_off = fmt.aprintf(
                "(%s + %du)",
                offset,
                u32(i) * scalar_kind_width(kind),
                allocator = context.temp_allocator,
            )
        }
        write_memory_scalar_load(e, buf_name, kind, comp_off, target)
    }
    strings.write_byte(sb, ')')
}

write_memory_load_value :: proc(
    e: ^Emitter,
    buf_name: string,
    ty: ir.Type_Handle,
    offset: string,
    target: Memory_Load_Target,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir.type_get(e.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        write_memory_scalar_load(e, buf_name, inner.kind, offset, target)
        return true
    case ir.Vector_Type:
        write_memory_vector_load(e, buf_name, inner.scalar, inner.size, offset, target)
        return true
    case ir.Matrix_Type:
        if !write_matrix_type_name(e.sb, inner.columns, inner.rows, inner.scalar) {
            return false
        }
        strings.write_byte(e.sb, '(')
        col_stride := storage_matrix_column_stride(inner.rows, inner.scalar)
        for c in 0 ..< int(inner.columns) {
            if c > 0 {
                strings.write_string(e.sb, ", ")
            }
            col_off := offset
            if c > 0 {
                col_off = fmt.aprintf(
                    "(%s + %du)",
                    offset,
                    u32(c) * col_stride,
                    allocator = context.temp_allocator,
                )
            }
            write_memory_vector_load(e, buf_name, inner.scalar, inner.rows, col_off, target)
        }
        strings.write_byte(e.sb, ')')
        return true
    case ir.Struct_Type:
        if type_contains_runtime_array(e.m, ty) {
            return false
        }
        strings.write_string(e.sb, compose_ctor_name(ty))
        strings.write_byte(e.sb, '(')
        for member, i in inner.members {
            if i > 0 {
                strings.write_string(e.sb, ", ")
            }
            mem_off := offset
            if member.offset != 0 {
                mem_off = fmt.aprintf(
                    "(%s + %du)",
                    offset,
                    member.offset,
                    allocator = context.temp_allocator,
                )
            }
            if !write_memory_load_value(e, buf_name, member.ty, mem_off, target) {
                return false
            }
        }
        strings.write_byte(e.sb, ')')
        return true
    case ir.Array_Type:
        count, ok := array_count(e.m, ty)
        if !ok {
            return false
        }
        strings.write_string(e.sb, compose_ctor_name(ty))
        strings.write_byte(e.sb, '(')
        stride := inner.stride
        if stride == 0 {
            stride = storage_fallback_stride(e, inner.base)
        }
        for i in 0 ..< int(count) {
            if i > 0 {
                strings.write_string(e.sb, ", ")
            }
            elem_off := offset
            if i > 0 {
                elem_off = fmt.aprintf(
                    "(%s + %du)",
                    offset,
                    u32(i) * stride,
                    allocator = context.temp_allocator,
                )
            }
            if !write_memory_load_value(e, buf_name, inner.base, elem_off, target) {
                return false
            }
        }
        strings.write_byte(e.sb, ')')
        return true
    }
    return false
}

write_storage_load_value :: proc(
    e: ^Emitter,
    buf_name: string,
    ty: ir.Type_Handle,
    offset: string,
) -> bool {
    return write_memory_load_value(e, buf_name, ty, offset, .Storage)
}

try_write_storage_load :: proc(
    e: ^Emitter,
    pointer_handle: ir.Expr_Handle,
    result_ty: ir.Type_Handle,
) -> bool {
    if int(result_ty) < len(e.m.types) {
        if _, is_ptr := ir.type_get(e.m, result_ty).inner.(ir.Pointer_Type); is_ptr {
            return false
        }
    }
    base, ok := storage_pointer_base(e, pointer_handle)
    if !ok {
        return false
    }
    offset, off_ok := storage_offset_text(e, pointer_handle)
    if !off_ok {
        return false
    }
    return write_storage_load_value(e, base.buf_name, result_ty, offset)
}

immediate_root_global :: proc(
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
        if int(kind.global) < len(e.m.globals) {
            g := e.m.globals[int(kind.global)]
            if g.address_space == .Immediate {
                return kind.global, true
            }
        }
    case ir.Expr_Access:
        return immediate_root_global(e, kind.base)
    case ir.Expr_Access_Index:
        return immediate_root_global(e, kind.base)
    case ir.Expr_Load:
        return immediate_root_global(e, kind.pointer)
    }
    return {}, false
}

try_write_immediate_load :: proc(
    e: ^Emitter,
    pointer_handle: ir.Expr_Handle,
    result_ty: ir.Type_Handle,
) -> bool {
    if int(result_ty) < len(e.m.types) {
        if _, is_ptr := ir.type_get(e.m, result_ty).inner.(ir.Pointer_Type); is_ptr {
            return false
        }
    }
    if _, ok := immediate_root_global(e, pointer_handle); !ok {
        return false
    }
    offset, off_ok := storage_offset_text(e, pointer_handle)
    if !off_ok {
        return false
    }
    return write_memory_load_value(e, "", result_ty, offset, .Immediate)
}

write_storage_scalar_store :: proc(
    e: ^Emitter,
    buf_name: string,
    kind: ir.Scalar_Kind,
    offset_expr: string,
    value_expr: string,
    indent: int,
) {
    sb := e.sb
    if !is_dxc_hlsl_target(e) && scalar_kind_width(kind) != 4 {
        switch kind {
        case .F64:
        // FXC supports asuint(double, out uint, out uint); store both
        // 32-bit halves through the raw byte-address buffer.
        case .F16, .I64, .U64:
            emit_unsupported(
                e,
                e.ep.span,
                "HLSL storage buffers require DXC for scalar type '%s'",
                scalar_kind_name_text(kind),
            )
            return
        case .Bool, .I32, .U32, .F32:
        }
    }
    if kind == .F64 && !is_dxc_hlsl_target(e) {
        lo := fresh_temp(e, "oda_lo_")
        hi := fresh_temp(e, "oda_hi_")
        strings.write_string(sb, "{\n")
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", lo)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", hi)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "asuint(%s, %s, %s);\n", value_expr, lo, hi)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "%s.Store(%s, %s);\n", buf_name, offset_expr, lo)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "%s.Store((%s) + 4u, %s);\n", buf_name, offset_expr, hi)
        write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return
    }
    if scalar_kind_width(kind) != 4 {
        strings.write_string(sb, buf_name)
        fmt.sbprintf(
            sb,
            ".Store<%s>(%s, %s);\n",
            scalar_kind_type_name(kind),
            offset_expr,
            value_expr,
        )
        return
    }
    strings.write_string(sb, buf_name)
    fmt.sbprintf(sb, ".Store(%s, ", offset_expr)
    switch kind {
    case .F32:
        fmt.sbprintf(sb, "asuint(%s)", value_expr)
    case .I32:
        fmt.sbprintf(sb, "asuint(%s)", value_expr)
    case .U32:
        strings.write_string(sb, value_expr)
    case .Bool:
        fmt.sbprintf(sb, "((%s) ? 1u : 0u)", value_expr)
    case .F16, .I64, .U64, .F64:
        strings.write_string(sb, "0u")
    }
    strings.write_string(sb, ");\n")
}

emit_storage_store_value :: proc(
    e: ^Emitter,
    buf_name: string,
    ty: ir.Type_Handle,
    value_expr: string,
    offset_expr: string,
    indent: int,
) -> bool {
    sb := e.sb
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir.type_get(e.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        write_indent_n(sb, indent)
        write_storage_scalar_store(e, buf_name, inner.kind, offset_expr, value_expr, indent)
        return true
    case ir.Vector_Type:
        components := [4]u8{'x', 'y', 'z', 'w'}
        for i in 0 ..< int(inner.size) {
            comp_val := fmt.aprintf(
                "%s.%c",
                value_expr,
                components[i],
                allocator = context.temp_allocator,
            )
            comp_off := offset_expr
            if i > 0 {
                comp_off = fmt.aprintf(
                    "(%s + %du)",
                    offset_expr,
                    u32(i) * scalar_kind_width(inner.scalar),
                    allocator = context.temp_allocator,
                )
            }
            write_indent_n(sb, indent)
            write_storage_scalar_store(e, buf_name, inner.scalar, comp_off, comp_val, indent)
        }
        return true
    case ir.Matrix_Type:
        components := [4]u8{'x', 'y', 'z', 'w'}
        col_stride := storage_matrix_column_stride(inner.rows, inner.scalar)
        for c in 0 ..< int(inner.columns) {
            for r in 0 ..< int(inner.rows) {
                comp_val := fmt.aprintf(
                    "(%s)[%d].%c",
                    value_expr,
                    c,
                    components[r],
                    allocator = context.temp_allocator,
                )
                comp_off := fmt.aprintf(
                    "(%s + %du)",
                    offset_expr,
                    u32(c) * col_stride + u32(r) * scalar_kind_width(inner.scalar),
                    allocator = context.temp_allocator,
                )
                write_indent_n(sb, indent)
                write_storage_scalar_store(e, buf_name, inner.scalar, comp_off, comp_val, indent)
            }
        }
        return true
    case ir.Struct_Type:
        if type_contains_runtime_array(e.m, ty) {
            return false
        }
        for member, i in inner.members {
            child := fmt.aprintf(
                "%s.%s",
                value_expr,
                struct_field_name(e, ty, i),
                allocator = context.temp_allocator,
            )
            child_off := offset_expr
            if member.offset != 0 {
                child_off = fmt.aprintf(
                    "(%s + %du)",
                    offset_expr,
                    member.offset,
                    allocator = context.temp_allocator,
                )
            }
            if !emit_storage_store_value(e, buf_name, member.ty, child, child_off, indent) {
                return false
            }
        }
        return true
    case ir.Array_Type:
        count, ok := array_count(e.m, ty)
        if !ok {
            return false
        }
        stride := inner.stride
        if stride == 0 {
            stride = storage_fallback_stride(e, inner.base)
        }
        for i in 0 ..< int(count) {
            child := fmt.aprintf("%s[%d]", value_expr, i, allocator = context.temp_allocator)
            child_off := offset_expr
            if i > 0 {
                child_off = fmt.aprintf(
                    "(%s + %du)",
                    offset_expr,
                    u32(i) * stride,
                    allocator = context.temp_allocator,
                )
            }
            if !emit_storage_store_value(e, buf_name, inner.base, child, child_off, indent) {
                return false
            }
        }
        return true
    }
    return false
}

try_emit_storage_store :: proc(
    e: ^Emitter,
    pointer_handle: ir.Expr_Handle,
    value_handle: ir.Expr_Handle,
    indent: int,
) -> bool {
    base, ok := storage_pointer_base(e, pointer_handle)
    if !ok {
        return false
    }
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    pointer_expr := &e.m.expressions[int(pointer_handle)]
    ptr, is_ptr := ir.type_get(e.m, pointer_expr.ty).inner.(ir.Pointer_Type)
    if !is_ptr {
        return false
    }
    if base.has_global {
        g := &e.m.globals[int(base.global)]
        if g.access == .Read {
            emit_error(e, pointer_expr.span, "store to a read-only storage buffer")
            return true
        }
    } else if ptr.access == .Read {
        emit_error(e, pointer_expr.span, "store to a read-only storage pointer")
        return true
    }
    offset, off_ok := storage_offset_text(e, pointer_handle)
    if !off_ok {
        return false
    }
    buf_name := base.buf_name
    sb := e.sb
    write_indent_n(sb, indent)
    strings.write_string(sb, "{\n")
    off_temp := fresh_temp(e, "oda_soff_")
    write_indent_n(sb, indent + 1)
    fmt.sbprintf(sb, "uint %s = %s;\n", off_temp, offset)
    val_temp := fresh_temp(e, "oda_sval_")
    write_indent_n(sb, indent + 1)
    if !write_type_decl(e, sb, ptr.base, val_temp) {
        return false
    }
    strings.write_string(sb, " = ")
    write_expr(e, value_handle)
    strings.write_string(sb, ";\n")
    if e.failed {
        return false
    }
    if !emit_storage_store_value(e, buf_name, ptr.base, val_temp, off_temp, indent + 1) {
        return false
    }
    write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

pointer_expression_space :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> (ir.Address_Space, bool) {
    if int(handle) >= len(e.m.expressions) {
        return .Function, false
    }
    expr := &e.m.expressions[int(handle)]
    ptr, is_ptr := ir.type_get(e.m, expr.ty).inner.(ir.Pointer_Type)
    if !is_ptr {
        return .Function, false
    }
    return ptr.address_space, true
}

// Flat workgroup memory uses a single groupshared uint array; pointer values
// are byte offsets into that array.
write_workgroup_offset_into :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        offset, ok := e.workgroup_offsets[kind.global]
        if !ok {
            return false
        }
        fmt.sbprintf(sb, "%du", offset)
        return true
    case ir.Expr_Function_Argument:
        idx := int(kind.index)
        if idx < len(e.cur_workgroup_off_names) && len(e.cur_workgroup_off_names[idx]) > 0 {
            strings.write_string(sb, e.cur_workgroup_off_names[idx])
            return true
        }
        return false
    case ir.Expr_Load:
        return write_workgroup_offset_into(e, kind.pointer)
    case ir.Expr_Access:
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir.type_get(e.m, base_expr.ty).inner.(ir.Pointer_Type)
        if !is_ptr {
            return false
        }
        st, is_struct := ir.type_get(e.m, ptr.base).inner.(ir.Struct_Type)
        if !is_struct || int(kind.index) >= len(st.members) {
            return false
        }
        strings.write_byte(sb, '(')
        if !write_workgroup_offset_into(e, kind.base) {
            return false
        }
        fmt.sbprintf(sb, " + %du)", st.members[int(kind.index)].offset)
        return true
    case ir.Expr_Access_Index:
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir.type_get(e.m, base_expr.ty).inner.(ir.Pointer_Type)
        if !is_ptr {
            return false
        }
        stride: u32 = 0
        #partial switch base_inner in ir.type_get(e.m, ptr.base).inner {
        case ir.Array_Type:
            stride = base_inner.stride
            if stride == 0 {
                stride = storage_fallback_stride(e, base_inner.base)
            }
        case ir.Vector_Type:
            stride = scalar_kind_width(base_inner.scalar)
        case ir.Matrix_Type:
            stride = storage_matrix_column_stride(base_inner.rows, base_inner.scalar)
        }
        if stride == 0 {
            return false
        }
        limit := indexable_container_length(e, ptr.base)
        restrict := pointer_index_needs_restriction(e, kind.base, ptr.address_space)
        strings.write_byte(sb, '(')
        if !write_workgroup_offset_into(e, kind.base) {
            return false
        }
        strings.write_string(sb, " + (")
        if restrict && limit > 0 {
            strings.write_string(sb, "min(uint(")
            write_expr(e, kind.index)
            fmt.sbprintf(sb, "), %du)", limit - 1)
        } else {
            strings.write_string(sb, "uint(")
            write_expr(e, kind.index)
            strings.write_byte(sb, ')')
        }
        fmt.sbprintf(sb, " * %du))", stride)
        return !e.failed
    }
    return false
}

workgroup_offset_text :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> (string, bool) {
    temp_sb := strings.builder_make(context.temp_allocator)
    saved_sb := e.sb
    e.sb = &temp_sb
    ok := write_workgroup_offset_into(e, handle)
    e.sb = saved_sb
    if !ok {
        return "", false
    }
    return strings.to_string(temp_sb), true
}

write_workgroup_load_value :: proc(e: ^Emitter, ty: ir.Type_Handle, offset: string) -> bool {
    return write_memory_load_value(e, "oda_wg_mem", ty, offset, .Workgroup)
}

try_write_workgroup_load :: proc(
    e: ^Emitter,
    pointer_handle: ir.Expr_Handle,
    result_ty: ir.Type_Handle,
) -> bool {
    if !e.workgroup_flat {
        return false
    }
    space, is_ptr := pointer_expression_space(e, pointer_handle)
    if !is_ptr || space != .Work_Group {
        return false
    }
    if int(result_ty) < len(e.m.types) {
        if _, result_is_ptr := ir.type_get(e.m, result_ty).inner.(ir.Pointer_Type); result_is_ptr {
            return false
        }
    }
    offset, ok := workgroup_offset_text(e, pointer_handle)
    if !ok {
        emit_unsupported(
            e,
            e.ep.span,
            "HLSL cannot compute the workgroup memory offset for this load",
        )
        return true
    }
    if !write_workgroup_load_value(e, result_ty, offset) {
        emit_unsupported(e, e.ep.span, "HLSL cannot load this type from workgroup memory")
    }
    return true
}

write_workgroup_scalar_store :: proc(
    e: ^Emitter,
    kind: ir.Scalar_Kind,
    offset_expr: string,
    value_expr: string,
    indent: int,
) {
    sb := e.sb
    word := fmt.aprintf("((%s) >> 2u)", offset_expr, allocator = context.temp_allocator)
    switch kind {
    case .F32, .I32:
        fmt.sbprintf(sb, "oda_wg_mem[%s] = asuint(%s);\n", word, value_expr)
    case .U32:
        fmt.sbprintf(sb, "oda_wg_mem[%s] = %s;\n", word, value_expr)
    case .Bool:
        fmt.sbprintf(sb, "oda_wg_mem[%s] = (%s) ? 1u : 0u;\n", word, value_expr)
    case .F64:
        lo := fresh_temp(e, "oda_lo_")
        hi := fresh_temp(e, "oda_hi_")
        strings.write_string(sb, "{\n")
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", lo)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", hi)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "asuint(%s, %s, %s);\n", value_expr, lo, hi)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "oda_wg_mem[%s] = %s;\n", word, lo)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "oda_wg_mem[(%s) + 1u] = %s;\n", word, hi)
        write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
    case .U64, .I64:
        bits := fresh_temp(e, "oda_u64_")
        strings.write_string(sb, "{\n")
        write_indent_n(sb, indent + 1)
        if kind == .U64 {
            fmt.sbprintf(sb, "uint64_t %s = %s;\n", bits, value_expr)
        } else {
            fmt.sbprintf(sb, "uint64_t %s = uint64_t(%s);\n", bits, value_expr)
        }
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "oda_wg_mem[%s] = uint(%s);\n", word, bits)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "oda_wg_mem[(%s) + 1u] = uint(%s >> 32u);\n", word, bits)
        write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
    case .F16:
        wi := fresh_temp(e, "oda_w16_w_")
        sh := fresh_temp(e, "oda_w16_s_")
        mask := fresh_temp(e, "oda_w16_m_")
        strings.write_string(sb, "{\n")
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = %s;\n", wi, word)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = ((%s) & 3u) * 8u;\n", sh, offset_expr)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0xFFFFu << %s;\n", mask, sh)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(
            sb,
            "oda_wg_mem[%s] = (oda_wg_mem[%s] & ~%s) | ((uint(asuint16(%s)) << %s) & %s);\n",
            wi,
            wi,
            mask,
            value_expr,
            sh,
            mask,
        )
        write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
    }
}

emit_workgroup_store_value :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    value_expr: string,
    offset_expr: string,
    indent: int,
) -> bool {
    sb := e.sb
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir.type_get(e.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        write_indent_n(sb, indent)
        write_workgroup_scalar_store(e, inner.kind, offset_expr, value_expr, indent)
        return true
    case ir.Vector_Type:
        components := [4]u8{'x', 'y', 'z', 'w'}
        for i in 0 ..< int(inner.size) {
            comp_val := fmt.aprintf(
                "%s.%c",
                value_expr,
                components[i],
                allocator = context.temp_allocator,
            )
            comp_off := offset_expr
            if i > 0 {
                comp_off = fmt.aprintf(
                    "(%s + %du)",
                    offset_expr,
                    u32(i) * scalar_kind_width(inner.scalar),
                    allocator = context.temp_allocator,
                )
            }
            write_indent_n(sb, indent)
            write_workgroup_scalar_store(e, inner.scalar, comp_off, comp_val, indent)
        }
        return true
    case ir.Matrix_Type:
        components := [4]u8{'x', 'y', 'z', 'w'}
        col_stride := storage_matrix_column_stride(inner.rows, inner.scalar)
        for c in 0 ..< int(inner.columns) {
            for r in 0 ..< int(inner.rows) {
                comp_val := fmt.aprintf(
                    "(%s)[%d].%c",
                    value_expr,
                    c,
                    components[r],
                    allocator = context.temp_allocator,
                )
                comp_off := fmt.aprintf(
                    "(%s + %du)",
                    offset_expr,
                    u32(c) * col_stride + u32(r) * scalar_kind_width(inner.scalar),
                    allocator = context.temp_allocator,
                )
                write_indent_n(sb, indent)
                write_workgroup_scalar_store(e, inner.scalar, comp_off, comp_val, indent)
            }
        }
        return true
    case ir.Struct_Type:
        if type_contains_runtime_array(e.m, ty) {
            return false
        }
        for member, i in inner.members {
            child := fmt.aprintf(
                "%s.%s",
                value_expr,
                struct_field_name(e, ty, i),
                allocator = context.temp_allocator,
            )
            child_off := offset_expr
            if member.offset != 0 {
                child_off = fmt.aprintf(
                    "(%s + %du)",
                    offset_expr,
                    member.offset,
                    allocator = context.temp_allocator,
                )
            }
            if !emit_workgroup_store_value(e, member.ty, child, child_off, indent) {
                return false
            }
        }
        return true
    case ir.Array_Type:
        count, ok := array_count(e.m, ty)
        if !ok {
            return false
        }
        stride := inner.stride
        if stride == 0 {
            stride = storage_fallback_stride(e, inner.base)
        }
        for i in 0 ..< int(count) {
            child := fmt.aprintf("%s[%d]", value_expr, i, allocator = context.temp_allocator)
            child_off := offset_expr
            if i > 0 {
                child_off = fmt.aprintf(
                    "(%s + %du)",
                    offset_expr,
                    u32(i) * stride,
                    allocator = context.temp_allocator,
                )
            }
            if !emit_workgroup_store_value(e, inner.base, child, child_off, indent) {
                return false
            }
        }
        return true
    }
    return false
}

try_emit_workgroup_store :: proc(
    e: ^Emitter,
    pointer_handle: ir.Expr_Handle,
    value_handle: ir.Expr_Handle,
    indent: int,
) -> bool {
    if !e.workgroup_flat {
        return false
    }
    space, is_ptr := pointer_expression_space(e, pointer_handle)
    if !is_ptr || space != .Work_Group {
        return false
    }
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    pointer_expr := &e.m.expressions[int(pointer_handle)]
    ptr, ok := ir.type_get(e.m, pointer_expr.ty).inner.(ir.Pointer_Type)
    if !ok {
        return false
    }
    if ptr.access == .Read {
        emit_error(e, pointer_expr.span, "store to a read-only workgroup pointer")
        return true
    }
    offset, off_ok := workgroup_offset_text(e, pointer_handle)
    if !off_ok {
        emit_unsupported(
            e,
            pointer_expr.span,
            "HLSL cannot compute the workgroup memory offset for this store",
        )
        return true
    }
    sb := e.sb
    write_indent_n(sb, indent)
    strings.write_string(sb, "{\n")
    off_temp := fresh_temp(e, "oda_woff_")
    write_indent_n(sb, indent + 1)
    fmt.sbprintf(sb, "uint %s = %s;\n", off_temp, offset)
    val_temp := fresh_temp(e, "oda_wval_")
    write_indent_n(sb, indent + 1)
    if !write_type_decl(e, sb, ptr.base, val_temp) {
        return true
    }
    strings.write_string(sb, " = ")
    write_expr(e, value_handle)
    strings.write_string(sb, ";\n")
    if e.failed {
        return true
    }
    if !emit_workgroup_store_value(e, ptr.base, val_temp, off_temp, indent + 1) {
        emit_unsupported(e, pointer_expr.span, "HLSL cannot store this type to workgroup memory")
    }
    write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}
