package lower

import "core:math"

import d "../diag"
import ir "../ir"

// -----------------------------------------------------------------------------
// Value helpers
// -----------------------------------------------------------------------------

const_of_value :: proc(l: ^Lower, val: ^Value) -> ir.Const_Value {
    _ = l
    return val.const_val
}

zero_scalar_value :: proc(kind: ir.Scalar_Kind) -> ir.Scalar_Value {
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

// Expands a symbolic Const_Zero into a concrete zero value of type `ty`.
const_expand_zero :: proc(l: ^Lower, ty: ir.Type_Handle, value: ir.Const_Value) -> ir.Const_Value {
    _, is_zero := value.(ir.Const_Zero)
    if !is_zero {
        return value
    }
    t := ir.type_get(l.module, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return ir.Const_Scalar{zero_scalar_value(inner.kind)}
    case ir.Vector_Type:
        comps := make([]ir.Const_Value, int(inner.size))
        for i in 0 ..< int(inner.size) {
            comps[i] = ir.Const_Scalar{zero_scalar_value(inner.scalar)}
        }
        return ir.Const_Composite{components = comps}
    case ir.Matrix_Type:
        count := int(inner.columns) * int(inner.rows)
        comps := make([]ir.Const_Value, count)
        for i in 0 ..< count {
            comps[i] = ir.Const_Scalar{zero_scalar_value(inner.scalar)}
        }
        return ir.Const_Composite{components = comps}
    case ir.Array_Type:
        #partial switch size in inner.size {
        case ir.Array_Const:
            comps := make([]ir.Const_Value, int(size.count))
            zero_elem := const_expand_zero(l, inner.base, ir.Const_Zero{})
            for i in 0 ..< int(size.count) {
                comps[i] = zero_elem
            }
            return ir.Const_Composite{components = comps}
        }
        return ir.Const_Zero{}
    case ir.Struct_Type:
        comps := make([]ir.Const_Value, len(inner.members))
        for member, i in inner.members {
            comps[i] = const_expand_zero(l, member.ty, ir.Const_Zero{})
        }
        return ir.Const_Composite{components = comps}
    }
    return value
}

// Materializes a concrete constant value into an IR expression.
emit_const_expr :: proc(
    l: ^Lower,
    ty: ir.Type_Handle,
    value: ir.Const_Value,
    span: d.Span,
) -> ir.Expr_Handle {
    expanded := const_expand_zero(l, ty, value)
    if scalar, is_scalar := expanded.(ir.Const_Scalar); is_scalar {
        return ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Literal{value = scalar.value},
            ty = ty,
            span = span,
        })
    }
    c := ir.add_constant(l.module, ir.Constant{ty = ty, value = expanded, span = span})
    return ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Constant{constant = c},
        ty = ty,
        span = span,
    })
}

// Returns an expression handle for a value, materializing abstract constants
// with their default concrete type and emitting literal/constant expressions.
ensure_expr :: proc(l: ^Lower, val: ^Value, span: d.Span) -> (ir.Expr_Handle, bool) {
    if val.has_expr {
        return val.expr, true
    }
    if val.ty.abstract != .None {
        materialized, ok := materialize_default(l, val^, span)
        if !ok {
            return INVALID_EXPR, false
        }
        val^ = materialized
        if val.has_expr {
            return val.expr, true
        }
    }
    if !val.is_const {
        report(
            l,
            span,
            "internal-error",
            "internal error: value has neither an expression nor a constant",
        )
        return INVALID_EXPR, false
    }
    expr := emit_const_expr(l, val.ty.ty, val.const_val, span)
    val.expr = expr
    val.has_expr = true
    return expr, true
}

// Returns true if a and b are numeric shapes that can be converted implicitly
// by materializing abstract scalars/vectors/matrices.
shape_compatible :: proc(l: ^Lower, a, b: ir.Type_Handle) -> bool {
    if a == b {
        return true
    }
    if a == INVALID_TYPE || b == INVALID_TYPE {
        return false
    }
    ta := ir.type_get(l.module, a)
    tb := ir.type_get(l.module, b)
    #partial switch ia in ta.inner {
    case ir.Scalar_Type:
        ib, ok := tb.inner.(ir.Scalar_Type)
        return ok && ia.kind != .Bool && ib.kind != .Bool
    case ir.Vector_Type:
        ib, ok := tb.inner.(ir.Vector_Type)
        return ok && ia.size == ib.size && ia.scalar != .Bool && ib.scalar != .Bool
    case ir.Matrix_Type:
        ib, ok := tb.inner.(ir.Matrix_Type)
        return(
            ok &&
            ia.columns == ib.columns &&
            ia.rows == ib.rows &&
            ir.scalar_kind_is_float(ia.scalar) &&
            ir.scalar_kind_is_float(ib.scalar) \
        )
    case ir.Array_Type:
        ib, ok := tb.inner.(ir.Array_Type)
        if !ok {
            return false
        }
        ia_size, ia_const := ia.size.(ir.Array_Const)
        ib_size, ib_const := ib.size.(ir.Array_Const)
        if ia_const != ib_const {
            return false
        }
        if ia_const && ia_size.count != ib_size.count {
            return false
        }
        return shape_compatible(l, ia.base, ib.base)
    }
    return false
}

// Converts an abstract scalar leaf to a concrete scalar kind.
convert_abstract_leaf :: proc(
    l: ^Lower,
    leaf: ir.Scalar_Value,
    abstract: Abstract_Kind,
    target: ir.Scalar_Kind,
    span: d.Span,
) -> (
    ir.Scalar_Value,
    bool,
) {
    switch abstract {
    case .Int:
        value, is_i64 := leaf.(i64)
        if !is_i64 {
            report(l, span, "invalid-conversion", "internal error: expected abstract integer")
            return nil, false
        }
        switch target {
        case .I32:
            if value < i64(min(i32)) || value > i64(max(i32)) {
                report(
                    l,
                    span,
                    "out-of-range",
                    "integer value %d cannot be represented as i32",
                    value,
                )
                return nil, false
            }
            return i32(value), true
        case .U32:
            if value < 0 || value > i64(max(u32)) {
                report(
                    l,
                    span,
                    "out-of-range",
                    "integer value %d cannot be represented as u32",
                    value,
                )
                return nil, false
            }
            return u32(value), true
        case .I64:
            return value, true
        case .U64:
            if value < 0 {
                report(l, span, "out-of-range", "negative value cannot be represented as u64")
                return nil, false
            }
            return u64(value), true
        case .F32:
            return f32(value), true
        case .F16:
            if abs(f64(value)) >= 65520.0 {
                report(
                    l,
                    span,
                    "out-of-range",
                    "integer value %d cannot be represented as f16",
                    value,
                )
                return nil, false
            }
            return f16(value), true
        case .F64:
            return f64(value), true
        case .Bool:
            report(l, span, "invalid-conversion", "cannot convert integer to bool")
            return nil, false
        }
    case .Float:
        value, is_f64 := leaf.(f64)
        if !is_f64 {
            report(l, span, "invalid-conversion", "internal error: expected abstract float")
            return nil, false
        }
        #partial switch target {
        case .F32:
            // Values up to the rounding overflow threshold (2^128 - 2^103)
            // round to the largest finite f32.
            if abs(value) >= 3.4028235677973366e38 {
                report(
                    l,
                    span,
                    "out-of-range",
                    "floating-point value cannot be represented as f32",
                )
                return nil, false
            }
            return f32(value), true
        case .F16:
            // Values below the 65504/65536 midpoint round to 65504.
            if abs(value) >= 65520.0 {
                report(
                    l,
                    span,
                    "out-of-range",
                    "floating-point value cannot be represented as f16",
                )
                return nil, false
            }
            return f16(value), true
        case .F64:
            return value, true
        case:
            report(
                l,
                span,
                "invalid-conversion",
                "cannot implicitly convert an abstract float to %s",
                ir.scalar_kind_name(target),
            )
            return nil, false
        }
    case .None:
        return leaf, true
    }
    return nil, false
}

