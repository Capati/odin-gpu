package shader
import "core:fmt"
import "core:strings"

/*
Constant folding and constant literal emission for the HLSL backend.

WGSL constant expressions that HLSL needs as compile-time values -- array lengths, texture
levels, restricted indices -- are folded here, and lowered `Const_Value`s are rewritten as HLSL
literals, constructors and zero initializers. Literals must carry the right type suffix because
HLSL types literals by their spelling.

Note:

- Non-finite constants are rejected by `hlsl_write_const_value`: HLSL has no literal spelling
  for NaN or infinity, so they cannot be folded into source.
*/

/*
Returns the WGSL zero value of one scalar kind.

Inputs:

- `kind`: scalar kind whose zero value is wanted.

Returns:

- The zero in the matching `Scalar_Value` variant. The trailing return is an unreachable
  fallback that keeps the procedure total.
*/
hlsl_scalar_zero_value :: proc(kind: Ir_Scalar_Kind) -> Ir_Scalar_Value {
    // Every WGSL scalar kind has its own zero value; the trailing return
    // keeps the procedure total if a kind is ever added.
    switch kind {
    case .Bool:
        return false
    case .I32:
        return i32(0)
    case .U32:
        return u32(0)
    case .F32:
        return f32(0)
    case .F16:
        return f16(0)
    case .I64:
        return i64(0)
    case .U64:
        return u64(0)
    case .F64:
        return f64(0)
    }
    return i32(0)
}

/*
Views a scalar value as f64 for constant folding.

Inputs:

- `value`: the scalar to convert; bools map to 0.0/1.0.

Returns:

- The converted value and true, or (0, false) for a variant that is not a scalar.
*/
hlsl_scalar_value_as_f64 :: proc(value: Ir_Scalar_Value) -> (f64, bool) {
    // Constant folding works in f64 so that every scalar variant has one
    // numeric view.
    #partial switch v in value {
    case bool:
        return v ? 1.0 : 0.0, true
    case i32:
        return f64(v), true
    case u32:
        return f64(v), true
    case f32:
        return f64(v), true
    case f16:
        return f64(v), true
    case i64:
        return f64(v), true
    case u64:
        return f64(v), true
    case f64:
        return v, true
    }
    return 0, false
}

/*
Views a scalar value as i64 for constant folding.

Inputs:

- `value`: the scalar to convert; floats truncate toward zero and bools map to 0/1.

Returns:

- The converted value and true, or (0, false) for a variant that is not a scalar.
*/
hlsl_scalar_value_as_i64 :: proc(value: Ir_Scalar_Value) -> (i64, bool) {
    // Floats truncate toward zero and bools become 0/1, as WGSL conversions do.
    #partial switch v in value {
    case bool:
        return v ? 1 : 0, true
    case i32:
        return i64(v), true
    case u32:
        return i64(v), true
    case i64:
        return v, true
    case u64:
        return i64(v), true
    case f32:
        return i64(v), true
    case f16:
        return i64(v), true
    case f64:
        return i64(v), true
    }
    return 0, false
}

/*
Views a scalar value as u64 for constant folding.

Inputs:

- `value`: the scalar to convert; a negative i32 wraps through u32 so the bit pattern survives
  the round trip.

Returns:

- The converted value and true, or (0, false) for a variant that is not a scalar.
*/
hlsl_scalar_value_as_u64 :: proc(value: Ir_Scalar_Value) -> (u64, bool) {
    // A negative i32 wraps through u32 so the bit pattern survives.
    #partial switch v in value {
    case bool:
        return v ? 1 : 0, true
    case i32:
        return u64(u32(v)), true
    case u32:
        return u64(v), true
    case u64:
        return v, true
    case i64:
        return u64(v), true
    case f32:
        return u64(v), true
    case f16:
        return u64(v), true
    case f64:
        return u64(v), true
    }
    return 0, false
}

/*
Converts a scalar value to another scalar kind, following WGSL conversion.

Inputs:

- `value`: the scalar to convert.
- `kind`: destination scalar kind.

Returns:

- The converted value and true, or the zero of `kind` and false when the stored variant cannot
  be read as a number.
*/
hlsl_convert_scalar_value :: proc(
    value: Ir_Scalar_Value,
    kind: Ir_Scalar_Kind,
) -> (
    result: Ir_Scalar_Value,
    ok: bool,
) {
    // Each destination kind converts through the widest helper of its own
    // domain, so only kinds that cannot be read as a number fail.
    switch kind {
    case .Bool:
        if v, is_bool := value.(bool); is_bool {
            return v, true
        }
        if f, fok := hlsl_scalar_value_as_f64(value); fok {
            return f != 0.0, true
        }
        return false, false
    case .I32:
        if i, iok := hlsl_scalar_value_as_i64(value); iok {
            return i32(i), true
        }
        return i32(0), false
    case .U32:
        if u, uok := hlsl_scalar_value_as_u64(value); uok {
            return u32(u), true
        }
        return u32(0), false
    case .F32:
        if f, fok := hlsl_scalar_value_as_f64(value); fok {
            return f32(f), true
        }
        return f32(0), false
    case .F16:
        if f, fok := hlsl_scalar_value_as_f64(value); fok {
            return f16(f), true
        }
        return f16(0), false
    case .I64:
        if i, iok := hlsl_scalar_value_as_i64(value); iok {
            return i, true
        }
        return i64(0), false
    case .U64:
        if u, uok := hlsl_scalar_value_as_u64(value); uok {
            return u, true
        }
        return u64(0), false
    case .F64:
        if f, fok := hlsl_scalar_value_as_f64(value); fok {
            return f, true
        }
        return f64(0), false
    }
    return i32(0), false
}

