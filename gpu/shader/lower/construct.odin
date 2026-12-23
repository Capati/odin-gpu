package lower

import "core:strings"

import d "../diag"
import ir "../ir"
import wgsl "../wgsl"

resolve_type_ident :: proc(l: ^Lower, ident: wgsl.Ident_Template, span: d.Span) -> ir.Type_Handle {
    temp := wgsl.Expr {
        span = span,
        kind = wgsl.Expr_Ident{ident = ident},
    }
    return resolve_type_expr(l, &temp)
}

// Returns true if `callee` names a type constructor (scalar conversion, vector,
// matrix, array or struct construction).
is_constructor_callee :: proc(l: ^Lower, callee: wgsl.Ident_Template) -> bool {
    name := callee.name
    if sym, found := l.symbols[name]; found {
        return sym.kind == .Struct || sym.kind == .Alias
    }
    if _, scalar := scalar_kind_from_name(name); scalar {
        return true
    }
    switch name {
    case "vec2", "vec3", "vec4", "array", "RayDesc", "RayIntersection":
        return true
    }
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

lower_constructor :: proc(
    l: ^Lower,
    callee: wgsl.Ident_Template,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    name := callee.name

    // Scalar conversion constructor.
    if kind, is_scalar := scalar_kind_from_name(name); is_scalar {
        target := type_scalar(l, kind)
        if len(callee.template_args) > 0 {
            report(
                l,
                span,
                "invalid-constructor",
                "scalar type '%s' does not take template arguments",
                name,
            )
            return {}, false
        }
        return construct_scalar(l, target, kind, args, span)
    }

    // Vector constructors with explicit scalar template argument.
    if name == "vec2" || name == "vec3" || name == "vec4" {
        size: u8 = name == "vec2" ? 2 : name == "vec3" ? 3 : 4
        if len(callee.template_args) > 0 {
            target := resolve_type_ident(l, callee, span)
            if target == INVALID_TYPE {
                return {}, false
            }
            return construct_vector_explicit(l, target, size, args, span)
        }
        return construct_vector_inferred(l, size, args, span)
    }
    // Predeclared vector aliases: vec2f, vec3i, vec4u, vec2h, ...
    if len(name) == 5 && strings.has_prefix(name, "vec") && name[3] >= '2' && name[3] <= '4' {
        if len(callee.template_args) > 0 {
            report(
                l,
                span,
                "invalid-constructor",
                "type '%s' does not take template arguments",
                name,
            )
            return {}, false
        }
        target := resolve_type_ident(l, callee, span)
        if target == INVALID_TYPE {
            return {}, false
        }
        return construct_vector_explicit(l, target, u8(name[3] - '0'), args, span)
    }

    // Matrix constructors.
    if (len(name) == 6 || len(name) == 7) &&
       name[4] == 'x' &&
       name[3] >= '2' &&
       name[3] <= '4' &&
       name[5] >= '2' &&
       name[5] <= '4' {
        cols := u8(name[3] - '0')
        rows := u8(name[5] - '0')
        if len(name) == 7 {
            if len(callee.template_args) > 0 {
                report(
                    l,
                    span,
                    "invalid-constructor",
                    "type '%s' does not take template arguments",
                    name,
                )
                return {}, false
            }
            target := resolve_type_ident(l, callee, span)
            if target == INVALID_TYPE {
                return {}, false
            }
            return construct_matrix_explicit(l, target, cols, rows, args, span)
        }
        if len(callee.template_args) > 0 {
            target := resolve_type_ident(l, callee, span)
            if target == INVALID_TYPE {
                return {}, false
            }
            return construct_matrix_explicit(l, target, cols, rows, args, span)
        }
        return construct_matrix_inferred(l, cols, rows, args, span)
    }

    // Arrays.
    if name == "array" {
        if len(callee.template_args) > 0 {
            target := resolve_type_ident(l, callee, span)
            if target == INVALID_TYPE {
                return {}, false
            }
            return construct_array_explicit(l, target, args, span)
        }
        return construct_array_inferred(l, args, span)
    }

    // Struct and alias constructors.
    if sym, found := l.symbols[name]; found {
        if sym.kind != .Struct && sym.kind != .Alias {
            report(l, span, "invalid-constructor", "'%s' is not a type", name)
            return {}, false
        }
        if len(callee.template_args) > 0 {
            report(
                l,
                span,
                "invalid-constructor",
                "type '%s' does not take template arguments",
                name,
            )
            return {}, false
        }
        target := resolve_symbol_type(l, sym)
        if target == INVALID_TYPE {
            return {}, false
        }
        target_type := ir.type_get(l.module, target)
        _, is_struct := target_type.inner.(ir.Struct_Type)
        if is_struct {
            return construct_struct(l, target, args, span)
        }
        // Alias to scalar/vector/matrix/array: dispatch on the resolved type.
        return construct_explicit_target(l, target, args, span)
    }

    // Predeclared ray tracing structs (when not shadowed by a user type).
    if name == "RayDesc" || name == "RayIntersection" {
        if len(callee.template_args) > 0 {
            report(
                l,
                span,
                "invalid-constructor",
                "type '%s' does not take template arguments",
                name,
            )
            return {}, false
        }
        target := resolve_type_ident(l, callee, span)
        if target == INVALID_TYPE {
            return {}, false
        }
        return construct_struct(l, target, args, span)
    }

    report(l, span, "unknown-function", "unknown constructor '%s'", name)
    return {}, false
}

construct_explicit_target :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    target_type := ir.type_get(l.module, target)
    #partial switch inner in target_type.inner {
    case ir.Scalar_Type:
        return construct_scalar(l, target, inner.kind, args, span)
    case ir.Vector_Type:
        return construct_vector_explicit(l, target, inner.size, args, span)
    case ir.Matrix_Type:
        return construct_matrix_explicit(l, target, inner.columns, inner.rows, args, span)
    case ir.Array_Type:
        return construct_array_explicit(l, target, args, span)
    case ir.Struct_Type:
        return construct_struct(l, target, args, span)
    }
    report(
        l,
        span,
        "invalid-constructor",
        "type %s is not constructible",
        ir.type_name(l.module, target),
    )
    return {}, false
}