@(private = "file")
scalar_value_matches_kind :: proc(value: ir.Scalar_Value, kind: ir.Scalar_Kind) -> bool {
    #partial switch kind {
    case .Bool:
        _, ok := value.(bool)
        return ok
    case .I32:
        _, ok := value.(i32)
        return ok
    case .U32:
        _, ok := value.(u32)
        return ok
    case .F32:
        _, ok := value.(f32)
        return ok
    case .F16:
        _, ok := value.(f16)
        return ok
    case .I64:
        _, ok := value.(i64)
        return ok
    case .U64:
        _, ok := value.(u64)
        return ok
    case .F64:
        _, ok := value.(f64)
        return ok
    }
    return false
}

@(private = "file")
convert_abstract_scalar_leaf :: proc(
    l: ^Lower,
    leaf: ir.Scalar_Value,
    abstract: Abstract_Kind,
    target: ir.Scalar_Kind,
    span: d.Span,
) -> (
    ir.Scalar_Value,
    bool,
) {
    // Composite values can carry abstract numeric fields alongside already
    // concrete fields (for example the integer exponent in a frexp result).
    if scalar_value_matches_kind(leaf, target) {
        return leaf, true
    }
    return convert_abstract_leaf(l, leaf, abstract, target, span)
}

const_convert_abstract :: proc(
    l: ^Lower,
    value: ir.Const_Value,
    abstract: Abstract_Kind,
    shape_ty: ir.Type_Handle,
    target_ty: ir.Type_Handle,
    span: d.Span,
) -> (
    ir.Const_Value,
    bool,
) {
    // Zero values convert to the target's zero value regardless of the
    // abstract numeric kind.
    if _, is_zero := value.(ir.Const_Zero); is_zero {
        return ir.Const_Zero{}, true
    }

    target := ir.type_get(l.module, target_ty)
    shape := ir.type_get(l.module, shape_ty)
    #partial switch tinner in target.inner {
    case ir.Scalar_Type:
        if _, shape_ok := shape.inner.(ir.Scalar_Type); !shape_ok {
            report(l, span, "type-mismatch", "cannot convert composite value to scalar type")
            return ir.Const_Zero{}, false
        }
        source := const_expand_zero(l, target_ty, value)
        scalar, is_scalar := source.(ir.Const_Scalar)
        if !is_scalar {
            report(l, span, "type-mismatch", "invalid scalar constant")
            return ir.Const_Zero{}, false
        }
        converted, ok := convert_abstract_scalar_leaf(l, scalar.value, abstract, tinner.kind, span)
        if !ok {
            return ir.Const_Zero{}, false
        }
        return ir.Const_Scalar{converted}, true

    case ir.Vector_Type:
        shape_vec, shape_ok := shape.inner.(ir.Vector_Type)
        if !shape_ok || shape_vec.size != tinner.size {
            report(l, span, "type-mismatch", "value shape does not match target vector type")
            return ir.Const_Zero{}, false
        }
        comps, count_ok := const_value_components(value)
        if !count_ok || len(comps) != int(tinner.size) {
            report(l, span, "type-mismatch", "invalid vector constant")
            return ir.Const_Zero{}, false
        }
        out := make([]ir.Const_Value, len(comps))
        for comp, i in comps {
            scalar, is_scalar := comp.(ir.Const_Scalar)
            if !is_scalar {
                report(l, span, "type-mismatch", "invalid vector component")
                return ir.Const_Zero{}, false
            }
            converted, ok := convert_abstract_scalar_leaf(
                l,
                scalar.value,
                abstract,
                tinner.scalar,
                span,
            )
            if !ok {
                return ir.Const_Zero{}, false
            }
            out[i] = ir.Const_Scalar{converted}
        }
        return ir.Const_Composite{components = out}, true

    case ir.Matrix_Type:
        shape_mat, shape_ok := shape.inner.(ir.Matrix_Type)
        if !shape_ok || shape_mat.columns != tinner.columns || shape_mat.rows != tinner.rows {
            report(l, span, "type-mismatch", "value shape does not match target matrix type")
            return ir.Const_Zero{}, false
        }
        count := int(tinner.columns) * int(tinner.rows)
        comps, count_ok := const_value_components(value)
        if !count_ok || len(comps) != count {
            report(l, span, "type-mismatch", "invalid matrix constant")
            return ir.Const_Zero{}, false
        }
        out := make([]ir.Const_Value, count)
        for comp, i in comps {
            scalar, is_scalar := comp.(ir.Const_Scalar)
            if !is_scalar {
                report(l, span, "type-mismatch", "invalid matrix component")
                return ir.Const_Zero{}, false
            }
            converted, ok := convert_abstract_scalar_leaf(
                l,
                scalar.value,
                abstract,
                tinner.scalar,
                span,
            )
            if !ok {
                return ir.Const_Zero{}, false
            }
            out[i] = ir.Const_Scalar{converted}
        }
        return ir.Const_Composite{components = out}, true

    case ir.Array_Type:
        shape_arr, shape_ok := shape.inner.(ir.Array_Type)
        if !shape_ok {
            report(l, span, "type-mismatch", "value shape does not match target array type")
            return ir.Const_Zero{}, false
        }
        shape_size, shape_const := shape_arr.size.(ir.Array_Const)
        target_size, target_const := tinner.size.(ir.Array_Const)
        if shape_const != target_const {
            report(l, span, "type-mismatch", "array kind does not match target array type")
            return ir.Const_Zero{}, false
        }
        if shape_const && target_const && shape_size.count != target_size.count {
            report(l, span, "type-mismatch", "array length does not match target array type")
            return ir.Const_Zero{}, false
        }
        comps, is_comp := value.(ir.Const_Composite)
        if !is_comp {
            report(l, span, "type-mismatch", "invalid array constant")
            return ir.Const_Zero{}, false
        }
        out := make([]ir.Const_Value, len(comps.components))
        for comp, i in comps.components {
            converted, ok := const_convert_abstract(
                l,
                comp,
                abstract,
                shape_arr.base,
                tinner.base,
                span,
            )
            if !ok {
                return ir.Const_Zero{}, false
            }
            out[i] = converted
        }
        return ir.Const_Composite{components = out}, true

    case ir.Struct_Type:
        shape_st, shape_ok := shape.inner.(ir.Struct_Type)
        if !shape_ok || len(shape_st.members) != len(tinner.members) {
            report(l, span, "type-mismatch", "value shape does not match target struct type")
            return ir.Const_Zero{}, false
        }
        comps, is_comp := value.(ir.Const_Composite)
        if !is_comp {
            report(l, span, "type-mismatch", "invalid struct constant")
            return ir.Const_Zero{}, false
        }
        if len(comps.components) != len(tinner.members) {
            report(l, span, "type-mismatch", "invalid struct constant")
            return ir.Const_Zero{}, false
        }
        out := make([]ir.Const_Value, len(tinner.members))
        for i in 0 ..< len(tinner.members) {
            converted, ok := const_convert_abstract(
                l,
                comps.components[i],
                abstract,
                shape_st.members[i].ty,
                tinner.members[i].ty,
                span,
            )
            if !ok {
                return ir.Const_Zero{}, false
            }
            out[i] = converted
        }
        return ir.Const_Composite{components = out}, true
    }
    report(l, span, "type-mismatch", "cannot materialize an abstract value to this target type")
    return ir.Const_Zero{}, false
}

