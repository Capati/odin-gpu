package shader

/*
SPIR-V lowering for WGSL built-in operations.

This file translates the IR nodes that map onto SPIR-V built-ins rather than
plain arithmetic: GLSL.std.450 math calls, control barriers, subgroup
collectives/ballots/shuffles, atomic statements, workgroup uniform loads,
image sampling/loading/storing/querying/gathering/atomics, cooperative matrix
operations, ray query statements and non-semantic debug printf.

Emission helpers append instructions to the current function body, or to the
module constant section when a splat constant is needed. Capabilities and
extensions are requested on first use and unsupported operand shapes are
reported through `spirv_report_unsupported`.
*/

/*
Emit a GLSL.std.450 extended instruction.

Inputs:

- `ctx`: Current function context.
- `ext_op`: GLSL.std.450 instruction number.
- `result_ty`: SPIR-V id of the result type.
- `args`: Operand ids in instruction order.

Returns:

- The id of the result value.

Note:

- The GLSL.std.450 import is created on first use by spirv_glsl_import.
*/
spirv_fctx_glsl :: proc(ctx: ^Spirv_Func_Ctx, ext_op: u32, result_ty: u32, args: ..u32) -> u32 {
    // Resolve the import, allocate the result id and write the OpExtInst
    // instruction with its operands in order.
    b := ctx.b
    import_id := spirv_glsl_import(b)
    id := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, Op_ExtInst)
    spirv_inst_word(&ctx.body, result_ty)
    spirv_inst_word(&ctx.body, id)
    spirv_inst_word(&ctx.body, import_id)
    spirv_inst_word(&ctx.body, ext_op)
    for a in args {
        spirv_inst_word(&ctx.body, a)
    }
    spirv_inst_end(&ctx.body, start)
    return id
}

/*
Emit a two-operand instruction with an explicit result type.

Inputs:

- `ctx`: Function context.
- `op`: SPIR-V opcode.
- `result_ty`: SPIR-V id of the result type.
- `a`, `b`: Operand ids.

Returns:

- The id of the result value.
*/
spirv_fctx_binary :: proc(ctx: ^Spirv_Func_Ctx, op: u32, result_ty: u32, a, b: u32) -> u32 {
    // Allocate a fresh result id for the instruction.
    id := spirv_new_id(ctx.b)
    // Emit the typed instruction.
    spirv_fctx_emit_typed(ctx, op, result_ty, id, a, b)
    return id
}

/*
Emit a one-operand instruction with an explicit result type.

Inputs:

- `ctx`: Function context.
- `op`: SPIR-V opcode.
- `result_ty`: SPIR-V id of the result type.
- `a`: Operand id.

Returns:

- The id of the result value.
*/
spirv_fctx_unary :: proc(ctx: ^Spirv_Func_Ctx, op: u32, result_ty: u32, a: u32) -> u32 {
    // Allocate a fresh result id for the instruction.
    id := spirv_new_id(ctx.b)
    // Emit the typed instruction.
    spirv_fctx_emit_typed(ctx, op, result_ty, id, a)
    return id
}

/*
Return the SPIR-V type id that matches a WGSL shape and component kind.

Inputs:

- `b`: Module being built.
- `shape`: IR shape; only .Vector shapes keep their width.
- `scalar`: Component kind of the element type.

Returns:

- Vector type id for .Vector shapes, scalar type id otherwise.

Note:

- Matrices and aggregates are not described by this helper.
*/
spirv_shape_type_id :: proc(
    b: ^Spirv_Module,
    shape: Spirv_Type_Shape,
    scalar: Ir_Scalar_Kind,
) -> u32 {
    // Only vector shapes keep their width; everything else reduces to a scalar.
    if shape.kind == .Vector {
        return spirv_vector_type_id(b, shape.size, scalar)
    }
    // Non-vector shapes use the scalar type directly.
    return spirv_scalar_type_id(b, scalar)
}

/*
Build a scalar or splatted vector constant of the given shape and kind.

Inputs:

- `b`: Module being built.
- `shape`: Result shape; only .Vector shapes are splatted.
- `kind`: Component kind.
- `value`: Scalar payload.

Returns:

- The id of the scalar constant, or of an OpConstantComposite splat.

Note:

- `spirv_scalar_literal_bits` reinterprets whichever union member the payload
  holds, so any integer or float member encoding the same bits is accepted.
- Vector splats are emitted fresh on each call and are not cached.
*/
spirv_splat_const_id :: proc(
    b: ^Spirv_Module,
    shape: Spirv_Type_Shape,
    kind: Ir_Scalar_Kind,
    value: Ir_Scalar_Value,
) -> u32 {
    // Non-vector shapes reduce to a single scalar constant; vectors need an
    // OpConstantComposite splat of that scalar.
    scalar := spirv_scalar_constant_kind(b, kind, value)
    ty := spirv_shape_type_id(b, shape, kind)
    if shape.kind != .Vector {
        return scalar
    }
    id := spirv_new_id(b)
    start := spirv_inst_begin(&b.globals, Op_ConstantComposite)
    spirv_inst_word(&b.globals, ty)
    spirv_inst_word(&b.globals, id)
    for _ in 0 ..< int(shape.size) {
        spirv_inst_word(&b.globals, scalar)
    }
    spirv_inst_end(&b.globals, start)
    return id
}

/*
Build a zero constant of the given shape and component kind.

Inputs:

- `b`: Module being built.
- `shape`: Result shape.
- `kind`: Component kind.

Returns:

- Id of the zero constant, splatted for vector shapes.
*/
spirv_splat_const_zero :: proc(
    b: ^Spirv_Module,
    shape: Spirv_Type_Shape,
    kind: Ir_Scalar_Kind,
) -> u32 {
    // Pick the zero payload matching the component kind, then splat it
    // across the requested shape.
    val: Ir_Scalar_Value
    #partial switch kind {
    case .F32:
        val = f32(0)
    case .F16:
        val = f16(0)
    case .I32:
        val = i32(0)
    case .U32:
        val = u32(0)
    case .I64:
        val = i64(0)
    case .U64:
        val = u64(0)
    case .F64:
        val = f64(0)
    case .Bool:
        val = false
    }
    return spirv_splat_const_id(b, shape, kind, val)
}

/*
Build an integer splat constant from an i64 payload.

Inputs:

- `b`: Module being built.
- `shape`: Result shape.
- `kind`: Integer component kind.
- `value`: Payload value.

Returns:

- The id of the constant in the requested shape and kind.

Note:

- Payloads are narrowed to 32 bits for i32 and u32; an unknown kind falls
  back to an i32 constant.
*/
spirv_int_splat_const :: proc(
    b: ^Spirv_Module,
    shape: Spirv_Type_Shape,
    kind: Ir_Scalar_Kind,
    value: i64,
) -> u32 {
    // Narrow the i64 payload to the requested integer kind so the constant
    // cache keys stay per width and signedness.
    #partial switch kind {
    case .I32:
        return spirv_splat_const_id(b, shape, kind, Ir_Scalar_Value(i32(value)))
    case .U32:
        return spirv_splat_const_id(b, shape, kind, Ir_Scalar_Value(u32(value)))
    case .I64:
        return spirv_splat_const_id(b, shape, kind, Ir_Scalar_Value(i64(value)))
    case .U64:
        return spirv_splat_const_id(b, shape, kind, Ir_Scalar_Value(u64(value)))
    }
    return spirv_splat_const_id(b, shape, kind, Ir_Scalar_Value(i32(value)))
}

/*
Convert a value between scalar kinds while preserving the IR shape.

Inputs:

- `ctx`: Function context.
- `value_id`: The id of the source value.
- `result_type`: Target shape.
- `src_kind`, `dst_kind`: Component kinds.

Returns:

- The id of the converted value, or value_id when the kinds already match.

Note:

- Boolean conversions go through comparisons or selects in spirv_emit_conversion_value. When
  spirv_scalar_conversion_op has no opcode for the pair, value_id is returned unchanged.
*/
spirv_compile_numeric_conversion :: proc(
    ctx: ^Spirv_Func_Ctx,
    value_id: u32,
    result_type: Spirv_Type_Shape,
    src_kind: Ir_Scalar_Kind,
    dst_kind: Ir_Scalar_Kind,
) -> u32 {
    // Conversion is element-wise, so the opcode only depends on the component
    // kinds; booleans need a comparison or select instead.
    b := ctx.b
    if src_kind == dst_kind {
        return value_id
    }
    ty_id := spirv_shape_type_id(b, result_type, dst_kind)
    if src_kind == .Bool || dst_kind == .Bool {
        return spirv_emit_conversion_value(ctx, value_id, src_kind, dst_kind, result_type, ty_id)
    }
    op := spirv_scalar_conversion_op(src_kind, dst_kind)
    if op == 0 {
        return value_id
    }
    return spirv_fctx_unary(ctx, op, ty_id, value_id)
}

/*
Clamp a bitfield offset and count to the 32-bit element width.

Inputs:

- `ctx`: Function context.
- `offset_id`: Id of the u32 offset operand.
- `count_id`: Id of the u32 count operand.

Returns:

- `offset`: Offset clamped to the 0..32 range.
- `count`: Count clamped so offset + count fits in 32 bits.

Note:

- `OpBitFieldSExtract`, `OpBitFieldUExtract` and `OpBitFieldInsert` have
  undefined results when offset + count exceeds the bit width of the base,
  while WGSL clamps past-the-end ranges.
*/
spirv_fctx_clamp_bit_range :: proc(
    ctx: ^Spirv_Func_Ctx,
    offset_id: u32,
    count_id: u32,
) -> (
    offset: u32,
    count: u32,
) {
    b := ctx.b
    u32_ty := spirv_scalar_type_id(b, .U32)
    max_bits := spirv_u32_constant(b, 32)
    // Clamp the offset to the element width.
    offset = spirv_fctx_glsl(ctx, GLSL_UMin, u32_ty, offset_id, max_bits)
    remaining := spirv_fctx_binary(ctx, Op_ISub, u32_ty, max_bits, offset)
    // Cap the count at the bits that remain above the clamped offset.
    count = spirv_fctx_glsl(ctx, GLSL_UMin, u32_ty, count_id, remaining)
    return offset, count
}

