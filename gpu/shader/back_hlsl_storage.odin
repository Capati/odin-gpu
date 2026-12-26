package shader
import "core:fmt"
import "core:strings"

/*
Buffer, immediate and workgroup memory accesses for the HLSL backend.

HLSL has no addressable memory other than groupshared variables, so every WGSL
pointer that is not a plain local is lowered to a byte offset:

- a storage buffer becomes a `ByteAddressBuffer` (or `RWByteAddressBuffer`),
  passed as a buffer plus `uint` offset pair when it travels through a
  function parameter;
- an immediate block becomes word reads through the internal constants buffer;
- workgroup memory becomes a single `groupshared uint oda_wg_mem[]` array whose
  indices are byte offsets shifted right by two.

The load and store helpers here render WGSL values into HLSL scalar load and
store sequences at the WGSL layout offsets of the IR, which keeps the byte
addressing correct for aggregates, vectors and matrices while the scalar kind
decides how each word is widened.
*/

/*
Describes the storage buffer a pointer expression roots in.

Note:

- `is_param` and `access` record the shape of the pointer, while
  `buf_name` is the HLSL buffer identifier the offset is applied to.
*/
Hlsl_Storage_Base_Info :: struct {
    // HLSL name of the ByteAddressBuffer or RWByteAddressBuffer.
    buf_name:   string,
    // True when the pointer roots at a module-scope storage buffer.
    has_global: bool,
    // Handle of the root storage global; only set with `has_global`.
    global:     Ir_Global_Handle,
    // True when the pointer arrives as a function parameter.
    is_param:   bool,
    // Access mode of the buffer or pointer being addressed.
    access:     Ir_Access_Mode,
}

/*
Resolves the storage buffer a pointer expression addresses.

Inputs:

- `e`: emitter holding the module and the current function variant names.
- `handle`: pointer, member access, index or load expression.

Returns:

- The buffer the pointer roots in and true, or `{}` and false when the
  expression does not address storage memory.
*/
hlsl_storage_pointer_base :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
) -> (
    info: Hlsl_Storage_Base_Info,
    ok: bool,
) {
    if int(handle) >= len(e.m.expressions) {
        return {}, false
    }
    expr := &e.m.expressions[int(handle)]
    // The buffer is found by walking down to the global or to the function
    // parameter the pointer roots in.
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        if int(kind.global) < len(e.m.globals) {
            g := &e.m.globals[int(kind.global)]
            if g.address_space == .Storage {
                name, has_name := e.global_names[kind.global]
                if !has_name {
                    name = hlsl_ensure_global_name(e, kind.global)
                }
                return Hlsl_Storage_Base_Info {
                        buf_name   = name,
                        has_global = true,
                        global     = kind.global,
                        access     = g.access,
                    }, true
            }
        }
    case Ir_Expr_Function_Argument:
        ptr, is_ptr := ir_type_get(e.m, expr.ty).inner.(Ir_Pointer_Type)
        if is_ptr && ptr.address_space == .Storage {
            idx := int(kind.index)
            if idx < len(e.cur_storage_buf_names) && len(e.cur_storage_buf_names[idx]) > 0 {
                return Hlsl_Storage_Base_Info {
                        buf_name = e.cur_storage_buf_names[idx],
                        is_param = true,
                        access   = ptr.access,
                    }, true
            }
        }
    case Ir_Expr_Access:
        return hlsl_storage_pointer_base(e, kind.base)
    case Ir_Expr_Access_Index:
        return hlsl_storage_pointer_base(e, kind.base)
    case Ir_Expr_Load:
        return hlsl_storage_pointer_base(e, kind.pointer)
    }
    return {}, false
}

/*
Writes the byte offset of a storage pointer expression.

Inputs:

- `e`: emitter holding the module.
- `handle`: pointer expression to address.

Returns:

- True when every step of the pointer chain could be expressed, false when a
  container, stride or member offset is unknown.
*/
hlsl_write_storage_offset_into :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    // Offsets are summed in bytes, starting from the buffer base.
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        strings.write_string(sb, "0u")
        return true
    case Ir_Expr_Function_Argument:
        idx := int(kind.index)
        if idx < len(e.cur_storage_off_names) && len(e.cur_storage_off_names[idx]) > 0 {
            strings.write_string(sb, e.cur_storage_off_names[idx])
            return true
        }
        return false
    case Ir_Expr_Load:
        return hlsl_write_storage_offset_into(e, kind.pointer)
    case Ir_Expr_Access:
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir_type_get(e.m, base_expr.ty).inner.(Ir_Pointer_Type)
        if !is_ptr {
            return false
        }
        st, is_struct := ir_type_get(e.m, ptr.base).inner.(Ir_Struct_Type)
        if !is_struct || int(kind.index) >= len(st.members) {
            return false
        }
        strings.write_byte(sb, '(')
        if !hlsl_write_storage_offset_into(e, kind.base) {
            return false
        }
        fmt.sbprintf(sb, " + %du)", st.members[int(kind.index)].offset)
        return true
    case Ir_Expr_Access_Index:
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir_type_get(e.m, base_expr.ty).inner.(Ir_Pointer_Type)
        if !is_ptr {
            return false
        }
        stride: u32 = 0
        #partial switch base_inner in ir_type_get(e.m, ptr.base).inner {
        case Ir_Array_Type:
            stride = base_inner.stride
            if stride == 0 {
                stride = hlsl_storage_fallback_stride(e, base_inner.base)
            }
        case Ir_Vector_Type:
            stride = hlsl_scalar_kind_width(base_inner.scalar)
        case Ir_Matrix_Type:
            stride = hlsl_storage_matrix_column_stride(base_inner.rows, base_inner.scalar)
        }
        if stride == 0 {
            return false
        }
        strings.write_byte(sb, '(')
        if !hlsl_write_storage_offset_into(e, kind.base) {
            return false
        }
        strings.write_string(sb, " + uint(")
        hlsl_write_expr(e, kind.index)
        fmt.sbprintf(sb, ") * %du)", stride)
        return !e.failed
    }
    return false
}

