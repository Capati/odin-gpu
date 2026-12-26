package shader

// Core
import "core:fmt"
import "core:math"
import "core:strings"

/*
Constant values for the GLSL ES 3.00 backend.

Two jobs live here:

 1. Constant folding of scalar IR expressions (`glsl_eval_const_scalar_expr` and
    friends), used wherever GLSL needs a compile-time constant: array sizes,
    `switch` case labels and constant initializers.
 2. Writing `Ir_Const_Value` aggregates as GLSL literals/constructors
    (`glsl_write_const_value`), including the splat/composite vector and matrix
    forms that GLSL requires instead of a single scalar initializer.

Non-finite floats cannot be spelled in GLSL ES 3.00 without `uintBitsToFloat`,
so aggregate constants containing NaN/infinity are rejected with a diagnostic;
scalars are written through `glsl_write_f32_literal`, which falls back to
`uintBitsToFloat` bit patterns.
*/

/*
Returns the zero value of a scalar kind as an `Ir_Scalar_Value` variant.

Inputs:

- `kind`: scalar kind.

Returns:

- `false`, `0`, `0u`, `0.0` variant for the requested kind; the fallback is
  `i32(0)` for out-of-range kinds.
*/
glsl_scalar_zero_value :: proc(kind: Ir_Scalar_Kind) -> Ir_Scalar_Value {
    // Zero literal per scalar kind.
    switch kind {
    case .Bool:
        return false
    case .I32:
        return i32(0)
    case .U32:
        return u32(0)
    // Floats narrow to the destination precision.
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
Views any scalar value as an `f64` for constant folding.

Inputs:

- `value`: scalar variant.

Returns:

- The numeric value (`bool` maps to 1/0) and whether the variant was
  recognised.
*/
glsl_scalar_value_as_f64 :: proc(value: Ir_Scalar_Value) -> (f64, bool) {
    // Bool maps to 1/0 so comparisons and arithmetic fold uniformly.
    #partial switch v in value {
    case bool:
        return v ? 1.0 : 0.0, true
    // Integers promote exactly: u32 fits in an f64 mantissa.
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
Views any scalar value as an `i64` for constant folding.

Inputs:

- `value`: scalar variant.

Returns:

- The truncated value and whether the variant was recognised.
*/
glsl_scalar_value_as_i64 :: proc(value: Ir_Scalar_Value) -> (i64, bool) {
    #partial switch v in value {
    case bool:
        return v ? 1 : 0, true
    // Signed values keep their low 32 bits when viewed as unsigned.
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
Views any scalar value as a `u64` for constant folding.

Inputs:

- `value`: scalar variant.

Returns:

- The value and whether the variant was recognised. A negative `i32` keeps its
  bit pattern (as a 32-bit value zero-extended), matching the `u32`
  reinterpretation the emitter relies on.
*/
glsl_scalar_value_as_u64 :: proc(value: Ir_Scalar_Value) -> (u64, bool) {
    // Bit-preserving views: `i32` is zero-extended through `u32`.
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
Converts a scalar constant to another scalar kind (`as` casts).

Inputs:

- `value`: source scalar.
- `kind`: destination scalar kind.

Returns:

- The converted value and whether the conversion was possible.

Note:

- Integer narrowing keeps the low bits, matching WGSL `as` semantics; float to
  bool compares against zero.
*/
glsl_convert_scalar_value :: proc(
    value: Ir_Scalar_Value,
    kind: Ir_Scalar_Kind,
) -> (
    result: Ir_Scalar_Value,
    ok: bool,
) {
    switch kind {
    case .Bool:
        if v, is_bool := value.(bool); is_bool {
            return v, true
        }
        if f, fok := glsl_scalar_value_as_f64(value); fok {
            return f != 0.0, true
        }
        return false, false
    case .I32:
        // Every numeric and bool source folds through the integer view.
        if i, iok := glsl_scalar_value_as_i64(value); iok {
            return i32(i), true
        }
        return i32(0), false
    case .U32:
        if u, uok := glsl_scalar_value_as_u64(value); uok {
            return u32(u), true
        }
        return u32(0), false
    case .F32:
        if f, fok := glsl_scalar_value_as_f64(value); fok {
            return f32(f), true
        }
        return f32(0), false
    case .F16:
        if f, fok := glsl_scalar_value_as_f64(value); fok {
            return f16(f), true
        }
        return f16(0), false
    case .I64:
        if i, iok := glsl_scalar_value_as_i64(value); iok {
            return i, true
        }
        return i64(0), false
    case .U64:
        if u, uok := glsl_scalar_value_as_u64(value); uok {
            return u, true
        }
        return u64(0), false
    case .F64:
        if f, fok := glsl_scalar_value_as_f64(value); fok {
            return f, true
        }
        return f64(0), false
    }
    return i32(0), false
}

/*
Reports whether an `f32` is neither NaN nor infinity.

Inputs:

- `value`: value to test.

Returns:

- True when the exponent field is not all ones.
*/
glsl_float_f32_is_finite :: proc(value: f32) -> bool {
    // NaN/infinity have an all-ones exponent field.
    bits := transmute(u32)value
    return bits & 0x7F80_0000 != 0x7F80_0000
}

/*
Reports whether an `f64` is neither NaN nor infinity.

Inputs:

- `value`: value to test.

Returns:

- True when the exponent field is not all ones.
*/
glsl_float_f64_is_finite :: proc(value: f64) -> bool {
    // Same test with the wider exponent field.
    bits := transmute(u64)value
    return bits & 0x7FF0_0000_0000_0000 != 0x7FF0_0000_0000_0000
}

/*
Reports whether a scalar constant is finite.

Inputs:

- `value`: scalar variant.

Returns:

- False for NaN/infinite floats; integers and bools are always finite.
*/
glsl_scalar_value_is_finite :: proc(value: Ir_Scalar_Value) -> bool {
    #partial switch v in value {
    case f32:
        return glsl_float_f32_is_finite(v)
    case f16:
        return glsl_float_f32_is_finite(f32(v))
    case f64:
        return glsl_float_f64_is_finite(v)
    }
    // Anything but NaN/infinity is finite.
    return true
}

/*
Reports whether a constant value contains a NaN or infinite component.

Inputs:

- `value`: constant value (scalar, composite or zero).

Returns:

- True when any scalar leaf is non-finite; `Ir_Const_Zero` is always finite.

Note:

- Used by `glsl_write_const_value` because GLSL ES 3.00 has no literal for
  NaN/infinity that works across drivers.
*/
glsl_const_value_has_non_finite :: proc(value: Ir_Const_Value) -> bool {
    #partial switch v in value {
    case Ir_Const_Scalar:
        return !glsl_scalar_value_is_finite(v.value)
    // A composite is non-finite when any component is.
    case Ir_Const_Composite:
        for component in v.components {
            if glsl_const_value_has_non_finite(component) {
                return true
            }
        }
    case Ir_Const_Zero:
    }
    return false
}

/*
Writes an `f32` constant as a valid GLSL ES 3.00 float literal.

Inputs:

- `sb`: destination builder.
- `value`: float to spell.

Note:

- Finite values are printed with 9 significant digits and always get a decimal
  point or exponent so they parse as floats. NaN and infinities fall back to
  `uintBitsToFloat` with the exact bit pattern.
*/
glsl_write_f32_literal :: proc(sb: ^strings.Builder, value: f32) {
    bits := transmute(u32)value
    // NaN/infinity: rebuild the exact bit pattern in GLSL.
    if bits & 0x7F80_0000 == 0x7F80_0000 {
        if bits & 0x007F_FFFF != 0 {
            fmt.sbprintf(sb, "uintBitsToFloat(0x%08xu)", bits)
        } else if bits & 0x8000_0000 != 0 {
            strings.write_string(sb, "uintBitsToFloat(0xff800000u)")
        } else {
            strings.write_string(sb, "uintBitsToFloat(0x7f800000u)")
        }
        return
    }
    // Finite: print with enough digits to round-trip an f32.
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
    // GLSL needs a float literal, so force a decimal point.
    if !has_decimal {
        strings.write_string(sb, ".0")
    }
}

/*
Writes a scalar constant as a GLSL literal of the given kind.

Inputs:

- `sb`: destination builder.
- `kind`: target scalar kind.
- `value`: scalar variant (converted to `kind` as needed).

Note:

- `min(i32)` is spelled `(-2147483647 - 1)` because GLSL rejects the
  out-of-range literal, and `u32` values carry the `u` suffix.
*/
glsl_write_scalar_literal :: proc(
    sb: ^strings.Builder,
    kind: Ir_Scalar_Kind,
    value: Ir_Scalar_Value,
) {
    switch kind {
    case .Bool:
        truth := false
        if v, ok := value.(bool); ok {
            truth = v
        } else if i, iok := glsl_scalar_value_as_i64(value); iok {
            truth = i != 0
        }
        // Bool literal; non-bool sources compare against zero.
        strings.write_string(sb, truth ? "true" : "false")
    case .I32:
        i, _ := glsl_scalar_value_as_i64(value)
        iv := i32(i)
        // `-2147483648` is not a valid GLSL int literal.
        if iv == min(i32) {
            strings.write_string(sb, "(-2147483647 - 1)")
        } else {
            fmt.sbprintf(sb, "%d", iv)
        }
    case .U32:
        u, _ := glsl_scalar_value_as_u64(value)
        // Unsigned literals carry the `u` suffix.
        fmt.sbprintf(sb, "%du", u32(u))
    case .F32:
        f, _ := glsl_scalar_value_as_f64(value)
        glsl_write_f32_literal(sb, f32(f))
    case .F16:
        f, _ := glsl_scalar_value_as_f64(value)
        glsl_write_f32_literal(sb, f32(f))
    case .I64:
        i, _ := glsl_scalar_value_as_i64(value)
        fmt.sbprintf(sb, "%d", i)
    case .U64:
        u, _ := glsl_scalar_value_as_u64(value)
        fmt.sbprintf(sb, "%du", u)
    case .F64:
        f, _ := glsl_scalar_value_as_f64(value)
        glsl_write_f32_literal(sb, f32(f))
    }
}

/*
Folds a binary operator over two scalar constants.

Inputs:

- `op`: IR binary operator; `left`/`right` - operand values.

Returns:

- The folded result and whether folding succeeded.

Note:

- Logical and comparison operators are handled first (bools and f64
  comparisons); integer arithmetic keeps the operand width, shifts mask the
  count to 5 bits like WGSL, and division/modulo by zero fails.
*/
glsl_eval_const_scalar_binary :: proc(
    op: Ir_Binary_Op,
    left, right: Ir_Scalar_Value,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    #partial switch op {
    case .Logical_And, .Logical_Or:
        lb, lok := left.(bool)
        rb, rok := right.(bool)
        if !lok || !rok {
            return false, false
        }
        return op == .Logical_And ? (lb && rb) : (lb || rb), true
    case .Equal, .Not_Equal, .Less, .Less_Equal, .Greater, .Greater_Equal:
        if lf, lok := glsl_scalar_value_as_f64(left); lok {
            if rf, rok := glsl_scalar_value_as_f64(right); rok {
                // Both operands view as `f64`, so one switch covers every kind.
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
        rf, ok := glsl_scalar_value_as_f64(right)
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
        // Floats use truncated remainder, like WGSL `%`. `math.trunc_f32` keeps
        // the quotient in range, where an `int` round trip would overflow.
        case .Modulo:
            return lv - fv * math.trunc_f32(lv / fv), true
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
Recursively folds a scalar constant expression from the IR.

Inputs:

- `m`: module.
- `handle`: expression handle.
- `depth`: recursion guard.

Returns:

- The folded scalar value and whether the expression is a scalar constant.

Note:

- Handles literals, `zero()`, module constants, overrides (with their
  initializers), unary/binary operators, `as` conversions, bitcasts and
  `select`. Anything else returns false and makes the caller fall back to
  runtime emission or a diagnostic.
*/
glsl_eval_const_scalar_rec :: proc(
    m: ^Ir_Module,
    handle: Ir_Expr_Handle,
    depth: int,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Bound the recursion and reject invalid handles.
    if depth > 64 || int(handle) >= len(m.expressions) {
        return i32(0), false
    }
    e := &m.expressions[int(handle)]
    t := ir_type_get(m, e.ty)
    #partial switch kind in e.kind {
    case Ir_Expr_Literal:
        return kind.value, true
    // `zero()` folds to the scalar zero of its type.
    case Ir_Expr_Zero_Value:
        if s, is_scalar := t.inner.(Ir_Scalar_Type); is_scalar {
            return glsl_scalar_zero_value(s.kind), true
        }
        return i32(0), false
    // Module constants expose their value directly.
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
                return glsl_scalar_zero_value(s.kind), true
            }
        }
        return i32(0), false
    // Overrides fold to their initializer, or to zero without one.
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
                    return glsl_scalar_zero_value(s.kind), true
                }
            }
            return i32(0), false
        }
        if expr, has := o.init_expr.?; has {
            return glsl_eval_const_scalar_rec(m, expr, depth + 1)
        }
        if s, is_scalar := ir_type_get(m, o.ty).inner.(Ir_Scalar_Type); is_scalar {
            return glsl_scalar_zero_value(s.kind), true
        }
        return i32(0), false
    // Unary ops apply to the folded operand.
    case Ir_Expr_Unary:
        val, ok := glsl_eval_const_scalar_rec(m, kind.operand, depth + 1)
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
        }
        return i32(0), false
    // Both operands must fold for the binary op to fold.
    case Ir_Expr_Binary:
        left, lok := glsl_eval_const_scalar_rec(m, kind.left, depth + 1)
        right, rok := glsl_eval_const_scalar_rec(m, kind.right, depth + 1)
        if !lok || !rok {
            return i32(0), false
        }
        return glsl_eval_const_scalar_binary(kind.op, left, right)
    // `as` conversions fold through the scalar converter.
    case Ir_Expr_As:
        operand, ok := glsl_eval_const_scalar_rec(m, kind.expr, depth + 1)
        if !ok {
            return i32(0), false
        }
        shape, shape_ok := glsl_get_type_shape(m, e.ty)
        if !shape_ok || shape.kind != .Scalar {
            return i32(0), false
        }
        return glsl_convert_scalar_value(operand, shape.scalar)
    // Bitcasts reinterpret the same 32 bits.
    case Ir_Expr_Bitcast:
        operand, ok := glsl_eval_const_scalar_rec(m, kind.expr, depth + 1)
        if !ok {
            return i32(0), false
        }
        shape, shape_ok := glsl_get_type_shape(m, e.ty)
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
    // `select(false, true)` needs a constant bool condition.
    case Ir_Expr_Select:
        cond, cok := glsl_eval_const_scalar_rec(m, kind.condition, depth + 1)
        if !cok {
            return i32(0), false
        }
        truth, is_bool := cond.(bool)
        if !is_bool {
            return i32(0), false
        }
        if truth {
            return glsl_eval_const_scalar_rec(m, kind.accept, depth + 1)
        }
        return glsl_eval_const_scalar_rec(m, kind.reject, depth + 1)
    }
    return i32(0), false
}