/*
Lower an Expr_Math node to SPIR-V instructions.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle, used for diagnostics and operand spans.
- `kind`: Math node with up to four operands.
- `result_ty`: IR type of the result.

Returns:

- The id of the produced value, or 0 on error.

Note:

- Transcendental and geometric built-ins map onto GLSL.std.450 extended
  instructions; bit operations use core SPIR-V instructions or the
  GLSL.std.450 FindUMsb/FindILsb queries; packed 4x8 dots use OpSDot/OpUDot
  when integer_dot_product is enabled and a shift/extract polyfill otherwise.
- Integer abs/sign/clamp/min/max pick the signed or unsigned opcode from the
  result component kind; abs of an unsigned value is the operand itself.
- Bit-manipulation built-ins require 32-bit integer components because Vulkan's
  SPIR-V bit instructions and GLSL.std.450 bit scans are 32-bit only; 64-bit
  operands are reported as unsupported.
- `extractBits` and `insertBits` clamp the offset and count to 32 bits before
  emitting the bitfield instruction, matching WGSL's clamped ranges.
*/
spirv_compile_math_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Math,
    result_ty: Ir_Type_Handle,
) -> u32 {
    b := ctx.b
    if b.failed {
        return 0
    }
    res_shape, res_ok := spirv_get_type_shape(b, result_ty)
    if !res_ok {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "math builtin on unsupported aggregate result",
        )
        return 0
    }
    arg_ids: [4]u32
    arg_kinds: [4]Ir_Scalar_Kind
    arg_shapes: [4]Spirv_Type_Shape
    arg_count := len(kind.args)
    if arg_count > 4 {
        spirv_report_error(
            b,
            b.m.expressions[int(handle)].span,
            "too many arguments for math builtin",
        )
        return 0
    }
    for arg, i in kind.args {
        arg_ids[i] = spirv_compile_expr(ctx, arg)
        arg_expr := &b.m.expressions[int(arg)]
        arg_shape, ok := spirv_get_type_shape(b, arg_expr.ty)
        if ok {
            arg_shapes[i] = arg_shape
            arg_kinds[i] = arg_shape.scalar
        }
    }
    if b.failed {
        return 0
    }
    res_ty_id := spirv_type_id(b, result_ty)
    scalar := res_shape.scalar
    arg0 := arg_ids[0]
    arg1 := arg_count > 1 ? arg_ids[1] : 0
    arg2 := arg_count > 2 ? arg_ids[2] : 0
    arg3 := arg_count > 3 ? arg_ids[3] : 0

    // Vulkan's SPIR-V bit instructions and the GLSL.std.450 bit scans operate
    // on 32-bit components, so reject 64-bit operands before dispatch.
    #partial switch kind.fun {
    case .Count_One_Bits,
         .Reverse_Bits,
         .Count_Leading_Zeros,
         .Count_Trailing_Zeros,
         .First_Leading_Bit,
         .First_Trailing_Bit,
         .Extract_Bits,
         .Insert_Bits:
        if scalar == .I64 || scalar == .U64 {
            spirv_report_unsupported(
                b,
                b.m.expressions[int(handle)].span,
                "64-bit bit-manipulation builtins are not supported in SPIR-V",
            )
            return 0
        }
    }

    #partial switch kind.fun {
    case .Acos:
        return spirv_fctx_glsl(ctx, GLSL_Acos, res_ty_id, arg0)
    case .Acosh:
        return spirv_fctx_glsl(ctx, GLSL_Acosh, res_ty_id, arg0)
    case .Asin:
        return spirv_fctx_glsl(ctx, GLSL_Asin, res_ty_id, arg0)
    case .Asinh:
        return spirv_fctx_glsl(ctx, GLSL_Asinh, res_ty_id, arg0)
    case .Atan:
        return spirv_fctx_glsl(ctx, GLSL_Atan, res_ty_id, arg0)
    case .Atanh:
        return spirv_fctx_glsl(ctx, GLSL_Atanh, res_ty_id, arg0)
    case .Ceil:
        return spirv_fctx_glsl(ctx, GLSL_Ceil, res_ty_id, arg0)
    case .Cos:
        return spirv_fctx_glsl(ctx, GLSL_Cos, res_ty_id, arg0)
    case .Cosh:
        return spirv_fctx_glsl(ctx, GLSL_Cosh, res_ty_id, arg0)
    case .Degrees:
        return spirv_fctx_glsl(ctx, GLSL_Degrees, res_ty_id, arg0)
    case .Exp:
        return spirv_fctx_glsl(ctx, GLSL_Exp, res_ty_id, arg0)
    case .Exp2:
        return spirv_fctx_glsl(ctx, GLSL_Exp2, res_ty_id, arg0)
    case .Floor:
        return spirv_fctx_glsl(ctx, GLSL_Floor, res_ty_id, arg0)
    case .Fract:
        return spirv_fctx_glsl(ctx, GLSL_Fract, res_ty_id, arg0)
    case .Inverse_Sqrt:
        return spirv_fctx_glsl(ctx, GLSL_InverseSqrt, res_ty_id, arg0)
    case .Log:
        return spirv_fctx_glsl(ctx, GLSL_Log, res_ty_id, arg0)
    case .Log2:
        return spirv_fctx_glsl(ctx, GLSL_Log2, res_ty_id, arg0)
    case .Radians:
        return spirv_fctx_glsl(ctx, GLSL_Radians, res_ty_id, arg0)
    case .Round:
        return spirv_fctx_glsl(ctx, GLSL_Round, res_ty_id, arg0)
    case .Sin:
        return spirv_fctx_glsl(ctx, GLSL_Sin, res_ty_id, arg0)
    case .Sinh:
        return spirv_fctx_glsl(ctx, GLSL_Sinh, res_ty_id, arg0)
    case .Sqrt:
        return spirv_fctx_glsl(ctx, GLSL_Sqrt, res_ty_id, arg0)
    case .Tan:
        return spirv_fctx_glsl(ctx, GLSL_Tan, res_ty_id, arg0)
    case .Tanh:
        return spirv_fctx_glsl(ctx, GLSL_Tanh, res_ty_id, arg0)
    case .Trunc:
        return spirv_fctx_glsl(ctx, GLSL_Trunc, res_ty_id, arg0)
    case .Atan2:
        return spirv_fctx_glsl(ctx, GLSL_Atan2, res_ty_id, arg0, arg1)
    case .Pow:
        return spirv_fctx_glsl(ctx, GLSL_Pow, res_ty_id, arg0, arg1)
    case .Step:
        return spirv_fctx_glsl(ctx, GLSL_Step, res_ty_id, arg0, arg1)
    case .Smooth_Step:
        return spirv_fctx_glsl(ctx, GLSL_SmoothStep, res_ty_id, arg0, arg1, arg2)
    case .Fma:
        return spirv_fctx_glsl(ctx, GLSL_Fma, res_ty_id, arg0, arg1, arg2)
    case .Ldexp:
        return spirv_fctx_glsl(ctx, GLSL_Ldexp, res_ty_id, arg0, arg1)
    case .Mix:
        mix_scale := arg2
        if arg_count > 2 && arg_shapes[2].kind == .Scalar && res_shape.kind == .Vector {
            // GLSL FMix requires the interpolant to match the vector shape;
            // splat the scalar component.
            mix_scale = spirv_fctx_splat_scalar(ctx, arg2, res_shape.size, res_shape.scalar)
        }
        return spirv_fctx_glsl(ctx, GLSL_FMix, res_ty_id, arg0, arg1, mix_scale)
    case .Saturate:
        // clamp(x, 0, 1) with constants in the result component type.
        zero := spirv_splat_const_zero(b, res_shape, scalar)
        one := spirv_splat_const_id(b, res_shape, scalar, spirv_scalar_literal_from_int(scalar, 1))
        return spirv_fctx_glsl(ctx, GLSL_FClamp, res_ty_id, arg0, zero, one)
    case .Quantize_To_F16:
        return spirv_fctx_unary(ctx, Op_QuantizeToF16, res_ty_id, arg0)
    case .Abs:
        #partial switch scalar {
        case .F32, .F16, .F64:
            return spirv_fctx_glsl(ctx, GLSL_FAbs, res_ty_id, arg0)
        case .I32, .I64:
            return spirv_fctx_glsl(ctx, GLSL_SAbs, res_ty_id, arg0)
        case .U32, .U64:
            return arg0
        }
    case .Sign:
        #partial switch scalar {
        case .F32, .F16, .F64:
            return spirv_fctx_glsl(ctx, GLSL_FSign, res_ty_id, arg0)
        case .I32, .I64:
            return spirv_fctx_glsl(ctx, GLSL_SSign, res_ty_id, arg0)
        case .U32, .U64:
            zero := spirv_splat_const_zero(b, res_shape, scalar)
            cond := spirv_fctx_binary(
                ctx,
                Op_INotEqual,
                spirv_shape_type_id(
                    b,
                    Spirv_Type_Shape{kind = res_shape.kind, size = res_shape.size, scalar = .Bool},
                    .Bool,
                ),
                arg0,
                zero,
            )
            one := spirv_splat_const_id(b, res_shape, scalar, Ir_Scalar_Value(u32(1)))
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_Select, res_ty_id, id, cond, one, zero)
            return id
        }
    case .Clamp:
        op: u32
        #partial switch scalar {
        case .F32, .F16, .F64:
            op = GLSL_FClamp
        case .I32, .I64:
            op = GLSL_SClamp
        case .U32, .U64:
            op = GLSL_UClamp
        }
        return spirv_fctx_glsl(ctx, op, res_ty_id, arg0, arg1, arg2)
    case .Max:
        op: u32
        #partial switch scalar {
        case .F32, .F16, .F64:
            op = GLSL_FMax
        case .I32, .I64:
            op = GLSL_SMax
        case .U32, .U64:
            op = GLSL_UMax
        }
        return spirv_fctx_glsl(ctx, op, res_ty_id, arg0, arg1)
    case .Min:
        op: u32
        #partial switch scalar {
        case .F32, .F16, .F64:
            op = GLSL_FMin
        case .I32, .I64:
            op = GLSL_SMin
        case .U32, .U64:
            op = GLSL_UMin
        }
        return spirv_fctx_glsl(ctx, op, res_ty_id, arg0, arg1)

    // Geometric and matrix built-ins.
    case .Dot:
        if !spirv_scalar_kind_is_float(scalar) && arg_shapes[0].kind == .Vector {
            lane_ty := spirv_scalar_type_id(b, scalar)
            acc := u32(0)
            for lane in 0 ..< int(arg_shapes[0].size) {
                a := spirv_new_id(b)
                spirv_fctx_emit_typed(ctx, Op_CompositeExtract, lane_ty, a, arg0, u32(lane))
                c := spirv_new_id(b)
                spirv_fctx_emit_typed(ctx, Op_CompositeExtract, lane_ty, c, arg1, u32(lane))
                prod := spirv_new_id(b)
                spirv_fctx_emit_typed(ctx, Op_IMul, lane_ty, prod, a, c)
                if lane == 0 {
                    acc = prod
                } else {
                    sum := spirv_new_id(b)
                    spirv_fctx_emit_typed(ctx, Op_IAdd, lane_ty, sum, acc, prod)
                    acc = sum
                }
            }
            return acc
        }
        return spirv_fctx_binary(ctx, Op_Dot, res_ty_id, arg0, arg1)
    case .Cross:
        return spirv_fctx_glsl(ctx, GLSL_Cross, res_ty_id, arg0, arg1)
    case .Length:
        return spirv_fctx_glsl(ctx, GLSL_Length, res_ty_id, arg0)
    case .Distance:
        return spirv_fctx_glsl(ctx, GLSL_Distance, res_ty_id, arg0, arg1)
    case .Normalize:
        return spirv_fctx_glsl(ctx, GLSL_Normalize, res_ty_id, arg0)
    case .Reflect:
        return spirv_fctx_glsl(ctx, GLSL_Reflect, res_ty_id, arg0, arg1)
    case .Refract:
        return spirv_fctx_glsl(ctx, GLSL_Refract, res_ty_id, arg0, arg1, arg2)
    case .Face_Forward:
        return spirv_fctx_glsl(ctx, GLSL_FaceForward, res_ty_id, arg0, arg1, arg2)
    case .Determinant:
        return spirv_fctx_glsl(ctx, GLSL_Determinant, res_ty_id, arg0)
    case .Transpose:
        return spirv_fctx_unary(ctx, Op_Transpose, res_ty_id, arg0)

    case .Count_One_Bits:
        return spirv_fctx_unary(ctx, Op_BitCount, res_ty_id, arg0)
    case .Reverse_Bits:
        return spirv_fctx_unary(ctx, Op_BitReverse, res_ty_id, arg0)
    case .Count_Leading_Zeros:
        return spirv_compile_count_leading_zeros(
            ctx,
            res_shape,
            res_ty_id,
            arg_ids[0],
            arg_shapes[0],
        )
    case .Count_Trailing_Zeros:
        return spirv_compile_count_trailing_zeros(
            ctx,
            res_shape,
            res_ty_id,
            arg_ids[0],
            arg_shapes[0],
        )
    case .First_Leading_Bit:
        {
            // FindUMsb returns the highest set bit of the bit pattern, or all
            // bits set for zero; the result is signed and bitcast for unsigned
            // WGSL results.
            u_shape := arg_shapes[0]
            u_shape.scalar = .U32
            u_ty := spirv_shape_type_id(b, u_shape, .U32)
            src_u := arg0
            if arg_kinds[0] != .U32 {
                src_u = spirv_fctx_unary(ctx, Op_Bitcast, u_ty, arg0)
            }
            i_shape := res_shape
            i_shape.scalar = .I32
            i_ty := spirv_shape_type_id(b, i_shape, .I32)
            msb := spirv_fctx_glsl(ctx, GLSL_FindUMsb, i_ty, src_u)
            if scalar == .U32 {
                return spirv_fctx_unary(ctx, Op_Bitcast, res_ty_id, msb)
            }
            return msb
        }
    case .First_Trailing_Bit:
        return spirv_fctx_glsl(ctx, GLSL_FindILsb, res_ty_id, arg0)
    case .Extract_Bits:
        {
            // WGSL clamps past-the-end ranges; SPIR-V needs the same clamp to
            // stay defined.
            offset, count := spirv_fctx_clamp_bit_range(ctx, arg1, arg2)
            op := scalar == .I32 ? Op_BitFieldSExtract : Op_BitFieldUExtract
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, op, res_ty_id, id, arg0, offset, count)
            return id
        }
    case .Insert_Bits:
        {
            // Clamp the destination range the same way extractBits does.
            offset, count := spirv_fctx_clamp_bit_range(ctx, arg2, arg3)
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_BitFieldInsert, res_ty_id, id, arg0, arg1, offset, count)
            return id
        }

    // Packing and unpacking built-ins.
    case .Dot4_I8_Packed, .Dot4_U8_Packed:
        if arg_count < 2 {
            spirv_report_error(
                b,
                b.m.expressions[int(handle)].span,
                "packed dot product requires two arguments",
            )
            return 0
        }
        signed := kind.fun == .Dot4_I8_Packed
        if b.options.integer_dot_product {
            spirv_use_capability(b, Cap_DotProduct)
            spirv_use_capability(b, Cap_DotProductInput4x8BitPacked)
            if b.options.version_major < 1 ||
               (b.options.version_major == 1 && b.options.version_minor < 6) {
                spirv_use_extension(b, "SPV_KHR_integer_dot_product")
            }
            op := signed ? Op_SDotKHR : Op_UDotKHR
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, op, res_ty_id, id, arg0, arg1, PackedVectorFormat_4x8Bit)
            return id
        }
        return spirv_compile_packed_dot4_polyfill(ctx, arg0, arg1, res_ty_id, signed)
    case .Pack4x8_Snorm:
        return spirv_fctx_glsl(ctx, GLSL_PackSnorm4x8, res_ty_id, arg0)
    case .Pack4x8_Unorm:
        return spirv_fctx_glsl(ctx, GLSL_PackUnorm4x8, res_ty_id, arg0)
    case .Pack2x16_Snorm:
        return spirv_fctx_glsl(ctx, GLSL_PackSnorm2x16, res_ty_id, arg0)
    case .Pack2x16_Unorm:
        return spirv_fctx_glsl(ctx, GLSL_PackUnorm2x16, res_ty_id, arg0)
    case .Pack2x16_Float:
        return spirv_fctx_glsl(ctx, GLSL_PackHalf2x16, res_ty_id, arg0)
    case .Unpack4x8_Snorm:
        return spirv_fctx_glsl(ctx, GLSL_UnpackSnorm4x8, res_ty_id, arg0)
    case .Unpack4x8_Unorm:
        return spirv_fctx_glsl(ctx, GLSL_UnpackUnorm4x8, res_ty_id, arg0)
    case .Unpack2x16_Snorm:
        return spirv_fctx_glsl(ctx, GLSL_UnpackSnorm2x16, res_ty_id, arg0)
    case .Unpack2x16_Unorm:
        return spirv_fctx_glsl(ctx, GLSL_UnpackUnorm2x16, res_ty_id, arg0)
    case .Unpack2x16_Float:
        return spirv_fctx_glsl(ctx, GLSL_UnpackHalf2x16, res_ty_id, arg0)
    case .Frexp:
        return spirv_fctx_glsl(ctx, GLSL_FrexpStruct, res_ty_id, arg0)
    case .Modf:
        return spirv_fctx_glsl(ctx, GLSL_ModfStruct, res_ty_id, arg0)
    }
    spirv_report_unsupported(
        b,
        b.m.expressions[int(handle)].span,
        "unsupported math builtin in SPIR-V backend",
    )
    return 0
}