/*
Reports whether an f32 is neither infinite nor NaN.

Inputs:

- `value`: the f32 to test.

Returns:

- true when the exponent bits are not all ones.
*/
hlsl_float_f32_is_finite :: proc(value: f32) -> bool {
    // Exponent bits all ones means infinity or NaN.
    bits := transmute(u32)value
    return bits & 0x7F80_0000 != 0x7F80_0000
}

/*
Reports whether an f64 is neither infinite nor NaN.

Inputs:

- `value`: the f64 to test.

Returns:

- true when the exponent bits are not all ones.
*/
hlsl_float_f64_is_finite :: proc(value: f64) -> bool {
    // Same exponent check as the f32 helper, on the wider word.
    bits := transmute(u64)value
    return bits & 0x7FF0_0000_0000_0000 != 0x7FF0_0000_0000_0000
}

/*
Reports whether a scalar value is finite.

Inputs:

- `value`: the scalar to test.

Returns:

- true for every integer and bool value, and only for finite floats.
*/
hlsl_scalar_value_is_finite :: proc(value: Ir_Scalar_Value) -> bool {
    // Integers and bools are always finite; only the float variants can be NaN
    // or infinite.
    #partial switch v in value {
    case f32:
        return hlsl_float_f32_is_finite(v)
    case f16:
        return hlsl_float_f32_is_finite(f32(v))
    case f64:
        return hlsl_float_f64_is_finite(v)
    }
    return true
}

/*
Reports whether a constant value contains an infinity or a NaN anywhere.

Inputs:

- `value`: the constant to inspect; composites are searched recursively.

Returns:

- true when any leaf scalar is non-finite.
*/
hlsl_const_value_has_non_finite :: proc(value: Ir_Const_Value) -> bool {
    // Composites are searched component by component.
    #partial switch v in value {
    case Ir_Const_Scalar:
        return !hlsl_scalar_value_is_finite(v.value)
    case Ir_Const_Composite:
        for component in v.components {
            if hlsl_const_value_has_non_finite(component) {
                return true
            }
        }
    case Ir_Const_Zero:
    }
    return false
}

/*
Writes a float value as an HLSL float literal.

Inputs:

- `sb`: output builder.
- `value`: the f32 to write.

Note:

- NaN and the infinities have no literal spelling, so they are written as `asfloat(0x...)` with
  the exact bit pattern. A finite value always gets a decimal point so HLSL types the literal as
  float.
*/
hlsl_write_f32_literal :: proc(sb: ^strings.Builder, value: f32) {
    // NaN and infinity have no literal spelling: keep the exact bit pattern
    // behind an asfloat call, and spell the two infinities separately.
    bits := transmute(u32)value
    if bits & 0x7F80_0000 == 0x7F80_0000 {
        if bits & 0x007F_FFFF != 0 {
            fmt.sbprintf(sb, "asfloat(0x%08xu)", bits)
        } else if bits & 0x8000_0000 != 0 {
            strings.write_string(sb, "asfloat(0xff800000u)")
        } else {
            strings.write_string(sb, "asfloat(0x7f800000u)")
        }
        return
    }
    buf: [64]u8
    text := fmt.bprintf(buf[:], "%.9g", f64(value))
    has_decimal := false
    for i in 0 ..< len(text) {
        if text[i] == '.' || text[i] == 'e' || text[i] == 'E' {
            has_decimal = true
            break
        }
    }
    strings.write_string(sb, text)
    if !has_decimal {
        strings.write_string(sb, ".0")
    }
}

/*
Writes a double value as an HLSL double literal.

Inputs:

- `sb`: output builder.
- `value`: the f64 to write.

Note:

- Non-finite values degrade to a signed 1.0L, because HLSL cannot spell them as literals. Finite
  values get a decimal point and an "L" suffix.
*/
hlsl_write_f64_literal :: proc(sb: ^strings.Builder, value: f64) {
    // HLSL cannot spell a non-finite double, so it degrades to a signed 1.0L.
    bits := transmute(u64)value
    if bits & 0x7FF0_0000_0000_0000 == 0x7FF0_0000_0000_0000 {
        strings.write_string(sb, bits & 0x8000_0000_0000_0000 != 0 ? "-1.0L" : "1.0L")
        return
    }
    buf: [96]u8
    text := fmt.bprintf(buf[:], "%.17g", value)
    has_decimal := false
    for i in 0 ..< len(text) {
        if text[i] == '.' || text[i] == 'e' || text[i] == 'E' {
            has_decimal = true
            break
        }
    }
    strings.write_string(sb, text)
    if !has_decimal {
        strings.write_string(sb, ".0")
    }
    strings.write_byte(sb, 'L')
}