@(private = "file")
const_value_components :: proc(value: ir.Const_Value) -> ([]ir.Const_Value, bool) {
    if comp, is_comp := value.(ir.Const_Composite); is_comp {
        return comp.components, true
    }
    return nil, false
}

// Converts an abstract value to its default concrete type (i32/f32 shapes).
materialize_default :: proc(l: ^Lower, val: Value, span: d.Span) -> (Value, bool) {
    if val.ty.abstract == .None {
        return val, true
    }
    if !val.is_const {
        report(l, span, "internal-error", "internal error: abstract value without constant")
        return {}, false
    }
    target := val.ty.ty
    converted, ok := const_convert_abstract(
        l,
        val.const_val,
        val.ty.abstract,
        target,
        target,
        span,
    )
    if !ok {
        return {}, false
    }
    result := Value {
        ty = VType{ty = target},
        is_const = true,
        const_expr = val.const_expr,
        const_val = converted,
    }
    return result, true
}

// Attempts to materialize an abstract constant with its default concrete
// type without emitting diagnostics. Abstract integers fall back to u32 when
// the value does not fit i32; abstract floats that cannot round to a finite
// f32 have no default representation and fail.
materialize_abstract_default_silent :: proc(l: ^Lower, val: Value) -> (Value, bool) {
    if val.ty.abstract == .None {
        return val, true
    }
    if !val.is_const {
        return {}, false
    }
    target_kind: ir.Scalar_Kind
    if val.ty.abstract == .Float {
        target_kind = .F32
    } else {
        target_kind = .I32
    }

    leaves: []ir.Scalar_Value
    if _, is_zero := val.const_val.(ir.Const_Zero); !is_zero {
        leaves_ok: bool
        leaves, leaves_ok = const_leaves(l, val.ty.ty, val.const_val)
        if !leaves_ok || len(leaves) == 0 {
            return {}, false
        }
        if val.ty.abstract == .Float {
            for leaf in leaves {
                f, is_f64 := leaf.(f64)
                if !is_f64 || abs(f) >= 3.4028235677973366e38 {
                    return {}, false
                }
            }
        } else {
            fits_i32 := true
            fits_u32 := true
            for leaf in leaves {
                v, is_i64 := leaf.(i64)
                if !is_i64 {
                    return {}, false
                }
                if v < i64(min(i32)) || v > i64(max(i32)) {
                    fits_i32 = false
                }
                if v < 0 || v > i64(max(u32)) {
                    fits_u32 = false
                }
            }
            if !fits_i32 {
                if !fits_u32 {
                    return {}, false
                }
                target_kind = .U32
            }
        }
    }

    target_shape := replace_scalar_kind_shape(l, val.ty.ty, target_kind)
    if target_shape == INVALID_TYPE {
        return {}, false
    }
    if _, is_zero := val.const_val.(ir.Const_Zero); is_zero {
        return Value {
                ty = VType{ty = target_shape},
                is_const = true,
                const_expr = val.const_expr,
                const_val = ir.Const_Zero{},
            }, true
    }

    converted, converted_ok := convert_abstract_const_shape(
        l,
        val.const_val,
        val.ty.ty,
        val.ty.abstract,
        target_kind,
    )
    if !converted_ok {
        return {}, false
    }
    return Value {
            ty = VType{ty = target_shape},
            is_const = true,
            const_expr = val.const_expr,
            const_val = converted,
        }, true
}

@(private = "file")
convert_abstract_const_shape :: proc(
    l: ^Lower,
    value: ir.Const_Value,
    shape_ty: ir.Type_Handle,
    abstract: Abstract_Kind,
    target_kind: ir.Scalar_Kind,
) -> (
    ir.Const_Value,
    bool,
) {
    shape := ir.type_get(l.module, shape_ty)
    #partial switch inner in shape.inner {
    case ir.Scalar_Type:
        scalar, ok := value.(ir.Const_Scalar)
        if !ok {
            return {}, false
        }
        return convert_abstract_scalar_leaf_silent(scalar.value, abstract, target_kind)
    case ir.Vector_Type, ir.Matrix_Type:
        comps, ok := value.(ir.Const_Composite)
        if !ok {
            return {}, false
        }
        out := make([]ir.Const_Value, len(comps.components))
        for comp, i in comps.components {
            scalar, is_scalar := comp.(ir.Const_Scalar)
            if !is_scalar {
                return {}, false
            }
            conv, conv_ok := convert_abstract_scalar_leaf_silent(
                scalar.value,
                abstract,
                target_kind,
            )
            if !conv_ok {
                return {}, false
            }
            out[i] = conv
        }
        return ir.Const_Composite{components = out}, true
    case ir.Array_Type:
        if _, is_zero := value.(ir.Const_Zero); is_zero {
            return value, true
        }
        comps, ok := value.(ir.Const_Composite)
        if !ok {
            return {}, false
        }
        out := make([]ir.Const_Value, len(comps.components))
        for comp, i in comps.components {
            conv, conv_ok := convert_abstract_const_shape(
                l,
                comp,
                inner.base,
                abstract,
                target_kind,
            )
            if !conv_ok {
                return {}, false
            }
            out[i] = conv
        }
        return ir.Const_Composite{components = out}, true
    }
    return {}, false
}