/*
Expands a packed 4x8-bit integer dot product when the device cannot use `OpSDot`/`OpUDot`
directly. Each byte is extracted from the packed operands and accumulated in the result type.
*/
spirv_compile_packed_dot4_polyfill :: proc(
    ctx: ^Spirv_Func_Ctx,
    arg0, arg1: u32,
    res_ty_id: u32,
    signed: bool,
) -> u32 {
    b := ctx.b
    a := arg0
    c := arg1
    if signed {
        // The packed operands arrive as u32; sign-extend each byte from i32.
        a = spirv_fctx_unary(ctx, Op_Bitcast, res_ty_id, arg0)
        c = spirv_fctx_unary(ctx, Op_Bitcast, res_ty_id, arg1)
    }

    // Extract each byte lane from both packed operands and accumulate the
    // products in the result type.
    extract_op := signed ? Op_BitFieldSExtract : Op_BitFieldUExtract
    eight := spirv_u32_constant(b, 8)
    acc := u32(0)
    for lane in 0 ..< 4 {
        shift := spirv_u32_constant(b, u32(lane * 8))
        a_lane := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, extract_op, res_ty_id, a_lane, a, shift, eight)
        c_lane := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, extract_op, res_ty_id, c_lane, c, shift, eight)
        product := spirv_fctx_binary(ctx, Op_IMul, res_ty_id, a_lane, c_lane)
        if lane == 0 {
            acc = product
        } else {
            acc = spirv_fctx_binary(ctx, Op_IAdd, res_ty_id, acc, product)
        }
    }
    return acc
}

/*
Splat a scalar value into a vector using OpCompositeConstruct.

Inputs:

- `ctx`: Function context.
- `scalar_id`: The id of the scalar operand.
- `size`: Vector width.
- `scalar_kind`: Component kind.

Returns:

- The id of the constructed vector.
*/
spirv_fctx_splat_scalar :: proc(
    ctx: ^Spirv_Func_Ctx,
    scalar_id: u32,
    size: u8,
    scalar_kind: Ir_Scalar_Kind,
) -> u32 {
    // Construct the vector by repeating the scalar component id.
    b := ctx.b
    vec_ty := spirv_vector_type_id(b, size, scalar_kind)
    id := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
    spirv_inst_word(&ctx.body, vec_ty)
    spirv_inst_word(&ctx.body, id)
    // Emit one component word per lane.
    for _ in 0 ..< int(size) {
        spirv_inst_word(&ctx.body, scalar_id)
    }
    spirv_inst_end(&ctx.body, start)
    return id
}

/*
Lower countLeadingZeros for scalar or vector integer operands.

Inputs:

- `ctx`: Function context.
- `res_shape`: Result shape.
- `res_ty_id`: SPIR-V result type id.
- `arg_id`: Operand id.
- `arg_shape`: Operand shape.

Returns:

- The id of the count, in the result type.

Note:

- Implemented as 31 - FindUMsb on the 32-bit operand bit pattern; FindUMsb
  yields all bits set for zero, so the subtraction produces 32 there.
- Only 32-bit operands are accepted; `spirv_compile_math_expr` rejects 64-bit
  operands because Vulkan's GLSL.std.450 bit scans are 32-bit only.
*/
spirv_compile_count_leading_zeros :: proc(
    ctx: ^Spirv_Func_Ctx,
    res_shape: Spirv_Type_Shape,
    res_ty_id: u32,
    arg_id: u32,
    arg_shape: Spirv_Type_Shape,
) -> u32 {
    b := ctx.b
    u_shape := arg_shape
    u_shape.scalar = .U32
    u_ty := spirv_shape_type_id(b, u_shape, .U32)
    src_u := arg_id
    if arg_shape.scalar != .U32 {
        src_u = spirv_fctx_unary(ctx, Op_Bitcast, u_ty, arg_id)
    }
    // FindUMsb accepts signed or unsigned integer operands and results and
    // reports the most significant set bit index, or all bits set for zero.
    msb := spirv_fctx_glsl(ctx, GLSL_FindUMsb, u_ty, src_u)
    thirty_one := spirv_int_splat_const(b, res_shape, .U32, 31)
    // 31 - msb: for zero msb is 0xFFFFFFFF, so 31 - (-1) == 32.
    result_u := spirv_fctx_binary(ctx, Op_ISub, u_ty, thirty_one, msb)
    if res_shape.scalar == .U32 {
        return result_u
    }
    return spirv_fctx_unary(ctx, Op_Bitcast, res_ty_id, result_u)
}

/*
Lower countTrailingZeros for scalar or vector integer operands.

Inputs:

- `ctx`: Function context.
- `res_shape`: Result shape.
- `res_ty_id`: SPIR-V result type id.
- `arg_id`: Operand id.
- `arg_shape`: Operand shape.

Returns:

- The id of the count, in the result type.

Note:

- FindILsb yields all bits set for zero, so an equality select maps that case
  to 32 before the u32 result is bitcast to the WGSL result type.
- Only 32-bit operands are accepted; `spirv_compile_math_expr` rejects 64-bit
  operands because Vulkan's GLSL.std.450 bit scans are 32-bit only.
*/
spirv_compile_count_trailing_zeros :: proc(
    ctx: ^Spirv_Func_Ctx,
    res_shape: Spirv_Type_Shape,
    res_ty_id: u32,
    arg_id: u32,
    arg_shape: Spirv_Type_Shape,
) -> u32 {
    // FindILsb reports all bits set for zero, so select 32 in that case.
    // The operand and result are bitcast between u32 and the WGSL kinds.
    b := ctx.b
    u_shape := arg_shape
    u_shape.scalar = .U32
    u_ty := spirv_shape_type_id(b, u_shape, .U32)
    src_u := arg_id
    if arg_shape.scalar != .U32 {
        src_u = spirv_fctx_unary(ctx, Op_Bitcast, u_ty, arg_id)
    }
    lsb := spirv_fctx_glsl(ctx, GLSL_FindILsb, u_ty, src_u)
    zero := spirv_splat_const_zero(b, u_shape, .U32)
    bool_shape := Spirv_Type_Shape {
        kind   = u_shape.kind,
        size   = u_shape.size,
        scalar = .Bool,
    }
    bool_ty := spirv_shape_type_id(b, bool_shape, .Bool)
    cond := spirv_fctx_binary(ctx, Op_IEqual, bool_ty, src_u, zero)
    thirty_two := spirv_int_splat_const(b, u_shape, .U32, 32)
    id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Select, u_ty, id, cond, thirty_two, lsb)
    if res_shape.scalar == .U32 {
        return id
    }
    return spirv_fctx_unary(ctx, Op_Bitcast, res_ty_id, id)
}

/*
Lower a WGSL barrier statement to OpControlBarrier.

Inputs:

- `ctx`: Function context.
- `kind`: Barrier flavour.

Note:

- Workgroup, storage and texture barriers execute at workgroup scope; storage barriers widen the
  memory scope to device, and subgroup barriers use subgroup scope with Capability
  GroupNonUniform.
*/
spirv_compile_barrier_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Barrier) {
    b := ctx.b
    exec_scope := spirv_u32_constant(b, Scope_Workgroup)
    mem_scope := spirv_u32_constant(b, Scope_Workgroup)
    semantics: u32 = MemSem_AcquireReleaseMask
    #partial switch kind.kind {
    case .Workgroup:
        semantics |= MemSem_WorkgroupMemoryMask
    case .Storage:
        mem_scope = spirv_u32_constant(b, Scope_Device)
        semantics |= MemSem_UniformMemoryMask
    case .Texture:
        semantics |= MemSem_ImageMemoryMask
    case .Subgroup:
        exec_scope = spirv_u32_constant(b, Scope_Subgroup)
        mem_scope = spirv_u32_constant(b, Scope_Subgroup)
        // Vulkan requires AcquireRelease barriers to name a supported storage
        // class; a subgroup barrier orders workgroup memory accesses.
        semantics |= MemSem_SubgroupMemoryMask | MemSem_WorkgroupMemoryMask
        spirv_use_capability(b, Cap_GroupNonUniform)
    }
    sem_id := spirv_u32_constant(b, semantics)
    spirv_fctx_emit(ctx, Op_ControlBarrier, exec_scope, mem_scope, sem_id)
}

/*
Report whether a scalar kind is a signed integer (i32 or i64).
*/
spirv_scalar_kind_is_signed_int :: proc(kind: Ir_Scalar_Kind) -> bool {
    // Only the signed integer kinds count as signed; callers use this to pick
    // signed or unsigned subgroup min/max opcodes.
    return kind == .I32 || kind == .I64
}

