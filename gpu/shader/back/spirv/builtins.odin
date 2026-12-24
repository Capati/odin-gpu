package spirvgen

import ir "../../ir"

fctx_glsl :: proc(ctx: ^Func_Ctx, ext_op: u32, result_ty: u32, args: ..u32) -> u32 {
    b := ctx.b
    import_id := glsl_import(b)
    id := new_id(b)
    start := inst_begin(&ctx.body, Op_ExtInst)
    inst_word(&ctx.body, result_ty)
    inst_word(&ctx.body, id)
    inst_word(&ctx.body, import_id)
    inst_word(&ctx.body, ext_op)
    for a in args {
        inst_word(&ctx.body, a)
    }
    inst_end(&ctx.body, start)
    return id
}

fctx_binary :: proc(ctx: ^Func_Ctx, op: u32, result_ty: u32, a, b: u32) -> u32 {
    id := new_id(ctx.b)
    fctx_emit_typed(ctx, op, result_ty, id, a, b)
    return id
}

fctx_unary :: proc(ctx: ^Func_Ctx, op: u32, result_ty: u32, a: u32) -> u32 {
    id := new_id(ctx.b)
    fctx_emit_typed(ctx, op, result_ty, id, a)
    return id
}

shape_type_id :: proc(b: ^Module, shape: Type_Shape, scalar: ir.Scalar_Kind) -> u32 {
    if shape.kind == .Vector {
        return vector_type_id(b, shape.size, scalar)
    }
    return scalar_type_id(b, scalar)
}

splat_const_id :: proc(
    b: ^Module,
    shape: Type_Shape,
    kind: ir.Scalar_Kind,
    value: ir.Scalar_Value,
) -> u32 {
    scalar := scalar_constant_kind(b, kind, value)
    ty := shape_type_id(b, shape, kind)
    if shape.kind != .Vector {
        return scalar
    }
    id := new_id(b)
    start := inst_begin(&b.globals, Op_ConstantComposite)
    inst_word(&b.globals, ty)
    inst_word(&b.globals, id)
    for _ in 0 ..< int(shape.size) {
        inst_word(&b.globals, scalar)
    }
    inst_end(&b.globals, start)
    return id
}

splat_const_zero :: proc(b: ^Module, shape: Type_Shape, kind: ir.Scalar_Kind) -> u32 {
    val: ir.Scalar_Value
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
    return splat_const_id(b, shape, kind, val)
}

f32_splat_const :: proc(b: ^Module, shape: Type_Shape, value: f32) -> u32 {
    return splat_const_id(b, shape, .F32, ir.Scalar_Value(value))
}

int_splat_const :: proc(b: ^Module, shape: Type_Shape, kind: ir.Scalar_Kind, value: i64) -> u32 {
    #partial switch kind {
    case .I32:
        return splat_const_id(b, shape, kind, ir.Scalar_Value(i32(value)))
    case .U32:
        return splat_const_id(b, shape, kind, ir.Scalar_Value(u32(value)))
    case .I64:
        return splat_const_id(b, shape, kind, ir.Scalar_Value(i64(value)))
    case .U64:
        return splat_const_id(b, shape, kind, ir.Scalar_Value(u64(value)))
    }
    return splat_const_id(b, shape, kind, ir.Scalar_Value(i32(value)))
}

compile_numeric_conversion :: proc(
    ctx: ^Func_Ctx,
    value_id: u32,
    result_type: Type_Shape,
    src_kind: ir.Scalar_Kind,
    dst_kind: ir.Scalar_Kind,
) -> u32 {
    b := ctx.b
    if src_kind == dst_kind {
        return value_id
    }
    ty_id := shape_type_id(b, result_type, dst_kind)
    if src_kind == .Bool || dst_kind == .Bool {
        return emit_conversion_value(ctx, value_id, src_kind, dst_kind, result_type, ty_id)
    }
    op := scalar_conversion_op(src_kind, dst_kind)
    if op == 0 {
        return value_id
    }
    return fctx_unary(ctx, op, ty_id, value_id)
}

// -----------------------------------------------------------------------------
// Math builtins
// -----------------------------------------------------------------------------

