package lower

import "core:fmt"
import "core:math"
import "core:strings"

import d "../diag"
import ir "../ir"
import wgsl "../wgsl"

// -----------------------------------------------------------------------------
// Call lowering
// -----------------------------------------------------------------------------

lower_call :: proc(l: ^Lower, call: wgsl.Expr_Call, span: d.Span) -> (Value, bool) {
    callee := call.callee
    if sym, found := l.symbols[callee.name]; found && sym.kind == .Function {
        return lower_function_call(l, sym, callee, call.args, span)
    }
    if is_constructor_callee(l, callee) {
        return lower_constructor(l, callee, call.args, span)
    }
    return lower_builtin_call(l, callee, call.args, span)
}

lower_function_call :: proc(
    l: ^Lower,
    sym: ^Symbol,
    callee: wgsl.Ident_Template,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(callee.template_args) > 0 {
        report(l, span, "invalid-call", "function '%s' does not take template arguments", sym.name)
        return {}, false
    }
    if sym.state != 2 {
        resolve_function_signature(l, sym)
        if sym.state != 2 {
            return {}, false
        }
    }
    if l.const_ctx {
        report(
            l,
            span,
            "not-constant",
            "function call to '%s' is not allowed in a constant expression",
            sym.name,
        )
        return {}, false
    }
    if len(args) != len(sym.param_types) {
        report(
            l,
            span,
            "invalid-call",
            "function '%s' expects %d arguments, found %d",
            sym.name,
            len(sym.param_types),
            len(args),
        )
        return {}, false
    }
    arg_handles := make([]ir.Expr_Handle, len(args))
    for arg_expr, i in args {
        val, ok := eval_expr_hint(l, arg_expr, sym.param_types[i])
        if !ok {
            return {}, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-call",
                "void expression cannot be passed as an argument",
            )
            return {}, false
        }
        coerced: Value
        if val.ty.ty != sym.param_types[i] &&
           pointer_types_compatible(l, sym.param_types[i], val.ty.ty) {
            coerced = val
        } else {
            coerc, cok := coerce_value(l, val, sym.param_types[i], arg_expr.span)
            if !cok {
                return {}, false
            }
            coerced = coerc
        }
        expr, eok := ensure_expr(l, &coerced, arg_expr.span)
        if !eok {
            return {}, false
        }
        arg_handles[i] = expr
    }

    result_handle: Maybe(ir.Expr_Handle)
    result := value_void()
    if sym.has_result {
        res_expr := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Call_Result{function = sym.function_handle},
                ty = sym.result_ty,
                span = span,
            })
        result_handle = res_expr
        result = value_runtime(sym.result_ty, res_expr)
    }
    stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Call {
                function = sym.function_handle,
                args     = arg_handles,
                result   = result_handle,
            },
            span = span,
        })
    push_pending(l, stmt)
    return result, true
}

// -----------------------------------------------------------------------------
// Builtin dispatch
// -----------------------------------------------------------------------------

@(private = "file")
Math_Arg_Kind :: enum {
    Float,
    Numeric,
    Int,
}

@(private = "file")
math_fun_for_unary :: proc(name: string) -> (fun: ir.Math_Fun, kind: Math_Arg_Kind, ok: bool) {
    switch name {
    case "acos":
        return .Acos, .Float, true
    case "acosh":
        return .Acosh, .Float, true
    case "asin":
        return .Asin, .Float, true
    case "asinh":
        return .Asinh, .Float, true
    case "atan":
        return .Atan, .Float, true
    case "atanh":
        return .Atanh, .Float, true
    case "ceil":
        return .Ceil, .Float, true
    case "cos":
        return .Cos, .Float, true
    case "cosh":
        return .Cosh, .Float, true
    case "degrees":
        return .Degrees, .Float, true
    case "exp":
        return .Exp, .Float, true
    case "exp2":
        return .Exp2, .Float, true
    case "floor":
        return .Floor, .Float, true
    case "fract":
        return .Fract, .Float, true
    case "inverseSqrt":
        return .Inverse_Sqrt, .Float, true
    case "log":
        return .Log, .Float, true
    case "log2":
        return .Log2, .Float, true
    case "radians":
        return .Radians, .Float, true
    case "round":
        return .Round, .Float, true
    case "saturate":
        return .Saturate, .Float, true
    case "sin":
        return .Sin, .Float, true
    case "sinh":
        return .Sinh, .Float, true
    case "sqrt":
        return .Sqrt, .Float, true
    case "tan":
        return .Tan, .Float, true
    case "tanh":
        return .Tanh, .Float, true
    case "trunc":
        return .Trunc, .Float, true
    case "abs":
        return .Abs, .Numeric, true
    case "sign":
        return .Sign, .Numeric, true
    case "quantizeToF16":
        return .Quantize_To_F16, .Float, true
    case "countLeadingZeros":
        return .Count_Leading_Zeros, .Int, true
    case "countOneBits":
        return .Count_One_Bits, .Int, true
    case "countTrailingZeros":
        return .Count_Trailing_Zeros, .Int, true
    case "firstLeadingBit":
        return .First_Leading_Bit, .Int, true
    case "firstTrailingBit":
        return .First_Trailing_Bit, .Int, true
    case "reverseBits":
        return .Reverse_Bits, .Int, true
    }
    return {}, .Float, false
}

@(private = "file")
math_fun_for_binary :: proc(name: string) -> (fun: ir.Math_Fun, kind: Math_Arg_Kind, ok: bool) {
    switch name {
    case "pow":
        return .Pow, .Float, true
    case "atan2":
        return .Atan2, .Float, true
    case "step":
        return .Step, .Float, true
    case "max":
        return .Max, .Numeric, true
    case "min":
        return .Min, .Numeric, true
    }
    return {}, .Float, false
}

@(private = "file")
math_fun_for_ternary :: proc(name: string) -> (fun: ir.Math_Fun, kind: Math_Arg_Kind, ok: bool) {
    switch name {
    case "clamp":
        return .Clamp, .Numeric, true
    case "fma":
        return .Fma, .Float, true
    case "smoothstep":
        return .Smooth_Step, .Float, true
    }
    return {}, .Float, false
}

@(private = "file")
type_matches_arg_kind :: proc(l: ^Lower, ty: ir.Type_Handle, kind: Math_Arg_Kind) -> bool {
    shape, ok := get_shape_info(l, ty)
    if !ok || shape.kind == .Matrix {
        return false
    }
    switch kind {
    case .Float:
        return ir.scalar_kind_is_float(shape.scalar_kind)
    case .Numeric:
        return shape.scalar_kind != .Bool
    case .Int:
        return ir.scalar_kind_is_integer(shape.scalar_kind)
    }
    return false
}

@(private = "file")
require_runtime_builtin :: proc(l: ^Lower, name: string, span: d.Span) -> bool {
    if l.const_ctx {
        report(
            l,
            span,
            "not-constant",
            "builtin '%s' is not supported in constant expressions yet",
            name,
        )
        return false
    }
    return true
}

// Coerces a group of arguments to a common type (materializing abstract
// values) and requires them all to have that type.
@(private = "file")
align_args_to_common :: proc(l: ^Lower, vals: []Value, span: d.Span) -> bool {
    if len(vals) == 0 {
        return true
    }
    // Find the first concrete type.
    common: ir.Type_Handle = INVALID_TYPE
    for val in vals {
        if val.ty.abstract == .None {
            common = val.ty.ty
            break
        }
    }
    if common != INVALID_TYPE {
        for &val, i in vals {
            if val.ty.abstract != .None {
                converted, ok := coerce_value(l, val, common, span)
                if !ok {
                    return false
                }
                val = converted
            } else if val.ty.ty != common {
                report(
                    l,
                    span,
                    "type-mismatch",
                    "argument types do not match: %s and %s",
                    ir.type_name(l.module, common),
                    ir.type_name(l.module, val.ty.ty),
                )
                return false
            }
            _ = i
        }
        return true
    }

    // All abstract: align int/float kinds and keep the result abstract. The
    // caller decides the concrete type (or the abstract value is allowed to
    // stay abstract in an untyped `const`).
    has_float := false
    for val in vals {
        if val.ty.abstract == .Float {
            has_float = true
            break
        }
    }
    for &val in vals {
        if has_float && val.ty.abstract == .Int {
            converted, ok := abstract_int_to_float(l, val, span)
            if !ok {
                return false
            }
            val = converted
        }
    }
    first_ty := vals[0].ty.ty
    for val in vals[1:] {
        if val.ty.ty != first_ty {
            report(l, span, "type-mismatch", "argument types do not match")
            return false
        }
    }
    return true
}

@(private = "file")
make_math_value :: proc(
    l: ^Lower,
    fun: ir.Math_Fun,
    arg_handles: []ir.Expr_Handle,
    ty: ir.Type_Handle,
    span: d.Span,
) -> Value {
    expr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Math{fun = fun, args = arg_handles},
        ty = ty,
        span = span,
    })
    return value_runtime(ty, expr)
}

@(private = "file")
lower_unary_math :: proc(
    l: ^Lower,
    name: string,
    fun: ir.Math_Fun,
    arg_kind: Math_Arg_Kind,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) != 1 {
        report(l, span, "invalid-call", "'%s' expects one argument", name)
        return {}, false
    }
    val, ok := eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    if arg_kind == .Float && val.ty.abstract == .Int {
        converted, cok := abstract_int_to_float(l, val, arg_exprs[0].span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    if !type_matches_arg_kind(l, val.ty.ty, arg_kind) {
        report(l, arg_exprs[0].span, "invalid-argument", "invalid argument type for '%s'", name)
        return {}, false
    }
    if name == "sign" && val.ty.abstract == .None {
        kind, kind_ok := type_scalar_kind(l, val.ty.ty)
        if kind_ok && (kind == .U32 || kind == .U64) {
            report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'sign' requires a signed or floating-point argument",
            )
            return {}, false
        }
    }
    if val.is_const {
        return math_const_fold(l, fun, []Value{val}, val.ty.ty, val.ty.abstract, span)
    }
    expr, eok := ensure_expr(l, &val, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    handles := make([]ir.Expr_Handle, 1)
    handles[0] = expr
    return make_math_value(l, fun, handles, val.ty.ty, span), true
}

@(private = "file")
lower_binary_math :: proc(
    l: ^Lower,
    name: string,
    fun: ir.Math_Fun,
    arg_kind: Math_Arg_Kind,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) != 2 {
        report(l, span, "invalid-call", "'%s' expects two arguments", name)
        return {}, false
    }
    vals := make([]Value, 2)
    for arg_expr, i in arg_exprs {
        val, ok := eval_expr(l, arg_expr)
        if !ok {
            return {}, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-argument",
                "void expression cannot be used as an argument",
            )
            return {}, false
        }
        vals[i] = val
    }
    if arg_kind == .Float {
        for &val, i in vals {
            if val.ty.abstract == .Int {
                converted, cok := abstract_int_to_float(l, val, arg_exprs[i].span)
                if !cok {
                    return {}, false
                }
                val = converted
            }
        }
    }
    if !align_args_to_common(l, vals, span) {
        return {}, false
    }
    if !type_matches_arg_kind(l, vals[0].ty.ty, arg_kind) {
        report(l, span, "invalid-argument", "invalid argument type for '%s'", name)
        return {}, false
    }
    if vals[0].is_const && vals[1].is_const {
        return math_const_fold(l, fun, vals, vals[0].ty.ty, vals[0].ty.abstract, span)
    }
    handles := make([]ir.Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return make_math_value(l, fun, handles, vals[0].ty.ty, span), true
}

clamp_bounds_valid :: proc(l: ^Lower, low, high: Value, span: d.Span) -> bool {
    shape, shape_ok := get_shape_info(l, low.ty.ty)
    if !shape_ok {
        return true
    }
    low_leaves, lok := const_leaves(l, low.ty.ty, low.const_val)
    high_leaves, hok := const_leaves(l, high.ty.ty, high.const_val)
    if !lok || !hok || len(low_leaves) != len(high_leaves) {
        return true
    }
    for i in 0 ..< len(low_leaves) {
        if ir.scalar_kind_is_float(shape.scalar_kind) || low.ty.abstract == .Float {
            lv, l_ok := scalar_value_to_f64(low_leaves[i])
            hv, h_ok := scalar_value_to_f64(high_leaves[i])
            if l_ok && h_ok && lv > hv {
                report(l, span, "const-eval", "'clamp' requires low <= high")
                return false
            }
        } else if low.ty.abstract == .Int ||
           shape.scalar_kind == .I32 ||
           shape.scalar_kind == .I64 {
            lv, l_ok := math_scalar_signed_i64(low_leaves[i])
            hv, h_ok := math_scalar_signed_i64(high_leaves[i])
            if l_ok && h_ok && lv > hv {
                report(l, span, "const-eval", "'clamp' requires low <= high")
                return false
            }
        } else {
            lv := math_scalar_u64(low_leaves[i])
            hv := math_scalar_u64(high_leaves[i])
            if lv > hv {
                report(l, span, "const-eval", "'clamp' requires low <= high")
                return false
            }
        }
    }
    return true
}

@(private = "file")
lower_ternary_math :: proc(
    l: ^Lower,
    name: string,
    fun: ir.Math_Fun,
    arg_kind: Math_Arg_Kind,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) != 3 {
        report(l, span, "invalid-call", "'%s' expects three arguments", name)
        return {}, false
    }
    vals := make([]Value, 3)
    for arg_expr, i in arg_exprs {
        val, ok := eval_expr(l, arg_expr)
        if !ok {
            return {}, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-argument",
                "void expression cannot be used as an argument",
            )
            return {}, false
        }
        vals[i] = val
    }
    if arg_kind == .Float {
        for &val, i in vals {
            if val.ty.abstract == .Int {
                converted, cok := abstract_int_to_float(l, val, arg_exprs[i].span)
                if !cok {
                    return {}, false
                }
                val = converted
            }
        }
    }
    if !align_args_to_common(l, vals, span) {
        return {}, false
    }
    if !type_matches_arg_kind(l, vals[0].ty.ty, arg_kind) {
        report(l, span, "invalid-argument", "invalid argument type for '%s'", name)
        return {}, false
    }
    if fun == .Clamp && vals[1].is_const && vals[2].is_const {
        if !clamp_bounds_valid(l, vals[1], vals[2], span) {
            return {}, false
        }
    }
    if vals[0].is_const && vals[1].is_const && vals[2].is_const {
        return math_const_fold(l, fun, vals, vals[0].ty.ty, vals[0].ty.abstract, span)
    }
    handles := make([]ir.Expr_Handle, 3)
    for val, i in vals {
        v := val
        expr, eok := ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return make_math_value(l, fun, handles, vals[0].ty.ty, span), true
}

@(private = "file")
math_scalar_from_float :: proc(kind: ir.Scalar_Kind, value: f64) -> ir.Scalar_Value {
    #partial switch kind {
    case .F32:
        return f32(value)
    case .F16:
        return f16(value)
    case .F64:
        return value
    }
    return f32(value)
}

@(private = "file")
math_scalar_from_int :: proc(kind: ir.Scalar_Kind, value: i64) -> ir.Scalar_Value {
    #partial switch kind {
    case .I32:
        return i32(value)
    case .U32:
        return u32(value)
    case .I64:
        return value
    case .U64:
        return u64(value)
    }
    return i32(value)
}

@(private = "file")
math_scalar_signed_i64 :: proc(v: ir.Scalar_Value) -> (i64, bool) {
    #partial switch x in v {
    case i32:
        return i64(x), true
    case u32:
        return i64(x), true
    case i64:
        return x, true
    case u64:
        return i64(x), true
    }
    return 0, false
}

@(private = "file")
math_scalar_u64 :: proc(v: ir.Scalar_Value) -> u64 {
    #partial switch x in v {
    case i32:
        return u64(u32(x))
    case u32:
        return u64(x)
    case i64:
        return u64(x)
    case u64:
        return x
    }
    return 0
}

@(private = "file")
float_result_representable :: proc(r: f64, kind: ir.Scalar_Kind, abstract: Abstract_Kind) -> bool {
    return const_float_representable(r, kind, abstract)
}

@(private = "file")
math_const_fold :: proc(
    l: ^Lower,
    fun: ir.Math_Fun,
    vals: []Value,
    result_ty: ir.Type_Handle,
    abstract: Abstract_Kind,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    leaves: [3][]ir.Scalar_Value
    count := 1
    for val, i in vals {
        arg_leaves, ok := const_leaves(l, val.ty.ty, val.const_val)
        if !ok || len(arg_leaves) == 0 {
            report(l, span, "internal-error", "internal error: invalid constant math argument")
            return {}, false
        }
        leaves[i] = arg_leaves
        if len(arg_leaves) > count {
            count = len(arg_leaves)
        }
    }
    result_shape, shape_ok := get_shape_info(l, result_ty)
    if !shape_ok || result_shape.kind == .Matrix {
        report(l, span, "internal-error", "internal error: invalid constant math result type")
        return {}, false
    }
    result_leaves := make([]ir.Scalar_Value, count)
    for i in 0 ..< count {
        scalar_args: [3]ir.Scalar_Value
        for vi in 0 ..< len(vals) {
            arg_leaves := leaves[vi]
            scalar_args[vi] = arg_leaves[len(arg_leaves) == 1 ? 0 : i]
        }
        out, ok := math_const_scalar(
            l,
            fun,
            scalar_args[:len(vals)],
            result_shape.scalar_kind,
            abstract,
            span,
        )
        if !ok {
            return {}, false
        }
        result_leaves[i] = out
    }
    result_vtype := VType {
        ty       = result_ty,
        abstract = abstract,
    }
    if result_shape.kind == .Scalar {
        return Value {
                ty        = result_vtype,
                is_const  = true,
                const_val = ir.Const_Scalar{result_leaves[0]},
            }, true
    }
    comps := make([]ir.Const_Value, count)
    for leaf, i in result_leaves {
        comps[i] = ir.Const_Scalar{leaf}
    }
    return Value {
            ty = result_vtype,
            is_const = true,
            const_val = ir.Const_Composite{components = comps},
        }, true
}

@(private = "file")
math_const_scalar :: proc(
    l: ^Lower,
    fun: ir.Math_Fun,
    args: []ir.Scalar_Value,
    kind: ir.Scalar_Kind,
    abstract: Abstract_Kind,
    span: d.Span,
) -> (
    ir.Scalar_Value,
    bool,
) {
    if ir.scalar_kind_is_float(kind) || abstract == .Float {
        fargs: [3]f64
        for arg, i in args {
            f, ok := scalar_value_to_f64(arg)
            if !ok {
                report(l, span, "internal-error", "internal error: invalid float operand")
                return nil, false
            }
            fargs[i] = f
        }
        x := fargs[0]
        r: f64
        #partial switch fun {
        case .Acos:
            if x < -1.0 || x > 1.0 {
                report(l, span, "const-eval", "'acos' argument must be in [-1, 1]")
                return nil, false
            }
            r = math.acos(x)
        case .Acosh:
            if x < 1.0 {
                report(l, span, "const-eval", "'acosh' argument must be at least 1")
                return nil, false
            }
            r = math.acosh(x)
        case .Asin:
            if x < -1.0 || x > 1.0 {
                report(l, span, "const-eval", "'asin' argument must be in [-1, 1]")
                return nil, false
            }
            r = math.asin(x)
        case .Asinh:
            r = math.asinh(x)
        case .Atan:
            r = math.atan(x)
        case .Atanh:
            if x <= -1.0 || x >= 1.0 {
                report(l, span, "const-eval", "'atanh' argument must be in (-1, 1)")
                return nil, false
            }
            r = math.atanh(x)
        case .Ceil:
            r = math.ceil(x)
        case .Cos:
            r = math.cos(x)
        case .Cosh:
            r = math.cosh(x)
        case .Degrees:
            r = x * (180.0 / math.PI)
        case .Exp:
            r = math.exp(x)
        case .Exp2:
            r = math.exp(x * math.LN2)
        case .Floor:
            r = math.floor(x)
        case .Fract:
            r = x - math.floor(x)
        case .Inverse_Sqrt:
            if x <= 0.0 {
                report(l, span, "const-eval", "'inverseSqrt' argument must be greater than zero")
                return nil, false
            }
            r = 1.0 / math.sqrt(x)
        case .Log:
            if x <= 0.0 {
                report(l, span, "const-eval", "'log' argument must be greater than zero")
                return nil, false
            }
            r = math.log_f64(x, math.E)
        case .Log2:
            if x <= 0.0 {
                report(l, span, "const-eval", "'log2' argument must be greater than zero")
                return nil, false
            }
            r = math.log2(x)
        case .Radians:
            r = x * (math.PI / 180.0)
        case .Round:
            r = math.round(x)
        case .Saturate:
            r = clamp(x, 0.0, 1.0)
        case .Sin:
            r = math.sin(x)
        case .Sinh:
            r = math.sinh(x)
        case .Sqrt:
            if x < 0.0 {
                report(l, span, "const-eval", "'sqrt' argument must be non-negative")
                return nil, false
            }
            r = math.sqrt(x)
        case .Tan:
            r = math.tan(x)
        case .Tanh:
            r = math.tanh(x)
        case .Trunc:
            r = math.trunc(x)
        case .Abs:
            r = abs(x)
        case .Sign:
            if math.is_nan(x) {
                r = x
            } else if x > 0 {
                r = 1.0
            } else if x < 0 {
                r = -1.0
            } else {
                r = 0.0
            }
        case .Quantize_To_F16:
            r = f64(f16(f32(x)))
        case .Pow:
            if x < 0.0 || (x == 0.0 && fargs[1] <= 0.0) {
                report(l, span, "const-eval", "invalid arguments to 'pow'")
                return nil, false
            }
            r = math.pow(x, fargs[1])
        case .Atan2:
            r = math.atan2(x, fargs[1])
        case .Step:
            // step(edge, x)
            r = fargs[1] < x ? 0.0 : 1.0
        case .Max:
            r = max(x, fargs[1])
        case .Min:
            r = min(x, fargs[1])
        case .Clamp:
            if fargs[1] > fargs[2] {
                report(l, span, "const-eval", "'clamp' requires low <= high")
                return nil, false
            }
            r = clamp(x, fargs[1], fargs[2])
        case .Fma:
            r = x * fargs[1] + fargs[2]
        case .Smooth_Step:
            lo := fargs[0]
            hi := fargs[1]
            v := fargs[2]
            if hi == lo {
                report(l, span, "const-eval", "'smoothstep' requires distinct low and high edges")
                return nil, false
            }
            t := clamp((v - lo) / (hi - lo), 0.0, 1.0)
            r = t * t * (3.0 - 2.0 * t)
        case:
            report(l, span, "not-constant", "builtin is not supported in constant expressions yet")
            return nil, false
        }
        if !float_result_representable(r, kind, abstract) {
            report(l, span, "const-eval", "constant builtin result is not representable")
            return nil, false
        }
        if abstract == .Float {
            return f64(r), true
        }
        return math_scalar_from_float(kind, r), true
    }

    effective_kind := kind
    if abstract == .Int {
        effective_kind = .I64
    }
    width: u64 = effective_kind == .I32 || effective_kind == .U32 ? 32 : 64
    mask: u64 = width == 32 ? 0xFFFF_FFFF : 0xFFFF_FFFF_FFFF_FFFF
    signed := effective_kind == .I32 || effective_kind == .I64
    a_i, a_signed_ok := math_scalar_signed_i64(args[0])
    a_u := (math_scalar_u64(args[0]) & mask)
    #partial switch fun {
    case .Abs:
        if signed {
            if !a_signed_ok {
                return nil, false
            }
            value := a_i < 0 ? -a_i : a_i
            return math_scalar_from_int(effective_kind, value), true
        }
        return math_scalar_from_int(effective_kind, i64(a_u)), true
    case .Sign:
        if signed {
            if !a_signed_ok {
                return nil, false
            }
            value: i64 = a_i > 0 ? 1 : a_i < 0 ? -1 : 0
            return math_scalar_from_int(effective_kind, value), true
        }
        return math_scalar_from_int(effective_kind, a_u != 0 ? 1 : 0), true
    case .Max, .Min, .Clamp:
        b_i, b_ok := math_scalar_signed_i64(args[1])
        if !b_ok {
            return nil, false
        }
        b_u := (math_scalar_u64(args[1]) & mask)
        if fun == .Clamp {
            if len(args) < 3 {
                return nil, false
            }
            hi_i, hi_ok := math_scalar_signed_i64(args[2])
            if !hi_ok {
                return nil, false
            }
            hi_u := (math_scalar_u64(args[2]) & mask)
            if signed {
                if b_i > hi_i {
                    report(l, span, "const-eval", "'clamp' requires low <= high")
                    return nil, false
                }
                v := a_i
                if b_i > v {
                    v = b_i
                }
                if hi_i < v {
                    v = hi_i
                }
                return math_scalar_from_int(effective_kind, v), true
            }
            if b_u > hi_u {
                report(l, span, "const-eval", "'clamp' requires low <= high")
                return nil, false
            }
            v := a_u
            if b_u > v {
                v = b_u
            }
            if hi_u < v {
                v = hi_u
            }
            return math_scalar_from_int(effective_kind, i64(v)), true
        }
        if signed {
            v := a_i
            if fun == .Max {
                if b_i > v {
                    v = b_i
                }
            } else if b_i < v {
                v = b_i
            }
            return math_scalar_from_int(effective_kind, v), true
        }
        v := a_u
        if fun == .Max {
            if b_u > v {
                v = b_u
            }
        } else if b_u < v {
            v = b_u
        }
        return math_scalar_from_int(effective_kind, i64(v)), true
    case .Count_Leading_Zeros:
        count: i64 = 0
        for bit := i64(width) - 1; bit >= 0; bit -= 1 {
            if (a_u >> u64(bit)) & 1 != 0 {
                break
            }
            count += 1
        }
        return math_scalar_from_int(effective_kind, count), true
    case .Count_Trailing_Zeros:
        count: i64 = 0
        for bit: u64 = 0; bit < width; bit += 1 {
            if (a_u >> bit) & 1 != 0 {
                break
            }
            count += 1
        }
        return math_scalar_from_int(effective_kind, count), true
    case .Count_One_Bits:
        count: i64 = 0
        u := a_u
        for u != 0 {
            u &= u - 1
            count += 1
        }
        return math_scalar_from_int(effective_kind, count), true
    case .First_Leading_Bit:
        result: i64 = -1
        for bit := i64(width) - 1; bit >= 0; bit -= 1 {
            if (a_u >> u64(bit)) & 1 != 0 {
                result = bit
                break
            }
        }
        return math_scalar_from_int(effective_kind, result), true
    case .First_Trailing_Bit:
        result: i64 = -1
        for bit: u64 = 0; bit < width; bit += 1 {
            if (a_u >> bit) & 1 != 0 {
                result = i64(bit)
                break
            }
        }
        return math_scalar_from_int(effective_kind, result), true
    case .Reverse_Bits:
        result: u64 = 0
        for bit: u64 = 0; bit < width; bit += 1 {
            if (a_u >> bit) & 1 != 0 {
                result |= u64(1) << (width - 1 - bit)
            }
        }
        return math_scalar_from_int(effective_kind, i64(result)), true
    }
    report(l, span, "not-constant", "builtin is not supported in constant expressions yet")
    return nil, false
}

