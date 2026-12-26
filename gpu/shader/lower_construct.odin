package shader
import "core:strings"

/*
Type constructor lowering for the WGSL front end.

Every `T(...)` in the source lands here: scalar conversions and the vector,
matrix, array and struct constructors, plus the predeclared `RayDesc` and
`RayIntersection` structs. Each constructor kind has an explicit form (a typed
`vec2<f32>(...)`) and, where WGSL allows it, an inferred form (`vec2(...)`) whose
element type comes from the arguments or from a contextual type hint.

A constructor whose arguments are all constant folds into an `Ir_Const_*`
payload; otherwise the value is built from `Ir_Expr_Compose`, `Ir_Expr_Splat` or
`Ir_Expr_As` expressions, so the backend never has to re-derive the shape of a
constructor.
*/

/*
Resolves a type identifier with its template arguments to a type handle.

A synthetic identifier expression is built so the template arguments resolve
exactly as they would in a type position, which keeps declared types and
constructor targets in agreement.
*/
lower_resolve_type_ident :: proc(
    l: ^Lower_Context,
    ident: Wgsl_Ident_Template,
    span: Diag_Span,
) -> Ir_Type_Handle {
    // The identifier is re-wrapped as an expression so the type resolver sees
    // the same shape it handles for a written type.
    temp := Wgsl_Expr {
        span = span,
        kind = Wgsl_Expr_Ident{ident = ident},
    }
    return lower_resolve_type_expr(l, &temp)
}

/*
Returns true if `callee` names a type constructor (scalar conversion, vector,
matrix, array or struct construction).
*/
lower_is_constructor_callee :: proc(l: ^Lower_Context, callee: Wgsl_Ident_Template) -> bool {
    // User types shadow the predeclared names, so they are checked first.
    name := callee.name
    if sym, found := l.symbols[name]; found {
        return sym.kind == .Struct || sym.kind == .Alias
    }
    if _, scalar := lower_scalar_kind_from_name(name); scalar {
        return true
    }
    switch name {
    case "vec2", "vec3", "vec4", "array", "RayDesc", "RayIntersection":
        return true
    }
    // Predeclared aliases are recognised by spelling: `vecNf` and, further down,
    // `matCxRf`. Anything else falls through to the builtin table.
    if len(name) == 5 && strings.has_prefix(name, "vec") && name[3] >= '2' && name[3] <= '4' {
        switch name[4] {
        case 'f', 'i', 'u', 'h':
            return true
        }
    }
    if (len(name) == 6 || len(name) == 7) &&
       strings.has_prefix(name, "mat") &&
       name[4] == 'x' &&
       name[3] >= '2' &&
       name[3] <= '4' &&
       name[5] >= '2' &&
       name[5] <= '4' {
        if len(name) == 6 || name[6] == 'f' || name[6] == 'h' {
            return true
        }
    }
    return false
}

/*
Lowers a constructor call into the value it builds.

Inputs:

- `callee`: Constructor name with its template arguments.
- `args`: Argument expressions in source order.
- `span`: Span used for diagnostics.

Returns the constructed value and whether construction succeeded.

Note: the call is only routed here when `lower_is_constructor_callee`
accepted the name, so the dispatch below can rely on the spelling.
*/
lower_constructor :: proc(
    l: ^Lower_Context,
    callee: Wgsl_Ident_Template,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The callee's spelling picks the constructor family; template arguments are
    // only valid on the generic spellings.
    name := callee.name

    // Scalar conversion constructor.
    if kind, is_scalar := lower_scalar_kind_from_name(name); is_scalar {
        target := lower_type_scalar(l, kind)
        if len(callee.template_args) > 0 {
            lower_report(
                l,
                span,
                "invalid-constructor",
                "scalar type '%s' does not take template arguments",
                name,
            )
            return {}, false
        }
        return lower_construct_scalar(l, target, kind, args, span)
    }

    // Vector constructors with explicit scalar template argument.
    if name == "vec2" || name == "vec3" || name == "vec4" {
        size: u8 = name == "vec2" ? 2 : name == "vec3" ? 3 : 4
        if len(callee.template_args) > 0 {
            target := lower_resolve_type_ident(l, callee, span)
            if target == INVALID_TYPE {
                return {}, false
            }
            return lower_construct_vector_explicit(l, target, size, args, span)
        }
        return lower_construct_vector_inferred(l, size, args, span)
    }
    // Predeclared vector aliases: vec2f, vec3i, vec4u, vec2h, ...
    if len(name) == 5 && strings.has_prefix(name, "vec") && name[3] >= '2' && name[3] <= '4' {
        if len(callee.template_args) > 0 {
            lower_report(
                l,
                span,
                "invalid-constructor",
                "type '%s' does not take template arguments",
                name,
            )
            return {}, false
        }
        target := lower_resolve_type_ident(l, callee, span)
        if target == INVALID_TYPE {
            return {}, false
        }
        return lower_construct_vector_explicit(l, target, u8(name[3] - '0'), args, span)
    }

    // Matrix constructors. The `mat` prefix is re-checked here even though the
    // callee test already required it, so the branch cannot misfire on a name
    // shaped like `foo2x3`.
    if (len(name) == 6 || len(name) == 7) &&
       strings.has_prefix(name, "mat") &&
       name[4] == 'x' &&
       name[3] >= '2' &&
       name[3] <= '4' &&
       name[5] >= '2' &&
       name[5] <= '4' {
        cols := u8(name[3] - '0')
        rows := u8(name[5] - '0')
        if len(name) == 7 {
            if len(callee.template_args) > 0 {
                lower_report(
                    l,
                    span,
                    "invalid-constructor",
                    "type '%s' does not take template arguments",
                    name,
                )
                return {}, false
            }
            target := lower_resolve_type_ident(l, callee, span)
            if target == INVALID_TYPE {
                return {}, false
            }
            return lower_construct_matrix_explicit(l, target, cols, rows, args, span)
        }
        if len(callee.template_args) > 0 {
            target := lower_resolve_type_ident(l, callee, span)
            if target == INVALID_TYPE {
                return {}, false
            }
            return lower_construct_matrix_explicit(l, target, cols, rows, args, span)
        }
        return lower_construct_matrix_inferred(l, cols, rows, args, span)
    }

    // Arrays.
    if name == "array" {
        if len(callee.template_args) > 0 {
            target := lower_resolve_type_ident(l, callee, span)
            if target == INVALID_TYPE {
                return {}, false
            }
            return lower_construct_array_explicit(l, target, args, span)
        }
        return lower_construct_array_inferred(l, args, span)
    }

    // Struct and alias constructors.
    if sym, found := l.symbols[name]; found {
        if sym.kind != .Struct && sym.kind != .Alias {
            lower_report(l, span, "invalid-constructor", "'%s' is not a type", name)
            return {}, false
        }
        if len(callee.template_args) > 0 {
            lower_report(
                l,
                span,
                "invalid-constructor",
                "type '%s' does not take template arguments",
                name,
            )
            return {}, false
        }
        target := lower_resolve_symbol_type(l, sym)
        if target == INVALID_TYPE {
            return {}, false
        }
        target_type := ir_type_get(l.module, target)
        _, is_struct := target_type.inner.(Ir_Struct_Type)
        if is_struct {
            return lower_construct_struct(l, target, args, span)
        }
        // Alias to scalar/vector/matrix/array: dispatch on the resolved type.
        return lower_construct_explicit_target(l, target, args, span)
    }

    // Predeclared ray tracing structs (when not shadowed by a user type).
    if name == "RayDesc" || name == "RayIntersection" {
        if len(callee.template_args) > 0 {
            lower_report(
                l,
                span,
                "invalid-constructor",
                "type '%s' does not take template arguments",
                name,
            )
            return {}, false
        }
        target := lower_resolve_type_ident(l, callee, span)
        if target == INVALID_TYPE {
            return {}, false
        }
        return lower_construct_struct(l, target, args, span)
    }

    lower_report(l, span, "unknown-function", "unknown constructor '%s'", name)
    return {}, false
}