// Converts an abstract scalar value directly to a concrete scalar kind,
// allowing explicit conversion constructors (for example `u32(2891336453)`).
convert_abstract_to_scalar_kind :: proc(
    l: ^Lower,
    val: Value,
    target_kind: ir.Scalar_Kind,
    span: d.Span,
) -> (
    ir.Scalar_Value,
    bool,
) {
    if !val.is_const {
        report(l, span, "internal-error", "internal error: non-constant abstract value")
        return nil, false
    }
    if target_kind == .Bool {
        scalar, is_scalar := val.const_val.(ir.Const_Scalar)
        if !is_scalar {
            report(l, span, "internal-error", "internal error: expected an abstract scalar")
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
    scalar, is_scalar := val.const_val.(ir.Const_Scalar)
    if !is_scalar {
        report(l, span, "internal-error", "internal error: expected an abstract scalar")
        return nil, false
    }
    switch val.ty.abstract {
    case .Int:
        return convert_abstract_leaf(l, scalar.value, .Int, target_kind, span)
    case .Float:
        if ir.scalar_kind_is_float(target_kind) {
            return convert_abstract_leaf(l, scalar.value, .Float, target_kind, span)
        }
        value, is_f64 := scalar.value.(f64)
        if !is_f64 {
            return nil, false
        }
        #partial switch target_kind {
        case .I32, .U32, .I64, .U64:
            return float_to_int_saturating(value, .F64, target_kind), true
        }
    case .None:
    }
    return nil, false
}

type_constructible :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Scalar_Type, ir.Vector_Type, ir.Matrix_Type:
        return true
    case ir.Array_Type:
        if _, fixed := inner.size.(ir.Array_Const); !fixed {
            return false
        }
        return type_constructible(l, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if !type_constructible(l, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

@(private = "file")
zero_value_for :: proc(target: ir.Type_Handle) -> Value {
    return Value {
        ty = VType{ty = target},
        is_const = true,
        const_val = ir.Const_Zero{},
    }
}

construct_scalar :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
    kind: ir.Scalar_Kind,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(args) == 0 {
        return zero_value_for(target), true
    }
    if len(args) != 1 {
        report(l, span, "invalid-constructor", "scalar conversion expects one argument")
        return {}, false
    }
    arg, ok := eval_expr(l, args[0])
    if !ok {
        return {}, false
    }
    if value_is_void(arg) {
        report(l, args[0].span, "invalid-constructor", "cannot convert a void expression")
        return {}, false
    }
    if arg.ty.abstract != .None {
        if !type_is_scalar(l, arg.ty.ty) {
            report(
                l,
                args[0].span,
                "invalid-constructor",
                "cannot convert value of type %s to %s",
                ir.type_name(l.module, arg.ty.ty),
                ir.scalar_kind_name(kind),
            )
            return {}, false
        }
        converted, cok := convert_abstract_to_scalar_kind(l, arg, kind, span)
        if !cok {
            return {}, false
        }
        return value_const(target, ir.Const_Scalar{converted}), true
    }
    if !type_is_scalar(l, arg.ty.ty) {
        report(
            l,
            args[0].span,
            "invalid-constructor",
            "cannot convert value of type %s to %s",
            ir.type_name(l.module, arg.ty.ty),
            ir.scalar_kind_name(kind),
        )
        return {}, false
    }
    from_kind, from_ok := type_scalar_kind(l, arg.ty.ty)
    if !from_ok {
        return {}, false
    }
    if from_kind == kind {
        arg.ty = VType {
            ty = target,
        }
        return arg, true
    }
    if arg.is_const {
        scalar, is_scalar := arg.const_val.(ir.Const_Scalar)
        if !is_scalar {
            return {}, false
        }
        converted, cok := explicit_scalar_convert(l, scalar.value, from_kind, kind, span)
        if !cok {
            return {}, false
        }
        return value_const(target, ir.Const_Scalar{converted}), true
    }
    arg_expr, expr_ok := ensure_expr(l, &arg, args[0].span)
    if !expr_ok {
        return {}, false
    }
    converted_expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_As{expr = arg_expr},
            ty = target,
            span = span,
        })
    return value_runtime(target, converted_expr), true
}

// -----------------------------------------------------------------------------
// Vectors
// -----------------------------------------------------------------------------

@(private = "file")
Component :: struct {
    value: Value, // scalar-typed value
}

@(private = "file")
vector_element_type :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
) -> (
    kind: ir.Scalar_Kind,
    size: u8,
    ok: bool,
) {
    t := ir.type_get(l.module, target)
    vec, is_vec := t.inner.(ir.Vector_Type)
    if !is_vec {
        return .Bool, 0, false
    }
    return vec.scalar, vec.size, true
}