/*
Writes a half value as an HLSL half literal.

Inputs:

- `sb`: output builder.
- `value`: the f16 to write.

Note:

- The "h" suffix is what makes HLSL type the literal as half instead of float.
*/
hlsl_write_f16_literal :: proc(sb: ^strings.Builder, value: f16) {
    // The trailing 'h' is what makes HLSL type the literal as half.
    buf: [64]u8
    text := fmt.bprintf(buf[:], "%.9g", f64(value))
    has_decimal := false
    for i in 0 ..< len(text) {
        if text[i] == '.' || text[i] == 'e' || text[i] == 'E' {
            has_decimal = true
            break
        }
    }
    strings.write_string(sb, text)
    if !has_decimal {
        strings.write_string(sb, ".0")
    }
    strings.write_byte(sb, 'h')
}

/*
Writes a scalar value as an HLSL literal of a given scalar kind.

Inputs:

- `sb`: output builder.
- `kind`: destination scalar kind.
- `value`: the value to write; it is converted when the stored variant does not match `kind`.

Note:

- The most negative i32 and i64 are written as subtraction expressions, because the negated
  literal does not fit the signed type.
*/
hlsl_write_scalar_literal :: proc(
    sb: ^strings.Builder,
    kind: Ir_Scalar_Kind,
    value: Ir_Scalar_Value,
) {
    // The stored variant may differ from the destination kind, so read it
    // through the helpers rather than matching on it.
    switch kind {
    case .Bool:
        truth := false
        if v, ok := value.(bool); ok {
            truth = v
        } else if i, iok := hlsl_scalar_value_as_i64(value); iok {
            truth = i != 0
        }
        strings.write_string(sb, truth ? "true" : "false")
    case .I32:
        i, _ := hlsl_scalar_value_as_i64(value)
        iv := i32(i)
        if iv == min(i32) {
            strings.write_string(sb, "(-2147483647 - 1)")
        } else {
            fmt.sbprintf(sb, "%d", iv)
        }
    case .U32:
        u, _ := hlsl_scalar_value_as_u64(value)
        fmt.sbprintf(sb, "%du", u32(u))
    case .F32:
        f, _ := hlsl_scalar_value_as_f64(value)
        hlsl_write_f32_literal(sb, f32(f))
    case .F16:
        f, _ := hlsl_scalar_value_as_f64(value)
        hlsl_write_f16_literal(sb, f16(f))
    case .I64:
        i, _ := hlsl_scalar_value_as_i64(value)
        if i == min(i64) {
            strings.write_string(sb, "(-9223372036854775807LL - 1LL)")
        } else {
            fmt.sbprintf(sb, "%dLL", i)
        }
    case .U64:
        u, _ := hlsl_scalar_value_as_u64(value)
        fmt.sbprintf(sb, "%dULL", u)
    case .F64:
        f, _ := hlsl_scalar_value_as_f64(value)
        hlsl_write_f64_literal(sb, f)
    }
}