/*
Dispatches a constructor on the shape of an already resolved target type.

Used for type aliases and explicit targets, where the written type is known
and only the arguments have to be fitted to it.
*/
lower_construct_explicit_target :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The alias has already resolved to a shape, so only that shape decides which
    // constructor runs.
    target_type := ir_type_get(l.module, target)
    #partial switch inner in target_type.inner {
    case Ir_Scalar_Type:
        return lower_construct_scalar(l, target, inner.kind, args, span)
    case Ir_Vector_Type:
        return lower_construct_vector_explicit(l, target, inner.size, args, span)
    case Ir_Matrix_Type:
        return lower_construct_matrix_explicit(l, target, inner.columns, inner.rows, args, span)
    case Ir_Array_Type:
        return lower_construct_array_explicit(l, target, args, span)
    case Ir_Struct_Type:
        return lower_construct_struct(l, target, args, span)
    }
    lower_report(
        l,
        span,
        "invalid-constructor",
        "type %s is not constructible",
        ir_type_name(l.module, target),
    )
    return {}, false
}

/*
Converts an abstract scalar value directly to a concrete scalar kind,
allowing explicit conversion constructors (for example `u32(2891336453)`).
*/
lower_convert_abstract_to_scalar_kind :: proc(
    l: ^Lower_Context,
    val: Lower_Value,
    target_kind: Ir_Scalar_Kind,
    span: Diag_Span,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Only constants can be abstract, so anything else is an internal error rather
    // than a user-facing diagnostic.
    if !val.is_const {
        lower_report(l, span, "internal-error", "internal error: non-constant abstract value")
        return nil, false
    }
    // `bool` has no numeric kind, so it is converted on its own.
    if target_kind == .Bool {
        scalar, is_scalar := val.const_val.(Ir_Const_Scalar)
        if !is_scalar {
            lower_report(l, span, "internal-error", "internal error: expected an abstract scalar")
            return nil, false
        }
        switch val.ty.abstract {
        case .Int:
            v, ok := scalar.value.(i64)
            if !ok {
                return nil, false
            }
            return v != 0, true
        case .Float:
            v, ok := scalar.value.(f64)
            if !ok {
                return nil, false
            }
            return v != 0.0, true
        case .None:
        }
        return nil, false
    }
    scalar, is_scalar := val.const_val.(Ir_Const_Scalar)
    if !is_scalar {
        lower_report(l, span, "internal-error", "internal error: expected an abstract scalar")
        return nil, false
    }
    switch val.ty.abstract {
    case .Int:
        return lower_convert_abstract_leaf(l, scalar.value, .Int, target_kind, span)
    case .Float:
        if ir_scalar_kind_is_float(target_kind) {
            return lower_convert_abstract_leaf(l, scalar.value, .Float, target_kind, span)
        }
        value, is_f64 := scalar.value.(f64)
        if !is_f64 {
            return nil, false
        }
        #partial switch target_kind {
        case .I32, .U32, .I64, .U64:
            // Explicit float to integer conversion saturates, matching the concrete
            // conversion path.
            return lower_float_to_int_saturating(value, .F64, target_kind), true
        }
    case .None:
    }
    return nil, false
}

/*
Reports whether `h` can be built by a constructor.

Scalars, vectors and matrices always can; an array needs a fixed size and a
struct needs every member to be constructible in turn.
*/
lower_type_constructible :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // Aggregates inherit the rule from their leaves, which is what rejects a
    // runtime-sized array or a struct that contains one.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type, Ir_Vector_Type, Ir_Matrix_Type:
        return true
    case Ir_Array_Type:
        if _, fixed := inner.size.(Ir_Array_Const); !fixed {
            return false
        }
        return lower_type_constructible(l, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if !lower_type_constructible(l, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Builds the zero value of `target` as a constant.

Note: the payload stays symbolic (`Ir_Const_Zero`) and is expanded when it is
emitted, so a zero value never has to spell out its leaves.
*/
@(private = "file")
lower_zero_value_for :: proc(target: Ir_Type_Handle) -> Lower_Value {
    // `is_const` is set because an empty constructor is always a constant.
    return Lower_Value {
        ty = Lower_VType{ty = target},
        is_const = true,
        const_val = Ir_Const_Zero{},
    }
}

/*
Lowers a scalar constructor: the zero value when called with no arguments,
otherwise an explicit conversion of one scalar argument.

Inputs:

- `target`: Scalar type being constructed.
- `kind`: Scalar kind of `target`.
- `args`: Argument expressions.
- `span`: Span used for diagnostics.

Returns the converted value and whether conversion succeeded.
*/
lower_construct_scalar :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    kind: Ir_Scalar_Kind,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // `T()` is the zero value, which needs no argument at all.
    if len(args) == 0 {
        return lower_zero_value_for(target), true
    }
    if len(args) != 1 {
        lower_report(l, span, "invalid-constructor", "scalar conversion expects one argument")
        return {}, false
    }
    arg, ok := lower_eval_expr(l, args[0])
    if !ok {
        return {}, false
    }
    if lower_value_is_void(arg) {
        lower_report(l, args[0].span, "invalid-constructor", "cannot convert a void expression")
        return {}, false
    }
    // An abstract operand converts by value, so the result stays constant.
    if arg.ty.abstract != .None {
        if !lower_type_is_scalar(l, arg.ty.ty) {
            lower_report(
                l,
                args[0].span,
                "invalid-constructor",
                "cannot convert value of type %s to %s",
                ir_type_name(l.module, arg.ty.ty),
                ir_scalar_kind_name(kind),
            )
            return {}, false
        }
        converted, cok := lower_convert_abstract_to_scalar_kind(l, arg, kind, span)
        if !cok {
            return {}, false
        }
        return lower_value_const(target, Ir_Const_Scalar{converted}), true
    }
    if !lower_type_is_scalar(l, arg.ty.ty) {
        lower_report(
            l,
            args[0].span,
            "invalid-constructor",
            "cannot convert value of type %s to %s",
            ir_type_name(l.module, arg.ty.ty),
            ir_scalar_kind_name(kind),
        )
        return {}, false
    }
    from_kind, from_ok := lower_type_scalar_kind(l, arg.ty.ty)
    if !from_ok {
        return {}, false
    }
    // Same kind: the value is already right, only its type handle changes.
    if from_kind == kind {
        arg.ty = Lower_VType {
            ty = target,
        }
        return arg, true
    }
    if arg.is_const {
        scalar, is_scalar := arg.const_val.(Ir_Const_Scalar)
        if !is_scalar {
            return {}, false
        }
        converted, cok := lower_explicit_scalar_convert(l, scalar.value, from_kind, kind, span)
        if !cok {
            return {}, false
        }
        return lower_value_const(target, Ir_Const_Scalar{converted}), true
    }
    // A runtime argument of another kind becomes an explicit conversion in the
    // IR, which is what the backend lowers as `T(x)`.
    arg_expr, expr_ok := lower_ensure_expr(l, &arg, args[0].span)
    if !expr_ok {
        return {}, false
    }
    converted_expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_As{expr = arg_expr},
            ty = target,
            span = span,
        })
    return lower_value_runtime(target, converted_expr), true
}

