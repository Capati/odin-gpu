package shader
import "core:fmt"
import "core:math"
import "core:strings"

/*
Call lowering and builtin dispatch for the WGSL front end.

`lower_call` is the entry point: it resolves a callee to a module function, a
type constructor or a builtin. This file owns the builtin path. Math builtins
are resolved through the name tables at the top and shared by a single
validate/fold/emit pipeline, so constant expressions and runtime code take the
same argument checks. Every other builtin is matched by name in
`lower_builtin_call` and lowered by its own `lower_builtin_*` helper, which
reports diagnostics and then builds the IR expression or statement.

Constant folding lives here too (`lower_math_const_fold`,
`lower_math_const_scalar`, `lower_bitcast_const_fold` and the per-builtin
`*_const_*` helpers). Folded values keep the abstract kind of their operands, so
an untyped `const` stays abstract until something gives it a concrete type.
Builtins without folding support call `lower_require_runtime_builtin` to fail
cleanly inside a constant expression.

All helpers in this file are file-private except `lower_call`,
`lower_function_call` and `lower_builtin_call`, which the expression lowerer
calls.
*/

/*
Lowers a call expression by dispatching on the callee.

The callee name is resolved in this order: a function declared in the module,
then a type constructor, then a builtin.

Inputs:

- `l`: Lowering state.
- `call`: Call expression holding the callee template and its arguments.
- `span`: Source span of the whole call expression.

Returns:

- The lowered value and `true`, or a zero value and `false` when lowering
  reported a diagnostic.
*/
lower_call :: proc(
    l: ^Lower_Context,
    call: Wgsl_Expr_Call,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    callee := call.callee
    if sym, found := l.symbols[callee.name]; found && sym.kind == .Ir_Function {
        return lower_function_call(l, sym, callee, call.args, span)
    }
    // Type constructors take precedence over builtins.
    if lower_is_constructor_callee(l, callee) {
        return lower_constructor(l, callee, call.args, span)
    }
    // Everything else is resolved against the builtin table.
    return lower_builtin_call(l, callee, call.args, span)
}

/*
Lowers a call to a function declared inside the module.

Arguments are evaluated in declaration order with the parameter type as a
hint, so abstract values convert to the parameter type instead of their
default type.

Inputs:

- `l`: Lowering state.
- `sym`: Callee symbol, whose signature is resolved on first use.
- `callee`: Callee template, used for template argument validation.
- `args`: Argument expressions in source order.
- `span`: Source span of the call.

Returns:

- The call result value (`void` for functions without a result) and `true`,
  or a zero value and `false` when lowering reported a diagnostic.
*/
lower_function_call :: proc(
    l: ^Lower_Context,
    sym: ^Lower_Symbol,
    callee: Wgsl_Ident_Template,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Module functions are not generic.
    if len(callee.template_args) > 0 {
        lower_report(
            l,
            span,
            "invalid-call",
            "function '%s' does not take template arguments",
            sym.name,
        )
        return {}, false
    }
    // Resolve the signature lazily; state 2 means it is complete.
    if sym.state != 2 {
        lower_resolve_function_signature(l, sym)
        if sym.state != 2 {
            return {}, false
        }
    }
    // User function calls are never part of constant expressions.
    if l.const_ctx {
        lower_report(
            l,
            span,
            "not-constant",
            "function call to '%s' is not allowed in a constant expression",
            sym.name,
        )
        return {}, false
    }
    // Check arity before evaluating any argument.
    if len(args) != len(sym.param_types) {
        lower_report(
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
    // Evaluate each argument against its parameter type.
    arg_handles := make([]Ir_Expr_Handle, len(args))
    for arg_expr, i in args {
        val, ok := lower_eval_expr_hint(l, arg_expr, sym.param_types[i])
        if !ok {
            return {}, false
        }
        if lower_value_is_void(val) {
            lower_report(
                l,
                arg_expr.span,
                "invalid-call",
                "void expression cannot be passed as an argument",
            )
            return {}, false
        }
        coerced: Lower_Value
        if val.ty.ty != sym.param_types[i] &&
           lower_pointer_types_compatible(l, sym.param_types[i], val.ty.ty) {
            coerced = val
        } else {
            coerc, cok := lower_coerce_value(l, val, sym.param_types[i], arg_expr.span)
            if !cok {
                return {}, false
            }
            coerced = coerc
        }
        expr, eok := lower_ensure_expr(l, &coerced, arg_expr.span)
        if !eok {
            return {}, false
        }
        arg_handles[i] = expr
    }

    // Only functions with a result allocate a result expression.
    result_handle: Maybe(Ir_Expr_Handle)
    result := lower_value_void()
    if sym.has_result {
        res_expr := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Call_Result{function = sym.function_handle},
                ty = sym.result_ty,
                span = span,
            })
        result_handle = res_expr
        result = lower_value_runtime(sym.result_ty, res_expr)
    }
    stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Call {
                function = sym.function_handle,
                args     = arg_handles,
                result   = result_handle,
            },
            span = span,
        })
    // The pending queue attaches the statement to the current block.
    lower_push_pending(l, stmt)
    return result, true
}

// Builtin dispatch

/*
Element-type family accepted by a math builtin.

The kind is used to validate the shared operand type of a math call before it
is lowered or folded.
*/
@(private = "file")
Lower_Math_Arg_Kind :: enum {
    // Element type must be a floating-point kind.
    Float,
    // Element type may be any non-bool numeric kind.
    Numeric,
    // Element type must be an integer kind.
    Int,
}

/*
Maps a WGSL unary math builtin name onto its IR opcode and argument kind.

Inputs:

- `name`: Builtin name as written in the source.

Returns:

- `fun`: Matching `Ir_Math_Fun` opcode.
- `kind`: Element-type family the builtin accepts.
- `ok`: `false` when `name` is not a unary math builtin, in which case the
  other results are zero.
*/
@(private = "file")
lower_math_fun_for_unary :: proc(
    name: string,
) -> (
    fun: Ir_Math_Fun,
    kind: Lower_Math_Arg_Kind,
    ok: bool,
) {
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
    // Numeric builtins accept integers as well as floats.
    case "abs":
        return .Abs, .Numeric, true
    case "sign":
        return .Sign, .Numeric, true
    // Float-only builtins continue from here.
    case "quantizeToF16":
        return .Quantize_To_F16, .Float, true
    // Bit-manipulation builtins require integer arguments.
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

/*
Maps a WGSL binary math builtin name onto its IR opcode and argument kind.

Inputs:

- `name`: Builtin name as written in the source.

Returns:

- `fun`: Matching `Ir_Math_Fun` opcode.
- `kind`: Element-type family the builtin accepts.
- `ok`: `false` when `name` is not a binary math builtin.
*/
@(private = "file")
lower_math_fun_for_binary :: proc(
    name: string,
) -> (
    fun: Ir_Math_Fun,
    kind: Lower_Math_Arg_Kind,
    ok: bool,
) {
    switch name {
    // Float-only binary builtins.
    case "pow":
        return .Pow, .Float, true
    case "atan2":
        return .Atan2, .Float, true
    case "step":
        return .Step, .Float, true
    // `max` and `min` also accept integer arguments.
    case "max":
        return .Max, .Numeric, true
    case "min":
        return .Min, .Numeric, true
    }
    return {}, .Float, false
}

/*
Maps a WGSL ternary math builtin name onto its IR opcode and argument kind.

`mix` is not listed here: its third argument may be a scalar, so it is
lowered by `lower_builtin_mix` instead.

Inputs:

- `name`: Builtin name as written in the source.

Returns:

- `fun`: Matching `Ir_Math_Fun` opcode.
- `kind`: Element-type family the builtin accepts.
- `ok`: `false` when `name` is not a ternary math builtin.
*/
@(private = "file")
lower_math_fun_for_ternary :: proc(
    name: string,
) -> (
    fun: Ir_Math_Fun,
    kind: Lower_Math_Arg_Kind,
    ok: bool,
) {
    switch name {
    // `clamp` is the only ternary builtin that accepts integers.
    case "clamp":
        return .Clamp, .Numeric, true
    // `fma` and `smoothstep` are float-only.
    case "fma":
        return .Fma, .Float, true
    case "smoothstep":
        return .Smooth_Step, .Float, true
    }
    return {}, .Float, false
}

/*
Reports whether a type satisfies the element-type family of a math builtin.

Inputs:

- `l`: Lowering state.
- `ty`: Type of the operand or of the shared operand type.
- `kind`: Element-type family required by the builtin.

Returns:

- `true` when `ty` is a scalar or vector whose element type fits `kind`.
  Matrices and unknown types always return `false`.
*/
@(private = "file")
lower_type_matches_arg_kind :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
    kind: Lower_Math_Arg_Kind,
) -> bool {
    shape, ok := lower_get_shape_info(l, ty)
    // Matrices are never valid operands of WGSL math builtins.
    if !ok || shape.kind == .Matrix {
        return false
    }
    // Each family constrains the scalar element kind.
    switch kind {
    case .Float:
        return ir_scalar_kind_is_float(shape.scalar_kind)
    case .Numeric:
        return shape.scalar_kind != .Bool
    case .Int:
        return ir_scalar_kind_is_integer(shape.scalar_kind)
    }
    return false
}