/*
Folds a binary operator applied to two scalar constants.

Inputs:

- `op`: the WGSL binary operator.
- `left`: left operand value.
- `right`: right operand value.

Returns:

- The folded result and true, or (0, false) when the operator is not defined for the operand
  types, or when the fold would divide by zero.

Note:

- Logical operators require bool operands; comparisons accept any two numeric operands and
  compare them as f64.
*/
hlsl_eval_const_scalar_binary :: proc(
    op: Ir_Binary_Op,
    left, right: Ir_Scalar_Value,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Logical operators need two bools; comparisons accept any numeric pair
    // and compare as f64.
    #partial switch op {
    case .Logical_And, .Logical_Or:
        lb, lok := left.(bool)
        rb, rok := right.(bool)
        if !lok || !rok {
            return false, false
        }
        return op == .Logical_And ? (lb && rb) : (lb || rb), true
    case .Equal, .Not_Equal, .Less, .Less_Equal, .Greater, .Greater_Equal:
        if lf, lok := hlsl_scalar_value_as_f64(left); lok {
            if rf, rok := hlsl_scalar_value_as_f64(right); rok {
                #partial switch op {
                case .Equal:
                    return lf == rf, true
                case .Not_Equal:
                    return lf != rf, true
                case .Less:
                    return lf < rf, true
                case .Less_Equal:
                    return lf <= rf, true
                case .Greater:
                    return lf > rf, true
                case .Greater_Equal:
                    return lf >= rf, true
                }
            }
        }
        return false, false
    }

    // Arithmetic and bitwise operators fold only when both operands share a
    // variant, which is what the WGSL type rules guarantee.
    #partial switch lv in left {
    case i32:
        rv, ok := right.(i32)
        if !ok {
            return i32(0), false
        }
        #partial switch op {
        case .Add:
            return i32(lv + rv), true
        case .Subtract:
            return i32(lv - rv), true
        case .Multiply:
            return i32(lv * rv), true
        case .Divide:
            if rv == 0 {return i32(0), false}
            return i32(lv / rv), true
        case .Modulo:
            if rv == 0 {return i32(0), false}
            return i32(lv % rv), true
        case .And:
            return i32(lv & rv), true
        case .Or:
            return i32(lv | rv), true
        case .Xor:
            return i32(lv ~ rv), true
        case .Shift_Left:
            return i32(u32(lv) << u32(rv & 31)), true
        case .Shift_Right:
            return i32(lv >> u32(rv & 31)), true
        }
    case u32:
        rv, ok := right.(u32)
        if !ok {return u32(0), false}
        #partial switch op {
        case .Add:
            return u32(lv + rv), true
        case .Subtract:
            return u32(lv - rv), true
        case .Multiply:
            return u32(lv * rv), true
        case .Divide:
            if rv == 0 {return u32(0), false}
            return u32(lv / rv), true
        case .Modulo:
            if rv == 0 {return u32(0), false}
            return u32(lv % rv), true
        case .And:
            return u32(lv & rv), true
        case .Or:
            return u32(lv | rv), true
        case .Xor:
            return u32(lv ~ rv), true
        case .Shift_Left:
            return u32(lv << (rv & 31)), true
        case .Shift_Right:
            return u32(lv >> (rv & 31)), true
        }
    case f32:
        rf, ok := hlsl_scalar_value_as_f64(right)
        if !ok {return f32(0), false}
        fv := f32(rf)
        #partial switch op {
        case .Add:
            return f32(lv + fv), true
        case .Subtract:
            return f32(lv - fv), true
        case .Multiply:
            return f32(lv * fv), true
        case .Divide:
            return f32(lv / fv), true
        case .Modulo:
            if fv == 0 {return f32(0), false}
            return f32(lv - fv * f32(int(lv / fv))), true
        }
    case f16:
        rf, ok := hlsl_scalar_value_as_f64(right)
        if !ok {return f16(0), false}
        fv := f16(rf)
        #partial switch op {
        case .Add:
            return f16(lv + fv), true
        case .Subtract:
            return f16(lv - fv), true
        case .Multiply:
            return f16(lv * fv), true
        case .Divide:
            return f16(lv / fv), true
        case .Modulo:
            if fv == 0 {return f16(0), false}
            return f16(f32(lv) - f32(fv) * f32(int(f32(lv) / f32(fv)))), true
        }
    case f64:
        rf, ok := hlsl_scalar_value_as_f64(right)
        if !ok {return f64(0), false}
        #partial switch op {
        case .Add:
            return lv + rf, true
        case .Subtract:
            return lv - rf, true
        case .Multiply:
            return lv * rf, true
        case .Divide:
            return lv / rf, true
        case .Modulo:
            if rf == 0.0 {return f64(0), false}
            return lv - rf * f64(i64(lv / rf)), true
        }
    case i64:
        rv, ok := hlsl_scalar_value_as_i64(right)
        if !ok {return i64(0), false}
        #partial switch op {
        case .Add:
            return i64(lv + rv), true
        case .Subtract:
            return i64(lv - rv), true
        case .Multiply:
            return i64(lv * rv), true
        case .Divide:
            if rv == 0 {return i64(0), false}
            return i64(lv / rv), true
        case .Modulo:
            if rv == 0 {return i64(0), false}
            return i64(lv % rv), true
        case .And:
            return i64(lv & rv), true
        case .Or:
            return i64(lv | rv), true
        case .Xor:
            return i64(lv ~ rv), true
        case .Shift_Left:
            return i64(u64(lv) << u64(rv & 63)), true
        case .Shift_Right:
            return i64(lv >> u64(rv & 63)), true
        }
    case u64:
        rv, ok := hlsl_scalar_value_as_u64(right)
        if !ok {return u64(0), false}
        #partial switch op {
        case .Add:
            return u64(lv + rv), true
        case .Subtract:
            return u64(lv - rv), true
        case .Multiply:
            return u64(lv * rv), true
        case .Divide:
            if rv == 0 {return u64(0), false}
            return u64(lv / rv), true
        case .Modulo:
            if rv == 0 {return u64(0), false}
            return u64(lv % rv), true
        case .And:
            return u64(lv & rv), true
        case .Or:
            return u64(lv | rv), true
        case .Xor:
            return u64(lv ~ rv), true
        case .Shift_Left:
            return u64(lv << (rv & 63)), true
        case .Shift_Right:
            return u64(lv >> (rv & 63)), true
        }
    case bool:
        rb, ok := right.(bool)
        if !ok {return false, false}
        #partial switch op {
        case .And:
            return lv && rb, true
        case .Or:
            return lv || rb, true
        case .Xor:
            return lv != rb, true
        }
    }
    return i32(0), false
}