/*
One component of a composite constructor argument, kept together with the type
it arrived with.

Note: the constructor paths below collect plain `Lower_Value` components
instead, so nothing references this type today.
*/
@(private = "file")
Lower_Component :: struct {
    // scalar-typed value
    value: Lower_Value,
}

/*
Returns the element kind and lane count of a vector type handle.

`ok` is false for every other type, which keeps callers from pre-checking
the handle.
*/
@(private = "file")
lower_vector_element_type :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    size: u8,
    ok: bool,
) {
    // The variant test is the whole check; a non-vector handle fails here.
    t := ir_type_get(l.module, target)
    vec, is_vec := t.inner.(Ir_Vector_Type)
    if !is_vec {
        return .Bool, 0, false
    }
    return vec.scalar, vec.size, true
}

/*
Returns the lane count of a zero-argument vector constructor call such as
`vec2()`.

Such a call cannot be typed on its own, so callers use this to decide when a
contextual type hint is needed. `ok` is false for every other expression.
*/
@(private = "file")
lower_zero_arg_vec_call_size :: proc(expr: ^Wgsl_Expr) -> (size: u8, ok: bool) {
    // Only a bare `vecN()` with no template arguments and no arguments qualifies.
    call, is_call := expr.kind.(Wgsl_Expr_Call)
    if !is_call {
        return 0, false
    }
    if len(call.callee.template_args) != 0 || len(call.args) != 0 {
        return 0, false
    }
    switch call.callee.name {
    case "vec2":
        return 2, true
    case "vec3":
        return 3, true
    case "vec4":
        return 4, true
    }
    return 0, false
}

/*
Evaluates a call expression with a contextual type hint. Used for constructors
that cannot be typed on their own, most notably zero-value constructors such
as `vec2()` in `let v: vec2<f32> = vec2();`.
*/
lower_call_hinted :: proc(
    l: ^Lower_Context,
    call: Wgsl_Expr_Call,
    hint: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    callee := call.callee
    name := callee.name
    if len(callee.template_args) == 0 && hint != INVALID_TYPE {
        if name == "vec2" || name == "vec3" || name == "vec4" {
            if hint_inner, is_vec := ir_type_get(l.module, hint).inner.(Ir_Vector_Type); is_vec {
                size: u8 = name == "vec2" ? 2 : name == "vec3" ? 3 : 4
                if hint_inner.size == size && hint_inner.scalar != .Bool {
                    if len(call.args) == 0 {
                        return lower_zero_value_for(hint), true
                    }
                    // Non-empty untyped vector constructors infer their
                    // component type from the arguments. Contextual typing is
                    // only needed for nested zero-value constructors. Forcing
                    // the hint here would allow explicit numeric conversions
                    // (e.g. vec2(0.0, 0) to vec2<u32>) that WGSL rejects.
                    needs_hint := false
                    for arg in call.args {
                        if _, zok := lower_zero_arg_vec_call_size(arg); zok {
                            needs_hint = true
                            break
                        }
                    }
                    if needs_hint {
                        return lower_construct_vector_explicit(l, hint, size, call.args, span)
                    }
                }
            }
        } else if len(name) == 6 &&
           strings.has_prefix(name, "mat") &&
           name[4] == 'x' &&
           name[3] >= '2' &&
           name[3] <= '4' &&
           name[5] >= '2' &&
           name[5] <= '4' {
            if hint_inner, is_mat := ir_type_get(l.module, hint).inner.(Ir_Matrix_Type); is_mat {
                cols := u8(name[3] - '0')
                rows := u8(name[5] - '0')
                if hint_inner.columns == cols &&
                   hint_inner.rows == rows &&
                   ir_scalar_kind_is_float(hint_inner.scalar) {
                    if len(call.args) == 0 {
                        return lower_zero_value_for(hint), true
                    }
                    return lower_construct_matrix_explicit(l, hint, cols, rows, call.args, span)
                }
            }
        } else if name == "array" {
            if _, is_arr := ir_type_get(l.module, hint).inner.(Ir_Array_Type); is_arr {
                if len(call.args) == 0 {
                    return lower_zero_value_for(hint), true
                }
                return lower_construct_array_explicit(l, hint, call.args, span)
            }
        }
    }
    return lower_call(l, call, span)
}

/*
Collects the scalar components of a vector constructor call.

Inputs:

- `args`: Argument expressions.
- `size`: Lane count the constructor has to fill.
- `hint_vec_ty`: Vector type the call is being built as, or `INVALID_TYPE`
  when nothing is known yet.
- `span`: Span used for diagnostics.

Returns the components in order, whether the call is a single-scalar splat,
and whether collection succeeded.

Note: the hint only reaches the arguments as a contextual type, which is what
lets a nested zero-value constructor such as `vec4(vec2(), 0.0)` be typed;
explicit numeric conversions are never introduced by the hint.
*/
@(private = "file")
lower_collect_vector_components :: proc(
    l: ^Lower_Context,
    args: []^Wgsl_Expr,
    size: u8,
    hint_vec_ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    components: []Lower_Value,
    splat: bool,
    ok: bool,
) {
    out: [dynamic]Lower_Value
    out.allocator = l.module.allocator

    if len(args) == 0 {
        lower_report(l, span, "invalid-constructor", "vector constructor requires arguments")
        return nil, false, false
    }

    hint_scalar: Ir_Scalar_Kind
    have_hint := false
    if hint_vec_ty != INVALID_TYPE {
        if vec, is_vec := ir_type_get(l.module, hint_vec_ty).inner.(Ir_Vector_Type);
           is_vec && vec.size == size && vec.scalar != .Bool {
            hint_scalar = vec.scalar
            have_hint = true
        }
    }
    zero_vec_args := 0
    for arg_expr in args {
        if _, zok := lower_zero_arg_vec_call_size(arg_expr); zok {
            zero_vec_args += 1
        }
    }
    all_zero_vec := zero_vec_args == len(args)

    for arg_expr in args {
        arg_hint: Ir_Type_Handle = INVALID_TYPE
        if have_hint {
            if all_zero_vec && int(size) % len(args) == 0 {
                arg_hint = lower_type_vector(l, u8(int(size) / len(args)), hint_scalar)
            } else if zero_vec_args == 1 {
                if _, is_zero_vec := lower_zero_arg_vec_call_size(arg_expr); is_zero_vec {
                    remaining := int(size) - (len(args) - 1)
                    if remaining >= 2 && remaining <= 4 {
                        arg_hint = lower_type_vector(l, u8(remaining), hint_scalar)
                    }
                } else {
                    arg_hint = lower_type_scalar(l, hint_scalar)
                }
            } else {
                arg_hint = lower_type_scalar(l, hint_scalar)
            }
        }
        val, vok := lower_eval_expr_hint(l, arg_expr, arg_hint)
        if !vok {
            return nil, false, false
        }
        if lower_value_is_void(val) {
            lower_report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return nil, false, false
        }
        if val.ty.abstract == .None {
            val_type := ir_type_get(l.module, val.ty.ty)
            #partial switch inner in val_type.inner {
            case Ir_Scalar_Type:
                append(&out, val)
            case Ir_Vector_Type:
                if val.is_const {
                    leaves, leaves_ok := lower_const_leaves(l, val.ty.ty, val.const_val)
                    if !leaves_ok || len(leaves) != int(inner.size) {
                        lower_report(
                            l,
                            arg_expr.span,
                            "internal-error",
                            "internal error: invalid vector constant",
                        )
                        return nil, false, false
                    }
                    for leaf, i in leaves {
                        scalar_ty := lower_type_scalar(l, inner.scalar)
                        append(&out, lower_value_const(scalar_ty, Ir_Const_Scalar{leaf}))
                        _ = i
                    }
                } else {
                    base_expr, eok := lower_ensure_expr(l, &val, arg_expr.span)
                    if !eok {
                        return nil, false, false
                    }
                    scalar_ty := lower_type_scalar(l, inner.scalar)
                    for i in 0 ..< int(inner.size) {
                        comps: [4]u8
                        comps[0] = u8(i)
                        lane := ir_add_expression(l.module, Ir_Expression {
                            kind = Ir_Expr_Swizzle{base = base_expr, components = comps, size = 1},
                            ty = scalar_ty,
                            span = arg_expr.span,
                        })
                        append(&out, lower_value_runtime(scalar_ty, lane))
                    }
                }
            case:
                lower_report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "type %s cannot be used in a vector constructor",
                    ir_type_name(l.module, val.ty.ty),
                )
                return nil, false, false
            }
        } else {
            // Abstract scalar or abstract vector.
            if !val.is_const {
                lower_report(
                    l,
                    arg_expr.span,
                    "internal-error",
                    "internal error: abstract non-constant value",
                )
                return nil, false, false
            }
            default_shape := ir_type_get(l.module, val.ty.ty)
            #partial switch inner in default_shape.inner {
            case Ir_Scalar_Type:
                append(&out, val)
            case Ir_Vector_Type:
                leaves, leaves_ok := lower_const_leaves(l, val.ty.ty, val.const_val)
                if !leaves_ok || len(leaves) != int(inner.size) {
                    lower_report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid abstract vector",
                    )
                    return nil, false, false
                }
                scalar_shape := lower_type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&out, Lower_Value {
                        ty = Lower_VType{ty = scalar_shape, abstract = val.ty.abstract},
                        is_const = true,
                        const_val = Ir_Const_Scalar{leaf},
                    })
                }
            case:
                lower_report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "invalid abstract value in vector constructor",
                )
                return nil, false, false
            }
        }
    }

    // A single scalar argument is a splat.
    if len(args) == 1 && len(out) == 1 {
        scalar := out[0]
        resize(&out, 0)
        for _ in 0 ..< int(size) {
            append(&out, scalar)
        }
        return out[:], true, true
    }
    if len(out) != int(size) {
        lower_report(
            l,
            span,
            "invalid-constructor",
            "vector constructor expects %d components, found %d",
            size,
            len(out),
        )
        return nil, false, false
    }
    return out[:], false, true
}