@(private = "file")
const_float_leaves :: proc(l: ^Lower, val: Value, span: d.Span) -> ([]f64, bool) {
    leaves, ok := const_leaves(l, val.ty.ty, val.const_val)
    if !ok || len(leaves) == 0 {
        report(l, span, "internal-error", "internal error: invalid floating constant")
        return nil, false
    }
    out := make([]f64, len(leaves))
    for leaf, i in leaves {
        f, fok := scalar_value_to_f64(leaf)
        if !fok {
            report(l, span, "internal-error", "internal error: expected a numeric constant")
            return nil, false
        }
        out[i] = f
    }
    return out, true
}

@(private = "file")
const_build_float_value :: proc(
    l: ^Lower,
    ty: ir.Type_Handle,
    leaves: []f64,
    span: d.Span,
    abstract: Abstract_Kind = .None,
) -> (
    Value,
    bool,
) {
    shape, ok := get_shape_info(l, ty)
    if !ok || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "internal-error", "internal error: invalid floating result type")
        return {}, false
    }
    for f in leaves {
        if !const_float_representable(f, shape.scalar_kind, abstract) {
            report(l, span, "const-eval", "floating-point constant result is not representable")
            return {}, false
        }
    }
    result_vtype := VType {
        ty       = ty,
        abstract = abstract,
    }
    if shape.kind == .Scalar {
        if len(leaves) != 1 {
            report(l, span, "internal-error", "internal error: invalid scalar result constant")
            return {}, false
        }
        leaf: ir.Scalar_Value =
            abstract == .Float ? leaves[0] : math_scalar_from_float(shape.scalar_kind, leaves[0])
        return Value {
                ty        = result_vtype,
                is_const  = true,
                const_val = ir.Const_Scalar{leaf},
            }, true
    }
    expected := int(shape.size)
    if shape.kind == .Matrix {
        expected = int(shape.columns) * int(shape.rows)
    }
    if len(leaves) != expected {
        report(l, span, "internal-error", "internal error: invalid aggregate result constant")
        return {}, false
    }
    comps := make([]ir.Const_Value, expected)
    for f, i in leaves {
        leaf: ir.Scalar_Value =
            abstract == .Float ? f : math_scalar_from_float(shape.scalar_kind, f)
        comps[i] = ir.Const_Scalar{leaf}
    }
    return Value {
            ty = result_vtype,
            is_const = true,
            const_val = ir.Const_Composite{components = comps},
        }, true
}

@(private = "file")
const_build_scalar_leaves :: proc(
    l: ^Lower,
    ty: ir.Type_Handle,
    leaves: []ir.Scalar_Value,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    shape, ok := get_shape_info(l, ty)
    if !ok || shape.kind == .Matrix {
        report(l, span, "internal-error", "internal error: invalid constant result type")
        return {}, false
    }
    if shape.kind == .Scalar {
        if len(leaves) != 1 {
            report(l, span, "internal-error", "internal error: invalid scalar constant")
            return {}, false
        }
        return value_const(ty, ir.Const_Scalar{leaves[0]}), true
    }
    if len(leaves) != int(shape.size) {
        report(l, span, "internal-error", "internal error: invalid vector constant")
        return {}, false
    }
    comps := make([]ir.Const_Value, len(leaves))
    for leaf, i in leaves {
        comps[i] = ir.Const_Scalar{leaf}
    }
    return value_const(ty, ir.Const_Composite{components = comps}), true
}

@(private = "file")
determinant_leaves :: proc(m: []f64, n: int) -> f64 {
    if n == 1 {
        return m[0]
    }
    if n == 2 {
        return m[0] * m[3] - m[2] * m[1]
    }
    sum: f64 = 0
    sign: f64 = 1
    for col in 0 ..< n {
        minor: [16]f64
        count := 0
        for c in 0 ..< n {
            if c == col {
                continue
            }
            for r in 1 ..< n {
                minor[count] = m[c * n + r]
                count += 1
            }
        }
        sum += sign * m[col * n] * determinant_leaves(minor[:count], n - 1)
        sign = -sign
    }
    return sum
}

lower_builtin_call :: proc(
    l: ^Lower,
    callee: wgsl.Ident_Template,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    name := callee.name

    if len(callee.template_args) > 0 &&
       name != "bitcast" &&
       name != "coopLoad" &&
       name != "coopLoadT" &&
       name != "bufferView" &&
       name != "bufferArrayView" {
        report(l, span, "invalid-call", "builtin '%s' does not take template arguments", name)
        return {}, false
    }

    // Unary math.
    if fun, kind, ok := math_fun_for_unary(name); ok {
        return lower_unary_math(l, name, fun, kind, arg_exprs, span)
    }
    // Binary math.
    if fun, kind, ok := math_fun_for_binary(name); ok && name != "mix" {
        return lower_binary_math(l, name, fun, kind, arg_exprs, span)
    }
    // Ternary math.
    if fun, kind, ok := math_fun_for_ternary(name); ok {
        return lower_ternary_math(l, name, fun, kind, arg_exprs, span)
    }

    switch name {
    case "bitcast":
        return builtin_bitcast(l, callee, arg_exprs, span)
    case "select":
        return builtin_select(l, arg_exprs, span)
    case "all":
        return builtin_all_any(l, true, arg_exprs, span)
    case "any":
        return builtin_all_any(l, false, arg_exprs, span)
    case "arrayLength":
        return builtin_array_length(l, arg_exprs, span)
    case "workgroupBarrier":
        return builtin_barrier(l, .Workgroup, arg_exprs, span)
    case "storageBarrier":
        return builtin_barrier(l, .Storage, arg_exprs, span)
    case "textureBarrier":
        return builtin_barrier(l, .Texture, arg_exprs, span)
    case "bufferView", "bufferArrayView", "bufferLength":
        return builtin_buffer_view(l, name, callee, arg_exprs, span)
    case "subgroupBarrier":
        return builtin_subgroup_barrier(l, arg_exprs, span)
    case "subgroupAll",
         "subgroupAny",
         "subgroupAdd",
         "subgroupMul",
         "subgroupMin",
         "subgroupMax",
         "subgroupAnd",
         "subgroupOr",
         "subgroupXor",
         "subgroupExclusiveAdd",
         "subgroupExclusiveMul",
         "subgroupInclusiveAdd",
         "subgroupInclusiveMul":
        return builtin_subgroup_collective(l, name, arg_exprs, span)
    case "subgroupBallot":
        return builtin_subgroup_ballot(l, arg_exprs, span)
    case "subgroupElect":
        return builtin_subgroup_elect(l, arg_exprs, span)
    case "subgroupBroadcastFirst",
         "subgroupBroadcast",
         "subgroupShuffle",
         "subgroupShuffleDown",
         "subgroupShuffleUp",
         "subgroupShuffleXor",
         "quadBroadcast",
         "quadSwapX",
         "quadSwapY",
         "quadSwapDiagonal":
        return builtin_subgroup_gather(l, name, arg_exprs, span)
    case "dpdx":
        return builtin_derivative(l, .X, .None, arg_exprs, span)
    case "dpdxCoarse":
        return builtin_derivative(l, .X, .Coarse, arg_exprs, span)
    case "dpdxFine":
        return builtin_derivative(l, .X, .Fine, arg_exprs, span)
    case "dpdy":
        return builtin_derivative(l, .Y, .None, arg_exprs, span)
    case "dpdyCoarse":
        return builtin_derivative(l, .Y, .Coarse, arg_exprs, span)
    case "dpdyFine":
        return builtin_derivative(l, .Y, .Fine, arg_exprs, span)
    case "fwidth":
        return builtin_derivative(l, .Width, .None, arg_exprs, span)
    case "fwidthCoarse":
        return builtin_derivative(l, .Width, .Coarse, arg_exprs, span)
    case "fwidthFine":
        return builtin_derivative(l, .Width, .Fine, arg_exprs, span)
    case "dot":
        return builtin_dot(l, arg_exprs, span)
    case "dot4I8Packed":
        return builtin_dot4_packed(l, true, arg_exprs, span)
    case "dot4U8Packed":
        return builtin_dot4_packed(l, false, arg_exprs, span)
    case "pack4xI8":
        return builtin_pack4x8_int(l, true, false, arg_exprs, span)
    case "pack4xU8":
        return builtin_pack4x8_int(l, false, false, arg_exprs, span)
    case "pack4xI8Clamp":
        return builtin_pack4x8_int(l, true, true, arg_exprs, span)
    case "pack4xU8Clamp":
        return builtin_pack4x8_int(l, false, true, arg_exprs, span)
    case "unpack4xI8":
        return builtin_unpack4x8_int(l, true, arg_exprs, span)
    case "unpack4xU8":
        return builtin_unpack4x8_int(l, false, arg_exprs, span)
    case "cross":
        return builtin_cross(l, arg_exprs, span)
    case "length":
        return builtin_length(l, arg_exprs, span)
    case "distance":
        return builtin_distance(l, arg_exprs, span)
    case "normalize":
        return builtin_normalize(l, arg_exprs, span)
    case "reflect":
        return builtin_reflect(l, arg_exprs, span)
    case "refract":
        return builtin_refract(l, arg_exprs, span)
    case "faceForward":
        return builtin_face_forward(l, arg_exprs, span)
    case "determinant":
        return builtin_determinant(l, arg_exprs, span)
    case "transpose":
        return builtin_transpose(l, arg_exprs, span)
    case "mix":
        return builtin_mix(l, arg_exprs, span)
    case "ldexp":
        return builtin_ldexp(l, arg_exprs, span)
    case "extractBits":
        return builtin_extract_bits(l, arg_exprs, span)
    case "insertBits":
        return builtin_insert_bits(l, arg_exprs, span)
    case "pack4x8snorm":
        return builtin_pack(l, .Pack4x8_Snorm, 4, 4, arg_exprs, span)
    case "pack4x8unorm":
        return builtin_pack(l, .Pack4x8_Unorm, 4, 4, arg_exprs, span)
    case "pack2x16snorm":
        return builtin_pack(l, .Pack2x16_Snorm, 2, 2, arg_exprs, span)
    case "pack2x16unorm":
        return builtin_pack(l, .Pack2x16_Unorm, 2, 2, arg_exprs, span)
    case "pack2x16float":
        return builtin_pack(l, .Pack2x16_Float, 2, 2, arg_exprs, span)
    case "unpack4x8snorm":
        return builtin_unpack(l, .Unpack4x8_Snorm, 4, arg_exprs, span)
    case "unpack4x8unorm":
        return builtin_unpack(l, .Unpack4x8_Unorm, 4, arg_exprs, span)
    case "unpack2x16snorm":
        return builtin_unpack(l, .Unpack2x16_Snorm, 2, arg_exprs, span)
    case "unpack2x16unorm":
        return builtin_unpack(l, .Unpack2x16_Unorm, 2, arg_exprs, span)
    case "unpack2x16float":
        return builtin_unpack(l, .Unpack2x16_Float, 2, arg_exprs, span)
    case "textureSample",
         "textureSampleBias",
         "textureSampleLevel",
         "textureSampleGrad",
         "textureSampleCompare",
         "textureSampleCompareLevel",
         "textureSampleBaseClampToEdge":
        return builtin_texture_sample(l, name, arg_exprs, span)
    case "textureLoad":
        return builtin_texture_load(l, arg_exprs, span)
    case "textureStore":
        return builtin_texture_store(l, arg_exprs, span)
    case "textureAtomicMin",
         "textureAtomicMax",
         "textureAtomicAdd",
         "textureAtomicAnd",
         "textureAtomicOr",
         "textureAtomicXor":
        return builtin_texture_atomic(l, name, arg_exprs, span)
    case "debugPrintf":
        return builtin_debug_printf(l, arg_exprs, span)
    case "coopLoad":
        return builtin_coop_load(l, callee, false, arg_exprs, span)
    case "coopLoadT":
        return builtin_coop_load(l, callee, true, arg_exprs, span)
    case "coopStore":
        return builtin_coop_store(l, false, arg_exprs, span)
    case "coopStoreT":
        return builtin_coop_store(l, true, arg_exprs, span)
    case "coopMultiplyAdd":
        return builtin_coop_multiply_add(l, arg_exprs, span)
    case "rayQueryInitialize",
         "rayQueryProceed",
         "rayQueryGenerateIntersection",
         "rayQueryConfirmIntersection",
         "rayQueryTerminate",
         "rayQueryGetCommittedIntersection",
         "rayQueryGetCandidateIntersection":
        return builtin_ray_query(l, name, arg_exprs, span)
    case "traceRay":
        return builtin_trace_ray(l, arg_exprs, span)
    case "hitObjectTraceRay",
         "hitObjectRecordMiss",
         "hitObjectRecordFromQuery",
         "hitObjectRecordEmpty",
         "hitObjectExecuteShader",
         "hitObjectIsEmpty",
         "hitObjectIsHit",
         "hitObjectIsMiss",
         "hitObjectGetIntersection":
        return builtin_hit_object(l, name, arg_exprs, span)
    case "reorderThread":
        return builtin_reorder_thread(l, arg_exprs, span)
    case "textureDimensions", "textureNumLayers", "textureNumLevels", "textureNumSamples":
        return builtin_texture_query(l, name, arg_exprs, span)
    case "textureGather", "textureGatherCompare":
        return builtin_texture_gather(l, name, arg_exprs, span)
    case "workgroupUniformLoad":
        return builtin_workgroup_uniform_load(l, arg_exprs, span)
    case "frexp":
        return builtin_frexp_modf(l, true, arg_exprs, span)
    case "modf":
        return builtin_frexp_modf(l, false, arg_exprs, span)
    case "atomicLoad",
         "atomicStore",
         "atomicAdd",
         "atomicSub",
         "atomicMax",
         "atomicMin",
         "atomicAnd",
         "atomicOr",
         "atomicXor",
         "atomicExchange",
         "atomicCompareExchangeWeak",
         "atomicStoreMin",
         "atomicStoreMax":
        return builtin_atomic(l, name, arg_exprs, span)
    }

    report(l, span, "unknown-function", "unknown function '%s'", name)
    return {}, false
}

// -----------------------------------------------------------------------------
// Simple builtins
// -----------------------------------------------------------------------------

@(private = "file")
builtin_bitcast :: proc(
    l: ^Lower,
    callee: wgsl.Ident_Template,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) != 1 {
        report(l, span, "invalid-call", "'bitcast' expects one argument")
        return {}, false
    }
    if len(callee.template_args) != 1 {
        report(l, span, "invalid-call", "'bitcast' expects one template argument")
        return {}, false
    }
    target := resolve_type_expr(l, callee.template_args[0])
    if target == INVALID_TYPE {
        return {}, false
    }
    arg, ok := eval_expr_hint(l, arg_exprs[0], target)
    if !ok {
        return {}, false
    }
    if arg.ty.abstract != .None {
        materialized, mok := materialize_abstract_default_silent(l, arg)
        if !mok {
            report(
                l,
                arg_exprs[0].span,
                "invalid-bitcast",
                "cannot materialize the operand of 'bitcast'",
            )
            return {}, false
        }
        arg = materialized
    }
    if !numeric_width(l, arg.ty.ty) || !numeric_width(l, target) {
        report(l, span, "invalid-bitcast", "'bitcast' requires numeric scalar or vector types")
        return {}, false
    }
    from_bits, _ := numeric_bit_width(l, arg.ty.ty)
    to_bits, _ := numeric_bit_width(l, target)
    if from_bits != to_bits {
        report(
            l,
            span,
            "invalid-bitcast",
            "'bitcast' requires types of equal bit width (found %d and %d bits)",
            from_bits,
            to_bits,
        )
        return {}, false
    }
    if l.const_ctx {
        if !arg.is_const {
            report(l, span, "not-constant", "bitcast operand is not a constant expression")
            return {}, false
        }
        folded, fold_ok := bitcast_const_fold(l, arg, target, span)
        if !fold_ok {
            return {}, false
        }
        return value_const(target, folded), true
    }
    arg_expr, eok := ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    result := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Bitcast{expr = arg_expr},
        ty = target,
        span = span,
    })
    return value_runtime(target, result), true
}

@(private = "file")
numeric_width :: proc(l: ^Lower, ty: ir.Type_Handle) -> bool {
    shape, ok := get_shape_info(l, ty)
    return ok && shape.kind != .Matrix && shape.scalar_kind != .Bool
}

@(private = "file")
numeric_bit_width :: proc(l: ^Lower, ty: ir.Type_Handle) -> (bits: int, ok: bool) {
    shape, shape_ok := get_shape_info(l, ty)
    if !shape_ok || shape.kind == .Matrix || shape.scalar_kind == .Bool {
        return 0, false
    }
    scalar_bits := int(ir.scalar_kind_size(shape.scalar_kind)) * 8
    if shape.kind == .Vector {
        return scalar_bits * int(shape.size), true
    }
    return scalar_bits, true
}

@(private = "file")
bitcast_scalar_bits :: proc(v: ir.Scalar_Value, kind: ir.Scalar_Kind) -> (u64, bool) {
    #partial switch kind {
    case .I32:
        x, ok := v.(i32)
        return u64(u32(x)), ok
    case .U32:
        x, ok := v.(u32)
        return u64(x), ok
    case .F32:
        x, ok := v.(f32)
        return u64(transmute(u32)x), ok
    case .F16:
        x, ok := v.(f16)
        return u64(transmute(u16)x), ok
    case .I64:
        x, ok := v.(i64)
        return u64(x), ok
    case .U64:
        x, ok := v.(u64)
        return x, ok
    case .F64:
        x, ok := v.(f64)
        return transmute(u64)x, ok
    }
    return 0, false
}

@(private = "file")
bitcast_bits_scalar :: proc(bits: u64, kind: ir.Scalar_Kind) -> (ir.Scalar_Value, bool) {
    #partial switch kind {
    case .I32:
        return i32(u32(bits)), true
    case .U32:
        return u32(bits), true
    case .F32:
        return transmute(f32)u32(bits), true
    case .F16:
        return transmute(f16)u16(bits), true
    case .I64:
        return i64(bits), true
    case .U64:
        return bits, true
    case .F64:
        return transmute(f64)bits, true
    }
    return nil, false
}

@(private = "file")
bitcast_const_fold :: proc(
    l: ^Lower,
    arg: Value,
    target_ty: ir.Type_Handle,
    span: d.Span,
) -> (
    ir.Const_Value,
    bool,
) {
    from_shape, from_ok := get_shape_info(l, arg.ty.ty)
    to_shape, to_ok := get_shape_info(l, target_ty)
    if !from_ok || !to_ok {
        report(l, span, "internal-error", "internal error: invalid bitcast constant type")
        return ir.Const_Zero{}, false
    }
    from_leaves, leaves_ok := const_leaves(l, arg.ty.ty, arg.const_val)
    if !leaves_ok || len(from_leaves) == 0 {
        report(l, span, "internal-error", "internal error: invalid bitcast constant")
        return ir.Const_Zero{}, false
    }
    from_bytes_total, _ := numeric_bit_width(l, arg.ty.ty)
    bytes := make([]u8, from_bytes_total / 8)
    src_scalar_bits := int(ir.scalar_kind_size(from_shape.scalar_kind)) * 8
    src_scalar_bytes := src_scalar_bits / 8
    offset := 0
    for leaf in from_leaves {
        bits, bits_ok := bitcast_scalar_bits(leaf, from_shape.scalar_kind)
        if !bits_ok {
            report(l, span, "internal-error", "internal error: invalid bitcast scalar")
            return ir.Const_Zero{}, false
        }
        for b in 0 ..< src_scalar_bytes {
            bytes[offset + b] = u8(bits >> u64(b * 8))
        }
        offset += src_scalar_bytes
    }
    target_count := to_shape.kind == .Vector ? int(to_shape.size) : 1
    dst_scalar_bytes := int(ir.scalar_kind_size(to_shape.scalar_kind))
    leaves := make([]ir.Scalar_Value, target_count)
    offset = 0
    for i in 0 ..< target_count {
        bits: u64 = 0
        for b in 0 ..< dst_scalar_bytes {
            bits |= u64(bytes[offset + b]) << u64(b * 8)
        }
        offset += dst_scalar_bytes
        scalar, scalar_ok := bitcast_bits_scalar(bits, to_shape.scalar_kind)
        if !scalar_ok {
            report(l, span, "internal-error", "internal error: invalid bitcast target scalar")
            return ir.Const_Zero{}, false
        }
        if ir.scalar_kind_is_float(to_shape.scalar_kind) {
            if f, f_ok := scalar_value_to_f64(scalar);
               f_ok && !const_float_representable(f, to_shape.scalar_kind, .None) {
                report(l, span, "const-eval", "bitcast produced a non-finite floating-point value")
                return ir.Const_Zero{}, false
            }
        }
        leaves[i] = scalar
    }
    if to_shape.kind == .Scalar {
        return ir.Const_Scalar{leaves[0]}, true
    }
    comps := make([]ir.Const_Value, target_count)
    for leaf, i in leaves {
        comps[i] = ir.Const_Scalar{leaf}
    }
    return ir.Const_Composite{components = comps}, true
}