/*
Rejects a builtin that has no constant-folding support.

Builtins that reach the runtime IR builder cannot appear inside a constant
expression.

Inputs:

- `l`: Lowering state.
- `name`: Builtin name used in the diagnostic.
- `span`: Source span the diagnostic points at.

Returns:

- `true` when runtime lowering is allowed, `false` after reporting.
*/
@(private = "file")
lower_require_runtime_builtin :: proc(l: ^Lower_Context, name: string, span: Diag_Span) -> bool {
    // Only a small set of builtins is folded in constant expressions.
    if l.const_ctx {
        lower_report(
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

/*
Coerces a group of arguments to one common type.

The first concrete type in `vals` becomes the common type: abstract arguments
convert to it and every other argument must already have exactly that type.
When every argument is abstract only the int/float kinds are unified, so the
caller can decide the concrete type.

Inputs:

- `l`: Lowering state.
- `vals`: Argument values, updated in place with the converted values.
- `span`: Source span used by the diagnostics.

Returns:

- `true` when the arguments agree on one type, `false` after reporting.
*/
@(private = "file")
lower_align_args_to_common :: proc(
    l: ^Lower_Context,
    vals: []Lower_Value,
    span: Diag_Span,
) -> bool {
    if len(vals) == 0 {
        return true
    }
    // Find the first concrete type.
    common: Ir_Type_Handle = INVALID_TYPE
    for val in vals {
        if val.ty.abstract == .None {
            common = val.ty.ty
            break
        }
    }
    if common != INVALID_TYPE {
        for &val in vals {
            if val.ty.abstract != .None {
                converted, ok := lower_coerce_value(l, val, common, span)
                if !ok {
                    return false
                }
                val = converted
            } else if val.ty.ty != common {
                lower_report(
                    l,
                    span,
                    "type-mismatch",
                    "argument types do not match: %s and %s",
                    ir_type_name(l.module, common),
                    ir_type_name(l.module, val.ty.ty),
                )
                return false
            }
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
            converted, ok := lower_abstract_int_to_float(l, val, span)
            if !ok {
                return false
            }
            val = converted
        }
    }
    first_ty := vals[0].ty.ty
    for val in vals[1:] {
        if val.ty.ty != first_ty {
            lower_report(l, span, "type-mismatch", "argument types do not match")
            return false
        }
    }
    return true
}

/*
Creates a runtime value backed by an `Ir_Expr_Math` expression.

Inputs:

- `l`: Lowering state.
- `fun`: Math opcode to emit.
- `arg_handles`: Operand expressions, already materialized.
- `ty`: Result type of the expression.
- `span`: Source span recorded on the expression.

Returns:

- A runtime value of type `ty` wrapping the new expression handle.
*/
@(private = "file")
lower_make_math_value :: proc(
    l: ^Lower_Context,
    fun: Ir_Math_Fun,
    arg_handles: []Ir_Expr_Handle,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> Lower_Value {
    // Append the math expression and wrap it as a runtime value.
    expr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Math{fun = fun, args = arg_handles},
        ty = ty,
        span = span,
    })
    return lower_value_runtime(ty, expr)
}

/*
Validates and lowers a unary math builtin call.

Constant operands are folded; otherwise an `Ir_Expr_Math` node is emitted.

Inputs:

- `l`: Lowering state.
- `name`: Builtin name used in diagnostics.
- `fun`: Math opcode for `name`.
- `arg_kind`: Element-type family the builtin accepts.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- The result value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_unary_math :: proc(
    l: ^Lower_Context,
    name: string,
    fun: Ir_Math_Fun,
    arg_kind: Lower_Math_Arg_Kind,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The arity check runs before the operand is evaluated.
    if len(arg_exprs) != 1 {
        lower_report(l, span, "invalid-call", "'%s' expects one argument", name)
        return {}, false
    }
    val, ok := lower_eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    // Abstract integers widen to abstract floats for float-only builtins.
    if arg_kind == .Float && val.ty.abstract == .Int {
        converted, cok := lower_abstract_int_to_float(l, val, arg_exprs[0].span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    // Reject bools, matrices and mismatched element kinds.
    if !lower_type_matches_arg_kind(l, val.ty.ty, arg_kind) {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "invalid argument type for '%s'",
            name,
        )
        return {}, false
    }
    // WGSL defines `sign` only for signed integers and floats.
    if name == "sign" && val.ty.abstract == .None {
        kind, kind_ok := lower_type_scalar_kind(l, val.ty.ty)
        if kind_ok && (kind == .U32 || kind == .U64) {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'sign' requires a signed or floating-point argument",
            )
            return {}, false
        }
    }
    // Constant operands are folded eagerly.
    if val.is_const {
        return lower_math_const_fold(l, fun, []Lower_Value{val}, val.ty.ty, val.ty.abstract, span)
    }
    // Otherwise materialize the operand into a runtime expression.
    expr, eok := lower_ensure_expr(l, &val, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 1)
    handles[0] = expr
    return lower_make_math_value(l, fun, handles, val.ty.ty, span), true
}

/*
Validates and lowers a binary math builtin call.

Both operands are aligned to one common type before validation, so scalar and
vector mixes are rejected and abstract operands adopt the concrete peer type.

Inputs:

- `l`: Lowering state.
- `name`: Builtin name used in diagnostics.
- `fun`: Math opcode for `name`.
- `arg_kind`: Element-type family the builtin accepts.
- `arg_exprs`: Argument expressions, expected to have length two.
- `span`: Source span of the call.

Returns:

- The result value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_binary_math :: proc(
    l: ^Lower_Context,
    name: string,
    fun: Ir_Math_Fun,
    arg_kind: Lower_Math_Arg_Kind,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The arity check runs before either operand is evaluated.
    if len(arg_exprs) != 2 {
        lower_report(l, span, "invalid-call", "'%s' expects two arguments", name)
        return {}, false
    }
    // Evaluate both operands; void results are not valid arguments.
    vals := make([]Lower_Value, 2)
    for arg_expr, i in arg_exprs {
        val, ok := lower_eval_expr(l, arg_expr)
        if !ok {
            return {}, false
        }
        if lower_value_is_void(val) {
            lower_report(
                l,
                arg_expr.span,
                "invalid-argument",
                "void expression cannot be used as an argument",
            )
            return {}, false
        }
        vals[i] = val
    }
    // Abstract integers widen to abstract floats for float-only builtins.
    if arg_kind == .Float {
        for &val, i in vals {
            if val.ty.abstract == .Int {
                converted, cok := lower_abstract_int_to_float(l, val, arg_exprs[i].span)
                if !cok {
                    return {}, false
                }
                val = converted
            }
        }
    }
    // Both operands must end up with the same type.
    if !lower_align_args_to_common(l, vals, span) {
        return {}, false
    }
    // The shared type must satisfy the builtin's argument kind.
    if !lower_type_matches_arg_kind(l, vals[0].ty.ty, arg_kind) {
        lower_report(l, span, "invalid-argument", "invalid argument type for '%s'", name)
        return {}, false
    }
    // Fold only when both operands are constant.
    if vals[0].is_const && vals[1].is_const {
        return lower_math_const_fold(l, fun, vals, vals[0].ty.ty, vals[0].ty.abstract, span)
    }
    // Emit a runtime math expression over the materialized operands.
    handles := make([]Ir_Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := lower_ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return lower_make_math_value(l, fun, handles, vals[0].ty.ty, span), true
}

/*
Checks the `low <= high` requirement of a constant `clamp` call.

Inputs:

- `l`: Lowering state.
- `low`: Constant lower bound value.
- `high`: Constant upper bound value.
- `span`: Source span used by the diagnostic.

Returns:

- `true` when the bounds are ordered or cannot be checked, `false` after
  reporting `'clamp' requires low <= high`.
*/
@(private = "file")
lower_clamp_bounds_valid :: proc(
    l: ^Lower_Context,
    low, high: Lower_Value,
    span: Diag_Span,
) -> bool {
    // Only constant bounds of a known shape can be compared.
    shape, shape_ok := lower_get_shape_info(l, low.ty.ty)
    if !shape_ok {
        return true
    }
    low_leaves, lok := lower_const_leaves(l, low.ty.ty, low.const_val)
    high_leaves, hok := lower_const_leaves(l, high.ty.ty, high.const_val)
    if !lok || !hok || len(low_leaves) != len(high_leaves) {
        return true
    }
    // Compare leaf by leaf using the signedness of the element type.
    for i in 0 ..< len(low_leaves) {
        if ir_scalar_kind_is_float(shape.scalar_kind) || low.ty.abstract == .Float {
            lv, l_ok := lower_scalar_value_to_f64(low_leaves[i])
            hv, h_ok := lower_scalar_value_to_f64(high_leaves[i])
            if l_ok && h_ok && lv > hv {
                lower_report(l, span, "const-eval", "'clamp' requires low <= high")
                return false
            }
        } else if low.ty.abstract == .Int ||
           shape.scalar_kind == .I32 ||
           shape.scalar_kind == .I64 {
            lv, l_ok := lower_math_scalar_signed_i64(low_leaves[i])
            hv, h_ok := lower_math_scalar_signed_i64(high_leaves[i])
            if l_ok && h_ok && lv > hv {
                lower_report(l, span, "const-eval", "'clamp' requires low <= high")
                return false
            }
        } else {
            lv := lower_math_scalar_u64(low_leaves[i])
            hv := lower_math_scalar_u64(high_leaves[i])
            if lv > hv {
                lower_report(l, span, "const-eval", "'clamp' requires low <= high")
                return false
            }
        }
    }
    return true
}

/*
Validates and lowers a ternary math builtin call.

All three operands are aligned to one common type, matching the WGSL
requirement that `clamp`, `fma` and `smoothstep` take operands of one type.

Inputs:

- `l`: Lowering state.
- `name`: Builtin name used in diagnostics.
- `fun`: Math opcode for `name`.
- `arg_kind`: Element-type family the builtin accepts.
- `arg_exprs`: Argument expressions, expected to have length three.
- `span`: Source span of the call.

Returns:

- The result value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_ternary_math :: proc(
    l: ^Lower_Context,
    name: string,
    fun: Ir_Math_Fun,
    arg_kind: Lower_Math_Arg_Kind,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The arity check runs before any operand is evaluated.
    if len(arg_exprs) != 3 {
        lower_report(l, span, "invalid-call", "'%s' expects three arguments", name)
        return {}, false
    }
    // Evaluate all three operands; void results are not valid arguments.
    vals := make([]Lower_Value, 3)
    for arg_expr, i in arg_exprs {
        val, ok := lower_eval_expr(l, arg_expr)
        if !ok {
            return {}, false
        }
        if lower_value_is_void(val) {
            lower_report(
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
                converted, cok := lower_abstract_int_to_float(l, val, arg_exprs[i].span)
                if !cok {
                    return {}, false
                }
                val = converted
            }
        }
    }
    // All operands must end up with the same type.
    if !lower_align_args_to_common(l, vals, span) {
        return {}, false
    }
    if !lower_type_matches_arg_kind(l, vals[0].ty.ty, arg_kind) {
        lower_report(l, span, "invalid-argument", "invalid argument type for '%s'", name)
        return {}, false
    }
    // `clamp` requires `low <= high` when both bounds are constant.
    if fun == .Clamp && vals[1].is_const && vals[2].is_const {
        if !lower_clamp_bounds_valid(l, vals[1], vals[2], span) {
            return {}, false
        }
    }
    // Fold when every operand is constant.
    if vals[0].is_const && vals[1].is_const && vals[2].is_const {
        return lower_math_const_fold(l, fun, vals, vals[0].ty.ty, vals[0].ty.abstract, span)
    }
    // Emit a runtime math expression over the materialized operands.
    handles := make([]Ir_Expr_Handle, 3)
    for val, i in vals {
        v := val
        expr, eok := lower_ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return lower_make_math_value(l, fun, handles, vals[0].ty.ty, span), true
}

/*
Narrows an f64 math result to a concrete floating-point scalar kind.

Inputs:

- `kind`: Destination scalar kind; abstract floats never reach this helper.
- `value`: Result computed in f64.

Returns:

- The value converted to `kind`, falling back to `f32` for unknown kinds.
*/
@(private = "file")
lower_math_scalar_from_float :: proc(kind: Ir_Scalar_Kind, value: f64) -> Ir_Scalar_Value {
    // Each supported floating-point kind narrows the f64 result.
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

/*
Truncates an i64 math result to a concrete integer scalar kind.

Inputs:

- `kind`: Destination scalar kind.
- `value`: Result computed in i64.

Returns:

- The low bits of `value` interpreted as `kind`, falling back to `i32`.
*/
@(private = "file")
lower_math_scalar_from_int :: proc(kind: Ir_Scalar_Kind, value: i64) -> Ir_Scalar_Value {
    // The i64 result is truncated to the width of the destination kind.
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

/*
Reads an integer constant leaf as a signed 64-bit value.

A `u32` leaf widens to a non-negative `i64` and a `u64` leaf is reinterpreted in
two's complement. The signed `abs`, `sign`, `min`, `max` and `clamp` folds only
ever pass i32 and i64 leaves here, so neither widening changes their result.

Inputs:

- `v`: Integer constant leaf.

Returns:

- The leaf as i64 and `true`, or `0` and `false` when `v` is not integral.
*/
@(private = "file")
lower_math_scalar_signed_i64 :: proc(v: Ir_Scalar_Value) -> (i64, bool) {
    // Both signed and unsigned leaves are accepted.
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

/*
Reads an integer constant leaf as an unsigned 64-bit value.

Signed leaves are reinterpreted in two's complement so that the unsigned
min/max/clamp and bit-manipulation folds see the raw bits.

Inputs:

- `v`: Integer constant leaf.

Returns:

- The leaf as u64, or `0` when `v` is not integral.
*/
@(private = "file")
lower_math_scalar_u64 :: proc(v: Ir_Scalar_Value) -> u64 {
    // Signed leaves are sign-extended then reinterpreted as unsigned.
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

/*
Reports whether an f64 value can be represented by a floating-point kind.

Thin wrapper over `const_float_representable` kept so this file has a single
place to check folded floating-point results.

Inputs:

- `r`: Result computed in f64.
- `kind`: Destination scalar kind.
- `abstract`: Abstract kind of the result, `.Float` for abstract operands.

Returns:

- `true` when `r` is finite and rounds to `kind` (or is a valid abstract
  float).
*/
@(private = "file")
lower_float_result_representable :: proc(
    r: f64,
    kind: Ir_Scalar_Kind,
    abstract: Lower_Abstract_Kind,
) -> bool {
    // Delegate to the shared constant-fold representability rule.
    return lower_const_float_representable(r, kind, abstract)
}

/*
Folds a constant math builtin call over all of its operands.

Operands may be scalars or vectors. A scalar operand is broadcast across the
components of the widest operand.

Inputs:

- `l`: Lowering state.
- `fun`: Math opcode to fold.
- `vals`: Constant operand values, already type-aligned.
- `result_ty`: Type of the folded result.
- `abstract`: Abstract kind to keep on the result.
- `span`: Source span used by diagnostics.

Returns:

- A constant value of type `result_ty`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_math_const_fold :: proc(
    l: ^Lower_Context,
    fun: Ir_Math_Fun,
    vals: []Lower_Value,
    result_ty: Ir_Type_Handle,
    abstract: Lower_Abstract_Kind,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Collect the scalar leaves of every constant operand.
    leaves: [3][]Ir_Scalar_Value
    count := 1
    for val, i in vals {
        arg_leaves, ok := lower_const_leaves(l, val.ty.ty, val.const_val)
        if !ok || len(arg_leaves) == 0 {
            lower_report(
                l,
                span,
                "internal-error",
                "internal error: invalid constant math argument",
            )
            return {}, false
        }
        leaves[i] = arg_leaves
        if len(arg_leaves) > count {
            count = len(arg_leaves)
        }
    }
    // The result must be a scalar or vector type.
    result_shape, shape_ok := lower_get_shape_info(l, result_ty)
    if !shape_ok || result_shape.kind == .Matrix {
        lower_report(l, span, "internal-error", "internal error: invalid constant math result type")
        return {}, false
    }
    // Apply the scalar operation component-wise, broadcasting scalars.
    result_leaves := make([]Ir_Scalar_Value, count)
    for i in 0 ..< count {
        scalar_args: [3]Ir_Scalar_Value
        for vi in 0 ..< len(vals) {
            arg_leaves := leaves[vi]
            scalar_args[vi] = arg_leaves[len(arg_leaves) == 1 ? 0 : i]
        }
        out, ok := lower_math_const_scalar(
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
    // Rebuild a constant value of the result type.
    result_vtype := Lower_VType {
        ty       = result_ty,
        abstract = abstract,
    }
    if result_shape.kind == .Scalar {
        return Lower_Value {
                ty        = result_vtype,
                is_const  = true,
                const_val = Ir_Const_Scalar{result_leaves[0]},
            }, true
    }
    // Vector results are stored as flat scalar components.
    comps := make([]Ir_Const_Value, count)
    for leaf, i in result_leaves {
        comps[i] = Ir_Const_Scalar{leaf}
    }
    return Lower_Value {
            ty = result_vtype,
            is_const = true,
            const_val = Ir_Const_Composite{components = comps},
        }, true
}

/*
Evaluates one component of a constant math builtin.

Floating-point operations are computed in f64 and then narrowed; integer
operations use the width and signedness of the destination kind.

An abstract integer operand is folded at i32 width, because i32 is the concrete
type such a value materializes to, so the bit-manipulation folds report the same
counts a runtime call would.

Inputs:

- `l`: Lowering state.
- `fun`: Math opcode to evaluate.
- `args`: One scalar leaf per operand, already broadcast to the same shape.
- `kind`: Scalar kind of the result.
- `abstract`: Abstract kind of the result; `.Float` or `.Int` keeps the
  computation abstract.
- `span`: Source span used by diagnostics.

Returns:

- The folded scalar leaf and `true`, or `nil` and `false` after reporting.
*/
@(private = "file")
lower_math_const_scalar :: proc(
    l: ^Lower_Context,
    fun: Ir_Math_Fun,
    args: []Ir_Scalar_Value,
    kind: Ir_Scalar_Kind,
    abstract: Lower_Abstract_Kind,
    span: Diag_Span,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Floating-point path: evaluate in f64 and narrow at the end.
    if ir_scalar_kind_is_float(kind) || abstract == .Float {
        fargs: [3]f64
        for arg, i in args {
            f, ok := lower_scalar_value_to_f64(arg)
            if !ok {
                lower_report(l, span, "internal-error", "internal error: invalid float operand")
                return nil, false
            }
            fargs[i] = f
        }
        x := fargs[0]
        r: f64
        #partial switch fun {
        case .Acos:
            if x < -1.0 || x > 1.0 {
                lower_report(l, span, "const-eval", "'acos' argument must be in [-1, 1]")
                return nil, false
            }
            r = math.acos(x)
        case .Acosh:
            if x < 1.0 {
                lower_report(l, span, "const-eval", "'acosh' argument must be at least 1")
                return nil, false
            }
            r = math.acosh(x)
        case .Asin:
            if x < -1.0 || x > 1.0 {
                lower_report(l, span, "const-eval", "'asin' argument must be in [-1, 1]")
                return nil, false
            }
            r = math.asin(x)
        case .Asinh:
            r = math.asinh(x)
        case .Atan:
            r = math.atan(x)
        case .Atanh:
            if x <= -1.0 || x >= 1.0 {
                lower_report(l, span, "const-eval", "'atanh' argument must be in (-1, 1)")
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
                lower_report(
                    l,
                    span,
                    "const-eval",
                    "'inverseSqrt' argument must be greater than zero",
                )
                return nil, false
            }
            r = 1.0 / math.sqrt(x)
        case .Log:
            if x <= 0.0 {
                lower_report(l, span, "const-eval", "'log' argument must be greater than zero")
                return nil, false
            }
            r = math.log_f64(x, math.E)
        case .Log2:
            if x <= 0.0 {
                lower_report(l, span, "const-eval", "'log2' argument must be greater than zero")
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
                lower_report(l, span, "const-eval", "'sqrt' argument must be non-negative")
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
                lower_report(l, span, "const-eval", "invalid arguments to 'pow'")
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
                lower_report(l, span, "const-eval", "'clamp' requires low <= high")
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
                lower_report(
                    l,
                    span,
                    "const-eval",
                    "'smoothstep' requires distinct low and high edges",
                )
                return nil, false
            }
            t := clamp((v - lo) / (hi - lo), 0.0, 1.0)
            r = t * t * (3.0 - 2.0 * t)
        case:
            lower_report(
                l,
                span,
                "not-constant",
                "builtin is not supported in constant expressions yet",
            )
            return nil, false
        }
        // Reject results that do not round to the destination kind.
        if !lower_float_result_representable(r, kind, abstract) {
            lower_report(l, span, "const-eval", "constant builtin result is not representable")
            return nil, false
        }
        if abstract == .Float {
            return f64(r), true
        }
        return lower_math_scalar_from_float(kind, r), true
    }

    // Integer path: work in u64/i64 masked to the destination width.
    effective_kind := kind
    if abstract == .Int {
        effective_kind = .I64
    }
    width: u64 = effective_kind == .I32 || effective_kind == .U32 ? 32 : 64
    mask: u64 = width == 32 ? 0xFFFF_FFFF : 0xFFFF_FFFF_FFFF_FFFF
    signed := effective_kind == .I32 || effective_kind == .I64
    a_i, a_signed_ok := lower_math_scalar_signed_i64(args[0])
    a_u := (lower_math_scalar_u64(args[0]) & mask)
    // An abstract integer materializes as i32, so the bit-manipulation folds
    // below have to use that width instead of the 64-bit abstract payload.
    bit_width: u64 = abstract == .Int ? 32 : width
    bit_mask: u64 = bit_width == 32 ? 0xFFFF_FFFF : 0xFFFF_FFFF_FFFF_FFFF
    a_bits := lower_math_scalar_u64(args[0]) & bit_mask
    // Only integer-capable builtins are handled below.
    #partial switch fun {
    case .Abs:
        if signed {
            if !a_signed_ok {
                return nil, false
            }
            value := a_i < 0 ? -a_i : a_i
            return lower_math_scalar_from_int(effective_kind, value), true
        }
        return lower_math_scalar_from_int(effective_kind, i64(a_u)), true
    case .Sign:
        if signed {
            if !a_signed_ok {
                return nil, false
            }
            value: i64 = a_i > 0 ? 1 : a_i < 0 ? -1 : 0
            return lower_math_scalar_from_int(effective_kind, value), true
        }
        return lower_math_scalar_from_int(effective_kind, a_u != 0 ? 1 : 0), true
    case .Max, .Min, .Clamp:
        b_i, b_ok := lower_math_scalar_signed_i64(args[1])
        if !b_ok {
            return nil, false
        }
        b_u := (lower_math_scalar_u64(args[1]) & mask)
        if fun == .Clamp {
            if len(args) < 3 {
                return nil, false
            }
            hi_i, hi_ok := lower_math_scalar_signed_i64(args[2])
            if !hi_ok {
                return nil, false
            }
            hi_u := (lower_math_scalar_u64(args[2]) & mask)
            if signed {
                if b_i > hi_i {
                    lower_report(l, span, "const-eval", "'clamp' requires low <= high")
                    return nil, false
                }
                v := a_i
                if b_i > v {
                    v = b_i
                }
                if hi_i < v {
                    v = hi_i
                }
                return lower_math_scalar_from_int(effective_kind, v), true
            }
            if b_u > hi_u {
                lower_report(l, span, "const-eval", "'clamp' requires low <= high")
                return nil, false
            }
            v := a_u
            if b_u > v {
                v = b_u
            }
            if hi_u < v {
                v = hi_u
            }
            return lower_math_scalar_from_int(effective_kind, i64(v)), true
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
            return lower_math_scalar_from_int(effective_kind, v), true
        }
        v := a_u
        if fun == .Max {
            if b_u > v {
                v = b_u
            }
        } else if b_u < v {
            v = b_u
        }
        return lower_math_scalar_from_int(effective_kind, i64(v)), true
    // Bit-counting builtins scan from the most significant bit.
    case .Count_Leading_Zeros:
        count: i64 = 0
        for bit := i64(bit_width) - 1; bit >= 0; bit -= 1 {
            if (a_bits >> u64(bit)) & 1 != 0 {
                break
            }
            count += 1
        }
        return lower_math_scalar_from_int(effective_kind, count), true
    case .Count_Trailing_Zeros:
        count: i64 = 0
        for bit: u64 = 0; bit < bit_width; bit += 1 {
            if (a_bits >> bit) & 1 != 0 {
                break
            }
            count += 1
        }
        return lower_math_scalar_from_int(effective_kind, count), true
    case .Count_One_Bits:
        count: i64 = 0
        u := a_bits
        for u != 0 {
            u &= u - 1
            count += 1
        }
        return lower_math_scalar_from_int(effective_kind, count), true
    // `first*Bit` builtins return -1 when no bit is set.
    case .First_Leading_Bit:
        result: i64 = -1
        for bit := i64(bit_width) - 1; bit >= 0; bit -= 1 {
            if (a_bits >> u64(bit)) & 1 != 0 {
                result = bit
                break
            }
        }
        return lower_math_scalar_from_int(effective_kind, result), true
    case .First_Trailing_Bit:
        result: i64 = -1
        for bit: u64 = 0; bit < bit_width; bit += 1 {
            if (a_bits >> bit) & 1 != 0 {
                result = i64(bit)
                break
            }
        }
        return lower_math_scalar_from_int(effective_kind, result), true
    case .Reverse_Bits:
        result: u64 = 0
        for bit: u64 = 0; bit < bit_width; bit += 1 {
            if (a_bits >> bit) & 1 != 0 {
                result |= u64(1) << (bit_width - 1 - bit)
            }
        }
        return lower_math_scalar_from_int(effective_kind, i64(result)), true
    }
    lower_report(l, span, "not-constant", "builtin is not supported in constant expressions yet")
    return nil, false
}

/*
Extracts the scalar leaves of a constant as f64 values.

Inputs:

- `l`: Lowering state.
- `val`: Constant value to flatten.
- `span`: Source span used by internal-error diagnostics.

Returns:

- One f64 per component and `true`, or `nil` and `false` when the constant
  has no leaves or contains a non-numeric leaf.
*/
@(private = "file")
lower_const_float_leaves :: proc(
    l: ^Lower_Context,
    val: Lower_Value,
    span: Diag_Span,
) -> (
    []f64,
    bool,
) {
    leaves, ok := lower_const_leaves(l, val.ty.ty, val.const_val)
    if !ok || len(leaves) == 0 {
        lower_report(l, span, "internal-error", "internal error: invalid floating constant")
        return nil, false
    }
    // Widen every constant leaf to f64.
    out := make([]f64, len(leaves))
    for leaf, i in leaves {
        f, fok := lower_scalar_value_to_f64(leaf)
        if !fok {
            lower_report(l, span, "internal-error", "internal error: expected a numeric constant")
            return nil, false
        }
        out[i] = f
    }
    return out, true
}

/*
Builds a constant floating-point value from f64 leaves.

Inputs:

- `l`: Lowering state.
- `ty`: Destination type, a floating-point scalar, vector or matrix.
- `leaves`: Component values in f64.
- `span`: Source span used by diagnostics.
- `abstract`: Abstract kind of the result, `.None` for a concrete value.

Returns:

- A constant value of type `ty`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_const_build_float_value :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
    leaves: []f64,
    span: Diag_Span,
    abstract: Lower_Abstract_Kind = .None,
) -> (
    Lower_Value,
    bool,
) {
    // The destination must be a floating-point type.
    shape, ok := lower_get_shape_info(l, ty)
    if !ok || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(l, span, "internal-error", "internal error: invalid floating result type")
        return {}, false
    }
    // Every leaf must round to the destination kind.
    for f in leaves {
        if !lower_const_float_representable(f, shape.scalar_kind, abstract) {
            lower_report(
                l,
                span,
                "const-eval",
                "floating-point constant result is not representable",
            )
            return {}, false
        }
    }
    result_vtype := Lower_VType {
        ty       = ty,
        abstract = abstract,
    }
    // Scalar results carry exactly one leaf.
    if shape.kind == .Scalar {
        if len(leaves) != 1 {
            lower_report(
                l,
                span,
                "internal-error",
                "internal error: invalid scalar result constant",
            )
            return {}, false
        }
        // Abstract floats keep their f64 leaf; concrete kinds narrow it.
        leaf: Ir_Scalar_Value
        if abstract == .Float {
            leaf = leaves[0]
        } else {
            leaf = lower_math_scalar_from_float(shape.scalar_kind, leaves[0])
        }
        return Lower_Value {
                ty        = result_vtype,
                is_const  = true,
                const_val = Ir_Const_Scalar{leaf},
            }, true
    }
    // Aggregates store one leaf per component.
    expected := int(shape.size)
    if shape.kind == .Matrix {
        expected = int(shape.columns) * int(shape.rows)
    }
    if len(leaves) != expected {
        lower_report(l, span, "internal-error", "internal error: invalid aggregate result constant")
        return {}, false
    }
    comps := make([]Ir_Const_Value, expected)
    for f, i in leaves {
        leaf: Ir_Scalar_Value =
            abstract == .Float ? f : lower_math_scalar_from_float(shape.scalar_kind, f)
        comps[i] = Ir_Const_Scalar{leaf}
    }
    return Lower_Value {
            ty = result_vtype,
            is_const = true,
            const_val = Ir_Const_Composite{components = comps},
        }, true
}

/*
Builds a constant scalar or vector value from typed scalar leaves.

Inputs:

- `l`: Lowering state.
- `ty`: Destination type, a non-matrix scalar or vector.
- `leaves`: Component leaves already in the destination element kind.
- `span`: Source span used by diagnostics.

Returns:

- A constant value of type `ty`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_const_build_scalar_leaves :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
    leaves: []Ir_Scalar_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The destination must be a scalar or vector type.
    shape, ok := lower_get_shape_info(l, ty)
    if !ok || shape.kind == .Matrix {
        lower_report(l, span, "internal-error", "internal error: invalid constant result type")
        return {}, false
    }
    // Scalars need exactly one leaf.
    if shape.kind == .Scalar {
        if len(leaves) != 1 {
            lower_report(l, span, "internal-error", "internal error: invalid scalar constant")
            return {}, false
        }
        return lower_value_const(ty, Ir_Const_Scalar{leaves[0]}), true
    }
    if len(leaves) != int(shape.size) {
        lower_report(l, span, "internal-error", "internal error: invalid vector constant")
        return {}, false
    }
    // Vectors are stored as flat scalar components.
    comps := make([]Ir_Const_Value, len(leaves))
    for leaf, i in leaves {
        comps[i] = Ir_Const_Scalar{leaf}
    }
    return lower_value_const(ty, Ir_Const_Composite{components = comps}), true
}

/*
Computes the determinant of a square matrix given in column-major order.

Inputs:

- `m`: `n * n` component values in column-major order.
- `n`: Matrix dimension, 1 to 4.

Returns:

- The determinant of `m`.
*/
@(private = "file")
lower_determinant_leaves :: proc(m: []f64, n: int) -> f64 {
    if n == 1 {
        return m[0]
    }
    // 2x2 layout is [c0r0, c0r1, c1r0, c1r1].
    if n == 2 {
        return m[0] * m[3] - m[2] * m[1]
    }
    sum: f64 = 0
    sign: f64 = 1
    // Expand along the first row with alternating cofactor signs.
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
        sum += sign * m[col * n] * lower_determinant_leaves(minor[:count], n - 1)
        sign = -sign
    }
    return sum
}

/*
Lowers a call to a WGSL builtin function.

Math builtins are dispatched first through the name tables, then the
remaining builtins are matched against the switch below. Template type
arguments are only accepted by the builtins that need them.

Inputs:

- `l`: Lowering state.
- `callee`: Callee template holding the builtin name and template arguments.
- `arg_exprs`: Argument expressions in source order.
- `span`: Source span of the call.

Returns:

- The lowered value (`void` for statement-like builtins) and `true`, or a
  zero value and `false` after reporting.
*/
lower_builtin_call :: proc(
    l: ^Lower_Context,
    callee: Wgsl_Ident_Template,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    name := callee.name

    if len(callee.template_args) > 0 &&
       name != "bitcast" &&
       name != "coopLoad" &&
       name != "coopLoadT" &&
       name != "bufferView" &&
       name != "bufferArrayView" {
        lower_report(l, span, "invalid-call", "builtin '%s' does not take template arguments", name)
        return {}, false
    }

    // Unary math.
    if fun, kind, ok := lower_math_fun_for_unary(name); ok {
        return lower_unary_math(l, name, fun, kind, arg_exprs, span)
    }
    // Binary math.
    if fun, kind, ok := lower_math_fun_for_binary(name); ok && name != "mix" {
        return lower_binary_math(l, name, fun, kind, arg_exprs, span)
    }
    // Ternary math.
    if fun, kind, ok := lower_math_fun_for_ternary(name); ok {
        return lower_ternary_math(l, name, fun, kind, arg_exprs, span)
    }

    switch name {
    case "bitcast":
        return lower_builtin_bitcast(l, callee, arg_exprs, span)
    case "select":
        return lower_builtin_select(l, arg_exprs, span)
    case "all":
        return lower_builtin_all_any(l, true, arg_exprs, span)
    case "any":
        return lower_builtin_all_any(l, false, arg_exprs, span)
    case "arrayLength":
        return lower_builtin_array_length(l, arg_exprs, span)
    case "workgroupBarrier":
        return lower_builtin_barrier(l, .Workgroup, arg_exprs, span)
    case "storageBarrier":
        return lower_builtin_barrier(l, .Storage, arg_exprs, span)
    case "textureBarrier":
        return lower_builtin_barrier(l, .Texture, arg_exprs, span)
    case "bufferView", "bufferArrayView", "bufferLength":
        return lower_builtin_buffer_view(l, name, callee, arg_exprs, span)
    case "subgroupBarrier":
        return lower_builtin_subgroup_barrier(l, arg_exprs, span)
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
        return lower_builtin_subgroup_collective(l, name, arg_exprs, span)
    case "subgroupBallot":
        return lower_builtin_subgroup_ballot(l, arg_exprs, span)
    case "subgroupElect":
        return lower_builtin_subgroup_elect(l, arg_exprs, span)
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
        return lower_builtin_subgroup_gather(l, name, arg_exprs, span)
    case "dpdx":
        return lower_builtin_derivative(l, .X, .None, arg_exprs, span)
    case "dpdxCoarse":
        return lower_builtin_derivative(l, .X, .Coarse, arg_exprs, span)
    case "dpdxFine":
        return lower_builtin_derivative(l, .X, .Fine, arg_exprs, span)
    case "dpdy":
        return lower_builtin_derivative(l, .Y, .None, arg_exprs, span)
    case "dpdyCoarse":
        return lower_builtin_derivative(l, .Y, .Coarse, arg_exprs, span)
    case "dpdyFine":
        return lower_builtin_derivative(l, .Y, .Fine, arg_exprs, span)
    case "fwidth":
        return lower_builtin_derivative(l, .Width, .None, arg_exprs, span)
    case "fwidthCoarse":
        return lower_builtin_derivative(l, .Width, .Coarse, arg_exprs, span)
    case "fwidthFine":
        return lower_builtin_derivative(l, .Width, .Fine, arg_exprs, span)
    case "dot":
        return lower_builtin_dot(l, arg_exprs, span)
    case "dot4I8Packed":
        return lower_builtin_dot4_packed(l, true, arg_exprs, span)
    case "dot4U8Packed":
        return lower_builtin_dot4_packed(l, false, arg_exprs, span)
    case "pack4xI8":
        return lower_builtin_pack4x8_int(l, true, false, arg_exprs, span)
    case "pack4xU8":
        return lower_builtin_pack4x8_int(l, false, false, arg_exprs, span)
    case "pack4xI8Clamp":
        return lower_builtin_pack4x8_int(l, true, true, arg_exprs, span)
    case "pack4xU8Clamp":
        return lower_builtin_pack4x8_int(l, false, true, arg_exprs, span)
    case "unpack4xI8":
        return lower_builtin_unpack4x8_int(l, true, arg_exprs, span)
    case "unpack4xU8":
        return lower_builtin_unpack4x8_int(l, false, arg_exprs, span)
    case "cross":
        return lower_builtin_cross(l, arg_exprs, span)
    case "length":
        return lower_builtin_length(l, arg_exprs, span)
    case "distance":
        return lower_builtin_distance(l, arg_exprs, span)
    case "normalize":
        return lower_builtin_normalize(l, arg_exprs, span)
    case "reflect":
        return lower_builtin_reflect(l, arg_exprs, span)
    case "refract":
        return lower_builtin_refract(l, arg_exprs, span)
    case "faceForward":
        return lower_builtin_face_forward(l, arg_exprs, span)
    case "determinant":
        return lower_builtin_determinant(l, arg_exprs, span)
    case "transpose":
        return lower_builtin_transpose(l, arg_exprs, span)
    case "mix":
        return lower_builtin_mix(l, arg_exprs, span)
    case "ldexp":
        return lower_builtin_ldexp(l, arg_exprs, span)
    case "extractBits":
        return lower_builtin_extract_bits(l, arg_exprs, span)
    case "insertBits":
        return lower_builtin_insert_bits(l, arg_exprs, span)
    case "pack4x8snorm":
        return lower_builtin_pack(l, .Pack4x8_Snorm, 4, arg_exprs, span)
    case "pack4x8unorm":
        return lower_builtin_pack(l, .Pack4x8_Unorm, 4, arg_exprs, span)
    case "pack2x16snorm":
        return lower_builtin_pack(l, .Pack2x16_Snorm, 2, arg_exprs, span)
    case "pack2x16unorm":
        return lower_builtin_pack(l, .Pack2x16_Unorm, 2, arg_exprs, span)
    case "pack2x16float":
        return lower_builtin_pack(l, .Pack2x16_Float, 2, arg_exprs, span)
    case "unpack4x8snorm":
        return lower_builtin_unpack(l, .Unpack4x8_Snorm, 4, arg_exprs, span)
    case "unpack4x8unorm":
        return lower_builtin_unpack(l, .Unpack4x8_Unorm, 4, arg_exprs, span)
    case "unpack2x16snorm":
        return lower_builtin_unpack(l, .Unpack2x16_Snorm, 2, arg_exprs, span)
    case "unpack2x16unorm":
        return lower_builtin_unpack(l, .Unpack2x16_Unorm, 2, arg_exprs, span)
    case "unpack2x16float":
        return lower_builtin_unpack(l, .Unpack2x16_Float, 2, arg_exprs, span)
    case "textureSample",
         "textureSampleBias",
         "textureSampleLevel",
         "textureSampleGrad",
         "textureSampleCompare",
         "textureSampleCompareLevel",
         "textureSampleBaseClampToEdge":
        return lower_builtin_texture_sample(l, name, arg_exprs, span)
    case "textureLoad":
        return lower_builtin_texture_load(l, arg_exprs, span)
    case "textureStore":
        return lower_builtin_texture_store(l, arg_exprs, span)
    case "textureAtomicMin",
         "textureAtomicMax",
         "textureAtomicAdd",
         "textureAtomicAnd",
         "textureAtomicOr",
         "textureAtomicXor":
        return lower_builtin_texture_atomic(l, name, arg_exprs, span)
    case "debugPrintf":
        return lower_builtin_debug_printf(l, arg_exprs, span)
    case "coopLoad":
        return lower_builtin_coop_load(l, callee, false, arg_exprs, span)
    case "coopLoadT":
        return lower_builtin_coop_load(l, callee, true, arg_exprs, span)
    case "coopStore":
        return lower_builtin_coop_store(l, false, arg_exprs, span)
    case "coopStoreT":
        return lower_builtin_coop_store(l, true, arg_exprs, span)
    case "coopMultiplyAdd":
        return lower_builtin_coop_multiply_add(l, arg_exprs, span)
    case "rayQueryInitialize",
         "rayQueryProceed",
         "rayQueryGenerateIntersection",
         "rayQueryConfirmIntersection",
         "rayQueryTerminate",
         "rayQueryGetCommittedIntersection",
         "rayQueryGetCandidateIntersection":
        return lower_builtin_ray_query(l, name, arg_exprs, span)
    case "traceRay":
        return lower_builtin_trace_ray(l, arg_exprs, span)
    case "hitObjectTraceRay",
         "hitObjectRecordMiss",
         "hitObjectRecordFromQuery",
         "hitObjectRecordEmpty",
         "hitObjectExecuteShader",
         "hitObjectIsEmpty",
         "hitObjectIsHit",
         "hitObjectIsMiss",
         "hitObjectGetIntersection":
        return lower_builtin_hit_object(l, name, arg_exprs, span)
    case "reorderThread":
        return lower_builtin_reorder_thread(l, arg_exprs, span)
    case "textureDimensions", "textureNumLayers", "textureNumLevels", "textureNumSamples":
        return lower_builtin_texture_query(l, name, arg_exprs, span)
    case "textureGather", "textureGatherCompare":
        return lower_builtin_texture_gather(l, name, arg_exprs, span)
    case "workgroupUniformLoad":
        return lower_builtin_workgroup_uniform_load(l, arg_exprs, span)
    case "frexp":
        return lower_builtin_frexp_modf(l, true, arg_exprs, span)
    case "modf":
        return lower_builtin_frexp_modf(l, false, arg_exprs, span)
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
        return lower_builtin_atomic(l, name, arg_exprs, span)
    }

    lower_report(l, span, "unknown-function", "unknown function '%s'", name)
    return {}, false
}

// Simple builtins

/*
Lowers `bitcast<T>(e)`.

The operand is materialized to its default concrete type, both types are
checked for the same total bit width, and the payload is either reinterpreted
at compile time or emitted as an `Ir_Expr_Bitcast`.

Inputs:

- `l`: Lowering state.
- `callee`: Callee template holding the destination type.
- `arg_exprs`: Operand expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- The bitcast result value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_bitcast :: proc(
    l: ^Lower_Context,
    callee: Wgsl_Ident_Template,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // One operand and exactly one template type argument are required.
    if len(arg_exprs) != 1 {
        lower_report(l, span, "invalid-call", "'bitcast' expects one argument")
        return {}, false
    }
    if len(callee.template_args) != 1 {
        lower_report(l, span, "invalid-call", "'bitcast' expects one template argument")
        return {}, false
    }
    // The destination type comes from the single template argument.
    target := lower_resolve_type_expr(l, callee.template_args[0])
    if target == INVALID_TYPE {
        return {}, false
    }
    arg, ok := lower_eval_expr_hint(l, arg_exprs[0], target)
    if !ok {
        return {}, false
    }
    // An abstract operand has no bit pattern until it is materialized.
    if arg.ty.abstract != .None {
        materialized, mok := lower_materialize_abstract_default_silent(l, arg)
        if !mok {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-bitcast",
                "cannot materialize the operand of 'bitcast'",
            )
            return {}, false
        }
        arg = materialized
    }
    // Only numeric scalars and vectors can be bitcast.
    if !lower_numeric_width(l, arg.ty.ty) || !lower_numeric_width(l, target) {
        lower_report(
            l,
            span,
            "invalid-bitcast",
            "'bitcast' requires numeric scalar or vector types",
        )
        return {}, false
    }
    // WGSL requires both types to have the same total bit width.
    from_bits, _ := lower_numeric_bit_width(l, arg.ty.ty)
    to_bits, _ := lower_numeric_bit_width(l, target)
    if from_bits != to_bits {
        lower_report(
            l,
            span,
            "invalid-bitcast",
            "'bitcast' requires types of equal bit width (found %d and %d bits)",
            from_bits,
            to_bits,
        )
        return {}, false
    }
    // Constant bitcasts are folded into a constant of the target type.
    if l.const_ctx {
        if !arg.is_const {
            lower_report(l, span, "not-constant", "bitcast operand is not a constant expression")
            return {}, false
        }
        folded, fold_ok := lower_bitcast_const_fold(l, arg, target, span)
        if !fold_ok {
            return {}, false
        }
        return lower_value_const(target, folded), true
    }
    // Otherwise emit a runtime bitcast expression.
    arg_expr, eok := lower_ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    result := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Bitcast{expr = arg_expr},
        ty = target,
        span = span,
    })
    return lower_value_runtime(target, result), true
}

/*
Reports whether a type is a numeric scalar or vector, i.e. one that has a
well-defined bit width.

Matrices, bools and unknown types are rejected. Despite the name this mirrors
`lower_numeric_bit_width`, which also requires a bit width to exist.

Inputs:

- `l`: Lowering state.
- `ty`: Type to test.

Returns:

- `true` when `ty` is a non-bool scalar or vector type.
*/
@(private = "file")
lower_numeric_width :: proc(l: ^Lower_Context, ty: Ir_Type_Handle) -> bool {
    // Unknown types fail the shape query; matrices and bools have no bit width.
    shape, ok := lower_get_shape_info(l, ty)
    return ok && shape.kind != .Matrix && shape.scalar_kind != .Bool
}

/*
Computes the total bit width of a numeric scalar or vector type.

Inputs:

- `l`: Lowering state.
- `ty`: Type to measure; must be a non-bool scalar or vector.

Returns:

- `bits`: Total bit width, counting every vector component.
- `ok`: `false` for matrices, bools and unknown types.
*/
@(private = "file")
lower_numeric_bit_width :: proc(l: ^Lower_Context, ty: Ir_Type_Handle) -> (bits: int, ok: bool) {
    shape, shape_ok := lower_get_shape_info(l, ty)
    if !shape_ok || shape.kind == .Matrix || shape.scalar_kind == .Bool {
        return 0, false
    }
    // `ir_scalar_kind_size` reports bytes, so scale to bits.
    scalar_bits := int(ir_scalar_kind_size(shape.scalar_kind)) * 8
    // Vectors add the width of each component.
    if shape.kind == .Vector {
        return scalar_bits * int(shape.size), true
    }
    return scalar_bits, true
}

/*
Extracts the raw bit pattern of a constant leaf.

Inputs:

- `v`: Constant scalar leaf.
- `kind`: Scalar kind the leaf is expected to have.

Returns:

- The low bits of the leaf and `true`, or `0` and `false` when the leaf does
  not hold a value of `kind`.
*/
@(private = "file")
lower_bitcast_scalar_bits :: proc(v: Ir_Scalar_Value, kind: Ir_Scalar_Kind) -> (u64, bool) {
    // Each kind reinterprets its leaf as an unsigned bit pattern.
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

/*
Rebuilds a constant scalar leaf from a raw bit pattern.

Inputs:

- `bits`: Bit pattern, read from the least significant bit.
- `kind`: Scalar kind to produce.

Returns:

- The leaf of kind `kind` and `true`, or `nil` and `false` for unsupported
  kinds.
*/
@(private = "file")
lower_bitcast_bits_scalar :: proc(bits: u64, kind: Ir_Scalar_Kind) -> (Ir_Scalar_Value, bool) {
    // Each kind reinterprets the low bits as its own value.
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

/*
Folds a constant `bitcast` by moving the payload through a byte buffer.

The source components are serialized least significant byte first and then
re-split into the destination components, which handles scalar-to-vector and
vector-to-scalar conversions with the same code path.

Inputs:

- `l`: Lowering state.
- `arg`: Constant operand value.
- `target_ty`: Destination type, already checked for equal bit width.
- `span`: Source span used by diagnostics.

Returns:

- The folded constant and `true`, or `Ir_Const_Zero` and `false` after
  reporting.
*/
@(private = "file")
lower_bitcast_const_fold :: proc(
    l: ^Lower_Context,
    arg: Lower_Value,
    target_ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    Ir_Const_Value,
    bool,
) {
    // Both shapes must be known.
    from_shape, from_ok := lower_get_shape_info(l, arg.ty.ty)
    to_shape, to_ok := lower_get_shape_info(l, target_ty)
    if !from_ok || !to_ok {
        lower_report(l, span, "internal-error", "internal error: invalid bitcast constant type")
        return Ir_Const_Zero{}, false
    }
    from_leaves, leaves_ok := lower_const_leaves(l, arg.ty.ty, arg.const_val)
    if !leaves_ok || len(from_leaves) == 0 {
        lower_report(l, span, "internal-error", "internal error: invalid bitcast constant")
        return Ir_Const_Zero{}, false
    }
    from_bytes_total, _ := lower_numeric_bit_width(l, arg.ty.ty)
    // Flatten the source constant into a little-endian byte buffer.
    bytes := make([]u8, from_bytes_total / 8)
    src_scalar_bits := int(ir_scalar_kind_size(from_shape.scalar_kind)) * 8
    src_scalar_bytes := src_scalar_bits / 8
    offset := 0
    for leaf in from_leaves {
        bits, bits_ok := lower_bitcast_scalar_bits(leaf, from_shape.scalar_kind)
        if !bits_ok {
            lower_report(l, span, "internal-error", "internal error: invalid bitcast scalar")
            return Ir_Const_Zero{}, false
        }
        for b in 0 ..< src_scalar_bytes {
            bytes[offset + b] = u8(bits >> u64(b * 8))
        }
        offset += src_scalar_bytes
    }
    // Re-split the buffer into the destination component count.
    target_count := to_shape.kind == .Vector ? int(to_shape.size) : 1
    dst_scalar_bytes := int(ir_scalar_kind_size(to_shape.scalar_kind))
    leaves := make([]Ir_Scalar_Value, target_count)
    offset = 0
    for i in 0 ..< target_count {
        bits: u64 = 0
        for b in 0 ..< dst_scalar_bytes {
            bits |= u64(bytes[offset + b]) << u64(b * 8)
        }
        offset += dst_scalar_bytes
        scalar, scalar_ok := lower_bitcast_bits_scalar(bits, to_shape.scalar_kind)
        if !scalar_ok {
            lower_report(l, span, "internal-error", "internal error: invalid bitcast target scalar")
            return Ir_Const_Zero{}, false
        }
        // Non-finite floating-point results are rejected.
        if ir_scalar_kind_is_float(to_shape.scalar_kind) {
            if f, f_ok := lower_scalar_value_to_f64(scalar);
               f_ok && !lower_const_float_representable(f, to_shape.scalar_kind, .None) {
                lower_report(
                    l,
                    span,
                    "const-eval",
                    "bitcast produced a non-finite floating-point value",
                )
                return Ir_Const_Zero{}, false
            }
        }
        leaves[i] = scalar
    }
    // Wrap the leaves into the destination shape.
    if to_shape.kind == .Scalar {
        return Ir_Const_Scalar{leaves[0]}, true
    }
    // Vector results are stored as flat scalar components.
    comps := make([]Ir_Const_Value, target_count)
    for leaf, i in leaves {
        comps[i] = Ir_Const_Scalar{leaf}
    }
    return Ir_Const_Composite{components = comps}, true
}

/*
Lowers `select(f, t, cond)`.

The two value operands are aligned to a common type and the condition must be
a bool scalar or a bool vector matching the result shape. Constant calls are
folded component-wise.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions: false value, true value, condition.
- `span`: Source span of the call.

Returns:

- The selected value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_select :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The three operands are evaluated in source order before any check.
    if len(arg_exprs) != 3 {
        lower_report(l, span, "invalid-call", "'select' expects three arguments")
        return {}, false
    }
    false_val, fok := lower_eval_expr(l, arg_exprs[0])
    if !fok {
        return {}, false
    }
    true_val, tok := lower_eval_expr(l, arg_exprs[1])
    if !tok {
        return {}, false
    }
    cond_val, cok := lower_eval_expr(l, arg_exprs[2])
    if !cok {
        return {}, false
    }
    if lower_value_is_void(false_val) ||
       lower_value_is_void(true_val) ||
       lower_value_is_void(cond_val) {
        lower_report(l, span, "invalid-argument", "void expression cannot be used with 'select'")
        return {}, false
    }
    // Unify false_val and true_val.
    pair := make([]Lower_Value, 2)
    pair[0] = false_val
    pair[1] = true_val
    if !lower_align_args_to_common(l, pair, span) {
        return {}, false
    }
    false_val = pair[0]
    true_val = pair[1]
    result_ty := false_val.ty.ty

    // Condition: bool scalar or vecN<bool>.
    cond, cmok := lower_materialize_default(l, cond_val, arg_exprs[2].span)
    if !cmok {
        return {}, false
    }
    cond_shape, cond_shape_ok := lower_get_shape_info(l, cond.ty.ty)
    if !cond_shape_ok ||
       (cond_shape.kind != .Scalar && cond_shape.kind != .Vector) ||
       cond_shape.scalar_kind != .Bool {
        lower_report(
            l,
            arg_exprs[2].span,
            "invalid-argument",
            "'select' condition must be a bool scalar or vector",
        )
        return {}, false
    }
    result_shape, result_shape_ok := lower_get_shape_info(l, result_ty)
    if !result_shape_ok {
        lower_report(l, span, "invalid-argument", "invalid result type for 'select'")
        return {}, false
    }
    if cond_shape.kind == .Vector {
        if result_shape.kind != .Vector || result_shape.size != cond_shape.size {
            lower_report(
                l,
                arg_exprs[2].span,
                "invalid-argument",
                "'select' condition vector size must match the value type",
            )
            return {}, false
        }
    }

    if false_val.is_const && true_val.is_const && cond.is_const {
        // Fold: choose per component. The abstract kind of the operands is kept so
        // the leaves stay consistent with the type (f64/i64 for abstract values).
        result_vtype := Lower_VType {
            ty       = result_ty,
            abstract = false_val.ty.abstract,
        }
        false_leaves, f_ok := lower_const_leaves(l, result_ty, false_val.const_val)
        true_leaves, t_ok := lower_const_leaves(l, result_ty, true_val.const_val)
        cond_leaves, c_ok := lower_const_leaves(l, cond.ty.ty, cond.const_val)
        if !f_ok || !t_ok || !c_ok || len(false_leaves) != len(true_leaves) {
            return {}, false
        }
        count := len(false_leaves)
        if len(cond_leaves) == 1 && count > 1 {
            broadcast := cond_leaves[0]
            tmp := make([]Ir_Scalar_Value, count)
            for i in 0 ..< count {
                tmp[i] = broadcast
            }
            cond_leaves = tmp
        }
        if len(cond_leaves) != count {
            return {}, false
        }
        out := make([]Ir_Scalar_Value, count)
        for i in 0 ..< count {
            b, is_bool := cond_leaves[i].(bool)
            if !is_bool {
                return {}, false
            }
            out[i] = b ? true_leaves[i] : false_leaves[i]
        }
        if count == 1 && result_shape.kind == .Scalar {
            return Lower_Value {
                    ty        = result_vtype,
                    is_const  = true,
                    const_val = Ir_Const_Scalar{out[0]},
                },
                true
        }
        consts := make([]Ir_Const_Value, count)
        for leaf, i in out {
            consts[i] = Ir_Const_Scalar{leaf}
        }
        return Lower_Value {
                ty        = result_vtype,
                is_const  = true,
                const_val = Ir_Const_Composite{components = consts},
            },
            true
    }

    f_expr, feok := lower_ensure_expr(l, &false_val, span)
    if !feok {
        return {}, false
    }
    t_expr, teok := lower_ensure_expr(l, &true_val, span)
    if !teok {
        return {}, false
    }
    c_expr, ceok := lower_ensure_expr(l, &cond, span)
    if !ceok {
        return {}, false
    }
    result := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Select{condition = c_expr, accept = t_expr, reject = f_expr},
            ty = result_ty,
            span = span,
        })
    return lower_value_runtime(result_ty, result), true
}

/*
Lowers `all(e)` and `any(e)` over a bool scalar or bool vector.

Inputs:

- `l`: Lowering state.
- `is_all`: `true` for `all`, `false` for `any`.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A bool value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_all_any :: proc(
    l: ^Lower_Context,
    is_all: bool,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if len(arg_exprs) != 1 {
        lower_report(l, span, "invalid-call", "'%s' expects one argument", is_all ? "all" : "any")
        return {}, false
    }
    arg, ok := lower_eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    // Materialize so the shape and element kind are concrete.
    materialized_arg, mok := lower_materialize_default(l, arg, arg_exprs[0].span)
    arg = materialized_arg
    if !mok {
        return {}, false
    }
    shape, shape_ok := lower_get_shape_info(l, arg.ty.ty)
    if !shape_ok ||
       shape.scalar_kind != .Bool ||
       (shape.kind != .Vector && shape.kind != .Scalar) {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a boolean scalar or vector",
            is_all ? "all" : "any",
        )
        return {}, false
    }
    // Constant bool vectors are folded here.
    if arg.is_const {
        leaves, leaves_ok := lower_const_leaves(l, arg.ty.ty, arg.const_val)
        if !leaves_ok || len(leaves) == 0 {
            lower_report(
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
                lower_report(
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
        return lower_value_const(lower_type_scalar(l, .Bool), Ir_Const_Scalar{result}), true
    }
    // `all`/`any` of a bool scalar is the scalar itself.
    if shape.kind == .Scalar {
        return arg, true
    }
    // Emit a relational expression over the vector.
    arg_expr, eok := lower_ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    ty_bool := lower_type_scalar(l, .Bool)
    expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Relational{fun = is_all ? .All : .Any, argument = arg_expr},
            ty = ty_bool,
            span = span,
        })
    return lower_value_runtime(ty_bool, expr), true
}

/*
Lowers `arrayLength(p)` for a pointer to a runtime-sized array.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A u32 value holding the element count and `true`, or a zero value and
  `false` after reporting.
*/
@(private = "file")
lower_builtin_array_length :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if len(arg_exprs) != 1 {
        lower_report(l, span, "invalid-call", "'arrayLength' expects one argument")
        return {}, false
    }
    // The size is only known at runtime.
    if !lower_require_runtime_builtin(l, "arrayLength", span) {
        return {}, false
    }
    arg, ok := lower_eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    // The argument must be a pointer.
    ptr_info, is_ptr := lower_type_pointer_info(l, arg.ty.ty)
    if !is_ptr {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'arrayLength' expects a pointer to a runtime-sized array",
        )
        return {}, false
    }
    // Peel the pointer to reach the pointee type.
    base_inner := ir_type_get(l.module, ptr_info.base).inner
    arr, is_arr := base_inner.(Ir_Array_Type)
    if !is_arr {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'arrayLength' expects a pointer to a runtime-sized array",
        )
        return {}, false
    }
    // Fixed-size arrays have no runtime length.
    if _, is_dynamic := arr.size.(Ir_Array_Dynamic); !is_dynamic {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'arrayLength' requires a runtime-sized array",
        )
        return {}, false
    }
    // Emit the array-length expression.
    arg_expr, eok := lower_ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    ty_u32 := lower_type_scalar(l, .U32)
    expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Array_Length{array = arg_expr},
            ty = ty_u32,
            span = span,
        })
    return lower_value_runtime(ty_u32, expr), true
}