/*
Converts one vector or matrix component to `target_kind`.

An abstract component converts by value, a component already of the target
kind is only re-tagged, and anything else becomes an `Ir_Expr_As` conversion.
Fails after a diagnostic when the component is not a scalar at all.
*/
@(private = "file")
lower_convert_component :: proc(
    l: ^Lower_Context,
    component: Lower_Value,
    target_kind: Ir_Scalar_Kind,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The local copy keeps the caller's value untouched when a conversion is
    // applied to it.
    comp := component
    if comp.ty.abstract != .None {
        if !lower_type_is_scalar(l, comp.ty.ty) {
            lower_report(l, span, "invalid-constructor", "invalid component type in constructor")
            return {}, false
        }
        converted, cok := lower_convert_abstract_to_scalar_kind(l, comp, target_kind, span)
        if !cok {
            return {}, false
        }
        target_scalar := lower_type_scalar(l, target_kind)
        return lower_value_const(target_scalar, Ir_Const_Scalar{converted}), true
    }
    if comp.ty.ty == INVALID_TYPE {
        return {}, false
    }
    from_kind, from_ok := lower_type_scalar_kind(l, comp.ty.ty)
    if !from_ok {
        lower_report(l, span, "invalid-constructor", "expected a scalar component")
        return {}, false
    }
    // The kind already matches, so only the type handle has to follow it.
    if from_kind == target_kind {
        comp.ty = Lower_VType {
            ty = lower_type_scalar(l, target_kind),
        }
        return comp, true
    }
    target_scalar := lower_type_scalar(l, target_kind)
    if comp.is_const {
        scalar, is_scalar := comp.const_val.(Ir_Const_Scalar)
        if !is_scalar {
            return {}, false
        }
        converted, cok := lower_explicit_scalar_convert(
            l,
            scalar.value,
            from_kind,
            target_kind,
            span,
        )
        if !cok {
            return {}, false
        }
        return lower_value_const(target_scalar, Ir_Const_Scalar{converted}), true
    }
    // A runtime component of another kind is converted by an `Ir_Expr_As`.
    comp_expr, expr_ok := lower_ensure_expr(l, &comp, span)
    if !expr_ok {
        return {}, false
    }
    converted_expr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_As{expr = comp_expr},
        ty = target_scalar,
        span = span,
    })
    return lower_value_runtime(target_scalar, converted_expr), true
}

/*
Builds a vector or matrix value from already typed scalar components.

Inputs:

- `target`: Composite type being built.
- `components`: One scalar-typed value per lane.
- `splat_from`: When set, the runtime value is a splat of this source rather
  than a component list.
- `span`: Span used for the emitted expressions and diagnostics.

Returns the composite value and whether building succeeded.

Note: when every component is constant the result folds into an
`Ir_Const_Composite`, so a constant constructor never emits expressions.
*/
@(private = "file")
lower_build_composite_value :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    components: []Lower_Value,
    splat_from: Maybe(Lower_Value),
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Constant folding is all-or-nothing: one runtime component makes the whole
    // composite an expression.
    all_const := true
    for comp in components {
        if !comp.is_const {
            all_const = false
            break
        }
    }
    if all_const {
        consts := make([]Ir_Const_Value, len(components))
        for comp, i in components {
            expanded := lower_const_expand_zero(l, comp.ty.ty, comp.const_val)
            scalar, is_scalar := expanded.(Ir_Const_Scalar)
            if !is_scalar {
                lower_report(
                    l,
                    span,
                    "internal-error",
                    "internal error: composite component is not a scalar",
                )
                return {}, false
            }
            consts[i] = Ir_Const_Scalar{scalar.value}
        }
        return lower_value_const(target, Ir_Const_Composite{components = consts}), true
    }

    // A splat carries one source value, so the composite is an `Ir_Expr_Splat`
    // instead of a component list.
    if source, has_splat := splat_from.?; has_splat {
        source_val := source
        source_expr, sok := lower_ensure_expr(l, &source_val, span)
        if !sok {
            return {}, false
        }
        splat := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Splat{value = source_expr},
                ty = target,
                span = span,
            })
        return lower_value_runtime(target, splat), true
    }

    // Otherwise every component becomes its own expression inside a compose node.
    exprs := make([]Ir_Expr_Handle, len(components))
    for comp, i in components {
        comp_val := comp
        expr_ok: bool
        exprs[i], expr_ok = lower_ensure_expr(l, &comp_val, span)
        if !expr_ok {
            return {}, false
        }
    }
    compose := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Compose{components = exprs},
            ty = target,
            span = span,
        })
    return lower_value_runtime(target, compose), true
}

/*
Builds the constant value of a vector splat (`vec4(x)`) from the single
component that was converted to the element type. A zero-value scalar such
as `f32()` arrives as Const_Zero, so it is expanded into a scalar leaf
before the element is read.
*/
@(private = "file")
lower_vector_splat_const :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    component: Lower_Value,
    size: u8,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // A zero-value component arrives symbolic, so it is expanded before its leaf
    // is read.
    expanded := lower_const_expand_zero(l, component.ty.ty, component.const_val)
    scalar, is_scalar := expanded.(Ir_Const_Scalar)
    if !is_scalar {
        lower_report(
            l,
            span,
            "internal-error",
            "internal error: vector splat component is not a scalar",
        )
        return {}, false
    }
    // Every lane holds the same leaf, so the splat is one leaf repeated.
    comps := make([]Ir_Const_Value, int(size))
    for i in 0 ..< int(size) {
        comps[i] = Ir_Const_Scalar{scalar.value}
    }
    return lower_value_const(target, Ir_Const_Composite{components = comps}), true
}