/*
Lower a subgroup collective (add, mul, min, max, and, or, xor) with its reduce or scan group
operation.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle for diagnostics.
- `kind`: Subgroup collective node.
- `result_ty`: Result type handle.

Returns:

- The id of the result value, or 0 when the operand or operation is not supported.

Note:

- All/Any are lowered as non-uniform votes before this point and are handled separately.
  OpGroupNonUniformIAdd/IMul cover both signednesses; min/max choose between the signed and
  unsigned opcodes.
*/
spirv_compile_subgroup_collective_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Subgroup_Collective,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // All/Any are vote operations handled earlier; every other collective
    // needs the arithmetic capability and a reduce/scan group operation.
    b := ctx.b
    arg_id := spirv_compile_expr(ctx, kind.argument)
    if b.failed {
        return 0
    }
    arg_ty := b.m.expressions[int(kind.argument)].ty
    shape, shape_ok := spirv_get_type_shape(b, arg_ty)
    if !shape_ok {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "subgroup operation on unsupported type",
        )
        return 0
    }
    scope := spirv_u32_constant(b, Scope_Subgroup)
    result_ty_id := spirv_type_id(b, result_ty)
    id := spirv_new_id(b)
    spirv_use_capability(b, Cap_GroupNonUniform)
    if kind.op == .All || kind.op == .Any {
        spirv_use_capability(b, Cap_GroupNonUniformVote)
        op := kind.op == .All ? Op_GroupNonUniformAll : Op_GroupNonUniformAny
        spirv_fctx_emit_typed(ctx, op, result_ty_id, id, scope, arg_id)
        return id
    }
    spirv_use_capability(b, Cap_GroupNonUniformArithmetic)
    scalar := shape.scalar
    float := spirv_scalar_kind_is_float(scalar)
    op: u32
    #partial switch kind.op {
    case .Add:
        op = float ? Op_GroupNonUniformFAdd : Op_GroupNonUniformIAdd
    case .Mul:
        op = float ? Op_GroupNonUniformFMul : Op_GroupNonUniformIMul
    case .Min:
        if float {
            op = Op_GroupNonUniformFMin
        } else if spirv_scalar_kind_is_signed_int(scalar) {
            op = Op_GroupNonUniformSMin
        } else {
            op = Op_GroupNonUniformUMin
        }
    case .Max:
        if float {
            op = Op_GroupNonUniformFMax
        } else if spirv_scalar_kind_is_signed_int(scalar) {
            op = Op_GroupNonUniformSMax
        } else {
            op = Op_GroupNonUniformUMax
        }
    case .And:
        op = scalar == .Bool ? Op_GroupNonUniformLogicalAnd : Op_GroupNonUniformBitwiseAnd
    case .Or:
        op = scalar == .Bool ? Op_GroupNonUniformLogicalOr : Op_GroupNonUniformBitwiseOr
    case .Xor:
        op = scalar == .Bool ? Op_GroupNonUniformLogicalXor : Op_GroupNonUniformBitwiseXor
    case .All, .Any:
    }
    if op == 0 {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "unsupported subgroup collective operation",
        )
        return 0
    }
    group_op: u32
    #partial switch kind.collective_op {
    case .Reduce:
        group_op = GroupOp_Reduce
    case .Inclusive_Scan:
        group_op = GroupOp_InclusiveScan
    case .Exclusive_Scan:
        group_op = GroupOp_ExclusiveScan
    }
    spirv_fctx_emit_typed(ctx, op, result_ty_id, id, scope, group_op, arg_id)
    return id
}

/*
Lower subgroupBallot to OpGroupNonUniformBallot.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle (unused).
- `kind`: Ballot node.
- `result_ty`: Result type handle.

Returns:

- The id of the ballot mask value.

Note:

- A missing predicate defaults to a true constant, as WGSL specifies.
*/
spirv_compile_subgroup_ballot_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Subgroup_Ballot,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // A missing predicate defaults to true, matching subgroupBallot().
    b := ctx.b
    predicate_id: u32
    if predicate, has := kind.predicate.?; has {
        predicate_id = spirv_compile_expr(ctx, predicate)
    } else {
        predicate_id = spirv_scalar_constant_kind(b, .Bool, Ir_Scalar_Value(true))
    }
    if b.failed {
        return 0
    }
    // Ballots use subgroup scope and need the ballot capability.
    scope := spirv_u32_constant(b, Scope_Subgroup)
    spirv_use_capability(b, Cap_GroupNonUniform)
    spirv_use_capability(b, Cap_GroupNonUniformBallot)
    id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_GroupNonUniformBallot,
        spirv_type_id(b, result_ty),
        id,
        scope,
        predicate_id,
    )
    _ = handle
    return id
}

/*
Lower subgroupElect to OpGroupNonUniformElect.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle (unused).
- `kind`: Elect node (unused).
- `result_ty`: Result type handle.

Returns:

- The id of the bool result.
*/
spirv_compile_subgroup_elect_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Subgroup_Elect,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // subgroupElect takes no operand beyond the subgroup scope.
    b := ctx.b
    // Elect needs only subgroup scope and the non-uniform capability.
    scope := spirv_u32_constant(b, Scope_Subgroup)
    spirv_use_capability(b, Cap_GroupNonUniform)
    id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_GroupNonUniformElect, spirv_type_id(b, result_ty), id, scope)
    _ = handle
    _ = kind
    return id
}

/*
Lower subgroup broadcast, shuffle and quad operations.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle for diagnostics.
- `kind`: Gather node with its mode and optional index.
- `result_ty`: Result type handle.

Returns:

- The id of the result value, or 0 when the index operand is missing.

Note:

- Shuffle indices are bitcast to u32 when they are not already, and each mode requests the
  capability SPIR-V requires for it.
*/
spirv_compile_subgroup_gather_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Subgroup_Gather,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // broadcastFirst needs no index; the other modes read one and must widen
    // it to u32 before emitting the shuffle or quad instruction.
    b := ctx.b
    arg_id := spirv_compile_expr(ctx, kind.argument)
    if b.failed {
        return 0
    }
    result_ty_id := spirv_type_id(b, result_ty)
    scope := spirv_u32_constant(b, Scope_Subgroup)
    spirv_use_capability(b, Cap_GroupNonUniform)
    id := spirv_new_id(b)
    switch kind.mode {
    case .Broadcast_First:
        spirv_use_capability(b, Cap_GroupNonUniformBallot)
        spirv_fctx_emit_typed(
            ctx,
            Op_GroupNonUniformBroadcastFirst,
            result_ty_id,
            id,
            scope,
            arg_id,
        )
        return id
    case .Broadcast, .Shuffle, .Shuffle_Down, .Shuffle_Up, .Shuffle_Xor, .Quad_Broadcast:
        index, has := kind.index.?
        if !has {
            spirv_report_unsupported(
                b,
                b.m.expressions[int(handle)].span,
                "subgroup gather is missing its index operand",
            )
            return 0
        }
        index_id := spirv_compile_expr(ctx, index)
        if b.failed {
            return 0
        }
        index_ty := b.m.expressions[int(index)].ty
        index_shape, index_shape_ok := spirv_get_type_shape(b, index_ty)
        if index_shape_ok && index_shape.kind == .Scalar && index_shape.scalar != .U32 {
            index_id = spirv_fctx_unary(ctx, Op_Bitcast, spirv_scalar_type_id(b, .U32), index_id)
        }
        switch kind.mode {
        case .Broadcast, .Shuffle:
            spirv_use_capability(b, Cap_GroupNonUniformShuffle)
            spirv_fctx_emit_typed(
                ctx,
                Op_GroupNonUniformShuffle,
                result_ty_id,
                id,
                scope,
                arg_id,
                index_id,
            )
        case .Shuffle_Down:
            spirv_use_capability(b, Cap_GroupNonUniformShuffleRelative)
            spirv_fctx_emit_typed(
                ctx,
                Op_GroupNonUniformShuffleDown,
                result_ty_id,
                id,
                scope,
                arg_id,
                index_id,
            )
        case .Shuffle_Up:
            spirv_use_capability(b, Cap_GroupNonUniformShuffleRelative)
            spirv_fctx_emit_typed(
                ctx,
                Op_GroupNonUniformShuffleUp,
                result_ty_id,
                id,
                scope,
                arg_id,
                index_id,
            )
        case .Shuffle_Xor:
            spirv_use_capability(b, Cap_GroupNonUniformShuffle)
            spirv_fctx_emit_typed(
                ctx,
                Op_GroupNonUniformShuffleXor,
                result_ty_id,
                id,
                scope,
                arg_id,
                index_id,
            )
        case .Quad_Broadcast:
            spirv_use_capability(b, Cap_GroupNonUniformQuad)
            spirv_fctx_emit_typed(
                ctx,
                Op_GroupNonUniformQuadBroadcast,
                result_ty_id,
                id,
                scope,
                arg_id,
                index_id,
            )
        case .Broadcast_First, .Quad_Swap_X, .Quad_Swap_Y, .Quad_Swap_Diagonal:
            unreachable()
        }
        return id
    case .Quad_Swap_X, .Quad_Swap_Y, .Quad_Swap_Diagonal:
        spirv_use_capability(b, Cap_GroupNonUniformQuad)
        direction: u32
        #partial switch kind.mode {
        case .Quad_Swap_X:
            direction = 0
        case .Quad_Swap_Y:
            direction = 1
        case .Quad_Swap_Diagonal:
            direction = 2
        }
        spirv_fctx_emit_typed(
            ctx,
            Op_GroupNonUniformQuadSwap,
            result_ty_id,
            id,
            scope,
            arg_id,
            spirv_u32_constant(b, direction),
        )
        return id
    }
    return 0
}

/*
Describe the atomic (or plain) pointee behind a pointer expression.

Inputs:

- `b`: Module.
- `pointer_handle`: Expression handle to inspect.

Returns:

- `scalar`: Scalar kind of the atomic or plain pointee.
- `space`: Address space of the pointer.
- `vector2`: Whether the pointee is an `atomic<vec2u>` pair.
- `ok`: Whether the pointer type could be inspected.

Note:

- `atomic<vec2u>` is represented as a single u64 word by this backend, which is
  why the vector case is reported separately.
*/
spirv_atomic_pointer_info :: proc(
    b: ^Spirv_Module,
    pointer_handle: Ir_Expr_Handle,
) -> (
    scalar: Ir_Scalar_Kind,
    space: Ir_Address_Space,
    vector2: bool,
    ok: bool,
) {
    // Guard every handle lookup so a malformed expression reports failure
    // instead of indexing past the end of the IR tables.
    if int(pointer_handle) >= len(b.m.expressions) {
        return .U32, .Ir_Function, false, false
    }
    ptr_ty := b.m.expressions[int(pointer_handle)].ty
    if int(ptr_ty) >= len(b.m.types) {
        return .U32, .Ir_Function, false, false
    }
    ptr, is_ptr := ir_type_get(b.m, ptr_ty).inner.(Ir_Pointer_Type)
    if !is_ptr {
        return .U32, .Ir_Function, false, false
    }
    if int(ptr.base) >= len(b.m.types) {
        return .U32, ptr.address_space, false, false
    }
    #partial switch inner in ir_type_get(b.m, ptr.base).inner {
    case Ir_Atomic_Type:
        return inner.scalar, ptr.address_space, inner.vector_size == 2, true
    case Ir_Scalar_Type:
        return inner.kind, ptr.address_space, false, true
    }
    return .U32, ptr.address_space, false, false
}