@(private = "file")
zero_arg_vec_call_size :: proc(expr: ^wgsl.Expr) -> (size: u8, ok: bool) {
    call, is_call := expr.kind.(wgsl.Expr_Call)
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

// Evaluates a call expression with a contextual type hint. Used for constructors
// that cannot be typed on their own, most notably zero-value constructors such
// as `vec2()` in `let v: vec2<f32> = vec2();`.
lower_call_hinted :: proc(
    l: ^Lower,
    call: wgsl.Expr_Call,
    hint: ir.Type_Handle,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    callee := call.callee
    name := callee.name
    if len(callee.template_args) == 0 && hint != INVALID_TYPE {
        if name == "vec2" || name == "vec3" || name == "vec4" {
            if hint_inner, is_vec := ir.type_get(l.module, hint).inner.(ir.Vector_Type); is_vec {
                size: u8 = name == "vec2" ? 2 : name == "vec3" ? 3 : 4
                if hint_inner.size == size && hint_inner.scalar != .Bool {
                    if len(call.args) == 0 {
                        return zero_value_for(hint), true
                    }
                    // Non-empty untyped vector constructors infer their
                    // component type from the arguments. Contextual typing is
                    // only needed for nested zero-value constructors. Forcing
                    // the hint here would allow explicit numeric conversions
                    // (e.g. vec2(0.0, 0) to vec2<u32>) that WGSL rejects.
                    needs_hint := false
                    for arg in call.args {
                        if _, zok := zero_arg_vec_call_size(arg); zok {
                            needs_hint = true
                            break
                        }
                    }
                    if needs_hint {
                        return construct_vector_explicit(l, hint, size, call.args, span)
                    }
                }
            }
        } else if len(name) == 6 &&
           name[4] == 'x' &&
           name[3] >= '2' &&
           name[3] <= '4' &&
           name[5] >= '2' &&
           name[5] <= '4' {
            if hint_inner, is_mat := ir.type_get(l.module, hint).inner.(ir.Matrix_Type); is_mat {
                cols := u8(name[3] - '0')
                rows := u8(name[5] - '0')
                if hint_inner.columns == cols &&
                   hint_inner.rows == rows &&
                   ir.scalar_kind_is_float(hint_inner.scalar) {
                    if len(call.args) == 0 {
                        return zero_value_for(hint), true
                    }
                    return construct_matrix_explicit(l, hint, cols, rows, call.args, span)
                }
            }
        } else if name == "array" {
            if _, is_arr := ir.type_get(l.module, hint).inner.(ir.Array_Type); is_arr {
                if len(call.args) == 0 {
                    return zero_value_for(hint), true
                }
                return construct_array_explicit(l, hint, call.args, span)
            }
        }
    }
    return lower_call(l, call, span)
}

// Collects the scalar components of a vector constructor call.
@(private = "file")
collect_vector_components :: proc(
    l: ^Lower,
    args: []^wgsl.Expr,
    size: u8,
    hint_vec_ty: ir.Type_Handle,
    span: d.Span,
) -> (
    components: []Value,
    splat: bool,
    ok: bool,
) {
    out: [dynamic]Value
    out.allocator = l.module.allocator

    if len(args) == 0 {
        report(l, span, "invalid-constructor", "vector constructor requires arguments")
        return nil, false, false
    }

    hint_scalar: ir.Scalar_Kind
    have_hint := false
    if hint_vec_ty != INVALID_TYPE {
        if vec, is_vec := ir.type_get(l.module, hint_vec_ty).inner.(ir.Vector_Type);
           is_vec && vec.size == size && vec.scalar != .Bool {
            hint_scalar = vec.scalar
            have_hint = true
        }
    }
    zero_vec_args := 0
    for arg_expr in args {
        if _, zok := zero_arg_vec_call_size(arg_expr); zok {
            zero_vec_args += 1
        }
    }
    all_zero_vec := zero_vec_args == len(args)

    for arg_expr in args {
        arg_hint: ir.Type_Handle = INVALID_TYPE
        if have_hint {
            if all_zero_vec && int(size) % len(args) == 0 {
                arg_hint = type_vector(l, u8(int(size) / len(args)), hint_scalar)
            } else if zero_vec_args == 1 {
                if _, is_zero_vec := zero_arg_vec_call_size(arg_expr); is_zero_vec {
                    remaining := int(size) - (len(args) - 1)
                    if remaining >= 2 && remaining <= 4 {
                        arg_hint = type_vector(l, u8(remaining), hint_scalar)
                    }
                } else {
                    arg_hint = type_scalar(l, hint_scalar)
                }
            } else {
                arg_hint = type_scalar(l, hint_scalar)
            }
        }
        val, vok := eval_expr_hint(l, arg_expr, arg_hint)
        if !vok {
            return nil, false, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return nil, false, false
        }
        if val.ty.abstract == .None {
            val_type := ir.type_get(l.module, val.ty.ty)
            #partial switch inner in val_type.inner {
            case ir.Scalar_Type:
                append(&out, val)
            case ir.Vector_Type:
                if val.is_const {
                    leaves, leaves_ok := const_leaves(l, val.ty.ty, val.const_val)
                    if !leaves_ok || len(leaves) != int(inner.size) {
                        report(
                            l,
                            arg_expr.span,
                            "internal-error",
                            "internal error: invalid vector constant",
                        )
                        return nil, false, false
                    }
                    for leaf, i in leaves {
                        scalar_ty := type_scalar(l, inner.scalar)
                        append(&out, value_const(scalar_ty, ir.Const_Scalar{leaf}))
                        _ = i
                    }
                } else {
                    base_expr, eok := ensure_expr(l, &val, arg_expr.span)
                    if !eok {
                        return nil, false, false
                    }
                    scalar_ty := type_scalar(l, inner.scalar)
                    for i in 0 ..< int(inner.size) {
                        comps: [4]u8
                        comps[0] = u8(i)
                        lane := ir.add_expression(l.module, ir.Expression {
                            kind = ir.Expr_Swizzle{base = base_expr, components = comps, size = 1},
                            ty = scalar_ty,
                            span = arg_expr.span,
                        })
                        append(&out, value_runtime(scalar_ty, lane))
                    }
                }
            case:
                report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "type %s cannot be used in a vector constructor",
                    ir.type_name(l.module, val.ty.ty),
                )
                return nil, false, false
            }
        } else {
            // Abstract scalar or abstract vector.
            if !val.is_const {
                report(
                    l,
                    arg_expr.span,
                    "internal-error",
                    "internal error: abstract non-constant value",
                )
                return nil, false, false
            }
            default_shape := ir.type_get(l.module, val.ty.ty)
            #partial switch inner in default_shape.inner {
            case ir.Scalar_Type:
                append(&out, val)
            case ir.Vector_Type:
                leaves, leaves_ok := const_leaves(l, val.ty.ty, val.const_val)
                if !leaves_ok || len(leaves) != int(inner.size) {
                    report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid abstract vector",
                    )
                    return nil, false, false
                }
                scalar_shape := type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&out, Value {
                        ty = VType{ty = scalar_shape, abstract = val.ty.abstract},
                        is_const = true,
                        const_val = ir.Const_Scalar{leaf},
                    })
                }
            case:
                report(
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
        report(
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

@(private = "file")
convert_component :: proc(
    l: ^Lower,
    component: Value,
    target_kind: ir.Scalar_Kind,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    comp := component
    if comp.ty.abstract != .None {
        if !type_is_scalar(l, comp.ty.ty) {
            report(l, span, "invalid-constructor", "invalid component type in constructor")
            return {}, false
        }
        converted, cok := convert_abstract_to_scalar_kind(l, comp, target_kind, span)
        if !cok {
            return {}, false
        }
        target_scalar := type_scalar(l, target_kind)
        return value_const(target_scalar, ir.Const_Scalar{converted}), true
    }
    if comp.ty.ty == INVALID_TYPE {
        return {}, false
    }
    from_kind, from_ok := type_scalar_kind(l, comp.ty.ty)
    if !from_ok {
        report(l, span, "invalid-constructor", "expected a scalar component")
        return {}, false
    }
    if from_kind == target_kind {
        comp.ty = VType {
            ty = type_scalar(l, target_kind),
        }
        return comp, true
    }
    target_scalar := type_scalar(l, target_kind)
    if comp.is_const {
        scalar, is_scalar := comp.const_val.(ir.Const_Scalar)
        if !is_scalar {
            return {}, false
        }
        converted, cok := explicit_scalar_convert(l, scalar.value, from_kind, target_kind, span)
        if !cok {
            return {}, false
        }
        return value_const(target_scalar, ir.Const_Scalar{converted}), true
    }
    comp_expr, expr_ok := ensure_expr(l, &comp, span)
    if !expr_ok {
        return {}, false
    }
    converted_expr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_As{expr = comp_expr},
        ty = target_scalar,
        span = span,
    })
    return value_runtime(target_scalar, converted_expr), true
}