/*
Lowers the memory barrier builtins into an `Ir_Stmt_Barrier`.

`workgroupBarrier` and `textureBarrier` are compute-only, and `textureBarrier`
additionally requires the read-write storage texture feature.

Inputs:

- `l`: Lowering state.
- `kind`: Which memory scopes the barrier covers.
- `arg_exprs`: Argument expressions, expected to be empty.
- `span`: Source span of the call.

Returns:

- A void value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_barrier :: proc(
    l: ^Lower_Context,
    kind: Ir_Barrier_Kind,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Barrier builtins take no arguments.
    if len(arg_exprs) != 0 {
        lower_report(l, span, "invalid-call", "barrier builtins take no arguments")
        return {}, false
    }
    // Barriers are only valid in compute shaders.
    lower_set_stage_requirements(l, compute_only = true)
    // `textureBarrier` needs the storage texture feature.
    if kind == .Texture {
        lower_require_module_feature(l, .Readonly_Readwrite_Storage_Textures, span)
    }
    if !lower_require_runtime_builtin(l, "barrier", span) {
        return {}, false
    }
    // Record the barrier in the current block.
    stmt := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Barrier{kind = kind},
        span = span,
    })
    lower_push_pending(l, stmt)
    return lower_value_void(), true
}

/*
Resolves a subgroup collective builtin name to its opcode and collective kind.

Inputs:

- `name`: Builtin name as written in the source.

Returns:

- `op`: Reduction opcode applied to the operand.
- `collective`: Whether the operation reduces or scans the subgroup.
- `ok`: `false` when `name` is not a subgroup collective builtin.
*/
@(private = "file")
lower_subgroup_collective_for_name :: proc(
    name: string,
) -> (
    op: Ir_Subgroup_Collective_Op,
    collective: Ir_Collective_Operation,
    ok: bool,
) {
    // Reductions cover the whole subgroup.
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
    // Scans reuse the same opcodes as the reductions.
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

/*
Resolves a subgroup or quad gather builtin name to its shuffle mode.

Inputs:

- `name`: Builtin name as written in the source.

Returns:

- `mode`: Shuffle or broadcast mode.
- `needs_index`: `true` when the builtin takes an invocation index.
- `ok`: `false` when `name` is not a gather builtin.
*/
@(private = "file")
lower_subgroup_gather_for_name :: proc(
    name: string,
) -> (
    mode: Ir_Subgroup_Gather_Mode,
    needs_index: bool,
    ok: bool,
) {
    // Only the broadcast-first mode needs no invocation index.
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
    // Quad operations address a fixed four-lane group.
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

/*
Reports whether a scalar kind is accepted by the subgroup collectives.

WGSL only defines subgroup arithmetic for i32, u32, f32 and f16.

Inputs:

- `kind`: Scalar kind of the operand.

Returns:

- `true` when `kind` is one of the four supported numeric kinds.
*/
@(private = "file")
lower_subgroup_scalar_numeric_supported :: proc(kind: Ir_Scalar_Kind) -> bool {
    // Subgroup numeric builtins operate on 32-bit integers and 16/32-bit floats.
    return kind == .I32 || kind == .U32 || kind == .F32 || kind == .F16
}

/*
Reads a constant integer value as i64.

Unsigned values that do not fit in i64 are clamped, which keeps range checks
such as the invocation-index limit conservative.

Inputs:

- `val`: Value to inspect; must be a constant integer scalar.

Returns:

- The value as i64 and `true`, or `0` and `false` when `val` is not a
  constant scalar integer.
*/
@(private = "file")
lower_value_const_int_i64 :: proc(val: Lower_Value) -> (i64, bool) {
    // Only constant values carry an integer payload.
    if !val.is_const {
        return 0, false
    }
    // Vectors and aggregates are not integer scalars.
    scalar, is_scalar := val.const_val.(Ir_Const_Scalar)
    if !is_scalar {
        return 0, false
    }
    // Saturate unsigned values that do not fit in i64.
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

/*
Lowers a subgroup reduction or scan builtin.

The operand must already be a concrete scalar or vector whose element kind is
supported by the requested collective.

Inputs:

- `l`: Lowering state.
- `name`: Builtin name, used for diagnostics.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A value of the operand type and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_subgroup_collective :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Resolve the opcode and the collective kind.
    op, collective, recognized := lower_subgroup_collective_for_name(name)
    if !recognized {
        lower_report(
            l,
            span,
            "internal-error",
            "internal error: unknown subgroup operation '%s'",
            name,
        )
        return {}, false
    }
    if len(arg_exprs) != 1 {
        lower_report(l, span, "invalid-call", "'%s' expects one argument", name)
        return {}, false
    }
    // Subgroup operations need the subgroup feature.
    lower_set_stage_requirements(l, not_vertex = true)
    lower_require_module_feature(l, .Subgroups, span)
    // The result must be uniform across the subgroup.
    lower_mark_expr_uniformity_required(l)
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    arg_val, ok := lower_eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    // Materialize the operand before checking its shape.
    arg, mok := lower_materialize_default(l, arg_val, arg_exprs[0].span)
    if !mok {
        return {}, false
    }
    shape, shape_ok := lower_get_shape_info(l, arg.ty.ty)
    if !shape_ok || shape.kind == .Matrix {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a scalar or vector argument",
            name,
        )
        return {}, false
    }
    // Bool collectives take a single bool scalar.
    if op == .All || op == .Any {
        if shape.kind != .Scalar || shape.scalar_kind != .Bool {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'%s' expects a bool scalar",
                name,
            )
            return {}, false
        }
    } else if op == .And || op == .Or || op == .Xor {
        // Bitwise collectives take i32 or u32 values.
        if shape.scalar_kind != .I32 && shape.scalar_kind != .U32 {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'%s' expects an integer scalar or vector argument",
                name,
            )
            return {}, false
        }
    } else if !lower_subgroup_scalar_numeric_supported(shape.scalar_kind) {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects an i32, u32, f32 or f16 scalar or vector argument",
            name,
        )
        return {}, false
    }
    // Emit the collective; the result type matches the operand.
    arg_expr, eok := lower_ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    result_ty := arg.ty.ty
    expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Subgroup_Collective {
                op            = op,
                collective_op = collective,
                argument      = arg_expr,
            },
            ty = result_ty,
            span = span,
            diagnostic_subgroup = l.subgroup_mode,
        })
    return lower_value_runtime(result_ty, expr), true
}

/*
Lowers `subgroupBallot([predicate])` to a `vec4<u32>` bitmask.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Zero or one argument holding the bool predicate.
- `span`: Source span of the call.

Returns:

- A `vec4<u32>` value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_subgroup_ballot :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The predicate is optional.
    if len(arg_exprs) > 1 {
        lower_report(l, span, "invalid-call", "'subgroupBallot' expects zero or one argument")
        return {}, false
    }
    lower_set_stage_requirements(l, not_vertex = true)
    lower_require_module_feature(l, .Subgroups, span)
    lower_mark_expr_uniformity_required(l)
    if !lower_require_runtime_builtin(l, "subgroupBallot", span) {
        return {}, false
    }
    // A missing predicate is left absent so backends default to true.
    predicate: Maybe(Ir_Expr_Handle)
    if len(arg_exprs) == 1 {
        pred_val, ok := lower_eval_expr(l, arg_exprs[0])
        if !ok {
            return {}, false
        }
        pred, mok := lower_materialize_default(l, pred_val, arg_exprs[0].span)
        if !mok {
            return {}, false
        }
        shape, shape_ok := lower_get_shape_info(l, pred.ty.ty)
        if !shape_ok || shape.kind != .Scalar || shape.scalar_kind != .Bool {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'subgroupBallot' expects a bool predicate",
            )
            return {}, false
        }
        pred_expr, eok := lower_ensure_expr(l, &pred, arg_exprs[0].span)
        if !eok {
            return {}, false
        }
        predicate = pred_expr
    }
    // The ballot result is always a vec4<u32> bitmask.
    result_ty := lower_type_vector(l, 4, .U32)
    expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Subgroup_Ballot{predicate = predicate},
            ty = result_ty,
            span = span,
            diagnostic_subgroup = l.subgroup_mode,
        })
    return lower_value_runtime(result_ty, expr), true
}

/*
Lowers `subgroupElect()`, which is true for exactly one invocation.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to be empty.
- `span`: Source span of the call.

Returns:

- A bool value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_subgroup_elect :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if len(arg_exprs) != 0 {
        lower_report(l, span, "invalid-call", "'subgroupElect' takes no arguments")
        return {}, false
    }
    lower_set_stage_requirements(l, not_vertex = true)
    lower_require_module_feature(l, .Subgroups, span)
    lower_mark_expr_uniformity_required(l)
    if !lower_require_runtime_builtin(l, "subgroupElect", span) {
        return {}, false
    }
    // The result is a bool that is true for one invocation.
    result_ty := lower_type_scalar(l, .Bool)
    expr := ir_add_expression(l.module, Ir_Expression {
        kind                = Ir_Expr_Subgroup_Elect{},
        ty                  = result_ty,
        span                = span,
        diagnostic_subgroup = l.subgroup_mode,
    })
    return lower_value_runtime(result_ty, expr), true
}

/*
Lowers the subgroup and quad shuffle/broadcast builtins.

The value operand may be any supported numeric scalar or vector. Modes that
address another invocation take an `i32` or `u32` index; broadcasts require
that index to be a constant expression.

Inputs:

- `l`: Lowering state.
- `name`: Builtin name, used for diagnostics.
- `arg_exprs`: Value operand plus an optional invocation index.
- `span`: Source span of the call.

Returns:

- A value of the operand type and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_subgroup_gather :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Resolve the shuffle mode and its argument count.
    mode, needs_index, recognized := lower_subgroup_gather_for_name(name)
    if !recognized {
        lower_report(
            l,
            span,
            "internal-error",
            "internal error: unknown subgroup gather '%s'",
            name,
        )
        return {}, false
    }
    expected := needs_index ? 2 : 1
    if len(arg_exprs) != expected {
        lower_report(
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
    lower_set_stage_requirements(l, not_vertex = true)
    lower_require_module_feature(l, .Subgroups, span)
    lower_mark_expr_uniformity_required(l)
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    arg_val, ok := lower_eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    // Validate the shuffled value's shape and element kind.
    arg, mok := lower_materialize_default(l, arg_val, arg_exprs[0].span)
    if !mok {
        return {}, false
    }
    shape, shape_ok := lower_get_shape_info(l, arg.ty.ty)
    if !shape_ok ||
       shape.kind == .Matrix ||
       !lower_subgroup_scalar_numeric_supported(shape.scalar_kind) {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects an i32, u32, f32 or f16 scalar or vector value",
            name,
        )
        return {}, false
    }
    arg_expr, eok := lower_ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    // The invocation index is validated separately from the value.
    index: Maybe(Ir_Expr_Handle)
    if needs_index {
        idx_val, idx_ok := lower_eval_expr(l, arg_exprs[1])
        if !idx_ok {
            return {}, false
        }
        // Broadcasts require a constant lane index.
        index_must_be_const := mode == .Broadcast || mode == .Quad_Broadcast
        index_is_const_expr := idx_val.is_const && lower_expr_is_const_expr(l, arg_exprs[1])
        if idx_val.ty.abstract == .None {
            idx_shape, idx_shape_ok := lower_get_shape_info(l, idx_val.ty.ty)
            if !idx_shape_ok ||
               idx_shape.kind != .Scalar ||
               (idx_shape.scalar_kind != .I32 && idx_shape.scalar_kind != .U32) {
                lower_report(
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
                lower_report(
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
            lower_report(
                l,
                arg_exprs[1].span,
                "not-constant",
                "'%s' invocation index must be a constant expression",
                name,
            )
            return {}, false
        }
        if index_is_const_expr {
            int_value, int_ok := lower_value_const_int_i64(idx_val)
            limit: i64 = mode == .Quad_Broadcast ? 4 : 128
            if !int_ok || int_value < 0 || int_value >= limit {
                lower_report(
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
        idx := idx_val
        if idx_val.ty.abstract == .Int {
            converted, cok := lower_coerce_value(
                l,
                idx_val,
                lower_type_scalar(l, .U32),
                arg_exprs[1].span,
            )
            if !cok {
                return {}, false
            }
            idx = converted
        } else if index_is_const_expr && idx_val.ty.abstract == .None {
            idx_shape_pre, idx_shape_pre_ok := lower_get_shape_info(l, idx_val.ty.ty)
            if idx_shape_pre_ok &&
               idx_shape_pre.kind == .Scalar &&
               idx_shape_pre.scalar_kind == .I32 {
                int_value, int_ok := lower_value_const_int_i64(idx_val)
                if int_ok && int_value >= 0 && int_value <= i64(max(u32)) {
                    // Normalize a valid constant i32 invocation index to u32
                    // so backends can emit it as a constant SPIR-V operand.
                    idx = Lower_Value {
                        ty = Lower_VType{ty = lower_type_scalar(l, .U32)},
                        is_const = true,
                        const_expr = idx_val.const_expr,
                        const_val = Ir_Const_Scalar{u32(int_value)},
                    }
                }
            }
        }
        if idx.ty.abstract != .None {
            materialized, materialized_ok := lower_materialize_default(l, idx, arg_exprs[1].span)
            if !materialized_ok {
                return {}, false
            }
            idx = materialized
        }
        idx_shape, idx_shape_ok := lower_get_shape_info(l, idx.ty.ty)
        if !idx_shape_ok ||
           idx_shape.kind != .Scalar ||
           (idx_shape.scalar_kind != .I32 && idx_shape.scalar_kind != .U32) {
            lower_report(
                l,
                arg_exprs[1].span,
                "invalid-argument",
                "'%s' expects an i32 or u32 invocation index",
                name,
            )
            return {}, false
        }
        idx_expr, idx_eok := lower_ensure_expr(l, &idx, arg_exprs[1].span)
        if !idx_eok {
            return {}, false
        }
        index = idx_expr
    }
    result_ty := arg.ty.ty
    expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Subgroup_Gather {
                mode     = mode,
                argument = arg_expr,
                index    = index,
            },
            ty = result_ty,
            span = span,
            diagnostic_subgroup = l.subgroup_mode,
        })
    return lower_value_runtime(result_ty, expr), true
}

/*
Lowers `subgroupBarrier()` into a subgroup `Ir_Stmt_Barrier`.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to be empty.
- `span`: Source span of the call.

Returns:

- A void value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_subgroup_barrier :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if len(arg_exprs) != 0 {
        lower_report(l, span, "invalid-call", "'subgroupBarrier' takes no arguments")
        return {}, false
    }
    // Subgroup barriers are compute-only.
    lower_set_stage_requirements(l, compute_only = true)
    lower_require_module_feature(l, .Subgroups, span)
    if !lower_require_runtime_builtin(l, "subgroupBarrier", span) {
        return {}, false
    }
    // Emit the subgroup barrier statement.
    stmt := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Barrier{kind = .Subgroup},
        span = span,
    })
    lower_push_pending(l, stmt)
    return lower_value_void(), true
}

/*
Lowers the `dpdx`/`dpdy`/`fwidth` family in its coarse, fine and default forms.

Derivatives are fragment-only and require an f32 scalar or vector operand.

Inputs:

- `l`: Lowering state.
- `axis`: Screen-space axis, or `.Width` for `fwidth`.
- `control`: Derivative control, `.None`, `.Coarse` or `.Fine`.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A value of the operand type and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_derivative :: proc(
    l: ^Lower_Context,
    axis: Ir_Derivative_Axis,
    control: Ir_Derivative_Control,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if len(arg_exprs) != 1 {
        lower_report(l, span, "invalid-call", "derivative builtins take one argument")
        return {}, false
    }
    // Derivatives are only defined in fragment shaders.
    lower_set_stage_requirements(l, fragment_only = true)
    lower_mark_expr_uniformity_required(l)
    if !lower_require_runtime_builtin(l, "derivative", span) {
        return {}, false
    }
    arg, ok := lower_eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    // Abstract integers widen to abstract floats first.
    if arg.ty.abstract == .Int {
        converted, cok := lower_abstract_int_to_float(l, arg, arg_exprs[0].span)
        if !cok {
            return {}, false
        }
        arg = converted
    }
    // Materialize the operand to its default concrete type.
    if arg.ty.abstract != .None {
        materialized, mok := lower_materialize_default(l, arg, arg_exprs[0].span)
        if !mok {
            return {}, false
        }
        arg = materialized
    }
    // WGSL derivatives only accept f32 scalars and vectors.
    shape, shape_ok := lower_get_shape_info(l, arg.ty.ty)
    if !shape_ok || shape.kind == .Matrix || shape.scalar_kind != .F32 {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "derivative builtins require an f32 scalar or vector",
        )
        return {}, false
    }
    arg_expr, eok := lower_ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    // Record the derivative with the current uniformity mode.
    expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Derivative{axis = axis, control = control, expr = arg_expr},
            ty = arg.ty.ty,
            span = span,
            diagnostic_derivative = l.derivative_mode,
        })
    return lower_value_runtime(arg.ty.ty, expr), true
}

// Geometric / matrix builtins

/*
Widens abstract integer arguments to abstract floats in place.

Used by the geometric builtins so that a mix of abstract integers, abstract
floats and concrete floats unifies in the later alignment step.

Inputs:

- `l`: Lowering state.
- `vals`: Argument values, updated in place.
- `span`: Source span used by diagnostics.

Returns:

- `true` on success, `false` after reporting a conversion failure.
*/
@(private = "file")
lower_promote_abstract_args_to_float :: proc(
    l: ^Lower_Context,
    vals: []Lower_Value,
    span: Diag_Span,
) -> bool {
    // Abstract integers widen so polymorphic arguments can unify.
    for &val in vals {
        if val.ty.abstract == .Int {
            converted, ok := lower_abstract_int_to_float(l, val, span)
            if !ok {
                return false
            }
            val = converted
        }
    }
    return true
}

/*
Evaluates a fixed-length argument list for a builtin.

Inputs:

- `l`: Lowering state.
- `name`: Builtin name used in diagnostics.
- `arg_exprs`: Argument expressions in source order.
- `expected`: Required argument count.
- `span`: Source span of the call.

Returns:

- The evaluated values and `true`, or `nil` and `false` after reporting.
*/
@(private = "file")
lower_eval_builtin_args :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    expected: int,
    span: Diag_Span,
) -> (
    []Lower_Value,
    bool,
) {
    // Arity is checked before any argument is evaluated.
    if len(arg_exprs) != expected {
        lower_report(l, span, "invalid-call", "'%s' expects %d arguments", name, expected)
        return nil, false
    }
    vals := make([]Lower_Value, expected)
    for arg_expr, i in arg_exprs {
        val, ok := lower_eval_expr(l, arg_expr)
        if !ok {
            return nil, false
        }
        // Void results cannot be used as argument values.
        if lower_value_is_void(val) {
            lower_report(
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

/*
Builds a binary expression used by the packed integer helpers.

Inputs:

- `l`: Lowering state.
- `op`: Binary operator to emit.
- `left`, `right`: Operand expressions.
- `ty`: Type of the result.
- `span`: Source span recorded on the expression.

Returns:

- Handle of the new binary expression.
*/
@(private = "file")
lower_packed_dot_binary_expr :: proc(
    l: ^Lower_Context,
    op: Ir_Binary_Op,
    left, right: Ir_Expr_Handle,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> Ir_Expr_Handle {
    // Wrap the binary operation in a typed expression.
    return ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Binary{op = op, left = left, right = right},
        ty = ty,
        span = span,
    })
}

/*
Builds a u32 literal expression for the packed integer helpers.

Inputs:

- `l`: Lowering state.
- `value`: Literal value.
- `span`: Source span recorded on the expression.

Returns:

- Handle of the new u32 literal expression.
*/
@(private = "file")
lower_packed_dot_literal_u32 :: proc(
    l: ^Lower_Context,
    value: u32,
    span: Diag_Span,
) -> Ir_Expr_Handle {
    // Emit a u32 literal expression.
    return ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Literal{value = value},
        ty = lower_type_scalar(l, .U32),
        span = span,
    })
}

/*
Extracts one 8-bit lane from a packed u32 as a runtime expression.

Signed lanes are sign-extended by shifting the byte up and back down as an
i32, which is what `unpack4xI8` needs.

Inputs:

- `l`: Lowering state.
- `arg`: Expression holding the packed u32 value.
- `lane_index`: Lane to extract, 0 to 3.
- `signed`: `true` to sign-extend the lane.
- `span`: Source span recorded on the new expressions.

Returns:

- Handle of the expression holding the extracted lane.
*/
@(private = "file")
lower_packed_dot_lane_expr :: proc(
    l: ^Lower_Context,
    arg: Ir_Expr_Handle,
    lane_index: int,
    signed: bool,
    span: Diag_Span,
) -> Ir_Expr_Handle {
    u32_ty := lower_type_scalar(l, .U32)
    i32_ty := lower_type_scalar(l, .I32)
    // Move the requested byte down to the low bits.
    shift := lower_packed_dot_literal_u32(l, u32(8 * lane_index), span)
    shifted := lower_packed_dot_binary_expr(l, .Shift_Right, arg, shift, u32_ty, span)
    mask := lower_packed_dot_literal_u32(l, 0xFF, span)
    lane := lower_packed_dot_binary_expr(l, .And, shifted, mask, u32_ty, span)
    // Unsigned lanes are already masked to eight bits.
    if !signed {
        return lane
    }
    // Signed lanes are sign-extended from bit seven.
    as_i32 := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Bitcast{expr = lane},
        ty = i32_ty,
        span = span,
    })
    shl_const := lower_packed_dot_literal_u32(l, u32(24), span)
    shr_const := lower_packed_dot_literal_u32(l, u32(24), span)
    left_shifted := lower_packed_dot_binary_expr(l, .Shift_Left, as_i32, shl_const, i32_ty, span)
    return lower_packed_dot_binary_expr(l, .Shift_Right, left_shifted, shr_const, i32_ty, span)
}

/*
Lowers `dot4I8Packed` and `dot4U8Packed`.

Both forms take two u32 values holding four 8-bit lanes each and return the
sum of the pairwise products.

Inputs:

- `l`: Lowering state.
- `signed`: `true` for `dot4I8Packed`, `false` for `dot4U8Packed`.
- `arg_exprs`: Two argument expressions.
- `span`: Source span of the call.

Returns:

- An i32 or u32 value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_dot4_packed :: proc(
    l: ^Lower_Context,
    signed: bool,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    name := signed ? "dot4I8Packed" : "dot4U8Packed"
    // Both forms require the packed 4x8 dot product feature.
    lower_require_module_feature(l, .Packed_4x8_Integer_Dot_Product, span)
    // Both operands are u32 packings of four 8-bit lanes.
    vals, ok := lower_eval_builtin_args(l, name, arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    u32_ty := lower_type_scalar(l, .U32)
    for i in 0 ..< 2 {
        converted, cok := lower_coerce_value(l, vals[i], u32_ty, arg_exprs[i].span)
        if !cok {
            lower_report(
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
    // The signed form returns i32, the unsigned form u32.
    result_ty := lower_type_scalar(l, signed ? .I32 : .U32)
    // Fold when both operands are constant.
    if vals[0].is_const && vals[1].is_const {
        a_leaves, a_ok := lower_const_leaves(l, vals[0].ty.ty, vals[0].const_val)
        b_leaves, b_ok := lower_const_leaves(l, vals[1].ty.ty, vals[1].const_val)
        if !a_ok || !b_ok || len(a_leaves) != 1 || len(b_leaves) != 1 {
            lower_report(l, span, "internal-error", "internal error: invalid %s constant", name)
            return {}, false
        }
        a_bits := u32(lower_math_scalar_u64(a_leaves[0]))
        b_bits := u32(lower_math_scalar_u64(b_leaves[0]))
        if signed {
            sum: i32 = 0
            for i in 0 ..< 4 {
                av := i32(i8(u8((a_bits >> u32(8 * i)) & 0xFF)))
                bv := i32(i8(u8((b_bits >> u32(8 * i)) & 0xFF)))
                sum += av * bv
            }
            return lower_value_const(result_ty, Ir_Const_Scalar{sum}), true
        }
        sum: u32 = 0
        for i in 0 ..< 4 {
            av := (a_bits >> u32(8 * i)) & 0xFF
            bv := (b_bits >> u32(8 * i)) & 0xFF
            sum += av * bv
        }
        return lower_value_const(result_ty, Ir_Const_Scalar{sum}), true
    }
    // Otherwise emit the dot product as a math expression.
    a_expr, a_ok := lower_ensure_expr(l, &vals[0], arg_exprs[0].span)
    if !a_ok {
        return {}, false
    }
    b_expr, b_ok := lower_ensure_expr(l, &vals[1], arg_exprs[1].span)
    if !b_ok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 2)
    handles[0] = a_expr
    handles[1] = b_expr
    fun: Ir_Math_Fun = signed ? .Dot4_I8_Packed : .Dot4_U8_Packed
    return lower_make_math_value(l, fun, handles, result_ty, span), true
}

/*
Builds a typed integer literal expression for `pack4xI8`/`pack4xU8`.

Inputs:

- `l`: Lowering state.
- `kind`: Scalar kind of the literal.
- `value`: Literal payload.
- `span`: Source span recorded on the expression.

Returns:

- Handle of the new literal expression.
*/
@(private = "file")
lower_packed_int_literal_expr :: proc(
    l: ^Lower_Context,
    kind: Ir_Scalar_Kind,
    value: Ir_Scalar_Value,
    span: Diag_Span,
) -> Ir_Expr_Handle {
    // Emit an integer literal of the requested scalar kind.
    return ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Literal{value = value},
        ty = lower_type_scalar(l, kind),
        span = span,
    })
}