@(private = "file")
convert_abstract_scalar_leaf_silent :: proc(
    value: ir.Scalar_Value,
    abstract: Abstract_Kind,
    target_kind: ir.Scalar_Kind,
) -> (
    ir.Const_Value,
    bool,
) {
    switch abstract {
    case .Float:
        f, ok := value.(f64)
        if !ok {
            return {}, false
        }
        #partial switch target_kind {
        case .F32:
            return ir.Const_Scalar{f32(f)}, true
        case .F64:
            return ir.Const_Scalar{f}, true
        }
    case .Int:
        v, ok := value.(i64)
        if !ok {
            return {}, false
        }
        #partial switch target_kind {
        case .I32:
            return ir.Const_Scalar{i32(v)}, true
        case .U32:
            return ir.Const_Scalar{u32(v)}, true
        case .I64:
            return ir.Const_Scalar{v}, true
        }
    case .None:
    }
    return {}, false
}

replace_scalar_kind_shape :: proc(
    l: ^Lower,
    ty: ir.Type_Handle,
    kind: ir.Scalar_Kind,
) -> ir.Type_Handle {
    if ty == INVALID_TYPE {
        return INVALID_TYPE
    }
    t := ir.type_get(l.module, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return type_scalar(l, kind)
    case ir.Vector_Type:
        return type_vector(l, inner.size, kind)
    case ir.Matrix_Type:
        return type_matrix(l, inner.columns, inner.rows, kind)
    case ir.Array_Type:
        base := replace_scalar_kind_shape(l, inner.base, kind)
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        return type_array(l, base, inner.size)
    }
    return INVALID_TYPE
}

// Converts `val` to `target_ty`, materializing abstract values when allowed.
coerce_value :: proc(
    l: ^Lower,
    val: Value,
    target_ty: ir.Type_Handle,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if target_ty == INVALID_TYPE {
        return {}, false
    }
    if val.ty.abstract != .None {
        if !shape_compatible(l, val.ty.ty, target_ty) {
            report(
                l,
                span,
                "type-mismatch",
                "cannot convert value of type %s to %s",
                ir.type_name(l.module, val.ty.ty),
                ir.type_name(l.module, target_ty),
            )
            return {}, false
        }
        if !val.is_const {
            report(l, span, "internal-error", "internal error: abstract runtime value")
            return {}, false
        }
        converted, ok := const_convert_abstract(
            l,
            val.const_val,
            val.ty.abstract,
            val.ty.ty,
            target_ty,
            span,
        )
        if !ok {
            return {}, false
        }
        return Value {
                ty = VType{ty = target_ty},
                is_const = true,
                const_expr = val.const_expr,
                const_val = converted,
            }, true
    }
    if val.ty.ty == target_ty {
        return val, true
    }
    report(
        l,
        span,
        "type-mismatch",
        "type mismatch: expected %s, found %s",
        ir.type_name(l.module, target_ty),
        ir.type_name(l.module, val.ty.ty),
    )
    return {}, false
}

// Converts abstract values to u32 for array sizes and attribute arguments.
const_abstract_to_u32 :: proc(l: ^Lower, val: ^Value) -> (u32, bool) {
    _ = l
    if !val.is_const {
        return 0, false
    }
    if val.ty.abstract == .Int {
        scalar, is_scalar := val.const_val.(ir.Const_Scalar)
        if !is_scalar {
            return 0, false
        }
        value, is_i64 := scalar.value.(i64)
        if !is_i64 || value < 0 || value > i64(max(u32)) {
            return 0, false
        }
        return u32(value), true
    }
    if val.ty.abstract != .None {
        return 0, false
    }
    scalar, is_scalar := val.const_val.(ir.Const_Scalar)
    if !is_scalar {
        return 0, false
    }
    #partial switch v in scalar.value {
    case u32:
        return v, true
    case i32:
        if v < 0 {
            return 0, false
        }
        return u32(v), true
    case u64:
        if v > u64(max(u32)) {
            return 0, false
        }
        return u32(v), true
    case i64:
        if v < 0 || v > i64(max(u32)) {
            return 0, false
        }
        return u32(v), true
    }
    return 0, false
}

// -----------------------------------------------------------------------------
// Explicit conversions and constant folding
// -----------------------------------------------------------------------------

scalar_value_to_f64 :: proc(v: ir.Scalar_Value) -> (f64, bool) {
    #partial switch x in v {
    case i32:
        return f64(x), true
    case u32:
        return f64(x), true
    case f32:
        return f64(x), true
    case f16:
        return f64(x), true
    case i64:
        return f64(x), true
    case u64:
        return f64(x), true
    case f64:
        return x, true
    }
    return 0, false
}

// Converts a floating-point value to an integer type, truncating toward zero
// and clamping out-of-range values to the largest value representable by both
// the source and destination types. NaN converts to zero.
float_to_int_saturating :: proc(
    value: f64,
    from: ir.Scalar_Kind,
    to: ir.Scalar_Kind,
) -> ir.Scalar_Value {
    if math.is_nan(value) {
        return zero_scalar_value(to)
    }
    dest_lo, dest_hi: f64
    #partial switch to {
    case .I32:
        dest_lo = f64(min(i32))
        dest_hi = f64(max(i32))
    case .U32:
        dest_lo = 0
        dest_hi = f64(max(u32))
    case .I64:
        dest_lo = -9223372036854775808.0
        // Largest f64 strictly below 2^63.
        dest_hi = math.nextafter(f64(9223372036854775808.0), 0.0)
    case .U64:
        dest_lo = 0
        // Largest f64 strictly below 2^64.
        dest_hi = math.nextafter(f64(18446744073709551616.0), 0.0)
    case:
        return zero_scalar_value(to)
    }
    lo := dest_lo
    hi := dest_hi
    #partial switch from {
    case .F16:
        // f16's finite range fits inside every integer destination range
        // except for the unsigned lower bound.
        hi = 65504.0
        lo = to == .U32 || to == .U64 ? 0.0 : -65504.0
    case .F32:
        h := f32(dest_hi)
        if f64(h) > dest_hi {
            h = math.nextafter(h, f32(0))
        }
        hi = f64(h)
    case .F64:
    // dest_lo/dest_hi are already exact for signed bounds.
    case:
        return zero_scalar_value(to)
    }
    clamped := clamp(math.trunc(value), lo, hi)
    #partial switch to {
    case .I32:
        return i32(clamped)
    case .U32:
        return u32(clamped)
    case .I64:
        return i64(clamped)
    case .U64:
        return u64(clamped)
    }
    return zero_scalar_value(to)
}