/*
Returns the byte offset of a storage pointer as text.

Inputs:

- `e`: emitter holding the module.
- `handle`: pointer expression to address.

Returns:

- The offset expression and true, or an empty string and false when the pointer
  chain cannot be expressed.

Note:

- The expression is rendered into a scratch builder so callers can splice
  it into the middle of a statement.
*/
hlsl_storage_offset_text :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle) -> (string, bool) {
    // Render into a scratch builder and restore the emitter's builder after.
    temp_sb := strings.builder_make(context.temp_allocator)
    saved_sb := e.sb
    e.sb = &temp_sb
    ok := hlsl_write_storage_offset_into(e, handle)
    e.sb = saved_sb
    if !ok {
        return "", false
    }
    return strings.to_string(temp_sb), true
}

/*
Computes the element stride of an array whose stride was not recorded.

Inputs:

- `e`: emitter holding the module.
- `ty`: element type of the array.

Returns:

- The element size in bytes, or 0 when the type is unknown or unsupported.
*/
hlsl_storage_fallback_stride :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) -> u32 {
    if int(ty) >= len(e.m.types) {
        return 0
    }
    t := ir_type_get(e.m, ty).inner
    // Fallback used when lowering did not record an explicit array stride.
    #partial switch inner in t {
    case Ir_Scalar_Type:
        return hlsl_scalar_kind_width(inner.kind)
    case Ir_Vector_Type:
        return u32(inner.size) * hlsl_scalar_kind_width(inner.scalar)
    case Ir_Matrix_Type:
        return u32(inner.columns) * hlsl_storage_matrix_column_stride(inner.rows, inner.scalar)
    case Ir_Array_Type:
        return hlsl_storage_fallback_stride(e, inner.base) * (hlsl_array_count(e.m, ty) or_else 1)
    case Ir_Struct_Type:
        return inner.size
    }
    return 0
}

/*
Returns the byte stride between the columns of a matrix in storage layout.

Inputs:

- `rows`: row count of the matrix, which decides the column alignment.
- `scalar`: element scalar kind, defaulting to f32.

Returns:

- The column stride in bytes: every column is aligned to a 2- or 4-component
  vector boundary, which is what std430 requires and what the HLSL generated
  code walks.
*/
hlsl_storage_matrix_column_stride :: proc(rows: u8, scalar: Ir_Scalar_Kind = .F32) -> u32 {
    // A two-row column aligns to two components, a taller one to four.
    alignment: u32 = rows == 2 ? 2 : 4
    return alignment * hlsl_scalar_kind_width(scalar)
}

/*
Reports whether the selected target needs DXC style HLSL.

Inputs:

- `e`: emitter holding the compile options.

Returns:

- True when a DXC compiler was selected with shader model 6.0 or newer. FXC and
  shader model 5.x cannot express 16- and 64-bit scalar storage loads.
*/
hlsl_is_dxc_hlsl_target :: proc(e: ^Hlsl_Emitter) -> bool {
    // FXC and shader model 5.x cannot express the wider buffer loads.
    return e.options.compiler != .Fxc && e.options.shader_model >= .V6_0
}

/*
Memory space a scalar load is generated for.

Note:

- Each space needs a different HLSL load spelling, but all of them produce
  the same scalar value type.
*/
Hlsl_Memory_Load_Target :: enum u8 {
    // Byte-addressed storage buffer.
    Storage,
    // Word-addressed component of the internal constants buffer.
    Immediate,
    // Flat groupshared word array.
    Workgroup,
}