/*
Lower an atomic statement (load, store, add, min/max, bitwise, exchange or compare-exchange
weak).

Inputs:

- `ctx`: Function context.
- `kind`: Atomic statement node.

Note:

- The pointer address space selects workgroup or device scope, and 64-bit and atomic<vec2u>
  operations request Capability Int64Atomics.
- AtomicStoreMax and atomicStoreMin are only produced for atomic<vec2u>, so they always use the
  unsigned opcodes. Compare-exchange weak builds its result struct as (old value, exchanged
  bool) from the returned value and an equality test against the comparator.
*/
spirv_compile_atomic_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Atomic) {
    // Resolve the pointer, the optional value and comparison operands and
    // the optional result handle before picking the instruction.
    // atomicStoreMax/Min only exist for atomic<vec2u>, which is stored as one
    // u64 word, so those two always use the unsigned opcodes.
    // Compare-exchange weak returns (old value, exchanged bool).
    b := ctx.b
    ptr_id := spirv_compile_expr(ctx, kind.pointer)
    scalar, space, vector2, ok := spirv_atomic_pointer_info(b, kind.pointer)
    if !ok {
        spirv_report_unsupported(b, {}, "atomic statement pointer has unsupported type")
        return
    }
    if scalar == .I64 || scalar == .U64 || vector2 {
        spirv_use_capability(b, Cap_Int64Atomics)
    }
    scope_const := spirv_u32_constant(b, space == .Work_Group ? Scope_Workgroup : Scope_Device)
    semantics_const := spirv_u32_constant(b, MemSem_MaskNone)
    op_scalar := scalar
    if vector2 {
        op_scalar = .U64
    }
    scalar_ty_id := spirv_scalar_type_id(b, op_scalar)
    value_id := u32(0)
    if value, has_value := kind.value.?; has_value {
        value_id = spirv_compile_expr(ctx, value)
        if vector2 {
            bits_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_Bitcast, scalar_ty_id, bits_id, value_id)
            value_id = bits_id
        }
    }
    compare_id := u32(0)
    if compare, has_compare := kind.compare.?; has_compare {
        compare_id = spirv_compile_expr(ctx, compare)
    }
    if b.failed {
        return
    }
    result_id := u32(0)
    result_handle: Maybe(Ir_Expr_Handle)
    if res, has_res := kind.result.?; has_res {
        result_handle = res
    }
    result_shape_ty_id := scalar_ty_id

    #partial switch kind.fun {
    case .Load:
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicLoad,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
        )
    case .Store:
        spirv_fctx_emit(ctx, Op_AtomicStore, ptr_id, scope_const, semantics_const, value_id)
    case .Add:
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicIAdd,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .Subtract:
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicISub,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .Max:
        op := scalar == .I32 || scalar == .I64 ? Op_AtomicSMax : Op_AtomicUMax
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            op,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .Min:
        op := scalar == .I32 || scalar == .I64 ? Op_AtomicSMin : Op_AtomicUMin
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            op,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .Store_Max:
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicUMax,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .Store_Min:
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicUMin,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .And:
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicAnd,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .Or:
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicOr,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .Xor:
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicXor,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .Exchange:
        result_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicExchange,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
            value_id,
        )
    case .Compare_Exchange_Weak:
        old_id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicCompareExchange,
            scalar_ty_id,
            old_id,
            ptr_id,
            scope_const,
            semantics_const,
            semantics_const,
            value_id,
            compare_id,
        )
        bool_ty := spirv_scalar_type_id(b, .Bool)
        exchanged_id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_IEqual, bool_ty, exchanged_id, old_id, compare_id)
        if res, has_res := result_handle.?; has_res {
            result_shape_ty_id = spirv_type_id(b, b.m.expressions[int(res)].ty)
        }
        struct_id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_CompositeConstruct,
            result_shape_ty_id,
            struct_id,
            old_id,
            exchanged_id,
        )
        result_id = struct_id
    }
    if res, has_res := result_handle.?; has_res {
        ctx.expr_cache[res] = result_id
    }
}

/*
Emit a workgroup-scope control barrier with acquire/release workgroup memory
semantics.

Used by `spirv_compile_workgroup_uniform_load_expr` and the workgroup
zero-initialisation prologue.
*/
spirv_emit_workgroup_barrier :: proc(ctx: ^Spirv_Func_Ctx) {
    b := ctx.b
    // Workgroup execution and memory scope with acquire/release semantics.
    scope := spirv_u32_constant(b, Scope_Workgroup)
    // Workgroup-memory semantics order accesses made by the workgroup.
    sem := spirv_u32_constant(b, MemSem_AcquireReleaseMask | MemSem_WorkgroupMemoryMask)
    spirv_fctx_emit(ctx, Op_ControlBarrier, scope, scope, sem)
}

/*
Lower workgroupUniformLoad.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle (unused).
- `kind`: Load node.
- `result_ty`: Result type handle.

Returns:

- The id of the loaded value.

Note:

- A workgroup barrier is emitted before and after the load so the value is uniform across the
  workgroup, matching WGSL and the HLSL backend.
- Atomic workgroup variables are read with OpAtomicLoad using relaxed semantics inside those
  barriers.
*/
spirv_compile_workgroup_uniform_load_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Workgroup_Uniform_Load,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // A barrier before and after the load keeps the value uniform across the
    // workgroup; atomic variables are read with OpAtomicLoad inside them.
    b := ctx.b
    ptr_id := spirv_compile_expr(ctx, kind.pointer)
    // WGSL performs a workgroup barrier before and after the load so that the
    // loaded value is uniform across the workgroup.
    spirv_emit_workgroup_barrier(ctx)
    scalar, _, _, atomic := spirv_atomic_pointer_info(b, kind.pointer)
    if atomic {
        scope := spirv_u32_constant(b, Scope_Workgroup)
        sem := spirv_u32_constant(b, MemSem_MaskNone)
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AtomicLoad,
            spirv_scalar_type_id(b, scalar),
            id,
            ptr_id,
            scope,
            sem,
        )
        spirv_emit_workgroup_barrier(ctx)
        return id
    }
    id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, spirv_type_id(b, result_ty), id, ptr_id)
    spirv_emit_workgroup_barrier(ctx)
    _ = handle
    return id
}

/*
Return the `Ir_Image_Type` behind an expression handle.

Inputs:

- `b`: Module.
- `handle`: Expression handle to inspect.

Returns:

- `image`: Image description of the expression.
- `ok`: `true` when the handle names an image.
*/
spirv_image_type_from_expr :: proc(
    b: ^Spirv_Module,
    handle: Ir_Expr_Handle,
) -> (
    image: Ir_Image_Type,
    ok: bool,
) {
    // The handle must name an Image_Type; callers report anything else as an
    // unsupported texture operand.
    if int(handle) >= len(b.m.expressions) {
        return {}, false
    }
    ty := b.m.expressions[int(handle)].ty
    if int(ty) >= len(b.m.types) {
        return {}, false
    }
    img, is_img := ir_type_get(b.m, ty).inner.(Ir_Image_Type)
    return img, is_img
}

/*
Return the scalar kind of an expression's shape.

Inputs:

- `b`: Module.
- `handle`: Expression handle to inspect.

Returns:

- The component kind, defaulting to f32 when the shape is unknown.

Note:

- Used to choose the coordinate integer kind of texture loads/stores.
*/
spirv_image_scalar_component_kind :: proc(
    b: ^Spirv_Module,
    handle: Ir_Expr_Handle,
) -> Ir_Scalar_Kind {
    // f32 is the safe default when the shape cannot be determined.
    if int(handle) >= len(b.m.expressions) {
        return .F32
    }
    // Coordinate kinds come from the expression's component kind.
    shape, ok := spirv_get_type_shape(b, b.m.expressions[int(handle)].ty)
    if ok {
        return shape.scalar
    }
    return .F32
}

/*
Convert an image coordinate and optional array index into one coordinate vector of the target
component kind.

Inputs:

- `ctx`: Function context.
- `coordinate`: IR coordinate expression.
- `array_index`: Optional array layer index for arrayed images; target_kind - component kind
  required by the SPIR-V instruction.

Returns:

- The id of the coordinate operand.

Note:

- Arrayed images append the index as the last component, building a 2-component vector from a
  scalar coordinate or extending a vector by one.
*/
spirv_combine_image_coordinates :: proc(
    ctx: ^Spirv_Func_Ctx,
    coordinate: Ir_Expr_Handle,
    array_index: Maybe(Ir_Expr_Handle),
    target_kind: Ir_Scalar_Kind,
) -> u32 {
    b := ctx.b
    coord_id := spirv_compile_expr(ctx, coordinate)
    coord_expr := &b.m.expressions[int(coordinate)]
    coord_shape, coord_ok := spirv_get_type_shape(b, coord_expr.ty)
    if !coord_ok {
        spirv_report_unsupported(b, coord_expr.span, "unsupported image coordinate type")
        return coord_id
    }
    coord_kind := coord_shape.scalar
    // Convert coordinate to the target component kind if necessary.
    if coord_kind != target_kind {
        coord_shape.scalar = target_kind
        coord_id = spirv_compile_numeric_conversion(
            ctx,
            coord_id,
            Spirv_Type_Shape {
                kind   = coord_shape.kind,
                size   = coord_shape.size,
                scalar = target_kind,
            },
            coord_kind,
            target_kind,
        )
        coord_kind = target_kind
    }
    idx_handle, has_idx := array_index.?
    if !has_idx {
        return coord_id
    }
    idx_id := spirv_compile_expr(ctx, idx_handle)
    idx_expr := &b.m.expressions[int(idx_handle)]
    idx_shape, idx_ok := spirv_get_type_shape(b, idx_expr.ty)
    if !idx_ok {
        spirv_report_unsupported(b, idx_expr.span, "unsupported image array index type")
        return coord_id
    }
    if idx_shape.scalar != target_kind {
        idx_id = spirv_compile_numeric_conversion(
            ctx,
            idx_id,
            Spirv_Type_Shape{kind = .Scalar, scalar = target_kind},
            idx_shape.scalar,
            target_kind,
        )
    }
    // Build the combined coordinate vector.
    if coord_shape.kind == .Scalar {
        vec_ty := spirv_vector_type_id(b, 2, target_kind)
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, vec_ty)
        spirv_inst_word(&ctx.body, id)
        spirv_inst_word(&ctx.body, coord_id)
        spirv_inst_word(&ctx.body, idx_id)
        spirv_inst_end(&ctx.body, start)
        return id
    }
    if coord_shape.kind == .Vector {
        new_size := coord_shape.size + 1
        vec_ty := spirv_vector_type_id(b, new_size, target_kind)
        scalar_ty := spirv_scalar_type_id(b, target_kind)
        comps := make([dynamic]u32, 0, int(coord_shape.size) + 1, b.allocator)
        for i in 0 ..< int(coord_shape.size) {
            comp := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_CompositeExtract, scalar_ty, comp, coord_id, u32(i))
            append(&comps, comp)
        }
        append(&comps, idx_id)
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, vec_ty)
        spirv_inst_word(&ctx.body, id)
        for c in comps {
            spirv_inst_word(&ctx.body, c)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    }
    return coord_id
}

/*
Convert an expression value to f32, preserving its shape.

Inputs:

- `ctx`: Function context.
- `id`: Value id.
- `ir_type`: IR type of the value.

Returns:

- The id of the f32 value, or id when it is already f32 or has no shape.
*/
spirv_convert_expr_to_f32 :: proc(ctx: ^Spirv_Func_Ctx, id: u32, ir_type: Ir_Type_Handle) -> u32 {
    // Only the component kind changes; the shape is preserved.
    b := ctx.b
    shape, ok := spirv_get_type_shape(b, ir_type)
    if !ok || shape.scalar == .F32 {
        return id
    }
    // Convert the component kind while keeping the scalar or vector width.
    return spirv_compile_numeric_conversion(
        ctx,
        id,
        Spirv_Type_Shape{kind = shape.kind, size = shape.size, scalar = .F32},
        shape.scalar,
        .F32,
    )
}

/*
Convert an expression value to u32, preserving its shape.

Inputs:

- `ctx`: Function context.
- `id`: Value id.
- `ir_type`: IR type of the value.

Returns:

- The id of the u32 value, or id when it is already u32 or has no shape.
*/
spirv_convert_expr_to_u32_scalar :: proc(
    ctx: ^Spirv_Func_Ctx,
    id: u32,
    ir_type: Ir_Type_Handle,
) -> u32 {
    // Used for image levels, which SPIR-V requires as u32.
    b := ctx.b
    shape, ok := spirv_get_type_shape(b, ir_type)
    if !ok || shape.scalar == .U32 {
        return id
    }
    // Convert the component kind while keeping the scalar or vector width.
    return spirv_compile_numeric_conversion(
        ctx,
        id,
        Spirv_Type_Shape{kind = shape.kind, size = shape.size, scalar = .U32},
        shape.scalar,
        .U32,
    )
}