/*
Converts every component to `element_kind` and builds the composite value.

This is the shared tail of the explicit and inferred vector and matrix
constructors: once the element kind is known, only the conversion of each
component is left.
*/
@(private = "file")
lower_vector_components_common :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    element_kind: Ir_Scalar_Kind,
    raw_components: []Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Components are converted in order, so the first failure reports on the
    // component that caused it.
    converted := make([]Lower_Value, len(raw_components))
    for comp, i in raw_components {
        cv, ok := lower_convert_component(l, comp, element_kind, span)
        if !ok {
            return {}, false
        }
        converted[i] = cv
    }
    return lower_build_composite_value(l, target, converted, nil, span)
}

/*
Lowers a vector constructor whose target type is known: `vecN<T>(...)` and
the predeclared `vecNf`-style aliases.

Inputs:

- `target`: Vector type being constructed.
- `size`: Lane count expected by the constructor spelling.
- `args`: Argument expressions.
- `span`: Span used for diagnostics.

Returns the constructed vector and whether construction succeeded.

Note: a single scalar argument splats, so `vec4<f32>(0.0)` is a one-component
constructor and not a four-component one.
*/
lower_construct_vector_explicit :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    size: u8,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The target type has to be a vector of exactly the lane count the
    // constructor spelling asked for.
    kind, target_size, ok := lower_vector_element_type(l, target)
    if !ok || target_size != size {
        lower_report(l, span, "internal-error", "internal error: invalid vector constructor target")
        return {}, false
    }
    if len(args) == 0 {
        return lower_zero_value_for(target), true
    }
    components, splat, comp_ok := lower_collect_vector_components(l, args, size, target, span)
    if !comp_ok {
        return {}, false
    }
    // A splat converts its one component and repeats it; a constant component
    // folds into a constant splat.
    if splat {
        comp, cok := lower_convert_component(l, components[0], kind, span)
        if !cok {
            return {}, false
        }
        if comp.is_const {
            return lower_vector_splat_const(l, target, comp, size, span)
        }
        comp_expr, expr_ok := lower_ensure_expr(l, &comp, span)
        if !expr_ok {
            return {}, false
        }
        splat_expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Splat{value = comp_expr},
            ty = target,
            span = span,
        })
        return lower_value_runtime(target, splat_expr), true
    }
    return lower_vector_components_common(l, target, kind, components, span)
}

/*
Lowers `vecN(...)`, where the element type comes from the arguments.

All-abstract arguments keep the result abstract, with the default `f32` or
`i32` shape as its representation; otherwise the element kind comes from the
first concrete component and every other component has to agree with it.
*/
lower_construct_vector_inferred :: proc(
    l: ^Lower_Context,
    size: u8,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // No argument at all: the call is typed by its context, so the value is an
    // abstract zero vector.
    if len(args) == 0 {
        // An untyped zero-value vector constructor takes its element type
        // from context; model it as an abstract zero vector.
        default_ty := lower_type_vector(l, size, .F32)
        return Lower_Value {
                ty = Lower_VType{ty = default_ty, abstract = .Float},
                is_const = true,
                const_val = Ir_Const_Zero{},
            }, true
    }
    components, splat, comp_ok := lower_collect_vector_components(l, args, size, INVALID_TYPE, span)
    if !comp_ok {
        return {}, false
    }

    // If every component is abstract, the result stays abstract.
    all_abstract := true
    for comp in components {
        if comp.ty.abstract == .None {
            all_abstract = false
            break
        }
    }
    if all_abstract {
        abstract: Lower_Abstract_Kind = .Int
        for comp in components {
            if comp.ty.abstract == .Float {
                abstract = .Float
                break
            }
        }
        // Every component is abstract, so the vector keeps the abstract numeric kind
        // and only its leaves are collected here.
        leaves := make([]Ir_Const_Value, len(components))
        for comp, i in components {
            value := comp
            leaf, leaf_ok := lower_abstract_scalar_leaf(value)
            if !leaf_ok {
                lower_report(
                    l,
                    span,
                    "internal-error",
                    "internal error: expected an abstract scalar",
                )
                return {}, false
            }
            if abstract == .Float && value.ty.abstract == .Int {
                // Mixing abstract integers into an abstract float vector promotes
                // their i64 leaves to f64.
                v, is_int := leaf.(i64)
                if !is_int {
                    lower_report(
                        l,
                        span,
                        "internal-error",
                        "internal error: expected an abstract integer leaf",
                    )
                    return {}, false
                }
                leaves[i] = Ir_Const_Scalar{f64(v)}
            } else {
                leaves[i] = Ir_Const_Scalar{leaf}
            }
        }
        default_kind: Ir_Scalar_Kind = abstract == .Float ? .F32 : .I32
        default_ty := lower_type_vector(l, size, default_kind)
        return Lower_Value {
                ty = Lower_VType{ty = default_ty, abstract = abstract},
                is_const = true,
                const_val = Ir_Const_Composite{components = leaves},
            }, true
    }

    // At least one concrete component: its kind becomes the element kind and every
    // other concrete component has to match it.
    element_kind: Ir_Scalar_Kind
    have_kind := false
    for comp in components {
        if comp.ty.abstract == .None {
            kind, kind_ok := lower_type_scalar_kind(l, comp.ty.ty)
            if !kind_ok {
                lower_report(
                    l,
                    span,
                    "invalid-constructor",
                    "invalid component type in vector constructor",
                )
                return {}, false
            }
            if !have_kind {
                element_kind = kind
                have_kind = true
            } else if kind != element_kind {
                lower_report(
                    l,
                    span,
                    "invalid-constructor",
                    "all vector components must have the same type",
                )
                return {}, false
            }
        }
    }
    target := lower_type_vector(l, size, element_kind)

    if splat {
        comp, cok := lower_convert_component(l, components[0], element_kind, span)
        if !cok {
            return {}, false
        }
        if comp.is_const {
            return lower_vector_splat_const(l, target, comp, size, span)
        }
        comp_expr, expr_ok := lower_ensure_expr(l, &comp, span)
        if !expr_ok {
            return {}, false
        }
        splat_expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Splat{value = comp_expr},
            ty = target,
            span = span,
        })
        return lower_value_runtime(target, splat_expr), true
    }
    return lower_vector_components_common(l, target, element_kind, components, span)
}

/*
Returns the shape and element kind of a matrix type handle.

`ok` is false for every other type, which keeps callers from pre-checking the
handle.
*/
@(private = "file")
lower_matrix_info :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
) -> (
    cols, rows: u8,
    kind: Ir_Scalar_Kind,
    ok: bool,
) {
    // The variant test is the whole check; a non-matrix handle fails here.
    t := ir_type_get(l.module, target)
    mat, is_mat := t.inner.(Ir_Matrix_Type)
    if !is_mat {
        return 0, 0, .Bool, false
    }
    return mat.columns, mat.rows, mat.scalar, true
}