compile_math_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Math,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    if b.failed {
        return 0
    }
    res_shape, res_ok := get_type_shape(b, result_ty)
    if !res_ok {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "math builtin on unsupported aggregate result",
        )
        return 0
    }
    arg_ids: [4]u32
    arg_kinds: [4]ir.Scalar_Kind
    arg_shapes: [4]Type_Shape
    arg_count := len(kind.args)
    if arg_count > 4 {
        report_error(b, b.m.expressions[int(handle)].span, "too many arguments for math builtin")
        return 0
    }
    for arg, i in kind.args {
        arg_ids[i] = compile_expr(ctx, arg)
        arg_expr := &b.m.expressions[int(arg)]
        arg_shape, ok := get_type_shape(b, arg_expr.ty)
        if ok {
            arg_shapes[i] = arg_shape
            arg_kinds[i] = arg_shape.scalar
        }
    }
    if b.failed {
        return 0
    }
    res_ty_id := type_id(b, result_ty)
    scalar := res_shape.scalar
    arg0 := arg_ids[0]
    arg1 := arg_count > 1 ? arg_ids[1] : 0
    arg2 := arg_count > 2 ? arg_ids[2] : 0
    arg3 := arg_count > 3 ? arg_ids[3] : 0

    #partial switch kind.fun {
    // --- floating point unary ---
    case .Acos:
        return fctx_glsl(ctx, GLSL_Acos, res_ty_id, arg0)
    case .Acosh:
        return fctx_glsl(ctx, GLSL_Acosh, res_ty_id, arg0)
    case .Asin:
        return fctx_glsl(ctx, GLSL_Asin, res_ty_id, arg0)
    case .Asinh:
        return fctx_glsl(ctx, GLSL_Asinh, res_ty_id, arg0)
    case .Atan:
        return fctx_glsl(ctx, GLSL_Atan, res_ty_id, arg0)
    case .Atanh:
        return fctx_glsl(ctx, GLSL_Atanh, res_ty_id, arg0)
    case .Ceil:
        return fctx_glsl(ctx, GLSL_Ceil, res_ty_id, arg0)
    case .Cos:
        return fctx_glsl(ctx, GLSL_Cos, res_ty_id, arg0)
    case .Cosh:
        return fctx_glsl(ctx, GLSL_Cosh, res_ty_id, arg0)
    case .Degrees:
        return fctx_glsl(ctx, GLSL_Degrees, res_ty_id, arg0)
    case .Exp:
        return fctx_glsl(ctx, GLSL_Exp, res_ty_id, arg0)
    case .Exp2:
        return fctx_glsl(ctx, GLSL_Exp2, res_ty_id, arg0)
    case .Floor:
        return fctx_glsl(ctx, GLSL_Floor, res_ty_id, arg0)
    case .Fract:
        return fctx_glsl(ctx, GLSL_Fract, res_ty_id, arg0)
    case .Inverse_Sqrt:
        return fctx_glsl(ctx, GLSL_InverseSqrt, res_ty_id, arg0)
    case .Log:
        return fctx_glsl(ctx, GLSL_Log, res_ty_id, arg0)
    case .Log2:
        return fctx_glsl(ctx, GLSL_Log2, res_ty_id, arg0)
    case .Radians:
        return fctx_glsl(ctx, GLSL_Radians, res_ty_id, arg0)
    case .Round:
        return fctx_glsl(ctx, GLSL_Round, res_ty_id, arg0)
    case .Sin:
        return fctx_glsl(ctx, GLSL_Sin, res_ty_id, arg0)
    case .Sinh:
        return fctx_glsl(ctx, GLSL_Sinh, res_ty_id, arg0)
    case .Sqrt:
        return fctx_glsl(ctx, GLSL_Sqrt, res_ty_id, arg0)
    case .Tan:
        return fctx_glsl(ctx, GLSL_Tan, res_ty_id, arg0)
    case .Tanh:
        return fctx_glsl(ctx, GLSL_Tanh, res_ty_id, arg0)
    case .Trunc:
        return fctx_glsl(ctx, GLSL_Trunc, res_ty_id, arg0)
    case .Atan2:
        return fctx_glsl(ctx, GLSL_Atan2, res_ty_id, arg0, arg1)
    case .Pow:
        return fctx_glsl(ctx, GLSL_Pow, res_ty_id, arg0, arg1)
    case .Step:
        return fctx_glsl(ctx, GLSL_Step, res_ty_id, arg0, arg1)
    case .Smooth_Step:
        return fctx_glsl(ctx, GLSL_SmoothStep, res_ty_id, arg0, arg1, arg2)
    case .Fma:
        return fctx_glsl(ctx, GLSL_Fma, res_ty_id, arg0, arg1, arg2)
    case .Ldexp:
        return fctx_glsl(ctx, GLSL_Ldexp, res_ty_id, arg0, arg1)
    case .Mix:
        mix_scale := arg2
        if arg_count > 2 && arg_shapes[2].kind == .Scalar && res_shape.kind == .Vector {
            // GLSL FMix requires the interpolant to match the vector shape;
            // splat the scalar component.
            mix_scale = fctx_splat_value(ctx, arg2, res_shape.size)
        }
        return fctx_glsl(ctx, GLSL_FMix, res_ty_id, arg0, arg1, mix_scale)
    case .Saturate:
        zero := f32_splat_const(b, res_shape, 0.0)
        one := f32_splat_const(b, res_shape, 1.0)
        return fctx_glsl(ctx, GLSL_FClamp, res_ty_id, arg0, zero, one)
    case .Quantize_To_F16:
        return fctx_unary(ctx, Op_QuantizeToF16, res_ty_id, arg0)
    case .Abs:
        #partial switch scalar {
        case .F32, .F16, .F64:
            return fctx_glsl(ctx, GLSL_FAbs, res_ty_id, arg0)
        case .I32, .I64:
            return fctx_glsl(ctx, GLSL_SAbs, res_ty_id, arg0)
        case .U32, .U64:
            return arg0
        }
    case .Sign:
        #partial switch scalar {
        case .F32, .F16, .F64:
            return fctx_glsl(ctx, GLSL_FSign, res_ty_id, arg0)
        case .I32, .I64:
            return fctx_glsl(ctx, GLSL_SSign, res_ty_id, arg0)
        case .U32, .U64:
            zero := splat_const_zero(b, res_shape, scalar)
            cond := fctx_binary(
                ctx,
                Op_INotEqual,
                shape_type_id(
                    b,
                    Type_Shape{kind = res_shape.kind, size = res_shape.size, scalar = .Bool},
                    .Bool,
                ),
                arg0,
                zero,
            )
            one := splat_const_id(b, res_shape, scalar, ir.Scalar_Value(u32(1)))
            zero_val := splat_const_zero(b, res_shape, scalar)
            id := new_id(b)
            fctx_emit_typed(ctx, Op_Select, res_ty_id, id, cond, one, zero_val)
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
        return fctx_glsl(ctx, op, res_ty_id, arg0, arg1, arg2)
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
        return fctx_glsl(ctx, op, res_ty_id, arg0, arg1)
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
        return fctx_glsl(ctx, op, res_ty_id, arg0, arg1)

    // --- geometric / matrix ---
    case .Dot:
        if !scalar_kind_is_float(scalar) && arg_shapes[0].kind == .Vector {
            lane_ty := scalar_type_id(b, scalar)
            acc := u32(0)
            for lane in 0 ..< int(arg_shapes[0].size) {
                a := new_id(b)
                fctx_emit_typed(ctx, Op_CompositeExtract, lane_ty, a, arg0, u32(lane))
                c := new_id(b)
                fctx_emit_typed(ctx, Op_CompositeExtract, lane_ty, c, arg1, u32(lane))
                prod := new_id(b)
                fctx_emit_typed(ctx, Op_IMul, lane_ty, prod, a, c)
                if lane == 0 {
                    acc = prod
                } else {
                    sum := new_id(b)
                    fctx_emit_typed(ctx, Op_IAdd, lane_ty, sum, acc, prod)
                    acc = sum
                }
            }
            return acc
        }
        return fctx_binary(ctx, Op_Dot, res_ty_id, arg0, arg1)
    case .Cross:
        return fctx_glsl(ctx, GLSL_Cross, res_ty_id, arg0, arg1)
    case .Length:
        return fctx_glsl(ctx, GLSL_Length, res_ty_id, arg0)
    case .Distance:
        return fctx_glsl(ctx, GLSL_Distance, res_ty_id, arg0, arg1)
    case .Normalize:
        return fctx_glsl(ctx, GLSL_Normalize, res_ty_id, arg0)
    case .Reflect:
        return fctx_glsl(ctx, GLSL_Reflect, res_ty_id, arg0, arg1)
    case .Refract:
        return fctx_glsl(ctx, GLSL_Refract, res_ty_id, arg0, arg1, arg2)
    case .Face_Forward:
        return fctx_glsl(ctx, GLSL_FaceForward, res_ty_id, arg0, arg1, arg2)
    case .Determinant:
        return fctx_glsl(ctx, GLSL_Determinant, res_ty_id, arg0)
    case .Transpose:
        return fctx_unary(ctx, Op_Transpose, res_ty_id, arg0)

    // --- bit operations ---
    case .Count_One_Bits:
        return fctx_unary(ctx, Op_BitCount, res_ty_id, arg0)
    case .Reverse_Bits:
        return fctx_unary(ctx, Op_BitReverse, res_ty_id, arg0)
    case .Count_Leading_Zeros:
        return compile_count_leading_zeros(ctx, res_shape, res_ty_id, arg_ids[0], arg_shapes[0])
    case .Count_Trailing_Zeros:
        return compile_count_trailing_zeros(ctx, res_shape, res_ty_id, arg_ids[0], arg_shapes[0])
    case .First_Leading_Bit:
        {
            u32_shape := res_shape
            u_shape := arg_shapes[0]
            u32_shape.scalar = .U32
            u_ty := shape_type_id(b, u_shape, .U32)
            src_u := arg0
            if arg_kinds[0] != .U32 {
                src_u = fctx_unary(ctx, Op_Bitcast, u_ty, arg0)
            }
            msb := fctx_glsl(ctx, GLSL_FindUMsb, shape_type_id(b, u32_shape, .I32), src_u)
            if scalar == .U32 {
                return fctx_unary(ctx, Op_Bitcast, res_ty_id, msb)
            }
            return msb
        }
    case .First_Trailing_Bit:
        return fctx_glsl(ctx, GLSL_FindILsb, res_ty_id, arg0)
    case .Extract_Bits:
        op := scalar == .I32 || scalar == .I64 ? Op_BitFieldSExtract : Op_BitFieldUExtract
        id := new_id(b)
        fctx_emit_typed(ctx, op, res_ty_id, id, arg0, arg1, arg2)
        return id
    case .Insert_Bits:
        id := new_id(b)
        fctx_emit_typed(ctx, Op_BitFieldInsert, res_ty_id, id, arg0, arg1, arg2, arg3)
        return id

    // --- packing ---
    case .Dot4_I8_Packed, .Dot4_U8_Packed:
        if arg_count < 2 {
            report_error(
                b,
                b.m.expressions[int(handle)].span,
                "packed dot product requires two arguments",
            )
            return 0
        }
        signed := kind.fun == .Dot4_I8_Packed
        if b.options.integer_dot_product {
            use_capability(b, Cap_DotProduct)
            use_capability(b, Cap_DotProductInput4x8BitPacked)
            if b.options.version_major < 1 ||
               (b.options.version_major == 1 && b.options.version_minor < 6) {
                use_extension(b, "SPV_KHR_integer_dot_product")
            }
            op := signed ? Op_SDotKHR : Op_UDotKHR
            id := new_id(b)
            fctx_emit_typed(ctx, op, res_ty_id, id, arg0, arg1, PackedVectorFormat_4x8Bit)
            return id
        }
        return compile_packed_dot4_polyfill(ctx, arg0, arg1, res_ty_id, signed)
    case .Pack4x8_Snorm:
        return fctx_glsl(ctx, GLSL_PackSnorm4x8, res_ty_id, arg0)
    case .Pack4x8_Unorm:
        return fctx_glsl(ctx, GLSL_PackUnorm4x8, res_ty_id, arg0)
    case .Pack2x16_Snorm:
        return fctx_glsl(ctx, GLSL_PackSnorm2x16, res_ty_id, arg0)
    case .Pack2x16_Unorm:
        return fctx_glsl(ctx, GLSL_PackUnorm2x16, res_ty_id, arg0)
    case .Pack2x16_Float:
        return fctx_glsl(ctx, GLSL_PackHalf2x16, res_ty_id, arg0)
    case .Unpack4x8_Snorm:
        return fctx_glsl(ctx, GLSL_UnpackSnorm4x8, res_ty_id, arg0)
    case .Unpack4x8_Unorm:
        return fctx_glsl(ctx, GLSL_UnpackUnorm4x8, res_ty_id, arg0)
    case .Unpack2x16_Snorm:
        return fctx_glsl(ctx, GLSL_UnpackSnorm2x16, res_ty_id, arg0)
    case .Unpack2x16_Unorm:
        return fctx_glsl(ctx, GLSL_UnpackUnorm2x16, res_ty_id, arg0)
    case .Unpack2x16_Float:
        return fctx_glsl(ctx, GLSL_UnpackHalf2x16, res_ty_id, arg0)
    case .Frexp:
        return fctx_glsl(ctx, GLSL_FrexpStruct, res_ty_id, arg0)
    case .Modf:
        return fctx_glsl(ctx, GLSL_ModfStruct, res_ty_id, arg0)
    }
    report_unsupported(
        b,
        b.m.expressions[int(handle)].span,
        "unsupported math builtin in SPIR-V backend",
    )
    return 0
}