/*
Lower textureSample, textureSampleBias, textureSampleLevel, textureSampleCompare and their
friends to OpImageSample*.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle for diagnostics.
- `kind`: Sample node.
- `result_ty`: Result type handle.

Returns:

- The id of the sampled value, or 0 when an operand is unsupported.

Note:

- The sampler is combined with the image through OpSampledImage, the level selector picks
  implicit, explicit-Lod or gradient sampling, and image operands are emitted in image-operand
  mask-bit order.
- Depth images sampled without a depth reference produce a vector result and only component 0 is
  extracted for the caller.
*/
spirv_compile_image_sample_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Sample,
    result_ty: Ir_Type_Handle,
) -> u32 {
    b := ctx.b
    // Resolve the image type and combine the image and sampler operands.
    image, image_ok := spirv_image_type_from_expr(b, kind.image)
    if !image_ok {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "image sample operand is not an image",
        )
        return 0
    }
    image_id := spirv_compile_expr(ctx, kind.image)
    sampler_id := spirv_compile_expr(ctx, kind.sampler)
    image_ty_id := spirv_type_id(b, b.m.expressions[int(kind.image)].ty)
    sampled_image_ty := spirv_sampled_image_type_for(b, image_ty_id)
    sampled_image_id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_SampledImage,
        sampled_image_ty,
        sampled_image_id,
        image_id,
        sampler_id,
    )

    coords_id := spirv_combine_image_coordinates(ctx, kind.coordinate, kind.array_index, .F32)
    if b.failed {
        return 0
    }

    offset_id := u32(0)
    has_offset := false
    if offset, has := kind.offset.?; has {
        offset_id = spirv_compile_expr(ctx, offset)
        has_offset = true
    }
    depth_id := u32(0)
    has_depth := false
    if dref, has := kind.depth_ref.?; has {
        depth_id = spirv_compile_expr(ctx, dref)
        has_depth = true
    }
    if b.failed {
        return 0
    }

    // Level parameters.
    bias_id := u32(0)
    lod_id := u32(0)
    grad_dx := u32(0)
    grad_dy := u32(0)
    implicit := false
    explicit := false
    has_lod_operand := false
    has_bias := false
    has_grad := false
    switch level in kind.level {
    case Ir_Sample_Auto:
        implicit = true
    case Ir_Sample_Bias:
        implicit = true
        bias_id = spirv_compile_expr(ctx, level.expr)
        has_bias = true
    case Ir_Sample_Zero:
        explicit = true
        lod_id = spirv_f32_constant(b, 0.0)
        has_lod_operand = true
    case Ir_Sample_One:
        explicit = true
        lod_id = spirv_f32_constant(b, 1.0)
        has_lod_operand = true
    case Ir_Sample_Base_Clamp:
        explicit = true
        lod_id = spirv_f32_constant(b, 0.0)
        has_lod_operand = true
    case Ir_Sample_Exact:
        explicit = true
        lvl_id := spirv_compile_expr(ctx, level.expr)
        lvl_ty := b.m.expressions[int(level.expr)].ty
        lod_id = spirv_convert_expr_to_f32(ctx, lvl_id, lvl_ty)
        has_lod_operand = true
    case Ir_Sample_Gradient:
        explicit = true
        grad_dx = spirv_compile_expr(ctx, level.dx)
        grad_dy = spirv_compile_expr(ctx, level.dy)
        has_grad = true
    }
    if b.failed {
        return 0
    }

    // Depth images sampled without a depth reference return a vector; keep
    // only component 0 for the WGSL result.
    needs_sub_access := image.class == .Depth && !has_depth
    instruction_result_ty := spirv_type_id(b, result_ty)
    vec4_f32 := spirv_vector_type_id(b, 4, .F32)
    if needs_sub_access {
        instruction_result_ty = vec4_f32
    }

    op: u32
    if has_depth {
        op = explicit ? Op_ImageSampleDrefExplicitLod : Op_ImageSampleDrefImplicitLod
    } else {
        op = explicit ? Op_ImageSampleExplicitLod : Op_ImageSampleImplicitLod
    }
    op_id := spirv_new_id(b)
    // Build the image-operand mask; operands are emitted in mask-bit order.
    mask: u32 = 0
    if has_bias {
        mask |= ImgOp_BiasMask
    }
    if has_lod_operand {
        mask |= ImgOp_LodMask
    }
    if has_grad {
        mask |= ImgOp_GradMask
    }
    if has_offset {
        mask |= ImgOp_ConstOffsetMask
    }
    start := spirv_inst_begin(&ctx.body, op)
    spirv_inst_word(&ctx.body, instruction_result_ty)
    spirv_inst_word(&ctx.body, op_id)
    spirv_inst_word(&ctx.body, sampled_image_id)
    spirv_inst_word(&ctx.body, coords_id)
    if has_depth {
        spirv_inst_word(&ctx.body, depth_id)
    }
    if mask != 0 {
        spirv_inst_word(&ctx.body, mask)
        if has_bias {
            spirv_inst_word(&ctx.body, bias_id)
        }
        if has_lod_operand {
            spirv_inst_word(&ctx.body, lod_id)
        }
        if has_grad {
            spirv_inst_word(&ctx.body, grad_dx)
            spirv_inst_word(&ctx.body, grad_dy)
        }
        if has_offset {
            spirv_inst_word(&ctx.body, offset_id)
        }
    }
    spirv_inst_end(&ctx.body, start)

    if needs_sub_access {
        final_id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_CompositeExtract,
            spirv_type_id(b, result_ty),
            final_id,
            op_id,
            0,
        )
        return final_id
    }
    return op_id
}

/*
Lower textureLoad to OpImageFetch (sampled) or OpImageRead (storage).

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle for diagnostics.
- `kind`: Load node.
- `result_ty`: Result type handle.

Returns:

- The id of the texel value, or 0 when the image operand is unsupported.

Note:

- Levels and sample indices are passed through the Lod and Sample image operand masks; depth
  images produce a vector result and only component 0 is kept.
*/
spirv_compile_image_load_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Load,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // Storage textures read with OpImageRead, sampled ones fetch.
    // Depth textures return a four-component result, so component 0 is
    // extracted for the caller's result type.
    b := ctx.b
    image, image_ok := spirv_image_type_from_expr(b, kind.image)
    if !image_ok {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "image load operand is not an image",
        )
        return 0
    }
    image_id := spirv_compile_expr(ctx, kind.image)
    coord_kind := spirv_image_scalar_component_kind(b, kind.coordinate)
    if coord_kind != .I32 && coord_kind != .U32 {
        coord_kind = .I32
    }
    coords_id := spirv_combine_image_coordinates(ctx, kind.coordinate, kind.array_index, coord_kind)
    if b.failed {
        return 0
    }
    level_id := u32(0)
    has_level := false
    if level, has := kind.level.?; has {
        level_id = spirv_compile_expr(ctx, level)
        has_level = true
    }
    sample_id := u32(0)
    has_sample := false
    if sample, has := kind.sample_index.?; has {
        sample_id = spirv_compile_expr(ctx, sample)
        has_sample = true
    }
    if b.failed {
        return 0
    }
    op := image.class == .Storage ? Op_ImageRead : Op_ImageFetch
    needs_sub_access := image.class == .Depth
    instruction_result_ty := spirv_type_id(b, result_ty)
    if needs_sub_access {
        instruction_result_ty = spirv_vector_type_id(b, 4, .F32)
    }
    op_id := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, op)
    spirv_inst_word(&ctx.body, instruction_result_ty)
    spirv_inst_word(&ctx.body, op_id)
    spirv_inst_word(&ctx.body, image_id)
    spirv_inst_word(&ctx.body, coords_id)
    mask: u32 = 0
    if has_level {
        mask |= ImgOp_LodMask
    }
    if has_sample {
        mask |= ImgOp_SampleMask
    }
    if mask != 0 {
        spirv_inst_word(&ctx.body, mask)
        if has_level {
            spirv_inst_word(&ctx.body, level_id)
        }
        if has_sample {
            spirv_inst_word(&ctx.body, sample_id)
        }
    }
    spirv_inst_end(&ctx.body, start)
    if needs_sub_access {
        final_id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_CompositeExtract,
            spirv_type_id(b, result_ty),
            final_id,
            op_id,
            0,
        )
        return final_id
    }
    return op_id
}

/*
Describe how many coordinate components an image dimension consumes.

Inputs:

- `dim`: Image dimension.

Returns:

- `dim_coords`: Number of coordinate components consumed.
- `arrayed`: Whether the image is arrayed.
- `is_3d`: Whether the image is three-dimensional.

Note:

- Cube images use a two-component coordinate; only D3 uses three.
*/
spirv_image_dimension_components :: proc(
    dim: Ir_Image_Dimension,
) -> (
    dim_coords: int,
    arrayed: bool,
    is_3d: bool,
) {
    // Cube images use a two-component coordinate; only D3 uses three.
    #partial switch dim {
    case .D1:
        return 1, false, false
    case .D2:
        return 2, false, false
    case .D2_Array:
        return 2, true, false
    case .D3:
        return 3, false, true
    case .Cube:
        return 2, false, false
    case .Cube_Array:
        return 2, true, false
    case .D2_Multisampled:
        return 2, false, false
    }
    // Unknown dimensions default to a 2D coordinate.
    return 2, false, false
}

/*
Emit the size query for an image.

Inputs:

- `ctx`: Function context.
- `image_id`: Image operand id.
- `image_ty_id`: SPIR-V type id of the image (unused today).
- `image`: Image description.
- `level`: Optional mip level expression.

Returns:

- `extended_id`: Id of the query result.
- `extended_ty`: SPIR-V type id of the query result.
- `dim_coords`: Number of coordinate components.
- `arrayed`: Whether the image is arrayed.

Note:

- Storage and multisampled images use `OpImageQuerySize`; other sampled images
  use `OpImageQuerySizeLod` with the level converted to u32, defaulting to 0.
*/
spirv_query_image_size :: proc(
    ctx: ^Spirv_Func_Ctx,
    image_id: u32,
    image_ty_id: u32,
    image: Ir_Image_Type,
    level: Maybe(Ir_Expr_Handle),
) -> (
    extended_id: u32,
    extended_ty: u32,
    dim_coords: int,
    arrayed: bool,
) {
    // OpImageQuerySize is valid for storage and multisampled images; other
    // sampled images need the explicit Lod form.
    b := ctx.b
    spirv_use_capability(b, Cap_ImageQuery)
    dim_coords, arrayed, _ = spirv_image_dimension_components(image.dimension)
    ext_components := min(dim_coords + (arrayed ? 1 : 0), 4)
    if ext_components == 1 {
        extended_ty = spirv_scalar_type_id(b, .U32)
    } else {
        extended_ty = spirv_vector_type_id(b, u8(ext_components), .U32)
    }
    extended_id = spirv_new_id(b)
    use_size := image.class == .Storage || image.dimension == .D2_Multisampled
    if use_size {
        spirv_fctx_emit_typed(ctx, Op_ImageQuerySize, extended_ty, extended_id, image_id)
        return
    }
    level_id: u32
    if lvl, has := level.?; has {
        lvl_id := spirv_compile_expr(ctx, lvl)
        level_id = spirv_convert_expr_to_u32_scalar(ctx, lvl_id, b.m.expressions[int(lvl)].ty)
    } else {
        level_id = spirv_u32_constant(b, 0)
    }
    spirv_fctx_emit_typed(ctx, Op_ImageQuerySizeLod, extended_ty, extended_id, image_id, level_id)
    return
}