/*
Collects the scalar components of a matrix constructor argument list.

Column vectors are flattened into scalars, so the result is one scalar per
lane, in column-major order.

Inputs:

- `args`: Argument expressions.
- `cols`, `rows`: Matrix shape the arguments have to fill.
- `column_hint_ty`: Vector type used as the contextual hint for each argument.
- `span`: Span used for diagnostics.

Returns the flattened components and whether collection succeeded.
*/
@(private = "file")
lower_collect_matrix_components :: proc(
    l: ^Lower_Context,
    args: []^Wgsl_Expr,
    cols, rows: u8,
    column_hint_ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    components: []Lower_Value,
    ok: bool,
) {
    // Components are arena allocated, and each argument is lowered with the column
    // vector type as its hint, so a nested `vec2()` gets the right element type.
    out: [dynamic]Lower_Value
    out.allocator = l.module.allocator
    if len(args) == 0 {
        lower_report(l, span, "invalid-constructor", "matrix constructor requires arguments")
        return nil, false
    }
    for arg_expr in args {
        val, vok := lower_eval_expr_hint(l, arg_expr, column_hint_ty)
        if !vok {
            return nil, false
        }
        if lower_value_is_void(val) {
            lower_report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return nil, false
        }
        // Abstract arguments expand to one leaf per lane and keep their abstract
        // kind for the conversion below.
        if val.ty.abstract != .None {
            default_shape := ir_type_get(l.module, val.ty.ty).inner
            #partial switch inner in default_shape {
            case Ir_Scalar_Type:
                append(&out, val)
            case Ir_Vector_Type:
                if inner.size != rows {
                    lower_report(
                        l,
                        arg_expr.span,
                        "invalid-constructor",
                        "matrix column vector has the wrong size",
                    )
                    return nil, false
                }
                leaves, leaves_ok := lower_const_leaves(l, val.ty.ty, val.const_val)
                if !leaves_ok || len(leaves) != int(rows) {
                    lower_report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid abstract vector",
                    )
                    return nil, false
                }
                scalar_shape := lower_type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&out, Lower_Value {
                        ty = Lower_VType{ty = scalar_shape, abstract = val.ty.abstract},
                        is_const = true,
                        const_val = Ir_Const_Scalar{leaf},
                    })
                }
            case:
                lower_report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "invalid matrix constructor argument",
                )
                return nil, false
            }
            continue
        }
        // Concrete arguments: a scalar is one lane, a vector of `rows` lanes is a
        // whole column, and every other type is rejected.
        val_type := ir_type_get(l.module, val.ty.ty)
        #partial switch inner in val_type.inner {
        case Ir_Scalar_Type:
            append(&out, val)
        case Ir_Vector_Type:
            if inner.size != rows {
                lower_report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "matrix column vector has the wrong size",
                )
                return nil, false
            }
            if val.is_const {
                leaves, leaves_ok := lower_const_leaves(l, val.ty.ty, val.const_val)
                if !leaves_ok || len(leaves) != int(rows) {
                    lower_report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid vector constant",
                    )
                    return nil, false
                }
                scalar_ty := lower_type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&out, lower_value_const(scalar_ty, Ir_Const_Scalar{leaf}))
                }
            } else {
                base_expr, eok := lower_ensure_expr(l, &val, arg_expr.span)
                if !eok {
                    return nil, false
                }
                scalar_ty := lower_type_scalar(l, inner.scalar)
                for i in 0 ..< int(rows) {
                    comps: [4]u8
                    comps[0] = u8(i)
                    lane := ir_add_expression(l.module, Ir_Expression {
                        kind = Ir_Expr_Swizzle{base = base_expr, components = comps, size = 1},
                        ty = scalar_ty,
                        span = arg_expr.span,
                    })
                    append(&out, lower_value_runtime(scalar_ty, lane))
                }
            }
        case:
            lower_report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "invalid matrix constructor argument",
            )
            return nil, false
        }
    }
    count := int(cols) * int(rows)
    if len(out) != count {
        lower_report(
            l,
            span,
            "invalid-constructor",
            "matrix constructor expects %d components, found %d",
            count,
            len(out),
        )
        return nil, false
    }
    return out[:], true
}

/*
Lowers a matrix constructor whose target type is known: `matCxR<T>(...)` and
the predeclared `matCxRf`-style aliases.

Inputs:

- `target`: Matrix type being constructed.
- `cols`, `rows`: Matrix shape expected by the constructor spelling.
- `args`: Argument expressions.
- `span`: Span used for diagnostics.

Returns the constructed matrix and whether construction succeeded.

Note: a single matrix argument of the same shape is a conversion, or the
identity when the element kinds already match; anything else is a component
list in column-major order.
*/
lower_construct_matrix_explicit :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    cols, rows: u8,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The element kind comes from the target, everything else from the arguments.
    _, _, kind, target_ok := lower_matrix_info(l, target)
    if !target_ok {
        lower_report(l, span, "internal-error", "internal error: invalid matrix constructor target")
        return {}, false
    }
    if len(args) == 0 {
        return lower_zero_value_for(target), true
    }
    // Matrix conversion constructor: converts a matrix of the same dimensions
    // to the target element type (or is the identity when the types match).
    if len(args) == 1 {
        arg_val, aok := lower_eval_expr_hint(l, args[0], target)
        if !aok {
            return {}, false
        }
        if !lower_value_is_void(arg_val) && arg_val.ty.abstract == .None {
            if arg_mat, is_mat := ir_type_get(l.module, arg_val.ty.ty).inner.(Ir_Matrix_Type);
               is_mat {
                if arg_mat.columns != cols || arg_mat.rows != rows {
                    lower_report(
                        l,
                        args[0].span,
                        "invalid-constructor",
                        "matrix constructor argument has the wrong shape",
                    )
                    return {}, false
                }
                if arg_mat.scalar == kind {
                    result := arg_val
                    result.ty = Lower_VType {
                        ty = target,
                    }
                    return result, true
                }
                if arg_val.is_const {
                    leaves, lok := lower_const_leaves(l, arg_val.ty.ty, arg_val.const_val)
                    if !lok || len(leaves) != int(cols) * int(rows) {
                        lower_report(
                            l,
                            args[0].span,
                            "internal-error",
                            "internal error: invalid matrix constant",
                        )
                        return {}, false
                    }
                    out := make([]Ir_Const_Value, len(leaves))
                    for leaf, i in leaves {
                        converted, cok := lower_explicit_scalar_convert(
                            l,
                            leaf,
                            arg_mat.scalar,
                            kind,
                            span,
                        )
                        if !cok {
                            return {}, false
                        }
                        out[i] = Ir_Const_Scalar{converted}
                    }
                    return lower_value_const(target, Ir_Const_Composite{components = out}), true
                }
                arg_expr, eok := lower_ensure_expr(l, &arg_val, args[0].span)
                if !eok {
                    return {}, false
                }
                converted_expr := ir_add_expression(l.module, Ir_Expression {
                        kind = Ir_Expr_As{expr = arg_expr},
                        ty = target,
                        span = span,
                    })
                return lower_value_runtime(target, converted_expr), true
            }
        }
    }
    components, comp_ok := lower_collect_matrix_components(
        l,
        args,
        cols,
        rows,
        lower_type_vector(l, rows, kind),
        span,
    )
    if !comp_ok {
        return {}, false
    }
    return lower_vector_components_common(l, target, kind, components, span)
}

