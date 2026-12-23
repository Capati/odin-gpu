package hlslgen

import "core:fmt"
import "core:strings"

import ir "../../ir"

scalar_zero_value :: proc(kind: ir.Scalar_Kind) -> ir.Scalar_Value {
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

scalar_value_as_f64 :: proc(value: ir.Scalar_Value) -> (f64, bool) {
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

scalar_value_as_i64 :: proc(value: ir.Scalar_Value) -> (i64, bool) {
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

scalar_value_as_u64 :: proc(value: ir.Scalar_Value) -> (u64, bool) {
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

convert_scalar_value :: proc(
    value: ir.Scalar_Value,
    kind: ir.Scalar_Kind,
) -> (
    result: ir.Scalar_Value,
    ok: bool,
) {
    switch kind {
    case .Bool:
        if v, is_bool := value.(bool); is_bool {
            return v, true
        }
        if f, fok := scalar_value_as_f64(value); fok {
            return f != 0.0, true
        }
        return false, false
    case .I32:
        if i, iok := scalar_value_as_i64(value); iok {
            return i32(i), true
        }
        return i32(0), false
    case .U32:
        if u, uok := scalar_value_as_u64(value); uok {
            return u32(u), true
        }
        return u32(0), false
    case .F32:
        if f, fok := scalar_value_as_f64(value); fok {
            return f32(f), true
        }
        return f32(0), false
    case .F16:
        if f, fok := scalar_value_as_f64(value); fok {
            return f16(f), true
        }
        return f16(0), false
    case .I64:
        if i, iok := scalar_value_as_i64(value); iok {
            return i, true
        }
        return i64(0), false
    case .U64:
        if u, uok := scalar_value_as_u64(value); uok {
            return u, true
        }
        return u64(0), false
    case .F64:
        if f, fok := scalar_value_as_f64(value); fok {
            return f, true
        }
        return f64(0), false
    }
    return i32(0), false
}

float_f32_is_finite :: proc(value: f32) -> bool {
    bits := transmute(u32)value
    return bits & 0x7F80_0000 != 0x7F80_0000
}

float_f64_is_finite :: proc(value: f64) -> bool {
    bits := transmute(u64)value
    return bits & 0x7FF0_0000_0000_0000 != 0x7FF0_0000_0000_0000
}

scalar_value_is_finite :: proc(value: ir.Scalar_Value) -> bool {
    #partial switch v in value {
    case f32:
        return float_f32_is_finite(v)
    case f16:
        return float_f32_is_finite(f32(v))
    case f64:
        return float_f64_is_finite(v)
    }
    return true
}

const_value_has_non_finite :: proc(value: ir.Const_Value) -> bool {
    #partial switch v in value {
    case ir.Const_Scalar:
        return !scalar_value_is_finite(v.value)
    case ir.Const_Composite:
        for component in v.components {
            if const_value_has_non_finite(component) {
                return true
            }
        }
    case ir.Const_Zero:
    }
    return false
}

write_f32_literal :: proc(sb: ^strings.Builder, value: f32) {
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

write_f64_literal :: proc(sb: ^strings.Builder, value: f64) {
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

write_f16_literal :: proc(sb: ^strings.Builder, value: f16) {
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

write_scalar_literal :: proc(sb: ^strings.Builder, kind: ir.Scalar_Kind, value: ir.Scalar_Value) {
    switch kind {
    case .Bool:
        truth := false
        if v, ok := value.(bool); ok {
            truth = v
        } else if i, iok := scalar_value_as_i64(value); iok {
            truth = i != 0
        }
        strings.write_string(sb, truth ? "true" : "false")
    case .I32:
        i, _ := scalar_value_as_i64(value)
        iv := i32(i)
        if iv == min(i32) {
            strings.write_string(sb, "(-2147483647 - 1)")
        } else {
            fmt.sbprintf(sb, "%d", iv)
        }
    case .U32:
        u, _ := scalar_value_as_u64(value)
        fmt.sbprintf(sb, "%du", u32(u))
    case .F32:
        f, _ := scalar_value_as_f64(value)
        write_f32_literal(sb, f32(f))
    case .F16:
        f, _ := scalar_value_as_f64(value)
        write_f16_literal(sb, f16(f))
    case .I64:
        i, _ := scalar_value_as_i64(value)
        if i == min(i64) {
            strings.write_string(sb, "(-9223372036854775807LL - 1LL)")
        } else {
            fmt.sbprintf(sb, "%dLL", i)
        }
    case .U64:
        u, _ := scalar_value_as_u64(value)
        fmt.sbprintf(sb, "%dULL", u)
    case .F64:
        f, _ := scalar_value_as_f64(value)
        write_f64_literal(sb, f)
    }
}

eval_const_scalar_binary :: proc(
    op: ir.Binary_Op,
    left, right: ir.Scalar_Value,
) -> (
    ir.Scalar_Value,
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
        if lf, lok := scalar_value_as_f64(left); lok {
            if rf, rok := scalar_value_as_f64(right); rok {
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
        rf, ok := scalar_value_as_f64(right)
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
            return f32(lv - fv * f32(int(lv / fv))), true
        }
    case f16:
        rf, ok := scalar_value_as_f64(right)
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
            return f16(f32(lv) - f32(fv) * f32(int(f32(lv) / f32(fv)))), true
        }
    case f64:
        rf, ok := scalar_value_as_f64(right)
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
            return f64(i64(lv) % i64(rf)), true
        }
    case i64:
        rv, ok := scalar_value_as_i64(right)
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
        rv, ok := scalar_value_as_u64(right)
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

eval_const_scalar_rec :: proc(
    m: ^ir.Module,
    handle: ir.Expr_Handle,
    depth: int,
) -> (
    ir.Scalar_Value,
    bool,
) {
    if depth > 64 || int(handle) >= len(m.expressions) {
        return i32(0), false
    }
    e := &m.expressions[int(handle)]
    t := ir.type_get(m, e.ty)
    #partial switch kind in e.kind {
    case ir.Expr_Literal:
        return kind.value, true
    case ir.Expr_Zero_Value:
        if s, is_scalar := t.inner.(ir.Scalar_Type); is_scalar {
            return scalar_zero_value(s.kind), true
        }
        return i32(0), false
    case ir.Expr_Constant:
        if int(kind.constant) >= len(m.constants) {
            return i32(0), false
        }
        c := m.constants[int(kind.constant)]
        #partial switch v in c.value {
        case ir.Const_Scalar:
            return v.value, true
        case ir.Const_Zero:
            if s, is_scalar := ir.type_get(m, c.ty).inner.(ir.Scalar_Type); is_scalar {
                return scalar_zero_value(s.kind), true
            }
        }
        return i32(0), false
    case ir.Expr_Override:
        if int(kind.handle) >= len(m.overrides) {
            return i32(0), false
        }
        o := m.overrides[int(kind.handle)]
        if c, has := o.init_const.?; has {
            #partial switch v in c {
            case ir.Const_Scalar:
                return v.value, true
            case ir.Const_Zero:
                if s, is_scalar := ir.type_get(m, o.ty).inner.(ir.Scalar_Type); is_scalar {
                    return scalar_zero_value(s.kind), true
                }
            }
            return i32(0), false
        }
        if expr, has := o.init_expr.?; has {
            return eval_const_scalar_rec(m, expr, depth + 1)
        }
        if s, is_scalar := ir.type_get(m, o.ty).inner.(ir.Scalar_Type); is_scalar {
            return scalar_zero_value(s.kind), true
        }
        return i32(0), false
    case ir.Expr_Unary:
        val, ok := eval_const_scalar_rec(m, kind.operand, depth + 1)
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
    case ir.Expr_Binary:
        left, lok := eval_const_scalar_rec(m, kind.left, depth + 1)
        right, rok := eval_const_scalar_rec(m, kind.right, depth + 1)
        if !lok || !rok {
            return i32(0), false
        }
        return eval_const_scalar_binary(kind.op, left, right)
    case ir.Expr_As:
        operand, ok := eval_const_scalar_rec(m, kind.expr, depth + 1)
        if !ok {
            return i32(0), false
        }
        shape, shape_ok := get_type_shape(m, e.ty)
        if !shape_ok || shape.kind != .Scalar {
            return i32(0), false
        }
        return convert_scalar_value(operand, shape.scalar)
    case ir.Expr_Bitcast:
        operand, ok := eval_const_scalar_rec(m, kind.expr, depth + 1)
        if !ok {
            return i32(0), false
        }
        shape, shape_ok := get_type_shape(m, e.ty)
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
    case ir.Expr_Select:
        cond, cok := eval_const_scalar_rec(m, kind.condition, depth + 1)
        if !cok {
            return i32(0), false
        }
        truth, is_bool := cond.(bool)
        if !is_bool {
            return i32(0), false
        }
        if truth {
            return eval_const_scalar_rec(m, kind.accept, depth + 1)
        }
        return eval_const_scalar_rec(m, kind.reject, depth + 1)
    }
    return i32(0), false
}

eval_const_scalar_expr :: proc(m: ^ir.Module, handle: ir.Expr_Handle) -> (ir.Scalar_Value, bool) {
    return eval_const_scalar_rec(m, handle, 0)
}

eval_const_u32 :: proc(m: ^ir.Module, handle: ir.Expr_Handle) -> (u32, bool) {
    value, ok := eval_const_scalar_expr(m, handle)
    if !ok {
        return 0, false
    }
    u, uok := scalar_value_as_u64(value)
    if !uok || u > u64(max(u32)) {
        return 0, false
    }
    return u32(u), true
}

eval_const_i64 :: proc(m: ^ir.Module, handle: ir.Expr_Handle) -> (i64, bool) {
    value, ok := eval_const_scalar_expr(m, handle)
    if !ok {
        return 0, false
    }
    return scalar_value_as_i64(value)
}

array_count :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> (u32, bool) {
    if int(ty) >= len(m.types) {
        return 0, false
    }
    arr, is_arr := ir.type_get(m, ty).inner.(ir.Array_Type)
    if !is_arr {
        return 0, false
    }
    #partial switch size in arr.size {
    case ir.Array_Const:
        return size.count, true
    case ir.Array_Override:
        if int(size.handle) >= len(m.overrides) {
            return 0, false
        }
        o := m.overrides[int(size.handle)]
        if c, has := o.init_const.?; has {
            if scalar, is_scalar := c.(ir.Const_Scalar); is_scalar {
                u, ok := scalar_value_as_u64(scalar.value)
                if ok && u <= u64(max(u32)) {
                    return u32(u), true
                }
            }
            if _, is_zero := c.(ir.Const_Zero); is_zero {
                return 0, true
            }
        }
        if expr, has := o.init_expr.?; has {
            if v, ok := eval_const_u32(m, expr); ok {
                return v, true
            }
        }
        return 0, false
    case ir.Array_Dynamic:
        return 0, false
    }
    return 0, false
}

write_const_scalar_for_kind :: proc(
    sb: ^strings.Builder,
    kind: ir.Scalar_Kind,
    value: ir.Const_Value,
) {
    #partial switch v in value {
    case ir.Const_Scalar:
        write_scalar_literal(sb, kind, v.value)
    case ir.Const_Zero:
        write_zero_scalar(sb, kind)
    case ir.Const_Composite:
        if len(v.components) > 0 {
            write_const_scalar_for_kind(sb, kind, v.components[0])
        } else {
            write_zero_scalar(sb, kind)
        }
    }
}