/*
Lowers `pack4xI8`, `pack4xU8`, `pack4xI8Clamp` and `pack4xU8Clamp`.

Each lane is truncated to its low eight bits, optionally clamped to the 8-bit
range first, then packed into bytes 0 to 3 of the result.

Inputs:

- `l`: Lowering state.
- `signed`: `true` for the `I8` forms, ruling the element kind and result.
- `clamp`: `true` for the `Clamp` forms, which saturate each lane.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A u32 value holding the packed lanes and `true`, or a zero value and
  `false` after reporting.
*/
@(private = "file")
lower_builtin_pack4x8_int :: proc(
    l: ^Lower_Context,
    signed: bool,
    clamp: bool,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Pick the diagnostic name for the signedness and clamping mode.
    name: string
    if signed {
        name = clamp ? "pack4xI8Clamp" : "pack4xI8"
    } else {
        name = clamp ? "pack4xU8Clamp" : "pack4xU8"
    }
    // All four forms require the packed 4x8 integer feature.
    lower_require_module_feature(l, .Packed_4x8_Integer_Dot_Product, span)
    vals, ok := lower_eval_builtin_args(l, name, arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    // The operand must be a concrete vec4 of the matching signedness.
    arg_val, mok := lower_materialize_default(l, vals[0], arg_exprs[0].span)
    if !mok {
        return {}, false
    }
    kind: Ir_Scalar_Kind = signed ? .I32 : .U32
    expected := lower_type_vector(l, 4, kind)
    if arg_val.ty.ty != expected {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a vec4<%s> argument",
            name,
            ir_scalar_kind_name(kind),
        )
        return {}, false
    }
    u32_ty := lower_type_scalar(l, .U32)
    result_ty := u32_ty
    // Fold the constant case by packing the four lanes directly.
    if arg_val.is_const {
        leaves, lok := lower_const_leaves(l, arg_val.ty.ty, arg_val.const_val)
        if !lok || len(leaves) != 4 {
            lower_report(l, span, "internal-error", "internal error: invalid %s constant", name)
            return {}, false
        }
        packed: u32 = 0
        // Clamp the lane to its 8-bit range when requested, then mask.
        for leaf, i in leaves {
            byte: u32
            if signed {
                value, vok := lower_math_scalar_signed_i64(leaf)
                if !vok {
                    lower_report(
                        l,
                        span,
                        "internal-error",
                        "internal error: invalid %s constant",
                        name,
                    )
                    return {}, false
                }
                if clamp {
                    value = max(i64(-128), min(i64(127), value))
                }
                byte = u32(value & 0xFF)
            } else {
                value := lower_math_scalar_u64(leaf)
                if clamp {
                    value = min(u64(255), value)
                }
                byte = u32(value & 0xFF)
            }
            packed |= byte << u32(8 * i)
        }
        return lower_value_const(result_ty, Ir_Const_Scalar{packed}), true
    }
    arg_expr, eok := lower_ensure_expr(l, &arg_val, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    comp_ty := lower_type_scalar(l, kind)
    lo: Ir_Expr_Handle
    hi: Ir_Expr_Handle
    if clamp {
        if signed {
            lo = lower_packed_int_literal_expr(l, .I32, i32(-128), span)
            hi = lower_packed_int_literal_expr(l, .I32, i32(127), span)
        } else {
            lo = lower_packed_int_literal_expr(l, .U32, u32(0), span)
            hi = lower_packed_int_literal_expr(l, .U32, u32(255), span)
        }
    }
    // Runtime path: build the packing with masks and shifts.
    accum: Ir_Expr_Handle = lower_packed_int_literal_expr(l, .U32, u32(0), span)
    mask := lower_packed_dot_literal_u32(l, 0xFF, span)
    // Extract, optionally clamp, then place each lane in its byte.
    for i in 0 ..< 4 {
        comp := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Swizzle {
                base       = arg_expr,
                components = [4]u8{u8(i), 0, 0, 0},
                size       = 1,
            },
            ty = comp_ty,
            span = span,
        })
        bits_expr := comp
        if clamp {
            clamp_args := make([]Ir_Expr_Handle, 3)
            clamp_args[0] = comp
            clamp_args[1] = lo
            clamp_args[2] = hi
            bits_expr = ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Math{fun = .Clamp, args = clamp_args},
                ty = comp_ty,
                span = span,
            })
        }
        if signed {
            bits_expr = ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Bitcast{expr = bits_expr},
                ty = u32_ty,
                span = span,
            })
        }
        byte := lower_packed_dot_binary_expr(l, .And, bits_expr, mask, u32_ty, span)
        lane := byte
        if i != 0 {
            shift := lower_packed_dot_literal_u32(l, u32(8 * i), span)
            lane = lower_packed_dot_binary_expr(l, .Shift_Left, byte, shift, u32_ty, span)
        }
        accum = lower_packed_dot_binary_expr(l, .Or, accum, lane, u32_ty, span)
    }
    return lower_value_runtime(result_ty, accum), true
}

/*
Lowers `unpack4xI8` and `unpack4xU8`.

The packed u32 is split into four 8-bit lanes, which are returned as a
`vec4<i32>` (signed lanes) or `vec4<u32>`.

Inputs:

- `l`: Lowering state.
- `signed`: `true` for `unpack4xI8`, `false` for `unpack4xU8`.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A four-component vector value and `true`, or a zero value and `false`
  after reporting.
*/
@(private = "file")
lower_builtin_unpack4x8_int :: proc(
    l: ^Lower_Context,
    signed: bool,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Both forms require the packed 4x8 integer feature.
    name := signed ? "unpack4xI8" : "unpack4xU8"
    lower_require_module_feature(l, .Packed_4x8_Integer_Dot_Product, span)
    vals, ok := lower_eval_builtin_args(l, name, arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    u32_ty := lower_type_scalar(l, .U32)
    // The packed operand is a single u32.
    converted, cok := lower_coerce_value(l, vals[0], u32_ty, arg_exprs[0].span)
    if !cok {
        lower_report(l, arg_exprs[0].span, "invalid-argument", "'%s' expects a u32 argument", name)
        return {}, false
    }
    // The result is a vec4 of i32 or u32 lanes.
    result_kind: Ir_Scalar_Kind = signed ? .I32 : .U32
    result_ty := lower_type_vector(l, 4, result_kind)
    // Fold the constant case by unpacking the four bytes.
    if converted.is_const {
        leaves, lok := lower_const_leaves(l, u32_ty, converted.const_val)
        if !lok || len(leaves) != 1 {
            lower_report(l, span, "internal-error", "internal error: invalid %s constant", name)
            return {}, false
        }
        bits := u32(lower_math_scalar_u64(leaves[0]))
        comps := make([]Ir_Const_Value, 4)
        for i in 0 ..< 4 {
            byte := (bits >> u32(8 * i)) & 0xFF
            if signed {
                comps[i] = Ir_Const_Scalar{i32(i8(u8(byte)))}
            } else {
                comps[i] = Ir_Const_Scalar{u32(byte)}
            }
        }
        return lower_value_const(result_ty, Ir_Const_Composite{components = comps}), true
    }
    arg_expr, eok := lower_ensure_expr(l, &converted, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    // Runtime path: compose the four extracted lanes.
    lanes := make([]Ir_Expr_Handle, 4)
    for i in 0 ..< 4 {
        lanes[i] = lower_packed_dot_lane_expr(l, arg_expr, i, signed, span)
    }
    expr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Compose{components = lanes},
        ty = result_ty,
        span = span,
    })
    return lower_value_runtime(result_ty, expr), true
}

/*
Lowers `dot(e1, e2)` for integer and floating-point vectors.

Constant vectors are folded with per-step representability checks for floats
and width-masked wrapping for integers.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length two.
- `span`: Source span of the call.

Returns:

- A scalar of the vector element kind and `true`, or a zero value and
  `false` after reporting.
*/
@(private = "file")
lower_builtin_dot :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "dot", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    // Both operands must share one vector type.
    if !lower_align_args_to_common(l, vals, span) {
        return {}, false
    }
    // `dot` requires two numeric vectors of equal size.
    shape, shape_ok := lower_get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind != .Vector || shape.scalar_kind == .Bool {
        lower_report(l, span, "invalid-argument", "'dot' expects two numeric vectors")
        return {}, false
    }
    // The result is a scalar of the element kind.
    result_kind: Ir_Scalar_Kind = shape.scalar_kind
    if vals[0].ty.abstract == .Float {
        result_kind = .F32
    }
    result_ty := lower_type_scalar(l, result_kind)
    result_abstract := vals[0].ty.abstract
    // Constant vectors are folded here.
    if vals[0].is_const && vals[1].is_const {
        // Floating-point fold in f64 with representability checks.
        if ir_scalar_kind_is_float(shape.scalar_kind) || result_abstract == .Float {
            a, aok := lower_const_float_leaves(l, vals[0], span)
            b, bok := lower_const_float_leaves(l, vals[1], span)
            if !aok || !bok || len(a) != len(b) {
                return {}, false
            }
            sum: f64 = 0
            for i in 0 ..< len(a) {
                product := a[i] * b[i]
                if !lower_const_float_representable(product, shape.scalar_kind, result_abstract) {
                    lower_report(l, span, "const-eval", "'dot' product is not representable")
                    return {}, false
                }
                sum += product
                if !lower_const_float_representable(sum, shape.scalar_kind, result_abstract) {
                    lower_report(l, span, "const-eval", "'dot' sum is not representable")
                    return {}, false
                }
            }
            result_leaves := [1]f64{sum}
            return lower_const_build_float_value(
                l,
                result_ty,
                result_leaves[:],
                span,
                result_abstract,
            )
        }
        a_leaves, aok := lower_const_leaves(l, vals[0].ty.ty, vals[0].const_val)
        b_leaves, bok := lower_const_leaves(l, vals[1].ty.ty, vals[1].const_val)
        if !aok || !bok || len(a_leaves) != len(b_leaves) {
            lower_report(l, span, "internal-error", "internal error: invalid dot constant")
            return {}, false
        }
        // The abstract integer fold keeps an i64 accumulator.
        if result_abstract == .Int {
            sum: i64 = 0
            for i in 0 ..< len(a_leaves) {
                av, a_ok := lower_math_scalar_signed_i64(a_leaves[i])
                bv, b_ok := lower_math_scalar_signed_i64(b_leaves[i])
                if !a_ok || !b_ok {
                    return {}, false
                }
                prod, prod_ok := lower_const_i64_checked(l, i128(av) * i128(bv), span)
                if !prod_ok {
                    return {}, false
                }
                sum, prod_ok = lower_const_i64_checked(l, i128(sum) + i128(prod), span)
                if !prod_ok {
                    return {}, false
                }
            }
            return Lower_Value {
                    ty = Lower_VType{ty = result_ty, abstract = .Int},
                    is_const = true,
                    const_val = Ir_Const_Scalar{sum},
                }, true
        }
        // The concrete integer fold wraps in the element width.
        width: u64 = shape.scalar_kind == .I64 || shape.scalar_kind == .U64 ? 64 : 32
        mask: u64 = width == 64 ? 0xFFFF_FFFF_FFFF_FFFF : 0xFFFF_FFFF
        if shape.scalar_kind == .I32 || shape.scalar_kind == .I64 {
            sum: i64 = 0
            for i in 0 ..< len(a_leaves) {
                av, a_ok := lower_math_scalar_signed_i64(a_leaves[i])
                bv, b_ok := lower_math_scalar_signed_i64(b_leaves[i])
                if !a_ok || !b_ok {
                    return {}, false
                }
                sum += av * bv
            }
            return lower_value_const(
                    result_ty,
                    Ir_Const_Scalar{lower_math_scalar_from_int(shape.scalar_kind, sum)},
                ),
                true
        }
        sum: u64 = 0
        for i in 0 ..< len(a_leaves) {
            sum =
                (sum +
                    (lower_math_scalar_u64(a_leaves[i]) & mask) *
                        (lower_math_scalar_u64(b_leaves[i]) & mask)) &
                mask
        }
        return lower_value_const(
                result_ty,
                Ir_Const_Scalar{lower_math_scalar_from_int(shape.scalar_kind, i64(sum))},
            ),
            true
    }
    // Emit the runtime dot product.
    handles := make([]Ir_Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := lower_ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return lower_make_math_value(l, .Dot, handles, result_ty, span), true
}

/*
Lowers `cross(e1, e2)` for `vec3` floating-point vectors.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length two.
- `span`: Source span of the call.

Returns:

- A `vec3` of the element kind and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_cross :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "cross", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    // Abstract integers widen so the operands can unify.
    if !lower_promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    if !lower_align_args_to_common(l, vals, span) {
        return {}, false
    }
    // `cross` is only defined for vec3 of floating-point values.
    shape, shape_ok := lower_get_shape_info(l, vals[0].ty.ty)
    if !shape_ok ||
       shape.kind != .Vector ||
       shape.size != 3 ||
       !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'cross' expects two vec3 of floating-point values",
        )
        return {}, false
    }
    // Fold the constant case with the usual cross formula.
    if vals[0].is_const && vals[1].is_const {
        a, aok := lower_const_float_leaves(l, vals[0], span)
        b, bok := lower_const_float_leaves(l, vals[1], span)
        if !aok || !bok || len(a) != 3 || len(b) != 3 {
            return {}, false
        }
        out := [3]f64 {
            a[1] * b[2] - a[2] * b[1],
            a[2] * b[0] - a[0] * b[2],
            a[0] * b[1] - a[1] * b[0],
        }
        return lower_const_build_float_value(l, vals[0].ty.ty, out[:], span, vals[0].ty.abstract)
    }
    // Emit the runtime cross product.
    handles := make([]Ir_Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := lower_ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return lower_make_math_value(l, .Cross, handles, vals[0].ty.ty, span), true
}

/*
Lowers `length(e)` for a floating-point scalar or vector.

`length` of a scalar is its absolute value; of a vector it is the Euclidean
norm.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A scalar of the element kind and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_length :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "length", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    if !lower_promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    val := vals[0]
    // `length` accepts a float scalar or vector, never a matrix.
    shape, shape_ok := lower_get_shape_info(l, val.ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'length' expects a floating-point scalar or vector",
        )
        return {}, false
    }
    // The result is a scalar of the element kind.
    result_ty := lower_type_scalar(l, val.ty.abstract == .Float ? .F32 : shape.scalar_kind)
    // Constant fold: absolute value or Euclidean norm.
    if val.is_const {
        a, aok := lower_const_float_leaves(l, val, span)
        if !aok {
            return {}, false
        }
        // `length` of a scalar is its absolute value.
        if shape.kind == .Scalar {
            result_leaves := [1]f64{abs(a[0])}
            return lower_const_build_float_value(
                l,
                result_ty,
                result_leaves[:],
                span,
                val.ty.abstract,
            )
        }
        sum: f64 = 0
        for x in a {
            square := x * x
            if !lower_const_float_representable(square, shape.scalar_kind, val.ty.abstract) {
                lower_report(
                    l,
                    span,
                    "const-eval",
                    "'length' intermediate value is not representable",
                )
                return {}, false
            }
            sum += square
            if !lower_const_float_representable(sum, shape.scalar_kind, val.ty.abstract) {
                lower_report(
                    l,
                    span,
                    "const-eval",
                    "'length' intermediate value is not representable",
                )
                return {}, false
            }
        }
        result_leaves := [1]f64{math.sqrt(sum)}
        return lower_const_build_float_value(l, result_ty, result_leaves[:], span, val.ty.abstract)
    }
    // Emit the runtime length.
    expr, eok := lower_ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 1)
    handles[0] = expr
    return lower_make_math_value(l, .Length, handles, result_ty, span), true
}

/*
Lowers `distance(e1, e2)` for floating-point scalars or vectors.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length two.
- `span`: Source span of the call.

Returns:

- A scalar of the element kind and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_distance :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "distance", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    if !lower_promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    // Both operands must share one float type.
    if !lower_align_args_to_common(l, vals, span) {
        return {}, false
    }
    // `distance` accepts float scalars or vectors.
    shape, shape_ok := lower_get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'distance' expects two floating-point scalars or vectors",
        )
        return {}, false
    }
    // The result is a scalar of the element kind.
    result_ty := lower_type_scalar(l, vals[0].ty.abstract == .Float ? .F32 : shape.scalar_kind)
    // Constant fold: absolute difference or Euclidean distance.
    if vals[0].is_const && vals[1].is_const {
        a, aok := lower_const_float_leaves(l, vals[0], span)
        b, bok := lower_const_float_leaves(l, vals[1], span)
        if !aok || !bok || len(a) != len(b) {
            return {}, false
        }
        // Scalar distance is the absolute difference.
        if shape.kind == .Scalar {
            diff := a[0] - b[0]
            if !lower_const_float_representable(diff, shape.scalar_kind, vals[0].ty.abstract) {
                lower_report(
                    l,
                    span,
                    "const-eval",
                    "'distance' intermediate value is not representable",
                )
                return {}, false
            }
            result_leaves := [1]f64{abs(diff)}
            return lower_const_build_float_value(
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
            if !lower_const_float_representable(diff, shape.scalar_kind, vals[0].ty.abstract) {
                lower_report(
                    l,
                    span,
                    "const-eval",
                    "'distance' intermediate value is not representable",
                )
                return {}, false
            }
            square := diff * diff
            if !lower_const_float_representable(square, shape.scalar_kind, vals[0].ty.abstract) {
                lower_report(
                    l,
                    span,
                    "const-eval",
                    "'distance' intermediate value is not representable",
                )
                return {}, false
            }
            sum += square
            if !lower_const_float_representable(sum, shape.scalar_kind, vals[0].ty.abstract) {
                lower_report(
                    l,
                    span,
                    "const-eval",
                    "'distance' intermediate value is not representable",
                )
                return {}, false
            }
        }
        result_leaves := [1]f64{math.sqrt(sum)}
        return lower_const_build_float_value(
            l,
            result_ty,
            result_leaves[:],
            span,
            vals[0].ty.abstract,
        )
    }
    // Emit the runtime distance.
    handles := make([]Ir_Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := lower_ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return lower_make_math_value(l, .Distance, handles, result_ty, span), true
}

/*
Lowers `normalize(e)` for a floating-point vector.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A vector of the element kind and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_normalize :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "normalize", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    // Abstract integers widen to abstract floats.
    if !lower_promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    val := vals[0]
    // `normalize` is only defined for float vectors.
    shape, shape_ok := lower_get_shape_info(l, val.ty.ty)
    if !shape_ok || shape.kind != .Vector || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(l, span, "invalid-argument", "'normalize' expects a floating-point vector")
        return {}, false
    }
    // Constant fold: divide each component by the norm.
    if val.is_const {
        a, aok := lower_const_float_leaves(l, val, span)
        if !aok {
            return {}, false
        }
        sum: f64 = 0
        for x in a {
            sum += x * x
        }
        norm_len := math.sqrt(sum)
        // A zero-length vector has no direction.
        if norm_len == 0.0 {
            lower_report(l, span, "const-eval", "'normalize' cannot normalize a zero-length vector")
            return {}, false
        }
        out := make([]f64, len(a))
        for x, i in a {
            out[i] = x / norm_len
        }
        return lower_const_build_float_value(l, val.ty.ty, out, span, val.ty.abstract)
    }
    // Emit the runtime normalization.
    expr, eok := lower_ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 1)
    handles[0] = expr
    return lower_make_math_value(l, .Normalize, handles, val.ty.ty, span), true
}

/*
Lowers `reflect(e1, e2)` for floating-point vectors.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Incident and normal expressions.
- `span`: Source span of the call.

Returns:

- A vector of the element kind and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_reflect :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "reflect", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    if !lower_promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    // Incident and normal must share one float vector type.
    if !lower_align_args_to_common(l, vals, span) {
        return {}, false
    }
    // `reflect` expects two float vectors.
    shape, shape_ok := lower_get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind != .Vector || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(l, span, "invalid-argument", "'reflect' expects two floating-point vectors")
        return {}, false
    }
    // Fold the constant case: e1 - 2 * dot(e2, e1) * e2.
    if vals[0].is_const && vals[1].is_const {
        incident, iok := lower_const_float_leaves(l, vals[0], span)
        normal, nok := lower_const_float_leaves(l, vals[1], span)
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
        return lower_const_build_float_value(l, vals[0].ty.ty, out, span, vals[0].ty.abstract)
    }
    // Emit the runtime reflection.
    handles := make([]Ir_Expr_Handle, 2)
    for val, i in vals {
        v := val
        expr, eok := lower_ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return lower_make_math_value(l, .Reflect, handles, vals[0].ty.ty, span), true
}

/*
Lowers `refract(e1, e2, eta)` for floating-point vectors.

The third operand is a scalar index of refraction with the same element kind
as the vectors.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Incident, normal and eta expressions.
- `span`: Source span of the call.

Returns:

- A vector of the element kind and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_refract :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "refract", arg_exprs, 3, span)
    if !ok {
        return {}, false
    }
    if !lower_promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    // Incident and normal must share one float vector type.
    pair := make([]Lower_Value, 2)
    pair[0] = vals[0]
    pair[1] = vals[1]
    if !lower_align_args_to_common(l, pair, span) {
        return {}, false
    }
    vals[0] = pair[0]
    vals[1] = pair[1]
    shape, shape_ok := lower_get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind != .Vector || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(l, span, "invalid-argument", "'refract' expects two floating-point vectors")
        return {}, false
    }
    // `eta` is a scalar of the same element kind.
    eta := vals[2]
    if vals[0].ty.abstract == .None && eta.ty.abstract != .None {
        converted, cok := lower_coerce_value(l, eta, lower_type_scalar(l, shape.scalar_kind), span)
        if !cok {
            return {}, false
        }
        eta = converted
    }
    // Abstract operands must share one abstract kind.
    if eta.ty.ty != lower_type_scalar(l, shape.scalar_kind) ||
       (vals[0].ty.abstract != .None && eta.ty.abstract != vals[0].ty.abstract) {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'refract' expects a scalar eta with the same element type",
        )
        return {}, false
    }
    // Fold the constant case with the total-internal-reflection branch.
    if vals[0].is_const && vals[1].is_const && eta.is_const {
        incident, iok := lower_const_float_leaves(l, vals[0], span)
        normal, nok := lower_const_float_leaves(l, vals[1], span)
        eta_scalar, eok := lower_const_leaves(l, eta.ty.ty, eta.const_val)
        if !iok || !nok || !eok || len(eta_scalar) != 1 || len(incident) != len(normal) {
            return {}, false
        }
        eta_val, eta_ok := lower_scalar_value_to_f64(eta_scalar[0])
        if !eta_ok {
            return {}, false
        }
        dot_val: f64 = 0
        for i in 0 ..< len(incident) {
            dot_val += normal[i] * incident[i]
        }
        k := 1.0 - eta_val * eta_val * (1.0 - dot_val * dot_val)
        out := make([]f64, len(incident))
        // Total internal reflection yields a zero vector.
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
        return lower_const_build_float_value(l, vals[0].ty.ty, out, span, vals[0].ty.abstract)
    }
    // Emit the runtime refraction.
    handles := make([]Ir_Expr_Handle, 3)
    for val, i in vals {
        v := val
        expr, eok := lower_ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return lower_make_math_value(l, .Refract, handles, vals[0].ty.ty, span), true
}

/*
Lowers `faceForward(e1, e2, e3)` for floating-point vectors.

The result is `e1` when `dot(e2, e3)` is negative and `-e1` otherwise.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Three vector expressions.
- `span`: Source span of the call.

Returns:

- A vector of the element kind and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_face_forward :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "faceForward", arg_exprs, 3, span)
    if !ok {
        return {}, false
    }
    if !lower_promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    // All three operands must share one float vector type.
    if !lower_align_args_to_common(l, vals, span) {
        return {}, false
    }
    // `faceForward` expects three float vectors.
    shape, shape_ok := lower_get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind != .Vector || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'faceForward' expects three floating-point vectors",
        )
        return {}, false
    }
    // Fold the constant case using the sign of dot(e2, e3).
    if vals[0].is_const && vals[1].is_const && vals[2].is_const {
        e1, ok1 := lower_const_float_leaves(l, vals[0], span)
        e2, ok2 := lower_const_float_leaves(l, vals[1], span)
        e3, ok3 := lower_const_float_leaves(l, vals[2], span)
        if !ok1 || !ok2 || !ok3 || len(e1) != len(e2) || len(e1) != len(e3) {
            return {}, false
        }
        dot_val: f64 = 0
        for i in 0 ..< len(e2) {
            dot_val += e2[i] * e3[i]
        }
        // Negate unless the dot product is already negative.
        negate := !(dot_val < 0.0)
        out := make([]f64, len(e1))
        for i in 0 ..< len(e1) {
            out[i] = negate ? -e1[i] : e1[i]
        }
        return lower_const_build_float_value(l, vals[0].ty.ty, out, span, vals[0].ty.abstract)
    }
    // Emit the runtime face-forward.
    handles := make([]Ir_Expr_Handle, 3)
    for val, i in vals {
        v := val
        expr, eok := lower_ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return lower_make_math_value(l, .Face_Forward, handles, vals[0].ty.ty, span), true
}

/*
Lowers `determinant(m)` for a square floating-point matrix.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A scalar of the element kind and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_determinant :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "determinant", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    val := vals[0]
    // Abstract integers widen to abstract floats.
    if val.ty.abstract == .Int {
        converted, cok := lower_abstract_int_to_float(l, val, span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    // `determinant` requires a square float matrix.
    shape, shape_ok := lower_get_shape_info(l, val.ty.ty)
    if !shape_ok ||
       shape.kind != .Matrix ||
       shape.columns != shape.rows ||
       !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'determinant' expects a square floating-point matrix",
        )
        return {}, false
    }
    // The result is a scalar of the element kind.
    result_ty := lower_type_scalar(l, val.ty.abstract == .Float ? .F32 : shape.scalar_kind)
    // Fold the constant case with the matrix determinant.
    if val.is_const {
        m, mok2 := lower_const_float_leaves(l, val, span)
        if !mok2 {
            return {}, false
        }
        n := int(shape.columns)
        if len(m) != n * n {
            lower_report(l, span, "internal-error", "internal error: invalid determinant constant")
            return {}, false
        }
        result_leaves := [1]f64{lower_determinant_leaves(m, n)}
        return lower_const_build_float_value(l, result_ty, result_leaves[:], span, val.ty.abstract)
    }
    // Emit the runtime determinant.
    expr, eok := lower_ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 1)
    handles[0] = expr
    return lower_make_math_value(l, .Determinant, handles, result_ty, span), true
}

/*
Lowers `transpose(m)` for a floating-point matrix.

The result is a `rows x columns` matrix of the original element kind.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A transposed matrix value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_transpose :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "transpose", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    val := vals[0]
    // Abstract integers widen to abstract floats.
    if val.ty.abstract == .Int {
        converted, cok := lower_abstract_int_to_float(l, val, span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    // `transpose` requires a float matrix.
    shape, shape_ok := lower_get_shape_info(l, val.ty.ty)
    if !shape_ok || shape.kind != .Matrix || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(l, span, "invalid-argument", "'transpose' expects a floating-point matrix")
        return {}, false
    }
    // The result swaps the column and row counts.
    result_kind := val.ty.abstract == .Float ? .F32 : shape.scalar_kind
    result_ty := lower_type_matrix(l, shape.rows, shape.columns, result_kind)
    // Fold the constant case by swapping the two indices.
    if val.is_const {
        m, mok2 := lower_const_float_leaves(l, val, span)
        if !mok2 {
            return {}, false
        }
        cols := int(shape.columns)
        rows := int(shape.rows)
        if len(m) != cols * rows {
            lower_report(l, span, "internal-error", "internal error: invalid transpose constant")
            return {}, false
        }
        out := make([]f64, len(m))
        for col in 0 ..< cols {
            for row in 0 ..< rows {
                out[row * cols + col] = m[col * rows + row]
            }
        }
        return lower_const_build_float_value(l, result_ty, out, span, val.ty.abstract)
    }
    // Emit the runtime transpose.
    expr, eok := lower_ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 1)
    handles[0] = expr
    return lower_make_math_value(l, .Transpose, handles, result_ty, span), true
}

/*
Lowers `mix(e1, e2, e3)` for floating-point scalars and vectors.

Unlike the builtin table entries, the weight `e3` may be a scalar even when
`e1` and `e2` are vectors.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Two endpoints and the interpolation weight.
- `span`: Source span of the call.

Returns:

- A value of the endpoint type and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_mix :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "mix", arg_exprs, 3, span)
    if !ok {
        return {}, false
    }
    // Abstract integers widen so the operands can unify.
    if !lower_promote_abstract_args_to_float(l, vals, span) {
        return {}, false
    }
    // The two interpolation endpoints must share one type.
    pair := make([]Lower_Value, 2)
    pair[0] = vals[0]
    pair[1] = vals[1]
    if !lower_align_args_to_common(l, pair, span) {
        return {}, false
    }
    vals[0] = pair[0]
    vals[1] = pair[1]
    // `mix` only accepts float scalars and vectors.
    shape, shape_ok := lower_get_shape_info(l, vals[0].ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(l, span, "invalid-argument", "'mix' expects floating-point arguments")
        return {}, false
    }
    // The weight may be a scalar or match the endpoint type.
    t_val := vals[2]
    if vals[0].ty.abstract == .None {
        if t_val.ty.abstract != .None {
            converted, cok := lower_coerce_value(
                l,
                t_val,
                lower_type_scalar(l, shape.scalar_kind),
                span,
            )
            if !cok {
                return {}, false
            }
            t_val = converted
        }
    } else if t_val.ty.abstract != vals[0].ty.abstract {
        lower_report(l, span, "invalid-argument", "'mix' arguments must have a common type")
        return {}, false
    }
    t_ok := t_val.ty.ty == vals[0].ty.ty || t_val.ty.ty == lower_type_scalar(l, shape.scalar_kind)
    if !t_ok {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'mix' third argument must be a scalar or the same vector type",
        )
        return {}, false
    }
    vals[2] = t_val
    // Fold the constant case component-wise.
    if vals[0].is_const && vals[1].is_const && vals[2].is_const {
        xv, xok := lower_const_float_leaves(l, vals[0], span)
        yv, yok := lower_const_float_leaves(l, vals[1], span)
        tv, tok := lower_const_float_leaves(l, vals[2], span)
        if !xok || !yok || !tok || len(xv) != len(yv) || (len(tv) != 1 && len(tv) != len(xv)) {
            lower_report(l, span, "internal-error", "internal error: invalid mix constant")
            return {}, false
        }
        out := make([]f64, len(xv))
        for i in 0 ..< len(xv) {
            t := tv[len(tv) == 1 ? 0 : i]
            out[i] = xv[i] * (1.0 - t) + yv[i] * t
        }
        return lower_const_build_float_value(l, vals[0].ty.ty, out, span, vals[0].ty.abstract)
    }
    // Emit the runtime mix.
    handles := make([]Ir_Expr_Handle, 3)
    for val, i in vals {
        v := val
        expr, eok := lower_ensure_expr(l, &v, span)
        if !eok {
            return {}, false
        }
        handles[i] = expr
    }
    return lower_make_math_value(l, .Mix, handles, vals[0].ty.ty, span), true
}

/*
Lowers `ldexp(e1, e2)`: `e1` scaled by two to the power of the exponent.

The exponent must be `i32` with the same shape as the value operand.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Value and exponent expressions.
- `span`: Source span of the call.

Returns:

- A value of the value operand type and `true`, or a zero value and `false`
  after reporting.
*/
@(private = "file")
lower_builtin_ldexp :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "ldexp", arg_exprs, 2, span)
    if !ok {
        return {}, false
    }
    x := vals[0]
    // Abstract integers widen to abstract floats.
    if x.ty.abstract == .Int {
        converted, cok := lower_abstract_int_to_float(l, x, span)
        if !cok {
            return {}, false
        }
        x = converted
    }
    // The value must be a float scalar or vector.
    shape, shape_ok := lower_get_shape_info(l, x.ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir_scalar_kind_is_float(shape.scalar_kind) {
        lower_report(l, span, "invalid-argument", "'ldexp' expects a floating-point value first")
        return {}, false
    }
    // The exponent is i32 with the same shape as the value.
    exp_target: Ir_Type_Handle
    if shape.kind == .Vector {
        exp_target = lower_type_vector(l, shape.size, .I32)
    } else {
        exp_target = lower_type_scalar(l, .I32)
    }
    exp_val := vals[1]
    if exp_val.ty.abstract != .None {
        converted, cok := lower_coerce_value(l, exp_val, exp_target, span)
        if !cok {
            return {}, false
        }
        exp_val = converted
    } else if exp_val.ty.ty != exp_target {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'ldexp' exponent must be i32 with the same shape as the value",
        )
        return {}, false
    }
    // Fold the constant case with `math.ldexp_f64`.
    if x.is_const && exp_val.is_const {
        xv, xok := lower_const_float_leaves(l, x, span)
        exp_leaves, eok := lower_const_leaves(l, exp_val.ty.ty, exp_val.const_val)
        if !xok ||
           !eok ||
           len(exp_leaves) == 0 ||
           (len(exp_leaves) != 1 && len(exp_leaves) != len(xv)) {
            lower_report(l, span, "internal-error", "internal error: invalid ldexp constant")
            return {}, false
        }
        out := make([]f64, len(xv))
        for i in 0 ..< len(xv) {
            e_val, e_ok := lower_math_scalar_signed_i64(exp_leaves[len(exp_leaves) == 1 ? 0 : i])
            if !e_ok {
                return {}, false
            }
            out[i] = math.ldexp_f64(xv[i], int(e_val))
        }
        return lower_const_build_float_value(l, x.ty.ty, out, span, x.ty.abstract)
    }
    // Emit the runtime scaling.
    x_expr, xok := lower_ensure_expr(l, &x, span)
    if !xok {
        return {}, false
    }
    exp_expr, eok := lower_ensure_expr(l, &exp_val, span)
    if !eok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 2)
    handles[0] = x_expr
    handles[1] = exp_expr
    return lower_make_math_value(l, .Ldexp, handles, x.ty.ty, span), true
}