// Expands a packed 4x8-bit integer dot product when the device cannot use
// `OpSDot`/`OpUDot` directly. Each byte is extracted from the packed operands
// and accumulated in the result type.
compile_packed_dot4_polyfill :: proc(
    ctx: ^Func_Ctx,
    arg0, arg1: u32,
    res_ty_id: u32,
    signed: bool,
) -> u32 {
    b := ctx.b
    a := arg0
    c := arg1
    if signed {
        // The packed operands arrive as u32; sign-extend each byte from i32.
        a = fctx_unary(ctx, Op_Bitcast, res_ty_id, arg0)
        c = fctx_unary(ctx, Op_Bitcast, res_ty_id, arg1)
    }

    extract_op := signed ? Op_BitFieldSExtract : Op_BitFieldUExtract
    eight := u32_constant(b, 8)
    acc := u32(0)
    for lane in 0 ..< 4 {
        shift := u32_constant(b, u32(lane * 8))
        a_lane := new_id(b)
        fctx_emit_typed(ctx, extract_op, res_ty_id, a_lane, a, shift, eight)
        c_lane := new_id(b)
        fctx_emit_typed(ctx, extract_op, res_ty_id, c_lane, c, shift, eight)
        product := fctx_binary(ctx, Op_IMul, res_ty_id, a_lane, c_lane)
        if lane == 0 {
            acc = product
        } else {
            acc = fctx_binary(ctx, Op_IAdd, res_ty_id, acc, product)
        }
    }
    return acc
}

fctx_splat_scalar :: proc(
    ctx: ^Func_Ctx,
    scalar_id: u32,
    size: u8,
    scalar_kind: ir.Scalar_Kind,
) -> u32 {
    b := ctx.b
    vec_ty := vector_type_id(b, size, scalar_kind)
    id := new_id(b)
    start := inst_begin(&ctx.body, Op_CompositeConstruct)
    inst_word(&ctx.body, vec_ty)
    inst_word(&ctx.body, id)
    for _ in 0 ..< int(size) {
        inst_word(&ctx.body, scalar_id)
    }
    inst_end(&ctx.body, start)
    return id
}

fctx_splat_value :: proc(ctx: ^Func_Ctx, scalar_id: u32, size: u8) -> u32 {
    return fctx_splat_scalar(ctx, scalar_id, size, .F32)
}

compile_count_leading_zeros :: proc(
    ctx: ^Func_Ctx,
    res_shape: Type_Shape,
    res_ty_id: u32,
    arg_id: u32,
    arg_shape: Type_Shape,
) -> u32 {
    b := ctx.b
    u_shape := arg_shape
    u_shape.scalar = .U32
    u_ty := shape_type_id(b, u_shape, .U32)
    src_u := arg_id
    if arg_shape.scalar != .U32 {
        src_u = fctx_unary(ctx, Op_Bitcast, u_ty, arg_id)
    }
    i_shape := res_shape
    i_shape.scalar = .I32
    i_ty := shape_type_id(b, i_shape, .I32)
    // FindUMsb takes a signed/unsigned integer scalar or vector and returns
    // the most significant set bit index, or -1 for zero. Using the result
    // type of the WGSL builtin keeps scalar/vector shapes aligned.
    msb := fctx_glsl(ctx, GLSL_FindUMsb, u_ty, src_u)
    _ = i_ty
    thirty_one := int_splat_const(b, res_shape, .U32, 31)
    // 31 - msb: for zero msb is 0xFFFFFFFF, so 31 - (-1) == 32.
    result_u := fctx_binary(ctx, Op_ISub, u_ty, thirty_one, msb)
    if res_shape.scalar == .U32 {
        return fctx_unary(ctx, Op_Bitcast, res_ty_id, result_u)
    }
    return fctx_unary(ctx, Op_Bitcast, res_ty_id, result_u)
}

compile_count_trailing_zeros :: proc(
    ctx: ^Func_Ctx,
    res_shape: Type_Shape,
    res_ty_id: u32,
    arg_id: u32,
    arg_shape: Type_Shape,
) -> u32 {
    b := ctx.b
    u_shape := arg_shape
    u_shape.scalar = .U32
    u_ty := shape_type_id(b, u_shape, .U32)
    src_u := arg_id
    if arg_shape.scalar != .U32 {
        src_u = fctx_unary(ctx, Op_Bitcast, u_ty, arg_id)
    }
    lsb := fctx_glsl(ctx, GLSL_FindILsb, u_ty, src_u)
    zero := splat_const_zero(b, u_shape, .U32)
    bool_shape := Type_Shape {
        kind   = u_shape.kind,
        size   = u_shape.size,
        scalar = .Bool,
    }
    bool_ty := shape_type_id(b, bool_shape, .Bool)
    cond := fctx_binary(ctx, Op_IEqual, bool_ty, src_u, zero)
    thirty_two := int_splat_const(b, u_shape, .U32, 32)
    id := new_id(b)
    fctx_emit_typed(ctx, Op_Select, u_ty, id, cond, thirty_two, lsb)
    if res_shape.scalar == .U32 {
        return fctx_unary(ctx, Op_Bitcast, res_ty_id, id)
    }
    return fctx_unary(ctx, Op_Bitcast, res_ty_id, id)
}

// -----------------------------------------------------------------------------
// Barriers
// -----------------------------------------------------------------------------

compile_barrier_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Barrier) {
    b := ctx.b
    exec_scope := u32_constant(b, Scope_Workgroup)
    mem_scope := u32_constant(b, Scope_Workgroup)
    semantics: u32 = MemSem_AcquireReleaseMask
    #partial switch kind.kind {
    case .Workgroup:
        semantics |= MemSem_WorkgroupMemoryMask
    case .Storage:
        mem_scope = u32_constant(b, Scope_Device)
        semantics |= MemSem_UniformMemoryMask
    case .Texture:
        semantics |= MemSem_ImageMemoryMask
    case .Subgroup:
        exec_scope = u32_constant(b, Scope_Subgroup)
        mem_scope = u32_constant(b, Scope_Subgroup)
        // Vulkan requires AcquireRelease barriers to name a supported storage
        // class; a subgroup barrier orders workgroup memory accesses.
        semantics |= MemSem_SubgroupMemoryMask | MemSem_WorkgroupMemoryMask
        use_capability(b, Cap_GroupNonUniform)
    }
    sem_id := u32_constant(b, semantics)
    fctx_emit(ctx, Op_ControlBarrier, exec_scope, mem_scope, sem_id)
}

// -----------------------------------------------------------------------------
// Subgroup operations
// -----------------------------------------------------------------------------

scalar_kind_is_signed_int :: proc(kind: ir.Scalar_Kind) -> bool {
    return kind == .I32 || kind == .I64
}