explicit_scalar_convert :: proc(
    l: ^Lower,
    src: ir.Scalar_Value,
    from: ir.Scalar_Kind,
    to: ir.Scalar_Kind,
    span: d.Span,
) -> (
    ir.Scalar_Value,
    bool,
) {
    if from == .Bool {
        b, is_bool := src.(bool)
        if !is_bool {
            report(l, span, "internal-error", "internal error: boolean conversion operand")
            return nil, false
        }
        switch to {
        case .Bool:
            return b, true
        case .I32, .U32, .I64, .U64:
            one: i64 = b ? 1 : 0
            #partial switch to {
            case .I32:
                return i32(one), true
            case .U32:
                return u32(one), true
            case .I64:
                return one, true
            case .U64:
                return u64(one), true
            }
        case .F32, .F16, .F64:
            one: f64 = b ? 1.0 : 0.0
            #partial switch to {
            case .F32:
                return f32(one), true
            case .F16:
                return f16(one), true
            case .F64:
                return one, true
            }
        }
        return nil, false
    }
    if to == .Bool {
        switch v in src {
        case bool:
            return v, true
        case f32, f16, f64:
            value, _ := scalar_value_to_f64(src)
            return value != 0.0, true
        case i32:
            return v != 0, true
        case u32:
            return v != 0, true
        case i64:
            return v != 0, true
        case u64:
            return v != 0, true
        }
        report(l, span, "invalid-conversion", "unsupported conversion to bool")
        return nil, false
    }
    #partial switch s in src {
    case f32, f16, f64:
        value, _ := scalar_value_to_f64(src)
        #partial switch to {
        case .F32:
            return f32(value), true
        case .F16:
            return f16(value), true
        case .F64:
            return value, true
        case .I32, .U32, .I64, .U64:
            return float_to_int_saturating(value, from, to), true
        }
        _ = s
    case i32:
        #partial switch to {
        case .I32:
            return s, true
        case .U32:
            return u32(s), true
        case .I64:
            return i64(s), true
        case .U64:
            return u64(i64(s)), true
        case .F32:
            return f32(s), true
        case .F16:
            return f16(s), true
        case .F64:
            return f64(s), true
        }
    case u32:
        #partial switch to {
        case .I32:
            return i32(s), true
        case .U32:
            return s, true
        case .I64:
            return i64(s), true
        case .U64:
            return u64(s), true
        case .F32:
            return f32(s), true
        case .F16:
            return f16(s), true
        case .F64:
            return f64(s), true
        }
    case i64:
        #partial switch to {
        case .I32:
            return i32(u32(u64(s))), true
        case .U32:
            return u32(u64(s)), true
        case .I64:
            return s, true
        case .U64:
            return u64(s), true
        case .F32:
            return f32(s), true
        case .F16:
            return f16(s), true
        case .F64:
            return f64(s), true
        }
    case u64:
        #partial switch to {
        case .I32:
            return i32(u32(s)), true
        case .U32:
            return u32(s), true
        case .I64:
            return i64(s), true
        case .U64:
            return s, true
        case .F32:
            return f32(s), true
        case .F16:
            return f16(s), true
        case .F64:
            return f64(s), true
        }
    }
    report(l, span, "invalid-conversion", "unsupported scalar conversion")
    return nil, false
}

// Fold context for scalar operators: `kind` is the concrete result scalar kind
// (or i32/f32 shapes with `abstract` set for abstract operands).
// Whether a mathematical floating-point result is representable in the given
// floating-point type without rounding to infinity/NaN.
const_float_representable :: proc(r: f64, kind: ir.Scalar_Kind, abstract: Abstract_Kind) -> bool {
    if math.is_nan(r) || math.is_inf(r) {
        return false
    }
    if abstract == .Float {
        return true
    }
    #partial switch kind {
    case .F16:
        return abs(r) < 65520.0
    case .F32:
        return abs(r) < 3.4028235677973366e38
    case .F64:
        return true
    }
    return false
}

const_i64_checked :: proc(l: ^Lower, value: i128, span: d.Span) -> (i64, bool) {
    if value < i128(min(i64)) || value > i128(max(i64)) {
        report(l, span, "const-eval", "abstract integer result overflows i64")
        return 0, false
    }
    return i64(value), true
}