/*
Lowers `matCxR(...)`, where the element type comes from the arguments.

Note: a single matrix argument is an inferred conversion constructor;
otherwise the element kind has to be a floating-point kind that every
component shares.
*/
lower_construct_matrix_inferred :: proc(
    l: ^Lower_Context,
    cols, rows: u8,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // An empty constructor cannot be typed: unlike vectors, WGSL has no
    // context-typed zero-value matrix call.
    if len(args) == 0 {
        lower_report(l, span, "invalid-constructor", "cannot infer a matrix type with no arguments")
        return {}, false
    }
    // A single matrix argument is an inferred conversion constructor.
    if len(args) == 1 {
        arg_val, aok := lower_eval_expr_hint(l, args[0], INVALID_TYPE)
        if !aok {
            return {}, false
        }
        if !lower_value_is_void(arg_val) && arg_val.ty.abstract == .None {
            if inner, is_mat := ir_type_get(l.module, arg_val.ty.ty).inner.(Ir_Matrix_Type);
               is_mat {
                if inner.columns != cols || inner.rows != rows {
                    lower_report(
                        l,
                        args[0].span,
                        "invalid-constructor",
                        "matrix constructor argument has the wrong shape",
                    )
                    return {}, false
                }
                target := lower_type_matrix(l, cols, rows, inner.scalar)
                result := arg_val
                result.ty = Lower_VType {
                    ty = target,
                }
                return result, true
            }
        }
    }
    // Components are collected in column-major order, exactly as for the explicit
    // constructor, and the element kind is decided afterwards.
    comps: [dynamic]Lower_Value
    comps.allocator = l.module.allocator

    for arg_expr in args {
        val, vok := lower_eval_expr(l, arg_expr)
        if !vok {
            return {}, false
        }
        if lower_value_is_void(val) {
            lower_report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return {}, false
        }
        if val.ty.abstract != .None {
            default_shape := ir_type_get(l.module, val.ty.ty).inner
            #partial switch inner in default_shape {
            case Ir_Scalar_Type:
                append(&comps, val)
            case Ir_Vector_Type:
                if inner.size != rows {
                    lower_report(
                        l,
                        arg_expr.span,
                        "invalid-constructor",
                        "matrix column vector has the wrong size",
                    )
                    return {}, false
                }
                leaves, lok := lower_const_leaves(l, val.ty.ty, val.const_val)
                if !lok || len(leaves) != int(rows) {
                    lower_report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid abstract vector",
                    )
                    return {}, false
                }
                scalar_shape := lower_type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&comps, Lower_Value {
                        ty = Lower_VType{ty = scalar_shape, abstract = val.ty.abstract},
                        is_const = true,
                        const_val = Ir_Const_Scalar{leaf},
                    })
                }
            case:
                lower_report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "invalid abstract argument in matrix constructor",
                )
                return {}, false
            }
            continue
        }
        arg_type := ir_type_get(l.module, val.ty.ty).inner
        #partial switch inner in arg_type {
        case Ir_Scalar_Type:
            append(&comps, val)
        case Ir_Vector_Type:
            if inner.size != rows {
                lower_report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "matrix column vector has the wrong size",
                )
                return {}, false
            }
            if val.is_const {
                leaves, lok := lower_const_leaves(l, val.ty.ty, val.const_val)
                if !lok || len(leaves) != int(rows) {
                    lower_report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid vector constant",
                    )
                    return {}, false
                }
                scalar_ty := lower_type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&comps, lower_value_const(scalar_ty, Ir_Const_Scalar{leaf}))
                }
            } else {
                base_expr, eok := lower_ensure_expr(l, &val, arg_expr.span)
                if !eok {
                    return {}, false
                }
                scalar_ty := lower_type_scalar(l, inner.scalar)
                for i in 0 ..< int(rows) {
                    lanes: [4]u8
                    lanes[0] = u8(i)
                    lane := ir_add_expression(l.module, Ir_Expression {
                        kind = Ir_Expr_Swizzle{base = base_expr, components = lanes, size = 1},
                        ty = scalar_ty,
                        span = arg_expr.span,
                    })
                    append(&comps, lower_value_runtime(scalar_ty, lane))
                }
            }
        case Ir_Matrix_Type:
            if inner.columns != cols || inner.rows != rows || len(args) != 1 {
                lower_report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "matrix constructor argument has the wrong shape",
                )
                return {}, false
            }
            leaves, lok := lower_const_leaves(l, val.ty.ty, val.const_val)
            if !lok {
                lower_report(
                    l,
                    arg_expr.span,
                    "unsupported",
                    "non-constant matrix conversion in an inferred matrix " +
                    "constructor is not supported yet",
                )
                return {}, false
            }
            scalar_ty := lower_type_scalar(l, inner.scalar)
            for leaf in leaves {
                append(&comps, lower_value_const(scalar_ty, Ir_Const_Scalar{leaf}))
            }
        case:
            lower_report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "invalid matrix constructor argument",
            )
            return {}, false
        }
    }

    count := int(cols) * int(rows)
    if len(comps) != count {
        lower_report(
            l,
            span,
            "invalid-constructor",
            "matrix constructor expects %d components, found %d",
            count,
            len(comps),
        )
        return {}, false
    }

    all_abstract := true
    for comp in comps {
        if comp.ty.abstract == .None {
            all_abstract = false
            break
        }
    }
    if all_abstract {
        // An all-abstract matrix is an abstract float matrix: every leaf is promoted
        // to f64, and a zero-valued component contributes an abstract zero.
        leaves := make([]Ir_Const_Value, count)
        for comp, i in comps {
            matrix_leaf, leaf_ok := lower_abstract_scalar_leaf(comp)
            if !leaf_ok {
                lower_report(
                    l,
                    span,
                    "internal-error",
                    "internal error: expected an abstract scalar",
                )
                return {}, false
            }
            if comp.ty.abstract == .Int {
                iv, iok := matrix_leaf.(i64)
                if !iok {
                    return {}, false
                }
                leaves[i] = Ir_Const_Scalar{f64(iv)}
            } else {
                leaves[i] = Ir_Const_Scalar{matrix_leaf}
            }
        }
        default_ty := lower_type_matrix(l, cols, rows, .F32)
        return Lower_Value {
                ty = Lower_VType{ty = default_ty, abstract = .Float},
                is_const = true,
                const_val = Ir_Const_Composite{components = leaves},
            }, true
    }

    // The element kind comes from the concrete components; matrices only exist for
    // floating-point element types.
    element_kind: Ir_Scalar_Kind
    have_kind := false
    for comp in comps {
        if comp.ty.abstract == .None {
            kind, kind_ok := lower_type_scalar_kind(l, comp.ty.ty)
            if !kind_ok || !ir_scalar_kind_is_float(kind) {
                lower_report(
                    l,
                    span,
                    "invalid-constructor",
                    "matrix elements must be floating-point",
                )
                return {}, false
            }
            if !have_kind {
                element_kind = kind
                have_kind = true
            } else if kind != element_kind {
                lower_report(
                    l,
                    span,
                    "invalid-constructor",
                    "matrix components must have the same type",
                )
                return {}, false
            }
        }
    }
    target := lower_type_matrix(l, cols, rows, element_kind)
    return lower_vector_components_common(l, target, element_kind, comps[:], span)
}