@(private = "file")
build_composite_value :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
    components: []Value,
    splat_from: Maybe(Value),
    span: d.Span,
) -> (
    Value,
    bool,
) {
    all_const := true
    for comp in components {
        if !comp.is_const {
            all_const = false
            break
        }
    }
    if all_const {
        consts := make([]ir.Const_Value, len(components))
        for comp, i in components {
            expanded := const_expand_zero(l, comp.ty.ty, comp.const_val)
            scalar, is_scalar := expanded.(ir.Const_Scalar)
            if !is_scalar {
                report(
                    l,
                    span,
                    "internal-error",
                    "internal error: composite component is not a scalar",
                )
                return {}, false
            }
            consts[i] = ir.Const_Scalar{scalar.value}
        }
        return value_const(target, ir.Const_Composite{components = consts}), true
    }

    if source, has_splat := splat_from.?; has_splat {
        source_val := source
        source_expr, sok := ensure_expr(l, &source_val, span)
        if !sok {
            return {}, false
        }
        splat := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Splat{value = source_expr},
                ty = target,
                span = span,
            })
        return value_runtime(target, splat), true
    }

    exprs := make([]ir.Expr_Handle, len(components))
    for comp, i in components {
        comp_val := comp
        expr_ok: bool
        exprs[i], expr_ok = ensure_expr(l, &comp_val, span)
        if !expr_ok {
            return {}, false
        }
    }
    compose := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Compose{components = exprs},
            ty = target,
            span = span,
        })
    return value_runtime(target, compose), true
}

@(private = "file")
lower_vector_components_common :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
    element_kind: ir.Scalar_Kind,
    raw_components: []Value,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    converted := make([]Value, len(raw_components))
    for comp, i in raw_components {
        cv, ok := convert_component(l, comp, element_kind, span)
        if !ok {
            return {}, false
        }
        converted[i] = cv
    }
    return build_composite_value(l, target, converted, nil, span)
}