@(private = "file")
builtin_select :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    if len(arg_exprs) != 3 {
        report(l, span, "invalid-call", "'select' expects three arguments")
        return {}, false
    }
    false_val, fok := eval_expr(l, arg_exprs[0])
    if !fok {
        return {}, false
    }
    true_val, tok := eval_expr(l, arg_exprs[1])
    if !tok {
        return {}, false
    }
    cond_val, cok := eval_expr(l, arg_exprs[2])
    if !cok {
        return {}, false
    }
    if value_is_void(false_val) || value_is_void(true_val) || value_is_void(cond_val) {
        report(l, span, "invalid-argument", "void expression cannot be used with 'select'")
        return {}, false
    }
    // Unify false_val and true_val.
    pair := make([]Value, 2)
    pair[0] = false_val
    pair[1] = true_val
    if !align_args_to_common(l, pair, span) {
        return {}, false
    }
    false_val = pair[0]
    true_val = pair[1]
    result_ty := false_val.ty.ty

    // Condition: bool scalar or vecN<bool>.
    cond, cmok := materialize_default(l, cond_val, arg_exprs[2].span)
    if !cmok {
        return {}, false
    }
    cond_shape, cond_shape_ok := get_shape_info(l, cond.ty.ty)
    if !cond_shape_ok ||
       (cond_shape.kind != .Scalar && cond_shape.kind != .Vector) ||
       cond_shape.scalar_kind != .Bool {
        report(
            l,
            arg_exprs[2].span,
            "invalid-argument",
            "'select' condition must be a bool scalar or vector",
        )
        return {}, false
    }
    result_shape, result_shape_ok := get_shape_info(l, result_ty)
    if !result_shape_ok {
        report(l, span, "invalid-argument", "invalid result type for 'select'")
        return {}, false
    }
    if cond_shape.kind == .Vector {
        if result_shape.kind != .Vector || result_shape.size != cond_shape.size {
            report(
                l,
                arg_exprs[2].span,
                "invalid-argument",
                "'select' condition vector size must match the value type",
            )
            return {}, false
        }
    }

    if false_val.is_const && true_val.is_const && cond.is_const {
        // Fold: choose per component.
        false_leaves, f_ok := const_leaves(l, result_ty, false_val.const_val)
        true_leaves, t_ok := const_leaves(l, result_ty, true_val.const_val)
        cond_leaves, c_ok := const_leaves(l, cond.ty.ty, cond.const_val)
        if !f_ok || !t_ok || !c_ok || len(false_leaves) != len(true_leaves) {
            return {}, false
        }
        count := len(false_leaves)
        if len(cond_leaves) == 1 && count > 1 {
            broadcast := cond_leaves[0]
            tmp := make([]ir.Scalar_Value, count)
            for i in 0 ..< count {
                tmp[i] = broadcast
            }
            cond_leaves = tmp
        }
        if len(cond_leaves) != count {
            return {}, false
        }
        out := make([]ir.Scalar_Value, count)
        for i in 0 ..< count {
            b, is_bool := cond_leaves[i].(bool)
            if !is_bool {
                return {}, false
            }
            out[i] = b ? true_leaves[i] : false_leaves[i]
        }
        if count == 1 && result_shape.kind == .Scalar {
            return value_const(result_ty, ir.Const_Scalar{out[0]}), true
        }
        consts := make([]ir.Const_Value, count)
        for leaf, i in out {
            consts[i] = ir.Const_Scalar{leaf}
        }
        return value_const(result_ty, ir.Const_Composite{components = consts}), true
    }

    f_expr, feok := ensure_expr(l, &false_val, span)
    if !feok {
        return {}, false
    }
    t_expr, teok := ensure_expr(l, &true_val, span)
    if !teok {
        return {}, false
    }
    c_expr, ceok := ensure_expr(l, &cond, span)
    if !ceok {
        return {}, false
    }
    result := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Select{condition = c_expr, accept = t_expr, reject = f_expr},
            ty = result_ty,
            span = span,
        })
    return value_runtime(result_ty, result), true
}

@(private = "file")
builtin_all_any :: proc(
    l: ^Lower,
    is_all: bool,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) != 1 {
        report(l, span, "invalid-call", "'%s' expects one argument", is_all ? "all" : "any")
        return {}, false
    }
    arg, ok := eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    arg__v3, mok := materialize_default(l, arg, arg_exprs[0].span)
    arg = arg__v3
    if !mok {
        return {}, false
    }
    shape, shape_ok := get_shape_info(l, arg.ty.ty)
    if !shape_ok ||
       shape.scalar_kind != .Bool ||
       (shape.kind != .Vector && shape.kind != .Scalar) {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a boolean scalar or vector",
            is_all ? "all" : "any",
        )
        return {}, false
    }
    if arg.is_const {
        leaves, leaves_ok := const_leaves(l, arg.ty.ty, arg.const_val)
        if !leaves_ok || len(leaves) == 0 {
            report(
                l,
                arg_exprs[0].span,
                "internal-error",
                "internal error: invalid boolean constant",
            )
            return {}, false
        }
        result := is_all
        for leaf in leaves {
            b, is_bool := leaf.(bool)
            if !is_bool {
                report(
                    l,
                    arg_exprs[0].span,
                    "internal-error",
                    "internal error: boolean constant expected",
                )
                return {}, false
            }
            if is_all {
                result = result && b
            } else {
                result = result || b
            }
        }
        return value_const(type_scalar(l, .Bool), ir.Const_Scalar{result}), true
    }
    if shape.kind == .Scalar {
        return arg, true
    }
    arg_expr, eok := ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    ty_bool := type_scalar(l, .Bool)
    expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Relational{fun = is_all ? .All : .Any, argument = arg_expr},
            ty = ty_bool,
            span = span,
        })
    return value_runtime(ty_bool, expr), true
}

@(private = "file")
builtin_array_length :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    if len(arg_exprs) != 1 {
        report(l, span, "invalid-call", "'arrayLength' expects one argument")
        return {}, false
    }
    if !require_runtime_builtin(l, "arrayLength", span) {
        return {}, false
    }
    arg, ok := eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    ptr_info, is_ptr := type_pointer_info(l, arg.ty.ty)
    if !is_ptr {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'arrayLength' expects a pointer to a runtime-sized array",
        )
        return {}, false
    }
    base_inner := ir.type_get(l.module, ptr_info.base).inner
    arr, is_arr := base_inner.(ir.Array_Type)
    if !is_arr {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'arrayLength' expects a pointer to a runtime-sized array",
        )
        return {}, false
    }
    if _, is_dynamic := arr.size.(ir.Array_Dynamic); !is_dynamic {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'arrayLength' requires a runtime-sized array",
        )
        return {}, false
    }
    arg_expr, eok := ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    ty_u32 := type_scalar(l, .U32)
    expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Array_Length{array = arg_expr},
            ty = ty_u32,
            span = span,
        })
    return value_runtime(ty_u32, expr), true
}

@(private = "file")
builtin_barrier :: proc(
    l: ^Lower,
    kind: ir.Barrier_Kind,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) != 0 {
        report(l, span, "invalid-call", "barrier builtins take no arguments")
        return {}, false
    }
    set_stage_requirements(l, compute_only = true)
    if kind == .Texture {
        require_module_feature(l, .Readonly_Readwrite_Storage_Textures, span)
    }
    if !require_runtime_builtin(l, "barrier", span) {
        return {}, false
    }
    stmt := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Barrier{kind = kind},
        span = span,
    })
    push_pending(l, stmt)
    return value_void(), true
}

@(private = "file")
subgroup_collective_for_name :: proc(
    name: string,
) -> (
    op: ir.Subgroup_Collective_Op,
    collective: ir.Collective_Operation,
    ok: bool,
) {
    switch name {
    case "subgroupAll":
        return .All, .Reduce, true
    case "subgroupAny":
        return .Any, .Reduce, true
    case "subgroupAdd":
        return .Add, .Reduce, true
    case "subgroupMul":
        return .Mul, .Reduce, true
    case "subgroupMin":
        return .Min, .Reduce, true
    case "subgroupMax":
        return .Max, .Reduce, true
    case "subgroupAnd":
        return .And, .Reduce, true
    case "subgroupOr":
        return .Or, .Reduce, true
    case "subgroupXor":
        return .Xor, .Reduce, true
    case "subgroupExclusiveAdd":
        return .Add, .Exclusive_Scan, true
    case "subgroupExclusiveMul":
        return .Mul, .Exclusive_Scan, true
    case "subgroupInclusiveAdd":
        return .Add, .Inclusive_Scan, true
    case "subgroupInclusiveMul":
        return .Mul, .Inclusive_Scan, true
    }
    return .All, .Reduce, false
}

@(private = "file")
subgroup_gather_for_name :: proc(
    name: string,
) -> (
    mode: ir.Subgroup_Gather_Mode,
    needs_index: bool,
    ok: bool,
) {
    switch name {
    case "subgroupBroadcastFirst":
        return .Broadcast_First, false, true
    case "subgroupBroadcast":
        return .Broadcast, true, true
    case "subgroupShuffle":
        return .Shuffle, true, true
    case "subgroupShuffleDown":
        return .Shuffle_Down, true, true
    case "subgroupShuffleUp":
        return .Shuffle_Up, true, true
    case "subgroupShuffleXor":
        return .Shuffle_Xor, true, true
    case "quadBroadcast":
        return .Quad_Broadcast, true, true
    case "quadSwapX":
        return .Quad_Swap_X, false, true
    case "quadSwapY":
        return .Quad_Swap_Y, false, true
    case "quadSwapDiagonal":
        return .Quad_Swap_Diagonal, false, true
    }
    return .Broadcast_First, false, false
}

@(private = "file")
subgroup_scalar_numeric_supported :: proc(kind: ir.Scalar_Kind) -> bool {
    return kind == .I32 || kind == .U32 || kind == .F32 || kind == .F16
}

@(private = "file")
value_const_int_i64 :: proc(val: Value) -> (i64, bool) {
    if !val.is_const {
        return 0, false
    }
    scalar, is_scalar := val.const_val.(ir.Const_Scalar)
    if !is_scalar {
        return 0, false
    }
    #partial switch v in scalar.value {
    case i64:
        return v, true
    case i32:
        return i64(v), true
    case u32:
        return i64(v), true
    case u64:
        if v > u64(max(i64)) {
            return max(i64), true
        }
        return i64(v), true
    }
    return 0, false
}

@(private = "file")
builtin_subgroup_collective :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    op, collective, recognized := subgroup_collective_for_name(name)
    if !recognized {
        report(l, span, "internal-error", "internal error: unknown subgroup operation '%s'", name)
        return {}, false
    }
    if len(arg_exprs) != 1 {
        report(l, span, "invalid-call", "'%s' expects one argument", name)
        return {}, false
    }
    set_stage_requirements(l, not_vertex = true)
    require_module_feature(l, .Subgroups, span)
    mark_expr_uniformity_required(l)
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    arg_val, ok := eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    arg, mok := materialize_default(l, arg_val, arg_exprs[0].span)
    if !mok {
        return {}, false
    }
    shape, shape_ok := get_shape_info(l, arg.ty.ty)
    if !shape_ok || shape.kind == .Matrix {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a scalar or vector argument",
            name,
        )
        return {}, false
    }
    if op == .All || op == .Any {
        if shape.kind != .Scalar || shape.scalar_kind != .Bool {
            report(l, arg_exprs[0].span, "invalid-argument", "'%s' expects a bool scalar", name)
            return {}, false
        }
    } else if op == .And || op == .Or || op == .Xor {
        if shape.scalar_kind != .I32 && shape.scalar_kind != .U32 {
            report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'%s' expects an integer scalar or vector argument",
                name,
            )
            return {}, false
        }
    } else if !subgroup_scalar_numeric_supported(shape.scalar_kind) {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects an i32, u32, f32 or f16 scalar or vector argument",
            name,
        )
        return {}, false
    }
    arg_expr, eok := ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    result_ty := arg.ty.ty
    expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Subgroup_Collective {
                op            = op,
                collective_op = collective,
                argument      = arg_expr,
            },
            ty = result_ty,
            span = span,
            diagnostic_subgroup = l.subgroup_mode,
        })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
builtin_subgroup_ballot :: proc(
    l: ^Lower,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) > 1 {
        report(l, span, "invalid-call", "'subgroupBallot' expects zero or one argument")
        return {}, false
    }
    set_stage_requirements(l, not_vertex = true)
    require_module_feature(l, .Subgroups, span)
    mark_expr_uniformity_required(l)
    if !require_runtime_builtin(l, "subgroupBallot", span) {
        return {}, false
    }
    predicate: Maybe(ir.Expr_Handle)
    if len(arg_exprs) == 1 {
        pred_val, ok := eval_expr(l, arg_exprs[0])
        if !ok {
            return {}, false
        }
        pred, mok := materialize_default(l, pred_val, arg_exprs[0].span)
        if !mok {
            return {}, false
        }
        shape, shape_ok := get_shape_info(l, pred.ty.ty)
        if !shape_ok || shape.kind != .Scalar || shape.scalar_kind != .Bool {
            report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'subgroupBallot' expects a bool predicate",
            )
            return {}, false
        }
        pred_expr, eok := ensure_expr(l, &pred, arg_exprs[0].span)
        if !eok {
            return {}, false
        }
        predicate = pred_expr
    }
    result_ty := type_vector(l, 4, .U32)
    expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Subgroup_Ballot{predicate = predicate},
            ty = result_ty,
            span = span,
            diagnostic_subgroup = l.subgroup_mode,
        })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
builtin_subgroup_elect :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    if len(arg_exprs) != 0 {
        report(l, span, "invalid-call", "'subgroupElect' takes no arguments")
        return {}, false
    }
    set_stage_requirements(l, not_vertex = true)
    require_module_feature(l, .Subgroups, span)
    mark_expr_uniformity_required(l)
    if !require_runtime_builtin(l, "subgroupElect", span) {
        return {}, false
    }
    result_ty := type_scalar(l, .Bool)
    expr := ir.add_expression(l.module, ir.Expression {
        kind                = ir.Expr_Subgroup_Elect{},
        ty                  = result_ty,
        span                = span,
        diagnostic_subgroup = l.subgroup_mode,
    })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
builtin_subgroup_gather :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    mode, needs_index, recognized := subgroup_gather_for_name(name)
    if !recognized {
        report(l, span, "internal-error", "internal error: unknown subgroup gather '%s'", name)
        return {}, false
    }
    expected := needs_index ? 2 : 1
    if len(arg_exprs) != expected {
        report(
            l,
            span,
            "invalid-call",
            "'%s' expects %d argument%s",
            name,
            expected,
            expected == 1 ? "" : "s",
        )
        return {}, false
    }
    set_stage_requirements(l, not_vertex = true)
    require_module_feature(l, .Subgroups, span)
    mark_expr_uniformity_required(l)
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    arg_val, ok := eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    arg, mok := materialize_default(l, arg_val, arg_exprs[0].span)
    if !mok {
        return {}, false
    }
    shape, shape_ok := get_shape_info(l, arg.ty.ty)
    if !shape_ok ||
       shape.kind == .Matrix ||
       !subgroup_scalar_numeric_supported(shape.scalar_kind) {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects an i32, u32, f32 or f16 scalar or vector value",
            name,
        )
        return {}, false
    }
    arg_expr, eok := ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    index: Maybe(ir.Expr_Handle)
    if needs_index {
        idx_val, idx_ok := eval_expr(l, arg_exprs[1])
        if !idx_ok {
            return {}, false
        }
        index_must_be_const := mode == .Broadcast || mode == .Quad_Broadcast
        index_is_const_expr := idx_val.is_const && expr_is_const_expr(l, arg_exprs[1])
        if idx_val.ty.abstract == .None {
            idx_shape, idx_shape_ok := get_shape_info(l, idx_val.ty.ty)
            if !idx_shape_ok ||
               idx_shape.kind != .Scalar ||
               (idx_shape.scalar_kind != .I32 && idx_shape.scalar_kind != .U32) {
                report(
                    l,
                    arg_exprs[1].span,
                    "invalid-argument",
                    "'%s' expects an i32 or u32 invocation index",
                    name,
                )
                return {}, false
            }
            if (mode == .Shuffle_Down || mode == .Shuffle_Up || mode == .Shuffle_Xor) &&
               idx_shape.scalar_kind != .U32 {
                report(
                    l,
                    arg_exprs[1].span,
                    "invalid-argument",
                    "'%s' expects a u32 invocation index",
                    name,
                )
                return {}, false
            }
        }
        if index_must_be_const && !index_is_const_expr {
            report(
                l,
                arg_exprs[1].span,
                "not-constant",
                "'%s' invocation index must be a constant expression",
                name,
            )
            return {}, false
        }
        if index_is_const_expr {
            int_value, int_ok := value_const_int_i64(idx_val)
            limit: i64 = mode == .Quad_Broadcast ? 4 : 128
            if !int_ok || int_value < 0 || int_value >= limit {
                report(
                    l,
                    arg_exprs[1].span,
                    "invalid-argument",
                    "'%s' invocation index must be in the range [0, %d)",
                    name,
                    limit,
                )
                return {}, false
            }
        }
        idx, idx_mok := idx_val, true
        if idx_val.ty.abstract == .Int {
            converted, cok := coerce_value(l, idx_val, type_scalar(l, .U32), arg_exprs[1].span)
            if !cok {
                return {}, false
            }
            idx = converted
        } else if index_is_const_expr && idx_val.ty.abstract == .None {
            idx_shape_pre, idx_shape_pre_ok := get_shape_info(l, idx_val.ty.ty)
            if idx_shape_pre_ok &&
               idx_shape_pre.kind == .Scalar &&
               idx_shape_pre.scalar_kind == .I32 {
                int_value, int_ok := value_const_int_i64(idx_val)
                if int_ok && int_value >= 0 && int_value <= i64(max(u32)) {
                    // Normalize a valid constant i32 invocation index to u32
                    // so backends can emit it as a constant SPIR-V operand.
                    idx = Value {
                        ty = VType{ty = type_scalar(l, .U32)},
                        is_const = true,
                        const_expr = idx_val.const_expr,
                        const_val = ir.Const_Scalar{u32(int_value)},
                    }
                }
            }
        }
        if idx.ty.abstract != .None {
            materialized, materialized_ok := materialize_default(l, idx, arg_exprs[1].span)
            if !materialized_ok {
                return {}, false
            }
            idx = materialized
        }
        if !idx_mok {
            return {}, false
        }
        idx_shape, idx_shape_ok := get_shape_info(l, idx.ty.ty)
        if !idx_shape_ok ||
           idx_shape.kind != .Scalar ||
           (idx_shape.scalar_kind != .I32 && idx_shape.scalar_kind != .U32) {
            report(
                l,
                arg_exprs[1].span,
                "invalid-argument",
                "'%s' expects an i32 or u32 invocation index",
                name,
            )
            return {}, false
        }
        idx_expr, idx_eok := ensure_expr(l, &idx, arg_exprs[1].span)
        if !idx_eok {
            return {}, false
        }
        index = idx_expr
    }
    result_ty := arg.ty.ty
    expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Subgroup_Gather {
                mode     = mode,
                argument = arg_expr,
                index    = index,
            },
            ty = result_ty,
            span = span,
            diagnostic_subgroup = l.subgroup_mode,
        })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
builtin_subgroup_barrier :: proc(
    l: ^Lower,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) != 0 {
        report(l, span, "invalid-call", "'subgroupBarrier' takes no arguments")
        return {}, false
    }
    set_stage_requirements(l, compute_only = true)
    require_module_feature(l, .Subgroups, span)
    if !require_runtime_builtin(l, "subgroupBarrier", span) {
        return {}, false
    }
    stmt := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Barrier{kind = .Subgroup},
        span = span,
    })
    push_pending(l, stmt)
    return value_void(), true
}

@(private = "file")
builtin_derivative :: proc(
    l: ^Lower,
    axis: ir.Derivative_Axis,
    control: ir.Derivative_Control,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) != 1 {
        report(l, span, "invalid-call", "derivative builtins take one argument")
        return {}, false
    }
    set_stage_requirements(l, fragment_only = true)
    mark_expr_uniformity_required(l)
    if !require_runtime_builtin(l, "derivative", span) {
        return {}, false
    }
    arg, ok := eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    if arg.ty.abstract == .Int {
        converted, cok := abstract_int_to_float(l, arg, arg_exprs[0].span)
        if !cok {
            return {}, false
        }
        arg = converted
    }
    if arg.ty.abstract != .None {
        materialized, mok := materialize_default(l, arg, arg_exprs[0].span)
        if !mok {
            return {}, false
        }
        arg = materialized
    }
    shape, shape_ok := get_shape_info(l, arg.ty.ty)
    if !shape_ok || shape.kind == .Matrix || shape.scalar_kind != .F32 {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "derivative builtins require an f32 scalar or vector",
        )
        return {}, false
    }
    arg_expr, eok := ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Derivative{axis = axis, control = control, expr = arg_expr},
            ty = arg.ty.ty,
            span = span,
            diagnostic_derivative = l.derivative_mode,
        })
    return value_runtime(arg.ty.ty, expr), true
}

// -----------------------------------------------------------------------------
// Geometric / matrix builtins
// -----------------------------------------------------------------------------

@(private = "file")
promote_abstract_args_to_float :: proc(l: ^Lower, vals: []Value, span: d.Span) -> bool {
    for &val in vals {
        if val.ty.abstract == .Int {
            converted, ok := abstract_int_to_float(l, val, span)
            if !ok {
                return false
            }
            val = converted
        }
    }
    return true
}

@(private = "file")
eval_builtin_args :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    expected: int,
    span: d.Span,
) -> (
    []Value,
    bool,
) {
    if len(arg_exprs) != expected {
        report(l, span, "invalid-call", "'%s' expects %d arguments", name, expected)
        return nil, false
    }
    vals := make([]Value, expected)
    for arg_expr, i in arg_exprs {
        val, ok := eval_expr(l, arg_expr)
        if !ok {
            return nil, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-argument",
                "void expression cannot be used as an argument",
            )
            return nil, false
        }
        vals[i] = val
    }
    return vals, true
}

@(private = "file")
packed_dot_binary_expr :: proc(
    l: ^Lower,
    op: ir.Binary_Op,
    left, right: ir.Expr_Handle,
    ty: ir.Type_Handle,
    span: d.Span,
) -> ir.Expr_Handle {
    return ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Binary{op = op, left = left, right = right},
        ty = ty,
        span = span,
    })
}

@(private = "file")
packed_dot_literal_u32 :: proc(l: ^Lower, value: u32, span: d.Span) -> ir.Expr_Handle {
    return ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Literal{value = value},
        ty = type_scalar(l, .U32),
        span = span,
    })
}

@(private = "file")
packed_dot_lane_expr :: proc(
    l: ^Lower,
    arg: ir.Expr_Handle,
    lane_index: int,
    signed: bool,
    span: d.Span,
) -> ir.Expr_Handle {
    u32_ty := type_scalar(l, .U32)
    i32_ty := type_scalar(l, .I32)
    shift := packed_dot_literal_u32(l, u32(8 * lane_index), span)
    shifted := packed_dot_binary_expr(l, .Shift_Right, arg, shift, u32_ty, span)
    mask := packed_dot_literal_u32(l, 0xFF, span)
    lane := packed_dot_binary_expr(l, .And, shifted, mask, u32_ty, span)
    if !signed {
        return lane
    }
    as_i32 := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Bitcast{expr = lane},
        ty = i32_ty,
        span = span,
    })
    shl_const := packed_dot_literal_u32(l, u32(24), span)
    shr_const := packed_dot_literal_u32(l, u32(24), span)
    left_shifted := packed_dot_binary_expr(l, .Shift_Left, as_i32, shl_const, i32_ty, span)
    return packed_dot_binary_expr(l, .Shift_Right, left_shifted, shr_const, i32_ty, span)
}