/*
Folds an expression tree to a scalar constant.

Inputs:

- `m`: module that owns the expressions.
- `handle`: expression handle to fold.
- `depth`: current recursion depth; folded overrides and conversions recurse, and the depth
  limit stops cycles.

Returns:

- The folded scalar and true, or (0, false) when the expression is not a scalar constant
  expression this backend can fold.

Note:

- Literals, zero values, constants, overrides, unary, binary, conversion, bitcast and select
  expressions are folded; everything else, including vector arithmetic, is refused.
*/
hlsl_eval_const_scalar_rec :: proc(
    m: ^Ir_Module,
    handle: Ir_Expr_Handle,
    depth: int,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Bounds are checked up front so a truncated expression list cannot be read.
    if depth > 64 || int(handle) >= len(m.expressions) {
        return i32(0), false
    }
    e := &m.expressions[int(handle)]
    t := ir_type_get(m, e.ty)
    #partial switch kind in e.kind {
    case Ir_Expr_Literal:
        return kind.value, true
    case Ir_Expr_Zero_Value:
        if s, is_scalar := t.inner.(Ir_Scalar_Type); is_scalar {
            return hlsl_scalar_zero_value(s.kind), true
        }
        return i32(0), false
    case Ir_Expr_Constant:
        if int(kind.constant) >= len(m.constants) {
            return i32(0), false
        }
        c := m.constants[int(kind.constant)]
        #partial switch v in c.value {
        case Ir_Const_Scalar:
            return v.value, true
        case Ir_Const_Zero:
            if s, is_scalar := ir_type_get(m, c.ty).inner.(Ir_Scalar_Type); is_scalar {
                return hlsl_scalar_zero_value(s.kind), true
            }
        }
        return i32(0), false
    case Ir_Expr_Override:
        if int(kind.handle) >= len(m.overrides) {
            return i32(0), false
        }
        o := m.overrides[int(kind.handle)]
        if c, has := o.init_const.?; has {
            #partial switch v in c {
            case Ir_Const_Scalar:
                return v.value, true
            case Ir_Const_Zero:
                if s, is_scalar := ir_type_get(m, o.ty).inner.(Ir_Scalar_Type); is_scalar {
                    return hlsl_scalar_zero_value(s.kind), true
                }
            }
            return i32(0), false
        }
        if expr, has := o.init_expr.?; has {
            return hlsl_eval_const_scalar_rec(m, expr, depth + 1)
        }
        if s, is_scalar := ir_type_get(m, o.ty).inner.(Ir_Scalar_Type); is_scalar {
            return hlsl_scalar_zero_value(s.kind), true
        }
        return i32(0), false
    case Ir_Expr_Unary:
        val, ok := hlsl_eval_const_scalar_rec(m, kind.operand, depth + 1)
        if !ok {
            return i32(0), false
        }
        #partial switch v in val {
        case bool:
            if kind.op == .Logical_Not {
                return !v, true
            }
        case i32:
            #partial switch kind.op {
            case .Negate:
                return i32(-v), true
            case .Bitwise_Not:
                return i32(~v), true
            }
        case u32:
            if kind.op == .Bitwise_Not {
                return u32(~v), true
            }
        case f32:
            if kind.op == .Negate {
                return f32(-v), true
            }
        case f64:
            if kind.op == .Negate {
                return -v, true
            }
        case f16:
            if kind.op == .Negate {
                return -v, true
            }
        case i64:
            #partial switch kind.op {
            case .Negate:
                return i64(-v), true
            case .Bitwise_Not:
                return i64(~v), true
            }
        case u64:
            if kind.op == .Bitwise_Not {
                return u64(~v), true
            }
        }
        return i32(0), false
    case Ir_Expr_Binary:
        left, lok := hlsl_eval_const_scalar_rec(m, kind.left, depth + 1)
        right, rok := hlsl_eval_const_scalar_rec(m, kind.right, depth + 1)
        if !lok || !rok {
            return i32(0), false
        }
        return hlsl_eval_const_scalar_binary(kind.op, left, right)
    // Conversion and bitcast fold only when the destination is a scalar.
    case Ir_Expr_As:
        operand, ok := hlsl_eval_const_scalar_rec(m, kind.expr, depth + 1)
        if !ok {
            return i32(0), false
        }
        shape, shape_ok := hlsl_get_type_shape(m, e.ty)
        if !shape_ok || shape.kind != .Scalar {
            return i32(0), false
        }
        return hlsl_convert_scalar_value(operand, shape.scalar)
    case Ir_Expr_Bitcast:
        operand, ok := hlsl_eval_const_scalar_rec(m, kind.expr, depth + 1)
        if !ok {
            return i32(0), false
        }
        shape, shape_ok := hlsl_get_type_shape(m, e.ty)
        if !shape_ok || shape.kind != .Scalar {
            return i32(0), false
        }
        #partial switch v in operand {
        case f32:
            #partial switch shape.scalar {
            case .I32:
                return transmute(i32)v, true
            case .U32:
                return transmute(u32)v, true
            }
        case i32:
            #partial switch shape.scalar {
            case .U32:
                return u32(v), true
            case .F32:
                return transmute(f32)v, true
            }
        case u32:
            #partial switch shape.scalar {
            case .I32:
                return i32(v), true
            case .F32:
                return transmute(f32)v, true
            }
        }
        return i32(0), false
    case Ir_Expr_Select:
        cond, cok := hlsl_eval_const_scalar_rec(m, kind.condition, depth + 1)
        if !cok {
            return i32(0), false
        }
        truth, is_bool := cond.(bool)
        if !is_bool {
            return i32(0), false
        }
        if truth {
            return hlsl_eval_const_scalar_rec(m, kind.accept, depth + 1)
        }
        return hlsl_eval_const_scalar_rec(m, kind.reject, depth + 1)
    }
    return i32(0), false
}