scalar_binary_op :: proc(
    l: ^Lower,
    op: ir.Binary_Op,
    lhs: ir.Scalar_Value,
    rhs: ir.Scalar_Value,
    kind: ir.Scalar_Kind,
    abstract: Abstract_Kind,
    span: d.Span,
) -> (
    ir.Scalar_Value,
    bool,
) {
    // Abstract arithmetic is performed in i64/f64.
    if abstract == .Int {
        a, a_ok := scalar_numeric_to_i64(lhs)
        if !a_ok {
            report(l, span, "internal-error", "internal error: abstract integer operand")
            return nil, false
        }
        if op == .Shift_Left || op == .Shift_Right {
            shift: u64
            shift_ok := false
            if b_u32, is_u32 := rhs.(u32); is_u32 {
                shift = u64(b_u32)
                shift_ok = true
            } else if b_i64, is_i64 := rhs.(i64); is_i64 {
                shift = u64(b_i64)
                shift_ok = true
            } else if b_i32, is_i32 := rhs.(i32); is_i32 {
                shift = u64(u32(b_i32))
                shift_ok = true
            }
            if !shift_ok {
                report(l, span, "internal-error", "internal error: shift amount type")
                return nil, false
            }
            if op == .Shift_Left {
                if shift >= 64 {
                    report(l, span, "const-eval", "shift amount must be less than 64")
                    return nil, false
                }
                res := i128(a) << uint(shift)
                checked, ok := const_i64_checked(l, res, span)
                if !ok {
                    return nil, false
                }
                return checked, true
            }
            if shift >= 64 {
                return a < 0 ? i64(-1) : i64(0), true
            }
            return a >> shift, true
        }
        b, b_ok := scalar_numeric_to_i64(rhs)
        if !b_ok {
            report(l, span, "internal-error", "internal error: abstract integer operand")
            return nil, false
        }
        #partial switch op {
        case .Add:
            res, ok := const_i64_checked(l, i128(a) + i128(b), span)
            if !ok {
                return nil, false
            }
            return res, true
        case .Subtract:
            res, ok := const_i64_checked(l, i128(a) - i128(b), span)
            if !ok {
                return nil, false
            }
            return res, true
        case .Multiply:
            res, ok := const_i64_checked(l, i128(a) * i128(b), span)
            if !ok {
                return nil, false
            }
            return res, true
        case .Divide:
            if b == 0 {
                report(l, span, "division-by-zero", "division by zero in constant expression")
                return nil, false
            }
            res, ok := const_i64_checked(l, i128(a) / i128(b), span)
            if !ok {
                return nil, false
            }
            return res, true
        case .Modulo:
            if b == 0 {
                report(l, span, "division-by-zero", "remainder by zero in constant expression")
                return nil, false
            }
            res := i128(a) % i128(b)
            checked, ok := const_i64_checked(l, res, span)
            if !ok {
                return nil, false
            }
            return checked, true
        case .And:
            return a & b, true
        case .Or:
            return a | b, true
        case .Xor:
            return a ~ b, true
        case .Shift_Left:
            return a << u64(b & 63), true
        case .Shift_Right:
            return a >> u64(b & 63), true
        case .Equal:
            return a == b, true
        case .Not_Equal:
            return a != b, true
        case .Less:
            return a < b, true
        case .Less_Equal:
            return a <= b, true
        case .Greater:
            return a > b, true
        case .Greater_Equal:
            return a >= b, true
        case .Logical_And, .Logical_Or:
            report(l, span, "internal-error", "internal error: logical operator on integers")
            return nil, false
        }
    }
    if abstract == .Float {
        a, a_ok := scalar_value_to_f64(lhs)
        b, b_ok := scalar_value_to_f64(rhs)
        if !a_ok || !b_ok {
            report(l, span, "internal-error", "internal error: abstract float operand")
            return nil, false
        }
        result: f64
        #partial switch op {
        case .Add:
            result = a + b
        case .Subtract:
            result = a - b
        case .Multiply:
            result = a * b
        case .Divide:
            result = a / b
        case .Modulo:
            result = a - b * math.trunc(a / b)
        case .Equal:
            return a == b, true
        case .Not_Equal:
            return a != b, true
        case .Less:
            return a < b, true
        case .Less_Equal:
            return a <= b, true
        case .Greater:
            return a > b, true
        case .Greater_Equal:
            return a >= b, true
        case:
            report(l, span, "invalid-operator", "invalid operator for abstract float")
            return nil, false
        }
        if !const_float_representable(result, .F32, .Float) {
            report(l, span, "const-eval", "floating-point constant result is not finite")
            return nil, false
        }
        return result, true
    }

    // Concrete scalar kinds.
    if kind == .Bool {
        a, a_ok := lhs.(bool)
        b, b_ok := rhs.(bool)
        if !a_ok || !b_ok {
            report(l, span, "internal-error", "internal error: boolean operand")
            return nil, false
        }
        #partial switch op {
        case .Logical_And:
            return a && b, true
        case .Logical_Or:
            return a || b, true
        case .And:
            return a && b, true
        case .Or:
            return a || b, true
        case .Xor:
            return a != b, true
        case .Equal:
            return a == b, true
        case .Not_Equal:
            return a != b, true
        case:
            report(l, span, "invalid-operator", "invalid operator for boolean values")
            return nil, false
        }
    }

    if ir.scalar_kind_is_float(kind) {
        a, _ := scalar_value_to_f64(lhs)
        b, _ := scalar_value_to_f64(rhs)
        result: f64
        #partial switch op {
        case .Add:
            result = a + b
        case .Subtract:
            result = a - b
        case .Multiply:
            result = a * b
        case .Divide:
            result = a / b
        case .Modulo:
            result = a - b * math.trunc(a / b)
        case .Equal:
            return a == b, true
        case .Not_Equal:
            return a != b, true
        case .Less:
            return a < b, true
        case .Less_Equal:
            return a <= b, true
        case .Greater:
            return a > b, true
        case .Greater_Equal:
            return a >= b, true
        case:
            report(l, span, "invalid-operator", "invalid operator for floating-point values")
            return nil, false
        }
        if !const_float_representable(result, kind, .None) {
            report(l, span, "const-eval", "floating-point constant result is not representable")
            return nil, false
        }
        #partial switch kind {
        case .F32:
            return f32(result), true
        case .F16:
            return f16(result), true
        case .F64:
            return result, true
        }
    }

    // Concrete integer kinds (i32/u32, plus i64/u64 extensions).
    if ir.scalar_kind_is_integer(kind) {
        if op == .Shift_Left || op == .Shift_Right {
            shift: u64
            #partial switch r in rhs {
            case u32:
                shift = u64(r)
            case i32:
                shift = u64(u32(r))
            case u64:
                shift = r
            case i64:
                shift = u64(r)
            case:
                report(l, span, "internal-error", "internal error: shift amount type")
                return nil, false
            }
            width: u64 = kind == .I64 || kind == .U64 ? 64 : 32
            if shift >= width {
                report(l, span, "const-eval", "shift amount must be less than %d", width)
                return nil, false
            }
            #partial switch kind {
            case .I32:
                a, a_ok := lhs.(i32)
                if !a_ok {
                    report(l, span, "internal-error", "internal error: shift operand")
                    return nil, false
                }
                if op == .Shift_Left {
                    res := i128(a) << uint(shift)
                    if res < i128(min(i32)) || res > i128(max(i32)) {
                        report(l, span, "const-eval", "left shift overflows i32")
                        return nil, false
                    }
                    return i32(res), true
                }
                return a >> u32(shift), true
            case .U32:
                a, a_ok := lhs.(u32)
                if !a_ok {
                    report(l, span, "internal-error", "internal error: shift operand")
                    return nil, false
                }
                if op == .Shift_Left {
                    res := u64(a) << uint(shift)
                    if res > u64(max(u32)) {
                        report(l, span, "const-eval", "left shift overflows u32")
                        return nil, false
                    }
                    return u32(res), true
                }
                return a >> u32(shift), true
            case .I64:
                a, a_ok := lhs.(i64)
                if !a_ok {
                    report(l, span, "internal-error", "internal error: shift operand")
                    return nil, false
                }
                if op == .Shift_Left {
                    res := i128(a) << uint(shift)
                    if res < i128(min(i64)) || res > i128(max(i64)) {
                        report(l, span, "const-eval", "left shift overflows i64")
                        return nil, false
                    }
                    return i64(res), true
                }
                return a >> shift, true
            case .U64:
                a, a_ok := lhs.(u64)
                if !a_ok {
                    report(l, span, "internal-error", "internal error: shift operand")
                    return nil, false
                }
                if op == .Shift_Left {
                    res := u128(a) << uint(shift)
                    if res > u128(max(u64)) {
                        report(l, span, "const-eval", "left shift overflows u64")
                        return nil, false
                    }
                    return u64(res), true
                }
                return a >> shift, true
            }
        }

        // Comparison operators work on same-type operands.
        if op == .Equal ||
           op == .Not_Equal ||
           op == .Less ||
           op == .Less_Equal ||
           op == .Greater ||
           op == .Greater_Equal {
            a_i, a_ok := scalar_signed_value(lhs)
            b_i, b_ok := scalar_signed_value(rhs)
            if !a_ok || !b_ok {
                report(l, span, "internal-error", "internal error: integer comparison operand")
                return nil, false
            }
            unsigned := kind == .U32 || kind == .U64
            if unsigned {
                a_u := scalar_to_u64(lhs)
                b_u := scalar_to_u64(rhs)
                #partial switch op {
                case .Equal:
                    return a_u == b_u, true
                case .Not_Equal:
                    return a_u != b_u, true
                case .Less:
                    return a_u < b_u, true
                case .Less_Equal:
                    return a_u <= b_u, true
                case .Greater:
                    return a_u > b_u, true
                case .Greater_Equal:
                    return a_u >= b_u, true
                }
            } else {
                #partial switch op {
                case .Equal:
                    return a_i == b_i, true
                case .Not_Equal:
                    return a_i != b_i, true
                case .Less:
                    return a_i < b_i, true
                case .Less_Equal:
                    return a_i <= b_i, true
                case .Greater:
                    return a_i > b_i, true
                case .Greater_Equal:
                    return a_i >= b_i, true
                }
            }
        }

        if kind == .I32 {
            a, a_ok := lhs.(i32)
            b, b_ok := rhs.(i32)
            if !a_ok || !b_ok {
                report(l, span, "internal-error", "internal error: integer operand")
                return nil, false
            }
            #partial switch op {
            case .Add:
                return a + b, true
            case .Subtract:
                return a - b, true
            case .Multiply:
                return a * b, true
            case .Divide:
                if b == 0 {
                    report(l, span, "division-by-zero", "division by zero in constant expression")
                    return nil, false
                }
                if a == min(i32) && b == -1 {
                    return min(i32), true
                }
                return a / b, true
            case .Modulo:
                if b == 0 {
                    report(l, span, "division-by-zero", "remainder by zero in constant expression")
                    return nil, false
                }
                if a == min(i32) && b == -1 {
                    return i32(0), true
                }
                return a % b, true
            case .And:
                return a & b, true
            case .Or:
                return a | b, true
            case .Xor:
                return a ~ b, true
            case:
                report(l, span, "invalid-operator", "invalid operator for i32 values")
                return nil, false
            }
        }
        if kind == .U32 {
            a, a_ok := lhs.(u32)
            b, b_ok := rhs.(u32)
            if !a_ok || !b_ok {
                report(l, span, "internal-error", "internal error: integer operand")
                return nil, false
            }
            #partial switch op {
            case .Add:
                return a + b, true
            case .Subtract:
                return a - b, true
            case .Multiply:
                return a * b, true
            case .Divide:
                if b == 0 {
                    report(l, span, "division-by-zero", "division by zero in constant expression")
                    return nil, false
                }
                return a / b, true
            case .Modulo:
                if b == 0 {
                    report(l, span, "division-by-zero", "remainder by zero in constant expression")
                    return nil, false
                }
                return a % b, true
            case .And:
                return a & b, true
            case .Or:
                return a | b, true
            case .Xor:
                return a ~ b, true
            case:
                report(l, span, "invalid-operator", "invalid operator for u32 values")
                return nil, false
            }
        }
        if kind == .I64 {
            a, a_ok := lhs.(i64)
            b, b_ok := rhs.(i64)
            if !a_ok || !b_ok {
                report(l, span, "internal-error", "internal error: integer operand")
                return nil, false
            }
            #partial switch op {
            case .Add:
                return a + b, true
            case .Subtract:
                return a - b, true
            case .Multiply:
                return a * b, true
            case .Divide:
                if b == 0 {
                    report(l, span, "division-by-zero", "division by zero in constant expression")
                    return nil, false
                }
                if a == min(i64) && b == -1 {
                    return min(i64), true
                }
                return a / b, true
            case .Modulo:
                if b == 0 {
                    report(l, span, "division-by-zero", "remainder by zero in constant expression")
                    return nil, false
                }
                if a == min(i64) && b == -1 {
                    return i64(0), true
                }
                return a % b, true
            case .And:
                return a & b, true
            case .Or:
                return a | b, true
            case .Xor:
                return a ~ b, true
            case:
                report(l, span, "invalid-operator", "invalid operator for i64 values")
                return nil, false
            }
        }
        if kind == .U64 {
            a, a_ok := lhs.(u64)
            b, b_ok := rhs.(u64)
            if !a_ok || !b_ok {
                report(l, span, "internal-error", "internal error: integer operand")
                return nil, false
            }
            #partial switch op {
            case .Add:
                return a + b, true
            case .Subtract:
                return a - b, true
            case .Multiply:
                return a * b, true
            case .Divide:
                if b == 0 {
                    report(l, span, "division-by-zero", "division by zero in constant expression")
                    return nil, false
                }
                return a / b, true
            case .Modulo:
                if b == 0 {
                    report(l, span, "division-by-zero", "remainder by zero in constant expression")
                    return nil, false
                }
                return a % b, true
            case .And:
                return a & b, true
            case .Or:
                return a | b, true
            case .Xor:
                return a ~ b, true
            case:
                report(l, span, "invalid-operator", "invalid operator for u64 values")
                return nil, false
            }
        }
    }
    report(l, span, "invalid-operator", "unsupported constant operation")
    return nil, false
}