/*
Lowers `extractBits(e, offset, count)`.

A field wider than the element width is clamped, so a past-the-end offset
yields zero just like the WGSL reference algorithm.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Value, offset and count expressions.
- `span`: Source span of the call.

Returns:

- A value of the operand type and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_extract_bits :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "extractBits", arg_exprs, 3, span)
    if !ok {
        return {}, false
    }
    // The value is an integer scalar or vector.
    x := vals[0]
    // Abstract integers default to i32.
    if x.ty.abstract != .None {
        converted, cok := lower_coerce_value(l, x, lower_type_scalar(l, .I32), span)
        if !cok {
            return {}, false
        }
        x = converted
    }
    // Only integer types are valid operands.
    shape, shape_ok := lower_get_shape_info(l, x.ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir_scalar_kind_is_integer(shape.scalar_kind) {
        lower_report(l, span, "invalid-argument", "'extractBits' expects an integer value")
        return {}, false
    }
    // Offset and count are always scalar u32 values.
    offset_val, off_conv := lower_coerce_value(l, vals[1], lower_type_scalar(l, .U32), span)
    if !off_conv {
        lower_report(l, span, "invalid-argument", "'extractBits' offset and count must be u32")
        return {}, false
    }
    count_val, cnt_conv := lower_coerce_value(l, vals[2], lower_type_scalar(l, .U32), span)
    if !cnt_conv {
        lower_report(l, span, "invalid-argument", "'extractBits' offset and count must be u32")
        return {}, false
    }
    // Constant offset and count must fit in the element width.
    if offset_val.is_const && count_val.is_const {
        off_leaves, ook := lower_const_leaves(l, offset_val.ty.ty, offset_val.const_val)
        cnt_leaves, cok := lower_const_leaves(l, count_val.ty.ty, count_val.const_val)
        if !ook || !cok || len(off_leaves) != 1 || len(cnt_leaves) != 1 {
            lower_report(l, span, "internal-error", "internal error: invalid extractBits constant")
            return {}, false
        }
        kind := shape.scalar_kind
        width := int(ir_scalar_kind_size(kind)) * 8
        off_u := u64(lower_math_scalar_u64(off_leaves[0]))
        cnt_u := u64(lower_math_scalar_u64(cnt_leaves[0]))
        if off_u > u64(width) || cnt_u > u64(width) || off_u + cnt_u > u64(width) {
            lower_report(
                l,
                span,
                "const-eval",
                "'extractBits' offset + count must not exceed the bit width",
            )
            return {}, false
        }
    }
    // Fold the constant case.
    if x.is_const && offset_val.is_const && count_val.is_const {
        x_leaves, xok := lower_const_leaves(l, x.ty.ty, x.const_val)
        off_leaves, ook := lower_const_leaves(l, offset_val.ty.ty, offset_val.const_val)
        cnt_leaves, cok := lower_const_leaves(l, count_val.ty.ty, count_val.const_val)
        if !xok || !ook || !cok || len(off_leaves) != 1 || len(cnt_leaves) != 1 {
            lower_report(l, span, "internal-error", "internal error: invalid extractBits constant")
            return {}, false
        }
        kind := shape.scalar_kind
        width := int(ir_scalar_kind_size(kind)) * 8
        width_mask: u64 = width == 64 ? ~u64(0) : (u64(1) << u64(width)) - 1
        off_u := int(lower_math_scalar_u64(off_leaves[0]))
        cnt_u := int(lower_math_scalar_u64(cnt_leaves[0]))
        // Clamp past-the-end offsets and counts as WGSL does.
        if off_u > width {
            off_u = width
        }
        if cnt_u > width - off_u {
            cnt_u = width - off_u
        }
        // Extract the field from every component.
        out := make([]Ir_Scalar_Value, len(x_leaves))
        for leaf, i in x_leaves {
            bits, bits_ok := lower_bitcast_scalar_bits(leaf, kind)
            if !bits_ok {
                return {}, false
            }
            extracted: u64 = 0
            if cnt_u > 0 {
                shifted := (bits & width_mask) >> u64(off_u)
                mask: u64 = cnt_u == 64 ? ~u64(0) : (u64(1) << u64(cnt_u)) - 1
                extracted = shifted & mask
                // Sign-extend when the top bit of the field is set.
                if (kind == .I32 || kind == .I64) && ((extracted >> u64(cnt_u - 1)) & 1) != 0 {
                    extracted |= ~mask & width_mask
                }
            }
            scalar, scalar_ok := lower_bitcast_bits_scalar(extracted & width_mask, kind)
            if !scalar_ok {
                return {}, false
            }
            out[i] = scalar
        }
        return lower_const_build_scalar_leaves(l, x.ty.ty, out, span)
    }
    // Emit the runtime bit extraction.
    handles := make([]Ir_Expr_Handle, 3)
    x_expr, xok := lower_ensure_expr(l, &x, span)
    if !xok {
        return {}, false
    }
    handles[0] = x_expr
    off_expr, off_eok := lower_ensure_expr(l, &offset_val, span)
    if !off_eok {
        return {}, false
    }
    cnt_expr, cnt_eok := lower_ensure_expr(l, &count_val, span)
    if !cnt_eok {
        return {}, false
    }
    handles[1] = off_expr
    handles[2] = cnt_expr
    return lower_make_math_value(l, .Extract_Bits, handles, x.ty.ty, span), true
}

/*
Lowers `insertBits(e, newbits, offset, count)`.

The inserted field is clamped to the element width, matching the WGSL
reference algorithm.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Value, replacement bits, offset and count expressions.
- `span`: Source span of the call.

Returns:

- A value of the operand type and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_insert_bits :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "insertBits", arg_exprs, 4, span)
    if !ok {
        return {}, false
    }
    // The value and the replacement bits must share one type.
    pair := make([]Lower_Value, 2)
    pair[0] = vals[0]
    pair[1] = vals[1]
    if !lower_align_args_to_common(l, pair, span) {
        return {}, false
    }
    // Only integer values can receive an inserted field.
    x := pair[0]
    shape, shape_ok := lower_get_shape_info(l, x.ty.ty)
    if !shape_ok || shape.kind == .Matrix || !ir_scalar_kind_is_integer(shape.scalar_kind) {
        lower_report(l, span, "invalid-argument", "'insertBits' expects integer values")
        return {}, false
    }
    // Offset and count are always scalar u32 values.
    offset_val, off_conv := lower_coerce_value(l, vals[2], lower_type_scalar(l, .U32), span)
    if !off_conv {
        lower_report(l, span, "invalid-argument", "'insertBits' offset and count must be u32")
        return {}, false
    }
    count_val, cnt_conv := lower_coerce_value(l, vals[3], lower_type_scalar(l, .U32), span)
    if !cnt_conv {
        lower_report(l, span, "invalid-argument", "'insertBits' offset and count must be u32")
        return {}, false
    }
    // Constant offset and count must fit in the element width.
    if offset_val.is_const && count_val.is_const {
        off_leaves, ook := lower_const_leaves(l, offset_val.ty.ty, offset_val.const_val)
        cnt_leaves, cok := lower_const_leaves(l, count_val.ty.ty, count_val.const_val)
        if !ook || !cok || len(off_leaves) != 1 || len(cnt_leaves) != 1 {
            lower_report(l, span, "internal-error", "internal error: invalid insertBits constant")
            return {}, false
        }
        kind := shape.scalar_kind
        width := int(ir_scalar_kind_size(kind)) * 8
        off_u := u64(lower_math_scalar_u64(off_leaves[0]))
        cnt_u := u64(lower_math_scalar_u64(cnt_leaves[0]))
        if off_u > u64(width) || cnt_u > u64(width) || off_u + cnt_u > u64(width) {
            lower_report(
                l,
                span,
                "const-eval",
                "'insertBits' offset + count must not exceed the bit width",
            )
            return {}, false
        }
    }
    // Fold the constant case.
    if pair[0].is_const && pair[1].is_const && offset_val.is_const && count_val.is_const {
        x_leaves, xok := lower_const_leaves(l, pair[0].ty.ty, pair[0].const_val)
        new_leaves, nok := lower_const_leaves(l, pair[1].ty.ty, pair[1].const_val)
        off_leaves, ook := lower_const_leaves(l, offset_val.ty.ty, offset_val.const_val)
        cnt_leaves, cok := lower_const_leaves(l, count_val.ty.ty, count_val.const_val)
        if !xok ||
           !nok ||
           !ook ||
           !cok ||
           len(x_leaves) != len(new_leaves) ||
           len(off_leaves) != 1 ||
           len(cnt_leaves) != 1 {
            lower_report(l, span, "internal-error", "internal error: invalid insertBits constant")
            return {}, false
        }
        kind := shape.scalar_kind
        width := int(ir_scalar_kind_size(kind)) * 8
        width_mask: u64 = width == 64 ? ~u64(0) : (u64(1) << u64(width)) - 1
        off_u := int(lower_math_scalar_u64(off_leaves[0]))
        cnt_u := int(lower_math_scalar_u64(cnt_leaves[0]))
        // Clamp past-the-end offsets and counts as WGSL does.
        if off_u > width {
            off_u = width
        }
        if cnt_u > width - off_u {
            cnt_u = width - off_u
        }
        // Insert the masked field into every component.
        out := make([]Ir_Scalar_Value, len(x_leaves))
        for i in 0 ..< len(x_leaves) {
            xbits, xb_ok := lower_bitcast_scalar_bits(x_leaves[i], kind)
            nbits, nb_ok := lower_bitcast_scalar_bits(new_leaves[i], kind)
            if !xb_ok || !nb_ok {
                return {}, false
            }
            result := xbits
            if cnt_u > 0 {
                low_mask: u64 = cnt_u == 64 ? ~u64(0) : (u64(1) << u64(cnt_u)) - 1
                mask := (low_mask << u64(off_u)) & width_mask
                result = (xbits & ~mask) | ((nbits << u64(off_u)) & mask)
            }
            scalar, scalar_ok := lower_bitcast_bits_scalar(result & width_mask, kind)
            if !scalar_ok {
                return {}, false
            }
            out[i] = scalar
        }
        return lower_const_build_scalar_leaves(l, pair[0].ty.ty, out, span)
    }
    // Emit the runtime bit insertion.
    handles := make([]Ir_Expr_Handle, 4)
    x_expr, xok := lower_ensure_expr(l, &pair[0], span)
    if !xok {
        return {}, false
    }
    new_expr, nok := lower_ensure_expr(l, &pair[1], span)
    if !nok {
        return {}, false
    }
    handles[0] = x_expr
    handles[1] = new_expr
    off_expr, off_eok := lower_ensure_expr(l, &offset_val, span)
    if !off_eok {
        return {}, false
    }
    cnt_expr, cnt_eok := lower_ensure_expr(l, &count_val, span)
    if !cnt_eok {
        return {}, false
    }
    handles[2] = off_expr
    handles[3] = cnt_expr
    return lower_make_math_value(l, .Insert_Bits, handles, x.ty.ty, span), true
}

/*
Lowers the `pack4x8snorm`, `pack4x8unorm`, `pack2x16*` and `pack2x16float`
builtins.

Inputs:

- `l`: Lowering state.
- `fun`: Math opcode identifying the packing form.
- `in_size`: Number of source components, 2 or 4.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A u32 value holding the packed channels and `true`, or a zero value and
  `false` after reporting.
*/
@(private = "file")
lower_builtin_pack :: proc(
    l: ^Lower_Context,
    fun: Ir_Math_Fun,
    in_size: u8,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Every pack form takes one float vector.
    vals, ok := lower_eval_builtin_args(l, "pack", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    val := vals[0]
    // Materialize so the operand type can be compared exactly.
    materialized_val, mok := lower_materialize_default(l, val, span)
    val = materialized_val
    if !mok {
        return {}, false
    }
    expected := lower_type_vector(l, in_size, .F32)
    if val.ty.ty != expected {
        lower_report(l, span, "invalid-argument", "pack builtin expects vec%d<f32>", in_size)
        return {}, false
    }
    // All pack forms return a single u32.
    result_ty := lower_type_scalar(l, .U32)
    // Fold the constant case by packing the channels.
    if val.is_const {
        leaves, lok := lower_const_float_leaves(l, val, span)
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
        // The float form converts each channel to f16.
        case .Pack2x16_Float:
            for i in 0 ..< 2 {
                if !lower_const_float_representable(leaves[i], .F16, .None) ||
                   abs(leaves[i]) > 65504.0 {
                    lower_report(
                        l,
                        span,
                        "const-eval",
                        "'pack2x16float' input is out of the f16 range",
                    )
                    return {}, false
                }
                h := f16(leaves[i])
                lane := u32(transmute(u16)(h))
                result |= lane << u32(16 * i)
            }
        case:
            lower_report(
                l,
                span,
                "not-constant",
                "pack builtin is not supported in constant expressions yet",
            )
            return {}, false
        }
        return lower_value_const(result_ty, Ir_Const_Scalar{result}), true
    }
    // Emit the runtime pack.
    expr, eok := lower_ensure_expr(l, &val, span)
    if !eok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 1)
    handles[0] = expr
    return lower_make_math_value(l, fun, handles, result_ty, span), true
}

/*
Lowers the `unpack4x8*` and `unpack2x16*` builtins.

Inputs:

- `l`: Lowering state.
- `fun`: Math opcode identifying the unpacking form.
- `out_size`: Number of result components, 2 or 4.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A float vector value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_unpack :: proc(
    l: ^Lower_Context,
    fun: Ir_Math_Fun,
    out_size: u8,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    vals, ok := lower_eval_builtin_args(l, "unpack", arg_exprs, 1, span)
    if !ok {
        return {}, false
    }
    val := vals[0]
    // The packed value is a single u32.
    converted, cok := lower_coerce_value(l, val, lower_type_scalar(l, .U32), span)
    if !cok {
        lower_report(l, span, "invalid-argument", "unpack builtin expects a u32 argument")
        return {}, false
    }
    // Unpacking always yields float channels.
    result_ty := lower_type_vector(l, out_size, .F32)
    // Fold the constant case.
    if converted.is_const {
        bits_leaves, bok := lower_const_leaves(l, converted.ty.ty, converted.const_val)
        if !bok || len(bits_leaves) != 1 {
            lower_report(l, span, "internal-error", "internal error: invalid unpack constant")
            return {}, false
        }
        bits := u32(lower_math_scalar_u64(bits_leaves[0]))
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
            lower_report(
                l,
                span,
                "not-constant",
                "unpack builtin is not supported in constant expressions yet",
            )
            return {}, false
        }
        return lower_const_build_float_value(l, result_ty, out, span)
    }
    // Emit the runtime unpack.
    expr, eok := lower_ensure_expr(l, &converted, span)
    if !eok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 1)
    handles[0] = expr
    return lower_make_math_value(l, fun, handles, result_ty, span), true
}

// Texture builtins

/*
Extracts the image descriptor of a texture argument.

Inputs:

- `l`: Lowering state.
- `val`: Argument value to inspect.
- `span`: Source span used by the diagnostic.
- `what`: Argument description used in the diagnostic message.

Returns:

- `image`: The image descriptor of the argument type.
- `ty`: The argument type handle.
- `ok`: `false` after reporting when `val` is not a texture value.
*/
@(private = "file")
lower_image_from_value :: proc(
    l: ^Lower_Context,
    val: Lower_Value,
    span: Diag_Span,
    what: string,
) -> (
    image: Ir_Image_Type,
    ty: Ir_Type_Handle,
    ok: bool,
) {
    // The argument must be a concrete image type.
    if val.ty.abstract != .None || !lower_type_is_image(l, val.ty.ty) {
        lower_report(l, span, "invalid-argument", "%s must be a texture", what)
        return {}, INVALID_TYPE, false
    }
    // Pull the image descriptor out of the type entry.
    t := ir_type_get(l.module, val.ty.ty)
    image = t.inner.(Ir_Image_Type)
    return image, val.ty.ty, true
}

/*
Validates that a sampler argument matches the sampling form in use.

Inputs:

- `l`: Lowering state.
- `val`: Argument value to inspect.
- `span`: Source span used by the diagnostic.
- `expect_comparison`: `true` when a comparison sampler is required.

Returns:

- `true` when `val` is a sampler of the expected kind, `false` after
  reporting otherwise.
*/
@(private = "file")
lower_sampler_from_value :: proc(
    l: ^Lower_Context,
    val: Lower_Value,
    span: Diag_Span,
    expect_comparison: bool,
) -> bool {
    // The argument must be a concrete sampler type.
    if val.ty.abstract != .None || !lower_type_is_sampler(l, val.ty.ty) {
        lower_report(l, span, "invalid-argument", "expected a sampler argument")
        return false
    }
    t := ir_type_get(l.module, val.ty.ty)
    sampler := t.inner.(Ir_Sampler_Type)
    // Comparison and filtering samplers are not interchangeable.
    if sampler.comparison != expect_comparison {
        if expect_comparison {
            lower_report(l, span, "invalid-argument", "expected a sampler_comparison")
        } else {
            lower_report(l, span, "invalid-argument", "expected a non-comparison sampler")
        }
        return false
    }
    return true
}

/*
Converts an argument to a concrete f32 scalar.

Inputs:

- `l`: Lowering state.
- `val_in`: Argument value to convert.
- `span`: Source span used by diagnostics.

Returns:

- The f32 scalar value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_coerce_float_scalar :: proc(
    l: ^Lower_Context,
    val_in: Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    val := val_in
    // Abstract values convert to f32.
    if val.ty.abstract != .None {
        converted, cok := lower_coerce_value(l, val, lower_type_scalar(l, .F32), span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    // Concrete operands must already be f32.
    if val.ty.ty != lower_type_scalar(l, .F32) {
        lower_report(l, span, "type-mismatch", "expected an f32 scalar")
        return {}, false
    }
    return val, true
}

/*
Validates that an argument is a concrete integer scalar.

Abstract integers convert to `i32`; any concrete integer scalar kind is
accepted, matching the sampler coordinate and level rules.

Inputs:

- `l`: Lowering state.
- `val_in`: Argument value to convert.
- `span`: Source span used by diagnostics.

Returns:

- The integer scalar value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_coerce_int_scalar :: proc(
    l: ^Lower_Context,
    val_in: Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    val := val_in
    // Abstract values convert to i32.
    if val.ty.abstract != .None {
        converted, cok := lower_coerce_value(l, val, lower_type_scalar(l, .I32), span)
        if !cok {
            return {}, false
        }
        val = converted
    }
    // Concrete operands must be integer scalars.
    shape, shape_ok := lower_get_shape_info(l, val.ty.ty)
    if !shape_ok || shape.kind != .Scalar || !ir_scalar_kind_is_integer(shape.scalar_kind) {
        lower_report(l, span, "type-mismatch", "expected an integer scalar")
        return {}, false
    }
    return val, true
}

/*
Returns the sampling coordinate type for an image dimension.

Sampling coordinates are always floating point; array layers and cube faces
are selected by a separate index argument.

Inputs:

- `l`: Lowering state.
- `dim`: Image dimension being sampled.

Returns:

- The coordinate type and `true`, or `INVALID_TYPE` and `false` for
  dimensions that cannot be sampled.
*/
@(private = "file")
lower_sample_coord_type :: proc(
    l: ^Lower_Context,
    dim: Ir_Image_Dimension,
) -> (
    Ir_Type_Handle,
    bool,
) {
    // Coordinates are floats sized by the texture dimension.
    #partial switch dim {
    case .D1:
        return lower_type_scalar(l, .F32), true
    case .D2, .D2_Array:
        return lower_type_vector(l, 2, .F32), true
    case .D3, .Cube, .Cube_Array:
        return lower_type_vector(l, 3, .F32), true
    }
    return INVALID_TYPE, false
}

/*
Returns the number of integer coordinate components for a load/store access.

Inputs:

- `dim`: Image dimension being accessed.

Returns:

- `size`: Component count, 1 for 1D textures, 2 for 2D and 3 for 3D.
- `ok`: `false` for dimensions without an integer coordinate form.
*/
@(private = "file")
lower_coord_vector_size :: proc(dim: Ir_Image_Dimension) -> (size: u8, ok: bool) {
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

/*
Validates an integer texture coordinate argument.

Inputs:

- `l`: Lowering state.
- `val_in`: Coordinate value to validate.
- `size`: Expected component count, 1 for a scalar coordinate.
- `span`: Source span used by diagnostics.

Returns:

- The coordinate value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_coords_typed :: proc(
    l: ^Lower_Context,
    val_in: Lower_Value,
    size: u8,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    val := val_in
    // Abstract coordinates convert to the expected integer shape.
    if val.ty.abstract != .None {
        target := size == 1 ? lower_type_scalar(l, .I32) : lower_type_vector(l, size, .I32)
        converted, cok := lower_coerce_value(l, val, target, span)
        if !cok {
            lower_report(l, span, "type-mismatch", "texture coordinates must be integers")
            return {}, false
        }
        val = converted
    }
    // Concrete coordinates must be integers.
    shape, shape_ok := lower_get_shape_info(l, val.ty.ty)
    if !shape_ok || !ir_scalar_kind_is_integer(shape.scalar_kind) {
        lower_report(l, span, "type-mismatch", "texture coordinates must be integers")
        return {}, false
    }
    // 1D textures take a scalar, everything else a vector.
    if size == 1 {
        if shape.kind != .Scalar {
            lower_report(
                l,
                span,
                "type-mismatch",
                "texture coordinate must be a scalar for 1D textures",
            )
            return {}, false
        }
    } else if shape.kind != .Vector || shape.size != size {
        lower_report(l, span, "type-mismatch", "texture coordinate vector has the wrong size")
        return {}, false
    }
    return val, true
}

/*
Returns the type produced by sampling or loading a texture.

Inputs:

- `l`: Lowering state.
- `image`: Image descriptor of the texture.

Returns:

- `f32` for depth textures, otherwise a four-component vector of the
  texture's sampled scalar type.
*/
@(private = "file")
lower_texture_result_type :: proc(l: ^Lower_Context, image: Ir_Image_Type) -> Ir_Type_Handle {
    // Depth textures sample as f32, everything else as a vec4.
    #partial switch image.class {
    case .Depth:
        return lower_type_scalar(l, .F32)
    case:
        return lower_type_vector(l, 4, image.scalar)
    }
}

/*
Reports whether a texture dimension carries an array layer index.

Inputs:

- `image`: Image descriptor of the texture.

Returns:

- `true` for `texture_2d_array` and `texture_cube_array`.
*/
@(private = "file")
lower_image_is_array :: proc(image: Ir_Image_Type) -> bool {
    // Arrayed dimensions take an explicit array-index operand after the coords.
    return image.dimension == .D2_Array || image.dimension == .Cube_Array
}