/*
Lower a texture atomic operation to OpImageTexelPointer plus OpAtomic*.

Inputs:

- `ctx`: Function context.
- `kind`: Image atomic statement node.

Note:

- Only module-scope storage textures in the atomic access mode are accepted. The texel pointer
  uses sample 0 and device scope with relaxed memory semantics.
*/
spirv_compile_image_atomic_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Image_Atomic) {
    // Only a module-scope storage texture can produce the texel pointer the
    // atomic instructions operate on.
    b := ctx.b
    image, image_ok := spirv_image_type_from_expr(b, kind.image)
    if !image_ok {
        spirv_report_unsupported(b, {}, "texture atomic operand is not an image")
        return
    }
    if image.class != .Storage || image.access != .Atomic {
        spirv_report_unsupported(b, {}, "texture atomic operand requires an atomic storage texture")
        return
    }
    image_ptr_id: u32
    if int(kind.image) < len(b.m.expressions) {
        image_expr := &b.m.expressions[int(kind.image)]
        if global_ref, is_global := image_expr.kind.(Ir_Expr_Global_Reference); is_global {
            image_ptr_id = spirv_global_variable_id(b, global_ref.global)
        }
    }
    if image_ptr_id == 0 {
        spirv_report_unsupported(
            b,
            {},
            "SPIR-V texture atomics currently require a module-scope storage texture",
        )
        return
    }
    scalar := image.scalar
    if scalar == .I64 || scalar == .U64 {
        spirv_use_capability(b, Cap_Int64Atomics)
    }
    coord_kind := spirv_image_scalar_component_kind(b, kind.coordinate)
    if coord_kind != .I32 && coord_kind != .U32 {
        coord_kind = .I32
    }
    coords_id := spirv_combine_image_coordinates(ctx, kind.coordinate, kind.array_index, coord_kind)
    value_id := spirv_compile_expr(ctx, kind.value)
    if b.failed {
        return
    }
    scalar_ty_id := spirv_scalar_type_id(b, scalar)
    pointer_ty_id := spirv_pointer_type(b, scalar_ty_id, SC_Image)
    pointer_id := spirv_new_id(b)
    sample_id := spirv_u32_constant(b, 0)
    spirv_fctx_emit_typed(
        ctx,
        Op_ImageTexelPointer,
        pointer_ty_id,
        pointer_id,
        image_ptr_id,
        coords_id,
        sample_id,
    )
    signed := scalar == .I32 || scalar == .I64
    op: u32
    #partial switch kind.fun {
    case .Add:
        op = Op_AtomicIAdd
    case .Min:
        op = signed ? Op_AtomicSMin : Op_AtomicUMin
    case .Max:
        op = signed ? Op_AtomicSMax : Op_AtomicUMax
    case .And:
        op = Op_AtomicAnd
    case .Or:
        op = Op_AtomicOr
    case .Xor:
        op = Op_AtomicXor
    case .Load, .Store, .Subtract, .Exchange, .Compare_Exchange_Weak:
    }
    if op == 0 {
        spirv_report_unsupported(b, {}, "unsupported texture atomic operation")
        return
    }
    scope_id := spirv_u32_constant(b, Scope_Device)
    semantics_id := spirv_u32_constant(b, MemSem_MaskNone)
    result_id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        op,
        scalar_ty_id,
        result_id,
        pointer_id,
        scope_id,
        semantics_id,
        value_id,
    )
}

/*
Lower a cooperative matrix load.

Inputs:

- `ctx`: Function context.
- `kind`: Cooperative load node.
- `result_ty`: Result type handle.

Returns:

- The id of the loaded cooperative matrix.

Note:

- The row-major flag selects the KHR layout constant.
*/
spirv_compile_cooperative_load_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    kind: Ir_Expr_Cooperative_Load,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // Compile the pointer and stride, then select the memory layout operand.
    b := ctx.b
    pointer_id := spirv_compile_expr(ctx, kind.pointer)
    stride_id := spirv_compile_expr(ctx, kind.stride)
    if b.failed {
        return 0
    }
    // Select the memory layout operand and emit the cooperative load.
    layout_id := spirv_u32_constant(
        b,
        kind.row_major ? CM_Layout_RowMajorKHR : CM_Layout_ColumnMajorKHR,
    )
    id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_CooperativeMatrixLoadKHR,
        spirv_type_id(b, result_ty),
        id,
        pointer_id,
        layout_id,
        stride_id,
    )
    return id
}

/*
Lower a cooperative matrix multiply-add (a * b + c).

Inputs:

- `ctx`: Function context.
- `kind`: Multiply-add node.
- `result_ty`: Result type handle.

Returns:

- The id of the result cooperative matrix.
*/
spirv_compile_cooperative_multiply_add_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    kind: Ir_Expr_Cooperative_Multiply_Add,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // Emit the cooperative multiply-add with a, b and c in order.
    b := ctx.b
    a_id := spirv_compile_expr(ctx, kind.a)
    b_id := spirv_compile_expr(ctx, kind.b)
    c_id := spirv_compile_expr(ctx, kind.c)
    if b.failed {
        return 0
    }
    // Allocate the result id and emit the multiply-add.
    id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_CooperativeMatrixMulAddKHR,
        spirv_type_id(b, result_ty),
        id,
        a_id,
        b_id,
        c_id,
    )
    return id
}

/*
Lower a cooperative matrix store to OpCooperativeMatrixStoreKHR.

Inputs:

- `ctx`: Function context.
- `kind`: Cooperative store statement node.

Note:

- The pointer operand is emitted before the stored value.
*/
spirv_compile_cooperative_store_stmt :: proc(
    ctx: ^Spirv_Func_Ctx,
    kind: Ir_Stmt_Cooperative_Store,
) {
    // Compile the value, pointer and stride before the store instruction.
    b := ctx.b
    target_id := spirv_compile_expr(ctx, kind.target)
    pointer_id := spirv_compile_expr(ctx, kind.pointer)
    stride_id := spirv_compile_expr(ctx, kind.stride)
    if b.failed {
        return
    }
    // Select the memory layout operand and emit the cooperative store.
    layout_id := spirv_u32_constant(
        b,
        kind.row_major ? CM_Layout_RowMajorKHR : CM_Layout_ColumnMajorKHR,
    )
    spirv_fctx_emit(ctx, Op_CooperativeMatrixStoreKHR, pointer_id, target_id, layout_id, stride_id)
}

/*
Build the WGSL intersection result struct for a committed or candidate ray query intersection.

Inputs:

- `ctx`: Function context.
- `kind`: Intersection node carrying the query expression and whether the committed intersection
  is requested.
- `result_ty`: IR type of the eleven-member intersection struct.

Returns:

- The id of the composite value, or 0 when the result type is not the expected struct.

Note:

- Candidate intersections remap the SPIR-V triangle/AABB codes 0/1 onto the WGSL codes 1/3;
  committed intersections pass the reported kind through.
*/
spirv_compile_ray_query_get_intersection_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    kind: Ir_Expr_Ray_Query_Get_Intersection,
    result_ty: Ir_Type_Handle,
) -> u32 {
    b := ctx.b
    spirv_use_capability(b, Cap_RayQueryKHR)
    spirv_use_extension(b, "SPV_KHR_ray_query")
    // Compile the ray query operand and validate the intersection struct.
    query_id := spirv_compile_expr(ctx, kind.query)
    if b.failed {
        return 0
    }
    st, is_struct := ir_type_get(b.m, result_ty).inner.(Ir_Struct_Type)
    if !is_struct || len(st.members) != 11 {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(kind.query)].span,
            "unsupported ray intersection type",
        )
        return 0
    }
    intersection_id := spirv_u32_constant(b, kind.committed ? 1 : 0)
    get_field :: proc(
        ctx: ^Spirv_Func_Ctx,
        op: u32,
        result_ty_id: u32,
        query_id: u32,
        intersection_id: u32,
    ) -> u32 {
        id := spirv_new_id(ctx.b)
        spirv_fctx_emit_typed(ctx, op, result_ty_id, id, query_id, intersection_id)
        return id
    }
    u32_ty := spirv_scalar_type_id(b, .U32)
    raw_kind := get_field(
        ctx,
        Op_RayQueryGetIntersectionTypeKHR,
        u32_ty,
        query_id,
        intersection_id,
    )
    kind_id := raw_kind
    if !kind.committed {
        // SPIR-V candidate triangle is 0 and AABB is 1; WGSL uses 1 and 3.
        cond := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_IEqual,
            spirv_scalar_type_id(b, .Bool),
            cond,
            raw_kind,
            spirv_u32_constant(b, 0),
        )
        kind_id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_Select,
            u32_ty,
            kind_id,
            cond,
            spirv_u32_constant(b, 1),
            spirv_u32_constant(b, 3),
        )
    }
    // Query each intersection field in WGSL struct member order.
    values: [11]u32
    values[0] = kind_id
    values[1] = get_field(
        ctx,
        Op_RayQueryGetIntersectionTKHR,
        spirv_type_id(b, st.members[1].ty),
        query_id,
        intersection_id,
    )
    values[2] = get_field(
        ctx,
        Op_RayQueryGetIntersectionInstanceCustomIndexKHR,
        spirv_type_id(b, st.members[2].ty),
        query_id,
        intersection_id,
    )
    values[3] = get_field(
        ctx,
        Op_RayQueryGetIntersectionInstanceIdKHR,
        spirv_type_id(b, st.members[3].ty),
        query_id,
        intersection_id,
    )
    values[4] = get_field(
        ctx,
        Op_RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR,
        spirv_type_id(b, st.members[4].ty),
        query_id,
        intersection_id,
    )
    values[5] = get_field(
        ctx,
        Op_RayQueryGetIntersectionGeometryIndexKHR,
        spirv_type_id(b, st.members[5].ty),
        query_id,
        intersection_id,
    )
    values[6] = get_field(
        ctx,
        Op_RayQueryGetIntersectionPrimitiveIndexKHR,
        spirv_type_id(b, st.members[6].ty),
        query_id,
        intersection_id,
    )
    values[7] = get_field(
        ctx,
        Op_RayQueryGetIntersectionBarycentricsKHR,
        spirv_type_id(b, st.members[7].ty),
        query_id,
        intersection_id,
    )
    values[8] = get_field(
        ctx,
        Op_RayQueryGetIntersectionFrontFaceKHR,
        spirv_type_id(b, st.members[8].ty),
        query_id,
        intersection_id,
    )
    values[9] = get_field(
        ctx,
        Op_RayQueryGetIntersectionObjectToWorldKHR,
        spirv_type_id(b, st.members[9].ty),
        query_id,
        intersection_id,
    )
    values[10] = get_field(
        ctx,
        Op_RayQueryGetIntersectionWorldToObjectKHR,
        spirv_type_id(b, st.members[10].ty),
        query_id,
        intersection_id,
    )
    // Assemble the eleven-member intersection struct.
    id := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
    spirv_inst_word(&ctx.body, spirv_type_id(b, result_ty))
    spirv_inst_word(&ctx.body, id)
    for value in values {
        spirv_inst_word(&ctx.body, value)
    }
    spirv_inst_end(&ctx.body, start)
    return id
}