/*
Folds a scalar constant expression, starting at recursion depth 0.

Inputs:

- `m`: module.
- `handle`: expression handle.

Returns:

- The folded scalar value and whether folding succeeded.
*/
glsl_eval_const_scalar_expr :: proc(
    m: ^Ir_Module,
    handle: Ir_Expr_Handle,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Folding starts at depth 0; the recursion guard lives in the recursive twin.
    return glsl_eval_const_scalar_rec(m, handle, 0)
}

/*
Folds an expression that must be a `u32`-sized constant.

Inputs:

- `m`: module.
- `handle`: expression handle.

Returns:

- The value and whether it folded into the `u32` range.

Note:

- Used for array lengths and other places GLSL requires an integer constant.
*/
glsl_eval_const_u32 :: proc(m: ^Ir_Module, handle: Ir_Expr_Handle) -> (u32, bool) {
    value, ok := glsl_eval_const_scalar_expr(m, handle)
    if !ok {
        return 0, false
    }
    // Range check so callers see a failure instead of a wrapped count.
    u, uok := glsl_scalar_value_as_u64(value)
    if !uok || u > u64(max(u32)) {
        return 0, false
    }
    return u32(u), true
}

/*
Folds an expression that must be an integer constant.

Inputs:

- `m`: module.
- `handle`: expression handle.

Returns:

- The value as `i64` and whether folding succeeded.
*/
glsl_eval_const_i64 :: proc(m: ^Ir_Module, handle: Ir_Expr_Handle) -> (i64, bool) {
    // Only a folded scalar can be viewed as an integer, so folding comes first.
    value, ok := glsl_eval_const_scalar_expr(m, handle)
    if !ok {
        return 0, false
    }
    return glsl_scalar_value_as_i64(value)
}