/*
Lowers an array constructor whose target type is known: `array<T, N>(...)`.

Inputs:

- `target`: Array type being constructed.
- `args`: Argument expressions.
- `span`: Span used for diagnostics.

Returns the constructed array and whether construction succeeded.

Note: a zero-argument constructor needs a fixed size, and the argument count
has to match the declared size unless the target is a runtime-sized array, in
which case the count decides the size.
*/
lower_construct_array_explicit :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // The element type is checked first: an element that cannot be built makes the
    // whole array unconstructible.
    t := ir_type_get(l.module, target)
    arr, is_arr := t.inner.(Ir_Array_Type)
    if !is_arr {
        lower_report(l, span, "internal-error", "internal error: invalid array constructor target")
        return {}, false
    }
    if !lower_type_constructible(l, arr.base) {
        lower_report(l, span, "invalid-constructor", "array element type is not constructible")
        return {}, false
    }
    final_target := target
    if len(args) == 0 {
        if _, fixed := arr.size.(Ir_Array_Const); !fixed {
            lower_report(
                l,
                span,
                "invalid-constructor",
                "cannot create a zero value of an array without a fixed size",
            )
            return {}, false
        }
        return lower_zero_value_for(final_target), true
    }
    if _, override_size := arr.size.(Ir_Array_Override); override_size {
        lower_report(
            l,
            span,
            "invalid-constructor",
            "cannot construct an array whose size is an override",
        )
        return {}, false
    }
    // A runtime-sized array takes its extent from the argument count; every other
    // form already fixes it, so the count has to match.
    if _, dynamic_size := arr.size.(Ir_Array_Dynamic); dynamic_size {
        final_target = lower_type_array(l, arr.base, Ir_Array_Const{count = u32(len(args))})
    } else if size, has_size := arr.size.(Ir_Array_Const); has_size {
        if int(size.count) != len(args) {
            lower_report(
                l,
                span,
                "invalid-constructor",
                "array constructor expects %d elements, found %d",
                size.count,
                len(args),
            )
            return {}, false
        }
    }

    // Each argument is lowered with the element type as its hint and then coerced,
    // so abstract and convertible values land on the element type.
    comps: [dynamic]Lower_Value
    comps.allocator = l.module.allocator
    for arg_expr in args {
        val, vok := lower_eval_expr_hint(l, arg_expr, arr.base)
        if !vok {
            return {}, false
        }
        if lower_value_is_void(val) {
            lower_report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return {}, false
        }
        coerced, cok := lower_coerce_value(l, val, arr.base, arg_expr.span)
        if !cok {
            return {}, false
        }
        append(&comps, coerced)
    }
    return lower_build_array_value(l, final_target, comps[:], span)
}

/*
Builds an array or struct value from already coerced components.

Note: the name is historical, the same helper builds struct constructors
because both are an ordered component list. Constant components fold into an
`Ir_Const_Composite`, runtime components become an `Ir_Expr_Compose`.
*/
@(private = "file")
lower_build_array_value :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    comps: []Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // All-or-nothing again: one runtime component turns the whole aggregate into an
    // expression.
    all_const := true
    for comp in comps {
        if !comp.is_const {
            all_const = false
            break
        }
    }
    if all_const {
        consts := make([]Ir_Const_Value, len(comps))
        for comp, i in comps {
            consts[i] = comp.const_val
        }
        return lower_value_const(target, Ir_Const_Composite{components = consts}), true
    }
    // Every component becomes its own expression inside the compose node.
    exprs := make([]Ir_Expr_Handle, len(comps))
    for comp, i in comps {
        val := comp
        expr_ok: bool
        exprs[i], expr_ok = lower_ensure_expr(l, &val, span)
        if !expr_ok {
            return {}, false
        }
    }
    compose := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Compose{components = exprs},
        ty = target,
        span = span,
    })
    return lower_value_runtime(target, compose), true
}

/*
Lowers `array(...)`, where the element type comes from the arguments.

Note: all-abstract elements unify to a single abstract kind and keep the array
abstract; with a concrete element, every other element has to match that type
once abstract elements are coerced to it.
*/
lower_construct_array_inferred :: proc(
    l: ^Lower_Context,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // An empty constructor cannot be typed: the element type is the only thing an
    // inferred array can take from its arguments.
    if len(args) == 0 {
        lower_report(l, span, "invalid-constructor", "cannot infer an array type with no arguments")
        return {}, false
    }
    vals: [dynamic]Lower_Value
    vals.allocator = l.module.allocator
    for arg_expr in args {
        val, vok := lower_eval_expr(l, arg_expr)
        if !vok {
            return {}, false
        }
        if lower_value_is_void(val) {
            lower_report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return {}, false
        }
        append(&vals, val)
    }

    // The element type is the first concrete element's type; a later element that
    // disagrees is a mismatch, not a conversion.
    element_ty: Ir_Type_Handle = INVALID_TYPE
    has_concrete := false
    for val in vals {
        if val.ty.abstract != .None {
            continue
        }
        if !has_concrete {
            element_ty = val.ty.ty
            has_concrete = true
        } else if val.ty.ty != element_ty {
            lower_report(l, span, "invalid-constructor", "array elements must have the same type")
            return {}, false
        }
    }

    if !has_concrete {
        // All abstract: unify integer and float elements while keeping the
        // array abstract; uses convert it according to context.
        has_float := false
        for val in vals {
            if val.ty.abstract == .Float {
                has_float = true
                break
            }
        }
        common_abstract: Lower_Abstract_Kind = has_float ? .Float : .Int
        for val, i in vals {
            v := val
            if has_float && v.ty.abstract == .Int {
                converted, cok := lower_abstract_int_to_float(l, v, args[i].span)
                if !cok {
                    return {}, false
                }
                v = converted
            }
            if v.ty.abstract != common_abstract {
                lower_report(
                    l,
                    span,
                    "invalid-constructor",
                    "array elements must have numeric types",
                )
                return {}, false
            }
            vals[i] = v
            if element_ty == INVALID_TYPE {
                element_ty = v.ty.ty
            } else if v.ty.ty != element_ty {
                lower_report(
                    l,
                    span,
                    "invalid-constructor",
                    "array elements must have the same type",
                )
                return {}, false
            }
        }
        target_ty := lower_type_array(l, element_ty, Ir_Array_Const{count = u32(len(vals))})
        comps := make([]Ir_Const_Value, len(vals))
        for val, i in vals {
            comps[i] = val.const_val
        }
        return Lower_Value {
                ty = Lower_VType{ty = target_ty, abstract = common_abstract},
                is_const = true,
                const_val = Ir_Const_Composite{components = comps},
            }, true
    } else {
        for val, i in vals {
            if val.ty.abstract != .None {
                converted, cok := lower_coerce_value(l, val, element_ty, args[i].span)
                if !cok {
                    return {}, false
                }
                vals[i] = converted
            }
        }
    }

    target := lower_type_array(l, element_ty, Ir_Array_Const{count = u32(len(vals))})
    return lower_build_array_value(l, target, vals[:], span)
}

/*
Lowers a struct constructor `S(...)` and the predeclared ray-tracing structs.

Inputs:

- `target`: Struct type being constructed.
- `args`: Argument expressions, one per member in declaration order.
- `span`: Span used for diagnostics.

Returns the constructed struct and whether construction succeeded.
*/
lower_construct_struct :: proc(
    l: ^Lower_Context,
    target: Ir_Type_Handle,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // A struct whose members cannot all be built has no constructor at all.
    t := ir_type_get(l.module, target)
    st, is_struct := t.inner.(Ir_Struct_Type)
    if !is_struct {
        lower_report(l, span, "internal-error", "internal error: invalid struct constructor target")
        return {}, false
    }
    if !lower_type_constructible(l, target) {
        lower_report(l, span, "invalid-constructor", "struct type is not constructible")
        return {}, false
    }
    if len(args) == 0 {
        return lower_zero_value_for(target), true
    }
    // Members are positional, so the argument count must match exactly.
    if len(args) != len(st.members) {
        lower_report(
            l,
            span,
            "invalid-constructor",
            "struct '%s' expects %d members, found %d arguments",
            st.name,
            len(st.members),
            len(args),
        )
        return {}, false
    }
    // Each argument is coerced to its member type in declaration order, which is
    // the order the struct layout uses.
    comps: [dynamic]Lower_Value
    comps.allocator = l.module.allocator
    for arg_expr, i in args {
        val, vok := lower_eval_expr(l, arg_expr)
        if !vok {
            return {}, false
        }
        if lower_value_is_void(val) {
            lower_report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return {}, false
        }
        coerced, cok := lower_coerce_value(l, val, st.members[i].ty, arg_expr.span)
        if !cok {
            return {}, false
        }
        append(&comps, coerced)
    }
    return lower_build_array_value(l, target, comps[:], span)
}