@(private = "file")
builtin_dot4_packed :: proc(
    l: ^Lower,
    signed: bool,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    name := signed ? "dot4I8Packed" : "dot4U8Packed"
    require_module_feature(l, .Packed_4x8_Integer_Dot_Product, span)
    vals, ok := eval_builtin_args(l, name, arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    u32_ty := type_scalar(l, .U32)
    for i in 0 ..< 2 {
        converted, cok := coerce_value(l, vals[i], u32_ty, arg_exprs[i].span)
        if !cok {
            report(
                l,
                arg_exprs[i].span,
                "invalid-argument",
                "'%s' expects two u32 arguments",
                name,
            )
            return {}, false
        }
        vals[i] = converted
    }
    result_ty := type_scalar(l, signed ? .I32 : .U32)
    if vals[0].is_const && vals[1].is_const {
        a_leaves, a_ok := const_leaves(l, vals[0].ty.ty, vals[0].const_val)
        b_leaves, b_ok := const_leaves(l, vals[1].ty.ty, vals[1].const_val)
        if !a_ok || !b_ok || len(a_leaves) != 1 || len(b_leaves) != 1 {
            report(l, span, "internal-error", "internal error: invalid %s constant", name)
            return {}, false
        }
        a_bits := u32(math_scalar_u64(a_leaves[0]))
        b_bits := u32(math_scalar_u64(b_leaves[0]))
        if signed {
            sum: i32 = 0
            for i in 0 ..< 4 {
                av := i32(i8(u8((a_bits >> u32(8 * i)) & 0xFF)))
                bv := i32(i8(u8((b_bits >> u32(8 * i)) & 0xFF)))
                sum += av * bv
            }
            return value_const(result_ty, ir.Const_Scalar{sum}), true
        }
        sum: u32 = 0
        for i in 0 ..< 4 {
            av := (a_bits >> u32(8 * i)) & 0xFF
            bv := (b_bits >> u32(8 * i)) & 0xFF
            sum += av * bv
        }
        return value_const(result_ty, ir.Const_Scalar{sum}), true
    }
    a_expr, a_ok := ensure_expr(l, &vals[0], arg_exprs[0].span)
    if !a_ok {
        return {}, false
    }
    b_expr, b_ok := ensure_expr(l, &vals[1], arg_exprs[1].span)
    if !b_ok {
        return {}, false
    }
    accum: ir.Expr_Handle = INVALID_EXPR
    for i in 0 ..< 4 {
        a_lane := packed_dot_lane_expr(l, a_expr, i, signed, span)
        b_lane := packed_dot_lane_expr(l, b_expr, i, signed, span)
        product := packed_dot_binary_expr(l, .Multiply, a_lane, b_lane, result_ty, span)
        if i == 0 {
            accum = product
        } else {
            accum = packed_dot_binary_expr(l, .Add, accum, product, result_ty, span)
        }
    }
    return value_runtime(result_ty, accum), true
}

@(private = "file")
packed_int_literal_expr :: proc(
    l: ^Lower,
    kind: ir.Scalar_Kind,
    value: ir.Scalar_Value,
    span: d.Span,
) -> ir.Expr_Handle {
    return ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Literal{value = value},
        ty = type_scalar(l, kind),
        span = span,
    })
}

@(private = "file")
builtin_pack4x8_int :: proc(
    l: ^Lower,
    signed: bool,
    clamp: bool,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    name: string
    if signed {
        name = clamp ? "pack4xI8Clamp" : "pack4xI8"
    } else {
        name = clamp ? "pack4xU8Clamp" : "pack4xU8"
    }
    require_module_feature(l, .Packed_4x8_Integer_Dot_Product, span)
    vals, ok := eval_builtin_args(l, name, arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    arg_val, mok := materialize_default(l, vals[0], arg_exprs[0].span)
    if !mok {
        return {}, false
    }
    kind: ir.Scalar_Kind = signed ? .I32 : .U32
    expected := type_vector(l, 4, kind)
    if arg_val.ty.ty != expected {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a vec4<%s> argument",
            name,
            ir.scalar_kind_name(kind),
        )
        return {}, false
    }
    u32_ty := type_scalar(l, .U32)
    result_ty := u32_ty
    if arg_val.is_const {
        leaves, lok := const_leaves(l, arg_val.ty.ty, arg_val.const_val)
        if !lok || len(leaves) != 4 {
            report(l, span, "internal-error", "internal error: invalid %s constant", name)
            return {}, false
        }
        packed: u32 = 0
        for leaf, i in leaves {
            byte: u32
            if signed {
                value, vok := math_scalar_signed_i64(leaf)
                if !vok {
                    report(l, span, "internal-error", "internal error: invalid %s constant", name)
                    return {}, false
                }
                if clamp {
                    value = max(i64(-128), min(i64(127), value))
                }
                byte = u32(value & 0xFF)
            } else {
                value := math_scalar_u64(leaf)
                if clamp {
                    value = min(u64(255), value)
                }
                byte = u32(value & 0xFF)
            }
            packed |= byte << u32(8 * i)
        }
        return value_const(result_ty, ir.Const_Scalar{packed}), true
    }
    arg_expr, eok := ensure_expr(l, &arg_val, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    comp_ty := type_scalar(l, kind)
    lo: ir.Expr_Handle
    hi: ir.Expr_Handle
    if clamp {
        if signed {
            lo = packed_int_literal_expr(l, .I32, i32(-128), span)
            hi = packed_int_literal_expr(l, .I32, i32(127), span)
        } else {
            lo = packed_int_literal_expr(l, .U32, u32(0), span)
            hi = packed_int_literal_expr(l, .U32, u32(255), span)
        }
    }
    accum: ir.Expr_Handle = packed_int_literal_expr(l, .U32, u32(0), span)
    mask := packed_dot_literal_u32(l, 0xFF, span)
    for i in 0 ..< 4 {
        comp := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Swizzle {
                base       = arg_expr,
                components = [4]u8{u8(i), 0, 0, 0},
                size       = 1,
            },
            ty = comp_ty,
            span = span,
        })
        bits_expr := comp
        if clamp {
            clamp_args := make([]ir.Expr_Handle, 3)
            clamp_args[0] = comp
            clamp_args[1] = lo
            clamp_args[2] = hi
            bits_expr = ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Math{fun = .Clamp, args = clamp_args},
                ty = comp_ty,
                span = span,
            })
        }
        if signed {
            bits_expr = ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Bitcast{expr = bits_expr},
                ty = u32_ty,
                span = span,
            })
        }
        byte := packed_dot_binary_expr(l, .And, bits_expr, mask, u32_ty, span)
        lane := byte
        if i != 0 {
            shift := packed_dot_literal_u32(l, u32(8 * i), span)
            lane = packed_dot_binary_expr(l, .Shift_Left, byte, shift, u32_ty, span)
        }
        accum = packed_dot_binary_expr(l, .Or, accum, lane, u32_ty, span)
    }
    return value_runtime(result_ty, accum), true
}

@(private = "file")
builtin_unpack4x8_int :: proc(
    l: ^Lower,
    signed: bool,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    name := signed ? "unpack4xI8" : "unpack4xU8"
    require_module_feature(l, .Packed_4x8_Integer_Dot_Product, span)
    vals, ok := eval_builtin_args(l, name, arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    u32_ty := type_scalar(l, .U32)
    converted, cok := coerce_value(l, vals[0], u32_ty, arg_exprs[0].span)
    if !cok {
        report(l, arg_exprs[0].span, "invalid-argument", "'%s' expects a u32 argument", name)
        return {}, false
    }
    result_kind: ir.Scalar_Kind = signed ? .I32 : .U32
    result_ty := type_vector(l, 4, result_kind)
    if converted.is_const {
        leaves, lok := const_leaves(l, u32_ty, converted.const_val)
        if !lok || len(leaves) != 1 {
            report(l, span, "internal-error", "internal error: invalid %s constant", name)
            return {}, false
        }
        bits := u32(math_scalar_u64(leaves[0]))
        comps := make([]ir.Const_Value, 4)
        for i in 0 ..< 4 {
            byte := (bits >> u32(8 * i)) & 0xFF
            if signed {
                comps[i] = ir.Const_Scalar{i32(i8(u8(byte)))}
            } else {
                comps[i] = ir.Const_Scalar{u32(byte)}
            }
        }
        return value_const(result_ty, ir.Const_Composite{components = comps}), true
    }
    arg_expr, eok := ensure_expr(l, &converted, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    lanes := make([]ir.Expr_Handle, 4)
    for i in 0 ..< 4 {
        lanes[i] = packed_dot_lane_expr(l, arg_expr, i, signed, span)
    }
    expr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Compose{components = lanes},
        ty = result_ty,
        span = span,
    })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
builtin_dot :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "dot", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    if !align_args_to_common(l, vals, span) {
        return {}, false
    }
    shape, shape_ok := get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind != .Vector || shape.scalar_kind == .Bool {
        report(l, span, "invalid-argument", "'dot' expects two numeric vectors")
        return {}, false
    }
    result_kind: ir.Scalar_Kind = shape.scalar_kind
    if vals[0].ty.abstract == .Float {
        result_kind = .F32
    }
    result_ty := type_scalar(l, result_kind)
    result_abstract := vals[0].ty.abstract
    if vals[0].is_const && vals[1].is_const {
        if ir.scalar_kind_is_float(shape.scalar_kind) || result_abstract == .Float {
            a, aok := const_float_leaves(l, vals[0], span)
            b, bok := const_float_leaves(l, vals[1], span)
            if !aok || !bok || len(a) != len(b) {
                return {}, false
            }
            sum: f64 = 0
            for i in 0 ..< len(a) {
                product := a[i] * b[i]
                if !const_float_representable(product, shape.scalar_kind, result_abstract) {
                    report(l, span, "const-eval", "'dot' product is not representable")
                    return {}, false
                }
                sum += product
                if !const_float_representable(sum, shape.scalar_kind, result_abstract) {
                    report(l, span, "const-eval", "'dot' sum is not representable")
                    return {}, false
                }
            }
            result_leaves := [1]f64{sum}
            return const_build_float_value(l, result_ty, result_leaves[:], span, result_abstract)
        }
        a_leaves, aok := const_leaves(l, vals[0].ty.ty, vals[0].const_val)
        b_leaves, bok := const_leaves(l, vals[1].ty.ty, vals[1].const_val)
        if !aok || !bok || len(a_leaves) != len(b_leaves) {
            report(l, span, "internal-error", "internal error: invalid dot constant")
            return {}, false
        }
        if result_abstract == .Int {
            sum: i64 = 0
            for i in 0 ..< len(a_leaves) {
                av, a_ok := math_scalar_signed_i64(a_leaves[i])
                bv, b_ok := math_scalar_signed_i64(b_leaves[i])
                if !a_ok || !b_ok {
                    return {}, false
                }
                prod, prod_ok := const_i64_checked(l, i128(av) * i128(bv), span)
                if !prod_ok {
                    return {}, false
                }
                sum, prod_ok = const_i64_checked(l, i128(sum) + i128(prod), span)
                if !prod_ok {
                    return {}, false
                }
            }
            return Value {
                    ty = VType{ty = result_ty, abstract = .Int},
                    is_const = true,
                    const_val = ir.Const_Scalar{sum},
                }, true
        }
        width: u64 = shape.scalar_kind == .I64 || shape.scalar_kind == .U64 ? 64 : 32
        mask: u64 = width == 64 ? 0xFFFF_FFFF_FFFF_FFFF : 0xFFFF_FFFF
        if shape.scalar_kind == .I32 || shape.scalar_kind == .I64 {
            sum: i64 = 0
            for i in 0 ..< len(a_leaves) {
                av, a_ok := math_scalar_signed_i64(a_leaves[i])
                bv, b_ok := math_scalar_signed_i64(b_leaves[i])
                if !a_ok || !b_ok {
                    return {}, false
                }
                sum += av * bv
            }
            return value_const(
                    result_ty,
                    ir.Const_Scalar{math_scalar_from_int(shape.scalar_kind, sum)},
                ),
                true
        }
        sum: u64 = 0
        for i in 0 ..< len(a_leaves) {
            sum =
                (sum +
                    (math_scalar_u64(a_leaves[i]) & mask) *
                        (math_scalar_u64(b_leaves[i]) & mask)) &
                mask
        }
        return value_const(
                result_ty,
                ir.Const_Scalar{math_scalar_from_int(shape.scalar_kind, i64(sum))},
            ),
            true
    }
    handles := make([]ir.Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return make_math_value(l, .Dot, handles, result_ty, span), true
}

@(private = "file")
builtin_cross :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "cross", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    if !promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    if !align_args_to_common(l, vals, span) {
        return {}, false
    }
    shape, shape_ok := get_shape_info(l, vals[0].ty.ty)
    if !shape_ok ||
       shape.kind != .Vector ||
       shape.size != 3 ||
       !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'cross' expects two vec3 of floating-point values")
        return {}, false
    }
    if vals[0].is_const && vals[1].is_const {
        a, aok := const_float_leaves(l, vals[0], span)
        b, bok := const_float_leaves(l, vals[1], span)
        if !aok || !bok || len(a) != 3 || len(b) != 3 {
            return {}, false
        }
        out := [3]f64 {
            a[1] * b[2] - a[2] * b[1],
            a[2] * b[0] - a[0] * b[2],
            a[0] * b[1] - a[1] * b[0],
        }
        return const_build_float_value(l, vals[0].ty.ty, out[:], span, vals[0].ty.abstract)
    }
    handles := make([]ir.Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return make_math_value(l, .Cross, handles, vals[0].ty.ty, span), true
}

@(private = "file")
builtin_length :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "length", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    if !promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    val := vals[0]
    shape, shape_ok := get_shape_info(l, val.ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'length' expects a floating-point scalar or vector")
        return {}, false
    }
    result_ty := type_scalar(l, val.ty.abstract == .Float ? .F32 : shape.scalar_kind)
    if val.is_const {
        a, aok := const_float_leaves(l, val, span)
        if !aok {
            return {}, false
        }
        if shape.kind == .Scalar {
            result_leaves := [1]f64{abs(a[0])}
            return const_build_float_value(l, result_ty, result_leaves[:], span, val.ty.abstract)
        }
        sum: f64 = 0
        for x in a {
            square := x * x
            if !const_float_representable(square, shape.scalar_kind, val.ty.abstract) {
                report(l, span, "const-eval", "'length' intermediate value is not representable")
                return {}, false
            }
            sum += square
            if !const_float_representable(sum, shape.scalar_kind, val.ty.abstract) {
                report(l, span, "const-eval", "'length' intermediate value is not representable")
                return {}, false
            }
        }
        result_leaves := [1]f64{math.sqrt(sum)}
        return const_build_float_value(l, result_ty, result_leaves[:], span, val.ty.abstract)
    }
    expr, eok := ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]ir.Expr_Handle, 1)
    handles[0] = expr
    return make_math_value(l, .Length, handles, result_ty, span), true
}

@(private = "file")
builtin_distance :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "distance", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    if !promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    if !align_args_to_common(l, vals, span) {
        return {}, false
    }
    shape, shape_ok := get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(
            l,
            span,
            "invalid-argument",
            "'distance' expects two floating-point scalars or vectors",
        )
        return {}, false
    }
    result_ty := type_scalar(l, vals[0].ty.abstract == .Float ? .F32 : shape.scalar_kind)
    if vals[0].is_const && vals[1].is_const {
        a, aok := const_float_leaves(l, vals[0], span)
        b, bok := const_float_leaves(l, vals[1], span)
        if !aok || !bok || len(a) != len(b) {
            return {}, false
        }
        if shape.kind == .Scalar {
            diff := a[0] - b[0]
            if !const_float_representable(diff, shape.scalar_kind, vals[0].ty.abstract) {
                report(l, span, "const-eval", "'distance' intermediate value is not representable")
                return {}, false
            }
            result_leaves := [1]f64{abs(diff)}
            return const_build_float_value(
                l,
                result_ty,
                result_leaves[:],
                span,
                vals[0].ty.abstract,
            )
        }
        sum: f64 = 0
        for i in 0 ..< len(a) {
            diff := a[i] - b[i]
            if !const_float_representable(diff, shape.scalar_kind, vals[0].ty.abstract) {
                report(l, span, "const-eval", "'distance' intermediate value is not representable")
                return {}, false
            }
            square := diff * diff
            if !const_float_representable(square, shape.scalar_kind, vals[0].ty.abstract) {
                report(l, span, "const-eval", "'distance' intermediate value is not representable")
                return {}, false
            }
            sum += square
            if !const_float_representable(sum, shape.scalar_kind, vals[0].ty.abstract) {
                report(l, span, "const-eval", "'distance' intermediate value is not representable")
                return {}, false
            }
        }
        result_leaves := [1]f64{math.sqrt(sum)}
        return const_build_float_value(l, result_ty, result_leaves[:], span, vals[0].ty.abstract)
    }
    handles := make([]ir.Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return make_math_value(l, .Distance, handles, result_ty, span), true
}

@(private = "file")
builtin_normalize :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "normalize", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    if !promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    val := vals[0]
    shape, shape_ok := get_shape_info(l, val.ty.ty)
    if !shape_ok || shape.kind != .Vector || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'normalize' expects a floating-point vector")
        return {}, false
    }
    if val.is_const {
        a, aok := const_float_leaves(l, val, span)
        if !aok {
            return {}, false
        }
        sum: f64 = 0
        for x in a {
            sum += x * x
        }
        norm_len := math.sqrt(sum)
        if norm_len == 0.0 {
            report(l, span, "const-eval", "'normalize' cannot normalize a zero-length vector")
            return {}, false
        }
        out := make([]f64, len(a))
        for x, i in a {
            out[i] = x / norm_len
        }
        return const_build_float_value(l, val.ty.ty, out, span, val.ty.abstract)
    }
    expr, eok := ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]ir.Expr_Handle, 1)
    handles[0] = expr
    return make_math_value(l, .Normalize, handles, val.ty.ty, span), true
}

@(private = "file")
builtin_reflect :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "reflect", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    if !promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    if !align_args_to_common(l, vals, span) {
        return {}, false
    }
    shape, shape_ok := get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind != .Vector || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'reflect' expects two floating-point vectors")
        return {}, false
    }
    if vals[0].is_const && vals[1].is_const {
        incident, iok := const_float_leaves(l, vals[0], span)
        normal, nok := const_float_leaves(l, vals[1], span)
        if !iok || !nok || len(incident) != len(normal) {
            return {}, false
        }
        dot_val: f64 = 0
        for i in 0 ..< len(incident) {
            dot_val += normal[i] * incident[i]
        }
        out := make([]f64, len(incident))
        for i in 0 ..< len(incident) {
            out[i] = incident[i] - 2.0 * dot_val * normal[i]
        }
        return const_build_float_value(l, vals[0].ty.ty, out, span, vals[0].ty.abstract)
    }
    handles := make([]ir.Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return make_math_value(l, .Reflect, handles, vals[0].ty.ty, span), true
}

@(private = "file")
builtin_refract :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "refract", arg_exprs, 3, span)
    if !ok {
        return {}, false
    }
    if !promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    pair := make([]Value, 2)
    pair[0] = vals[0]
    pair[1] = vals[1]
    if !align_args_to_common(l, pair, span) {
        return {}, false
    }
    vals[0] = pair[0]
    vals[1] = pair[1]
    shape, shape_ok := get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind != .Vector || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'refract' expects two floating-point vectors")
        return {}, false
    }
    eta := vals[2]
    if vals[0].ty.abstract == .None && eta.ty.abstract != .None {
        converted, cok := coerce_value(l, eta, type_scalar(l, shape.scalar_kind), span)
        if !cok {
            return {}, false
        }
        eta = converted
    }
    if eta.ty.ty != type_scalar(l, shape.scalar_kind) ||
       (vals[0].ty.abstract != .None && eta.ty.abstract != vals[0].ty.abstract) {
        report(
            l,
            span,
            "invalid-argument",
            "'refract' expects a scalar eta with the same element type",
        )
        return {}, false
    }
    if vals[0].is_const && vals[1].is_const && eta.is_const {
        incident, iok := const_float_leaves(l, vals[0], span)
        normal, nok := const_float_leaves(l, vals[1], span)
        eta_scalar, eok := const_leaves(l, eta.ty.ty, eta.const_val)
        if !iok || !nok || !eok || len(eta_scalar) != 1 || len(incident) != len(normal) {
            return {}, false
        }
        eta_val, eta_ok := scalar_value_to_f64(eta_scalar[0])
        if !eta_ok {
            return {}, false
        }
        dot_val: f64 = 0
        for i in 0 ..< len(incident) {
            dot_val += normal[i] * incident[i]
        }
        k := 1.0 - eta_val * eta_val * (1.0 - dot_val * dot_val)
        out := make([]f64, len(incident))
        if k < 0.0 {
            for i in 0 ..< len(out) {
                out[i] = 0.0
            }
        } else {
            scale := eta_val * dot_val + math.sqrt(k)
            for i in 0 ..< len(incident) {
                out[i] = eta_val * incident[i] - scale * normal[i]
            }
        }
        return const_build_float_value(l, vals[0].ty.ty, out, span, vals[0].ty.abstract)
    }
    handles := make([]ir.Expr_Handle, 3)
    for val, i in vals {
        v := val
        expr, eok := ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return make_math_value(l, .Refract, handles, vals[0].ty.ty, span), true
}

@(private = "file")
builtin_face_forward :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "faceForward", arg_exprs, 3, span)
    if !ok {
        return {}, false
    }
    if !promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    if !align_args_to_common(l, vals, span) {
        return {}, false
    }
    shape, shape_ok := get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind != .Vector || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'faceForward' expects three floating-point vectors")
        return {}, false
    }
    if vals[0].is_const && vals[1].is_const && vals[2].is_const {
        e1, ok1 := const_float_leaves(l, vals[0], span)
        e2, ok2 := const_float_leaves(l, vals[1], span)
        e3, ok3 := const_float_leaves(l, vals[2], span)
        if !ok1 || !ok2 || !ok3 || len(e1) != len(e2) || len(e1) != len(e3) {
            return {}, false
        }
        dot_val: f64 = 0
        for i in 0 ..< len(e2) {
            dot_val += e2[i] * e3[i]
        }
        negate := !(dot_val < 0.0)
        out := make([]f64, len(e1))
        for i in 0 ..< len(e1) {
            out[i] = negate ? -e1[i] : e1[i]
        }
        return const_build_float_value(l, vals[0].ty.ty, out, span, vals[0].ty.abstract)
    }
    handles := make([]ir.Expr_Handle, 3)
    for val, i in vals {
        v := val
        expr, eok := ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return make_math_value(l, .Face_Forward, handles, vals[0].ty.ty, span), true
}

@(private = "file")
builtin_determinant :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "determinant", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    val := vals[0]
    if val.ty.abstract == .Int {
        converted, cok := abstract_int_to_float(l, val, span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    shape, shape_ok := get_shape_info(l, val.ty.ty)
    if !shape_ok ||
       shape.kind != .Matrix ||
       shape.columns != shape.rows ||
       !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'determinant' expects a square floating-point matrix")
        return {}, false
    }
    result_ty := type_scalar(l, val.ty.abstract == .Float ? .F32 : shape.scalar_kind)
    if val.is_const {
        m, mok2 := const_float_leaves(l, val, span)
        if !mok2 {
            return {}, false
        }
        n := int(shape.columns)
        if len(m) != n * n {
            report(l, span, "internal-error", "internal error: invalid determinant constant")
            return {}, false
        }
        result_leaves := [1]f64{determinant_leaves(m, n)}
        return const_build_float_value(l, result_ty, result_leaves[:], span, val.ty.abstract)
    }
    expr, eok := ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]ir.Expr_Handle, 1)
    handles[0] = expr
    return make_math_value(l, .Determinant, handles, result_ty, span), true
}

@(private = "file")
builtin_transpose :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "transpose", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    val := vals[0]
    if val.ty.abstract == .Int {
        converted, cok := abstract_int_to_float(l, val, span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    shape, shape_ok := get_shape_info(l, val.ty.ty)
    if !shape_ok || shape.kind != .Matrix || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'transpose' expects a floating-point matrix")
        return {}, false
    }
    result_kind := val.ty.abstract == .Float ? .F32 : shape.scalar_kind
    result_ty := type_matrix(l, shape.rows, shape.columns, result_kind)
    if val.is_const {
        m, mok2 := const_float_leaves(l, val, span)
        if !mok2 {
            return {}, false
        }
        cols := int(shape.columns)
        rows := int(shape.rows)
        if len(m) != cols * rows {
            report(l, span, "internal-error", "internal error: invalid transpose constant")
            return {}, false
        }
        out := make([]f64, len(m))
        for col in 0 ..< cols {
            for row in 0 ..< rows {
                out[row * cols + col] = m[col * rows + row]
            }
        }
        return const_build_float_value(l, result_ty, out, span, val.ty.abstract)
    }
    expr, eok := ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]ir.Expr_Handle, 1)
    handles[0] = expr
    return make_math_value(l, .Transpose, handles, result_ty, span), true
}