/*
Lowers the `textureSample*` family.

The argument list is walked in order: texture, sampler, coordinates, then an
optional array index, depth reference, level/bias/gradient and offset. Which
of those are required depends on the texture class and on the function name.

Inputs:

- `l`: Lowering state.
- `name`: One of the `textureSample*` builtin names.
- `arg_exprs`: Argument expressions in source order.
- `span`: Source span of the call.

Returns:

- The sampled value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_texture_sample :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    // Split the family into compare, base-clamp and plain forms.
    is_compare := name == "textureSampleCompare" || name == "textureSampleCompareLevel"
    is_base_clamp := name == "textureSampleBaseClampToEdge"
    // Implicit-derivative forms are fragment-only and need uniformity.
    if name == "textureSample" || name == "textureSampleBias" || name == "textureSampleCompare" {
        lower_set_stage_requirements(l, fragment_only = true)
        lower_mark_expr_uniformity_required(l)
    }

    // Every form starts with texture, sampler and coordinates.
    if len(arg_exprs) < 3 {
        lower_report(l, span, "invalid-call", "'%s' expects at least three arguments", name)
        return {}, false
    }
    if is_base_clamp && len(arg_exprs) != 3 {
        lower_report(l, span, "invalid-call", "'%s' expects three arguments", name)
        return {}, false
    }

    // Validate the texture argument first.
    image_val, image_ok := lower_eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := lower_image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    if is_base_clamp {
        supported :=
            image.class == .External ||
            (image.class == .Sampled && image.dimension == .D2 && image.scalar == .F32)
        if !supported {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'%s' requires a texture_2d<f32> or texture_external",
                name,
            )
            return {}, false
        }
    } else if image.class != .Sampled && image.class != .Depth {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' requires a sampled or depth texture",
            name,
        )
        return {}, false
    }
    // Compare and non-compare forms only accept their own class.
    if image.class == .Depth &&
       name != "textureSampleLevel" &&
       name != "textureSample" &&
       name != "textureSampleBias" &&
       name != "textureSampleGrad" &&
       !is_compare {
        lower_report(l, span, "invalid-argument", "invalid texture function for a depth texture")
        return {}, false
    }
    if is_compare && image.class != .Depth {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' requires a depth texture",
            name,
        )
        return {}, false
    }

    // The sampler must match the compare form.
    sampler_val, sampler_ok := lower_eval_expr(l, arg_exprs[1])
    if !sampler_ok {
        return {}, false
    }
    if !lower_sampler_from_value(l, sampler_val, arg_exprs[1].span, is_compare) {
        return {}, false
    }
    image_expr, image_eok := lower_ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }
    sampler_expr, sampler_eok := lower_ensure_expr(l, &sampler_val, arg_exprs[1].span)
    if !sampler_eok {
        return {}, false
    }

    // Coordinates are f32 with a shape derived from the dimension.
    coord_target, coord_ok := lower_sample_coord_type(l, image.dimension)
    if !coord_ok {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' does not support this texture dimension",
            name,
        )
        return {}, false
    }
    coords, c_ok := lower_eval_expr(l, arg_exprs[2])
    if !c_ok {
        return {}, false
    }
    coerced_coords, c_conv := lower_coerce_value(l, coords, coord_target, arg_exprs[2].span)
    coords = coerced_coords
    if !c_conv {
        lower_report(
            l,
            arg_exprs[2].span,
            "type-mismatch",
            "texture coordinates must be %s",
            ir_type_name(l.module, coord_target),
        )
        return {}, false
    }
    coord_expr, coord_eok := lower_ensure_expr(l, &coords, arg_exprs[2].span)
    if !coord_eok {
        return {}, false
    }

    // The remaining arguments depend on the texture and form.
    arg_index := 3
    array_index: Maybe(Ir_Expr_Handle)
    // Array textures take an integer layer index after the coordinates.
    if lower_image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            lower_report(l, span, "invalid-call", "'%s' requires an array index argument", name)
            return {}, false
        }
        ai_val, ai_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !ai_ok {
            return {}, false
        }
        coerced_index, ai_conv := lower_coerce_int_scalar(l, ai_val, arg_exprs[arg_index].span)
        ai_val = coerced_index
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := lower_ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }

    // Each form selects how the mip level is determined.
    level: Ir_Sample_Level = Ir_Sample_Auto{}
    depth_ref: Maybe(Ir_Expr_Handle)

    if is_base_clamp {
        level = Ir_Sample_Base_Clamp{}
    } else if is_compare {
        if arg_index >= len(arg_exprs) {
            lower_report(l, span, "invalid-call", "'%s' requires a depth reference argument", name)
            return {}, false
        }
        ref_val, ref_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !ref_ok {
            return {}, false
        }
        coerced_ref, ref_conv := lower_coerce_float_scalar(l, ref_val, arg_exprs[arg_index].span)
        ref_val = coerced_ref
        if !ref_conv {
            return {}, false
        }
        ref_expr, ref_eok := lower_ensure_expr(l, &ref_val, arg_exprs[arg_index].span)
        if !ref_eok {
            return {}, false
        }
        depth_ref = ref_expr
        arg_index += 1
    }

    // `textureSampleLevel` takes an explicit level, i32 for depth.
    if name == "textureSampleLevel" {
        if arg_index >= len(arg_exprs) {
            lower_report(l, span, "invalid-call", "'%s' requires a level argument", name)
            return {}, false
        }
        lvl_val, lvl_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !lvl_ok {
            return {}, false
        }
        if image.class == .Depth {
            lvl_val, lvl_ok = lower_coerce_int_scalar(l, lvl_val, arg_exprs[arg_index].span)
        } else {
            lvl_val, lvl_ok = lower_coerce_float_scalar(l, lvl_val, arg_exprs[arg_index].span)
        }
        if !lvl_ok {
            return {}, false
        }
        lvl_expr, lvl_eok := lower_ensure_expr(l, &lvl_val, arg_exprs[arg_index].span)
        if !lvl_eok {
            return {}, false
        }
        level = Ir_Sample_Exact {
            expr = lvl_expr,
        }
        arg_index += 1
    } else if name == "textureSampleCompareLevel" {
        // `textureSampleCompareLevel` always samples mip level zero.
        level = Ir_Sample_Zero{}
    } else if name == "textureSampleBias" {
        // `textureSampleBias` adds an f32 bias.
        if arg_index >= len(arg_exprs) {
            lower_report(l, span, "invalid-call", "'%s' requires a bias argument", name)
            return {}, false
        }
        bias_val, bias_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !bias_ok {
            return {}, false
        }
        coerced_bias, bias_conv := lower_coerce_float_scalar(l, bias_val, arg_exprs[arg_index].span)
        bias_val = coerced_bias
        if !bias_conv {
            return {}, false
        }
        bias_expr, bias_eok := lower_ensure_expr(l, &bias_val, arg_exprs[arg_index].span)
        if !bias_eok {
            return {}, false
        }
        level = Ir_Sample_Bias {
            expr = bias_expr,
        }
        arg_index += 1
    } else if name == "textureSampleGrad" {
        // `textureSampleGrad` takes explicit dx and dy derivatives.
        if arg_index + 1 >= len(arg_exprs) {
            lower_report(l, span, "invalid-call", "'%s' requires dx and dy arguments", name)
            return {}, false
        }
        dx_val, dx_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !dx_ok {
            return {}, false
        }
        coerced_dx, dx_conv := lower_coerce_value(
            l,
            dx_val,
            coord_target,
            arg_exprs[arg_index].span,
        )
        dx_val = coerced_dx
        if !dx_conv {
            return {}, false
        }
        dx_expr, dx_eok := lower_ensure_expr(l, &dx_val, arg_exprs[arg_index].span)
        if !dx_eok {
            return {}, false
        }
        dy_val, dy_ok := lower_eval_expr(l, arg_exprs[arg_index + 1])
        if !dy_ok {
            return {}, false
        }
        coerced_dy, dy_conv := lower_coerce_value(
            l,
            dy_val,
            coord_target,
            arg_exprs[arg_index + 1].span,
        )
        dy_val = coerced_dy
        if !dy_conv {
            return {}, false
        }
        dy_expr, dy_eok := lower_ensure_expr(l, &dy_val, arg_exprs[arg_index + 1].span)
        if !dy_eok {
            return {}, false
        }
        level = Ir_Sample_Gradient {
            dx = dx_expr,
            dy = dy_expr,
        }
        arg_index += 2
    }

    // An optional constant offset closes the argument list.
    offset: Maybe(Ir_Expr_Handle)
    // Offsets are not defined for cube textures.
    if arg_index < len(arg_exprs) {
        #partial switch image.dimension {
        case .Cube, .Cube_Array:
            lower_report(
                l,
                arg_exprs[arg_index].span,
                "invalid-argument",
                "'%s' does not accept an offset for this texture dimension",
                name,
            )
            return {}, false
        }
        off_val, off_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !off_ok {
            return {}, false
        }
        off_target: Ir_Type_Handle
        #partial switch image.dimension {
        case .D1:
            off_target = lower_type_scalar(l, .I32)
        case .D3:
            off_target = lower_type_vector(l, 3, .I32)
        case:
            off_target = lower_type_vector(l, 2, .I32)
        }
        if off_val.ty.abstract != .None {
            converted, conv_ok := lower_coerce_value(
                l,
                off_val,
                off_target,
                arg_exprs[arg_index].span,
            )
            if !conv_ok {
                return {}, false
            }
            off_val = converted
        }
        if off_val.ty.ty != off_target {
            lower_report(
                l,
                arg_exprs[arg_index].span,
                "type-mismatch",
                "offset must be %s",
                ir_type_name(l.module, off_target),
            )
            return {}, false
        }
        off_expr, off_eok := lower_ensure_expr(l, &off_val, arg_exprs[arg_index].span)
        if !off_eok {
            return {}, false
        }
        offset = off_expr
        arg_index += 1
    }
    // Any leftover argument is an error.
    if arg_index != len(arg_exprs) {
        lower_report(l, span, "invalid-call", "too many arguments to '%s'", name)
        return {}, false
    }

    // Record the sample with the current derivative uniformity mode.
    result_ty := lower_texture_result_type(l, image)
    expr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Image_Sample {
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
    return lower_value_runtime(result_ty, expr), true
}

/*
Lowers `textureLoad`.

The argument list is texture, coordinates, then an optional array index and
an optional level or sample index. Storage and external textures take neither
of the trailing arguments.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions in source order.
- `span`: Source span of the call.

Returns:

- The loaded value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_texture_load :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if !lower_require_runtime_builtin(l, "textureLoad", span) {
        return {}, false
    }
    if len(arg_exprs) < 2 {
        lower_report(l, span, "invalid-call", "'textureLoad' expects at least two arguments")
        return {}, false
    }
    image_val, image_ok := lower_eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := lower_image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    // Write access makes the load unavailable in vertex shaders.
    if image.class == .Storage && image.access != .Read {
        lower_set_stage_requirements(l, not_vertex = true)
    }
    // Atomic storage textures are only reachable through atomics.
    if image.class == .Storage && image.access == .Atomic {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureLoad' cannot be used with an atomic storage texture",
        )
        return {}, false
    }
    if image.class == .Depth && image.dimension == .Cube {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureLoad' does not support this texture type",
        )
        return {}, false
    }
    // Coordinates are integers sized by the texture dimension.
    size, size_ok := lower_coord_vector_size(image.dimension)
    if !size_ok {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureLoad' does not support this texture dimension",
        )
        return {}, false
    }
    image_expr, image_eok := lower_ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }

    coord_val, coord_ok := lower_eval_expr(l, arg_exprs[1])
    if !coord_ok {
        return {}, false
    }
    coerced_coords, coord_conv := lower_coords_typed(l, coord_val, size, arg_exprs[1].span)
    coord_val = coerced_coords
    if !coord_conv {
        return {}, false
    }
    coord_expr, coord_eok := lower_ensure_expr(l, &coord_val, arg_exprs[1].span)
    if !coord_eok {
        return {}, false
    }

    arg_index := 2
    array_index: Maybe(Ir_Expr_Handle)
    level: Maybe(Ir_Expr_Handle)
    sample_index: Maybe(Ir_Expr_Handle)

    // Multisampled textures use a sample index instead of a level.
    is_multisampled := image.dimension == .D2_Multisampled
    if lower_image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            lower_report(l, span, "invalid-call", "'textureLoad' requires an array index argument")
            return {}, false
        }
        ai_val, ai_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !ai_ok {
            return {}, false
        }
        coerced_index, ai_conv := lower_coerce_int_scalar(l, ai_val, arg_exprs[arg_index].span)
        ai_val = coerced_index
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := lower_ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }

    // Storage and external textures take no level or sample index.
    if image.class != .Storage && image.class != .External {
        if arg_index >= len(arg_exprs) {
            lower_report(
                l,
                span,
                "invalid-call",
                "'textureLoad' requires a %s argument",
                is_multisampled ? "sample index" : "level",
            )
            return {}, false
        }
        extra_val, extra_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !extra_ok {
            return {}, false
        }
        coerced_extra, extra_conv := lower_coerce_int_scalar(
            l,
            extra_val,
            arg_exprs[arg_index].span,
        )
        extra_val = coerced_extra
        if !extra_conv {
            return {}, false
        }
        extra_expr, extra_eok := lower_ensure_expr(l, &extra_val, arg_exprs[arg_index].span)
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

    // Any leftover argument is an error.
    if arg_index != len(arg_exprs) {
        lower_report(l, span, "invalid-call", "too many arguments to 'textureLoad'")
        return {}, false
    }

    // Record the load expression.
    result_ty := lower_texture_result_type(l, image)
    expr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Image_Load {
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
    return lower_value_runtime(result_ty, expr), true
}

/*
Lowers `textureStore(t, coords, [array_index,] value)`.

The target must be a writable, non-atomic storage texture and the value a
`vec4` of the texture's channel type.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions in source order.
- `span`: Source span of the call.

Returns:

- A void value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_texture_store :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if !lower_require_runtime_builtin(l, "textureStore", span) {
        return {}, false
    }
    // A store needs texture, coordinates and a value.
    if len(arg_exprs) < 3 {
        lower_report(l, span, "invalid-call", "'textureStore' expects at least three arguments")
        return {}, false
    }
    // Stores are not allowed in vertex shaders.
    lower_set_stage_requirements(l, not_vertex = true)
    image_val, image_ok := lower_eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := lower_image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    // Only storage textures can be written.
    if image.class != .Storage {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureStore' requires a storage texture",
        )
        return {}, false
    }
    // Read-only storage textures reject writes.
    if image.access == .Read {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureStore' requires a writable storage texture",
        )
        return {}, false
    }
    // Atomic storage textures use the atomic builtins instead.
    if image.access == .Atomic {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureStore' cannot be used with an atomic storage texture",
        )
        return {}, false
    }
    // Coordinates are integers sized by the texture dimension.
    size, size_ok := lower_coord_vector_size(image.dimension)
    if !size_ok {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'textureStore' does not support this texture dimension",
        )
        return {}, false
    }
    image_expr, image_eok := lower_ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }

    coord_val, coord_ok := lower_eval_expr(l, arg_exprs[1])
    if !coord_ok {
        return {}, false
    }
    coerced_coords, coord_conv := lower_coords_typed(l, coord_val, size, arg_exprs[1].span)
    coord_val = coerced_coords
    if !coord_conv {
        return {}, false
    }
    coord_expr, coord_eok := lower_ensure_expr(l, &coord_val, arg_exprs[1].span)
    if !coord_eok {
        return {}, false
    }

    // An array texture adds a layer index before the value.
    arg_index := 2
    array_index: Maybe(Ir_Expr_Handle)
    if lower_image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            lower_report(l, span, "invalid-call", "'textureStore' requires an array index argument")
            return {}, false
        }
        ai_val, ai_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !ai_ok {
            return {}, false
        }
        coerced_index, ai_conv := lower_coerce_int_scalar(l, ai_val, arg_exprs[arg_index].span)
        ai_val = coerced_index
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := lower_ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }
    // Exactly one value argument must remain.
    if arg_index >= len(arg_exprs) || arg_index + 1 != len(arg_exprs) {
        lower_report(l, span, "invalid-call", "'textureStore' requires a value argument")
        return {}, false
    }
    value_val, value_ok := lower_eval_expr(l, arg_exprs[arg_index])
    if !value_ok {
        return {}, false
    }
    // The stored value is always a four-component vector.
    value_target := lower_type_vector(l, 4, image.scalar)
    coerced_value, value_conv := lower_coerce_value(
        l,
        value_val,
        value_target,
        arg_exprs[arg_index].span,
    )
    value_val = coerced_value
    if !value_conv {
        lower_report(
            l,
            span,
            "type-mismatch",
            "textureStore value must be %s",
            ir_type_name(l.module, value_target),
        )
        return {}, false
    }
    value_expr, value_eok := lower_ensure_expr(l, &value_val, arg_exprs[arg_index].span)
    if !value_eok {
        return {}, false
    }

    // Record the store statement.
    stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Image_Store {
                image       = image_expr,
                coordinate  = coord_expr,
                array_index = array_index,
                value       = value_expr,
            },
            span = span,
        })
    lower_push_pending(l, stmt)
    return lower_value_void(), true
}

/*
Lowers the `textureAtomic*` builtins for atomic storage textures.

The target must be a storage texture with atomic access; the value is a scalar
of the texture's channel type.

Inputs:

- `l`: Lowering state.
- `name`: One of the `textureAtomic*` builtin names.
- `arg_exprs`: Argument expressions in source order.
- `span`: Source span of the call.

Returns:

- A void value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_texture_atomic :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    // Atomic texture operations need texture, coordinates and a value.
    if len(arg_exprs) < 3 {
        lower_report(l, span, "invalid-call", "'%s' expects at least three arguments", name)
        return {}, false
    }
    lower_set_stage_requirements(l, not_vertex = true)
    image_val, image_ok := lower_eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := lower_image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    // Only atomic-access storage textures are accepted.
    if image.class != .Storage || image.access != .Atomic {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' requires a storage texture with atomic access",
            name,
        )
        return {}, false
    }
    // Coordinates are integers sized by the texture dimension.
    size, size_ok := lower_coord_vector_size(image.dimension)
    if !size_ok {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' does not support this texture dimension",
            name,
        )
        return {}, false
    }
    image_expr, image_eok := lower_ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }
    coord_val, coord_ok := lower_eval_expr(l, arg_exprs[1])
    if !coord_ok {
        return {}, false
    }
    coord_val_conv, coord_conv := lower_coords_typed(l, coord_val, size, arg_exprs[1].span)
    coord_val = coord_val_conv
    if !coord_conv {
        return {}, false
    }
    coord_expr, coord_eok := lower_ensure_expr(l, &coord_val, arg_exprs[1].span)
    if !coord_eok {
        return {}, false
    }
    // An array texture adds a layer index before the value.
    arg_index := 2
    array_index: Maybe(Ir_Expr_Handle)
    if lower_image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            lower_report(l, span, "invalid-call", "'%s' requires an array index argument", name)
            return {}, false
        }
        ai_val, ai_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !ai_ok {
            return {}, false
        }
        ai_val_conv, ai_conv := lower_coerce_int_scalar(l, ai_val, arg_exprs[arg_index].span)
        ai_val = ai_val_conv
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := lower_ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }
    // Exactly one value argument must remain.
    if arg_index >= len(arg_exprs) || arg_index + 1 != len(arg_exprs) {
        lower_report(l, span, "invalid-call", "'%s' requires a value argument", name)
        return {}, false
    }
    value_val, value_ok := lower_eval_expr(l, arg_exprs[arg_index])
    if !value_ok {
        return {}, false
    }
    // The value is a scalar of the texture element type.
    value_target := lower_type_scalar(l, image.scalar)
    value_val_conv, value_conv := lower_coerce_value(
        l,
        value_val,
        value_target,
        arg_exprs[arg_index].span,
    )
    value_val = value_val_conv
    if !value_conv {
        lower_report(
            l,
            arg_exprs[arg_index].span,
            "type-mismatch",
            "%s value must be %s",
            name,
            ir_type_name(l.module, value_target),
        )
        return {}, false
    }
    value_expr, value_eok := lower_ensure_expr(l, &value_val, arg_exprs[arg_index].span)
    if !value_eok {
        return {}, false
    }
    // Map the builtin name onto the atomic operation.
    fun: Ir_Atomic_Fun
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
        lower_report(l, span, "internal-error", "internal error: unknown texture atomic '%s'", name)
        return {}, false
    }
    // Record the atomic image statement.
    stmt := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Image_Atomic {
            image       = image_expr,
            coordinate  = coord_expr,
            array_index = array_index,
            fun         = fun,
            value       = value_expr,
        },
        span = span,
    })
    lower_push_pending(l, stmt)
    return lower_value_void(), true
}

/*
Lowers `debugPrintf(format, ...)`.

The format must be a string literal; the remaining arguments are lowered as
ordinary runtime expressions.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Format literal followed by the printf operands.
- `span`: Source span of the call.

Returns:

- A void value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_debug_printf :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The format string is the only required argument.
    if len(arg_exprs) < 1 {
        lower_report(l, span, "invalid-call", "'debugPrintf' expects at least one argument")
        return {}, false
    }
    // `debugPrintf` is an optional feature.
    lower_require_module_feature(l, .Debug_Printf, span)
    if !lower_require_runtime_builtin(l, "debugPrintf", span) {
        return {}, false
    }
    // The first argument must be a string literal.
    format_literal, is_literal := arg_exprs[0].kind.(Wgsl_Expr_Literal)
    if !is_literal || !format_literal.is_string {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'debugPrintf' first argument must be a string literal",
        )
        return {}, false
    }
    format := format_literal.string_value
    // Strip the surrounding quotes kept on the literal payload.
    if len(format) >= 2 && format[0] == '"' && format[len(format) - 1] == '"' {
        format = format[1:len(format) - 1]
    }
    // The remaining arguments are the printf operands.
    args := make([]Ir_Expr_Handle, len(arg_exprs) - 1)
    for arg_expr, i in arg_exprs[1:] {
        val, ok := lower_eval_expr(l, arg_expr)
        if !ok {
            return {}, false
        }
        if lower_value_is_void(val) {
            lower_report(
                l,
                arg_expr.span,
                "invalid-argument",
                "void expression cannot be passed as an argument",
            )
            return {}, false
        }
        expr, eok := lower_ensure_expr(l, &val, arg_expr.span)
        if !eok {
            return {}, false
        }
        args[i] = expr
    }
    // Record the printf; the format is cloned into the module.
    stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Debug_Printf {
                format = strings.clone(format, l.module.allocator),
                args   = args,
            },
            span = span,
        })
    lower_push_pending(l, stmt)
    return lower_value_void(), true
}

/*
Reads the cooperative matrix payload of a type handle.

Inputs:

- `l`: Lowering state.
- `ty`: Type handle to inspect.

Returns:

- `info`: Cooperative matrix descriptor.
- `ok`: `true` when `ty` is a cooperative matrix type.
*/
@(private = "file")
lower_coop_matrix_type_info :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
) -> (
    info: Ir_Cooperative_Matrix_Type,
    ok: bool,
) {
    // An invalid handle has no cooperative matrix info.
    if ty == INVALID_TYPE {
        return {}, false
    }
    // Only cooperative matrix types carry the payload.
    info, ok = ir_type_get(l.module, ty).inner.(Ir_Cooperative_Matrix_Type)
    return
}

/*
Validates the data pointer argument of a cooperative matrix load or store.

Inputs:

- `l`: Lowering state.
- `arg_expr`: Pointer argument expression.
- `expected_scalar`: Element type the matrix requires.
- `require_write`: `true` for stores, which need a writable pointer.
- `span`: Source span used by diagnostics.

Returns:

- The pointer expression handle and `true`, or `INVALID_EXPR` and `false`
  after reporting.
*/
@(private = "file")
lower_coop_data_pointer :: proc(
    l: ^Lower_Context,
    arg_expr: ^Wgsl_Expr,
    expected_scalar: Ir_Scalar_Kind,
    require_write: bool,
    span: Diag_Span,
) -> (
    Ir_Expr_Handle,
    bool,
) {
    val, ok := lower_eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    // The data argument must be a pointer.
    info, is_ptr := lower_type_pointer_info(l, val.ty.ty)
    if !is_ptr {
        lower_report(
            l,
            span,
            "invalid-argument",
            "cooperative matrix operation expects a pointer to scalar memory",
        )
        return INVALID_EXPR, false
    }
    // The pointee must be a scalar of the matrix element type.
    base, is_scalar := ir_type_get(l.module, info.base).inner.(Ir_Scalar_Type)
    if !is_scalar || base.kind != expected_scalar {
        lower_report(
            l,
            span,
            "invalid-argument",
            "pointer element type must be %s to match the cooperative matrix element type",
            ir_scalar_kind_name(expected_scalar),
        )
        return INVALID_EXPR, false
    }
    // Stores need a writable pointer.
    if require_write && info.access == .Read {
        lower_report(l, span, "read-only", "cooperative matrix store requires a writable pointer")
        return INVALID_EXPR, false
    }
    // Materialize the pointer into an expression.
    pe, eok := lower_ensure_expr(l, &val, span)
    if !eok {
        return INVALID_EXPR, false
    }
    return pe, true
}

/*
Builds the stride expression of a cooperative matrix load or store.

Inputs:

- `l`: Lowering state.
- `coop`: Cooperative matrix descriptor supplying the default stride.
- `row_major`: `true` when the stride is measured along rows.
- `arg_expr`: Optional explicit stride argument.
- `span`: Source span recorded on the generated literal.

Returns:

- The stride expression handle and `true`, or `INVALID_EXPR` and `false`
  after reporting.
*/
@(private = "file")
lower_coop_stride_expr :: proc(
    l: ^Lower_Context,
    coop: Ir_Cooperative_Matrix_Type,
    row_major: bool,
    arg_expr: Maybe(^Wgsl_Expr),
    span: Diag_Span,
) -> (
    Ir_Expr_Handle,
    bool,
) {
    stride_ty := lower_type_scalar(l, .U32)
    // An explicit stride argument is converted to u32.
    if arg_expr_expr, has_arg := arg_expr.?; has_arg {
        val, ok := lower_eval_expr(l, arg_expr_expr)
        if !ok {
            return INVALID_EXPR, false
        }
        coerced, cok := lower_coerce_value(l, val, stride_ty, arg_expr_expr.span)
        if !cok {
            return INVALID_EXPR, false
        }
        ex, eok := lower_ensure_expr(l, &coerced, arg_expr_expr.span)
        if !eok {
            return INVALID_EXPR, false
        }
        return ex, true
    }
    // Otherwise the stride defaults to the matrix dimension.
    stride: u32 = row_major ? u32(coop.columns) : u32(coop.rows)
    val := lower_value_const(stride_ty, Ir_Const_Scalar{stride})
    ex, eok := lower_ensure_expr(l, &val, span)
    if !eok {
        return INVALID_EXPR, false
    }
    return ex, true
}

/*
Lowers `coopLoad<M>(p[, stride])` and `coopLoadT<M>(p[, stride])`.

Inputs:

- `l`: Lowering state.
- `callee`: Callee template holding the cooperative matrix result type.
- `row_major`: `true` for the transposed `coopLoadT` form.
- `arg_exprs`: One or two argument expressions.
- `span`: Source span of the call.

Returns:

- A cooperative matrix value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_coop_load :: proc(
    l: ^Lower_Context,
    callee: Wgsl_Ident_Template,
    row_major: bool,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Requires the cooperative matrix feature.
    lower_require_module_feature(l, .Cooperative_Matrix, span)
    if !lower_require_runtime_builtin(l, callee.name, span) {
        return {}, false
    }
    // Cooperative matrix operations are compute-only.
    lower_set_stage_requirements(l, compute_only = true)
    // One result type and one or two operands are required.
    if len(callee.template_args) != 1 {
        lower_report(l, span, "invalid-call", "'%s' expects one template argument", callee.name)
        return {}, false
    }
    if len(arg_exprs) != 1 && len(arg_exprs) != 2 {
        lower_report(l, span, "invalid-call", "'%s' expects one or two arguments", callee.name)
        return {}, false
    }
    // The result type comes from the template argument.
    result_ty := lower_resolve_type_expr(l, callee.template_args[0])
    if result_ty == INVALID_TYPE {
        return {}, false
    }
    coop, is_matrix := lower_coop_matrix_type_info(l, result_ty)
    if !is_matrix {
        lower_report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "cooperative load template argument must be a cooperative matrix type",
        )
        return {}, false
    }
    // The data pointer must match the matrix element type.
    pointer, pok := lower_coop_data_pointer(l, arg_exprs[0], coop.scalar, false, arg_exprs[0].span)
    if !pok {
        return {}, false
    }
    // The stride argument is optional.
    stride_arg: Maybe(^Wgsl_Expr)
    if len(arg_exprs) == 2 {
        stride_arg = arg_exprs[1]
    }
    stride, sok := lower_coop_stride_expr(l, coop, row_major, stride_arg, span)
    if !sok {
        return {}, false
    }
    // Record the cooperative load.
    expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Cooperative_Load {
                pointer   = pointer,
                stride    = stride,
                row_major = row_major,
            },
            ty = result_ty,
            span = span,
        })
    return lower_value_runtime(result_ty, expr), true
}

/*
Lowers `coopStore(m, p[, stride])` and `coopStoreT(m, p[, stride])`.

Inputs:

- `l`: Lowering state.
- `row_major`: `true` for the transposed `coopStoreT` form.
- `arg_exprs`: Two or three argument expressions.
- `span`: Source span of the call.

Returns:

- A void value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_coop_store :: proc(
    l: ^Lower_Context,
    row_major: bool,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Requires the cooperative matrix feature.
    lower_require_module_feature(l, .Cooperative_Matrix, span)
    if !lower_require_runtime_builtin(l, row_major ? "coopStoreT" : "coopStore", span) {
        return {}, false
    }
    // Cooperative matrix operations are compute-only.
    lower_set_stage_requirements(l, compute_only = true)
    if len(arg_exprs) != 2 && len(arg_exprs) != 3 {
        lower_report(
            l,
            span,
            "invalid-call",
            "'%s' expects two or three arguments",
            row_major ? "coopStoreT" : "coopStore",
        )
        return {}, false
    }
    // The first argument must be a cooperative matrix value.
    target_val, tok := lower_eval_expr(l, arg_exprs[0])
    if !tok {
        return {}, false
    }
    coop, is_matrix := lower_coop_matrix_type_info(l, target_val.ty.ty)
    if !is_matrix {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a cooperative matrix value as its first argument",
            row_major ? "coopStoreT" : "coopStore",
        )
        return {}, false
    }
    target, tex := lower_ensure_expr(l, &target_val, arg_exprs[0].span)
    if !tex {
        return {}, false
    }
    // The destination must be a writable pointer of the element type.
    pointer, pok := lower_coop_data_pointer(l, arg_exprs[1], coop.scalar, true, arg_exprs[1].span)
    if !pok {
        return {}, false
    }
    // The stride argument is optional.
    stride_arg: Maybe(^Wgsl_Expr)
    if len(arg_exprs) == 3 {
        stride_arg = arg_exprs[2]
    }
    stride, sok := lower_coop_stride_expr(l, coop, row_major, stride_arg, span)
    if !sok {
        return {}, false
    }
    // Record the cooperative store.
    stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Cooperative_Store {
                target    = target,
                pointer   = pointer,
                stride    = stride,
                row_major = row_major,
            },
            span = span,
        })
    lower_push_pending(l, stmt)
    return lower_value_void(), true
}

/*
Lowers `coopMultiplyAdd(a, b, c)`.

The three operands must be cooperative matrices with the A, B and C roles in
that order, sharing one element type and matching dimensions.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Three argument expressions.
- `span`: Source span of the call.

Returns:

- A cooperative matrix value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_coop_multiply_add :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Requires the cooperative matrix feature.
    lower_require_module_feature(l, .Cooperative_Matrix, span)
    if !lower_require_runtime_builtin(l, "coopMultiplyAdd", span) {
        return {}, false
    }
    // Cooperative matrix operations are compute-only.
    lower_set_stage_requirements(l, compute_only = true)
    if len(arg_exprs) != 3 {
        lower_report(l, span, "invalid-call", "'coopMultiplyAdd' expects three arguments")
        return {}, false
    }
    vals: [3]Lower_Value
    for arg_expr, i in arg_exprs {
        val, ok := lower_eval_expr(l, arg_expr)
        if !ok {
            return {}, false
        }
        vals[i] = val
    }
    // The operands must carry the A, B and C roles in order.
    expected_roles := [3]Ir_Cooperative_Role{.A, .B, .C}
    infos: [3]Ir_Cooperative_Matrix_Type
    for i in 0 ..< 3 {
        info, is_matrix := lower_coop_matrix_type_info(l, vals[i].ty.ty)
        if !is_matrix || info.role != expected_roles[i] {
            lower_report(
                l,
                arg_exprs[i].span,
                "invalid-argument",
                "'coopMultiplyAdd' argument %d must be a cooperative matrix with role %s",
                i + 1,
                ir_cooperative_role_name(expected_roles[i]),
            )
            return {}, false
        }
        infos[i] = info
    }
    // Both multiplicands must share one element type.
    if infos[0].scalar != infos[1].scalar {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'coopMultiplyAdd' multiplicands must have the same element type",
        )
        return {}, false
    }
    // All three operands must agree on the matrix dimensions.
    if infos[0].columns != infos[1].columns ||
       infos[0].rows != infos[1].rows ||
       infos[0].columns != infos[2].columns ||
       infos[0].rows != infos[2].rows {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'coopMultiplyAdd' operands must have matching cooperative matrix dimensions",
        )
        return {}, false
    }
    // Materialize the operands and emit the multiply-add.
    handles: [3]Ir_Expr_Handle
    for i in 0 ..< 3 {
        ex, ok := lower_ensure_expr(l, &vals[i], arg_exprs[i].span)
        if !ok {
            return {}, false
        }
        handles[i] = ex
    }
    result_ty := vals[2].ty.ty
    expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Cooperative_Multiply_Add {
                a = handles[0],
                b = handles[1],
                c = handles[2],
            },
            ty = result_ty,
            span = span,
        })
    return lower_value_runtime(result_ty, expr), true
}

/*
Validates a pointer to a function-scope `ray_query` variable.

Inputs:

- `l`: Lowering state.
- `arg_expr`: Pointer argument expression.
- `span`: Source span used by diagnostics.

Returns:

- The pointer expression handle and `true`, or `INVALID_EXPR` and `false`
  after reporting.
*/
@(private = "file")
lower_ray_query_pointer :: proc(
    l: ^Lower_Context,
    arg_expr: ^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Ir_Expr_Handle,
    bool,
) {
    val, ok := lower_eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    // The argument must point at a ray_query in function scope.
    info, is_ptr := lower_type_pointer_info(l, val.ty.ty)
    if !is_ptr || info.address_space != .Ir_Function || !lower_type_is_ray_query(l, info.base) {
        lower_report(
            l,
            span,
            "invalid-argument",
            "expected a pointer to a function-scope ray_query variable",
        )
        return INVALID_EXPR, false
    }
    // Materialize the pointer into an expression.
    pe, eok := lower_ensure_expr(l, &val, span)
    if !eok {
        return INVALID_EXPR, false
    }
    return pe, true
}