write_const_splat_vector :: proc(
    sb: ^strings.Builder,
    kind: ir.Scalar_Kind,
    size: u8,
    value: ir.Scalar_Value,
) {
    if !write_vector_type_name(sb, kind, size) {
        return
    }
    strings.write_byte(sb, '(')
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        write_scalar_literal(sb, kind, value)
    }
    strings.write_byte(sb, ')')
}

write_const_composite_vector :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    kind: ir.Scalar_Kind,
    size: u8,
    components: []ir.Const_Value,
) {
    if !write_vector_type_name(sb, kind, size) {
        return
    }
    strings.write_byte(sb, '(')
    for i in 0 ..< int(size) {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        if i < len(components) {
            write_const_scalar_for_kind(sb, kind, components[i])
        } else {
            write_zero_scalar(sb, kind)
        }
    }
    strings.write_byte(sb, ')')
}

write_zero_initializer :: proc(e: ^Emitter, sb: ^strings.Builder, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir.type_get(e.m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        write_zero_scalar(sb, inner.kind)
        return true
    case ir.Vector_Type:
        write_zero_vector(sb, inner.scalar, inner.size)
        return true
    case ir.Matrix_Type:
        write_zero_matrix(sb, inner.columns, inner.rows, inner.scalar)
        return true
    case ir.Array_Type:
        count, ok := array_count(e.m, ty)
        if !ok || count == 0 {
            return false
        }
        strings.write_string(sb, "{ ")
        for i in 0 ..< int(count) {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if !write_zero_initializer(e, sb, inner.base) {
                return false
            }
        }
        strings.write_string(sb, " }")
        return true
    case ir.Struct_Type:
        strings.write_string(sb, "{ ")
        for member, i in inner.members {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            if !write_zero_initializer(e, sb, member.ty) {
                return false
            }
        }
        strings.write_string(sb, " }")
        return true
    }
    return false
}