@(private = "file")
builtin_mix :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "mix", arg_exprs, 3, span)
    if !ok {
        return {}, false
    }
    if !promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    pair := make([]Value, 2)
    pair[0] = vals[0]
    pair[1] = vals[1]
    if !align_args_to_common(l, pair, span) {
        return {}, false
    }
    vals[0] = pair[0]
    vals[1] = pair[1]
    shape, shape_ok := get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'mix' expects floating-point arguments")
        return {}, false
    }
    t_val := vals[2]
    if vals[0].ty.abstract == .None {
        if t_val.ty.abstract != .None {
            converted, cok := coerce_value(l, t_val, type_scalar(l, shape.scalar_kind), span)
            if !cok {
                return {}, false
            }
            t_val = converted
        }
    } else if t_val.ty.abstract != vals[0].ty.abstract {
        report(l, span, "invalid-argument", "'mix' arguments must have a common type")
        return {}, false
    }
    t_ok := t_val.ty.ty == vals[0].ty.ty || t_val.ty.ty == type_scalar(l, shape.scalar_kind)
    if !t_ok {
        report(
            l,
            span,
            "invalid-argument",
            "'mix' third argument must be a scalar or the same vector type",
        )
        return {}, false
    }
    vals[2] = t_val
    if vals[0].is_const && vals[1].is_const && vals[2].is_const {
        xv, xok := const_float_leaves(l, vals[0], span)
        yv, yok := const_float_leaves(l, vals[1], span)
        tv, tok := const_float_leaves(l, vals[2], span)
        if !xok || !yok || !tok || len(xv) != len(yv) || (len(tv) != 1 && len(tv) != len(xv)) {
            report(l, span, "internal-error", "internal error: invalid mix constant")
            return {}, false
        }
        out := make([]f64, len(xv))
        for i in 0 ..< len(xv) {
            t := tv[len(tv) == 1 ? 0 : i]
            out[i] = xv[i] * (1.0 - t) + yv[i] * t
        }
        return const_build_float_value(l, vals[0].ty.ty, out, span, vals[0].ty.abstract)
    }
    handles := make([]ir.Expr_Handle, 3)
    for val, i in vals {
        v := val
        expr, eok := ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return make_math_value(l, .Mix, handles, vals[0].ty.ty, span), true
}

@(private = "file")
builtin_ldexp :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "ldexp", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    x := vals[0]
    if x.ty.abstract == .Int {
        converted, cok := abstract_int_to_float(l, x, span)
        if !cok {
            return {}, false
        }
        x = converted
    }
    shape, shape_ok := get_shape_info(l, x.ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir.scalar_kind_is_float(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'ldexp' expects a floating-point value first")
        return {}, false
    }
    exp_target: ir.Type_Handle
    if shape.kind == .Vector {
        exp_target = type_vector(l, shape.size, .I32)
    } else {
        exp_target = type_scalar(l, .I32)
    }
    exp_val := vals[1]
    if exp_val.ty.abstract != .None {
        converted, cok := coerce_value(l, exp_val, exp_target, span)
        if !cok {
            return {}, false
        }
        exp_val = converted
    } else if exp_val.ty.ty != exp_target {
        report(
            l,
            span,
            "invalid-argument",
            "'ldexp' exponent must be i32 with the same shape as the value",
        )
        return {}, false
    }
    if x.is_const && exp_val.is_const {
        xv, xok := const_float_leaves(l, x, span)
        exp_leaves, eok := const_leaves(l, exp_val.ty.ty, exp_val.const_val)
        if !xok ||
           !eok ||
           len(exp_leaves) == 0 ||
           (len(exp_leaves) != 1 && len(exp_leaves) != len(xv)) {
            report(l, span, "internal-error", "internal error: invalid ldexp constant")
            return {}, false
        }
        out := make([]f64, len(xv))
        for i in 0 ..< len(xv) {
            e_val, e_ok := math_scalar_signed_i64(exp_leaves[len(exp_leaves) == 1 ? 0 : i])
            if !e_ok {
                return {}, false
            }
            out[i] = math.ldexp_f64(xv[i], int(e_val))
        }
        return const_build_float_value(l, x.ty.ty, out, span, x.ty.abstract)
    }
    x_expr, xok := ensure_expr(l, &x, span)
    if !xok {
        return {}, false
    }
    exp_expr, eok := ensure_expr(l, &exp_val, span)
    if !eok {
        return {}, false
    }
    handles := make([]ir.Expr_Handle, 2)
    handles[0] = x_expr
    handles[1] = exp_expr
    return make_math_value(l, .Ldexp, handles, x.ty.ty, span), true
}

@(private = "file")
builtin_extract_bits :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "extractBits", arg_exprs, 3, span)
    if !ok {
        return {}, false
    }
    x := vals[0]
    if x.ty.abstract != .None {
        converted, cok := coerce_value(l, x, type_scalar(l, .I32), span)
        if !cok {
            return {}, false
        }
        x = converted
    }
    shape, shape_ok := get_shape_info(l, x.ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir.scalar_kind_is_integer(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'extractBits' expects an integer value")
        return {}, false
    }
    offset_val, off_conv := coerce_value(l, vals[1], type_scalar(l, .U32), span)
    if !off_conv {
        report(l, span, "invalid-argument", "'extractBits' offset and count must be u32")
        return {}, false
    }
    count_val, cnt_conv := coerce_value(l, vals[2], type_scalar(l, .U32), span)
    if !cnt_conv {
        report(l, span, "invalid-argument", "'extractBits' offset and count must be u32")
        return {}, false
    }
    if offset_val.is_const && count_val.is_const {
        off_leaves, ook := const_leaves(l, offset_val.ty.ty, offset_val.const_val)
        cnt_leaves, cok := const_leaves(l, count_val.ty.ty, count_val.const_val)
        if !ook || !cok || len(off_leaves) != 1 || len(cnt_leaves) != 1 {
            report(l, span, "internal-error", "internal error: invalid extractBits constant")
            return {}, false
        }
        kind := shape.scalar_kind
        width := int(ir.scalar_kind_size(kind)) * 8
        off_u := u64(math_scalar_u64(off_leaves[0]))
        cnt_u := u64(math_scalar_u64(cnt_leaves[0]))
        if off_u > u64(width) || cnt_u > u64(width) || off_u + cnt_u > u64(width) {
            report(
                l,
                span,
                "const-eval",
                "'extractBits' offset + count must not exceed the bit width",
            )
            return {}, false
        }
    }
    if x.is_const && offset_val.is_const && count_val.is_const {
        x_leaves, xok := const_leaves(l, x.ty.ty, x.const_val)
        off_leaves, ook := const_leaves(l, offset_val.ty.ty, offset_val.const_val)
        cnt_leaves, cok := const_leaves(l, count_val.ty.ty, count_val.const_val)
        if !xok || !ook || !cok || len(off_leaves) != 1 || len(cnt_leaves) != 1 {
            report(l, span, "internal-error", "internal error: invalid extractBits constant")
            return {}, false
        }
        kind := shape.scalar_kind
        width := int(ir.scalar_kind_size(kind)) * 8
        width_mask: u64 = width == 64 ? ~u64(0) : (u64(1) << u64(width)) - 1
        off_u := int(math_scalar_u64(off_leaves[0]))
        cnt_u := int(math_scalar_u64(cnt_leaves[0]))
        if off_u > width {
            off_u = width
        }
        if cnt_u > width - off_u {
            cnt_u = width - off_u
        }
        out := make([]ir.Scalar_Value, len(x_leaves))
        for leaf, i in x_leaves {
            bits, bits_ok := bitcast_scalar_bits(leaf, kind)
            if !bits_ok {
                return {}, false
            }
            extracted: u64 = 0
            if cnt_u > 0 {
                shifted := (bits & width_mask) >> u64(off_u)
                mask: u64 = cnt_u == 64 ? ~u64(0) : (u64(1) << u64(cnt_u)) - 1
                extracted = shifted & mask
                if (kind == .I32 || kind == .I64) && ((extracted >> u64(cnt_u - 1)) & 1) != 0 {
                    extracted |= ~mask & width_mask
                }
            }
            scalar, scalar_ok := bitcast_bits_scalar(extracted & width_mask, kind)
            if !scalar_ok {
                return {}, false
            }
            out[i] = scalar
        }
        return const_build_scalar_leaves(l, x.ty.ty, out, span)
    }
    handles := make([]ir.Expr_Handle, 3)
    x_expr, xok := ensure_expr(l, &x, span)
    if !xok {
        return {}, false
    }
    handles[0] = x_expr
    off_expr, off_eok := ensure_expr(l, &offset_val, span)
    if !off_eok {
        return {}, false
    }
    cnt_expr, cnt_eok := ensure_expr(l, &count_val, span)
    if !cnt_eok {
        return {}, false
    }
    handles[1] = off_expr
    handles[2] = cnt_expr
    return make_math_value(l, .Extract_Bits, handles, x.ty.ty, span), true
}

@(private = "file")
builtin_insert_bits :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    vals, ok := eval_builtin_args(l, "insertBits", arg_exprs, 4, span)
    if !ok {
        return {}, false
    }
    pair := make([]Value, 2)
    pair[0] = vals[0]
    pair[1] = vals[1]
    if !align_args_to_common(l, pair, span) {
        return {}, false
    }
    x := pair[0]
    shape, shape_ok := get_shape_info(l, x.ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir.scalar_kind_is_integer(shape.scalar_kind) {
        report(l, span, "invalid-argument", "'insertBits' expects integer values")
        return {}, false
    }
    offset_val, off_conv := coerce_value(l, vals[2], type_scalar(l, .U32), span)
    if !off_conv {
        report(l, span, "invalid-argument", "'insertBits' offset and count must be u32")
        return {}, false
    }
    count_val, cnt_conv := coerce_value(l, vals[3], type_scalar(l, .U32), span)
    if !cnt_conv {
        report(l, span, "invalid-argument", "'insertBits' offset and count must be u32")
        return {}, false
    }
    if offset_val.is_const && count_val.is_const {
        off_leaves, ook := const_leaves(l, offset_val.ty.ty, offset_val.const_val)
        cnt_leaves, cok := const_leaves(l, count_val.ty.ty, count_val.const_val)
        if !ook || !cok || len(off_leaves) != 1 || len(cnt_leaves) != 1 {
            report(l, span, "internal-error", "internal error: invalid insertBits constant")
            return {}, false
        }
        kind := shape.scalar_kind
        width := int(ir.scalar_kind_size(kind)) * 8
        off_u := u64(math_scalar_u64(off_leaves[0]))
        cnt_u := u64(math_scalar_u64(cnt_leaves[0]))
        if off_u > u64(width) || cnt_u > u64(width) || off_u + cnt_u > u64(width) {
            report(
                l,
                span,
                "const-eval",
                "'insertBits' offset + count must not exceed the bit width",
            )
            return {}, false
        }
    }
    if pair[0].is_const && pair[1].is_const && offset_val.is_const && count_val.is_const {
        x_leaves, xok := const_leaves(l, pair[0].ty.ty, pair[0].const_val)
        new_leaves, nok := const_leaves(l, pair[1].ty.ty, pair[1].const_val)
        off_leaves, ook := const_leaves(l, offset_val.ty.ty, offset_val.const_val)
        cnt_leaves, cok := const_leaves(l, count_val.ty.ty, count_val.const_val)
        if !xok ||
           !nok ||
           !ook ||
           !cok ||
           len(x_leaves) != len(new_leaves) ||
           len(off_leaves) != 1 ||
           len(cnt_leaves) != 1 {
            report(l, span, "internal-error", "internal error: invalid insertBits constant")
            return {}, false
        }
        kind := shape.scalar_kind
        width := int(ir.scalar_kind_size(kind)) * 8
        width_mask: u64 = width == 64 ? ~u64(0) : (u64(1) << u64(width)) - 1
        off_u := int(math_scalar_u64(off_leaves[0]))
        cnt_u := int(math_scalar_u64(cnt_leaves[0]))
        if off_u > width {
            off_u = width
        }
        if cnt_u > width - off_u {
            cnt_u = width - off_u
        }
        out := make([]ir.Scalar_Value, len(x_leaves))
        for i in 0 ..< len(x_leaves) {
            xbits, xb_ok := bitcast_scalar_bits(x_leaves[i], kind)
            nbits, nb_ok := bitcast_scalar_bits(new_leaves[i], kind)
            if !xb_ok || !nb_ok {
                return {}, false
            }
            result := xbits
            if cnt_u > 0 {
                low_mask: u64 = cnt_u == 64 ? ~u64(0) : (u64(1) << u64(cnt_u)) - 1
                mask := (low_mask << u64(off_u)) & width_mask
                result = (xbits & ~mask) | ((nbits << u64(off_u)) & mask)
            }
            scalar, scalar_ok := bitcast_bits_scalar(result & width_mask, kind)
            if !scalar_ok {
                return {}, false
            }
            out[i] = scalar
        }
        return const_build_scalar_leaves(l, pair[0].ty.ty, out, span)
    }
    handles := make([]ir.Expr_Handle, 4)
    x_expr, xok := ensure_expr(l, &pair[0], span)
    if !xok {
        return {}, false
    }
    new_expr, nok := ensure_expr(l, &pair[1], span)
    if !nok {
        return {}, false
    }
    handles[0] = x_expr
    handles[1] = new_expr
    off_expr, off_eok := ensure_expr(l, &offset_val, span)
    if !off_eok {
        return {}, false
    }
    cnt_expr, cnt_eok := ensure_expr(l, &count_val, span)
    if !cnt_eok {
        return {}, false
    }
    handles[2] = off_expr
    handles[3] = cnt_expr
    return make_math_value(l, .Insert_Bits, handles, x.ty.ty, span), true
}

@(private = "file")
builtin_pack :: proc(
    l: ^Lower,
    fun: ir.Math_Fun,
    in_size: u8,
    _unused: int,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    vals, ok := eval_builtin_args(l, "pack", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    val := vals[0]
    val__v10, mok := materialize_default(l, val, span)
    val = val__v10
    if !mok {
        return {}, false
    }
    expected := type_vector(l, in_size, .F32)
    if val.ty.ty != expected {
        report(l, span, "invalid-argument", "pack builtin expects vec%d<f32>", in_size)
        return {}, false
    }
    result_ty := type_scalar(l, .U32)
    if val.is_const {
        leaves, lok := const_float_leaves(l, val, span)
        if !lok || len(leaves) != int(in_size) {
            return {}, false
        }
        result: u32 = 0
        #partial switch fun {
        case .Pack4x8_Snorm:
            for i in 0 ..< 4 {
                v := i64(math.round(clamp(leaves[i], -1.0, 1.0) * 127.0))
                byte := u32(u8(i32(v) & 0xFF))
                result |= byte << u32(8 * i)
            }
        case .Pack4x8_Unorm:
            for i in 0 ..< 4 {
                v := i64(math.round(clamp(leaves[i], 0.0, 1.0) * 255.0))
                byte := u32(u8(i32(v) & 0xFF))
                result |= byte << u32(8 * i)
            }
        case .Pack2x16_Snorm:
            for i in 0 ..< 2 {
                v := i64(math.round(clamp(leaves[i], -1.0, 1.0) * 32767.0))
                lane := u32(u16(i32(v) & 0xFFFF))
                result |= lane << u32(16 * i)
            }
        case .Pack2x16_Unorm:
            for i in 0 ..< 2 {
                v := i64(math.round(clamp(leaves[i], 0.0, 1.0) * 65535.0))
                lane := u32(u16(i32(v) & 0xFFFF))
                result |= lane << u32(16 * i)
            }
        case .Pack2x16_Float:
            for i in 0 ..< 2 {
                if !const_float_representable(leaves[i], .F16, .None) || abs(leaves[i]) > 65504.0 {
                    report(l, span, "const-eval", "'pack2x16float' input is out of the f16 range")
                    return {}, false
                }
                h := f16(leaves[i])
                lane := u32(transmute(u16)(h))
                result |= lane << u32(16 * i)
            }
        case:
            report(
                l,
                span,
                "not-constant",
                "pack builtin is not supported in constant expressions yet",
            )
            return {}, false
        }
        return value_const(result_ty, ir.Const_Scalar{result}), true
    }
    expr, eok := ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]ir.Expr_Handle, 1)
    handles[0] = expr
    return make_math_value(l, fun, handles, result_ty, span), true
}

@(private = "file")
builtin_unpack :: proc(
    l: ^Lower,
    fun: ir.Math_Fun,
    out_size: u8,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    vals, ok := eval_builtin_args(l, "unpack", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    val := vals[0]
    converted, cok := coerce_value(l, val, type_scalar(l, .U32), span)
    if !cok {
        report(l, span, "invalid-argument", "unpack builtin expects a u32 argument")
        return {}, false
    }
    result_ty := type_vector(l, out_size, .F32)
    if converted.is_const {
        bits_leaves, bok := const_leaves(l, converted.ty.ty, converted.const_val)
        if !bok || len(bits_leaves) != 1 {
            report(l, span, "internal-error", "internal error: invalid unpack constant")
            return {}, false
        }
        bits := u32(math_scalar_u64(bits_leaves[0]))
        out := make([]f64, int(out_size))
        #partial switch fun {
        case .Unpack4x8_Snorm:
            for i in 0 ..< 4 {
                b := u8((bits >> u32(8 * i)) & 0xFF)
                s := i8(b)
                out[i] = max(f64(s) / 127.0, -1.0)
            }
        case .Unpack4x8_Unorm:
            for i in 0 ..< 4 {
                b := (bits >> u32(8 * i)) & 0xFF
                out[i] = f64(b) / 255.0
            }
        case .Unpack2x16_Snorm:
            for i in 0 ..< 2 {
                lane := u16((bits >> u32(16 * i)) & 0xFFFF)
                s := i16(lane)
                out[i] = max(f64(s) / 32767.0, -1.0)
            }
        case .Unpack2x16_Unorm:
            for i in 0 ..< 2 {
                lane := (bits >> u32(16 * i)) & 0xFFFF
                out[i] = f64(lane) / 65535.0
            }
        case .Unpack2x16_Float:
            for i in 0 ..< 2 {
                lane := u16((bits >> u32(16 * i)) & 0xFFFF)
                h := transmute(f16)(lane)
                out[i] = f64(f32(h))
            }
        case:
            report(
                l,
                span,
                "not-constant",
                "unpack builtin is not supported in constant expressions yet",
            )
            return {}, false
        }
        return const_build_float_value(l, result_ty, out, span)
    }
    expr, eok := ensure_expr(l, &converted, span)
    if !eok {
        return {}, false
    }
    handles := make([]ir.Expr_Handle, 1)
    handles[0] = expr
    return make_math_value(l, fun, handles, result_ty, span), true
}

// -----------------------------------------------------------------------------
// Texture builtins
// -----------------------------------------------------------------------------

@(private = "file")
image_from_value :: proc(
    l: ^Lower,
    val: Value,
    span: d.Span,
    what: string,
) -> (
    image: ir.Image_Type,
    ty: ir.Type_Handle,
    ok: bool,
) {
    if val.ty.abstract != .None || !type_is_image(l, val.ty.ty) {
        report(l, span, "invalid-argument", "%s must be a texture", what)
        return {}, INVALID_TYPE, false
    }
    t := ir.type_get(l.module, val.ty.ty)
    image = t.inner.(ir.Image_Type)
    return image, val.ty.ty, true
}

@(private = "file")
sampler_from_value :: proc(l: ^Lower, val: Value, span: d.Span, expect_comparison: bool) -> bool {
    if val.ty.abstract != .None || !type_is_sampler(l, val.ty.ty) {
        report(l, span, "invalid-argument", "expected a sampler argument")
        return false
    }
    t := ir.type_get(l.module, val.ty.ty)
    sampler := t.inner.(ir.Sampler_Type)
    if sampler.comparison != expect_comparison {
        if expect_comparison {
            report(l, span, "invalid-argument", "expected a sampler_comparison")
        } else {
            report(l, span, "invalid-argument", "expected a non-comparison sampler")
        }
        return false
    }
    return true
}