/*
Resolves the element count of a fixed-size array type.

Inputs:

- `m`: module.
- `ty`: type handle.

Returns:

- The element count and whether it is a known compile-time constant.

Note:

- Override-sized arrays fold their initializer (constant or expression);
  dynamic arrays and unresolvable overrides return false, which callers report
  as "runtime-sized arrays are unsupported".
*/
glsl_array_count :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> (u32, bool) {
    if int(ty) >= len(m.types) {
        return 0, false
    }
    // Only array types carry an element count.
    arr, is_arr := ir_type_get(m, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return 0, false
    }
    #partial switch size in arr.size {
    case Ir_Array_Const:
        return size.count, true
    // Override-sized arrays fold the override initializer.
    case Ir_Array_Override:
        if int(size.handle) >= len(m.overrides) {
            return 0, false
        }
        o := m.overrides[int(size.handle)]
        if c, has := o.init_const.?; has {
            if scalar, is_scalar := c.(Ir_Const_Scalar); is_scalar {
                u, ok := glsl_scalar_value_as_u64(scalar.value)
                if ok && u <= u64(max(u32)) {
                    return u32(u), true
                }
            }
            if _, is_zero := c.(Ir_Const_Zero); is_zero {
                return 0, true
            }
        }
        if expr, has := o.init_expr.?; has {
            if v, ok := glsl_eval_const_u32(m, expr); ok {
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
Writes the scalar leaf of a constant value with an explicit scalar kind.

Inputs:

- `sb`: destination builder.
- `kind`: scalar kind to spell.
- `value`: constant value.

Note:

- A composite contributes its first component and an empty composite falls
  back to the kind's zero literal, so a malformed constant still yields a
  syntactically valid GLSL expression.
*/
glsl_write_const_scalar_for_kind :: proc(
    sb: ^strings.Builder,
    kind: Ir_Scalar_Kind,
    value: Ir_Const_Value,
) {
    #partial switch v in value {
    case Ir_Const_Scalar:
        glsl_write_scalar_literal(sb, kind, v.value)
    case Ir_Const_Zero:
        // A zero constant still has to be spelled with the right literal.
        glsl_write_zero_scalar(sb, kind)
    case Ir_Const_Composite:
        if len(v.components) > 0 {
            glsl_write_const_scalar_for_kind(sb, kind, v.components[0])
        } else {
            glsl_write_zero_scalar(sb, kind)
        }
    }
}

/*
Writes a vector constant constructed by splatting one scalar.

Inputs:

- `sb`: destination builder.
- `kind`: component scalar kind.
- `size`: component count.
- `value`: scalar to splat.

Note:

- GLSL has no scalar-to-vector initializer, so this emits `vecN(v, v, ...)`.
*/
glsl_write_const_splat_vector :: proc(
    sb: ^strings.Builder,
    kind: Ir_Scalar_Kind,
    size: u8,
    value: Ir_Scalar_Value,
) {
    // Vector prefix per component kind, then one literal per component.
    switch kind {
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
    fmt.sbprintf(sb, "%d(", size)
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        glsl_write_scalar_literal(sb, kind, value)
    }
    strings.write_byte(sb, ')')
}

/*
Writes a vector constant from a per-component composite value.

Inputs:

- `e`: emitter (kept for symmetry with the other writers)
- `sb`: destination builder.
- `kind`: component scalar kind.
- `size`: component count.
- `components`: per-component constants.

Note:

- Missing components are filled with zero so the constructor always has
  exactly `size` arguments.
*/
glsl_write_const_composite_vector :: proc(
    e: ^Glsl_Emitter,
    sb: ^strings.Builder,
    kind: Ir_Scalar_Kind,
    size: u8,
    components: []Ir_Const_Value,
) {
    // Vector prefix per component kind, then one literal per component.
    switch kind {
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
    fmt.sbprintf(sb, "%d(", size)
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        if i < len(components) {
            glsl_write_const_scalar_for_kind(sb, kind, components[i])
        } else {
            glsl_write_zero_scalar(sb, kind)
        }
    }
    strings.write_byte(sb, ')')
}

/*
Writes any constant value as a GLSL literal or constructor.

Inputs:

- `e`: emitter (diagnostics)
- `sb`: destination builder.
- `ty`: type of the constant.
- `value`: constant value.

Returns:

- True when the expression was written completely.

Note:

- Handles zero values, scalars (including scalar-to-vector splat), vector
  composites, matrix composites (flattened scalars, per-column vectors or
  all-zero fallback), array composites and struct composites; non-finite
  values and unsupported types produce a diagnostic.
*/
glsl_write_const_value :: proc(
    e: ^Glsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
    value: Ir_Const_Value,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir_type_get(e.m, ty)
    // Reject NaN/infinity before writing anything.
    if glsl_const_value_has_non_finite(value) {
        glsl_emit_unsupported(
            e,
            t.span,
            "GLSL ES 3.00 cannot represent non-finite constants (NaN or infinity)",
        )
        return false
    }
    #partial switch v in value {
    case Ir_Const_Zero:
        return glsl_write_zero_value(e, sb, ty)
    case Ir_Const_Scalar:
        shape, shape_ok := glsl_get_type_shape(e.m, ty)
        if !shape_ok {
            glsl_emit_error(e, t.span, "constant scalar has an unsupported type")
            return false
        }
        if shape.kind == .Scalar {
            glsl_write_scalar_literal(sb, shape.scalar, v.value)
            return true
        }
        // A scalar constant of vector type splats to all components.
        if shape.kind == .Vector {
            glsl_write_const_splat_vector(sb, shape.scalar, shape.size, v.value)
            return true
        }
        glsl_emit_error(e, t.span, "constant scalar has an unsupported type")
        return false
    case Ir_Const_Composite:
        #partial switch inner in t.inner {
        case Ir_Vector_Type:
            glsl_write_const_composite_vector(e, sb, inner.scalar, inner.size, v.components)
            return true
        // Matrices are written column by column.
        case Ir_Matrix_Type:
            if inner.scalar != .F32 {
                glsl_emit_error(
                    e,
                    t.span,
                    "GLSL ES 3.00 does not support this matrix constant type",
                )
                return false
            }
            fmt.sbprintf(sb, "mat%dx%d(", inner.columns, inner.rows)
            total_scalars := int(inner.columns) * int(inner.rows)
            // Flattened scalar list, per-column list, or all zeros.
            flattened := len(v.components) == total_scalars
            if flattened {
                for comp in v.components {
                    if _, is_scalar := comp.(Ir_Const_Scalar); is_scalar {
                        continue
                    }
                    if _, is_zero := comp.(Ir_Const_Zero); is_zero {
                        continue
                    }
                    flattened = false
                    break
                }
            }
            if flattened {
                for c in 0 ..< int(inner.columns) {
                    if c > 0 {
                        strings.write_string(sb, ", ")
                    }
                    fmt.sbprintf(sb, "vec%d(", inner.rows)
                    for r in 0 ..< int(inner.rows) {
                        if r > 0 {
                            strings.write_string(sb, ", ")
                        }
                        glsl_write_const_scalar_for_kind(
                            sb,
                            inner.scalar,
                            v.components[c * int(inner.rows) + r],
                        )
                    }
                    strings.write_byte(sb, ')')
                }
            // One component per column.
            } else if len(v.components) == int(inner.columns) {
                for c in 0 ..< int(inner.columns) {
                    if c > 0 {
                        strings.write_string(sb, ", ")
                    }
                    comp := v.components[c]
                    #partial switch cv in comp {
                    case Ir_Const_Composite:
                        fmt.sbprintf(sb, "vec%d(", inner.rows)
                        for r in 0 ..< int(inner.rows) {
                            if r > 0 {
                                strings.write_string(sb, ", ")
                            }
                            if r < len(cv.components) {
                                glsl_write_const_scalar_for_kind(sb, inner.scalar, cv.components[r])
                            } else {
                                glsl_write_zero_scalar(sb, inner.scalar)
                            }
                        }
                        strings.write_byte(sb, ')')
                    case Ir_Const_Zero:
                        fmt.sbprintf(sb, "vec%d(0.0)", inner.rows)
                    case Ir_Const_Scalar:
                        fmt.sbprintf(sb, "vec%d(", inner.rows)
                        for r in 0 ..< int(inner.rows) {
                            if r > 0 {
                                strings.write_string(sb, ", ")
                            }
                            glsl_write_const_scalar_for_kind(sb, inner.scalar, comp)
                        }
                        strings.write_byte(sb, ')')
                    }
                }
            } else {
                for c in 0 ..< int(inner.columns) {
                    if c > 0 {
                        strings.write_string(sb, ", ")
                    }
                    fmt.sbprintf(sb, "vec%d(0.0)", inner.rows)
                }
            }
            strings.write_byte(sb, ')')
            return true
        // Arrays use the `T[N](...)` constructor.
        case Ir_Array_Type:
            count, ok := glsl_array_count(e.m, ty)
            if !ok {
                glsl_emit_unsupported(
                    e,
                    t.span,
                    "GLSL ES 3.00 does not support runtime-sized arrays",
                )
                return false
            }
            if !glsl_write_value_type_name(e, sb, inner.base) {
                glsl_emit_error(e, t.span, "unsupported array constant element type")
                return false
            }
            fmt.sbprintf(sb, "[%d](", count)
            for i in 0 ..< int(count) {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if i < len(v.components) {
                    if !glsl_write_const_value(e, sb, inner.base, v.components[i]) {
                        return false
                    }
                } else if !glsl_write_zero_value(e, sb, inner.base) {
                    return false
                }
            }
            strings.write_byte(sb, ')')
            return true
        // Structs list every member in declaration order.
        case Ir_Struct_Type:
            if !glsl_write_value_type_name(e, sb, ty) {
                glsl_emit_error(e, t.span, "unsupported struct constant type")
                return false
            }
            strings.write_byte(sb, '(')
            for member, i in inner.members {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if i < len(v.components) {
                    if !glsl_write_const_value(e, sb, member.ty, v.components[i]) {
                        return false
                    }
                } else if !glsl_write_zero_value(e, sb, member.ty) {
                    return false
                }
            }
            strings.write_byte(sb, ')')
            return true
        }
    }
    glsl_emit_error(e, t.span, "unsupported constant value in GLSL ES backend")
    return false
}