/*
Lowers the `rayQuery*` builtins.

Each builtin takes a pointer to a function-scope `ray_query` variable as its
first argument. Initialization, traversal and termination lower to statements;
the intersection getters produce a value.

Inputs:

- `l`: Lowering state.
- `name`: One of the `rayQuery*` builtin names.
- `arg_exprs`: Argument expressions in source order.
- `span`: Source span of the call.

Returns:

- A void or `RayIntersection` value and `true`, or a zero value and `false`
  after reporting.
*/
@(private = "file")
lower_builtin_ray_query :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // ray_query builtins require the ray query feature.
    lower_require_module_feature(l, .Ray_Query, span)
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    // Each ray_query builtin has its own argument list.
    switch name {
    // Initialization takes the query, the acceleration structure and a RayDesc.
    case "rayQueryInitialize":
        if len(arg_exprs) != 3 {
            lower_report(l, span, "invalid-call", "'rayQueryInitialize' expects three arguments")
            return {}, false
        }
        query, qok := lower_ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        acc_val, aok := lower_eval_expr(l, arg_exprs[1])
        if !aok {
            return {}, false
        }
        if !lower_type_is_acceleration_structure(l, acc_val.ty.ty) {
            lower_report(
                l,
                arg_exprs[1].span,
                "invalid-argument",
                "'rayQueryInitialize' expects an acceleration_structure value",
            )
            return {}, false
        }
        acc_expr, aex := lower_ensure_expr(l, &acc_val, arg_exprs[1].span)
        if !aex {
            return {}, false
        }
        desc_val, dok := lower_eval_expr_hint(l, arg_exprs[2], lower_ray_desc_type(l))
        if !dok {
            return {}, false
        }
        desc_ty := lower_ray_desc_type(l)
        coerced, cok := lower_coerce_value(l, desc_val, desc_ty, arg_exprs[2].span)
        if !cok {
            return {}, false
        }
        desc_expr, dex := lower_ensure_expr(l, &coerced, arg_exprs[2].span)
        if !dex {
            return {}, false
        }
        stmt := ir_add_statement(l.module, Ir_Statement {
                kind = Ir_Stmt_Ray_Query {
                    query                  = query,
                    kind                   = .Initialize,
                    acceleration_structure = acc_expr,
                    descriptor             = desc_expr,
                },
                span = span,
            })
        lower_push_pending(l, stmt)
        return lower_value_void(), true

    // Proceeding runs one traversal step and yields a bool result.
    case "rayQueryProceed":
        if len(arg_exprs) != 1 {
            lower_report(l, span, "invalid-call", "'rayQueryProceed' expects one argument")
            return {}, false
        }
        query, qok := lower_ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        bool_ty := lower_type_scalar(l, .Bool)
        result_expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Ray_Query_Result{},
            ty   = bool_ty,
            span = span,
        })
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Ray_Query {
                query  = query,
                kind   = .Proceed,
                result = result_expr,
            },
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_runtime(bool_ty, result_expr), true

    // Intersection creation takes an f32 hit distance.
    case "rayQueryGenerateIntersection":
        if len(arg_exprs) != 2 {
            lower_report(
                l,
                span,
                "invalid-call",
                "'rayQueryGenerateIntersection' expects two arguments",
            )
            return {}, false
        }
        query, qok := lower_ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        hit_val, hok := lower_eval_expr(l, arg_exprs[1])
        if !hok {
            return {}, false
        }
        f32_ty := lower_type_scalar(l, .F32)
        coerced, cok := lower_coerce_value(l, hit_val, f32_ty, arg_exprs[1].span)
        if !cok {
            return {}, false
        }
        hit_expr, hex := lower_ensure_expr(l, &coerced, arg_exprs[1].span)
        if !hex {
            return {}, false
        }
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Ray_Query {
                query = query,
                kind  = .Generate_Intersection,
                hit_t = hit_expr,
            },
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_void(), true

    // Confirmation and termination take only the query and yield no value.
    case "rayQueryConfirmIntersection", "rayQueryTerminate":
        if len(arg_exprs) != 1 {
            lower_report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        query, qok := lower_ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Ray_Query {
                query = query,
                kind  = name == "rayQueryConfirmIntersection" ? .Confirm_Intersection : .Terminate,
            },
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_void(), true

    // Intersection getters return the predeclared RayIntersection struct.
    case "rayQueryGetCommittedIntersection", "rayQueryGetCandidateIntersection":
        if len(arg_exprs) != 1 {
            lower_report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        query, qok := lower_ray_query_pointer(l, arg_exprs[0], arg_exprs[0].span)
        if !qok {
            return {}, false
        }
        result_ty := lower_ray_intersection_type(l)
        expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Ray_Query_Get_Intersection {
                query     = query,
                committed = name == "rayQueryGetCommittedIntersection",
            },
            ty = result_ty,
            span = span,
        })
        return lower_value_runtime(result_ty, expr), true
    }
    // Every name routed here by the dispatch table is handled above.
    lower_report(l, span, "internal-error", "internal error: unknown ray_query builtin '%s'", name)
    return {}, false
}

/*
Evaluates an acceleration structure argument of a ray tracing builtin.

Inputs:

- `l`: Lowering state.
- `arg_expr`: Argument expression.
- `ir_builtin_name`: Builtin name used in the diagnostic.

Returns:

- The expression handle and `true`, or `INVALID_EXPR` and `false` after
  reporting.
*/
@(private = "file")
lower_eval_acceleration_structure_arg :: proc(
    l: ^Lower_Context,
    arg_expr: ^Wgsl_Expr,
    ir_builtin_name: string,
) -> (
    Ir_Expr_Handle,
    bool,
) {
    val, ok := lower_eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    // The argument must be an acceleration structure value.
    if !lower_type_is_acceleration_structure(l, val.ty.ty) {
        lower_report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' expects an acceleration_structure value",
            ir_builtin_name,
        )
        return INVALID_EXPR, false
    }
    // Materialize the value into an expression.
    expr, eok := lower_ensure_expr(l, &val, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    return expr, true
}

/*
Evaluates a `RayDesc` argument of a ray tracing builtin.

Inputs:

- `l`: Lowering state.
- `arg_expr`: Argument expression.
- `ir_builtin_name`: Builtin name used in the diagnostic.

Returns:

- The expression handle and `true`, or `INVALID_EXPR` and `false` after
  reporting.
*/
@(private = "file")
lower_eval_ray_desc_arg :: proc(
    l: ^Lower_Context,
    arg_expr: ^Wgsl_Expr,
    ir_builtin_name: string,
) -> (
    Ir_Expr_Handle,
    bool,
) {
    desc_ty := lower_ray_desc_type(l)
    // Evaluate with the RayDesc type as a hint.
    val, ok := lower_eval_expr_hint(l, arg_expr, desc_ty)
    if !ok {
        return INVALID_EXPR, false
    }
    // The value must convert to RayDesc.
    coerced, cok := lower_coerce_value(l, val, desc_ty, arg_expr.span)
    if !cok {
        lower_report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' expects a RayDesc value",
            ir_builtin_name,
        )
        return INVALID_EXPR, false
    }
    expr, eok := lower_ensure_expr(l, &coerced, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    return expr, true
}

/*
Evaluates a `u32` argument of a reorder or hit object builtin.

Inputs:

- `l`: Lowering state.
- `arg_expr`: Argument expression.
- `ir_builtin_name`: Builtin name used in the diagnostic.

Returns:

- The expression handle and `true`, or `INVALID_EXPR` and `false` after
  reporting.
*/
@(private = "file")
lower_eval_u32_arg :: proc(
    l: ^Lower_Context,
    arg_expr: ^Wgsl_Expr,
    ir_builtin_name: string,
) -> (
    Ir_Expr_Handle,
    bool,
) {
    u32_ty := lower_type_scalar(l, .U32)
    // Evaluate with u32 as a hint.
    val, ok := lower_eval_expr_hint(l, arg_expr, u32_ty)
    if !ok {
        return INVALID_EXPR, false
    }
    // Only values convertible to u32 are accepted.
    coerced, cok := lower_coerce_value(l, val, u32_ty, arg_expr.span)
    if !cok {
        lower_report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' expects u32 operands",
            ir_builtin_name,
        )
        return INVALID_EXPR, false
    }
    expr, eok := lower_ensure_expr(l, &coerced, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    return expr, true
}

/*
Validates a ray payload argument of a ray tracing builtin.

WGSL requires the payload to be a pointer directly to a module-scope variable,
so anything more complex than a global reference is rejected.

Inputs:

- `l`: Lowering state.
- `arg_expr`: Argument expression.
- `ir_builtin_name`: Builtin name used in the diagnostic.

Returns:

- The expression handle and `true`, or `INVALID_EXPR` and `false` after
  reporting.
*/
@(private = "file")
lower_ray_payload_pointer :: proc(
    l: ^Lower_Context,
    arg_expr: ^Wgsl_Expr,
    ir_builtin_name: string,
) -> (
    Ir_Expr_Handle,
    bool,
) {
    val, ok := lower_eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    // The payload must be a pointer in a payload address space.
    info, is_ptr := lower_type_pointer_info(l, val.ty.ty)
    if !is_ptr ||
       (info.address_space != .Ray_Payload && info.address_space != .Incoming_Ray_Payload) {
        lower_report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' expects a pointer to a ray_payload or incoming_ray_payload variable",
            ir_builtin_name,
        )
        return INVALID_EXPR, false
    }
    expr, eok := lower_ensure_expr(l, &val, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    // Guard against a stale expression handle.
    if int(expr) >= len(l.module.expressions) {
        return INVALID_EXPR, false
    }
    // WGSL requires a direct reference to a module-scope payload.
    _, is_global := l.module.expressions[int(expr)].kind.(Ir_Expr_Global_Reference)
    if !is_global {
        lower_report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' payload must be a pointer directly to a module-scope ray payload variable",
            ir_builtin_name,
        )
        return INVALID_EXPR, false
    }
    return expr, true
}

/*
Validates a pointer to a `hit_object` variable.

Inputs:

- `l`: Lowering state.
- `arg_expr`: Argument expression.
- `ir_builtin_name`: Builtin name used in the diagnostic.

Returns:

- The expression handle and `true`, or `INVALID_EXPR` and `false` after
  reporting.
*/
@(private = "file")
lower_hit_object_pointer :: proc(
    l: ^Lower_Context,
    arg_expr: ^Wgsl_Expr,
    ir_builtin_name: string,
) -> (
    Ir_Expr_Handle,
    bool,
) {
    val, ok := lower_eval_expr(l, arg_expr)
    if !ok {
        return INVALID_EXPR, false
    }
    // The argument must be a pointer to a hit_object.
    info, is_ptr := lower_type_pointer_info(l, val.ty.ty)
    if !is_ptr || !lower_type_is_hit_object(l, info.base) {
        lower_report(
            l,
            arg_expr.span,
            "invalid-argument",
            "'%s' expects a pointer to a hit_object variable",
            ir_builtin_name,
        )
        return INVALID_EXPR, false
    }
    // Materialize the pointer into an expression.
    expr, eok := lower_ensure_expr(l, &val, arg_expr.span)
    if !eok {
        return INVALID_EXPR, false
    }
    return expr, true
}

/*
Lowers `traceRay(acc, desc, payload)`.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length three.
- `span`: Source span of the call.

Returns:

- A void value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_trace_ray :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // `traceRay` requires the ray tracing pipeline feature.
    lower_require_module_feature(l, .Ray_Tracing_Pipeline, span)
    if !lower_require_runtime_builtin(l, "traceRay", span) {
        return {}, false
    }
    if len(arg_exprs) != 3 {
        lower_report(l, span, "invalid-call", "'traceRay' expects three arguments")
        return {}, false
    }
    // Arguments are acceleration structure, RayDesc and payload.
    acc, acc_ok := lower_eval_acceleration_structure_arg(l, arg_exprs[0], "traceRay")
    if !acc_ok {
        return {}, false
    }
    desc, desc_ok := lower_eval_ray_desc_arg(l, arg_exprs[1], "traceRay")
    if !desc_ok {
        return {}, false
    }
    payload, payload_ok := lower_ray_payload_pointer(l, arg_exprs[2], "traceRay")
    if !payload_ok {
        return {}, false
    }
    // Record the trace statement.
    stmt := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Trace_Ray {
            acceleration_structure = acc,
            descriptor             = desc,
            payload                = payload,
        },
        span = span,
    })
    lower_push_pending(l, stmt)
    return lower_value_void(), true
}

/*
Lowers the `hitObject*` builtins.

Every form takes a pointer to a `hit_object` variable as its first argument.
Recording and tracing forms lower to statements, while the predicate and
intersection getters produce a value.

Inputs:

- `l`: Lowering state.
- `name`: One of the `hitObject*` builtin names.
- `arg_exprs`: Argument expressions in source order.
- `span`: Source span of the call.

Returns:

- A bool, `RayIntersection` or void value and `true`, or a zero value and
  `false` after reporting.
*/
@(private = "file")
lower_builtin_hit_object :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The hit object model requires the invocation reorder feature.
    lower_require_module_feature(l, .Ray_Tracing_Invocation_Reorder, span)
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    switch name {
    // Tracing into a hit object takes acceleration structure, desc and payload.
    case "hitObjectTraceRay":
        if len(arg_exprs) != 4 {
            lower_report(l, span, "invalid-call", "'%s' expects four arguments", name)
            return {}, false
        }
        hit_object, ho_ok := lower_hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        acc, acc_ok := lower_eval_acceleration_structure_arg(l, arg_exprs[1], name)
        if !acc_ok {
            return {}, false
        }
        desc, desc_ok := lower_eval_ray_desc_arg(l, arg_exprs[2], name)
        if !desc_ok {
            return {}, false
        }
        payload, payload_ok := lower_ray_payload_pointer(l, arg_exprs[3], name)
        if !payload_ok {
            return {}, false
        }
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Hit_Object {
                hit_object             = hit_object,
                kind                   = .Trace_Ray,
                acceleration_structure = acc,
                descriptor             = desc,
                payload                = payload,
            },
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_void(), true

    // Recording a miss only needs a RayDesc.
    case "hitObjectRecordMiss":
        if len(arg_exprs) != 2 {
            lower_report(l, span, "invalid-call", "'%s' expects two arguments", name)
            return {}, false
        }
        hit_object, ho_ok := lower_hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        desc, desc_ok := lower_eval_ray_desc_arg(l, arg_exprs[1], name)
        if !desc_ok {
            return {}, false
        }
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Hit_Object {
                hit_object = hit_object,
                kind       = .Record_Miss,
                descriptor = desc,
            },
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_void(), true

    // Query recording copies the state of a ray_query pointer.
    case "hitObjectRecordFromQuery":
        if len(arg_exprs) != 2 {
            lower_report(l, span, "invalid-call", "'%s' expects two arguments", name)
            return {}, false
        }
        hit_object, ho_ok := lower_hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        query, qok := lower_ray_query_pointer(l, arg_exprs[1], arg_exprs[1].span)
        if !qok {
            return {}, false
        }
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Hit_Object {
                hit_object = hit_object,
                kind       = .Record_From_Query,
                query      = query,
            },
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_void(), true

    // Recording an empty hit object takes no further arguments.
    case "hitObjectRecordEmpty":
        if len(arg_exprs) != 1 {
            lower_report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        hit_object, ho_ok := lower_hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Hit_Object {
                hit_object = hit_object,
                kind       = .Record_Empty,
            },
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_void(), true

    // Executing the deferred shader needs the payload to write to.
    case "hitObjectExecuteShader":
        if len(arg_exprs) != 2 {
            lower_report(l, span, "invalid-call", "'%s' expects two arguments", name)
            return {}, false
        }
        hit_object, ho_ok := lower_hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        payload, payload_ok := lower_ray_payload_pointer(l, arg_exprs[1], name)
        if !payload_ok {
            return {}, false
        }
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Hit_Object {
                hit_object = hit_object,
                kind       = .Execute_Shader,
                payload    = payload,
            },
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_void(), true

    // The predicate queries all return bool.
    case "hitObjectIsEmpty", "hitObjectIsHit", "hitObjectIsMiss":
        if len(arg_exprs) != 1 {
            lower_report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        hit_object, ho_ok := lower_hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        query: Ir_Hit_Object_Query_Kind
        switch name {
        case "hitObjectIsEmpty":
            query = .Is_Empty
        case "hitObjectIsHit":
            query = .Is_Hit
        case:
            query = .Is_Miss
        }
        bool_ty := lower_type_scalar(l, .Bool)
        expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Hit_Object_Query {
                hit_object = hit_object,
                query      = query,
            },
            ty = bool_ty,
            span = span,
        })
        return lower_value_runtime(bool_ty, expr), true

    // The intersection getter returns the predeclared RayIntersection struct.
    case "hitObjectGetIntersection":
        if len(arg_exprs) != 1 {
            lower_report(l, span, "invalid-call", "'%s' expects one argument", name)
            return {}, false
        }
        hit_object, ho_ok := lower_hit_object_pointer(l, arg_exprs[0], name)
        if !ho_ok {
            return {}, false
        }
        result_ty := lower_ray_intersection_type(l)
        expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Hit_Object_Query {
                hit_object = hit_object,
                query      = .Intersection,
            },
            ty = result_ty,
            span = span,
        })
        return lower_value_runtime(result_ty, expr), true
    }
    // Every name routed here by the dispatch table is handled above.
    lower_report(l, span, "internal-error", "internal error: unknown hit_object builtin '%s'", name)
    return {}, false
}

/*
Lowers the `reorderThread` builtins.

Two overloads are supported: `reorderThread(hint, bits)` and the hit object
forms `reorderThread(p[, hint, bits])`.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: One to three argument expressions.
- `span`: Source span of the call.

Returns:

- A void value and `true`, or a zero value and `false` after reporting.
*/
@(private = "file")
lower_builtin_reorder_thread :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Requires the invocation reorder feature.
    lower_require_module_feature(l, .Ray_Tracing_Invocation_Reorder, span)
    if !lower_require_runtime_builtin(l, "reorderThread", span) {
        return {}, false
    }
    // The two-argument form takes hint and bit masks, not a hit object.
    if len(arg_exprs) == 2 {
        hint, hint_ok := lower_eval_u32_arg(l, arg_exprs[0], "reorderThread")
        if !hint_ok {
            return {}, false
        }
        bits, bits_ok := lower_eval_u32_arg(l, arg_exprs[1], "reorderThread")
        if !bits_ok {
            return {}, false
        }
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Reorder_Thread{hint = hint, bits = bits},
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_void(), true
    }
    // Otherwise the first argument is a hit_object pointer.
    if len(arg_exprs) != 1 && len(arg_exprs) != 3 {
        lower_report(l, span, "invalid-call", "'reorderThread' expects 1, 2 or 3 arguments")
        return {}, false
    }
    // The hit object form always starts with the pointer.
    hit_object, ho_ok := lower_hit_object_pointer(l, arg_exprs[0], "reorderThread")
    if !ho_ok {
        return {}, false
    }
    kind := Ir_Stmt_Hit_Object {
        hit_object = hit_object,
        kind       = .Reorder,
    }
    // Three arguments add the optional hint and bits masks.
    if len(arg_exprs) == 3 {
        hint, hint_ok := lower_eval_u32_arg(l, arg_exprs[1], "reorderThread")
        if !hint_ok {
            return {}, false
        }
        bits, bits_ok := lower_eval_u32_arg(l, arg_exprs[2], "reorderThread")
        if !bits_ok {
            return {}, false
        }
        kind.hint = hint
        kind.bits = bits
    }
    // Record the reorder statement.
    stmt := ir_add_statement(l.module, Ir_Statement{kind = kind, span = span})
    lower_push_pending(l, stmt)
    return lower_value_void(), true
}

/*
Lowers `textureDimensions`, `textureNumLayers`, `textureNumLevels` and
`textureNumSamples`.

Inputs:

- `l`: Lowering state.
- `name`: One of the four texture query builtin names.
- `arg_exprs`: Texture argument plus, for `textureDimensions`, an optional
  mip level.
- `span`: Source span of the call.

Returns:

- A `u32` scalar or vector value and `true`, or a zero value and `false`
  after reporting.
*/
@(private = "file")
lower_builtin_texture_query :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    // Every query takes the texture as its first argument.
    if len(arg_exprs) < 1 {
        lower_report(l, span, "invalid-call", "'%s' expects a texture argument", name)
        return {}, false
    }
    image_val, image_ok := lower_eval_expr(l, arg_exprs[0])
    if !image_ok {
        return {}, false
    }
    image, _, img_ok := lower_image_from_value(l, image_val, arg_exprs[0].span, "first argument")
    if !img_ok {
        return {}, false
    }
    // Write access makes the query unavailable in vertex shaders.
    if image.class == .Storage && image.access != .Read {
        lower_set_stage_requirements(l, not_vertex = true)
    }
    image_expr, image_eok := lower_ensure_expr(l, &image_val, arg_exprs[0].span)
    if !image_eok {
        return {}, false
    }

    // The result type and query kind depend on the builtin name.
    ty: Ir_Type_Handle = INVALID_TYPE
    kind: Ir_Image_Query_Kind
    level: Maybe(Ir_Expr_Handle)
    switch name {
    // `textureDimensions` optionally takes a mip level.
    case "textureDimensions":
        // Only mipmapped sampled and depth textures take a level.
        if len(arg_exprs) == 2 {
            level_ok := false
            #partial switch image.class {
            case .Sampled, .Depth:
                level_ok = image.dimension != .D2_Multisampled
            case .Storage, .External:
                level_ok = false
            }
            if !level_ok {
                lower_report(
                    l,
                    arg_exprs[1].span,
                    "invalid-argument",
                    "'textureDimensions' level argument requires a mipmapped texture type",
                )
                return {}, false
            }
            lvl_val, lvl_ok := lower_eval_expr(l, arg_exprs[1])
            if !lvl_ok {
                return {}, false
            }
            coerced_level, lvl_conv := lower_coerce_int_scalar(l, lvl_val, arg_exprs[1].span)
            lvl_val = coerced_level
            if !lvl_conv {
                return {}, false
            }
            lvl_expr, lvl_eok := lower_ensure_expr(l, &lvl_val, arg_exprs[1].span)
            if !lvl_eok {
                return {}, false
            }
            level = lvl_expr
        } else if len(arg_exprs) != 1 {
            lower_report(
                l,
                span,
                "invalid-call",
                "'textureDimensions' expects one or two arguments",
            )
            return {}, false
        }
        // The result shape follows the texture dimension.
        kind = .Size
        #partial switch image.dimension {
        case .D1:
            ty = lower_type_scalar(l, .U32)
        case .D2, .D2_Array, .D2_Multisampled, .Cube, .Cube_Array:
            ty = lower_type_vector(l, 2, .U32)
        case .D3:
            ty = lower_type_vector(l, 3, .U32)
        }
    // The remaining queries all return a single u32.
    case "textureNumLayers":
        if len(arg_exprs) != 1 {
            lower_report(l, span, "invalid-call", "'textureNumLayers' expects one argument")
            return {}, false
        }
        kind = .Layers
        ty = lower_type_scalar(l, .U32)
    case "textureNumLevels":
        if len(arg_exprs) != 1 {
            lower_report(l, span, "invalid-call", "'textureNumLevels' expects one argument")
            return {}, false
        }
        kind = .Levels
        ty = lower_type_scalar(l, .U32)
    case "textureNumSamples":
        if len(arg_exprs) != 1 {
            lower_report(l, span, "invalid-call", "'textureNumSamples' expects one argument")
            return {}, false
        }
        kind = .Samples
        ty = lower_type_scalar(l, .U32)
    }
    // A missing result type means the dimension is unsupported.
    if ty == INVALID_TYPE {
        lower_report(l, span, "invalid-argument", "'%s' does not support this texture type", name)
        return {}, false
    }
    // Record the image query.
    expr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Image_Query{kind = kind, image = image_expr, level = level},
        ty = ty,
        span = span,
    })
    return lower_value_runtime(ty, expr), true
}

// Atomics, workgroupUniformLoad, frexp/modf and textureGather

/*
Validates the pointer argument of an atomic builtin.

Inputs:

- `l`: Lowering state.
- `arg_expr`: Pointer argument expression.

Returns:

- `ptr_expr`: Expression handle of the pointer.
- `atom`: Atomic descriptor of the pointee type.
- `info`: Pointer type information of the argument.
- `ok`: `false` after reporting when the pointer is not a usable atomic.
*/
@(private = "file")
lower_atomic_pointer :: proc(
    l: ^Lower_Context,
    arg_expr: ^Wgsl_Expr,
) -> (
    ptr_expr: Ir_Expr_Handle,
    atom: Ir_Atomic_Type,
    info: Ir_Pointer_Type,
    ok: bool,
) {
    val, vok := lower_eval_expr(l, arg_expr)
    if !vok {
        return INVALID_EXPR, {}, {}, false
    }
    // The argument must be a pointer.
    ptr_info, is_ptr := lower_type_pointer_info(l, val.ty.ty)
    info = ptr_info
    if !is_ptr {
        lower_report(
            l,
            arg_expr.span,
            "invalid-argument",
            "atomic builtin expects a pointer to an atomic value",
        )
        return INVALID_EXPR, {}, {}, false
    }
    // Atomics only live in storage or workgroup memory.
    if info.address_space != .Storage && info.address_space != .Work_Group {
        lower_report(
            l,
            arg_expr.span,
            "invalid-argument",
            "atomic pointers must be in the storage or workgroup address space",
        )
        return INVALID_EXPR, {}, {}, false
    }
    // Read-only pointers cannot be used with atomics.
    if info.access == .Read {
        lower_report(l, arg_expr.span, "read-only", "atomic operations require a writable pointer")
        return INVALID_EXPR, {}, {}, false
    }
    // The pointee must be an atomic type.
    base := ir_type_get(l.module, info.base).inner
    atom_ok: bool
    atom, atom_ok = base.(Ir_Atomic_Type)
    if !atom_ok {
        lower_report(
            l,
            arg_expr.span,
            "invalid-argument",
            "atomic builtin expects a pointer to an atomic value",
        )
        return INVALID_EXPR, {}, {}, false
    }
    // Materialize the pointer into an expression.
    pe, eok := lower_ensure_expr(l, &val, arg_expr.span)
    if !eok {
        return INVALID_EXPR, {}, {}, false
    }
    return pe, atom, info, true
}

/*
Lowers the scalar and vector atomic builtins.

Load, read-modify-write and exchange forms return a value; store forms lower
to a statement without a result. `atomicStoreMin` and `atomicStoreMax` are the
`atomic<vec2u>` overloads.

Inputs:

- `l`: Lowering state.
- `name`: One of the atomic builtin names.
- `arg_exprs`: Pointer followed by the value and, for compare-exchange, the
  comparison value.
- `span`: Source span of the call.

Returns:

- The atomic result value (or void) and `true`, or a zero value and `false`
  after reporting.
*/
@(private = "file")
lower_builtin_atomic :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    // `atomicStoreMin`/`Max` are the vector atomic forms.
    is_store_minmax := name == "atomicStoreMin" || name == "atomicStoreMax"
    if is_store_minmax {
        lower_require_module_feature(l, .Atomic_Vec2u_Min_Max, span)
    }
    // Only load and compare-exchange have a different arity.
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
        lower_report(l, span, "invalid-call", "'%s' expects %d arguments", name, expected)
        return {}, false
    }
    // Atomics are not available in vertex shaders.
    lower_set_stage_requirements(l, not_vertex = true)
    // Validate the atomic pointer.
    ptr, atom, ptr_info, pok := lower_atomic_pointer(l, arg_exprs[0])
    if !pok {
        return {}, false
    }
    kind := atom.scalar
    // The vector forms require atomic<vec2u> in storage read_write.
    if is_store_minmax {
        if atom.vector_size != 2 || atom.scalar != .U32 {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'%s' requires a pointer to atomic<vec2u>",
                name,
            )
            return {}, false
        }
        if ptr_info.address_space != .Storage || ptr_info.access != .Read_Write {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'%s' requires a storage read_write pointer",
                name,
            )
            return {}, false
        }
    } else if atom.vector_size != 0 {
        // The scalar forms reject the vector atomic type.
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' does not support atomic<vec2u>",
            name,
        )
        return {}, false
    }
    // The scalar forms operate on the atomic's scalar type.
    scalar_ty := lower_type_scalar(l, kind)

    // Map the builtin name onto the atomic operation.
    fun: Ir_Atomic_Fun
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

    value: Maybe(Ir_Expr_Handle)
    compare: Maybe(Ir_Expr_Handle)

    // Every form except the load takes a value argument.
    if name != "atomicLoad" {
        value_arg_index := name == "atomicCompareExchangeWeak" ? 2 : 1
        val, ok := lower_eval_expr(l, arg_exprs[value_arg_index])
        if !ok {
            return {}, false
        }
        value_target_ty := scalar_ty
        if is_store_minmax {
            value_target_ty = lower_type_vector(l, 2, .U32)
        }
        coerced, cok := lower_coerce_value(l, val, value_target_ty, arg_exprs[value_arg_index].span)
        if !cok {
            return {}, false
        }
        vex, veok := lower_ensure_expr(l, &coerced, arg_exprs[value_arg_index].span)
        if !veok {
            return {}, false
        }
        value = vex
    }
    // Compare-exchange also takes the comparison value.
    if name == "atomicCompareExchangeWeak" {
        comp_val, ok := lower_eval_expr(l, arg_exprs[1])
        if !ok {
            return {}, false
        }
        coerced, cok := lower_coerce_value(l, comp_val, scalar_ty, arg_exprs[1].span)
        if !cok {
            return {}, false
        }
        cex, ceok := lower_ensure_expr(l, &coerced, arg_exprs[1].span)
        if !ceok {
            return {}, false
        }
        compare = cex
    }

    // Stores produce no result and finish here.
    if name == "atomicStore" || is_store_minmax {
        stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Atomic{pointer = ptr, fun = fun, value = value},
            span = span,
        })
        lower_push_pending(l, stmt)
        return lower_value_void(), true
    }

    // The remaining forms return a value.
    result_ty: Ir_Type_Handle
    if name == "atomicCompareExchangeWeak" {
        struct_name := strings.concatenate({
            "__atomic_compare_exchange_result_",
            ir_scalar_kind_name(kind),
        })
        predeclared, tok := lower_predeclared_type(l, struct_name)
        if !tok {
            lower_report(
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
    // A read-modify-write captures its previous value in place.
    res_expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Atomic_Result{},
            ty   = result_ty,
            span = span,
        })
    stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Atomic {
                pointer = ptr,
                fun     = fun,
                value   = value,
                compare = compare,
                result  = res_expr,
            },
            span = span,
        })
    lower_push_pending(l, stmt)
    return lower_value_runtime(result_ty, res_expr), true
}