/*
Writes a load of one scalar from memory.

Inputs:

- `e`: emitter holding the compile options and diagnostic sink.
- `buf_name`: buffer, word-array or empty name depending on `target`.
- `kind`: scalar kind being loaded.
- `offset`: byte offset expression, already formatted.
- `target`: memory space the load is generated for.

Note:

- 16- and 64-bit scalars are built from 32-bit words unless the target can
  load them natively, and FXC rejects the wider kinds with an unsupported feature
  diagnostic.
*/
hlsl_write_memory_scalar_load :: proc(
    e: ^Hlsl_Emitter,
    buf_name: string,
    kind: Ir_Scalar_Kind,
    offset: string,
    target: Hlsl_Memory_Load_Target,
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
    if !hlsl_is_dxc_hlsl_target(e) && hlsl_scalar_kind_width(kind) != 4 {
        switch kind {
        case .F64:
        // FXC supports double arithmetic and asdouble/asuint; f64 storage is
        // lowered to a raw uint pair instead of a typed Load<double>.
        case .F16, .I64, .U64:
            hlsl_emit_unsupported(
                e,
                e.ep.span,
                "HLSL storage buffers require DXC for scalar type '%s'",
                hlsl_scalar_kind_name_text(kind),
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
        if hlsl_is_dxc_hlsl_target(e) {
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
        fmt.sbprintf(sb, ".Load<%s>(%s)", hlsl_scalar_kind_type_name(kind), offset)
    }
}

/*
Writes a load of a vector by loading each component separately.

Inputs:

- `e`: emitter holding the compile options.
- `buf_name`: buffer or word-array name for the target space.
- `kind`: element scalar kind.
- `size`: component count.
- `offset`: byte offset of the first component.
- `target`: memory space the load is generated for.
*/
hlsl_write_memory_vector_load :: proc(
    e: ^Hlsl_Emitter,
    buf_name: string,
    kind: Ir_Scalar_Kind,
    size: u8,
    offset: string,
    target: Hlsl_Memory_Load_Target,
) {
    sb := e.sb
    hlsl_write_vector_type_name(sb, kind, size)
    strings.write_byte(sb, '(')
    // Components are loaded one at a time from their own byte offsets.
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        comp_off := offset
        if i > 0 {
            comp_off = fmt.aprintf(
                "(%s + %du)",
                offset,
                u32(i) * hlsl_scalar_kind_width(kind),
                allocator = context.temp_allocator,
            )
        }
        hlsl_write_memory_scalar_load(e, buf_name, kind, comp_off, target)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a load of any WGSL value from memory.

Inputs:

- `e`: emitter holding the module and compile options.
- `buf_name`: buffer or word-array name for the target space.
- `ty`: type of the value to load.
- `offset`: byte offset of the value.
- `target`: memory space the load is generated for.

Returns:

- False when the type cannot be loaded as a value, which is the case for
  runtime-sized arrays and unknown handles.

Note:

- Aggregates are rebuilt from their WGSL member offsets, so the same code
  serves storage, immediate and flat workgroup memory.
*/
hlsl_write_memory_load_value :: proc(
    e: ^Hlsl_Emitter,
    buf_name: string,
    ty: Ir_Type_Handle,
    offset: string,
    target: Hlsl_Memory_Load_Target,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    // Scalars and vectors load directly; matrices, structs and arrays are
    // composed from their WGSL layout offsets.
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        hlsl_write_memory_scalar_load(e, buf_name, inner.kind, offset, target)
        return true
    case Ir_Vector_Type:
        hlsl_write_memory_vector_load(e, buf_name, inner.scalar, inner.size, offset, target)
        return true
    case Ir_Matrix_Type:
        if !hlsl_write_matrix_type_name(e.sb, inner.columns, inner.rows, inner.scalar) {
            return false
        }
        strings.write_byte(e.sb, '(')
        col_stride := hlsl_storage_matrix_column_stride(inner.rows, inner.scalar)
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
            hlsl_write_memory_vector_load(e, buf_name, inner.scalar, inner.rows, col_off, target)
        }
        strings.write_byte(e.sb, ')')
        return true
    case Ir_Struct_Type:
        if hlsl_type_contains_runtime_array(e.m, ty) {
            return false
        }
        strings.write_string(e.sb, hlsl_compose_ctor_name(ty))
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
            if !hlsl_write_memory_load_value(e, buf_name, member.ty, mem_off, target) {
                return false
            }
        }
        strings.write_byte(e.sb, ')')
        return true
    case Ir_Array_Type:
        count, ok := hlsl_array_count(e.m, ty)
        if !ok {
            return false
        }
        strings.write_string(e.sb, hlsl_compose_ctor_name(ty))
        strings.write_byte(e.sb, '(')
        stride := inner.stride
        if stride == 0 {
            stride = hlsl_storage_fallback_stride(e, inner.base)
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
            if !hlsl_write_memory_load_value(e, buf_name, inner.base, elem_off, target) {
                return false
            }
        }
        strings.write_byte(e.sb, ')')
        return true
    }
    return false
}

/*
Writes a load from a storage buffer.

Inputs:

- `e`: emitter holding the module and compile options.
- `buf_name`: HLSL name of the byte address buffer.
- `ty`: type of the value to load.
- `offset`: byte offset expression.

Returns:

- False when the type cannot be loaded as a value.
*/
hlsl_write_storage_load_value :: proc(
    e: ^Hlsl_Emitter,
    buf_name: string,
    ty: Ir_Type_Handle,
    offset: string,
) -> bool {
    // Storage memory is always byte addressed.
    return hlsl_write_memory_load_value(e, buf_name, ty, offset, .Storage)
}

/*
Writes a load when the pointer addresses a storage buffer.

Inputs:

- `e`: emitter holding the module and compile options.
- `pointer_handle`: pointer expression being loaded.
- `result_ty`: type of the loaded value.

Returns:

- True when the load was written, false when the pointer does not address
  storage memory or the result is itself a pointer, so the caller can fall back.
*/
hlsl_try_write_storage_load :: proc(
    e: ^Hlsl_Emitter,
    pointer_handle: Ir_Expr_Handle,
    result_ty: Ir_Type_Handle,
) -> bool {
    // Loading a pointer is not a value load; the caller handles it.
    if int(result_ty) < len(e.m.types) {
        if _, is_ptr := ir_type_get(e.m, result_ty).inner.(Ir_Pointer_Type); is_ptr {
            return false
        }
    }
    base, ok := hlsl_storage_pointer_base(e, pointer_handle)
    if !ok {
        return false
    }
    offset, off_ok := hlsl_storage_offset_text(e, pointer_handle)
    if !off_ok {
        return false
    }
    return hlsl_write_storage_load_value(e, base.buf_name, result_ty, offset)
}

/*
Resolves the immediate block a pointer expression roots in.

Inputs:

- `e`: emitter holding the module.
- `handle`: pointer, member access, index or load expression.

Returns:

- The handle of the immediate global and true, or `{}` and false.
*/
hlsl_immediate_root_global :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
) -> (
    gh: Ir_Global_Handle,
    ok: bool,
) {
    if int(handle) >= len(e.m.expressions) {
        return {}, false
    }
    expr := &e.m.expressions[int(handle)]
    // Member, element and load chains keep the same immediate root.
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        if int(kind.global) < len(e.m.globals) {
            g := e.m.globals[int(kind.global)]
            if g.address_space == .Immediate {
                return kind.global, true
            }
        }
    case Ir_Expr_Access:
        return hlsl_immediate_root_global(e, kind.base)
    case Ir_Expr_Access_Index:
        return hlsl_immediate_root_global(e, kind.base)
    case Ir_Expr_Load:
        return hlsl_immediate_root_global(e, kind.pointer)
    }
    return {}, false
}