@(private = "file")
scalar_numeric_to_i64 :: proc(v: ir.Scalar_Value) -> (i64, bool) {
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
scalar_signed_value :: proc(v: ir.Scalar_Value) -> (i64, bool) {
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
scalar_to_u64 :: proc(v: ir.Scalar_Value) -> u64 {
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

// Normalizes scalar leaves produced from a default-shaped abstract constant
// (for example a zero-expanded abstract vector) back to the abstract
// representation (f64 for abstract float, i64 for abstract int).
abstract_normalize_const :: proc(
    value: ir.Const_Value,
    abstract: Abstract_Kind,
) -> ir.Const_Value {
    if abstract == .None {
        return value
    }
    #partial switch v in value {
    case ir.Const_Scalar:
        if abstract == .Float {
            if _, is_f64 := v.value.(f64); is_f64 {
                return v
            }
            if f, ok := scalar_value_to_f64(v.value); ok {
                return ir.Const_Scalar{f}
            }
        } else {
            #partial switch x in v.value {
            case i64:
                return v
            case i32:
                return ir.Const_Scalar{i64(x)}
            case u32:
                return ir.Const_Scalar{i64(x)}
            case u64:
                return ir.Const_Scalar{i64(x)}
            }
        }
    case ir.Const_Composite:
        comps := make([]ir.Const_Value, len(v.components))
        for comp, i in v.components {
            comps[i] = abstract_normalize_const(comp, abstract)
        }
        return ir.Const_Composite{components = comps}
    }
    return value
}

// Collects the scalar leaves of a vector/matrix constant. Scalar constants
// produce a single leaf.
const_leaves :: proc(
    l: ^Lower,
    ty: ir.Type_Handle,
    value: ir.Const_Value,
) -> (
    []ir.Scalar_Value,
    bool,
) {
    expanded := const_expand_zero(l, ty, value)
    leaves: [dynamic]ir.Scalar_Value
    if !collect_leaves_into(expanded, &leaves) {
        return nil, false
    }
    return leaves[:], true
}

@(private = "file")
collect_leaves_into :: proc(value: ir.Const_Value, out: ^[dynamic]ir.Scalar_Value) -> bool {
    #partial switch v in value {
    case ir.Const_Scalar:
        append(out, v.value)
        return true
    case ir.Const_Composite:
        for comp in v.components {
            if !collect_leaves_into(comp, out) {
                return false
            }
        }
        return true
    case ir.Const_Zero:
        return false
    }
    return false
}