/*
Folds an expression to a scalar constant, starting at depth zero.

Inputs:

- `m`: module that owns the expression.
- `handle`: expression handle to fold.

Returns:

- The folded scalar and true, or (0, false) when the expression is not a scalar constant.

Note:

- This is the entry point used for array lengths, texture levels and restricted index bounds.
*/
hlsl_eval_const_scalar_expr :: proc(
    m: ^Ir_Module,
    handle: Ir_Expr_Handle,
) -> (Ir_Scalar_Value, bool) {
    // Start the recursive fold at depth zero.
    return hlsl_eval_const_scalar_rec(m, handle, 0)
}

/*
Evaluates an expression to a u32 constant.

Inputs:

- `m`: module that owns the expression.
- `handle`: expression handle to evaluate.

Returns:

- The value and true when the expression folds to a constant that fits u32.
*/
hlsl_eval_const_u32 :: proc(m: ^Ir_Module, handle: Ir_Expr_Handle) -> (u32, bool) {
    // Out-of-range and non-numeric values are both reported as "no constant".
    value, ok := hlsl_eval_const_scalar_expr(m, handle)
    if !ok {
        return 0, false
    }
    u, uok := hlsl_scalar_value_as_u64(value)
    if !uok || u > u64(max(u32)) {
        return 0, false
    }
    return u32(u), true
}

/*
Evaluates an expression to an i64 constant.

Inputs:

- `m`: module that owns the expression.
- `handle`: expression handle to evaluate.

Returns:

- The value and true when the expression folds to a scalar constant.
*/
hlsl_eval_const_i64 :: proc(m: ^Ir_Module, handle: Ir_Expr_Handle) -> (i64, bool) {
    // View the folded scalar as a signed 64-bit integer.
    value, ok := hlsl_eval_const_scalar_expr(m, handle)
    if !ok {
        return 0, false
    }
    return hlsl_scalar_value_as_i64(value)
}

/*
Resolves the element count of an array type.

Inputs:

- `m`: module that owns the type.
- `ty`: type handle; non-array handles are rejected.

Returns:

- The element count and true, or (0, false) for a runtime-sized array or an override-sized array
  whose value is not known.

Note:

- Override array sizes are read from the override initializer, directly when it is stored as a
  constant and through `hlsl_eval_const_u32` otherwise.
*/
hlsl_array_count :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> (u32, bool) {
    // Only fixed-size and override-sized arrays have a count; a runtime-sized
    // array is rejected for the caller to report.
    if int(ty) >= len(m.types) {
        return 0, false
    }
    arr, is_arr := ir_type_get(m, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return 0, false
    }
    #partial switch size in arr.size {
    case Ir_Array_Const:
        return size.count, true
    case Ir_Array_Override:
        if int(size.handle) >= len(m.overrides) {
            return 0, false
        }
        o := m.overrides[int(size.handle)]
        if c, has := o.init_const.?; has {
            if scalar, is_scalar := c.(Ir_Const_Scalar); is_scalar {
                u, ok := hlsl_scalar_value_as_u64(scalar.value)
                if ok && u <= u64(max(u32)) {
                    return u32(u), true
                }
            }
            if _, is_zero := c.(Ir_Const_Zero); is_zero {
                return 0, true
            }
        }
        if expr, has := o.init_expr.?; has {
            if v, ok := hlsl_eval_const_u32(m, expr); ok {
                return v, true
            }
        }
        return 0, false
    case Ir_Array_Dynamic:
        return 0, false
    }
    return 0, false
}

/*
Writes one constant component as a scalar of a given kind.

Inputs:

- `sb`: output builder.
- `kind`: destination scalar kind.
- `value`: the component to write. A composite contributes its first component so that splat
  constants keep working; an empty composite falls back to zero.
*/
hlsl_write_const_scalar_for_kind :: proc(
    sb: ^strings.Builder,
    kind: Ir_Scalar_Kind,
    value: Ir_Const_Value,
) {
    // A composite contributes its first component so splat constants work.
    #partial switch v in value {
    case Ir_Const_Scalar:
        hlsl_write_scalar_literal(sb, kind, v.value)
    case Ir_Const_Zero:
        hlsl_write_zero_scalar(sb, kind)
    case Ir_Const_Composite:
        if len(v.components) > 0 {
            hlsl_write_const_scalar_for_kind(sb, kind, v.components[0])
        } else {
            hlsl_write_zero_scalar(sb, kind)
        }
    }
}