/*
Writes a load from the internal constants buffer for an immediate pointer.

Inputs:

- `e`: emitter holding the emitter state.
- `pointer_handle`: pointer expression being loaded.
- `result_ty`: type of the loaded value.

Returns:

- True when the load was written, false when the pointer does not root at an
  immediate global or the result is a pointer.
*/
hlsl_try_write_immediate_load :: proc(
    e: ^Hlsl_Emitter,
    pointer_handle: Ir_Expr_Handle,
    result_ty: Ir_Type_Handle,
) -> bool {
    if int(result_ty) < len(e.m.types) {
        if _, is_ptr := ir_type_get(e.m, result_ty).inner.(Ir_Pointer_Type); is_ptr {
            return false
        }
    }
    if _, ok := hlsl_immediate_root_global(e, pointer_handle); !ok {
        return false
    }
    // Immediates are read as words out of the internal constants buffer.
    offset, off_ok := hlsl_storage_offset_text(e, pointer_handle)
    if !off_ok {
        return false
    }
    return hlsl_write_memory_load_value(e, "", result_ty, offset, .Immediate)
}

/*
Writes the store of one scalar into a storage buffer.

Inputs:

- `e`: emitter holding the compile options.
- `buf_name`: HLSL name of the byte address buffer.
- `kind`: scalar kind being stored.
- `offset_expr`: byte offset expression.
- `value_expr`: HLSL expression holding the value.
- `indent`: indentation level of the emitted statements.

Note:

- FXC has no 16- or 64-bit byte address buffer stores, so f64 values are
  split into two 32-bit stores and the wider kinds report an unsupported feature.
*/
hlsl_write_storage_scalar_store :: proc(
    e: ^Hlsl_Emitter,
    buf_name: string,
    kind: Ir_Scalar_Kind,
    offset_expr: string,
    value_expr: string,
    indent: int,
) {
    sb := e.sb
    if !hlsl_is_dxc_hlsl_target(e) && hlsl_scalar_kind_width(kind) != 4 {
        switch kind {
        case .F64:
        // FXC supports asuint(double, out uint, out uint); store both
        // 32-bit halves through the raw byte-address buffer.
        case .F16, .I64, .U64:
            hlsl_emit_unsupported(
                e,
                e.ep.span,
                "HLSL storage buffers require DXC for scalar type '%s'",
                hlsl_scalar_kind_name_text(kind),
            )
            return
        case .Bool, .I32, .U32, .F32:
        }
    }
    if kind == .F64 && !hlsl_is_dxc_hlsl_target(e) {
        lo := hlsl_fresh_temp(e, "oda_lo_")
        hi := hlsl_fresh_temp(e, "oda_hi_")
        strings.write_string(sb, "{\n")
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", lo)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", hi)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "asuint(%s, %s, %s);\n", value_expr, lo, hi)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "%s.Store(%s, %s);\n", buf_name, offset_expr, lo)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "%s.Store((%s) + 4u, %s);\n", buf_name, offset_expr, hi)
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return
    }
    if hlsl_scalar_kind_width(kind) != 4 {
        strings.write_string(sb, buf_name)
        fmt.sbprintf(
            sb,
            ".Store<%s>(%s, %s);\n",
            hlsl_scalar_kind_type_name(kind),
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

/*
Writes the stores that write a value into a storage buffer.

Inputs:

- `e`: emitter holding the module and compile options.
- `buf_name`: HLSL name of the byte address buffer.
- `ty`: type of the value being stored.
- `value_expr`: HLSL expression holding the value.
- `offset_expr`: byte offset of the value.
- `indent`: indentation level of the emitted statements.

Returns:

- False when the value cannot be stored as a whole, which happens for
  runtime-sized arrays.
*/
hlsl_emit_storage_store_value :: proc(
    e: ^Hlsl_Emitter,
    buf_name: string,
    ty: Ir_Type_Handle,
    value_expr: string,
    offset_expr: string,
    indent: int,
) -> bool {
    sb := e.sb
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    // Aggregates are decomposed into leaf stores at their WGSL layout offsets.
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        hlsl_write_indent_n(sb, indent)
        hlsl_write_storage_scalar_store(e, buf_name, inner.kind, offset_expr, value_expr, indent)
        return true
    case Ir_Vector_Type:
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
                    u32(i) * hlsl_scalar_kind_width(inner.scalar),
                    allocator = context.temp_allocator,
                )
            }
            hlsl_write_indent_n(sb, indent)
            hlsl_write_storage_scalar_store(e, buf_name, inner.scalar, comp_off, comp_val, indent)
        }
        return true
    case Ir_Matrix_Type:
        components := [4]u8{'x', 'y', 'z', 'w'}
        col_stride := hlsl_storage_matrix_column_stride(inner.rows, inner.scalar)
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
                    u32(c) * col_stride + u32(r) * hlsl_scalar_kind_width(inner.scalar),
                    allocator = context.temp_allocator,
                )
                hlsl_write_indent_n(sb, indent)
                hlsl_write_storage_scalar_store(
                    e,
                    buf_name,
                    inner.scalar,
                    comp_off,
                    comp_val,
                    indent,
                )
            }
        }
        return true
    case Ir_Struct_Type:
        if hlsl_type_contains_runtime_array(e.m, ty) {
            return false
        }
        for member, i in inner.members {
            child := fmt.aprintf(
                "%s.%s",
                value_expr,
                hlsl_struct_field_name(e, ty, i),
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
            if !hlsl_emit_storage_store_value(e, buf_name, member.ty, child, child_off, indent) {
                return false
            }
        }
        return true
    case Ir_Array_Type:
        count, ok := hlsl_array_count(e.m, ty)
        if !ok {
            return false
        }
        stride := inner.stride
        if stride == 0 {
            stride = hlsl_storage_fallback_stride(e, inner.base)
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
            if !hlsl_emit_storage_store_value(e, buf_name, inner.base, child, child_off, indent) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Writes a store when the destination pointer addresses a storage buffer.

Inputs:

- `e`: emitter holding the module.
- `pointer_handle`: destination pointer expression.
- `value_handle`: expression holding the value to store.
- `indent`: indentation level of the emitted statements.

Returns:

- True when the store was handled, including when an error was reported, so the
  caller does not fall back to the generic assignment path.
*/
hlsl_try_emit_storage_store :: proc(
    e: ^Hlsl_Emitter,
    pointer_handle: Ir_Expr_Handle,
    value_handle: Ir_Expr_Handle,
    indent: int,
) -> bool {
    base, ok := hlsl_storage_pointer_base(e, pointer_handle)
    if !ok {
        return false
    }
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    pointer_expr := &e.m.expressions[int(pointer_handle)]
    ptr, is_ptr := ir_type_get(e.m, pointer_expr.ty).inner.(Ir_Pointer_Type)
    if !is_ptr {
        return false
    }
    if base.has_global {
        g := &e.m.globals[int(base.global)]
        if g.access == .Read {
            hlsl_emit_error(e, pointer_expr.span, "store to a read-only storage buffer")
            return true
        }
    } else if ptr.access == .Read {
        hlsl_emit_error(e, pointer_expr.span, "store to a read-only storage pointer")
        return true
    }
    offset, off_ok := hlsl_storage_offset_text(e, pointer_handle)
    if !off_ok {
        return false
    }
    buf_name := base.buf_name
    sb := e.sb
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "{\n")
    // The offset and the value are hoisted into temporaries so each leaf store
    // stays a single short statement.
    off_temp := hlsl_fresh_temp(e, "oda_soff_")
    hlsl_write_indent_n(sb, indent + 1)
    fmt.sbprintf(sb, "uint %s = %s;\n", off_temp, offset)
    val_temp := hlsl_fresh_temp(e, "oda_sval_")
    hlsl_write_indent_n(sb, indent + 1)
    if !hlsl_write_type_decl(e, sb, ptr.base, val_temp) {
        return false
    }
    strings.write_string(sb, " = ")
    hlsl_write_expr(e, value_handle)
    strings.write_string(sb, ";\n")
    if e.failed {
        return false
    }
    if !hlsl_emit_storage_store_value(e, buf_name, ptr.base, val_temp, off_temp, indent + 1) {
        return false
    }
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

/*
Returns the address space of a pointer expression.

Inputs:

- `e`: emitter holding the module.
- `handle`: expression to classify.

Returns:

- Its address space and true, or `.Ir_Function` and false when the expression
  does not have pointer type.
*/
hlsl_pointer_expression_space :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
) -> (
    Ir_Address_Space,
    bool,
) {
    if int(handle) >= len(e.m.expressions) {
        return .Ir_Function, false
    }
    expr := &e.m.expressions[int(handle)]
    // Only pointer-typed expressions report an address space.
    ptr, is_ptr := ir_type_get(e.m, expr.ty).inner.(Ir_Pointer_Type)
    if !is_ptr {
        return .Ir_Function, false
    }
    return ptr.address_space, true
}

/*
Flat workgroup memory uses a single groupshared uint array; pointer values
are byte offsets into that array.
*/
hlsl_write_workgroup_offset_into :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    sb := e.sb
    // Offsets accumulate in bytes exactly like the storage buffer path.
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        offset, ok := e.workgroup_offsets[kind.global]
        if !ok {
            return false
        }
        fmt.sbprintf(sb, "%du", offset)
        return true
    case Ir_Expr_Function_Argument:
        idx := int(kind.index)
        if idx < len(e.cur_workgroup_off_names) && len(e.cur_workgroup_off_names[idx]) > 0 {
            strings.write_string(sb, e.cur_workgroup_off_names[idx])
            return true
        }
        return false
    case Ir_Expr_Load:
        return hlsl_write_workgroup_offset_into(e, kind.pointer)
    case Ir_Expr_Access:
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir_type_get(e.m, base_expr.ty).inner.(Ir_Pointer_Type)
        if !is_ptr {
            return false
        }
        st, is_struct := ir_type_get(e.m, ptr.base).inner.(Ir_Struct_Type)
        if !is_struct || int(kind.index) >= len(st.members) {
            return false
        }
        strings.write_byte(sb, '(')
        if !hlsl_write_workgroup_offset_into(e, kind.base) {
            return false
        }
        fmt.sbprintf(sb, " + %du)", st.members[int(kind.index)].offset)
        return true
    case Ir_Expr_Access_Index:
        base_expr := &e.m.expressions[int(kind.base)]
        ptr, is_ptr := ir_type_get(e.m, base_expr.ty).inner.(Ir_Pointer_Type)
        if !is_ptr {
            return false
        }
        stride: u32 = 0
        #partial switch base_inner in ir_type_get(e.m, ptr.base).inner {
        case Ir_Array_Type:
            stride = base_inner.stride
            if stride == 0 {
                stride = hlsl_storage_fallback_stride(e, base_inner.base)
            }
        case Ir_Vector_Type:
            stride = hlsl_scalar_kind_width(base_inner.scalar)
        case Ir_Matrix_Type:
            stride = hlsl_storage_matrix_column_stride(base_inner.rows, base_inner.scalar)
        }
        if stride == 0 {
            return false
        }
        limit := hlsl_indexable_container_length(e, ptr.base)
        restrict := hlsl_pointer_index_needs_restriction(e, kind.base, ptr.address_space)
        strings.write_byte(sb, '(')
        if !hlsl_write_workgroup_offset_into(e, kind.base) {
            return false
        }
        strings.write_string(sb, " + (")
        if restrict && limit > 0 {
            strings.write_string(sb, "min(uint(")
            hlsl_write_expr(e, kind.index)
            fmt.sbprintf(sb, "), %du)", limit - 1)
        } else {
            strings.write_string(sb, "uint(")
            hlsl_write_expr(e, kind.index)
            strings.write_byte(sb, ')')
        }
        fmt.sbprintf(sb, " * %du))", stride)
        return !e.failed
    }
    return false
}