/*
Lower the ray query statements (initialize, proceed, generateIntersection, confirmIntersection
and terminate).

Inputs:

- `ctx`: Function context.
- `kind`: Ray query statement node.

Note:

- Initialize reads the descriptor fields in declaration order and stores the promise tracker
  state before emitting OpRayQueryInitializeKHR; proceed and terminate update the same tracker
  state.
*/
spirv_compile_ray_query_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Ray_Query) {
    // Every ray query statement needs the ray query capability and the
    // SPV_KHR_ray_query extension.
    // The optional tracker records promise state for later queries.
    b := ctx.b
    spirv_use_capability(b, Cap_RayQueryKHR)
    spirv_use_extension(b, "SPV_KHR_ray_query")
    query_id := spirv_compile_expr(ctx, kind.query)
    if b.failed {
        return
    }
    switch kind.kind {
    case .Initialize:
        acc_expr, has_acc := kind.acceleration_structure.?
        desc_expr, has_desc := kind.descriptor.?
        if !has_acc || !has_desc {
            spirv_report_error(b, {}, "internal error: incomplete ray query initialize")
            return
        }
        acc_id := spirv_compile_expr(ctx, acc_expr)
        desc_id := spirv_compile_expr(ctx, desc_expr)
        if b.failed {
            return
        }
        u32_ty := spirv_scalar_type_id(b, .U32)
        f32_ty := spirv_scalar_type_id(b, .F32)
        vec3_ty := spirv_vector_type_id(b, 3, .F32)
        extract_field :: proc(ctx: ^Spirv_Func_Ctx, ty_id: u32, value_id: u32, index: u32) -> u32 {
            id := spirv_new_id(ctx.b)
            spirv_fctx_emit_typed(ctx, Op_CompositeExtract, ty_id, id, value_id, index)
            return id
        }
        flags_id := extract_field(ctx, u32_ty, desc_id, 0)
        cull_mask_id := extract_field(ctx, u32_ty, desc_id, 1)
        tmin_id := extract_field(ctx, f32_ty, desc_id, 2)
        tmax_id := extract_field(ctx, f32_ty, desc_id, 3)
        origin_id := extract_field(ctx, vec3_ty, desc_id, 4)
        dir_id := extract_field(ctx, vec3_ty, desc_id, 5)
        if tracker, has_tracker := spirv_ray_query_tracker_for(ctx, kind.query); has_tracker {
            spirv_fctx_emit(ctx, Op_Store, tracker.tracker_id, spirv_u32_constant(b, 0))
            spirv_fctx_emit(ctx, Op_Store, tracker.tmax_id, tmax_id)
        }
        spirv_fctx_emit(
            ctx,
            Op_RayQueryInitializeKHR,
            query_id,
            acc_id,
            flags_id,
            cull_mask_id,
            origin_id,
            tmin_id,
            dir_id,
            tmax_id,
        )
    case .Proceed:
        result_id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_RayQueryProceedKHR,
            spirv_scalar_type_id(b, .Bool),
            result_id,
            query_id,
        )
        if tracker, has_tracker := spirv_ray_query_tracker_for(ctx, kind.query); has_tracker {
            u32_ty := spirv_scalar_type_id(b, .U32)
            cur_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_Load, u32_ty, cur_id, tracker.tracker_id)
            started_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_BitwiseOr,
                u32_ty,
                started_id,
                cur_id,
                spirv_u32_constant(b, 1),
            )
            finished_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_BitwiseOr,
                u32_ty,
                finished_id,
                started_id,
                spirv_u32_constant(b, 2),
            )
            next_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_Select,
                u32_ty,
                next_id,
                result_id,
                started_id,
                finished_id,
            )
            spirv_fctx_emit(ctx, Op_Store, tracker.tracker_id, next_id)
        }
        if result_handle, has_result := kind.result.?; has_result {
            ctx.expr_cache[result_handle] = result_id
        }
    case .Generate_Intersection:
        hit_expr, has_hit := kind.hit_t.?
        if !has_hit {
            spirv_report_error(b, {}, "internal error: incomplete ray query generateIntersection")
            return
        }
        hit_id := spirv_compile_expr(ctx, hit_expr)
        if b.failed {
            return
        }
        spirv_fctx_emit(ctx, Op_RayQueryGenerateIntersectionKHR, query_id, hit_id)
    case .Confirm_Intersection:
        spirv_fctx_emit(ctx, Op_RayQueryConfirmIntersectionKHR, query_id)
    case .Terminate:
        spirv_fctx_emit(ctx, Op_RayQueryTerminateKHR, query_id)
        if tracker, has_tracker := spirv_ray_query_tracker_for(ctx, kind.query); has_tracker {
            u32_ty := spirv_scalar_type_id(b, .U32)
            cur_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_Load, u32_ty, cur_id, tracker.tracker_id)
            next_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_BitwiseOr,
                u32_ty,
                next_id,
                cur_id,
                spirv_u32_constant(b, 2),
            )
            spirv_fctx_emit(ctx, Op_Store, tracker.tracker_id, next_id)
        }
    }
}

/*
Lower a diagnostic debugPrintf call to the NonSemantic.DebugPrintf extended
instruction set.

Inputs:

- `ctx`: Function context.
- `kind`: Debug printf statement node.

Note:

- The NonSemantic.DebugPrintf import is created once per module; the format
  string becomes an `OpString` in the debug string section. Set 1 instruction 1
  is DebugPrintf with a void result.
*/
spirv_compile_debug_printf_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Debug_Printf) {
    // The non-semantic import is created once per module; the format string
    // becomes an OpString in the debug string section.
    b := ctx.b
    spirv_use_extension(b, "SPV_KHR_non_semantic_info")
    import_id := b.debug_printf_import_id
    if import_id == 0 {
        import_id = spirv_new_id(b)
        start := spirv_inst_begin(&b.imports, Op_ExtInstImport)
        spirv_inst_word(&b.imports, import_id)
        spirv_inst_string(&b.imports, "NonSemantic.DebugPrintf")
        spirv_inst_end(&b.imports, start)
        b.debug_printf_import_id = import_id
    }
    arg_ids := make([]u32, len(kind.args), b.allocator)
    for arg, i in kind.args {
        arg_ids[i] = spirv_compile_expr(ctx, arg)
    }
    if b.failed {
        return
    }
    string_id := spirv_new_id(b)
    start_str := spirv_inst_begin(&b.debug_strings, Op_String)
    spirv_inst_word(&b.debug_strings, string_id)
    spirv_inst_string(&b.debug_strings, kind.format)
    spirv_inst_end(&b.debug_strings, start_str)
    print_id := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, Op_ExtInst)
    spirv_inst_word(&ctx.body, spirv_void_type_id(b))
    spirv_inst_word(&ctx.body, print_id)
    spirv_inst_word(&ctx.body, import_id)
    spirv_inst_word(&ctx.body, 1)
    spirv_inst_word(&ctx.body, string_id)
    for arg_id in arg_ids {
        spirv_inst_word(&ctx.body, arg_id)
    }
    spirv_inst_end(&ctx.body, start)
}

/*
Lower textureDimensions, textureNumLayers, textureNumLevels and textureNumSamples.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle for diagnostics.
- `kind`: Query node.
- `result_ty`: Result type handle.

Returns:

- The id of the query result.

Note:

- The dimensions query truncates or extends the SPIR-V result with a vector shuffle when its
  width differs from the WGSL result type.
*/
spirv_compile_image_query_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Query,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // textureDimensions needs a width fixup when the query result width
    // differs from the WGSL result type; the other queries map directly.
    b := ctx.b
    image, image_ok := spirv_image_type_from_expr(b, kind.image)
    if !image_ok {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "image query operand is not an image",
        )
        return 0
    }
    image_id := spirv_compile_expr(ctx, kind.image)
    image_ty_id := spirv_type_id(b, b.m.expressions[int(kind.image)].ty)
    res_ty_id := spirv_type_id(b, result_ty)
    res_shape, res_ok := spirv_get_type_shape(b, result_ty)
    if !res_ok {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "unsupported image query result type",
        )
        return 0
    }
    dim_coords, _, _ := spirv_image_dimension_components(image.dimension)

    #partial switch kind.kind {
    case .Size:
        ext_id, ext_ty, _, _ := spirv_query_image_size(
            ctx,
            image_id,
            image_ty_id,
            image,
            kind.level,
        )
        if ext_ty == res_ty_id {
            return ext_id
        }
        if res_shape.kind == .Vector {
            result_size := int(res_shape.size)
            id := spirv_new_id(b)
            start := spirv_inst_begin(&ctx.body, Op_VectorShuffle)
            spirv_inst_word(&ctx.body, res_ty_id)
            spirv_inst_word(&ctx.body, id)
            spirv_inst_word(&ctx.body, ext_id)
            spirv_inst_word(&ctx.body, ext_id)
            for i in 0 ..< result_size {
                spirv_inst_word(&ctx.body, u32(i))
            }
            spirv_inst_end(&ctx.body, start)
            return id
        }
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_CompositeExtract, res_ty_id, id, ext_id, 0)
        return id
    case .Layers:
        spirv_use_capability(b, Cap_ImageQuery)
        ext_components := dim_coords + 1
        ext_ty := spirv_vector_type_id(b, u8(ext_components), .U32)
        ext_id := spirv_new_id(b)
        use_size := image.class == .Storage || image.dimension == .D2_Multisampled
        if use_size {
            spirv_fctx_emit_typed(ctx, Op_ImageQuerySize, ext_ty, ext_id, image_id)
        } else {
            spirv_fctx_emit_typed(
                ctx,
                Op_ImageQuerySizeLod,
                ext_ty,
                ext_id,
                image_id,
                spirv_u32_constant(b, 0),
            )
        }
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_CompositeExtract, res_ty_id, id, ext_id, u32(dim_coords))
        return id
    case .Levels:
        spirv_use_capability(b, Cap_ImageQuery)
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_ImageQueryLevels, res_ty_id, id, image_id)
        return id
    case .Samples:
        spirv_use_capability(b, Cap_ImageQuery)
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_ImageQuerySamples, res_ty_id, id, image_id)
        return id
    }
    return 0
}

/*
Lower textureGather and textureGatherCompare.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle for diagnostics.
- `kind`: Gather node.
- `result_ty`: Result type handle.

Returns:

- The id of the four-component result.

Note:

- A depth reference selects OpImageDrefGather, otherwise the component selector is passed as a
  constant; a const offset is passed through the ConstOffset image operand.
*/
spirv_compile_image_gather_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Image_Gather,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // Gather returns four samples; depth comparisons use the Dref form with
    // the reference value instead of a component selector.
    b := ctx.b
    _, image_ok := spirv_image_type_from_expr(b, kind.image)
    if !image_ok {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "image gather operand is not an image",
        )
        return 0
    }
    image_id := spirv_compile_expr(ctx, kind.image)
    sampler_id := spirv_compile_expr(ctx, kind.sampler)
    image_ty_id := spirv_type_id(b, b.m.expressions[int(kind.image)].ty)
    sampled_image_ty := spirv_sampled_image_type_for(b, image_ty_id)
    sampled_image_id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_SampledImage,
        sampled_image_ty,
        sampled_image_id,
        image_id,
        sampler_id,
    )
    coords_id := spirv_combine_image_coordinates(ctx, kind.coordinate, kind.array_index, .F32)
    if b.failed {
        return 0
    }
    offset_id := u32(0)
    has_offset := false
    if offset, has := kind.offset.?; has {
        offset_id = spirv_compile_expr(ctx, offset)
        has_offset = true
    }
    depth_id := u32(0)
    has_depth := false
    if dref, has := kind.depth_ref.?; has {
        depth_id = spirv_compile_expr(ctx, dref)
        has_depth = true
    }
    if b.failed {
        return 0
    }
    op_id := spirv_new_id(b)
    op := has_depth ? Op_ImageDrefGather : Op_ImageGather
    start := spirv_inst_begin(&ctx.body, op)
    spirv_inst_word(&ctx.body, spirv_type_id(b, result_ty))
    spirv_inst_word(&ctx.body, op_id)
    spirv_inst_word(&ctx.body, sampled_image_id)
    spirv_inst_word(&ctx.body, coords_id)
    if has_depth {
        spirv_inst_word(&ctx.body, depth_id)
    } else {
        spirv_inst_word(&ctx.body, spirv_u32_constant(b, kind.component))
    }
    if has_offset {
        spirv_inst_word(&ctx.body, ImgOp_ConstOffsetMask)
        spirv_inst_word(&ctx.body, offset_id)
    }
    spirv_inst_end(&ctx.body, start)
    return op_id
}

/*
Lower textureStore to OpImageWrite.

Inputs:

- `ctx`: Function context.
- `kind`: Image store statement node.

Note:

- Coordinates are converted to the integer kind the image expects; the value is stored as
  provided.
*/
spirv_compile_image_store_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Image_Store) {
    // Coordinates are converted to the integer kind the image expects and
    // then written with OpImageWrite.
    b := ctx.b
    _, image_ok := spirv_image_type_from_expr(b, kind.image)
    if !image_ok {
        spirv_report_unsupported(b, {}, "textureStore operand is not an image")
        return
    }
    image_id := spirv_compile_expr(ctx, kind.image)
    coord_kind := spirv_image_scalar_component_kind(b, kind.coordinate)
    if coord_kind != .I32 && coord_kind != .U32 {
        coord_kind = .I32
    }
    coords_id := spirv_combine_image_coordinates(ctx, kind.coordinate, kind.array_index, coord_kind)
    value_id := spirv_compile_expr(ctx, kind.value)
    if b.failed {
        return
    }
    spirv_fctx_emit(ctx, Op_ImageWrite, image_id, coords_id, value_id)
}