/*
Evaluates an integer argument of `bufferView`/`bufferArrayView` as a `u32`.

Abstract integers are range checked, constant `i32` values are normalized to
`u32`, and runtime `i32` values are converted with an `as` cast.

Inputs:

- `l`: Lowering state.
- `expr`: Argument expression to evaluate.
- `ir_builtin_name`: Builtin name used in diagnostics.
- `what`: Argument description used in diagnostics.
- `span`: Source span of the call.

Returns:

- The evaluated `u32` value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_buffer_eval_uint_arg :: proc(
    l: ^Lower_Context,
    expr: ^Wgsl_Expr,
    ir_builtin_name: string,
    what: string,
    span: Diag_Span,
) -> (
    val: Lower_Value,
    ok: bool,
) {
    // Evaluate the argument once for all of the checks below.
    v, eval_ok := lower_eval_expr(l, expr)
    if !eval_ok {
        return {}, false
    }
    // Void expressions are rejected early.
    if lower_value_is_void(v) {
        lower_report(
            l,
            span,
            "invalid-argument",
            "'%s' %s argument is invalid",
            ir_builtin_name,
            what,
        )
        return {}, false
    }
    u32_ty := lower_type_scalar(l, .U32)
    kind := Ir_Scalar_Kind.Bool
    // Abstract integers convert to u32 after a range check.
    if v.ty.abstract == .Int {
        if !v.is_const {
            lower_report(l, span, "internal-error", "internal error: abstract runtime integer")
            return {}, false
        }
        iv, iok := lower_value_const_int_i64(v)
        if !iok {
            lower_report(
                l,
                expr.span,
                "invalid-argument",
                "'%s' %s argument must be an integer",
                ir_builtin_name,
                what,
            )
            return {}, false
        }
        if iv < 0 {
            lower_report(
                l,
                expr.span,
                "invalid-argument",
                "the %s argument of '%s' must be non-negative",
                what,
                ir_builtin_name,
            )
            return {}, false
        }
        if iv > i64(max(u32)) {
            lower_report(
                l,
                expr.span,
                "invalid-argument",
                "the %s argument of '%s' is out of range",
                what,
                ir_builtin_name,
            )
            return {}, false
        }
        converted, cok := lower_coerce_value(l, v, u32_ty, expr.span)
        if !cok {
            return {}, false
        }
        return converted, true
    }
    // Any other abstract kind is not an integer.
    if v.ty.abstract != .None {
        lower_report(
            l,
            expr.span,
            "invalid-argument",
            "'%s' %s argument must be an integer",
            ir_builtin_name,
            what,
        )
        return {}, false
    }
    // Concrete arguments must be i32 or u32 scalars.
    sk, sk_ok := lower_type_scalar_kind(l, v.ty.ty)
    if !sk_ok || (sk != .I32 && sk != .U32) || !lower_type_is_scalar(l, v.ty.ty) {
        lower_report(
            l,
            expr.span,
            "invalid-argument",
            "'%s' %s argument must be an i32 or u32 value",
            ir_builtin_name,
            what,
        )
        return {}, false
    }
    kind = sk
    // Constant arguments are range checked and normalized to u32.
    if v.is_const && lower_expr_is_const_expr(l, expr) {
        iv, iok := lower_value_const_int_i64(v)
        if !iok {
            lower_report(
                l,
                expr.span,
                "invalid-argument",
                "'%s' %s argument must be an integer",
                ir_builtin_name,
                what,
            )
            return {}, false
        }
        if iv < 0 {
            lower_report(
                l,
                expr.span,
                "invalid-argument",
                "the %s argument of '%s' must be non-negative",
                what,
                ir_builtin_name,
            )
            return {}, false
        }
        if iv > i64(max(u32)) {
            lower_report(
                l,
                expr.span,
                "invalid-argument",
                "the %s argument of '%s' is out of range",
                what,
                ir_builtin_name,
            )
            return {}, false
        }
        if sk == .I32 {
            return Lower_Value {
                    ty = Lower_VType{ty = u32_ty},
                    is_const = true,
                    const_expr = v.const_expr,
                    const_val = Ir_Const_Scalar{value = u32(iv)},
                }, true
        }
        return v, true
    }
    // A runtime i32 converts through an `as` cast.
    if kind == .I32 {
        pe, eok := lower_ensure_expr(l, &v, expr.span)
        if !eok {
            return {}, false
        }
        as_expr := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_As{expr = pe},
                ty = u32_ty,
                span = expr.span,
            })
        return lower_value_runtime(u32_ty, as_expr), true
    }
    return v, true
}

/*
Computes the size metrics `bufferView` needs for a view type.

Inputs:

- `l`: Lowering state.
- `ty`: Type to describe.

Returns:

- `min_size`: Smallest buffer size the view needs, in bytes.
- `ret_offset`: Offset of the trailing runtime-sized array, 0 if none.
- `ret_stride`: Stride of the trailing runtime-sized array, 0 if none.
- `fixed`: `true` when the type has a creation-fixed footprint.
- `ok`: `false` when `ty` cannot be the target of a buffer view.
*/
@(private = "file")
lower_buffer_view_type_metrics :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
) -> (
    min_size: u32,
    ret_offset: u32,
    ret_stride: u32,
    fixed: bool,
    ok: bool,
) {
    // An invalid type has no buffer view metrics.
    if ty == INVALID_TYPE {
        return
    }
    // Fixed-footprint types expose their size as the minimum.
    fixed = lower_type_has_creation_fixed_footprint(l, ty)
    if fixed {
        size, _ := lower_type_size_align(l, ty)
        return size, 0, 0, true, true
    }
    t := ir_type_get(l.module, ty)
    #partial switch inner in t.inner {
    // A runtime-sized array uses its stride as the minimum size.
    case Ir_Array_Type:
        if _, is_dyn := inner.size.(Ir_Array_Dynamic); !is_dyn {
            return 0, 0, 0, false, false
        }
        // An explicit `@stride` wins over the aligned element size.
        if inner.stride == 0 {
            base_size, base_align := lower_type_size_align(l, inner.base)
            ret_stride = (base_size + base_align - 1) & ~(base_align - 1)
        } else {
            ret_stride = inner.stride
        }
        return ret_stride, 0, ret_stride, false, true
    // A struct must end in a runtime-sized array member.
    case Ir_Struct_Type:
        if len(inner.members) == 0 {
            return 0, 0, 0, false, false
        }
        last := inner.members[len(inner.members) - 1]
        last_arr, is_arr := ir_type_get(l.module, last.ty).inner.(Ir_Array_Type)
        if !is_arr {
            return 0, 0, 0, false, false
        }
        if _, is_dyn := last_arr.size.(Ir_Array_Dynamic); !is_dyn {
            return 0, 0, 0, false, false
        }
        if last_arr.stride == 0 {
            last_size, last_align := lower_type_size_align(l, last_arr.base)
            ret_stride = (last_size + last_align - 1) & ~(last_align - 1)
        } else {
            ret_stride = last_arr.stride
        }
        ret_offset = last.offset
        return last.offset + ret_stride, ret_offset, ret_stride, false, true
    }
    return 0, 0, 0, false, false
}

/*
Lowers `bufferLength(p)`, `bufferView<T>(p, offset)` and
`bufferArrayView<T>(p, offset, size)`.

The view type must be host-shareable, atomic-free and, for the array form, not
have a creation-fixed footprint.

Inputs:

- `l`: Lowering state.
- `name`: Which of the three buffer view builtins is being lowered.
- `callee`: Callee template holding the optional view type.
- `arg_exprs`: Pointer, offset and, for the array form, size.
- `span`: Source span of the call.

Returns:

- A `u32` or pointer value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_buffer_view :: proc(
    l: ^Lower_Context,
    name: string,
    callee: Wgsl_Ident_Template,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Buffer views require the buffer view feature.
    lower_require_module_feature(l, .Buffer_View, span)
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    // Each form has a fixed arity and template argument count.
    arg_count := name == "bufferLength" ? 1 : (name == "bufferArrayView" ? 3 : 2)
    if name == "bufferLength" {
        if len(callee.template_args) != 0 {
            lower_report(l, span, "invalid-call", "'bufferLength' does not take template arguments")
            return {}, false
        }
    } else if len(callee.template_args) != 1 {
        lower_report(l, span, "invalid-call", "'%s' expects one template type argument", name)
        return {}, false
    }
    if len(arg_exprs) != arg_count {
        lower_report(l, span, "invalid-call", "'%s' expects %d arguments", name, arg_count)
        return {}, false
    }
    // The first argument must be a pointer to a buffer.
    ptr_val, ptr_ok := lower_eval_expr(l, arg_exprs[0])
    if !ptr_ok {
        return {}, false
    }
    ptr_info, is_ptr := lower_type_pointer_info(l, ptr_val.ty.ty)
    if !is_ptr {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a pointer to a buffer",
            name,
        )
        return {}, false
    }
    _, is_buffer := ir_type_get(l.module, ptr_info.base).inner.(Ir_Buffer_Type)
    if !is_buffer {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects a pointer to a buffer",
            name,
        )
        return {}, false
    }
    ptr_expr, ptr_expr_ok := lower_ensure_expr(l, &ptr_val, arg_exprs[0].span)
    if !ptr_expr_ok {
        return {}, false
    }
    u32_ty := lower_type_scalar(l, .U32)
    if name == "bufferLength" {
        expr := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Buffer_Length{buffer = ptr_expr},
                ty = u32_ty,
                span = span,
            })
        return lower_value_runtime(u32_ty, expr), true
    }
    // The remaining forms take the view type as a template argument.
    ret_ty := lower_resolve_type_expr(l, callee.template_args[0])
    if ret_ty == INVALID_TYPE {
        return {}, false
    }
    // The view type must be host-shareable and atomic-free.
    if lower_type_is_buffer(l, ret_ty) {
        lower_report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "return type of '%s' cannot be a buffer",
            name,
        )
        return {}, false
    }
    if !lower_type_host_shareable(l, ret_ty) || lower_type_contains_override_array(l, ret_ty) {
        lower_report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "return type of '%s' must be host-shareable",
            name,
        )
        return {}, false
    }
    if lower_type_contains_atomic(l, ret_ty) {
        lower_report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "return type of '%s' cannot contain an atomic type",
            name,
        )
        return {}, false
    }
    // Metrics depend on whether the view type has a fixed footprint.
    min_size, ret_offset, ret_stride, fixed, metrics_ok := lower_buffer_view_type_metrics(l, ret_ty)
    if !metrics_ok {
        lower_report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "invalid return type for '%s'",
            name,
        )
        return {}, false
    }
    if name == "bufferArrayView" && fixed {
        lower_report(
            l,
            callee.template_args[0].span,
            "invalid-argument",
            "return type of '%s' cannot have a fixed footprint",
            name,
        )
        return {}, false
    }
    // The offset is a u32 and must be aligned for the view type.
    offset_val, offset_ok := lower_buffer_eval_uint_arg(l, arg_exprs[1], name, "offset", span)
    if !offset_ok {
        return {}, false
    }
    offset_const: Maybe(u32)
    if offset_val.is_const {
        if iv, iok := lower_value_const_int_i64(offset_val); iok {
            offset_const = u32(iv)
        }
    }
    _, ret_align := lower_type_size_align(l, ret_ty)
    if off, has_off := offset_const.?; has_off {
        if ret_align > 1 && off % ret_align != 0 {
            lower_report(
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
    offset_expr, offset_eok := lower_ensure_expr(l, &offset_val, arg_exprs[1].span)
    if !offset_eok {
        return {}, false
    }
    off_u64 := u64(0)
    if off, has_off := offset_const.?; has_off {
        off_u64 = u64(off)
    }
    // `bufferView` checks the required range against the buffer size.
    if name == "bufferView" {
        if off_u64 + u64(min_size) > u64(max(u32)) {
            lower_report(
                l,
                arg_exprs[1].span,
                "invalid-argument",
                "offset plus minimum view size overflows u32",
            )
            return {}, false
        }
        if off, has_off := offset_const.?; has_off {
            lower_buffer_view_check_requirement(l, ptr_expr, u64(off) + u64(min_size), span)
        }
        result_ptr_ty := lower_type_pointer(l, ret_ty, ptr_info.address_space, ptr_info.access)
        expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Buffer_View{buffer = ptr_expr, offset = offset_expr},
            ty = result_ptr_ty,
            span = span,
        })
        return lower_value_runtime(result_ptr_ty, expr), true
    }
    // `bufferArrayView` additionally takes the byte size of the view.
    size_val, size_ok := lower_buffer_eval_uint_arg(l, arg_exprs[2], name, "size", span)
    if !size_ok {
        return {}, false
    }
    size_const: Maybe(u32)
    if size_val.is_const {
        if iv, iok := lower_value_const_int_i64(size_val); iok {
            size_const = u32(iv)
        }
    }
    if size_value, has_size := size_const.?; has_size {
        if size_value < min_size {
            lower_report(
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
            lower_report(
                l,
                arg_exprs[2].span,
                "invalid-argument",
                "size argument of '%s' is not a multiple of the array stride",
                name,
            )
            return {}, false
        }
    }
    size_expr, size_eok := lower_ensure_expr(l, &size_val, arg_exprs[2].span)
    if !size_eok {
        return {}, false
    }
    if off_u64 + u64(min_size) > u64(max(u32)) {
        lower_report(l, span, "invalid-argument", "offset plus minimum view size overflows u32")
        return {}, false
    }
    if off, has_off := offset_const.?; has_off {
        req_size := u64(min_size)
        if size_value, has_size := size_const.?; has_size {
            req_size = u64(size_value)
        }
        lower_buffer_view_check_requirement(l, ptr_expr, u64(off) + req_size, span)
    }
    result_ptr_ty := lower_type_pointer(l, ret_ty, ptr_info.address_space, ptr_info.access)
    expr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Buffer_Array_View {
            buffer = ptr_expr,
            offset = offset_expr,
            size   = size_expr,
        },
        ty = result_ptr_ty,
        span = span,
    })
    return lower_value_runtime(result_ptr_ty, expr), true
}

/*
Lowers `workgroupUniformLoad(p)` for a workgroup pointer.

The atomic overload returns the loaded scalar instead of the atomic type.

Inputs:

- `l`: Lowering state.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A value of the pointee type and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_workgroup_uniform_load :: proc(
    l: ^Lower_Context,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The arity check runs before the pointer is evaluated.
    if len(arg_exprs) != 1 {
        lower_report(l, span, "invalid-call", "'workgroupUniformLoad' expects one argument")
        return {}, false
    }
    // `workgroupUniformLoad` is compute-only.
    lower_set_stage_requirements(l, compute_only = true)
    // The load must be uniform across the workgroup.
    lower_mark_expr_uniformity_required(l)
    if !lower_require_runtime_builtin(l, "workgroupUniformLoad", span) {
        return {}, false
    }
    val, ok := lower_eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    // The argument must point into workgroup memory.
    info, is_ptr := lower_type_pointer_info(l, val.ty.ty)
    if !is_ptr || info.address_space != .Work_Group {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'workgroupUniformLoad' expects a pointer to workgroup memory",
        )
        return {}, false
    }
    pe, eok := lower_ensure_expr(l, &val, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    // The result type is the pointee, except for the atomic overload.
    result_ty := info.base
    // The atomic overload loads the underlying scalar value.
    #partial switch inner in ir_type_get(l.module, info.base).inner {
    case Ir_Atomic_Type:
        // The atomic overload returns the loaded scalar value.
        if inner.scalar != .I32 && inner.scalar != .U32 {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'workgroupUniformLoad' atomic overload only supports i32 and u32",
            )
            return {}, false
        }
        result_ty = lower_type_scalar(l, inner.scalar)
    case:
        if lower_type_contains_atomic(l, info.base) || !lower_type_constructible(l, info.base) {
            lower_report(
                l,
                arg_exprs[0].span,
                "invalid-argument",
                "'workgroupUniformLoad' requires a pointer to a constructible type with no atomics",
            )
            return {}, false
        }
    }
    // Record the uniform load.
    expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Workgroup_Uniform_Load{pointer = pe},
            ty = result_ty,
            span = span,
        })
    return lower_value_runtime(result_ty, expr), true
}

/*
Lowers `frexp(e)` and `modf(e)`.

Both return a predeclared result struct with two fields: the fraction and
either the exponent (`frexp`) or the whole part (`modf`).

Inputs:

- `l`: Lowering state.
- `is_frexp`: `true` for `frexp`, `false` for `modf`.
- `arg_exprs`: Argument expressions, expected to have length one.
- `span`: Source span of the call.

Returns:

- A `__frexp_result_*` or `__modf_result_*` value and `true`, or a zero value
  and `false` after reporting.
*/
@(private = "file")
lower_builtin_frexp_modf :: proc(
    l: ^Lower_Context,
    is_frexp: bool,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Only the diagnostic name and the result struct differ.
    name := is_frexp ? "frexp" : "modf"
    if len(arg_exprs) != 1 {
        lower_report(l, span, "invalid-call", "'%s' expects one argument", name)
        return {}, false
    }
    arg_in, ok := lower_eval_expr(l, arg_exprs[0])
    if !ok {
        return {}, false
    }
    // Abstract integers widen to abstract floats.
    if arg_in.ty.abstract == .Int {
        converted, cok := lower_abstract_int_to_float(l, arg_in, arg_exprs[0].span)
        if !cok {
            return {}, false
        }
        arg_in = converted
    }
    arg := arg_in
    // Only f32 and f16 scalars or vectors are accepted.
    shape, shape_ok := lower_get_shape_info(l, arg.ty.ty)
    if !shape_ok ||
       shape.kind == .Matrix ||
       (shape.scalar_kind != .F32 && shape.scalar_kind != .F16) {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects an f32 or f16 scalar or vector",
            name,
        )
        return {}, false
    }
    // The result struct is selected by shape and element kind.
    result_kind: Ir_Scalar_Kind = arg.ty.abstract == .Float ? .F32 : shape.scalar_kind
    suffix := result_kind == .F32 ? "f32" : "f16"
    base_name := is_frexp ? "__frexp_result_" : "__modf_result_"
    ir_type_name: string
    if shape.kind == .Vector {
        ir_type_name = strings.concatenate(
            {base_name, "vec", fmt.aprintf("%d", shape.size), "_", suffix},
        )
    } else {
        ir_type_name = strings.concatenate({base_name, suffix})
    }
    result_ty, tyok := lower_predeclared_type(l, ir_type_name)
    if !tyok {
        return {}, false
    }
    // A concrete operand must already have the shape named by the predeclared
    // result type, otherwise the struct built below would carry a mismatched type.
    expected_arg_ty := lower_type_scalar(l, result_kind)
    if shape.kind == .Vector {
        expected_arg_ty = lower_type_vector(l, shape.size, result_kind)
    }
    if arg.ty.abstract == .None && arg.ty.ty != expected_arg_ty {
        lower_report(
            l,
            arg_exprs[0].span,
            "invalid-argument",
            "'%s' expects an f32 or f16 scalar or vector",
            name,
        )
        return {}, false
    }
    // Fold the constant case into the result struct fields.
    if arg.is_const {
        values, vok := lower_const_float_leaves(l, arg, span)
        if !vok {
            return {}, false
        }
        result_abstract := arg.ty.abstract
        float_kind := result_kind
        fract_vals := make([]Ir_Const_Value, len(values))
        second_vals := make([]Ir_Const_Value, len(values))
        for f, i in values {
            // `frexp` splits into fraction and exponent, `modf` into fraction and whole.
            if is_frexp {
                frac, exp := math.frexp_f64(f)
                // The abstract float payload keeps the full f64 fraction.
                if result_abstract == .Float {
                    fract_vals[i] = Ir_Const_Scalar{frac}
                } else {
                    fract_vals[i] = Ir_Const_Scalar{lower_math_scalar_from_float(float_kind, frac)}
                }
                second_vals[i] = Ir_Const_Scalar{i32(exp)}
            } else {
                whole := math.trunc(f)
                fract := f - whole
                if result_abstract == .Float {
                    fract_vals[i] = Ir_Const_Scalar{fract}
                    second_vals[i] = Ir_Const_Scalar{whole}
                } else {
                    fract_vals[i] = Ir_Const_Scalar{lower_math_scalar_from_float(float_kind, fract)}
                    whole_scalar := lower_math_scalar_from_float(float_kind, whole)
                    second_vals[i] = Ir_Const_Scalar{whole_scalar}
                }
            }
        }
        // Vectors store per-field composites, scalars a single leaf.
        field0: Ir_Const_Value
        field1: Ir_Const_Value
        if shape.kind == .Vector {
            field0 = Ir_Const_Composite {
                components = fract_vals,
            }
            field1 = Ir_Const_Composite {
                components = second_vals,
            }
        } else {
            field0 = fract_vals[0]
            field1 = second_vals[0]
        }
        fields := make([]Ir_Const_Value, 2)
        fields[0] = field0
        fields[1] = field1
        return Lower_Value {
                ty = Lower_VType{ty = result_ty, abstract = result_abstract},
                is_const = true,
                const_val = Ir_Const_Composite{components = fields},
            }, true
    }
    // Emit the runtime call.
    arg_expr, eok := lower_ensure_expr(l, &arg, arg_exprs[0].span)
    if !eok {
        return {}, false
    }
    handles := make([]Ir_Expr_Handle, 1)
    handles[0] = arg_expr
    return lower_make_math_value(l, is_frexp ? .Frexp : .Modf, handles, result_ty, span), true
}

/*
Lowers `textureGather` and `textureGatherCompare`.

`textureGather` has two source forms: with a leading component selector for
sampled textures, and without one for depth textures. Both return a
`vec4<f32>` (or a vector of the sampled type for integer textures).

Inputs:

- `l`: Lowering state.
- `name`: Either `textureGather` or `textureGatherCompare`.
- `arg_exprs`: Argument expressions in source order.
- `span`: Source span of the call.

Returns:

- A four-component vector value and `true`, or a zero value and `false` after
  reporting.
*/
@(private = "file")
lower_builtin_texture_gather :: proc(
    l: ^Lower_Context,
    name: string,
    arg_exprs: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if !lower_require_runtime_builtin(l, name, span) {
        return {}, false
    }
    // Compare gather takes texture, sampler, coordinates and a depth reference.
    is_compare := name == "textureGatherCompare"
    component: u32 = 0
    image_val: Lower_Value
    image_evaluated := false
    image_arg_index := 0
    sampler_arg_index := 0
    coords_arg_index := 0
    tail_index := 0
    is_depth_gather := false

    // Compare gather needs at least four arguments.
    if is_compare {
        if len(arg_exprs) < 4 {
            lower_report(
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
        // A non-compare gather starts with a selector or the texture itself.
        if len(arg_exprs) < 1 {
            lower_report(
                l,
                span,
                "invalid-call",
                "'textureGather' expects at least three arguments",
            )
            return {}, false
        }
        // Otherwise the first argument is a component or the texture.
        first_val, first_ok := lower_eval_expr(l, arg_exprs[0])
        if !first_ok {
            return {}, false
        }
        // Depth textures gather without a component selector.
        if lower_type_is_image(l, first_val.ty.ty) {
            // Depth-texture form: textureGather(t, s, coords, [offset]).
            if len(arg_exprs) < 3 {
                lower_report(
                    l,
                    span,
                    "invalid-call",
                    "'textureGather' expects at least three arguments",
                )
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
                lower_report(
                    l,
                    span,
                    "invalid-call",
                    "'textureGather' expects at least four arguments",
                )
                return {}, false
            }
            if !first_val.is_const {
                lower_report(
                    l,
                    arg_exprs[0].span,
                    "not-constant",
                    "textureGather component must be a constant integer",
                )
                return {}, false
            }
            // The component selector must be constant and in [0, 3].
            comp_value, uok := lower_const_abstract_to_u32(l, &first_val)
            if !uok || comp_value > 3 {
                lower_report(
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

    // Evaluate the texture argument if it was not already read.
    if !image_evaluated {
        iv, iok := lower_eval_expr(l, arg_exprs[image_arg_index])
        if !iok {
            return {}, false
        }
        image_val = iv
    }
    image, _, imgok := lower_image_from_value(
        l,
        image_val,
        arg_exprs[image_arg_index].span,
        "texture argument",
    )
    if !imgok {
        return {}, false
    }
    // The texture class must match the gather form.
    if is_compare {
        if image.class != .Depth {
            lower_report(
                l,
                arg_exprs[image_arg_index].span,
                "invalid-argument",
                "'textureGatherCompare' requires a depth texture",
            )
            return {}, false
        }
    } else if is_depth_gather {
        if image.class != .Depth {
            lower_report(
                l,
                arg_exprs[image_arg_index].span,
                "invalid-argument",
                "depth texture form of 'textureGather' requires a depth texture",
            )
            return {}, false
        }
    } else if image.class != .Sampled {
        lower_report(
            l,
            arg_exprs[image_arg_index].span,
            "invalid-argument",
            "'textureGather' requires a sampled texture",
        )
        return {}, false
    }
    // Only 2D, 2D array and cube textures can be gathered.
    #partial switch image.dimension {
    case .D2, .D2_Array, .Cube, .Cube_Array:
    case:
        lower_report(
            l,
            arg_exprs[image_arg_index].span,
            "invalid-argument",
            "'%s' does not support this texture dimension",
            name,
        )
        return {}, false
    }

    // The sampler must match the gather form: comparison only for the compare one.
    sampler_val, sok := lower_eval_expr(l, arg_exprs[sampler_arg_index])
    if !sok {
        return {}, false
    }
    if !lower_sampler_from_value(l, sampler_val, arg_exprs[sampler_arg_index].span, is_compare) {
        return {}, false
    }

    // Coordinates are floats sized by the texture dimension.
    coord_target, coord_target_ok := lower_sample_coord_type(l, image.dimension)
    if !coord_target_ok {
        return {}, false
    }
    coords_in, cok := lower_eval_expr_hint(l, arg_exprs[coords_arg_index], coord_target)
    if !cok {
        return {}, false
    }
    coords, conv_ok := lower_coerce_value(
        l,
        coords_in,
        coord_target,
        arg_exprs[coords_arg_index].span,
    )
    if !conv_ok {
        return {}, false
    }

    // Materialize the image, sampler and coordinate operands.
    image_expr, ieok := lower_ensure_expr(l, &image_val, arg_exprs[image_arg_index].span)
    if !ieok {
        return {}, false
    }
    sampler_expr, seok := lower_ensure_expr(l, &sampler_val, arg_exprs[sampler_arg_index].span)
    if !seok {
        return {}, false
    }
    coord_expr, ceok := lower_ensure_expr(l, &coords, arg_exprs[coords_arg_index].span)
    if !ceok {
        return {}, false
    }

    arg_index := tail_index
    array_index: Maybe(Ir_Expr_Handle)
    // Array textures take an integer layer index.
    if lower_image_is_array(image) {
        if arg_index >= len(arg_exprs) {
            lower_report(l, span, "invalid-call", "'%s' requires an array index argument", name)
            return {}, false
        }
        ai_in, aiok := lower_eval_expr(l, arg_exprs[arg_index])
        if !aiok {
            return {}, false
        }
        ai_val, ai_conv := lower_coerce_int_scalar(l, ai_in, arg_exprs[arg_index].span)
        if !ai_conv {
            return {}, false
        }
        ai_expr, ai_eok := lower_ensure_expr(l, &ai_val, arg_exprs[arg_index].span)
        if !ai_eok {
            return {}, false
        }
        array_index = ai_expr
        arg_index += 1
    }

    // Compare gather also takes a depth reference.
    depth_ref: Maybe(Ir_Expr_Handle)
    if is_compare {
        if arg_index >= len(arg_exprs) {
            lower_report(
                l,
                span,
                "invalid-call",
                "'textureGatherCompare' requires a depth reference argument",
            )
            return {}, false
        }
        ref_in, rok := lower_eval_expr_hint(l, arg_exprs[arg_index], lower_type_scalar(l, .F32))
        if !rok {
            return {}, false
        }
        ref_val, ref_conv := lower_coerce_float_scalar(l, ref_in, arg_exprs[arg_index].span)
        if !ref_conv {
            return {}, false
        }
        ref_expr, r_ok := lower_ensure_expr(l, &ref_val, arg_exprs[arg_index].span)
        if !r_ok {
            return {}, false
        }
        depth_ref = ref_expr
        arg_index += 1
    }

    // An optional constant offset closes the argument list.
    offset: Maybe(Ir_Expr_Handle)
    if arg_index < len(arg_exprs) {
        #partial switch image.dimension {
        case .Cube, .Cube_Array:
            lower_report(
                l,
                arg_exprs[arg_index].span,
                "invalid-argument",
                "'%s' does not accept an offset for cube textures",
                name,
            )
            return {}, false
        }
        off_in, off_ok := lower_eval_expr(l, arg_exprs[arg_index])
        if !off_ok {
            return {}, false
        }
        off_target := lower_type_vector(l, 2, .I32)
        off_val := off_in
        if off_val.ty.abstract != .None {
            converted, conv_ok2 := lower_coerce_value(
                l,
                off_val,
                off_target,
                arg_exprs[arg_index].span,
            )
            if !conv_ok2 {
                return {}, false
            }
            off_val = converted
        }
        if off_val.ty.ty != off_target {
            lower_report(l, arg_exprs[arg_index].span, "type-mismatch", "offset must be vec2<i32>")
            return {}, false
        }
        off_expr, off_eok := lower_ensure_expr(l, &off_val, arg_exprs[arg_index].span)
        if !off_eok {
            return {}, false
        }
        offset = off_expr
        arg_index += 1
    }
    // Any leftover argument is an error.
    if arg_index != len(arg_exprs) {
        lower_report(l, span, "invalid-call", "too many arguments to '%s'", name)
        return {}, false
    }

    // Gather always yields a four-component vector.
    result_scalar: Ir_Scalar_Kind = (is_compare || is_depth_gather) ? .F32 : image.scalar
    result_ty := lower_type_vector(l, 4, result_scalar)
    expr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Image_Gather {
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
    return lower_value_runtime(result_ty, expr), true
}