/*
Returns the byte offset of a workgroup pointer as text.

Inputs:

- `e`: emitter holding the module.
- `handle`: pointer expression to address.

Returns:

- The offset expression and true, or an empty string and false.
*/
hlsl_workgroup_offset_text :: proc(e: ^Hlsl_Emitter, handle: Ir_Expr_Handle) -> (string, bool) {
    // Rendered into a scratch builder and restored afterwards.
    temp_sb := strings.builder_make(context.temp_allocator)
    saved_sb := e.sb
    e.sb = &temp_sb
    ok := hlsl_write_workgroup_offset_into(e, handle)
    e.sb = saved_sb
    if !ok {
        return "", false
    }
    return strings.to_string(temp_sb), true
}

/*
Writes a load of a value from flat workgroup memory.

Inputs:

- `e`: emitter holding the compile options.
- `ty`: type of the value to load.
- `offset`: byte offset expression.

Returns:

- False when the type cannot be loaded as a value.
*/
hlsl_write_workgroup_load_value :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    offset: string,
) -> bool {
    // Workgroup memory is a word array, so the load reads it word by word.
    return hlsl_write_memory_load_value(e, "oda_wg_mem", ty, offset, .Workgroup)
}

/*
Writes a load from the flat groupshared word array.

Inputs:

- `e`: emitter holding the emitter state.
- `pointer_handle`: pointer expression being loaded.
- `result_ty`: type of the loaded value.

Returns:

- True when the load was handled, including when an unsupported feature was
  reported, so the caller does not fall back to the generic load path.
*/
hlsl_try_write_workgroup_load :: proc(
    e: ^Hlsl_Emitter,
    pointer_handle: Ir_Expr_Handle,
    result_ty: Ir_Type_Handle,
) -> bool {
    if !e.workgroup_flat {
        return false
    }
    space, is_ptr := hlsl_pointer_expression_space(e, pointer_handle)
    if !is_ptr || space != .Work_Group {
        return false
    }
    if int(result_ty) < len(e.m.types) {
        if _, result_is_ptr := ir_type_get(e.m, result_ty).inner.(Ir_Pointer_Type); result_is_ptr {
            return false
        }
    }
    offset, ok := hlsl_workgroup_offset_text(e, pointer_handle)
    if !ok {
        hlsl_emit_unsupported(
            e,
            e.ep.span,
            "HLSL cannot compute the workgroup memory offset for this load",
        )
        return true
    }
    // The value is read out of the raw groupshared word array.
    if !hlsl_write_workgroup_load_value(e, result_ty, offset) {
        hlsl_emit_unsupported(e, e.ep.span, "HLSL cannot load this type from workgroup memory")
    }
    return true
}