compile_subgroup_collective_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Subgroup_Collective,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    arg_id := compile_expr(ctx, kind.argument)
    if b.failed {
        return 0
    }
    arg_ty := b.m.expressions[int(kind.argument)].ty
    shape, shape_ok := get_type_shape(b, arg_ty)
    if !shape_ok {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "subgroup operation on unsupported type",
        )
        return 0
    }
    scope := u32_constant(b, Scope_Subgroup)
    result_ty_id := type_id(b, result_ty)
    id := new_id(b)
    use_capability(b, Cap_GroupNonUniform)
    if kind.op == .All || kind.op == .Any {
        use_capability(b, Cap_GroupNonUniformVote)
        op := kind.op == .All ? Op_GroupNonUniformAll : Op_GroupNonUniformAny
        fctx_emit_typed(ctx, op, result_ty_id, id, scope, arg_id)
        return id
    }
    use_capability(b, Cap_GroupNonUniformArithmetic)
    scalar := shape.scalar
    float := scalar_kind_is_float(scalar)
    op: u32
    #partial switch kind.op {
    case .Add:
        op = float ? Op_GroupNonUniformFAdd : Op_GroupNonUniformIAdd
    case .Mul:
        op = float ? Op_GroupNonUniformFMul : Op_GroupNonUniformIMul
    case .Min:
        if float {
            op = Op_GroupNonUniformFMin
        } else {
            op =
                scalar_kind_is_signed_int(scalar) ? Op_GroupNonUniformSMin : Op_GroupNonUniformUMin
        }
    case .Max:
        if float {
            op = Op_GroupNonUniformFMax
        } else {
            op =
                scalar_kind_is_signed_int(scalar) ? Op_GroupNonUniformSMax : Op_GroupNonUniformUMax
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
        report_unsupported(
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
    fctx_emit_typed(ctx, op, result_ty_id, id, scope, group_op, arg_id)
    return id
}

compile_subgroup_ballot_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Subgroup_Ballot,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    predicate_id: u32
    if predicate, has := kind.predicate.?; has {
        predicate_id = compile_expr(ctx, predicate)
    } else {
        predicate_id = scalar_constant_kind(b, .Bool, ir.Scalar_Value(true))
    }
    if b.failed {
        return 0
    }
    scope := u32_constant(b, Scope_Subgroup)
    use_capability(b, Cap_GroupNonUniform)
    use_capability(b, Cap_GroupNonUniformBallot)
    id := new_id(b)
    fctx_emit_typed(ctx, Op_GroupNonUniformBallot, type_id(b, result_ty), id, scope, predicate_id)
    _ = handle
    return id
}

compile_subgroup_elect_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Subgroup_Elect,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    scope := u32_constant(b, Scope_Subgroup)
    use_capability(b, Cap_GroupNonUniform)
    id := new_id(b)
    fctx_emit_typed(ctx, Op_GroupNonUniformElect, type_id(b, result_ty), id, scope)
    _ = handle
    _ = kind
    return id
}

compile_subgroup_gather_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Subgroup_Gather,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    arg_id := compile_expr(ctx, kind.argument)
    if b.failed {
        return 0
    }
    result_ty_id := type_id(b, result_ty)
    scope := u32_constant(b, Scope_Subgroup)
    use_capability(b, Cap_GroupNonUniform)
    id := new_id(b)
    switch kind.mode {
    case .Broadcast_First:
        use_capability(b, Cap_GroupNonUniformBallot)
        fctx_emit_typed(ctx, Op_GroupNonUniformBroadcastFirst, result_ty_id, id, scope, arg_id)
        return id
    case .Broadcast, .Shuffle, .Shuffle_Down, .Shuffle_Up, .Shuffle_Xor, .Quad_Broadcast:
        index, has := kind.index.?
        if !has {
            report_unsupported(
                b,
                b.m.expressions[int(handle)].span,
                "subgroup gather is missing its index operand",
            )
            return 0
        }
        index_id := compile_expr(ctx, index)
        if b.failed {
            return 0
        }
        index_ty := b.m.expressions[int(index)].ty
        index_shape, index_shape_ok := get_type_shape(b, index_ty)
        if index_shape_ok && index_shape.kind == .Scalar && index_shape.scalar != .U32 {
            index_id = fctx_unary(ctx, Op_Bitcast, scalar_type_id(b, .U32), index_id)
        }
        switch kind.mode {
        case .Broadcast, .Shuffle:
            use_capability(b, Cap_GroupNonUniformShuffle)
            fctx_emit_typed(
                ctx,
                Op_GroupNonUniformShuffle,
                result_ty_id,
                id,
                scope,
                arg_id,
                index_id,
            )
        case .Shuffle_Down:
            use_capability(b, Cap_GroupNonUniformShuffleRelative)
            fctx_emit_typed(
                ctx,
                Op_GroupNonUniformShuffleDown,
                result_ty_id,
                id,
                scope,
                arg_id,
                index_id,
            )
        case .Shuffle_Up:
            use_capability(b, Cap_GroupNonUniformShuffleRelative)
            fctx_emit_typed(
                ctx,
                Op_GroupNonUniformShuffleUp,
                result_ty_id,
                id,
                scope,
                arg_id,
                index_id,
            )
        case .Shuffle_Xor:
            use_capability(b, Cap_GroupNonUniformShuffle)
            fctx_emit_typed(
                ctx,
                Op_GroupNonUniformShuffleXor,
                result_ty_id,
                id,
                scope,
                arg_id,
                index_id,
            )
        case .Quad_Broadcast:
            use_capability(b, Cap_GroupNonUniformQuad)
            fctx_emit_typed(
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
        use_capability(b, Cap_GroupNonUniformQuad)
        direction: u32
        #partial switch kind.mode {
        case .Quad_Swap_X:
            direction = 0
        case .Quad_Swap_Y:
            direction = 1
        case .Quad_Swap_Diagonal:
            direction = 2
        }
        fctx_emit_typed(
            ctx,
            Op_GroupNonUniformQuadSwap,
            result_ty_id,
            id,
            scope,
            arg_id,
            u32_constant(b, direction),
        )
        return id
    }
    return 0
}

// -----------------------------------------------------------------------------
// Atomics and workgroupUniformLoad
// -----------------------------------------------------------------------------

atomic_pointer_info :: proc(
    b: ^Module,
    pointer_handle: ir.Expr_Handle,
) -> (
    scalar: ir.Scalar_Kind,
    space: ir.Address_Space,
    vector2: bool,
    ok: bool,
) {
    if int(pointer_handle) >= len(b.m.expressions) {
        return .U32, .Function, false, false
    }
    ptr_ty := b.m.expressions[int(pointer_handle)].ty
    if int(ptr_ty) >= len(b.m.types) {
        return .U32, .Function, false, false
    }
    ptr, is_ptr := ir.type_get(b.m, ptr_ty).inner.(ir.Pointer_Type)
    if !is_ptr {
        return .U32, .Function, false, false
    }
    if int(ptr.base) >= len(b.m.types) {
        return .U32, ptr.address_space, false, false
    }
    #partial switch inner in ir.type_get(b.m, ptr.base).inner {
    case ir.Atomic_Type:
        return inner.scalar, ptr.address_space, inner.vector_size == 2, true
    case ir.Scalar_Type:
        return inner.kind, ptr.address_space, false, true
    }
    return .U32, ptr.address_space, false, false
}