write_const_matrix :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    inner: ir.Matrix_Type,
    components: []ir.Const_Value,
) -> bool {
    columns := int(inner.columns)
    rows := int(inner.rows)
    if !write_matrix_type_name(sb, inner.columns, inner.rows, inner.scalar) {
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
            if !write_vector_type_name(sb, inner.scalar, inner.rows) {
                return false
            }
            strings.write_byte(sb, '(')
            for r in 0 ..< rows {
                if r > 0 {
                    strings.write_string(sb, ", ")
                }
                write_const_scalar_for_kind(sb, inner.scalar, components[c * rows + r])
            }
            strings.write_byte(sb, ')')
        }
    } else if len(components) == columns {
        for c in 0 ..< columns {
            if c > 0 {
                strings.write_string(sb, ", ")
            }
            comp := components[c]
            if !write_vector_type_name(sb, inner.scalar, inner.rows) {
                return false
            }
            strings.write_byte(sb, '(')
            #partial switch cv in comp {
            case ir.Const_Composite:
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    if r < len(cv.components) {
                        write_const_scalar_for_kind(sb, inner.scalar, cv.components[r])
                    } else {
                        write_zero_scalar(sb, inner.scalar)
                    }
                }
            case ir.Const_Zero:
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    write_zero_scalar(sb, inner.scalar)
                }
            case ir.Const_Scalar:
                for r in 0 ..< rows {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    write_const_scalar_for_kind(sb, inner.scalar, comp)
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
            if !write_vector_type_name(sb, inner.scalar, inner.rows) {
                return false
            }
            strings.write_byte(sb, '(')
            for r in 0 ..< rows {
                if r > 0 {
                    strings.write_string(sb, ", ")
                }
                if len(components) > 0 {
                    write_const_scalar_for_kind(sb, inner.scalar, components[0])
                } else {
                    write_zero_scalar(sb, inner.scalar)
                }
            }
            strings.write_byte(sb, ')')
        }
    }
    strings.write_byte(sb, ')')
    return true
}