const_binary_fold :: proc(
    l: ^Lower,
    op: ir.Binary_Op,
    a, b: ^Value,
    a_ty, b_ty: ir.Type_Handle,
    result_ty: ir.Type_Handle,
    span: d.Span,
) -> (
    ir.Const_Value,
    bool,
) {
    a_leaves, a_ok := const_leaves(l, a_ty, a.const_val)
    b_leaves, b_ok := const_leaves(l, b_ty, b.const_val)
    if !a_ok || !b_ok {
        return ir.Const_Zero{}, false
    }
    if len(a_leaves) == 0 || len(b_leaves) == 0 {
        return ir.Const_Zero{}, false
    }

    // Matrix multiplication with non-scalar operands is not element-wise.
    if op == .Multiply {
        a_is_matrix := type_is_matrix(l, a_ty)
        b_is_matrix := type_is_matrix(l, b_ty)
        if a_is_matrix && b_is_matrix {
            return ir.Const_Zero{}, false
        }
        if a_is_matrix || b_is_matrix {
            other_count := a_is_matrix ? len(b_leaves) : len(a_leaves)
            if other_count > 1 {
                return ir.Const_Zero{}, false
            }
        }
    }

    // Determine scalar kind of the operation from the operand shapes.
    op_kind, op_kind_ok := type_scalar_kind(l, a_ty)
    if !op_kind_ok {
        report(l, span, "invalid-operator", "unsupported constant operand type")
        return ir.Const_Zero{}, false
    }
    abstract := Abstract_Kind.None
    if a.ty.abstract != .None {
        abstract = a.ty.abstract
    } else if b.ty.abstract != .None {
        abstract = b.ty.abstract
    }

    result_inner := ir.type_get(l.module, result_ty).inner
    result_is_vector := false
    if _, is_vec := result_inner.(ir.Vector_Type); is_vec {
        result_is_vector = true
    }

    count := max(len(a_leaves), len(b_leaves))
    if len(a_leaves) != len(b_leaves) && len(a_leaves) != 1 && len(b_leaves) != 1 {
        report(l, span, "type-mismatch", "operand shapes do not match")
        return ir.Const_Zero{}, false
    }

    out_leaves := make([]ir.Scalar_Value, count)
    for i in 0 ..< count {
        lhs := a_leaves[len(a_leaves) == 1 ? 0 : i]
        rhs := b_leaves[len(b_leaves) == 1 ? 0 : i]
        result, ok := scalar_binary_op(l, op, lhs, rhs, op_kind, abstract, span)
        if !ok {
            return ir.Const_Zero{}, false
        }
        out_leaves[i] = result
    }

    if count == 1 && !result_is_vector {
        return ir.Const_Scalar{out_leaves[0]}, true
    }
    comps := make([]ir.Const_Value, count)
    for leaf, i in out_leaves {
        comps[i] = ir.Const_Scalar{leaf}
    }
    return ir.Const_Composite{components = comps}, true
}

const_unary_fold :: proc(
    l: ^Lower,
    op: ir.Unary_Op,
    val: ^Value,
    ty: ir.Type_Handle,
    span: d.Span,
) -> (
    ir.Const_Value,
    bool,
) {
    leaves, leaves_ok := const_leaves(l, ty, val.const_val)
    if !leaves_ok {
        return ir.Const_Zero{}, false
    }
    kind, kind_ok := type_scalar_kind(l, ty)
    if !kind_ok {
        report(l, span, "invalid-operator", "unsupported unary operand type")
        return ir.Const_Zero{}, false
    }
    out := make([]ir.Scalar_Value, len(leaves))
    for leaf, i in leaves {
        #partial switch op {
        case .Logical_Not:
            b, is_bool := leaf.(bool)
            if !is_bool {
                report(l, span, "invalid-operator", "'!' requires a boolean operand")
                return ir.Const_Zero{}, false
            }
            out[i] = !b
        case .Bitwise_Not:
            if val.ty.abstract == .Int {
                v, ok := scalar_numeric_to_i64(leaf)
                if !ok {
                    return ir.Const_Zero{}, false
                }
                out[i] = ~v
                continue
            }
            #partial switch kind {
            case .I32:
                v, ok := leaf.(i32)
                if !ok {
                    return ir.Const_Zero{}, false
                }
                out[i] = ~v
            case .U32:
                v, ok := leaf.(u32)
                if !ok {
                    return ir.Const_Zero{}, false
                }
                out[i] = ~v
            case .I64:
                v, ok := leaf.(i64)
                if !ok {
                    return ir.Const_Zero{}, false
                }
                out[i] = ~v
            case .U64:
                v, ok := leaf.(u64)
                if !ok {
                    return ir.Const_Zero{}, false
                }
                out[i] = ~v
            case:
                report(l, span, "invalid-operator", "'~' requires an integer operand")
                return ir.Const_Zero{}, false
            }
        case .Negate:
            if val.ty.abstract == .Int {
                v, ok := scalar_numeric_to_i64(leaf)
                if !ok {
                    return ir.Const_Zero{}, false
                }
                out[i] = -v
            } else if val.ty.abstract == .Float {
                v, ok := scalar_value_to_f64(leaf)
                if !ok {
                    return ir.Const_Zero{}, false
                }
                out[i] = -v
            } else {
                #partial switch kind {
                case .I32:
                    v, ok := leaf.(i32)
                    if !ok {
                        return ir.Const_Zero{}, false
                    }
                    out[i] = -v
                case .F32:
                    v, ok := leaf.(f32)
                    if !ok {
                        return ir.Const_Zero{}, false
                    }
                    out[i] = -v
                case .F16:
                    v, ok := leaf.(f16)
                    if !ok {
                        return ir.Const_Zero{}, false
                    }
                    out[i] = -v
                case .I64:
                    v, ok := leaf.(i64)
                    if !ok {
                        return ir.Const_Zero{}, false
                    }
                    out[i] = -v
                case .F64:
                    v, ok := leaf.(f64)
                    if !ok {
                        return ir.Const_Zero{}, false
                    }
                    out[i] = -v
                case:
                    report(
                        l,
                        span,
                        "invalid-operator",
                        "unary '-' requires a signed numeric operand",
                    )
                    return ir.Const_Zero{}, false
                }
            }
        }
    }
    if len(out) == 1 && type_is_scalar(l, ty) {
        return ir.Const_Scalar{out[0]}, true
    }
    comps := make([]ir.Const_Value, len(out))
    for leaf, i in out {
        comps[i] = ir.Const_Scalar{leaf}
    }
    return ir.Const_Composite{components = comps}, true
}