/*
Writes the stores of one scalar into the flat groupshared word array.

Inputs:

- `e`: emitter holding the emitter state.
- `kind`: scalar kind being stored.
- `offset_expr`: byte offset expression.
- `value_expr`: HLSL expression holding the value.
- `indent`: indentation level of the emitted statements.

Note:

- 16- and 64-bit scalars are split into 32-bit words, and f16 values are
  shifted into their half of the containing word.
*/
hlsl_write_workgroup_scalar_store :: proc(
    e: ^Hlsl_Emitter,
    kind: Ir_Scalar_Kind,
    offset_expr: string,
    value_expr: string,
    indent: int,
) {
    sb := e.sb
    word := fmt.aprintf("((%s) >> 2u)", offset_expr, allocator = context.temp_allocator)
    // Each scalar kind maps onto 32-bit words of the groupshared array.
    switch kind {
    case .F32, .I32:
        fmt.sbprintf(sb, "oda_wg_mem[%s] = asuint(%s);\n", word, value_expr)
    case .U32:
        fmt.sbprintf(sb, "oda_wg_mem[%s] = %s;\n", word, value_expr)
    case .Bool:
        fmt.sbprintf(sb, "oda_wg_mem[%s] = (%s) ? 1u : 0u;\n", word, value_expr)
    case .F64:
        lo := hlsl_fresh_temp(e, "oda_lo_")
        hi := hlsl_fresh_temp(e, "oda_hi_")
        strings.write_string(sb, "{\n")
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", lo)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", hi)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "asuint(%s, %s, %s);\n", value_expr, lo, hi)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "oda_wg_mem[%s] = %s;\n", word, lo)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "oda_wg_mem[(%s) + 1u] = %s;\n", word, hi)
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
    case .U64, .I64:
        bits := hlsl_fresh_temp(e, "oda_u64_")
        strings.write_string(sb, "{\n")
        hlsl_write_indent_n(sb, indent + 1)
        if kind == .U64 {
            fmt.sbprintf(sb, "uint64_t %s = %s;\n", bits, value_expr)
        } else {
            fmt.sbprintf(sb, "uint64_t %s = uint64_t(%s);\n", bits, value_expr)
        }
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "oda_wg_mem[%s] = uint(%s);\n", word, bits)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "oda_wg_mem[(%s) + 1u] = uint(%s >> 32u);\n", word, bits)
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
    case .F16:
        wi := hlsl_fresh_temp(e, "oda_w16_w_")
        sh := hlsl_fresh_temp(e, "oda_w16_s_")
        mask := hlsl_fresh_temp(e, "oda_w16_m_")
        strings.write_string(sb, "{\n")
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = %s;\n", wi, word)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = ((%s) & 3u) * 8u;\n", sh, offset_expr)
        hlsl_write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0xFFFFu << %s;\n", mask, sh)
        hlsl_write_indent_n(sb, indent + 1)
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
        hlsl_write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
    }
}