write_const_value :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    ty: ir.Type_Handle,
    value: ir.Const_Value,
) -> bool {
    if int(ty) >= len(e.m.types) {
        return false
    }
    t := ir.type_get(e.m, ty)
    if const_value_has_non_finite(value) {
        emit_unsupported(e, t.span, "HLSL cannot represent non-finite constants (NaN or infinity)")
        return false
    }
    #partial switch v in value {
    case ir.Const_Zero:
        return write_zero_initializer(e, sb, ty)
    case ir.Const_Scalar:
        shape, shape_ok := get_type_shape(e.m, ty)
        if !shape_ok {
            emit_error(e, t.span, "constant scalar has an unsupported type")
            return false
        }
        if shape.kind == .Scalar {
            write_scalar_literal(sb, shape.scalar, v.value)
            return true
        }
        if shape.kind == .Vector {
            write_const_splat_vector(sb, shape.scalar, shape.size, v.value)
            return true
        }
        if shape.kind == .Matrix {
            if !write_matrix_type_name(sb, shape.columns, shape.rows, shape.scalar) {
                return false
            }
            strings.write_byte(sb, '(')
            for c in 0 ..< int(shape.columns) {
                if c > 0 {
                    strings.write_string(sb, ", ")
                }
                if !write_vector_type_name(sb, shape.scalar, shape.rows) {
                    return false
                }
                strings.write_byte(sb, '(')
                for r in 0 ..< int(shape.rows) {
                    if r > 0 {
                        strings.write_string(sb, ", ")
                    }
                    write_scalar_literal(sb, shape.scalar, v.value)
                }
                strings.write_byte(sb, ')')
            }
            strings.write_byte(sb, ')')
            return true
        }
        emit_error(e, t.span, "constant scalar has an unsupported type")
        return false
    case ir.Const_Composite:
        #partial switch inner in t.inner {
        case ir.Vector_Type:
            write_const_composite_vector(e, sb, inner.scalar, inner.size, v.components)
            return true
        case ir.Matrix_Type:
            if !scalar_kind_supported_hlsl(inner.scalar) {
                emit_error(e, t.span, "HLSL does not support this matrix constant type")
                return false
            }
            return write_const_matrix(e, sb, inner, v.components)
        case ir.Array_Type:
            count, ok := array_count(e.m, ty)
            if !ok {
                emit_unsupported(e, t.span, "HLSL does not support runtime-sized arrays")
                return false
            }
            strings.write_string(sb, "{ ")
            for i in 0 ..< int(count) {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if i < len(v.components) {
                    if !write_const_value(e, sb, inner.base, v.components[i]) {
                        return false
                    }
                } else if !write_zero_initializer(e, sb, inner.base) {
                    return false
                }
            }
            strings.write_string(sb, " }")
            return true
        case ir.Struct_Type:
            strings.write_string(sb, "{ ")
            for member, i in inner.members {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if i < len(v.components) {
                    if !write_const_value(e, sb, member.ty, v.components[i]) {
                        return false
                    }
                } else if !write_zero_initializer(e, sb, member.ty) {
                    return false
                }
            }
            strings.write_string(sb, " }")
            return true
        }
    }
    emit_error(e, t.span, "unsupported constant value in HLSL backend")
    return false
}