construct_vector_explicit :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
    size: u8,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    kind, target_size, ok := vector_element_type(l, target)
    if !ok || target_size != size {
        report(l, span, "internal-error", "internal error: invalid vector constructor target")
        return {}, false
    }
    if len(args) == 0 {
        return zero_value_for(target), true
    }
    components, splat, comp_ok := collect_vector_components(l, args, size, target, span)
    if !comp_ok {
        return {}, false
    }
    if splat {
        comp, cok := convert_component(l, components[0], kind, span)
        if !cok {
            return {}, false
        }
        if comp.is_const {
            comps := make([]ir.Const_Value, int(size))
            scalar := comp.const_val.(ir.Const_Scalar)
            for i in 0 ..< int(size) {
                comps[i] = ir.Const_Scalar{scalar.value}
            }
            return value_const(target, ir.Const_Composite{components = comps}), true
        }
        comp_expr, expr_ok := ensure_expr(l, &comp, span)
        if !expr_ok {
            return {}, false
        }
        splat_expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Splat{value = comp_expr},
            ty = target,
            span = span,
        })
        return value_runtime(target, splat_expr), true
    }
    return lower_vector_components_common(l, target, kind, components, span)
}

construct_vector_inferred :: proc(
    l: ^Lower,
    size: u8,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(args) == 0 {
        // An untyped zero-value vector constructor takes its element type
        // from context; model it as an abstract zero vector.
        default_ty := type_vector(l, size, .F32)
        return Value {
                ty = VType{ty = default_ty, abstract = .Float},
                is_const = true,
                const_val = ir.Const_Zero{},
            }, true
    }
    components, splat, comp_ok := collect_vector_components(l, args, size, INVALID_TYPE, span)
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
        abstract: Abstract_Kind = .Int
        for comp in components {
            if comp.ty.abstract == .Float {
                abstract = .Float
                break
            }
        }
        leaves := make([]ir.Const_Value, len(components))
        for comp, i in components {
            value := comp
            if abstract == .Float && value.ty.abstract == .Int {
                // Convert i64 leaf to f64.
                scalar := value.const_val.(ir.Const_Scalar)
                v := scalar.value.(i64)
                leaves[i] = ir.Const_Scalar{f64(v)}
            } else {
                scalar := value.const_val.(ir.Const_Scalar)
                leaves[i] = ir.Const_Scalar{scalar.value}
            }
        }
        default_kind: ir.Scalar_Kind = abstract == .Float ? .F32 : .I32
        default_ty := type_vector(l, size, default_kind)
        return Value {
                ty = VType{ty = default_ty, abstract = abstract},
                is_const = true,
                const_val = ir.Const_Composite{components = leaves},
            }, true
    }

    // At least one concrete component: determine the element kind.
    element_kind: ir.Scalar_Kind
    have_kind := false
    for comp in components {
        if comp.ty.abstract == .None {
            kind, kind_ok := type_scalar_kind(l, comp.ty.ty)
            if !kind_ok {
                report(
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
                report(
                    l,
                    span,
                    "invalid-constructor",
                    "all vector components must have the same type",
                )
                return {}, false
            }
        }
    }
    target := type_vector(l, size, element_kind)

    if splat {
        comp, cok := convert_component(l, components[0], element_kind, span)
        if !cok {
            return {}, false
        }
        if comp.is_const {
            scalar := comp.const_val.(ir.Const_Scalar)
            consts := make([]ir.Const_Value, int(size))
            for i in 0 ..< int(size) {
                consts[i] = ir.Const_Scalar{scalar.value}
            }
            return value_const(target, ir.Const_Composite{components = consts}), true
        }
        comp_expr, expr_ok := ensure_expr(l, &comp, span)
        if !expr_ok {
            return {}, false
        }
        splat_expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Splat{value = comp_expr},
            ty = target,
            span = span,
        })
        return value_runtime(target, splat_expr), true
    }
    return lower_vector_components_common(l, target, element_kind, components, span)
}

// -----------------------------------------------------------------------------
// Matrices
// -----------------------------------------------------------------------------

@(private = "file")
matrix_info :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
) -> (
    cols, rows: u8,
    kind: ir.Scalar_Kind,
    ok: bool,
) {
    t := ir.type_get(l.module, target)
    mat, is_mat := t.inner.(ir.Matrix_Type)
    if !is_mat {
        return 0, 0, .Bool, false
    }
    return mat.columns, mat.rows, mat.scalar, true
}