/*
Writes the stores that write a value into flat workgroup memory.

Inputs:

- `e`: emitter holding the emitter state.
- `ty`: type of the value being stored.
- `value_expr`: HLSL expression holding the value.
- `offset_expr`: byte offset of the value.
- `indent`: indentation level of the emitted statements.

Returns:

- False when the value cannot be stored as a whole, which happens for
  runtime-sized arrays.
*/
hlsl_emit_workgroup_store_value :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    value_expr: string,
    offset_expr: string,
    indent: int,
) -> bool {
    sb := e.sb
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    // Aggregates are decomposed into leaf stores at their WGSL layout offsets.
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        hlsl_write_indent_n(sb, indent)
        hlsl_write_workgroup_scalar_store(e, inner.kind, offset_expr, value_expr, indent)
        return true
    case Ir_Vector_Type:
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
                    u32(i) * hlsl_scalar_kind_width(inner.scalar),
                    allocator = context.temp_allocator,
                )
            }
            hlsl_write_indent_n(sb, indent)
            hlsl_write_workgroup_scalar_store(e, inner.scalar, comp_off, comp_val, indent)
        }
        return true
    case Ir_Matrix_Type:
        components := [4]u8{'x', 'y', 'z', 'w'}
        col_stride := hlsl_storage_matrix_column_stride(inner.rows, inner.scalar)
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
                    u32(c) * col_stride + u32(r) * hlsl_scalar_kind_width(inner.scalar),
                    allocator = context.temp_allocator,
                )
                hlsl_write_indent_n(sb, indent)
                hlsl_write_workgroup_scalar_store(e, inner.scalar, comp_off, comp_val, indent)
            }
        }
        return true
    case Ir_Struct_Type:
        if hlsl_type_contains_runtime_array(e.m, ty) {
            return false
        }
        for member, i in inner.members {
            child := fmt.aprintf(
                "%s.%s",
                value_expr,
                hlsl_struct_field_name(e, ty, i),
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
            if !hlsl_emit_workgroup_store_value(e, member.ty, child, child_off, indent) {
                return false
            }
        }
        return true
    case Ir_Array_Type:
        count, ok := hlsl_array_count(e.m, ty)
        if !ok {
            return false
        }
        stride := inner.stride
        if stride == 0 {
            stride = hlsl_storage_fallback_stride(e, inner.base)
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
            if !hlsl_emit_workgroup_store_value(e, inner.base, child, child_off, indent) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Writes a store into flat workgroup memory.

Inputs:

- `e`: emitter holding the emitter state.
- `pointer_handle`: destination pointer expression.
- `value_handle`: expression holding the value to store.
- `indent`: indentation level of the emitted statements.

Returns:

- True when the store was handled, including when an error was reported, so the
  caller does not fall back to the generic assignment path.
*/
hlsl_try_emit_workgroup_store :: proc(
    e: ^Hlsl_Emitter,
    pointer_handle: Ir_Expr_Handle,
    value_handle: Ir_Expr_Handle,
    indent: int,
) -> bool {
    if !e.workgroup_flat {
        return false
    }
    space, is_ptr := hlsl_pointer_expression_space(e, pointer_handle)
    if !is_ptr || space != .Work_Group {
        return false
    }
    if int(pointer_handle) >= len(e.m.expressions) {
        return false
    }
    pointer_expr := &e.m.expressions[int(pointer_handle)]
    ptr, ok := ir_type_get(e.m, pointer_expr.ty).inner.(Ir_Pointer_Type)
    if !ok {
        return false
    }
    if ptr.access == .Read {
        hlsl_emit_error(e, pointer_expr.span, "store to a read-only workgroup pointer")
        return true
    }
    offset, off_ok := hlsl_workgroup_offset_text(e, pointer_handle)
    if !off_ok {
        hlsl_emit_unsupported(
            e,
            pointer_expr.span,
            "HLSL cannot compute the workgroup memory offset for this store",
        )
        return true
    }
    sb := e.sb
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "{\n")
    // Hoist the offset and the value before the leaf stores.
    off_temp := hlsl_fresh_temp(e, "oda_woff_")
    hlsl_write_indent_n(sb, indent + 1)
    fmt.sbprintf(sb, "uint %s = %s;\n", off_temp, offset)
    val_temp := hlsl_fresh_temp(e, "oda_wval_")
    hlsl_write_indent_n(sb, indent + 1)
    if !hlsl_write_type_decl(e, sb, ptr.base, val_temp) {
        return true
    }
    strings.write_string(sb, " = ")
    hlsl_write_expr(e, value_handle)
    strings.write_string(sb, ";\n")
    if e.failed {
        return true
    }
    if !hlsl_emit_workgroup_store_value(e, ptr.base, val_temp, off_temp, indent + 1) {
        hlsl_emit_unsupported(
            e,
            pointer_expr.span,
            "HLSL cannot store this type to workgroup memory",
        )
    }
    hlsl_write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}