compile_atomic_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Atomic) {
    b := ctx.b
    ptr_id := compile_expr(ctx, kind.pointer)
    scalar, space, vector2, ok := atomic_pointer_info(b, kind.pointer)
    if !ok {
        report_unsupported(b, {}, "atomic statement pointer has unsupported type")
        return
    }
    if scalar == .I64 || scalar == .U64 || vector2 {
        use_capability(b, Cap_Int64Atomics)
    }
    scope_const := u32_constant(b, space == .Work_Group ? Scope_Workgroup : Scope_Device)
    semantics_const := u32_constant(b, MemSem_MaskNone)
    op_scalar := scalar
    if vector2 {
        op_scalar = .U64
    }
    scalar_ty_id := scalar_type_id(b, op_scalar)
    value_id := u32(0)
    if value, has_value := kind.value.?; has_value {
        value_id = compile_expr(ctx, value)
        if vector2 {
            bits_id := new_id(b)
            fctx_emit_typed(ctx, Op_Bitcast, scalar_ty_id, bits_id, value_id)
            value_id = bits_id
        }
    }
    compare_id := u32(0)
    if compare, has_compare := kind.compare.?; has_compare {
        compare_id = compile_expr(ctx, compare)
    }
    if b.failed {
        return
    }
    result_id := u32(0)
    result_handle: Maybe(ir.Expr_Handle)
    if res, has_res := kind.result.?; has_res {
        result_handle = res
    }
    result_shape_ty_id := scalar_ty_id

    #partial switch kind.fun {
    case .Load:
        result_id = new_id(b)
        fctx_emit_typed(
            ctx,
            Op_AtomicLoad,
            scalar_ty_id,
            result_id,
            ptr_id,
            scope_const,
            semantics_const,
        )
    case .Store:
        fctx_emit(ctx, Op_AtomicStore, ptr_id, scope_const, semantics_const, value_id)
    case .Add:
        result_id = new_id(b)
        fctx_emit_typed(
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
        result_id = new_id(b)
        fctx_emit_typed(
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
        result_id = new_id(b)
        fctx_emit_typed(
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
        result_id = new_id(b)
        fctx_emit_typed(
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
        result_id = new_id(b)
        fctx_emit_typed(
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
        result_id = new_id(b)
        fctx_emit_typed(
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
        result_id = new_id(b)
        fctx_emit_typed(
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
        result_id = new_id(b)
        fctx_emit_typed(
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
        result_id = new_id(b)
        fctx_emit_typed(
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
        result_id = new_id(b)
        fctx_emit_typed(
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
        old_id := new_id(b)
        fctx_emit_typed(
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
        bool_ty := scalar_type_id(b, .Bool)
        exchanged_id := new_id(b)
        fctx_emit_typed(ctx, Op_IEqual, bool_ty, exchanged_id, old_id, compare_id)
        if res, has_res := result_handle.?; has_res {
            result_shape_ty_id = type_id(b, b.m.expressions[int(res)].ty)
        }
        struct_id := new_id(b)
        fctx_emit_typed(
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

emit_workgroup_barrier :: proc(ctx: ^Func_Ctx) {
    b := ctx.b
    scope := u32_constant(b, Scope_Workgroup)
    sem := u32_constant(b, MemSem_AcquireReleaseMask | MemSem_WorkgroupMemoryMask)
    fctx_emit(ctx, Op_ControlBarrier, scope, scope, sem)
}

compile_workgroup_uniform_load_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Workgroup_Uniform_Load,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    ptr_id := compile_expr(ctx, kind.pointer)
    emit_workgroup_barrier(ctx)
    scalar, _, _, atomic := atomic_pointer_info(b, kind.pointer)
    if atomic {
        scope := u32_constant(b, Scope_Workgroup)
        sem := u32_constant(b, MemSem_MaskNone)
        id := new_id(b)
        fctx_emit_typed(ctx, Op_AtomicLoad, scalar_type_id(b, scalar), id, ptr_id, scope, sem)
        return id
    }
    id := new_id(b)
    fctx_emit_typed(ctx, Op_Load, type_id(b, result_ty), id, ptr_id)
    _ = handle
    return id
}

// -----------------------------------------------------------------------------
// Image helpers
// -----------------------------------------------------------------------------

image_type_from_expr :: proc(
    b: ^Module,
    handle: ir.Expr_Handle,
) -> (
    image: ir.Image_Type,
    ok: bool,
) {
    if int(handle) >= len(b.m.expressions) {
        return {}, false
    }
    ty := b.m.expressions[int(handle)].ty
    if int(ty) >= len(b.m.types) {
        return {}, false
    }
    img, is_img := ir.type_get(b.m, ty).inner.(ir.Image_Type)
    return img, is_img
}

image_scalar_component_kind :: proc(b: ^Module, handle: ir.Expr_Handle) -> ir.Scalar_Kind {
    if int(handle) >= len(b.m.expressions) {
        return .F32
    }
    shape, ok := get_type_shape(b, b.m.expressions[int(handle)].ty)
    if ok {
        return shape.scalar
    }
    return .F32
}

combine_image_coordinates :: proc(
    ctx: ^Func_Ctx,
    coordinate: ir.Expr_Handle,
    array_index: Maybe(ir.Expr_Handle),
    target_kind: ir.Scalar_Kind,
) -> u32 {
    b := ctx.b
    coord_id := compile_expr(ctx, coordinate)
    coord_expr := &b.m.expressions[int(coordinate)]
    coord_shape, coord_ok := get_type_shape(b, coord_expr.ty)
    if !coord_ok {
        report_unsupported(b, coord_expr.span, "unsupported image coordinate type")
        return coord_id
    }
    coord_kind := coord_shape.scalar
    // Convert coordinate to the target component kind if necessary.
    if coord_kind != target_kind {
        coord_shape.scalar = target_kind
        coord_id = compile_numeric_conversion(
            ctx,
            coord_id,
            Type_Shape{kind = coord_shape.kind, size = coord_shape.size, scalar = target_kind},
            coord_kind,
            target_kind,
        )
        coord_kind = target_kind
    }
    idx_handle, has_idx := array_index.?
    if !has_idx {
        return coord_id
    }
    idx_id := compile_expr(ctx, idx_handle)
    idx_expr := &b.m.expressions[int(idx_handle)]
    idx_shape, idx_ok := get_type_shape(b, idx_expr.ty)
    if !idx_ok {
        report_unsupported(b, idx_expr.span, "unsupported image array index type")
        return coord_id
    }
    if idx_shape.scalar != target_kind {
        idx_id = compile_numeric_conversion(
            ctx,
            idx_id,
            Type_Shape{kind = .Scalar, scalar = target_kind},
            idx_shape.scalar,
            target_kind,
        )
    }
    // Build the combined coordinate vector.
    if coord_shape.kind == .Scalar {
        vec_ty := vector_type_id(b, 2, target_kind)
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, vec_ty)
        inst_word(&ctx.body, id)
        inst_word(&ctx.body, coord_id)
        inst_word(&ctx.body, idx_id)
        inst_end(&ctx.body, start)
        return id
    }
    if coord_shape.kind == .Vector {
        new_size := coord_shape.size + 1
        vec_ty := vector_type_id(b, new_size, target_kind)
        scalar_ty := scalar_type_id(b, target_kind)
        comps := make([dynamic]u32, 0, int(coord_shape.size) + 1, b.allocator)
        for i in 0 ..< int(coord_shape.size) {
            comp := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, scalar_ty, comp, coord_id, u32(i))
            append(&comps, comp)
        }
        append(&comps, idx_id)
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, vec_ty)
        inst_word(&ctx.body, id)
        for c in comps {
            inst_word(&ctx.body, c)
        }
        inst_end(&ctx.body, start)
        return id
    }
    return coord_id
}

convert_expr_to_f32 :: proc(ctx: ^Func_Ctx, id: u32, ir_type: ir.Type_Handle) -> u32 {
    b := ctx.b
    shape, ok := get_type_shape(b, ir_type)
    if !ok || shape.scalar == .F32 {
        return id
    }
    return compile_numeric_conversion(
        ctx,
        id,
        Type_Shape{kind = shape.kind, size = shape.size, scalar = .F32},
        shape.scalar,
        .F32,
    )
}

convert_expr_to_u32_scalar :: proc(ctx: ^Func_Ctx, id: u32, ir_type: ir.Type_Handle) -> u32 {
    b := ctx.b
    shape, ok := get_type_shape(b, ir_type)
    if !ok || shape.scalar == .U32 {
        return id
    }
    return compile_numeric_conversion(
        ctx,
        id,
        Type_Shape{kind = shape.kind, size = shape.size, scalar = .U32},
        shape.scalar,
        .U32,
    )
}

compile_image_sample_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Image_Sample,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    image, image_ok := image_type_from_expr(b, kind.image)
    if !image_ok {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "image sample operand is not an image",
        )
        return 0
    }
    image_id := compile_expr(ctx, kind.image)
    sampler_id := compile_expr(ctx, kind.sampler)
    image_ty_id := type_id(b, b.m.expressions[int(kind.image)].ty)
    sampled_image_ty := sampled_image_type_for(b, image_ty_id)
    sampled_image_id := new_id(b)
    fctx_emit_typed(ctx, Op_SampledImage, sampled_image_ty, sampled_image_id, image_id, sampler_id)

    use_float_coords := image.dimension != .D1 || true
    _ = use_float_coords
    coords_id := combine_image_coordinates(ctx, kind.coordinate, kind.array_index, .F32)
    if b.failed {
        return 0
    }
    coord_type := &b.m.expressions[int(kind.coordinate)].ty
    _ = coord_type

    offset_id := u32(0)
    has_offset := false
    if offset, has := kind.offset.?; has {
        offset_id = compile_expr(ctx, offset)
        has_offset = true
    }
    depth_id := u32(0)
    has_depth := false
    if dref, has := kind.depth_ref.?; has {
        depth_id = compile_expr(ctx, dref)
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
    case ir.Sample_Auto:
        implicit = true
    case ir.Sample_Bias:
        implicit = true
        bias_id = compile_expr(ctx, level.expr)
        has_bias = true
    case ir.Sample_Zero:
        explicit = true
        lod_id = f32_constant(b, 0.0)
        has_lod_operand = true
    case ir.Sample_One:
        explicit = true
        lod_id = f32_constant(b, 1.0)
        has_lod_operand = true
    case ir.Sample_Base_Clamp:
        explicit = true
        lod_id = f32_constant(b, 0.0)
        has_lod_operand = true
    case ir.Sample_Exact:
        explicit = true
        lvl_id := compile_expr(ctx, level.expr)
        lvl_ty := b.m.expressions[int(level.expr)].ty
        lod_id = convert_expr_to_f32(ctx, lvl_id, lvl_ty)
        has_lod_operand = true
    case ir.Sample_Gradient:
        explicit = true
        grad_dx = compile_expr(ctx, level.dx)
        grad_dy = compile_expr(ctx, level.dy)
        has_grad = true
    }
    if b.failed {
        return 0
    }

    needs_sub_access := image.class == .Depth && !has_depth
    instruction_result_ty := type_id(b, result_ty)
    vec4_f32 := vector_type_id(b, 4, .F32)
    if needs_sub_access {
        instruction_result_ty = vec4_f32
    }

    op: u32
    if has_depth {
        op = explicit ? Op_ImageSampleDrefExplicitLod : Op_ImageSampleDrefImplicitLod
    } else {
        op = explicit ? Op_ImageSampleExplicitLod : Op_ImageSampleImplicitLod
    }
    op_id := new_id(b)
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
    start := inst_begin(&ctx.body, op)
    inst_word(&ctx.body, instruction_result_ty)
    inst_word(&ctx.body, op_id)
    inst_word(&ctx.body, sampled_image_id)
    inst_word(&ctx.body, coords_id)
    if has_depth {
        inst_word(&ctx.body, depth_id)
    }
    if mask != 0 {
        inst_word(&ctx.body, mask)
        if has_bias {
            inst_word(&ctx.body, bias_id)
        }
        if has_lod_operand {
            inst_word(&ctx.body, lod_id)
        }
        if has_grad {
            inst_word(&ctx.body, grad_dx)
            inst_word(&ctx.body, grad_dy)
        }
        if has_offset {
            inst_word(&ctx.body, offset_id)
        }
    }
    inst_end(&ctx.body, start)

    if needs_sub_access {
        final_id := new_id(b)
        fctx_emit_typed(ctx, Op_CompositeExtract, type_id(b, result_ty), final_id, op_id, 0)
        return final_id
    }
    return op_id
}

compile_image_load_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Image_Load,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    image, image_ok := image_type_from_expr(b, kind.image)
    if !image_ok {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "image load operand is not an image",
        )
        return 0
    }
    image_id := compile_expr(ctx, kind.image)
    coord_kind := image_scalar_component_kind(b, kind.coordinate)
    if coord_kind != .I32 && coord_kind != .U32 {
        coord_kind = .I32
    }
    coords_id := combine_image_coordinates(ctx, kind.coordinate, kind.array_index, coord_kind)
    if b.failed {
        return 0
    }
    level_id := u32(0)
    has_level := false
    if level, has := kind.level.?; has {
        level_id = compile_expr(ctx, level)
        has_level = true
    }
    sample_id := u32(0)
    has_sample := false
    if sample, has := kind.sample_index.?; has {
        sample_id = compile_expr(ctx, sample)
        has_sample = true
    }
    if b.failed {
        return 0
    }
    op := image.class == .Storage ? Op_ImageRead : Op_ImageFetch
    needs_sub_access := image.class == .Depth
    instruction_result_ty := type_id(b, result_ty)
    if needs_sub_access {
        instruction_result_ty = vector_type_id(b, 4, .F32)
    }
    op_id := new_id(b)
    start := inst_begin(&ctx.body, op)
    inst_word(&ctx.body, instruction_result_ty)
    inst_word(&ctx.body, op_id)
    inst_word(&ctx.body, image_id)
    inst_word(&ctx.body, coords_id)
    mask: u32 = 0
    if has_level {
        mask |= ImgOp_LodMask
    }
    if has_sample {
        mask |= ImgOp_SampleMask
    }
    if mask != 0 {
        inst_word(&ctx.body, mask)
        if has_level {
            inst_word(&ctx.body, level_id)
        }
        if has_sample {
            inst_word(&ctx.body, sample_id)
        }
    }
    inst_end(&ctx.body, start)
    if needs_sub_access {
        final_id := new_id(b)
        fctx_emit_typed(ctx, Op_CompositeExtract, type_id(b, result_ty), final_id, op_id, 0)
        return final_id
    }
    return op_id
}

image_dimension_components :: proc(
    dim: ir.Image_Dimension,
) -> (
    dim_coords: int,
    arrayed: bool,
    is_3d: bool,
) {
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
    return 2, false, false
}

query_image_size :: proc(
    ctx: ^Func_Ctx,
    image_id: u32,
    image_ty_id: u32,
    image: ir.Image_Type,
    level: Maybe(ir.Expr_Handle),
) -> (
    extended_id: u32,
    extended_ty: u32,
    dim_coords: int,
    arrayed: bool,
) {
    b := ctx.b
    use_capability(b, Cap_ImageQuery)
    dim_coords, arrayed, _ = image_dimension_components(image.dimension)
    ext_components := min(dim_coords + (arrayed ? 1 : 0), 4)
    extended_ty =
        ext_components == 1 ? scalar_type_id(b, .U32) : vector_type_id(b, u8(ext_components), .U32)
    extended_id = new_id(b)
    use_size := image.class == .Storage || image.dimension == .D2_Multisampled
    if use_size {
        fctx_emit_typed(ctx, Op_ImageQuerySize, extended_ty, extended_id, image_id)
        return
    }
    level_id: u32
    if lvl, has := level.?; has {
        lvl_id := compile_expr(ctx, lvl)
        level_id = convert_expr_to_u32_scalar(ctx, lvl_id, b.m.expressions[int(lvl)].ty)
    } else {
        level_id = u32_constant(b, 0)
    }
    fctx_emit_typed(ctx, Op_ImageQuerySizeLod, extended_ty, extended_id, image_id, level_id)
    return
}

compile_image_atomic_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Image_Atomic) {
    b := ctx.b
    image, image_ok := image_type_from_expr(b, kind.image)
    if !image_ok {
        report_unsupported(b, {}, "texture atomic operand is not an image")
        return
    }
    if image.class != .Storage || image.access != .Atomic {
        report_unsupported(b, {}, "texture atomic operand requires an atomic storage texture")
        return
    }
    image_ptr_id: u32
    if int(kind.image) < len(b.m.expressions) {
        if global_ref, is_global := b.m.expressions[int(kind.image)].kind.(ir.Expr_Global_Reference);
           is_global {
            image_ptr_id = global_variable_id(b, global_ref.global)
        }
    }
    if image_ptr_id == 0 {
        report_unsupported(
            b,
            {},
            "SPIR-V texture atomics currently require a module-scope storage texture",
        )
        return
    }
    scalar := image.scalar
    if scalar == .I64 || scalar == .U64 {
        use_capability(b, Cap_Int64Atomics)
    }
    coord_kind := image_scalar_component_kind(b, kind.coordinate)
    if coord_kind != .I32 && coord_kind != .U32 {
        coord_kind = .I32
    }
    coords_id := combine_image_coordinates(ctx, kind.coordinate, kind.array_index, coord_kind)
    value_id := compile_expr(ctx, kind.value)
    if b.failed {
        return
    }
    scalar_ty_id := scalar_type_id(b, scalar)
    pointer_ty_id := spirv_pointer_type(b, scalar_ty_id, SC_Image)
    pointer_id := new_id(b)
    sample_id := u32_constant(b, 0)
    fctx_emit_typed(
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
        report_unsupported(b, {}, "unsupported texture atomic operation")
        return
    }
    scope_id := u32_constant(b, Scope_Device)
    semantics_id := u32_constant(b, MemSem_MaskNone)
    result_id := new_id(b)
    fctx_emit_typed(ctx, op, scalar_ty_id, result_id, pointer_id, scope_id, semantics_id, value_id)
}

compile_cooperative_load_expr :: proc(
    ctx: ^Func_Ctx,
    kind: ir.Expr_Cooperative_Load,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    pointer_id := compile_expr(ctx, kind.pointer)
    stride_id := compile_expr(ctx, kind.stride)
    if b.failed {
        return 0
    }
    layout_id := u32_constant(b, kind.row_major ? CM_Layout_RowMajorKHR : CM_Layout_ColumnMajorKHR)
    id := new_id(b)
    fctx_emit_typed(
        ctx,
        Op_CooperativeMatrixLoadKHR,
        type_id(b, result_ty),
        id,
        pointer_id,
        layout_id,
        stride_id,
    )
    return id
}

compile_cooperative_multiply_add_expr :: proc(
    ctx: ^Func_Ctx,
    kind: ir.Expr_Cooperative_Multiply_Add,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    a_id := compile_expr(ctx, kind.a)
    b_id := compile_expr(ctx, kind.b)
    c_id := compile_expr(ctx, kind.c)
    if b.failed {
        return 0
    }
    id := new_id(b)
    fctx_emit_typed(
        ctx,
        Op_CooperativeMatrixMulAddKHR,
        type_id(b, result_ty),
        id,
        a_id,
        b_id,
        c_id,
    )
    return id
}

compile_cooperative_store_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Cooperative_Store) {
    b := ctx.b
    target_id := compile_expr(ctx, kind.target)
    pointer_id := compile_expr(ctx, kind.pointer)
    stride_id := compile_expr(ctx, kind.stride)
    if b.failed {
        return
    }
    layout_id := u32_constant(b, kind.row_major ? CM_Layout_RowMajorKHR : CM_Layout_ColumnMajorKHR)
    fctx_emit(ctx, Op_CooperativeMatrixStoreKHR, pointer_id, target_id, layout_id, stride_id)
}

compile_ray_query_get_intersection_expr :: proc(
    ctx: ^Func_Ctx,
    kind: ir.Expr_Ray_Query_Get_Intersection,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    use_capability(b, Cap_RayQueryKHR)
    use_extension(b, "SPV_KHR_ray_query")
    query_id := compile_expr(ctx, kind.query)
    if b.failed {
        return 0
    }
    st, is_struct := ir.type_get(b.m, result_ty).inner.(ir.Struct_Type)
    if !is_struct || len(st.members) != 11 {
        report_unsupported(
            b,
            b.m.expressions[int(kind.query)].span,
            "unsupported ray intersection type",
        )
        return 0
    }
    intersection_id := u32_constant(b, kind.committed ? 1 : 0)
    get_field :: proc(
        ctx: ^Func_Ctx,
        op: u32,
        result_ty_id: u32,
        query_id: u32,
        intersection_id: u32,
    ) -> u32 {
        id := new_id(ctx.b)
        fctx_emit_typed(ctx, op, result_ty_id, id, query_id, intersection_id)
        return id
    }
    u32_ty := scalar_type_id(b, .U32)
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
        cond := new_id(b)
        fctx_emit_typed(
            ctx,
            Op_IEqual,
            scalar_type_id(b, .Bool),
            cond,
            raw_kind,
            u32_constant(b, 0),
        )
        kind_id = new_id(b)
        fctx_emit_typed(
            ctx,
            Op_Select,
            u32_ty,
            kind_id,
            cond,
            u32_constant(b, 1),
            u32_constant(b, 3),
        )
    }
    values: [11]u32
    values[0] = kind_id
    values[1] = get_field(
        ctx,
        Op_RayQueryGetIntersectionTKHR,
        type_id(b, st.members[1].ty),
        query_id,
        intersection_id,
    )
    values[2] = get_field(
        ctx,
        Op_RayQueryGetIntersectionInstanceCustomIndexKHR,
        type_id(b, st.members[2].ty),
        query_id,
        intersection_id,
    )
    values[3] = get_field(
        ctx,
        Op_RayQueryGetIntersectionInstanceIdKHR,
        type_id(b, st.members[3].ty),
        query_id,
        intersection_id,
    )
    values[4] = get_field(
        ctx,
        Op_RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR,
        type_id(b, st.members[4].ty),
        query_id,
        intersection_id,
    )
    values[5] = get_field(
        ctx,
        Op_RayQueryGetIntersectionGeometryIndexKHR,
        type_id(b, st.members[5].ty),
        query_id,
        intersection_id,
    )
    values[6] = get_field(
        ctx,
        Op_RayQueryGetIntersectionPrimitiveIndexKHR,
        type_id(b, st.members[6].ty),
        query_id,
        intersection_id,
    )
    values[7] = get_field(
        ctx,
        Op_RayQueryGetIntersectionBarycentricsKHR,
        type_id(b, st.members[7].ty),
        query_id,
        intersection_id,
    )
    values[8] = get_field(
        ctx,
        Op_RayQueryGetIntersectionFrontFaceKHR,
        type_id(b, st.members[8].ty),
        query_id,
        intersection_id,
    )
    values[9] = get_field(
        ctx,
        Op_RayQueryGetIntersectionObjectToWorldKHR,
        type_id(b, st.members[9].ty),
        query_id,
        intersection_id,
    )
    values[10] = get_field(
        ctx,
        Op_RayQueryGetIntersectionWorldToObjectKHR,
        type_id(b, st.members[10].ty),
        query_id,
        intersection_id,
    )
    id := new_id(b)
    start := inst_begin(&ctx.body, Op_CompositeConstruct)
    inst_word(&ctx.body, type_id(b, result_ty))
    inst_word(&ctx.body, id)
    for value in values {
        inst_word(&ctx.body, value)
    }
    inst_end(&ctx.body, start)
    return id
}

compile_ray_query_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Ray_Query) {
    b := ctx.b
    use_capability(b, Cap_RayQueryKHR)
    use_extension(b, "SPV_KHR_ray_query")
    query_id := compile_expr(ctx, kind.query)
    if b.failed {
        return
    }
    switch kind.kind {
    case .Initialize:
        acc_expr, has_acc := kind.acceleration_structure.?
        desc_expr, has_desc := kind.descriptor.?
        if !has_acc || !has_desc {
            report_error(b, {}, "internal error: incomplete ray query initialize")
            return
        }
        acc_id := compile_expr(ctx, acc_expr)
        desc_id := compile_expr(ctx, desc_expr)
        if b.failed {
            return
        }
        u32_ty := scalar_type_id(b, .U32)
        f32_ty := scalar_type_id(b, .F32)
        vec3_ty := vector_type_id(b, 3, .F32)
        extract_field :: proc(ctx: ^Func_Ctx, ty_id: u32, value_id: u32, index: u32) -> u32 {
            id := new_id(ctx.b)
            fctx_emit_typed(ctx, Op_CompositeExtract, ty_id, id, value_id, index)
            return id
        }
        flags_id := extract_field(ctx, u32_ty, desc_id, 0)
        cull_mask_id := extract_field(ctx, u32_ty, desc_id, 1)
        tmin_id := extract_field(ctx, f32_ty, desc_id, 2)
        tmax_id := extract_field(ctx, f32_ty, desc_id, 3)
        origin_id := extract_field(ctx, vec3_ty, desc_id, 4)
        dir_id := extract_field(ctx, vec3_ty, desc_id, 5)
        if tracker, has_tracker := ray_query_tracker_for(ctx, kind.query); has_tracker {
            fctx_emit(ctx, Op_Store, tracker.tracker_id, u32_constant(b, 0))
            fctx_emit(ctx, Op_Store, tracker.tmax_id, tmax_id)
        }
        fctx_emit(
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
        result_id := new_id(b)
        fctx_emit_typed(ctx, Op_RayQueryProceedKHR, scalar_type_id(b, .Bool), result_id, query_id)
        if tracker, has_tracker := ray_query_tracker_for(ctx, kind.query); has_tracker {
            u32_ty := scalar_type_id(b, .U32)
            cur_id := new_id(b)
            fctx_emit_typed(ctx, Op_Load, u32_ty, cur_id, tracker.tracker_id)
            started_id := new_id(b)
            fctx_emit_typed(ctx, Op_BitwiseOr, u32_ty, started_id, cur_id, u32_constant(b, 1))
            finished_id := new_id(b)
            fctx_emit_typed(ctx, Op_BitwiseOr, u32_ty, finished_id, started_id, u32_constant(b, 2))
            next_id := new_id(b)
            fctx_emit_typed(ctx, Op_Select, u32_ty, next_id, result_id, started_id, finished_id)
            fctx_emit(ctx, Op_Store, tracker.tracker_id, next_id)
        }
        if result_handle, has_result := kind.result.?; has_result {
            ctx.expr_cache[result_handle] = result_id
        }
    case .Generate_Intersection:
        hit_expr, has_hit := kind.hit_t.?
        if !has_hit {
            report_error(b, {}, "internal error: incomplete ray query generateIntersection")
            return
        }
        hit_id := compile_expr(ctx, hit_expr)
        if b.failed {
            return
        }
        fctx_emit(ctx, Op_RayQueryGenerateIntersectionKHR, query_id, hit_id)
    case .Confirm_Intersection:
        fctx_emit(ctx, Op_RayQueryConfirmIntersectionKHR, query_id)
    case .Terminate:
        fctx_emit(ctx, Op_RayQueryTerminateKHR, query_id)
        if tracker, has_tracker := ray_query_tracker_for(ctx, kind.query); has_tracker {
            u32_ty := scalar_type_id(b, .U32)
            cur_id := new_id(b)
            fctx_emit_typed(ctx, Op_Load, u32_ty, cur_id, tracker.tracker_id)
            next_id := new_id(b)
            fctx_emit_typed(ctx, Op_BitwiseOr, u32_ty, next_id, cur_id, u32_constant(b, 2))
            fctx_emit(ctx, Op_Store, tracker.tracker_id, next_id)
        }
    }
}

compile_debug_printf_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Debug_Printf) {
    b := ctx.b
    use_extension(b, "SPV_KHR_non_semantic_info")
    import_id := b.debug_printf_import_id
    if import_id == 0 {
        import_id = new_id(b)
        start := inst_begin(&b.imports, Op_ExtInstImport)
        inst_word(&b.imports, import_id)
        inst_string(&b.imports, "NonSemantic.DebugPrintf")
        inst_end(&b.imports, start)
        b.debug_printf_import_id = import_id
    }
    arg_ids := make([]u32, len(kind.args), b.allocator)
    for arg, i in kind.args {
        arg_ids[i] = compile_expr(ctx, arg)
    }
    if b.failed {
        return
    }
    string_id := new_id(b)
    start_str := inst_begin(&b.debug_strings, Op_String)
    inst_word(&b.debug_strings, string_id)
    inst_string(&b.debug_strings, kind.format)
    inst_end(&b.debug_strings, start_str)
    print_id := new_id(b)
    start := inst_begin(&ctx.body, Op_ExtInst)
    inst_word(&ctx.body, void_type_id(b))
    inst_word(&ctx.body, print_id)
    inst_word(&ctx.body, import_id)
    inst_word(&ctx.body, 1)
    inst_word(&ctx.body, string_id)
    for arg_id in arg_ids {
        inst_word(&ctx.body, arg_id)
    }
    inst_end(&ctx.body, start)
}

compile_image_query_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Image_Query,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    image, image_ok := image_type_from_expr(b, kind.image)
    if !image_ok {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "image query operand is not an image",
        )
        return 0
    }
    image_id := compile_expr(ctx, kind.image)
    image_ty_id := type_id(b, b.m.expressions[int(kind.image)].ty)
    res_ty_id := type_id(b, result_ty)
    res_shape, res_ok := get_type_shape(b, result_ty)
    if !res_ok {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "unsupported image query result type",
        )
        return 0
    }
    dim_coords, _, _ := image_dimension_components(image.dimension)

    #partial switch kind.kind {
    case .Size:
        ext_id, ext_ty, _, _ := query_image_size(ctx, image_id, image_ty_id, image, kind.level)
        if ext_ty == res_ty_id {
            return ext_id
        }
        if res_shape.kind == .Vector {
            result_size := int(res_shape.size)
            id := new_id(b)
            start := inst_begin(&ctx.body, Op_VectorShuffle)
            inst_word(&ctx.body, res_ty_id)
            inst_word(&ctx.body, id)
            inst_word(&ctx.body, ext_id)
            inst_word(&ctx.body, ext_id)
            for i in 0 ..< result_size {
                inst_word(&ctx.body, u32(i))
            }
            inst_end(&ctx.body, start)
            return id
        }
        id := new_id(b)
        fctx_emit_typed(ctx, Op_CompositeExtract, res_ty_id, id, ext_id, 0)
        return id
    case .Layers:
        use_capability(b, Cap_ImageQuery)
        ext_components := dim_coords + 1
        ext_ty := vector_type_id(b, u8(ext_components), .U32)
        ext_id := new_id(b)
        use_size := image.class == .Storage || image.dimension == .D2_Multisampled
        if use_size {
            fctx_emit_typed(ctx, Op_ImageQuerySize, ext_ty, ext_id, image_id)
        } else {
            fctx_emit_typed(
                ctx,
                Op_ImageQuerySizeLod,
                ext_ty,
                ext_id,
                image_id,
                u32_constant(b, 0),
            )
        }
        id := new_id(b)
        fctx_emit_typed(ctx, Op_CompositeExtract, res_ty_id, id, ext_id, u32(dim_coords))
        return id
    case .Levels:
        use_capability(b, Cap_ImageQuery)
        id := new_id(b)
        fctx_emit_typed(ctx, Op_ImageQueryLevels, res_ty_id, id, image_id)
        return id
    case .Samples:
        use_capability(b, Cap_ImageQuery)
        id := new_id(b)
        fctx_emit_typed(ctx, Op_ImageQuerySamples, res_ty_id, id, image_id)
        return id
    }
    return 0
}