@(private = "file")
collect_matrix_components :: proc(
    l: ^Lower,
    args: []^wgsl.Expr,
    cols, rows: u8,
    column_hint_ty: ir.Type_Handle,
    span: d.Span,
) -> (
    components: []Value,
    ok: bool,
) {
    out: [dynamic]Value
    out.allocator = l.module.allocator
    if len(args) == 0 {
        report(l, span, "invalid-constructor", "matrix constructor requires arguments")
        return nil, false
    }
    for arg_expr in args {
        val, vok := eval_expr_hint(l, arg_expr, column_hint_ty)
        if !vok {
            return nil, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return nil, false
        }
        if val.ty.abstract != .None {
            default_shape := ir.type_get(l.module, val.ty.ty).inner
            #partial switch inner in default_shape {
            case ir.Scalar_Type:
                append(&out, val)
            case ir.Vector_Type:
                if inner.size != rows {
                    report(
                        l,
                        arg_expr.span,
                        "invalid-constructor",
                        "matrix column vector has the wrong size",
                    )
                    return nil, false
                }
                leaves, leaves_ok := const_leaves(l, val.ty.ty, val.const_val)
                if !leaves_ok || len(leaves) != int(rows) {
                    report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid abstract vector",
                    )
                    return nil, false
                }
                scalar_shape := type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&out, Value {
                        ty = VType{ty = scalar_shape, abstract = val.ty.abstract},
                        is_const = true,
                        const_val = ir.Const_Scalar{leaf},
                    })
                }
            case:
                report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "invalid matrix constructor argument",
                )
                return nil, false
            }
            continue
        }
        val_type := ir.type_get(l.module, val.ty.ty)
        #partial switch inner in val_type.inner {
        case ir.Scalar_Type:
            append(&out, val)
        case ir.Vector_Type:
            if inner.size != rows {
                report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "matrix column vector has the wrong size",
                )
                return nil, false
            }
            if val.is_const {
                leaves, leaves_ok := const_leaves(l, val.ty.ty, val.const_val)
                if !leaves_ok || len(leaves) != int(rows) {
                    report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid vector constant",
                    )
                    return nil, false
                }
                scalar_ty := type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&out, value_const(scalar_ty, ir.Const_Scalar{leaf}))
                }
            } else {
                base_expr, eok := ensure_expr(l, &val, arg_expr.span)
                if !eok {
                    return nil, false
                }
                scalar_ty := type_scalar(l, inner.scalar)
                for i in 0 ..< int(rows) {
                    comps: [4]u8
                    comps[0] = u8(i)
                    lane := ir.add_expression(l.module, ir.Expression {
                        kind = ir.Expr_Swizzle{base = base_expr, components = comps, size = 1},
                        ty = scalar_ty,
                        span = arg_expr.span,
                    })
                    append(&out, value_runtime(scalar_ty, lane))
                }
            }
        case:
            report(l, arg_expr.span, "invalid-constructor", "invalid matrix constructor argument")
            return nil, false
        }
    }
    count := int(cols) * int(rows)
    if len(out) != count {
        report(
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

construct_matrix_explicit :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
    cols, rows: u8,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    _, _, kind, target_ok := matrix_info(l, target)
    if !target_ok {
        report(l, span, "internal-error", "internal error: invalid matrix constructor target")
        return {}, false
    }
    if len(args) == 0 {
        return zero_value_for(target), true
    }
    // Matrix conversion constructor: converts a matrix of the same dimensions
    // to the target element type (or is the identity when the types match).
    if len(args) == 1 {
        arg_val, aok := eval_expr_hint(l, args[0], target)
        if !aok {
            return {}, false
        }
        if !value_is_void(arg_val) && arg_val.ty.abstract == .None {
            if arg_mat, is_mat := ir.type_get(l.module, arg_val.ty.ty).inner.(ir.Matrix_Type);
               is_mat {
                if arg_mat.columns != cols || arg_mat.rows != rows {
                    report(
                        l,
                        args[0].span,
                        "invalid-constructor",
                        "matrix constructor argument has the wrong shape",
                    )
                    return {}, false
                }
                if arg_mat.scalar == kind {
                    result := arg_val
                    result.ty = VType {
                        ty = target,
                    }
                    return result, true
                }
                if arg_val.is_const {
                    leaves, lok := const_leaves(l, arg_val.ty.ty, arg_val.const_val)
                    if !lok || len(leaves) != int(cols) * int(rows) {
                        report(
                            l,
                            args[0].span,
                            "internal-error",
                            "internal error: invalid matrix constant",
                        )
                        return {}, false
                    }
                    out := make([]ir.Const_Value, len(leaves))
                    for leaf, i in leaves {
                        converted, cok := explicit_scalar_convert(
                            l,
                            leaf,
                            arg_mat.scalar,
                            kind,
                            span,
                        )
                        if !cok {
                            return {}, false
                        }
                        out[i] = ir.Const_Scalar{converted}
                    }
                    return value_const(target, ir.Const_Composite{components = out}), true
                }
                arg_expr, eok := ensure_expr(l, &arg_val, args[0].span)
                if !eok {
                    return {}, false
                }
                converted_expr := ir.add_expression(l.module, ir.Expression {
                        kind = ir.Expr_As{expr = arg_expr},
                        ty = target,
                        span = span,
                    })
                return value_runtime(target, converted_expr), true
            }
        }
    }
    components, comp_ok := collect_matrix_components(
        l,
        args,
        cols,
        rows,
        type_vector(l, rows, kind),
        span,
    )
    if !comp_ok {
        return {}, false
    }
    return lower_vector_components_common(l, target, kind, components, span)
}

construct_matrix_inferred :: proc(
    l: ^Lower,
    cols, rows: u8,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if len(args) == 0 {
        report(l, span, "invalid-constructor", "cannot infer a matrix type with no arguments")
        return {}, false
    }
    // A single matrix argument is an inferred conversion constructor.
    if len(args) == 1 {
        arg_val, aok := eval_expr_hint(l, args[0], INVALID_TYPE)
        if !aok {
            return {}, false
        }
        if !value_is_void(arg_val) && arg_val.ty.abstract == .None {
            if inner, is_mat := ir.type_get(l.module, arg_val.ty.ty).inner.(ir.Matrix_Type);
               is_mat {
                if inner.columns != cols || inner.rows != rows {
                    report(
                        l,
                        args[0].span,
                        "invalid-constructor",
                        "matrix constructor argument has the wrong shape",
                    )
                    return {}, false
                }
                target := type_matrix(l, cols, rows, inner.scalar)
                result := arg_val
                result.ty = VType {
                    ty = target,
                }
                return result, true
            }
        }
    }
    comps: [dynamic]Value
    comps.allocator = l.module.allocator

    for arg_expr in args {
        val, vok := eval_expr(l, arg_expr)
        if !vok {
            return {}, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return {}, false
        }
        if val.ty.abstract != .None {
            default_shape := ir.type_get(l.module, val.ty.ty).inner
            #partial switch inner in default_shape {
            case ir.Scalar_Type:
                append(&comps, val)
            case ir.Vector_Type:
                if inner.size != rows {
                    report(
                        l,
                        arg_expr.span,
                        "invalid-constructor",
                        "matrix column vector has the wrong size",
                    )
                    return {}, false
                }
                leaves, lok := const_leaves(l, val.ty.ty, val.const_val)
                if !lok || len(leaves) != int(rows) {
                    report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid abstract vector",
                    )
                    return {}, false
                }
                scalar_shape := type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&comps, Value {
                        ty = VType{ty = scalar_shape, abstract = val.ty.abstract},
                        is_const = true,
                        const_val = ir.Const_Scalar{leaf},
                    })
                }
            case:
                report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "invalid abstract argument in matrix constructor",
                )
                return {}, false
            }
            continue
        }
        arg_type := ir.type_get(l.module, val.ty.ty).inner
        #partial switch inner in arg_type {
        case ir.Scalar_Type:
            append(&comps, val)
        case ir.Vector_Type:
            if inner.size != rows {
                report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "matrix column vector has the wrong size",
                )
                return {}, false
            }
            if val.is_const {
                leaves, lok := const_leaves(l, val.ty.ty, val.const_val)
                if !lok || len(leaves) != int(rows) {
                    report(
                        l,
                        arg_expr.span,
                        "internal-error",
                        "internal error: invalid vector constant",
                    )
                    return {}, false
                }
                scalar_ty := type_scalar(l, inner.scalar)
                for leaf in leaves {
                    append(&comps, value_const(scalar_ty, ir.Const_Scalar{leaf}))
                }
            } else {
                base_expr, eok := ensure_expr(l, &val, arg_expr.span)
                if !eok {
                    return {}, false
                }
                scalar_ty := type_scalar(l, inner.scalar)
                for i in 0 ..< int(rows) {
                    lanes: [4]u8
                    lanes[0] = u8(i)
                    lane := ir.add_expression(l.module, ir.Expression {
                        kind = ir.Expr_Swizzle{base = base_expr, components = lanes, size = 1},
                        ty = scalar_ty,
                        span = arg_expr.span,
                    })
                    append(&comps, value_runtime(scalar_ty, lane))
                }
            }
        case ir.Matrix_Type:
            if inner.columns != cols || inner.rows != rows || len(args) != 1 {
                report(
                    l,
                    arg_expr.span,
                    "invalid-constructor",
                    "matrix constructor argument has the wrong shape",
                )
                return {}, false
            }
            leaves, lok := const_leaves(l, val.ty.ty, val.const_val)
            if !lok {
                report(
                    l,
                    arg_expr.span,
                    "unsupported",
                    "non-constant matrix conversion in an inferred matrix constructor is not supported yet",
                )
                return {}, false
            }
            scalar_ty := type_scalar(l, inner.scalar)
            for leaf in leaves {
                append(&comps, value_const(scalar_ty, ir.Const_Scalar{leaf}))
            }
        case:
            report(l, arg_expr.span, "invalid-constructor", "invalid matrix constructor argument")
            return {}, false
        }
    }

    count := int(cols) * int(rows)
    if len(comps) != count {
        report(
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
        leaves := make([]ir.Const_Value, count)
        for comp, i in comps {
            scalar, is_scalar := comp.const_val.(ir.Const_Scalar)
            if !is_scalar {
                return {}, false
            }
            if comp.ty.abstract == .Int {
                iv, iok := scalar.value.(i64)
                if !iok {
                    return {}, false
                }
                leaves[i] = ir.Const_Scalar{f64(iv)}
            } else {
                leaves[i] = ir.Const_Scalar{scalar.value}
            }
        }
        default_ty := type_matrix(l, cols, rows, .F32)
        return Value {
                ty = VType{ty = default_ty, abstract = .Float},
                is_const = true,
                const_val = ir.Const_Composite{components = leaves},
            }, true
    }

    element_kind: ir.Scalar_Kind
    have_kind := false
    for comp in comps {
        if comp.ty.abstract == .None {
            kind, kind_ok := type_scalar_kind(l, comp.ty.ty)
            if !kind_ok || !ir.scalar_kind_is_float(kind) {
                report(l, span, "invalid-constructor", "matrix elements must be floating-point")
                return {}, false
            }
            if !have_kind {
                element_kind = kind
                have_kind = true
            } else if kind != element_kind {
                report(l, span, "invalid-constructor", "matrix components must have the same type")
                return {}, false
            }
        }
    }
    target := type_matrix(l, cols, rows, element_kind)
    return lower_vector_components_common(l, target, element_kind, comps[:], span)
}