/*
Writes a vector constant that repeats one scalar in every component.

Inputs:

- `sb`: output builder.
- `kind`: element scalar kind.
- `size`: number of components.
- `value`: the value repeated in each component.

Note:

- Nothing is written when the vector type name cannot be spelled for the element kind.
*/
hlsl_write_const_splat_vector :: proc(
    sb: ^strings.Builder,
    kind: Ir_Scalar_Kind,
    size: u8,
    value: Ir_Scalar_Value,
) {
    // Every component repeats the same literal, typed by the element kind.
    if !hlsl_write_vector_type_name(sb, kind, size) {
        return
    }
    strings.write_byte(sb, '(')
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        hlsl_write_scalar_literal(sb, kind, value)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a vector constant from its per-component values.

Inputs:

- `e`: HLSL emitter; unused by this writer, which needs no diagnostics.
- `sb`: output builder.
- `kind`: element scalar kind.
- `size`: number of components.
- `components`: per-lane constants; lanes past the stored components fall back to zero.
*/
hlsl_write_const_composite_vector :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    kind: Ir_Scalar_Kind,
    size: u8,
    components: []Ir_Const_Value,
) {
    // Lanes without a stored component fall back to the zero of the element kind.
    if !hlsl_write_vector_type_name(sb, kind, size) {
        return
    }
    strings.write_byte(sb, '(')
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        if i < len(components) {
            hlsl_write_const_scalar_for_kind(sb, kind, components[i])
        } else {
            hlsl_write_zero_scalar(sb, kind)
        }
    }
    strings.write_byte(sb, ')')
}

/*
Writes a zero initializer for a type HLSL can express as a literal.

Inputs:

- `e`: HLSL emitter, used to resolve array lengths.
- `sb`: output builder.
- `ty`: the type to zero.

Returns:

- true when an initializer was written; false for a type without a literal form (a runtime-sized
  array) or with an unresolvable element count.

Note:

- Scalars, vectors and matrices use their literal forms; arrays and structs recurse into an `{
  ... }` initializer list.
*/
hlsl_write_zero_initializer :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
) -> bool {
    // Scalars, vectors and matrices have literal forms; arrays and structs
    // recurse into an initializer list.
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        hlsl_write_zero_scalar(sb, inner.kind)
        return true
    case Ir_Vector_Type:
        hlsl_write_zero_vector(sb, inner.scalar, inner.size)
        return true
    case Ir_Matrix_Type:
        hlsl_write_zero_matrix(sb, inner.columns, inner.rows, inner.scalar)
        return true
    case Ir_Array_Type:
        count, ok := hlsl_array_count(e.m, ty)
        if !ok || count == 0 {
            return false
        }
        strings.write_string(sb, "{ ")
        for i in 0 ..< int(count) {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if !hlsl_write_zero_initializer(e, sb, inner.base) {
                return false
            }
        }
        strings.write_string(sb, " }")
        return true
    case Ir_Struct_Type:
        strings.write_string(sb, "{ ")
        for member, i in inner.members {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if !hlsl_write_zero_initializer(e, sb, member.ty) {
                return false
            }
        }
        strings.write_string(sb, " }")
        return true
    }
    return false
}

/*
Writes a matrix constant as an HLSL constructor.

Inputs:

- `e`: HLSL emitter.
- `sb`: output builder.
- `inner`: the matrix type being written.
- `components`: either one value per element in WGSL column-major order, one value per column,
  or a single splat value.

Returns:

- true on success; false when a component type cannot be named in HLSL.

Note:

- HLSL matrices are row-major, so each WGSL column becomes one HLSL row vector: the constructed
  matrix is the transpose of the WGSL one.
*/
hlsl_write_const_matrix :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    inner: Ir_Matrix_Type,
    components: []Ir_Const_Value,
) -> bool {
    columns := int(inner.columns)
    rows := int(inner.rows)
    if !hlsl_write_matrix_type_name(sb, inner.columns, inner.rows, inner.scalar) {
        return false
    }
    strings.write_byte(sb, '(')
    if len(components) == columns * rows {
        // Flattened scalar components in WGSL column-major order. Each WGSL
        // column becomes one HLSL row vector of the transposed matrix.
        for c in 0 ..< columns {
            if c > 0 {
                strings.write_string(sb, ", ")
            }
            if !hlsl_write_vector_type_name(sb, inner.scalar, inner.rows) {
                return false
            }
            strings.write_byte(sb, '(')
            for r in 0 ..< rows {
                if r > 0 {
                    strings.write_string(sb, ", ")
                }
                hlsl_write_const_scalar_for_kind(sb, inner.scalar, components[c * rows + r])
            }
            strings.write_byte(sb, ')')
        }
    } else if len(components) == columns {
        for c in 0 ..< columns {
            if c > 0 {
                strings.write_string(sb, ", ")
            }
            comp := components[c]
            if !hlsl_write_vector_type_name(sb, inner.scalar, inner.rows) {
                return false
            }
            strings.write_byte(sb, '(')
            #partial switch cv in comp {
            case Ir_Const_Composite:
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    if r < len(cv.components) {
                        hlsl_write_const_scalar_for_kind(sb, inner.scalar, cv.components[r])
                    } else {
                        hlsl_write_zero_scalar(sb, inner.scalar)
                    }
                }
            case Ir_Const_Zero:
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    hlsl_write_zero_scalar(sb, inner.scalar)
                }
            case Ir_Const_Scalar:
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    hlsl_write_const_scalar_for_kind(sb, inner.scalar, comp)
                }
            }
            strings.write_byte(sb, ')')
        }
    } else {
        // Whole-matrix scalar splat.
        for c in 0 ..< columns {
            if c > 0 {
                strings.write_string(sb, ", ")
            }
            if !hlsl_write_vector_type_name(sb, inner.scalar, inner.rows) {
                return false
            }
            strings.write_byte(sb, '(')
            for r in 0 ..< rows {
                if r > 0 {
                    strings.write_string(sb, ", ")
                }
                if len(components) > 0 {
                    hlsl_write_const_scalar_for_kind(sb, inner.scalar, components[0])
                } else {
                    hlsl_write_zero_scalar(sb, inner.scalar)
                }
            }
            strings.write_byte(sb, ')')
        }
    }
    strings.write_byte(sb, ')')
    return true
}