@(private = "file")
coerce_float_scalar :: proc(l: ^Lower, val_in: Value, span: d.Span) -> (Value, bool) {
    val := val_in
    if val.ty.abstract != .None {
        converted, cok := coerce_value(l, val, type_scalar(l, .F32), span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    if val.ty.ty != type_scalar(l, .F32) {
        report(l, span, "type-mismatch", "expected an f32 scalar")
        return {}, false
    }
    return val, true
}

@(private = "file")
coerce_int_scalar :: proc(l: ^Lower, val_in: Value, span: d.Span) -> (Value, bool) {
    val := val_in
    if val.ty.abstract != .None {
        converted, cok := coerce_value(l, val, type_scalar(l, .I32), span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    shape, shape_ok := get_shape_info(l, val.ty.ty)
    if !shape_ok || shape.kind != .Scalar || !ir.scalar_kind_is_integer(shape.scalar_kind) {
        report(l, span, "type-mismatch", "expected an integer scalar")
        return {}, false
    }
    return val, true
}

@(private = "file")
sample_coord_type :: proc(l: ^Lower, dim: ir.Image_Dimension) -> (ir.Type_Handle, bool) {
    #partial switch dim {
    case .D1:
        return type_scalar(l, .F32), true
    case .D2, .D2_Array:
        return type_vector(l, 2, .F32), true
    case .D3, .Cube, .Cube_Array:
        return type_vector(l, 3, .F32), true
    }
    return INVALID_TYPE, false
}

@(private = "file")
coord_vector_size :: proc(dim: ir.Image_Dimension) -> (size: u8, ok: bool) {
    // Number of integer coordinate components for textureLoad/Store.
    #partial switch dim {
    case .D1:
        return 1, true
    case .D2, .D2_Array, .D2_Multisampled:
        return 2, true
    case .D3, .Cube, .Cube_Array:
        return 3, true
    }
    return 0, false
}

@(private = "file")
coords_typed :: proc(l: ^Lower, val_in: Value, size: u8, span: d.Span) -> (Value, bool) {
    val := val_in
    if val.ty.abstract != .None {
        target := size == 1 ? type_scalar(l, .I32) : type_vector(l, size, .I32)
        converted, cok := coerce_value(l, val, target, span)
        if !cok {
            report(l, span, "type-mismatch", "texture coordinates must be integers")
            return {}, false
        }
        val = converted
    }
    shape, shape_ok := get_shape_info(l, val.ty.ty)
    if !shape_ok || !ir.scalar_kind_is_integer(shape.scalar_kind) {
        report(l, span, "type-mismatch", "texture coordinates must be integers")
        return {}, false
    }
    if size == 1 {
        if shape.kind != .Scalar {
            report(l, span, "type-mismatch", "texture coordinate must be a scalar for 1D textures")
            return {}, false
        }
    } else if shape.kind != .Vector || shape.size != size {
        report(l, span, "type-mismatch", "texture coordinate vector has the wrong size")
        return {}, false
    }
    return val, true
}

@(private = "file")
texture_result_type :: proc(l: ^Lower, image: ir.Image_Type) -> ir.Type_Handle {
    #partial switch image.class {
    case .Depth:
        return type_scalar(l, .F32)
    case:
        return type_vector(l, 4, image.scalar)
    }
}

@(private = "file")
image_is_array :: proc(image: ir.Image_Type) -> bool {
    return image.dimension == .D2_Array || image.dimension == .Cube_Array
}

@(private = "file")
builtin_texture_sample :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    is_compare := name == "textureSampleCompare" || name == "textureSampleCompareLevel"
    is_base_clamp := name == "textureSampleBaseClampToEdge"
    if name == "textureSample" || name == "textureSampleBias" || name == "textureSampleCompare" {
        set_stage_requirements(l, fragment_only = true)
        mark_expr_uniformity_required(l)
    }

    if len(arg_exprs) < 3 {
        report(l, span, "invalid-call", "'%s' expects at least three arguments", name)
        return {}, false
    }
    if is_base_clamp && len(arg_exprs) != 3 {
        report(l, span, "invalid-call", "'%s' expects three arguments", name)
        return {}, false
    }

    image_val, image_ok := eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    if is_base_clamp {
        supported :=
            image.class == .External ||
            (image.class == .Sampled && image.dimension == .D2 && image.scalar == .F32)
        if !supported {
            report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'%s' requires a texture_2d<f32> or texture_external",
                name,
            )
            return {}, false
        }
    } else if image.class != .Sampled && image.class != .Depth {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' requires a sampled or depth texture",
            name,
        )
        return {}, false
    }
    if image.class == .Depth &&
       name != "textureSampleLevel" &&
       name != "textureSample" &&
       name != "textureSampleBias" &&
       name != "textureSampleGrad" &&
       !is_compare {
        report(l, span, "invalid-argument", "invalid texture function for a depth texture")
        return {}, false
    }
    if is_compare && image.class != .Depth {
        report(l, arg_exprs[0].span, "invalid-argument", "'%s' requires a depth texture", name)
        return {}, false
    }

    sampler_val, sampler_ok := eval_expr(l, arg_exprs[1])
    if !sampler_ok {
        return {}, false
    }
    if !sampler_from_value(l, sampler_val, arg_exprs[1].span, is_compare) {
        return {}, false
    }
    image_expr, image_eok := ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }
    sampler_expr, sampler_eok := ensure_expr(l, &sampler_val, arg_exprs[1].span)
    if !sampler_eok {
        return {}, false
    }

    coord_target, coord_ok := sample_coord_type(l, image.dimension)
    if !coord_ok {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' does not support this texture dimension",
            name,
        )
        return {}, false
    }
    coords, c_ok := eval_expr(l, arg_exprs[2])
    if !c_ok {
        return {}, false
    }
    coords__v11, c_conv := coerce_value(l, coords, coord_target, arg_exprs[2].span)
    coords = coords__v11
    if !c_conv {
        report(
            l,
            arg_exprs[2].span,
            "type-mismatch",
            "texture coordinates must be %s",
            ir.type_name(l.module, coord_target),
        )
        return {}, false
    }
    coord_expr, coord_eok := ensure_expr(l, &coords, arg_exprs[2].span)
    if !coord_eok {
        return {}, false
    }

    arg_index := 3
    array_index: Maybe(ir.Expr_Handle)
    if image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            report(l, span, "invalid-call", "'%s' requires an array index argument", name)
            return {}, false
        }
        ai_val, ai_ok := eval_expr(l, arg_exprs[arg_index])
        if !ai_ok {
            return {}, false
        }
        ai_val__v12, ai_conv := coerce_int_scalar(l, ai_val, arg_exprs[arg_index].span)
        ai_val = ai_val__v12
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }

    level: ir.Sample_Level = ir.Sample_Auto{}
    depth_ref: Maybe(ir.Expr_Handle)

    if is_base_clamp {
        level = ir.Sample_Base_Clamp{}
    } else if is_compare {
        if arg_index >= len(arg_exprs) {
            report(l, span, "invalid-call", "'%s' requires a depth reference argument", name)
            return {}, false
        }
        ref_val, ref_ok := eval_expr(l, arg_exprs[arg_index])
        if !ref_ok {
            return {}, false
        }
        ref_val__v13, ref_conv := coerce_float_scalar(l, ref_val, arg_exprs[arg_index].span)
        ref_val = ref_val__v13
        if !ref_conv {
            return {}, false
        }
        ref_expr, ref_eok := ensure_expr(l, &ref_val, arg_exprs[arg_index].span)
        if !ref_eok {
            return {}, false
        }
        depth_ref = ref_expr
        arg_index += 1
    }

    if name == "textureSampleLevel" {
        if arg_index >= len(arg_exprs) {
            report(l, span, "invalid-call", "'%s' requires a level argument", name)
            return {}, false
        }
        lvl_val, lvl_ok := eval_expr(l, arg_exprs[arg_index])
        if !lvl_ok {
            return {}, false
        }
        if image.class == .Depth {
            lvl_val, lvl_ok = coerce_int_scalar(l, lvl_val, arg_exprs[arg_index].span)
        } else {
            lvl_val, lvl_ok = coerce_float_scalar(l, lvl_val, arg_exprs[arg_index].span)
        }
        if !lvl_ok {
            return {}, false
        }
        lvl_expr, lvl_eok := ensure_expr(l, &lvl_val, arg_exprs[arg_index].span)
        if !lvl_eok {
            return {}, false
        }
        level = ir.Sample_Exact {
            expr = lvl_expr,
        }
        arg_index += 1
    } else if name == "textureSampleCompareLevel" {
        level = ir.Sample_Zero{}
    } else if name == "textureSampleBias" {
        if arg_index >= len(arg_exprs) {
            report(l, span, "invalid-call", "'%s' requires a bias argument", name)
            return {}, false
        }
        bias_val, bias_ok := eval_expr(l, arg_exprs[arg_index])
        if !bias_ok {
            return {}, false
        }
        bias_val__v14, bias_conv := coerce_float_scalar(l, bias_val, arg_exprs[arg_index].span)
        bias_val = bias_val__v14
        if !bias_conv {
            return {}, false
        }
        bias_expr, bias_eok := ensure_expr(l, &bias_val, arg_exprs[arg_index].span)
        if !bias_eok {
            return {}, false
        }
        level = ir.Sample_Bias {
            expr = bias_expr,
        }
        arg_index += 1
    } else if name == "textureSampleGrad" {
        if arg_index + 1 >= len(arg_exprs) {
            report(l, span, "invalid-call", "'%s' requires dx and dy arguments", name)
            return {}, false
        }
        dx_val, dx_ok := eval_expr(l, arg_exprs[arg_index])
        if !dx_ok {
            return {}, false
        }
        dx_val__v15, dx_conv := coerce_value(l, dx_val, coord_target, arg_exprs[arg_index].span)
        dx_val = dx_val__v15
        if !dx_conv {
            return {}, false
        }
        dx_expr, dx_eok := ensure_expr(l, &dx_val, arg_exprs[arg_index].span)
        if !dx_eok {
            return {}, false
        }
        dy_val, dy_ok := eval_expr(l, arg_exprs[arg_index + 1])
        if !dy_ok {
            return {}, false
        }
        dy_val__v16, dy_conv := coerce_value(
            l,
            dy_val,
            coord_target,
            arg_exprs[arg_index + 1].span,
        )
        dy_val = dy_val__v16
        if !dy_conv {
            return {}, false
        }
        dy_expr, dy_eok := ensure_expr(l, &dy_val, arg_exprs[arg_index + 1].span)
        if !dy_eok {
            return {}, false
        }
        level = ir.Sample_Gradient {
            dx = dx_expr,
            dy = dy_expr,
        }
        arg_index += 2
    }

    offset: Maybe(ir.Expr_Handle)
    if arg_index < len(arg_exprs) {
        #partial switch image.dimension {
        case .Cube, .Cube_Array:
            report(
                l,
                arg_exprs[arg_index].span,
                "invalid-argument",
                "'%s' does not accept an offset for this texture dimension",
                name,
            )
            return {}, false
        }
        off_val, off_ok := eval_expr(l, arg_exprs[arg_index])
        if !off_ok {
            return {}, false
        }
        off_target: ir.Type_Handle
        #partial switch image.dimension {
        case .D1:
            off_target = type_scalar(l, .I32)
        case .D3:
            off_target = type_vector(l, 3, .I32)
        case:
            off_target = type_vector(l, 2, .I32)
        }
        if off_val.ty.abstract != .None {
            converted, conv_ok := coerce_value(l, off_val, off_target, arg_exprs[arg_index].span)
            if !conv_ok {
                return {}, false
            }
            off_val = converted
        }
        if off_val.ty.ty != off_target {
            report(
                l,
                arg_exprs[arg_index].span,
                "type-mismatch",
                "offset must be %s",
                ir.type_name(l.module, off_target),
            )
            return {}, false
        }
        off_expr, off_eok := ensure_expr(l, &off_val, arg_exprs[arg_index].span)
        if !off_eok {
            return {}, false
        }
        offset = off_expr
        arg_index += 1
    }
    if arg_index != len(arg_exprs) {
        report(l, span, "invalid-call", "too many arguments to '%s'", name)
        return {}, false
    }

    result_ty := texture_result_type(l, image)
    expr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Image_Sample {
            image       = image_expr,
            sampler     = sampler_expr,
            coordinate  = coord_expr,
            array_index = array_index,
            offset      = offset,
            level       = level,
            depth_ref   = depth_ref,
        },
        ty = result_ty,
        span = span,
        diagnostic_derivative = l.derivative_mode,
    })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
builtin_texture_load :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    if !require_runtime_builtin(l, "textureLoad", span) {
        return {}, false
    }
    if len(arg_exprs) < 2 {
        report(l, span, "invalid-call", "'textureLoad' expects at least two arguments")
        return {}, false
    }
    image_val, image_ok := eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    if image.class == .Storage && image.access != .Read {
        set_stage_requirements(l, not_vertex = true)
    }
    if image.class == .Storage && image.access == .Atomic {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureLoad' cannot be used with an atomic storage texture",
        )
        return {}, false
    }
    if image.class == .Depth && image.dimension == .Cube {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureLoad' does not support this texture type",
        )
        return {}, false
    }
    size, size_ok := coord_vector_size(image.dimension)
    if !size_ok {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureLoad' does not support this texture dimension",
        )
        return {}, false
    }
    image_expr, image_eok := ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }

    coord_val, coord_ok := eval_expr(l, arg_exprs[1])
    if !coord_ok {
        return {}, false
    }
    coord_val__v17, coord_conv := coords_typed(l, coord_val, size, arg_exprs[1].span)
    coord_val = coord_val__v17
    if !coord_conv {
        return {}, false
    }
    coord_expr, coord_eok := ensure_expr(l, &coord_val, arg_exprs[1].span)
    if !coord_eok {
        return {}, false
    }

    arg_index := 2
    array_index: Maybe(ir.Expr_Handle)
    level: Maybe(ir.Expr_Handle)
    sample_index: Maybe(ir.Expr_Handle)

    is_multisampled := image.dimension == .D2_Multisampled
    if image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            report(l, span, "invalid-call", "'textureLoad' requires an array index argument")
            return {}, false
        }
        ai_val, ai_ok := eval_expr(l, arg_exprs[arg_index])
        if !ai_ok {
            return {}, false
        }
        ai_val__v18, ai_conv := coerce_int_scalar(l, ai_val, arg_exprs[arg_index].span)
        ai_val = ai_val__v18
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }

    if image.class != .Storage && image.class != .External {
        if arg_index >= len(arg_exprs) {
            report(
                l,
                span,
                "invalid-call",
                "'textureLoad' requires a %s argument",
                is_multisampled ? "sample index" : "level",
            )
            return {}, false
        }
        extra_val, extra_ok := eval_expr(l, arg_exprs[arg_index])
        if !extra_ok {
            return {}, false
        }
        extra_val__v19, extra_conv := coerce_int_scalar(l, extra_val, arg_exprs[arg_index].span)
        extra_val = extra_val__v19
        if !extra_conv {
            return {}, false
        }
        extra_expr, extra_eok := ensure_expr(l, &extra_val, arg_exprs[arg_index].span)
        if !extra_eok {
            return {}, false
        }
        if is_multisampled {
            sample_index = extra_expr
        } else {
            level = extra_expr
        }
        arg_index += 1
    }

    if arg_index != len(arg_exprs) {
        report(l, span, "invalid-call", "too many arguments to 'textureLoad'")
        return {}, false
    }

    result_ty := texture_result_type(l, image)
    expr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Image_Load {
            image        = image_expr,
            coordinate   = coord_expr,
            array_index  = array_index,
            level        = level,
            sample_index = sample_index,
            depth_ref    = nil,
        },
        ty = result_ty,
        span = span,
    })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
builtin_texture_store :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    if !require_runtime_builtin(l, "textureStore", span) {
        return {}, false
    }
    if len(arg_exprs) < 3 {
        report(l, span, "invalid-call", "'textureStore' expects at least three arguments")
        return {}, false
    }
    set_stage_requirements(l, not_vertex = true)
    image_val, image_ok := eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    if image.class != .Storage {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureStore' requires a storage texture",
        )
        return {}, false
    }
    if image.access == .Read {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureStore' requires a writable storage texture",
        )
        return {}, false
    }
    if image.access == .Atomic {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureStore' cannot be used with an atomic storage texture",
        )
        return {}, false
    }
    size, size_ok := coord_vector_size(image.dimension)
    if !size_ok {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureStore' does not support this texture dimension",
        )
        return {}, false
    }
    image_expr, image_eok := ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }

    coord_val, coord_ok := eval_expr(l, arg_exprs[1])
    if !coord_ok {
        return {}, false
    }
    coord_val__v20, coord_conv := coords_typed(l, coord_val, size, arg_exprs[1].span)
    coord_val = coord_val__v20
    if !coord_conv {
        return {}, false
    }
    coord_expr, coord_eok := ensure_expr(l, &coord_val, arg_exprs[1].span)
    if !coord_eok {
        return {}, false
    }

    arg_index := 2
    array_index: Maybe(ir.Expr_Handle)
    if image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            report(l, span, "invalid-call", "'textureStore' requires an array index argument")
            return {}, false
        }
        ai_val, ai_ok := eval_expr(l, arg_exprs[arg_index])
        if !ai_ok {
            return {}, false
        }
        ai_val__v21, ai_conv := coerce_int_scalar(l, ai_val, arg_exprs[arg_index].span)
        ai_val = ai_val__v21
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }
    if arg_index >= len(arg_exprs) || arg_index + 1 != len(arg_exprs) {
        report(l, span, "invalid-call", "'textureStore' requires a value argument")
        return {}, false
    }
    value_val, value_ok := eval_expr(l, arg_exprs[arg_index])
    if !value_ok {
        return {}, false
    }
    value_target := type_vector(l, 4, image.scalar)
    value_val__v22, value_conv := coerce_value(
        l,
        value_val,
        value_target,
        arg_exprs[arg_index].span,
    )
    value_val = value_val__v22
    if !value_conv {
        report(
            l,
            span,
            "type-mismatch",
            "textureStore value must be %s",
            ir.type_name(l.module, value_target),
        )
        return {}, false
    }
    value_expr, value_eok := ensure_expr(l, &value_val, arg_exprs[arg_index].span)
    if !value_eok {
        return {}, false
    }

    stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Image_Store {
                image       = image_expr,
                coordinate  = coord_expr,
                array_index = array_index,
                value       = value_expr,
            },
            span = span,
        })
    push_pending(l, stmt)
    return value_void(), true
}

@(private = "file")
builtin_texture_atomic :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    if len(arg_exprs) < 3 {
        report(l, span, "invalid-call", "'%s' expects at least three arguments", name)
        return {}, false
    }
    set_stage_requirements(l, not_vertex = true)
    image_val, image_ok := eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    if image.class != .Storage || image.access != .Atomic {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' requires a storage texture with atomic access",
            name,
        )
        return {}, false
    }
    size, size_ok := coord_vector_size(image.dimension)
    if !size_ok {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' does not support this texture dimension",
            name,
        )
        return {}, false
    }
    image_expr, image_eok := ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }
    coord_val, coord_ok := eval_expr(l, arg_exprs[1])
    if !coord_ok {
        return {}, false
    }
    coord_val_conv, coord_conv := coords_typed(l, coord_val, size, arg_exprs[1].span)
    coord_val = coord_val_conv
    if !coord_conv {
        return {}, false
    }
    coord_expr, coord_eok := ensure_expr(l, &coord_val, arg_exprs[1].span)
    if !coord_eok {
        return {}, false
    }
    arg_index := 2
    array_index: Maybe(ir.Expr_Handle)
    if image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            report(l, span, "invalid-call", "'%s' requires an array index argument", name)
            return {}, false
        }
        ai_val, ai_ok := eval_expr(l, arg_exprs[arg_index])
        if !ai_ok {
            return {}, false
        }
        ai_val_conv, ai_conv := coerce_int_scalar(l, ai_val, arg_exprs[arg_index].span)
        ai_val = ai_val_conv
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }
    if arg_index >= len(arg_exprs) || arg_index + 1 != len(arg_exprs) {
        report(l, span, "invalid-call", "'%s' requires a value argument", name)
        return {}, false
    }
    value_val, value_ok := eval_expr(l, arg_exprs[arg_index])
    if !value_ok {
        return {}, false
    }
    value_target := type_scalar(l, image.scalar)
    value_val_conv, value_conv := coerce_value(
        l,
        value_val,
        value_target,
        arg_exprs[arg_index].span,
    )
    value_val = value_val_conv
    if !value_conv {
        report(
            l,
            arg_exprs[arg_index].span,
            "type-mismatch",
            "%s value must be %s",
            name,
            ir.type_name(l.module, value_target),
        )
        return {}, false
    }
    value_expr, value_eok := ensure_expr(l, &value_val, arg_exprs[arg_index].span)
    if !value_eok {
        return {}, false
    }
    fun: ir.Atomic_Fun
    switch name {
    case "textureAtomicMin":
        fun = .Min
    case "textureAtomicMax":
        fun = .Max
    case "textureAtomicAdd":
        fun = .Add
    case "textureAtomicAnd":
        fun = .And
    case "textureAtomicOr":
        fun = .Or
    case "textureAtomicXor":
        fun = .Xor
    case:
        report(l, span, "internal-error", "internal error: unknown texture atomic '%s'", name)
        return {}, false
    }
    stmt := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Image_Atomic {
            image       = image_expr,
            coordinate  = coord_expr,
            array_index = array_index,
            fun         = fun,
            value       = value_expr,
        },
        span = span,
    })
    push_pending(l, stmt)
    return value_void(), true
}

@(private = "file")
builtin_debug_printf :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    if len(arg_exprs) < 1 {
        report(l, span, "invalid-call", "'debugPrintf' expects at least one argument")
        return {}, false
    }
    require_module_feature(l, .Debug_Printf, span)
    if !require_runtime_builtin(l, "debugPrintf", span) {
        return {}, false
    }
    format_literal, is_literal := arg_exprs[0].kind.(wgsl.Expr_Literal)
    if !is_literal || !format_literal.is_string {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'debugPrintf' first argument must be a string literal",
        )
        return {}, false
    }
    format := format_literal.string_value
    if len(format) >= 2 && format[0] == '"' && format[len(format) - 1] == '"' {
        format = format[1:len(format) - 1]
    }
    args := make([]ir.Expr_Handle, len(arg_exprs) - 1)
    for arg_expr, i in arg_exprs[1:] {
        val, ok := eval_expr(l, arg_expr)
        if !ok {
            return {}, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-argument",
                "void expression cannot be passed as an argument",
            )
            return {}, false
        }
        expr, eok := ensure_expr(l, &val, arg_expr.span)
        if !eok {
            return {}, false
        }
        args[i] = expr
    }
    stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Debug_Printf {
                format = strings.clone(format, l.module.allocator),
                args   = args,
            },
            span = span,
        })
    push_pending(l, stmt)
    return value_void(), true
}

@(private = "file")
coop_matrix_type_info :: proc(
    l: ^Lower,
    ty: ir.Type_Handle,
) -> (
    info: ir.Cooperative_Matrix_Type,
    ok: bool,
) {
    if ty == INVALID_TYPE {
        return {}, false
    }
    info, ok = ir.type_get(l.module, ty).inner.(ir.Cooperative_Matrix_Type)
    return
}

@(private = "file")
coop_data_pointer :: proc(
    l: ^Lower,
    arg_expr: ^wgsl.Expr,
    expected_scalar: ir.Scalar_Kind,
    require_write: bool,
    span: d.Span,
) -> (
    ir.Expr_Handle,
    bool,
) {
    val, ok := eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    info, is_ptr := type_pointer_info(l, val.ty.ty)
    if !is_ptr {
        report(
            l,
            span,
            "invalid-argument",
            "cooperative matrix operation expects a pointer to scalar memory",
        )
        return INVALID_EXPR, false
    }
    base, is_scalar := ir.type_get(l.module, info.base).inner.(ir.Scalar_Type)
    if !is_scalar || base.kind != expected_scalar {
        report(
            l,
            span,
            "invalid-argument",
            "pointer element type must be %s to match the cooperative matrix element type",
            ir.scalar_kind_name(expected_scalar),
        )
        return INVALID_EXPR, false
    }
    if require_write && info.access == .Read {
        report(l, span, "read-only", "cooperative matrix store requires a writable pointer")
        return INVALID_EXPR, false
    }
    pe, eok := ensure_expr(l, &val, span)
    if !eok {
        return INVALID_EXPR, false
    }
    return pe, true
}

@(private = "file")
coop_stride_expr :: proc(
    l: ^Lower,
    coop: ir.Cooperative_Matrix_Type,
    row_major: bool,
    arg_expr: Maybe(^wgsl.Expr),
    span: d.Span,
) -> (
    ir.Expr_Handle,
    bool,
) {
    stride_ty := type_scalar(l, .U32)
    if arg_expr_expr, has_arg := arg_expr.?; has_arg {
        val, ok := eval_expr(l, arg_expr_expr)
        if !ok {
            return INVALID_EXPR, false
        }
        coerced, cok := coerce_value(l, val, stride_ty, arg_expr_expr.span)
        if !cok {
            return INVALID_EXPR, false
        }
        ex, eok := ensure_expr(l, &coerced, arg_expr_expr.span)
        if !eok {
            return INVALID_EXPR, false
        }
        return ex, true
    }
    stride: u32 = row_major ? u32(coop.columns) : u32(coop.rows)
    val := value_const(stride_ty, ir.Const_Scalar{stride})
    ex, eok := ensure_expr(l, &val, span)
    if !eok {
        return INVALID_EXPR, false
    }
    return ex, true
}

@(private = "file")
builtin_coop_load :: proc(
    l: ^Lower,
    callee: wgsl.Ident_Template,
    row_major: bool,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    require_module_feature(l, .Cooperative_Matrix, span)
    if !require_runtime_builtin(l, callee.name, span) {
        return {}, false
    }
    set_stage_requirements(l, compute_only = true)
    if len(callee.template_args) != 1 {
        report(l, span, "invalid-call", "'%s' expects one template argument", callee.name)
        return {}, false
    }
    if len(arg_exprs) != 1 && len(arg_exprs) != 2 {
        report(l, span, "invalid-call", "'%s' expects one or two arguments", callee.name)
        return {}, false
    }
    result_ty := resolve_type_expr(l, callee.template_args[0])
    if result_ty == INVALID_TYPE {
        return {}, false
    }
    coop, is_matrix := coop_matrix_type_info(l, result_ty)
    if !is_matrix {
        report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "cooperative load template argument must be a cooperative matrix type",
        )
        return {}, false
    }
    pointer, pok := coop_data_pointer(l, arg_exprs[0], coop.scalar, false, arg_exprs[0].span)
    if !pok {
        return {}, false
    }
    stride_arg: Maybe(^wgsl.Expr)
    if len(arg_exprs) == 2 {
        stride_arg = arg_exprs[1]
    }
    stride, sok := coop_stride_expr(l, coop, row_major, stride_arg, span)
    if !sok {
        return {}, false
    }
    expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Cooperative_Load {
                pointer   = pointer,
                stride    = stride,
                row_major = row_major,
            },
            ty = result_ty,
            span = span,
        })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
builtin_coop_store :: proc(
    l: ^Lower,
    row_major: bool,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    require_module_feature(l, .Cooperative_Matrix, span)
    if !require_runtime_builtin(l, row_major ? "coopStoreT" : "coopStore", span) {
        return {}, false
    }
    set_stage_requirements(l, compute_only = true)
    if len(arg_exprs) != 2 && len(arg_exprs) != 3 {
        report(
            l,
            span,
            "invalid-call",
            "'%s' expects two or three arguments",
            row_major ? "coopStoreT" : "coopStore",
        )
        return {}, false
    }
    target_val, tok := eval_expr(l, arg_exprs[0])
    if !tok {
        return {}, false
    }
    coop, is_matrix := coop_matrix_type_info(l, target_val.ty.ty)
    if !is_matrix {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a cooperative matrix value as its first argument",
            row_major ? "coopStoreT" : "coopStore",
        )
        return {}, false
    }
    target, tex := ensure_expr(l, &target_val, arg_exprs[0].span)
    if !tex {
        return {}, false
    }
    pointer, pok := coop_data_pointer(l, arg_exprs[1], coop.scalar, true, arg_exprs[1].span)
    if !pok {
        return {}, false
    }
    stride_arg: Maybe(^wgsl.Expr)
    if len(arg_exprs) == 3 {
        stride_arg = arg_exprs[2]
    }
    stride, sok := coop_stride_expr(l, coop, row_major, stride_arg, span)
    if !sok {
        return {}, false
    }
    stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Cooperative_Store {
                target    = target,
                pointer   = pointer,
                stride    = stride,
                row_major = row_major,
            },
            span = span,
        })
    push_pending(l, stmt)
    return value_void(), true
}