// -----------------------------------------------------------------------------
// Arrays and structs
// -----------------------------------------------------------------------------

construct_array_explicit :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    t := ir.type_get(l.module, target)
    arr, is_arr := t.inner.(ir.Array_Type)
    if !is_arr {
        report(l, span, "internal-error", "internal error: invalid array constructor target")
        return {}, false
    }
    if !type_constructible(l, arr.base) {
        report(l, span, "invalid-constructor", "array element type is not constructible")
        return {}, false
    }
    final_target := target
    if len(args) == 0 {
        if _, fixed := arr.size.(ir.Array_Const); !fixed {
            report(
                l,
                span,
                "invalid-constructor",
                "cannot create a zero value of an array without a fixed size",
            )
            return {}, false
        }
        return zero_value_for(final_target), true
    }
    if _, override_size := arr.size.(ir.Array_Override); override_size {
        report(
            l,
            span,
            "invalid-constructor",
            "cannot construct an array whose size is an override",
        )
        return {}, false
    }
    if _, dynamic_size := arr.size.(ir.Array_Dynamic); dynamic_size {
        final_target = type_array(l, arr.base, ir.Array_Const{count = u32(len(args))})
    } else if size, has_size := arr.size.(ir.Array_Const); has_size {
        if int(size.count) != len(args) {
            report(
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

    comps: [dynamic]Value
    comps.allocator = l.module.allocator
    for arg_expr in args {
        val, vok := eval_expr_hint(l, arg_expr, arr.base)
        if !vok {
            return {}, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return {}, false
        }
        coerced, cok := coerce_value(l, val, arr.base, arg_expr.span)
        if !cok {
            return {}, false
        }
        append(&comps, coerced)
    }
    return build_array_value(l, final_target, comps[:], span)
}

@(private = "file")
build_array_value :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
    comps: []Value,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    all_const := true
    for comp in comps {
        if !comp.is_const {
            all_const = false
            break
        }
    }
    if all_const {
        consts := make([]ir.Const_Value, len(comps))
        for comp, i in comps {
            consts[i] = comp.const_val
        }
        return value_const(target, ir.Const_Composite{components = consts}), true
    }
    exprs := make([]ir.Expr_Handle, len(comps))
    for comp, i in comps {
        val := comp
        expr_ok: bool
        exprs[i], expr_ok = ensure_expr(l, &val, span)
        if !expr_ok {
            return {}, false
        }
    }
    compose := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Compose{components = exprs},
        ty = target,
        span = span,
    })
    return value_runtime(target, compose), true
}