compile_image_gather_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Image_Gather,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    _, image_ok := image_type_from_expr(b, kind.image)
    if !image_ok {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "image gather operand is not an image",
        )
        return 0
    }
    image_id := compile_expr(ctx, kind.image)
    sampler_id := compile_expr(ctx, kind.sampler)
    image_ty_id := type_id(b, b.m.expressions[int(kind.image)].ty)
    sampled_image_ty := sampled_image_type_for(b, image_ty_id)
    sampled_image_id := new_id(b)
    fctx_emit_typed(ctx, Op_SampledImage, sampled_image_ty, sampled_image_id, image_id, sampler_id)
    coords_id := combine_image_coordinates(ctx, kind.coordinate, kind.array_index, .F32)
    if b.failed {
        return 0
    }
    offset_id := u32(0)
    has_offset := false
    if offset, has := kind.offset.?; has {
        offset_id = compile_expr(ctx, offset)
        has_offset = true
    }
    depth_id := u32(0)
    has_depth := false
    if dref, has := kind.depth_ref.?; has {
        depth_id = compile_expr(ctx, dref)
        has_depth = true
    }
    if b.failed {
        return 0
    }
    op_id := new_id(b)
    op := has_depth ? Op_ImageDrefGather : Op_ImageGather
    start := inst_begin(&ctx.body, op)
    inst_word(&ctx.body, type_id(b, result_ty))
    inst_word(&ctx.body, op_id)
    inst_word(&ctx.body, sampled_image_id)
    inst_word(&ctx.body, coords_id)
    if has_depth {
        inst_word(&ctx.body, depth_id)
    } else {
        inst_word(&ctx.body, u32_constant(b, kind.component))
    }
    if has_offset {
        inst_word(&ctx.body, ImgOp_ConstOffsetMask)
        inst_word(&ctx.body, offset_id)
    }
    inst_end(&ctx.body, start)
    return op_id
}

compile_image_store_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Image_Store) {
    b := ctx.b
    _, image_ok := image_type_from_expr(b, kind.image)
    if !image_ok {
        report_unsupported(b, {}, "textureStore operand is not an image")
        return
    }
    image_id := compile_expr(ctx, kind.image)
    coord_kind := image_scalar_component_kind(b, kind.coordinate)
    if coord_kind != .I32 && coord_kind != .U32 {
        coord_kind = .I32
    }
    coords_id := combine_image_coordinates(ctx, kind.coordinate, kind.array_index, coord_kind)
    value_id := compile_expr(ctx, kind.value)
    if b.failed {
        return
    }
    fctx_emit(ctx, Op_ImageWrite, image_id, coords_id, value_id)
}