@(private = "file")
builtin_coop_multiply_add :: proc(
    l: ^Lower,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    require_module_feature(l, .Cooperative_Matrix, span)
    if !require_runtime_builtin(l, "coopMultiplyAdd", span) {
        return {}, false
    }
    set_stage_requirements(l, compute_only = true)
    if len(arg_exprs) != 3 {
        report(l, span, "invalid-call", "'coopMultiplyAdd' expects three arguments")
        return {}, false
    }
    vals: [3]Value
    for arg_expr, i in arg_exprs {
        val, ok := eval_expr(l, arg_expr)
        if !ok {
            return {}, false
        }
        vals[i] = val
    }
    expected_roles := [3]ir.Cooperative_Role{.A, .B, .C}
    infos: [3]ir.Cooperative_Matrix_Type
    for i in 0 ..< 3 {
        info, is_matrix := coop_matrix_type_info(l, vals[i].ty.ty)
        if !is_matrix || info.role != expected_roles[i] {
            report(
                l,
                arg_exprs[i].span,
                "invalid-argument",
                "'coopMultiplyAdd' argument %d must be a cooperative matrix with role %s",
                i + 1,
                ir.cooperative_role_name(expected_roles[i]),
            )
            return {}, false
        }
        infos[i] = info
    }
    if infos[0].scalar != infos[1].scalar {
        report(
            l,
            span,
            "invalid-argument",
            "'coopMultiplyAdd' multiplicands must have the same element type",
        )
        return {}, false
    }
    if infos[0].columns != infos[1].columns ||
       infos[0].rows != infos[1].rows ||
       infos[0].columns != infos[2].columns ||
       infos[0].rows != infos[2].rows {
        report(
            l,
            span,
            "invalid-argument",
            "'coopMultiplyAdd' operands must have matching cooperative matrix dimensions",
        )
        return {}, false
    }
    handles: [3]ir.Expr_Handle
    for i in 0 ..< 3 {
        ex, ok := ensure_expr(l, &vals[i], arg_exprs[i].span)
        if !ok {
            return {}, false
        }
        handles[i] = ex
    }
    result_ty := vals[2].ty.ty
    expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Cooperative_Multiply_Add {
                a = handles[0],
                b = handles[1],
                c = handles[2],
            },
            ty = result_ty,
            span = span,
        })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
ray_query_pointer :: proc(
    l: ^Lower,
    arg_expr: ^wgsl.Expr,
    span: d.Span,
) -> (
    ir.Expr_Handle,
    bool,
) {
    val, ok := eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    info, is_ptr := type_pointer_info(l, val.ty.ty)
    if !is_ptr || info.address_space != .Function || !type_is_ray_query(l, info.base) {
        report(
            l,
            span,
            "invalid-argument",
            "expected a pointer to a function-scope ray_query variable",
        )
        return INVALID_EXPR, false
    }
    pe, eok := ensure_expr(l, &val, span)
    if !eok {
        return INVALID_EXPR, false
    }
    return pe, true
}

@(private = "file")
builtin_ray_query :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    require_module_feature(l, .Ray_Query, span)
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    switch name {
    case "rayQueryInitialize":
        if len(arg_exprs) != 3 {
            report(l, span, "invalid-call", "'rayQueryInitialize' expects three arguments")
            return {}, false
        }
        query, qok := ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        acc_val, aok := eval_expr(l, arg_exprs[1])
        if !aok {
            return {}, false
        }
        if !type_is_acceleration_structure(l, acc_val.ty.ty) {
            report(
                l,
                arg_exprs[1].span,
                "invalid-argument",
                "'rayQueryInitialize' expects an acceleration_structure value",
            )
            return {}, false
        }
        acc_expr, aex := ensure_expr(l, &acc_val, arg_exprs[1].span)
        if !aex {
            return {}, false
        }
        desc_val, dok := eval_expr_hint(l, arg_exprs[2], ray_desc_type(l))
        if !dok {
            return {}, false
        }
        desc_ty := ray_desc_type(l)
        coerced, cok := coerce_value(l, desc_val, desc_ty, arg_exprs[2].span)
        if !cok {
            return {}, false
        }
        desc_expr, dex := ensure_expr(l, &coerced, arg_exprs[2].span)
        if !dex {
            return {}, false
        }
        stmt := ir.add_statement(l.module, ir.Statement {
                kind = ir.Stmt_Ray_Query {
                    query                  = query,
                    kind                   = .Initialize,
                    acceleration_structure = acc_expr,
                    descriptor             = desc_expr,
                },
                span = span,
            })
        push_pending(l, stmt)
        return value_void(), true

    case "rayQueryProceed":
        if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'rayQueryProceed' expects one argument")
            return {}, false
        }
        query, qok := ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        bool_ty := type_scalar(l, .Bool)
        result_expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Ray_Query_Result{},
            ty   = bool_ty,
            span = span,
        })
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Ray_Query {
                query  = query,
                kind   = .Proceed,
                result = result_expr,
            },
            span = span,
        })
        push_pending(l, stmt)
        return value_runtime(bool_ty, result_expr), true

    case "rayQueryGenerateIntersection":
        if len(arg_exprs) != 2 {
            report(l, span, "invalid-call", "'rayQueryGenerateIntersection' expects two arguments")
            return {}, false
        }
        query, qok := ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        hit_val, hok := eval_expr(l, arg_exprs[1])
        if !hok {
            return {}, false
        }
        f32_ty := type_scalar(l, .F32)
        coerced, cok := coerce_value(l, hit_val, f32_ty, arg_exprs[1].span)
        if !cok {
            return {}, false
        }
        hit_expr, hex := ensure_expr(l, &coerced, arg_exprs[1].span)
        if !hex {
            return {}, false
        }
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Ray_Query {
                query = query,
                kind  = .Generate_Intersection,
                hit_t = hit_expr,
            },
            span = span,
        })
        push_pending(l, stmt)
        return value_void(), true

    case "rayQueryConfirmIntersection", "rayQueryTerminate":
        if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        query, qok := ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Ray_Query {
                query = query,
                kind  = name == "rayQueryConfirmIntersection" ? .Confirm_Intersection : .Terminate,
            },
            span = span,
        })
        push_pending(l, stmt)
        return value_void(), true

    case "rayQueryGetCommittedIntersection", "rayQueryGetCandidateIntersection":
        if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        query, qok := ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        result_ty := ray_intersection_type(l)
        expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Ray_Query_Get_Intersection {
                query     = query,
                committed = name == "rayQueryGetCommittedIntersection",
            },
            ty = result_ty,
            span = span,
        })
        return value_runtime(result_ty, expr), true
    }
    return {}, false
}

@(private = "file")
eval_acceleration_structure_arg :: proc(
    l: ^Lower,
    arg_expr: ^wgsl.Expr,
    builtin_name: string,
) -> (
    ir.Expr_Handle,
    bool,
) {
    val, ok := eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    if !type_is_acceleration_structure(l, val.ty.ty) {
        report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' expects an acceleration_structure value",
            builtin_name,
        )
        return INVALID_EXPR, false
    }
    expr, eok := ensure_expr(l, &val, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    return expr, true
}

@(private = "file")
eval_ray_desc_arg :: proc(
    l: ^Lower,
    arg_expr: ^wgsl.Expr,
    builtin_name: string,
) -> (
    ir.Expr_Handle,
    bool,
) {
    desc_ty := ray_desc_type(l)
    val, ok := eval_expr_hint(l, arg_expr, desc_ty)
    if !ok {
        return INVALID_EXPR, false
    }
    coerced, cok := coerce_value(l, val, desc_ty, arg_expr.span)
    if !cok {
        report(l, arg_expr.span, "invalid-argument", "'%s' expects a RayDesc value", builtin_name)
        return INVALID_EXPR, false
    }
    expr, eok := ensure_expr(l, &coerced, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    return expr, true
}

@(private = "file")
eval_u32_arg :: proc(
    l: ^Lower,
    arg_expr: ^wgsl.Expr,
    builtin_name: string,
) -> (
    ir.Expr_Handle,
    bool,
) {
    u32_ty := type_scalar(l, .U32)
    val, ok := eval_expr_hint(l, arg_expr, u32_ty)
    if !ok {
        return INVALID_EXPR, false
    }
    coerced, cok := coerce_value(l, val, u32_ty, arg_expr.span)
    if !cok {
        report(l, arg_expr.span, "invalid-argument", "'%s' expects u32 operands", builtin_name)
        return INVALID_EXPR, false
    }
    expr, eok := ensure_expr(l, &coerced, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    return expr, true
}

@(private = "file")
ray_payload_pointer :: proc(
    l: ^Lower,
    arg_expr: ^wgsl.Expr,
    builtin_name: string,
) -> (
    ir.Expr_Handle,
    bool,
) {
    val, ok := eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    info, is_ptr := type_pointer_info(l, val.ty.ty)
    if !is_ptr ||
       (info.address_space != .Ray_Payload && info.address_space != .Incoming_Ray_Payload) {
        report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' expects a pointer to a ray_payload or incoming_ray_payload variable",
            builtin_name,
        )
        return INVALID_EXPR, false
    }
    expr, eok := ensure_expr(l, &val, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    if int(expr) >= len(l.module.expressions) {
        return INVALID_EXPR, false
    }
    _, is_global := l.module.expressions[int(expr)].kind.(ir.Expr_Global_Reference)
    if !is_global {
        report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' payload must be a pointer directly to a module-scope ray payload variable",
            builtin_name,
        )
        return INVALID_EXPR, false
    }
    return expr, true
}

@(private = "file")
hit_object_pointer :: proc(
    l: ^Lower,
    arg_expr: ^wgsl.Expr,
    builtin_name: string,
) -> (
    ir.Expr_Handle,
    bool,
) {
    val, ok := eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    info, is_ptr := type_pointer_info(l, val.ty.ty)
    if !is_ptr || !type_is_hit_object(l, info.base) {
        report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' expects a pointer to a hit_object variable",
            builtin_name,
        )
        return INVALID_EXPR, false
    }
    expr, eok := ensure_expr(l, &val, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    return expr, true
}

@(private = "file")
builtin_trace_ray :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    require_module_feature(l, .Ray_Tracing_Pipeline, span)
    if !require_runtime_builtin(l, "traceRay", span) {
        return {}, false
    }
    if len(arg_exprs) != 3 {
        report(l, span, "invalid-call", "'traceRay' expects three arguments")
        return {}, false
    }
    acc, acc_ok := eval_acceleration_structure_arg(l, arg_exprs[0], "traceRay")
    if !acc_ok {
        return {}, false
    }
    desc, desc_ok := eval_ray_desc_arg(l, arg_exprs[1], "traceRay")
    if !desc_ok {
        return {}, false
    }
    payload, payload_ok := ray_payload_pointer(l, arg_exprs[2], "traceRay")
    if !payload_ok {
        return {}, false
    }
    stmt := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Trace_Ray {
            acceleration_structure = acc,
            descriptor             = desc,
            payload                = payload,
        },
        span = span,
    })
    push_pending(l, stmt)
    return value_void(), true
}

@(private = "file")
builtin_hit_object :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    require_module_feature(l, .Ray_Tracing_Invocation_Reorder, span)
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    switch name {
    case "hitObjectTraceRay":
        if len(arg_exprs) != 4 {
            report(l, span, "invalid-call", "'%s' expects four arguments", name)
            return {}, false
        }
        hit_object, ho_ok := hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        acc, acc_ok := eval_acceleration_structure_arg(l, arg_exprs[1], name)
        if !acc_ok {
            return {}, false
        }
        desc, desc_ok := eval_ray_desc_arg(l, arg_exprs[2], name)
        if !desc_ok {
            return {}, false
        }
        payload, payload_ok := ray_payload_pointer(l, arg_exprs[3], name)
        if !payload_ok {
            return {}, false
        }
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Hit_Object {
                hit_object             = hit_object,
                kind                   = .Trace_Ray,
                acceleration_structure = acc,
                descriptor             = desc,
                payload                = payload,
            },
            span = span,
        })
        push_pending(l, stmt)
        return value_void(), true

    case "hitObjectRecordMiss":
        if len(arg_exprs) != 2 {
            report(l, span, "invalid-call", "'%s' expects two arguments", name)
            return {}, false
        }
        hit_object, ho_ok := hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        desc, desc_ok := eval_ray_desc_arg(l, arg_exprs[1], name)
        if !desc_ok {
            return {}, false
        }
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Hit_Object {
                hit_object = hit_object,
                kind       = .Record_Miss,
                descriptor = desc,
            },
            span = span,
        })
        push_pending(l, stmt)
        return value_void(), true

    case "hitObjectRecordFromQuery":
        if len(arg_exprs) != 2 {
            report(l, span, "invalid-call", "'%s' expects two arguments", name)
            return {}, false
        }
        hit_object, ho_ok := hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        query, qok := ray_query_pointer(l, arg_exprs[1], arg_exprs[1].span)
        if !qok {
            return {}, false
        }
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Hit_Object {
                hit_object = hit_object,
                kind       = .Record_From_Query,
                query      = query,
            },
            span = span,
        })
        push_pending(l, stmt)
        return value_void(), true

    case "hitObjectRecordEmpty":
        if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        hit_object, ho_ok := hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Hit_Object {
                hit_object = hit_object,
                kind       = .Record_Empty,
            },
            span = span,
        })
        push_pending(l, stmt)
        return value_void(), true

    case "hitObjectExecuteShader":
        if len(arg_exprs) != 2 {
            report(l, span, "invalid-call", "'%s' expects two arguments", name)
            return {}, false
        }
        hit_object, ho_ok := hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        payload, payload_ok := ray_payload_pointer(l, arg_exprs[1], name)
        if !payload_ok {
            return {}, false
        }
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Hit_Object {
                hit_object = hit_object,
                kind       = .Execute_Shader,
                payload    = payload,
            },
            span = span,
        })
        push_pending(l, stmt)
        return value_void(), true

    case "hitObjectIsEmpty", "hitObjectIsHit", "hitObjectIsMiss":
        if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        hit_object, ho_ok := hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        query: ir.Hit_Object_Query_Kind
        switch name {
        case "hitObjectIsEmpty":
            query = .Is_Empty
        case "hitObjectIsHit":
            query = .Is_Hit
        case:
            query = .Is_Miss
        }
        bool_ty := type_scalar(l, .Bool)
        expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Hit_Object_Query {
                hit_object = hit_object,
                query      = query,
            },
            ty = bool_ty,
            span = span,
        })
        return value_runtime(bool_ty, expr), true

    case "hitObjectGetIntersection":
        if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        hit_object, ho_ok := hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        result_ty := ray_intersection_type(l)
        expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Hit_Object_Query {
                hit_object = hit_object,
                query      = .Intersection,
            },
            ty = result_ty,
            span = span,
        })
        return value_runtime(result_ty, expr), true
    }
    return {}, false
}

@(private = "file")
builtin_reorder_thread :: proc(l: ^Lower, arg_exprs: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    require_module_feature(l, .Ray_Tracing_Invocation_Reorder, span)
    if !require_runtime_builtin(l, "reorderThread", span) {
        return {}, false
    }
    if len(arg_exprs) == 2 {
        hint, hint_ok := eval_u32_arg(l, arg_exprs[0], "reorderThread")
        if !hint_ok {
            return {}, false
        }
        bits, bits_ok := eval_u32_arg(l, arg_exprs[1], "reorderThread")
        if !bits_ok {
            return {}, false
        }
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Reorder_Thread{hint = hint, bits = bits},
            span = span,
        })
        push_pending(l, stmt)
        return value_void(), true
    }
    if len(arg_exprs) != 1 && len(arg_exprs) != 3 {
        report(l, span, "invalid-call", "'reorderThread' expects 1, 2 or 3 arguments")
        return {}, false
    }
    hit_object, ho_ok := hit_object_pointer(l, arg_exprs[0], "reorderThread")
    if !ho_ok {
        return {}, false
    }
    kind := ir.Stmt_Hit_Object {
        hit_object = hit_object,
        kind       = .Reorder,
    }
    if len(arg_exprs) == 3 {
        hint, hint_ok := eval_u32_arg(l, arg_exprs[1], "reorderThread")
        if !hint_ok {
            return {}, false
        }
        bits, bits_ok := eval_u32_arg(l, arg_exprs[2], "reorderThread")
        if !bits_ok {
            return {}, false
        }
        kind.hint = hint
        kind.bits = bits
    }
    stmt := ir.add_statement(l.module, ir.Statement{kind = kind, span = span})
    push_pending(l, stmt)
    return value_void(), true
}

@(private = "file")
builtin_texture_query :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    if len(arg_exprs) < 1 {
        report(l, span, "invalid-call", "'%s' expects a texture argument", name)
        return {}, false
    }
    image_val, image_ok := eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    if image.class == .Storage && image.access != .Read {
        set_stage_requirements(l, not_vertex = true)
    }
    image_expr, image_eok := ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }

    ty: ir.Type_Handle = INVALID_TYPE
    kind: ir.Image_Query_Kind
    level: Maybe(ir.Expr_Handle)
    switch name {
    case "textureDimensions":
        if len(arg_exprs) == 2 {
            level_ok := false
            #partial switch image.class {
            case .Sampled, .Depth:
                level_ok = image.dimension != .D2_Multisampled
            case .Storage, .External:
                level_ok = false
            }
            if !level_ok {
                report(
                    l,
                    arg_exprs[1].span,
                    "invalid-argument",
                    "'textureDimensions' level argument requires a mipmapped texture type",
                )
                return {}, false
            }
            lvl_val, lvl_ok := eval_expr(l, arg_exprs[1])
            if !lvl_ok {
                return {}, false
            }
            lvl_val__v23, lvl_conv := coerce_int_scalar(l, lvl_val, arg_exprs[1].span)
            lvl_val = lvl_val__v23
            if !lvl_conv {
                return {}, false
            }
            lvl_expr, lvl_eok := ensure_expr(l, &lvl_val, arg_exprs[1].span)
            if !lvl_eok {
                return {}, false
            }
            level = lvl_expr
        } else if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'textureDimensions' expects one or two arguments")
            return {}, false
        }
        kind = .Size
        #partial switch image.dimension {
        case .D1:
            ty = type_scalar(l, .U32)
        case .D2, .D2_Array, .D2_Multisampled, .Cube, .Cube_Array:
            ty = type_vector(l, 2, .U32)
        case .D3:
            ty = type_vector(l, 3, .U32)
        }
    case "textureNumLayers":
        if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'textureNumLayers' expects one argument")
            return {}, false
        }
        kind = .Layers
        ty = type_scalar(l, .U32)
    case "textureNumLevels":
        if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'textureNumLevels' expects one argument")
            return {}, false
        }
        kind = .Levels
        ty = type_scalar(l, .U32)
    case "textureNumSamples":
        if len(arg_exprs) != 1 {
            report(l, span, "invalid-call", "'textureNumSamples' expects one argument")
            return {}, false
        }
        kind = .Samples
        ty = type_scalar(l, .U32)
    }
    if ty == INVALID_TYPE {
        report(l, span, "invalid-argument", "'%s' does not support this texture type", name)
        return {}, false
    }
    expr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Image_Query{kind = kind, image = image_expr, level = level},
        ty = ty,
        span = span,
    })
    return value_runtime(ty, expr), true
}

// -----------------------------------------------------------------------------
// Atomics, workgroupUniformLoad, frexp/modf and textureGather
// -----------------------------------------------------------------------------

@(private = "file")
atomic_pointer :: proc(
    l: ^Lower,
    arg_expr: ^wgsl.Expr,
) -> (
    ptr_expr: ir.Expr_Handle,
    atom: ir.Atomic_Type,
    info: ir.Pointer_Type,
    ok: bool,
) {
    val, vok := eval_expr(l, arg_expr)
    if !vok {
        return INVALID_EXPR, {}, {}, false
    }
    ptr_info, is_ptr := type_pointer_info(l, val.ty.ty)
    info = ptr_info
    if !is_ptr {
        report(
            l,
            arg_expr.span,
            "invalid-argument",
            "atomic builtin expects a pointer to an atomic value",
        )
        return INVALID_EXPR, {}, {}, false
    }
    if info.address_space != .Storage && info.address_space != .Work_Group {
        report(
            l,
            arg_expr.span,
            "invalid-argument",
            "atomic pointers must be in the storage or workgroup address space",
        )
        return INVALID_EXPR, {}, {}, false
    }
    if info.access == .Read {
        report(l, arg_expr.span, "read-only", "atomic operations require a writable pointer")
        return INVALID_EXPR, {}, {}, false
    }
    base := ir.type_get(l.module, info.base).inner
    atom_ok: bool
    atom, atom_ok = base.(ir.Atomic_Type)
    if !atom_ok {
        report(
            l,
            arg_expr.span,
            "invalid-argument",
            "atomic builtin expects a pointer to an atomic value",
        )
        return INVALID_EXPR, {}, {}, false
    }
    pe, eok := ensure_expr(l, &val, arg_expr.span)
    if !eok {
        return INVALID_EXPR, {}, {}, false
    }
    return pe, atom, info, true
}

@(private = "file")
builtin_atomic :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    is_store_minmax := name == "atomicStoreMin" || name == "atomicStoreMax"
    if is_store_minmax {
        require_module_feature(l, .Atomic_Vec2u_Min_Max, span)
    }
    expected := 2
    switch name {
    case "atomicLoad":
        expected = 1
    case "atomicStore", "atomicStoreMin", "atomicStoreMax":
        expected = 2
    case "atomicCompareExchangeWeak":
        expected = 3
    }
    if len(arg_exprs) != expected {
        report(l, span, "invalid-call", "'%s' expects %d arguments", name, expected)
        return {}, false
    }
    set_stage_requirements(l, not_vertex = true)
    ptr, atom, ptr_info, pok := atomic_pointer(l, arg_exprs[0])
    if !pok {
        return {}, false
    }
    kind := atom.scalar
    if is_store_minmax {
        if atom.vector_size != 2 || atom.scalar != .U32 {
            report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'%s' requires a pointer to atomic<vec2u>",
                name,
            )
            return {}, false
        }
        if ptr_info.address_space != .Storage || ptr_info.access != .Read_Write {
            report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'%s' requires a storage read_write pointer",
                name,
            )
            return {}, false
        }
    } else if atom.vector_size != 0 {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' does not support atomic<vec2u>",
            name,
        )
        return {}, false
    }
    scalar_ty := type_scalar(l, kind)

    fun: ir.Atomic_Fun
    switch name {
    case "atomicLoad":
        fun = .Load
    case "atomicStore":
        fun = .Store
    case "atomicAdd":
        fun = .Add
    case "atomicSub":
        fun = .Subtract
    case "atomicMax":
        fun = .Max
    case "atomicMin":
        fun = .Min
    case "atomicAnd":
        fun = .And
    case "atomicOr":
        fun = .Or
    case "atomicXor":
        fun = .Xor
    case "atomicExchange":
        fun = .Exchange
    case "atomicCompareExchangeWeak":
        fun = .Compare_Exchange_Weak
    case "atomicStoreMax":
        fun = .Store_Max
    case "atomicStoreMin":
        fun = .Store_Min
    case:
        unreachable()
    }

    value: Maybe(ir.Expr_Handle)
    compare: Maybe(ir.Expr_Handle)

    if name != "atomicLoad" {
        value_arg_index := name == "atomicCompareExchangeWeak" ? 2 : 1
        val, ok := eval_expr(l, arg_exprs[value_arg_index])
        if !ok {
            return {}, false
        }
        value_target_ty := scalar_ty
        if is_store_minmax {
            value_target_ty = type_vector(l, 2, .U32)
        }
        coerced, cok := coerce_value(l, val, value_target_ty, arg_exprs[value_arg_index].span)
        if !cok {
            return {}, false
        }
        vex, veok := ensure_expr(l, &coerced, arg_exprs[value_arg_index].span)
        if !veok {
            return {}, false
        }
        value = vex
    }
    if name == "atomicCompareExchangeWeak" {
        comp_val, ok := eval_expr(l, arg_exprs[1])
        if !ok {
            return {}, false
        }
        coerced, cok := coerce_value(l, comp_val, scalar_ty, arg_exprs[1].span)
        if !cok {
            return {}, false
        }
        cex, ceok := ensure_expr(l, &coerced, arg_exprs[1].span)
        if !ceok {
            return {}, false
        }
        compare = cex
    }

    if name == "atomicStore" || is_store_minmax {
        stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Atomic{pointer = ptr, fun = fun, value = value},
            span = span,
        })
        push_pending(l, stmt)
        return value_void(), true
    }

    result_ty: ir.Type_Handle
    if name == "atomicCompareExchangeWeak" {
        struct_name := strings.concatenate({
            "__atomic_compare_exchange_result_",
            ir.scalar_kind_name(kind),
        })
        predeclared, tok := predeclared_type(l, struct_name)
        if !tok {
            report(
                l,
                span,
                "invalid-argument",
                "unsupported atomic scalar type for compare-exchange",
            )
            return {}, false
        }
        result_ty = predeclared
    } else {
        result_ty = scalar_ty
    }
    res_expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Atomic_Result{},
            ty   = result_ty,
            span = span,
        })
    stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Atomic {
                pointer = ptr,
                fun     = fun,
                value   = value,
                compare = compare,
                result  = res_expr,
            },
            span = span,
        })
    push_pending(l, stmt)
    return value_runtime(result_ty, res_expr), true
}