construct_array_inferred :: proc(l: ^Lower, args: []^wgsl.Expr, span: d.Span) -> (Value, bool) {
    if len(args) == 0 {
        report(l, span, "invalid-constructor", "cannot infer an array type with no arguments")
        return {}, false
    }
    vals: [dynamic]Value
    vals.allocator = l.module.allocator
    for arg_expr in args {
        val, vok := eval_expr(l, arg_expr)
        if !vok {
            return {}, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return {}, false
        }
        append(&vals, val)
    }

    // Determine the element type.
    element_ty: ir.Type_Handle = INVALID_TYPE
    has_concrete := false
    for val in vals {
        if val.ty.abstract != .None {
            continue
        }
        if !has_concrete {
            element_ty = val.ty.ty
            has_concrete = true
        } else if val.ty.ty != element_ty {
            report(l, span, "invalid-constructor", "array elements must have the same type")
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
        common_abstract: Abstract_Kind = has_float ? .Float : .Int
        for val, i in vals {
            v := val
            if has_float && v.ty.abstract == .Int {
                converted, cok := abstract_int_to_float(l, v, args[i].span)
                if !cok {
                    return {}, false
                }
                v = converted
            }
            if v.ty.abstract != common_abstract {
                report(l, span, "invalid-constructor", "array elements must have numeric types")
                return {}, false
            }
            vals[i] = v
            if element_ty == INVALID_TYPE {
                element_ty = v.ty.ty
            } else if v.ty.ty != element_ty {
                report(l, span, "invalid-constructor", "array elements must have the same type")
                return {}, false
            }
        }
        target_ty := type_array(l, element_ty, ir.Array_Const{count = u32(len(vals))})
        comps := make([]ir.Const_Value, len(vals))
        for val, i in vals {
            comps[i] = val.const_val
        }
        return Value {
                ty = VType{ty = target_ty, abstract = common_abstract},
                is_const = true,
                const_val = ir.Const_Composite{components = comps},
            }, true
    } else {
        for val, i in vals {
            if val.ty.abstract != .None {
                converted, cok := coerce_value(l, val, element_ty, args[i].span)
                if !cok {
                    return {}, false
                }
                vals[i] = converted
            }
        }
    }

    target := type_array(l, element_ty, ir.Array_Const{count = u32(len(vals))})
    return build_array_value(l, target, vals[:], span)
}

construct_struct :: proc(
    l: ^Lower,
    target: ir.Type_Handle,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    t := ir.type_get(l.module, target)
    st, is_struct := t.inner.(ir.Struct_Type)
    if !is_struct {
        report(l, span, "internal-error", "internal error: invalid struct constructor target")
        return {}, false
    }
    if !type_constructible(l, target) {
        report(l, span, "invalid-constructor", "struct type is not constructible")
        return {}, false
    }
    if len(args) == 0 {
        return zero_value_for(target), true
    }
    if len(args) != len(st.members) {
        report(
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
    comps: [dynamic]Value
    comps.allocator = l.module.allocator
    for arg_expr, i in args {
        val, vok := eval_expr(l, arg_expr)
        if !vok {
            return {}, false
        }
        if value_is_void(val) {
            report(
                l,
                arg_expr.span,
                "invalid-constructor",
                "cannot use a void expression in a constructor",
            )
            return {}, false
        }
        coerced, cok := coerce_value(l, val, st.members[i].ty, arg_expr.span)
        if !cok {
            return {}, false
        }
        append(&comps, coerced)
    }
    return build_array_value(l, target, comps[:], span)
}