/*
Writes a lowered constant value as an HLSL expression of a given type.

Inputs:

- `e`: HLSL emitter.
- `sb`: output builder.
- `ty`: type of the constant at its use site.
- `value`: the constant value to emit.

Returns:

- true when the value was written; false after reporting a diagnostic.

Note:

- Zero constants are written structurally through `hlsl_write_zero_initializer`, and non-finite
  values are rejected because HLSL cannot spell them as literals.
*/
hlsl_write_const_value :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
    value: Ir_Const_Value,
) -> bool {
    // HLSL has no literal spelling for NaN or infinity, so refuse the whole
    // constant instead of emitting a wrong value.
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    if hlsl_const_value_has_non_finite(value) {
        hlsl_emit_unsupported(
            e,
            t.span,
            "HLSL cannot represent non-finite constants (NaN or infinity)",
        )
        return false
    }
    #partial switch v in value {
    case Ir_Const_Zero:
        return hlsl_write_zero_initializer(e, sb, ty)
    case Ir_Const_Scalar:
        shape, shape_ok := hlsl_get_type_shape(e.m, ty)
        if !shape_ok {
            hlsl_emit_error(e, t.span, "constant scalar has an unsupported type")
            return false
        }
        if shape.kind == .Scalar {
            hlsl_write_scalar_literal(sb, shape.scalar, v.value)
            return true
        }
        if shape.kind == .Vector {
            hlsl_write_const_splat_vector(sb, shape.scalar, shape.size, v.value)
            return true
        }
        if shape.kind == .Matrix {
            if !hlsl_write_matrix_type_name(sb, shape.columns, shape.rows, shape.scalar) {
                return false
            }
            strings.write_byte(sb, '(')
            for c in 0 ..< int(shape.columns) {
                if c > 0 {
                    strings.write_string(sb, ", ")
                }
                if !hlsl_write_vector_type_name(sb, shape.scalar, shape.rows) {
                    return false
                }
                strings.write_byte(sb, '(')
                for r in 0 ..< int(shape.rows) {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    hlsl_write_scalar_literal(sb, shape.scalar, v.value)
                }
                strings.write_byte(sb, ')')
            }
            strings.write_byte(sb, ')')
            return true
        }
        hlsl_emit_error(e, t.span, "constant scalar has an unsupported type")
        return false
    case Ir_Const_Composite:
        #partial switch inner in t.inner {
        case Ir_Vector_Type:
            hlsl_write_const_composite_vector(e, sb, inner.scalar, inner.size, v.components)
            return true
        case Ir_Matrix_Type:
            if !hlsl_scalar_kind_supported_hlsl(inner.scalar) {
                hlsl_emit_error(e, t.span, "HLSL does not support this matrix constant type")
                return false
            }
            return hlsl_write_const_matrix(e, sb, inner, v.components)
        case Ir_Array_Type:
            count, ok := hlsl_array_count(e.m, ty)
            if !ok {
                hlsl_emit_unsupported(e, t.span, "HLSL does not support runtime-sized arrays")
                return false
            }
            strings.write_string(sb, "{ ")
            for i in 0 ..< int(count) {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if i < len(v.components) {
                    if !hlsl_write_const_value(e, sb, inner.base, v.components[i]) {
                        return false
                    }
                } else if !hlsl_write_zero_initializer(e, sb, inner.base) {
                    return false
                }
            }
            strings.write_string(sb, " }")
            return true
        case Ir_Struct_Type:
            strings.write_string(sb, "{ ")
            for member, i in inner.members {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if i < len(v.components) {
                    if !hlsl_write_const_value(e, sb, member.ty, v.components[i]) {
                        return false
                    }
                } else if !hlsl_write_zero_initializer(e, sb, member.ty) {
                    return false
                }
            }
            strings.write_string(sb, " }")
            return true
        }
    }
    hlsl_emit_error(e, t.span, "unsupported constant value in HLSL backend")
    return false
}