@(private = "file")
buffer_eval_uint_arg :: proc(
    l: ^Lower,
    expr: ^wgsl.Expr,
    builtin_name: string,
    what: string,
    span: d.Span,
) -> (
    val: Value,
    ok: bool,
) {
    v, eval_ok := eval_expr(l, expr)
    if !eval_ok {
        return {}, false
    }
    if value_is_void(v) {
        report(l, span, "invalid-argument", "'%s' %s argument is invalid", builtin_name, what)
        return {}, false
    }
    u32_ty := type_scalar(l, .U32)
    kind := ir.Scalar_Kind.Bool
    if v.ty.abstract == .Int {
        if !v.is_const {
            report(l, span, "internal-error", "internal error: abstract runtime integer")
            return {}, false
        }
        iv, iok := value_const_int_i64(v)
        if !iok {
            report(
                l,
                expr.span,
                "invalid-argument",
                "'%s' %s argument must be an integer",
                builtin_name,
                what,
            )
            return {}, false
        }
        if iv < 0 {
            report(
                l,
                expr.span,
                "invalid-argument",
                "the %s argument of '%s' must be non-negative",
                what,
                builtin_name,
            )
            return {}, false
        }
        if iv > i64(max(u32)) {
            report(
                l,
                expr.span,
                "invalid-argument",
                "the %s argument of '%s' is out of range",
                what,
                builtin_name,
            )
            return {}, false
        }
        converted, cok := coerce_value(l, v, u32_ty, expr.span)
        if !cok {
            return {}, false
        }
        return converted, true
    }
    if v.ty.abstract != .None {
        report(
            l,
            expr.span,
            "invalid-argument",
            "'%s' %s argument must be an integer",
            builtin_name,
            what,
        )
        return {}, false
    }
    sk, sk_ok := type_scalar_kind(l, v.ty.ty)
    if !sk_ok || (sk != .I32 && sk != .U32) || !type_is_scalar(l, v.ty.ty) {
        report(
            l,
            expr.span,
            "invalid-argument",
            "'%s' %s argument must be an i32 or u32 value",
            builtin_name,
            what,
        )
        return {}, false
    }
    kind = sk
    if v.is_const && expr_is_const_expr(l, expr) {
        iv, iok := value_const_int_i64(v)
        if !iok {
            report(
                l,
                expr.span,
                "invalid-argument",
                "'%s' %s argument must be an integer",
                builtin_name,
                what,
            )
            return {}, false
        }
        if iv < 0 {
            report(
                l,
                expr.span,
                "invalid-argument",
                "the %s argument of '%s' must be non-negative",
                what,
                builtin_name,
            )
            return {}, false
        }
        if iv > i64(max(u32)) {
            report(
                l,
                expr.span,
                "invalid-argument",
                "the %s argument of '%s' is out of range",
                what,
                builtin_name,
            )
            return {}, false
        }
        if sk == .I32 {
            return Value {
                    ty = VType{ty = u32_ty},
                    is_const = true,
                    const_expr = v.const_expr,
                    const_val = ir.Const_Scalar{value = u32(iv)},
                }, true
        }
        return v, true
    }
    if kind == .I32 {
        pe, eok := ensure_expr(l, &v, expr.span)
        if !eok {
            return {}, false
        }
        as_expr := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_As{expr = pe},
                ty = u32_ty,
                span = expr.span,
            })
        return value_runtime(u32_ty, as_expr), true
    }
    return v, true
}

@(private = "file")
buffer_view_type_metrics :: proc(
    l: ^Lower,
    ty: ir.Type_Handle,
) -> (
    min_size: u32,
    ret_offset: u32,
    ret_stride: u32,
    fixed: bool,
    ok: bool,
) {
    if ty == INVALID_TYPE {
        return 0, 0, 0, false, false
    }
    fixed = type_has_creation_fixed_footprint(l, ty)
    if fixed {
        size, _ := type_size_align(l, ty)
        return size, 0, 0, true, true
    }
    t := ir.type_get(l.module, ty)
    #partial switch inner in t.inner {
    case ir.Array_Type:
        if _, is_dyn := inner.size.(ir.Array_Dynamic); !is_dyn {
            return 0, 0, 0, false, false
        }
        if inner.stride == 0 {
            base_size, base_align := type_size_align(l, inner.base)
            ret_stride = (base_size + base_align - 1) & ~(base_align - 1)
        } else {
            ret_stride = inner.stride
        }
        return ret_stride, 0, ret_stride, false, true
    case ir.Struct_Type:
        if len(inner.members) == 0 {
            return 0, 0, 0, false, false
        }
        last := inner.members[len(inner.members) - 1]
        last_arr, is_arr := ir.type_get(l.module, last.ty).inner.(ir.Array_Type)
        if !is_arr {
            return 0, 0, 0, false, false
        }
        if _, is_dyn := last_arr.size.(ir.Array_Dynamic); !is_dyn {
            return 0, 0, 0, false, false
        }
        if last_arr.stride == 0 {
            last_size, last_align := type_size_align(l, last_arr.base)
            ret_stride = (last_size + last_align - 1) & ~(last_align - 1)
        } else {
            ret_stride = last_arr.stride
        }
        ret_offset = last.offset
        return last.offset + ret_stride, ret_offset, ret_stride, false, true
    }
    return 0, 0, 0, false, false
}

@(private = "file")
builtin_buffer_view :: proc(
    l: ^Lower,
    name: string,
    callee: wgsl.Ident_Template,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    require_module_feature(l, .Buffer_View, span)
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    arg_count := name == "bufferLength" ? 1 : (name == "bufferArrayView" ? 3 : 2)
    if name == "bufferLength" {
        if len(callee.template_args) != 0 {
            report(l, span, "invalid-call", "'bufferLength' does not take template arguments")
            return {}, false
        }
    } else if len(callee.template_args) != 1 {
        report(l, span, "invalid-call", "'%s' expects one template type argument", name)
        return {}, false
    }
    if len(arg_exprs) != arg_count {
        report(l, span, "invalid-call", "'%s' expects %d arguments", name, arg_count)
        return {}, false
    }
    ptr_val, ptr_ok := eval_expr(l, arg_exprs[0])
    if !ptr_ok {
        return {}, false
    }
    ptr_info, is_ptr := type_pointer_info(l, ptr_val.ty.ty)
    if !is_ptr {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a pointer to a buffer",
            name,
        )
        return {}, false
    }
    _, is_buffer := ir.type_get(l.module, ptr_info.base).inner.(ir.Buffer_Type)
    if !is_buffer {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a pointer to a buffer",
            name,
        )
        return {}, false
    }
    ptr_expr, ptr_expr_ok := ensure_expr(l, &ptr_val, arg_exprs[0].span)
    if !ptr_expr_ok {
        return {}, false
    }
    u32_ty := type_scalar(l, .U32)
    if name == "bufferLength" {
        expr := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Buffer_Length{buffer = ptr_expr},
                ty = u32_ty,
                span = span,
            })
        return value_runtime(u32_ty, expr), true
    }
    ret_ty := resolve_type_expr(l, callee.template_args[0])
    if ret_ty == INVALID_TYPE {
        return {}, false
    }
    if type_is_buffer(l, ret_ty) {
        report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "return type of '%s' cannot be a buffer",
            name,
        )
        return {}, false
    }
    if !type_host_shareable(l, ret_ty) || type_contains_override_array(l, ret_ty) {
        report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "return type of '%s' must be host-shareable",
            name,
        )
        return {}, false
    }
    if type_contains_atomic(l, ret_ty) {
        report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "return type of '%s' cannot contain an atomic type",
            name,
        )
        return {}, false
    }
    min_size, ret_offset, ret_stride, fixed, metrics_ok := buffer_view_type_metrics(l, ret_ty)
    if !metrics_ok {
        report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "invalid return type for '%s'",
            name,
        )
        return {}, false
    }
    if name == "bufferArrayView" && fixed {
        report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "return type of '%s' cannot have a fixed footprint",
            name,
        )
        return {}, false
    }
    offset_val, offset_ok := buffer_eval_uint_arg(l, arg_exprs[1], name, "offset", span)
    if !offset_ok {
        return {}, false
    }
    offset_const: Maybe(u32)
    if offset_val.is_const {
        if iv, iok := value_const_int_i64(offset_val); iok {
            offset_const = u32(iv)
        }
    }
    _, ret_align := type_size_align(l, ret_ty)
    if off, has_off := offset_const.?; has_off {
        if ret_align > 1 && off % ret_align != 0 {
            report(
                l,
                arg_exprs[1].span,
                "invalid-argument",
                "the offset argument of '%s' must be aligned to %d",
                name,
                ret_align,
            )
            return {}, false
        }
    }
    offset_expr, offset_eok := ensure_expr(l, &offset_val, arg_exprs[1].span)
    if !offset_eok {
        return {}, false
    }
    off_u64 := u64(0)
    if off, has_off := offset_const.?; has_off {
        off_u64 = u64(off)
    }
    if name == "bufferView" {
        if off_u64 + u64(min_size) > u64(max(u32)) {
            report(
                l,
                arg_exprs[1].span,
                "invalid-argument",
                "offset plus minimum view size overflows u32",
            )
            return {}, false
        }
        if off, has_off := offset_const.?; has_off {
            buffer_view_check_requirement(l, ptr_expr, u64(off) + u64(min_size), span)
        }
        result_ptr_ty := type_pointer(l, ret_ty, ptr_info.address_space, ptr_info.access)
        expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Buffer_View{buffer = ptr_expr, offset = offset_expr},
            ty = result_ptr_ty,
            span = span,
        })
        return value_runtime(result_ptr_ty, expr), true
    }
    // bufferArrayView
    size_val, size_ok := buffer_eval_uint_arg(l, arg_exprs[2], name, "size", span)
    if !size_ok {
        return {}, false
    }
    size_const: Maybe(u32)
    if size_val.is_const {
        if iv, iok := value_const_int_i64(size_val); iok {
            size_const = u32(iv)
        }
    }
    if size_value, has_size := size_const.?; has_size {
        if size_value < min_size {
            report(
                l,
                arg_exprs[2].span,
                "invalid-argument",
                "size argument of '%s' is too small for the return type",
                name,
            )
            return {}, false
        }
        if ret_stride > 0 &&
           size_value >= ret_offset &&
           (size_value - ret_offset) % ret_stride != 0 {
            report(
                l,
                arg_exprs[2].span,
                "invalid-argument",
                "size argument of '%s' is not a multiple of the array stride",
                name,
            )
            return {}, false
        }
    }
    size_expr, size_eok := ensure_expr(l, &size_val, arg_exprs[2].span)
    if !size_eok {
        return {}, false
    }
    if u64(off_u64) + u64(min_size) > u64(max(u32)) {
        report(l, span, "invalid-argument", "offset plus minimum view size overflows u32")
        return {}, false
    }
    if off, has_off := offset_const.?; has_off {
        req_size := u64(min_size)
        if size_value, has_size := size_const.?; has_size {
            req_size = u64(size_value)
        }
        buffer_view_check_requirement(l, ptr_expr, u64(off) + req_size, span)
    }
    result_ptr_ty := type_pointer(l, ret_ty, ptr_info.address_space, ptr_info.access)
    expr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Buffer_Array_View {
            buffer = ptr_expr,
            offset = offset_expr,
            size   = size_expr,
        },
        ty = result_ptr_ty,
        span = span,
    })
    return value_runtime(result_ptr_ty, expr), true
}

@(private = "file")
builtin_workgroup_uniform_load :: proc(
    l: ^Lower,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(arg_exprs) != 1 {
        report(l, span, "invalid-call", "'workgroupUniformLoad' expects one argument")
        return {}, false
    }
    set_stage_requirements(l, compute_only = true)
    mark_expr_uniformity_required(l)
    if !require_runtime_builtin(l, "workgroupUniformLoad", span) {
        return {}, false
    }
    val, ok := eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    info, is_ptr := type_pointer_info(l, val.ty.ty)
    if !is_ptr || info.address_space != .Work_Group {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'workgroupUniformLoad' expects a pointer to workgroup memory",
        )
        return {}, false
    }
    pe, eok := ensure_expr(l, &val, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    result_ty := info.base
    #partial switch inner in ir.type_get(l.module, info.base).inner {
    case ir.Atomic_Type:
        // The atomic overload returns the loaded scalar value.
        if inner.scalar != .I32 && inner.scalar != .U32 {
            report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'workgroupUniformLoad' atomic overload only supports i32 and u32",
            )
            return {}, false
        }
        result_ty = type_scalar(l, inner.scalar)
    case:
        if type_contains_atomic(l, info.base) || !type_constructible(l, info.base) {
            report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'workgroupUniformLoad' requires a pointer to a constructible type with no atomics",
            )
            return {}, false
        }
    }
    expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Workgroup_Uniform_Load{pointer = pe},
            ty = result_ty,
            span = span,
        })
    return value_runtime(result_ty, expr), true
}

@(private = "file")
builtin_frexp_modf :: proc(
    l: ^Lower,
    is_frexp: bool,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    name := is_frexp ? "frexp" : "modf"
    if len(arg_exprs) != 1 {
        report(l, span, "invalid-call", "'%s' expects one argument", name)
        return {}, false
    }
    arg_in, ok := eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    if arg_in.ty.abstract == .Int {
        converted, cok := abstract_int_to_float(l, arg_in, arg_exprs[0].span)
        if !cok {
            return {}, false
        }
        arg_in = converted
    }
    arg := arg_in
    shape, shape_ok := get_shape_info(l, arg.ty.ty)
    if !shape_ok ||
       shape.kind == .Matrix ||
       (shape.scalar_kind != .F32 && shape.scalar_kind != .F16) {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects an f32 or f16 scalar or vector",
            name,
        )
        return {}, false
    }
    result_kind: ir.Scalar_Kind = arg.ty.abstract == .Float ? .F32 : shape.scalar_kind
    suffix := result_kind == .F32 ? "f32" : "f16"
    base_name := is_frexp ? "__frexp_result_" : "__modf_result_"
    type_name: string
    if shape.kind == .Vector {
        type_name = strings.concatenate(
            {base_name, "vec", fmt.aprintf("%d", shape.size), "_", suffix},
        )
    } else {
        type_name = strings.concatenate({base_name, suffix})
    }
    result_ty, tyok := predeclared_type(l, type_name)
    if !tyok {
        return {}, false
    }
    if arg.ty.abstract == .None && arg.ty.ty != type_scalar(l, result_kind) {
        report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects an f32 or f16 scalar or vector",
            name,
        )
        return {}, false
    }
    if arg.is_const {
        values, vok := const_float_leaves(l, arg, span)
        if !vok {
            return {}, false
        }
        result_abstract := arg.ty.abstract
        float_kind := result_kind
        fract_vals := make([]ir.Const_Value, len(values))
        second_vals := make([]ir.Const_Value, len(values))
        for f, i in values {
            if is_frexp {
                frac, exp := math.frexp_f64(f)
                if result_abstract == .Float {
                    fract_vals[i] = ir.Const_Scalar{f64(f32(frac))}
                } else {
                    fract_vals[i] = ir.Const_Scalar{math_scalar_from_float(float_kind, frac)}
                }
                second_vals[i] = ir.Const_Scalar{i32(exp)}
            } else {
                whole := math.trunc(f)
                fract := f - whole
                if result_abstract == .Float {
                    fract_vals[i] = ir.Const_Scalar{fract}
                    second_vals[i] = ir.Const_Scalar{whole}
                } else {
                    fract_vals[i] = ir.Const_Scalar{math_scalar_from_float(float_kind, fract)}
                    second_vals[i] = ir.Const_Scalar{math_scalar_from_float(float_kind, whole)}
                }
            }
        }
        field0: ir.Const_Value
        field1: ir.Const_Value
        if shape.kind == .Vector {
            field0 = ir.Const_Composite {
                components = fract_vals,
            }
            field1 = ir.Const_Composite {
                components = second_vals,
            }
        } else {
            field0 = fract_vals[0]
            field1 = second_vals[0]
        }
        fields := make([]ir.Const_Value, 2)
        fields[0] = field0
        fields[1] = field1
        return Value {
                ty = VType{ty = result_ty, abstract = result_abstract},
                is_const = true,
                const_val = ir.Const_Composite{components = fields},
            }, true
    }
    arg_expr, eok := ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    handles := make([]ir.Expr_Handle, 1)
    handles[0] = arg_expr
    return make_math_value(l, is_frexp ? .Frexp : .Modf, handles, result_ty, span), true
}

@(private = "file")
builtin_texture_gather :: proc(
    l: ^Lower,
    name: string,
    arg_exprs: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if !require_runtime_builtin(l, name, span) {
        return {}, false
    }
    is_compare := name == "textureGatherCompare"
    component: u32 = 0
    image_val: Value
    image_evaluated := false
    image_arg_index := 0
    sampler_arg_index := 0
    coords_arg_index := 0
    tail_index := 0
    is_depth_gather := false

    if is_compare {
        if len(arg_exprs) < 4 {
            report(
                l,
                span,
                "invalid-call",
                "'textureGatherCompare' expects at least four arguments",
            )
            return {}, false
        }
        image_arg_index = 0
        sampler_arg_index = 1
        coords_arg_index = 2
        tail_index = 3
    } else {
        if len(arg_exprs) < 1 {
            report(l, span, "invalid-call", "'textureGather' expects at least three arguments")
            return {}, false
        }
        first_val, first_ok := eval_expr(l, arg_exprs[0])
        if !first_ok {
            return {}, false
        }
        if type_is_image(l, first_val.ty.ty) {
            // Depth-texture form: textureGather(t, s, coords, [offset]).
            if len(arg_exprs) < 3 {
                report(l, span, "invalid-call", "'textureGather' expects at least three arguments")
                return {}, false
            }
            image_val = first_val
            image_evaluated = true
            image_arg_index = 0
            sampler_arg_index = 1
            coords_arg_index = 2
            tail_index = 3
            is_depth_gather = true
        } else {
            if len(arg_exprs) < 4 {
                report(l, span, "invalid-call", "'textureGather' expects at least four arguments")
                return {}, false
            }
            if !first_val.is_const {
                report(
                    l,
                    arg_exprs[0].span,
                    "not-constant",
                    "textureGather component must be a constant integer",
                )
                return {}, false
            }
            comp_value, uok := const_abstract_to_u32(l, &first_val)
            if !uok || comp_value > 3 {
                report(
                    l,
                    arg_exprs[0].span,
                    "invalid-argument",
                    "textureGather component must be 0, 1, 2 or 3",
                )
                return {}, false
            }
            component = comp_value
            image_arg_index = 1
            sampler_arg_index = 2
            coords_arg_index = 3
            tail_index = 4
        }
    }

    if !image_evaluated {
        iv, iok := eval_expr(l, arg_exprs[image_arg_index])
        if !iok {
            return {}, false
        }
        image_val = iv
    }
    image, _, imgok := image_from_value(
        l,
        image_val,
        arg_exprs[image_arg_index].span,
        "texture argument",
    )
    if !imgok {
        return {}, false
    }
    if is_compare {
        if image.class != .Depth {
            report(
                l,
                arg_exprs[image_arg_index].span,
                "invalid-argument",
                "'textureGatherCompare' requires a depth texture",
            )
            return {}, false
        }
    } else if is_depth_gather {
        if image.class != .Depth {
            report(
                l,
                arg_exprs[image_arg_index].span,
                "invalid-argument",
                "depth texture form of 'textureGather' requires a depth texture",
            )
            return {}, false
        }
    } else if image.class != .Sampled {
        report(
            l,
            arg_exprs[image_arg_index].span,
            "invalid-argument",
            "'textureGather' requires a sampled texture",
        )
        return {}, false
    }
    #partial switch image.dimension {
    case .D2, .D2_Array, .Cube, .Cube_Array:
    case:
        report(
            l,
            arg_exprs[image_arg_index].span,
            "invalid-argument",
            "'%s' does not support this texture dimension",
            name,
        )
        return {}, false
    }

    sampler_val, sok := eval_expr(l, arg_exprs[sampler_arg_index])
    if !sok {
        return {}, false
    }
    if !sampler_from_value(l, sampler_val, arg_exprs[sampler_arg_index].span, is_compare) {
        return {}, false
    }

    coord_target, coord_target_ok := sample_coord_type(l, image.dimension)
    if !coord_target_ok {
        return {}, false
    }
    coords_in, cok := eval_expr_hint(l, arg_exprs[coords_arg_index], coord_target)
    if !cok {
        return {}, false
    }
    coords, conv_ok := coerce_value(l, coords_in, coord_target, arg_exprs[coords_arg_index].span)
    if !conv_ok {
        return {}, false
    }

    image_expr, ieok := ensure_expr(l, &image_val, arg_exprs[image_arg_index].span)
    if !ieok {
        return {}, false
    }
    sampler_expr, seok := ensure_expr(l, &sampler_val, arg_exprs[sampler_arg_index].span)
    if !seok {
        return {}, false
    }
    coord_expr, ceok := ensure_expr(l, &coords, arg_exprs[coords_arg_index].span)
    if !ceok {
        return {}, false
    }

    arg_index := tail_index
    array_index: Maybe(ir.Expr_Handle)
    if image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            report(l, span, "invalid-call", "'%s' requires an array index argument", name)
            return {}, false
        }
        ai_in, aiok := eval_expr(l, arg_exprs[arg_index])
        if !aiok {
            return {}, false
        }
        ai_val, ai_conv := coerce_int_scalar(l, ai_in, arg_exprs[arg_index].span)
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }

    depth_ref: Maybe(ir.Expr_Handle)
    if is_compare {
        if arg_index >= len(arg_exprs) {
            report(
                l,
                span,
                "invalid-call",
                "'textureGatherCompare' requires a depth reference argument",
            )
            return {}, false
        }
        ref_in, rok := eval_expr_hint(l, arg_exprs[arg_index], type_scalar(l, .F32))
        if !rok {
            return {}, false
        }
        ref_val, ref_conv := coerce_float_scalar(l, ref_in, arg_exprs[arg_index].span)
        if !ref_conv {
            return {}, false
        }
        ref_expr, r_ok := ensure_expr(l, &ref_val, arg_exprs[arg_index].span)
        if !r_ok {
            return {}, false
        }
        depth_ref = ref_expr
        arg_index += 1
    }

    offset: Maybe(ir.Expr_Handle)
    if arg_index < len(arg_exprs) {
        #partial switch image.dimension {
        case .Cube, .Cube_Array:
            report(
                l,
                arg_exprs[arg_index].span,
                "invalid-argument",
                "'%s' does not accept an offset for cube textures",
                name,
            )
            return {}, false
        }
        off_in, off_ok := eval_expr(l, arg_exprs[arg_index])
        if !off_ok {
            return {}, false
        }
        off_target := type_vector(l, 2, .I32)
        off_val := off_in
        if off_val.ty.abstract != .None {
            converted, conv_ok2 := coerce_value(l, off_val, off_target, arg_exprs[arg_index].span)
            if !conv_ok2 {
                return {}, false
            }
            off_val = converted
        }
        if off_val.ty.ty != off_target {
            report(l, arg_exprs[arg_index].span, "type-mismatch", "offset must be vec2<i32>")
            return {}, false
        }
        off_expr, off_eok := ensure_expr(l, &off_val, arg_exprs[arg_index].span)
        if !off_eok {
            return {}, false
        }
        offset = off_expr
        arg_index += 1
    }
    if arg_index != len(arg_exprs) {
        report(l, span, "invalid-call", "too many arguments to '%s'", name)
        return {}, false
    }

    result_scalar: ir.Scalar_Kind = (is_compare || is_depth_gather) ? .F32 : image.scalar
    result_ty := type_vector(l, 4, result_scalar)
    expr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Image_Gather {
            image       = image_expr,
            sampler     = sampler_expr,
            coordinate  = coord_expr,
            array_index = array_index,
            offset      = offset,
            component   = component,
            depth_ref   = depth_ref,
        },
        ty = result_ty,
        span = span,
    })
    return value_runtime(result_ty, expr), true
}
