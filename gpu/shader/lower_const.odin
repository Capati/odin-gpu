package shader
import "core:math"

/*
Constant values, explicit conversions and constant folding for the WGSL front
end.

Everything here works on `Lower_Value`. The helpers at the top keep and expand
constant payloads, the materialization routines turn an abstract value into a
concrete type (with and without diagnostics), and
`lower_explicit_scalar_convert` implements the `T(x)` conversion rules,
including saturating float-to-integer conversion. The folding entry points
(`lower_const_binary_fold`, `lower_const_unary_fold`) apply
`lower_scalar_binary_op` leaf by leaf, so constant expressions of any shape fold
with the same scalar semantics.

Abstract constants fold in `i64`/`f64` and are only narrowed to a concrete
scalar kind when they are materialized; leaves of concrete constants already
carry their final Odin type.
*/

/*
Returns the constant payload of `val`.

Note: `l` is unused today; the signature keeps a lowering context available
for when constant payloads need to be materialized into the module arena.
*/
lower_const_of_value :: proc(l: ^Lower_Context, val: ^Lower_Value) -> Ir_Const_Value {
    // The context stays unused for now: payloads live inline in the value and
    // never need arena materialization.
    _ = l
    return val.const_val
}

/*
Returns the zero value of a scalar kind.

Note: the final `i32(0)` only covers an out-of-range `Scalar_Kind`.
*/
lower_zero_scalar_value :: proc(kind: Ir_Scalar_Kind) -> Ir_Scalar_Value {
    // One case per scalar kind; each returns the Odin type that matches the
    // `Ir_Scalar_Value` variant for that kind.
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
Expands a symbolic Const_Zero into a concrete zero value of type `ty`.
*/
lower_const_expand_zero :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
    value: Ir_Const_Value,
) -> Ir_Const_Value {
    // Only a symbolic zero needs expanding; every other payload is already
    // concrete.
    _, is_zero := value.(Ir_Const_Zero)
    if !is_zero {
        return value
    }
    // `Ir_Const_Zero` carries no type, so the type being materialized decides
    // both the shape and the leaf kinds.
    t := ir_type_get(l.module, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        return Ir_Const_Scalar{lower_zero_scalar_value(inner.kind)}
    case Ir_Vector_Type:
        comps := make([]Ir_Const_Value, int(inner.size))
        for i in 0 ..< int(inner.size) {
            comps[i] = Ir_Const_Scalar{lower_zero_scalar_value(inner.scalar)}
        }
        return Ir_Const_Composite{components = comps}
    case Ir_Matrix_Type:
        count := int(inner.columns) * int(inner.rows)
        comps := make([]Ir_Const_Value, count)
        for i in 0 ..< count {
            comps[i] = Ir_Const_Scalar{lower_zero_scalar_value(inner.scalar)}
        }
        return Ir_Const_Composite{components = comps}
    case Ir_Array_Type:
        // Only a fixed extent can be spelled out; a dynamic or override-sized
        // array keeps the symbolic zero.
        #partial switch size in inner.size {
        case Ir_Array_Const:
            comps := make([]Ir_Const_Value, int(size.count))
            zero_elem := lower_const_expand_zero(l, inner.base, Ir_Const_Zero{})
            for i in 0 ..< int(size.count) {
                comps[i] = zero_elem
            }
            return Ir_Const_Composite{components = comps}
        }
        return Ir_Const_Zero{}
    case Ir_Struct_Type:
        comps := make([]Ir_Const_Value, len(inner.members))
        for member, i in inner.members {
            comps[i] = lower_const_expand_zero(l, member.ty, Ir_Const_Zero{})
        }
        return Ir_Const_Composite{components = comps}
    }
    return value
}

/*
Materializes a concrete constant value into an IR expression.
*/
lower_emit_const_expr :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
    value: Ir_Const_Value,
    span: Diag_Span,
) -> Ir_Expr_Handle {
    // A scalar becomes a literal expression; anything else goes through the
    // module's constant table, which is what the backend expects.
    expanded := lower_const_expand_zero(l, ty, value)
    if scalar, is_scalar := expanded.(Ir_Const_Scalar); is_scalar {
        return ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Literal{value = scalar.value},
            ty = ty,
            span = span,
        })
    }
    c := ir_add_constant(l.module, Ir_Constant{ty = ty, value = expanded, span = span})
    return ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Constant{constant = c},
        ty = ty,
        span = span,
    })
}

/*
Returns an expression handle for a value, materializing abstract constants
with their default concrete type and emitting literal/constant expressions.
*/
lower_ensure_expr :: proc(
    l: ^Lower_Context,
    val: ^Lower_Value,
    span: Diag_Span,
) -> (
    Ir_Expr_Handle,
    bool,
) {
    // A value that already carries an expression is reused as is, so a
    // runtime value is never rebuilt.
    if val.has_expr {
        return val.expr, true
    }
    // An abstract constant has to be materialized first, otherwise the emitted
    // literal would have no concrete type.
    if val.ty.abstract != .None {
        materialized, ok := lower_materialize_default(l, val^, span)
        if !ok {
            return INVALID_EXPR, false
        }
        val^ = materialized
        if val.has_expr {
            return val.expr, true
        }
    }
    if !val.is_const {
        lower_report(
            l,
            span,
            "internal-error",
            "internal error: value has neither an expression nor a constant",
        )
        return INVALID_EXPR, false
    }
    expr := lower_emit_const_expr(l, val.ty.ty, val.const_val, span)
    val.expr = expr
    val.has_expr = true
    return expr, true
}

/*
Returns true when `a` and `b` have the same shape apart from the scalar kind,
so an abstract value of one shape may materialize into the other.

Note: scalars, vectors and matrices must match in size and cannot be
bool-valued; arrays must agree on whether the length is fixed and then match
element-wise.
*/
lower_shape_compatible :: proc(l: ^Lower_Context, a, b: Ir_Type_Handle) -> bool {
    // Handle equality covers the common case; anything else has to agree on the
    // shape and may only differ in the element kind.
    if a == b {
        return true
    }
    if a == INVALID_TYPE || b == INVALID_TYPE {
        return false
    }
    ta := ir_type_get(l.module, a)
    tb := ir_type_get(l.module, b)
    #partial switch ia in ta.inner {
    case Ir_Scalar_Type:
        ib, ok := tb.inner.(Ir_Scalar_Type)
        return ok && ia.kind != .Bool && ib.kind != .Bool
    case Ir_Vector_Type:
        ib, ok := tb.inner.(Ir_Vector_Type)
        return ok && ia.size == ib.size && ia.scalar != .Bool && ib.scalar != .Bool
    case Ir_Matrix_Type:
        ib, ok := tb.inner.(Ir_Matrix_Type)
        return(
            ok &&
            ia.columns == ib.columns &&
            ia.rows == ib.rows &&
            ir_scalar_kind_is_float(ia.scalar) &&
            ir_scalar_kind_is_float(ib.scalar) \
        )
    case Ir_Array_Type:
        ib, ok := tb.inner.(Ir_Array_Type)
        if !ok {
            return false
        }
        ia_size, ia_const := ia.size.(Ir_Array_Const)
        ib_size, ib_const := ib.size.(Ir_Array_Const)
        if ia_const != ib_const {
            return false
        }
        if ia_const && ia_size.count != ib_size.count {
            return false
        }
        return lower_shape_compatible(l, ia.base, ib.base)
    }
    return false
}

/*
Converts an abstract scalar leaf to a concrete scalar kind.
*/
lower_convert_abstract_leaf :: proc(
    l: ^Lower_Context,
    leaf: Ir_Scalar_Value,
    abstract: Lower_Abstract_Kind,
    target: Ir_Scalar_Kind,
    span: Diag_Span,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    switch abstract {
    case .Int:
        value, is_i64 := leaf.(i64)
        if !is_i64 {
            lower_report(l, span, "invalid-conversion", "internal error: expected abstract integer")
            return nil, false
        }
        switch target {
        case .I32:
            if value < i64(min(i32)) || value > i64(max(i32)) {
                lower_report(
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
                lower_report(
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
                lower_report(l, span, "out-of-range", "negative value cannot be represented as u64")
                return nil, false
            }
            return u64(value), true
        case .F32:
            return f32(value), true
        case .F16:
            if abs(f64(value)) >= 65520.0 {
                lower_report(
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
            lower_report(l, span, "invalid-conversion", "cannot convert integer to bool")
            return nil, false
        }
    case .Float:
        value, is_f64 := leaf.(f64)
        if !is_f64 {
            lower_report(l, span, "invalid-conversion", "internal error: expected abstract float")
            return nil, false
        }
        #partial switch target {
        case .F32:
            // Values up to the rounding overflow threshold (2^128 - 2^103)
            // round to the largest finite f32.
            if abs(value) >= 3.4028235677973366e38 {
                lower_report(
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
                lower_report(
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
            lower_report(
                l,
                span,
                "invalid-conversion",
                "cannot implicitly convert an abstract float to %s",
                ir_scalar_kind_name(target),
            )
            return nil, false
        }
    case .None:
        return leaf, true
    }
    return nil, false
}

/*
Returns true when `value` already has the Odin type that `kind` expects.

Note: composite constants can carry concrete leaves next to abstract ones,
so a leaf that already matches the target is kept as is.
*/
@(private = "file")
lower_scalar_value_matches_kind :: proc(value: Ir_Scalar_Value, kind: Ir_Scalar_Kind) -> bool {
    // The Odin type of the leaf is the only thing that separates a concrete leaf
    // from an abstract one, so the test is a variant check per kind.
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

/*
Converts one scalar leaf of an abstract constant to `target`.

Inputs:

- `leaf`: scalar value to convert.
- `abstract`: numeric kind the value was lowered as.
- `target`: concrete scalar kind to produce.
- `span`: span used for diagnostics.

Note: a leaf that already has the target Odin type is returned unchanged,
which keeps composites with mixed concrete and abstract fields (for example
the integer exponent of a `frexp` result) intact.
*/
@(private = "file")
lower_convert_abstract_scalar_leaf :: proc(
    l: ^Lower_Context,
    leaf: Ir_Scalar_Value,
    abstract: Lower_Abstract_Kind,
    target: Ir_Scalar_Kind,
    span: Diag_Span,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Composite values can carry abstract numeric fields alongside already
    // concrete fields (for example the integer exponent in a frexp result).
    if lower_scalar_value_matches_kind(leaf, target) {
        return leaf, true
    }
    return lower_convert_abstract_leaf(l, leaf, abstract, target, span)
}

/*
Materializes an abstract constant into the concrete type `target_ty`.

Inputs:

- `value`: abstract constant to convert.
- `abstract`: numeric kind of the value, `.Int` or `.Float`.
- `shape_ty`: type the value has so far, used to check the shapes match.
- `target_ty`: concrete type to produce.
- `span`: span used for diagnostics.

Returns the converted constant and whether conversion succeeded.

Note: a `Const_Zero` converts to the zero value of any target shape, so zero
values never need a matching shape.
*/
lower_const_convert_abstract :: proc(
    l: ^Lower_Context,
    value: Ir_Const_Value,
    abstract: Lower_Abstract_Kind,
    shape_ty: Ir_Type_Handle,
    target_ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    Ir_Const_Value,
    bool,
) {
    // Zero values convert to the target's zero value regardless of the
    // abstract numeric kind.
    if _, is_zero := value.(Ir_Const_Zero); is_zero {
        return Ir_Const_Zero{}, true
    }

    target := ir_type_get(l.module, target_ty)
    shape := ir_type_get(l.module, shape_ty)
    #partial switch tinner in target.inner {
    case Ir_Scalar_Type:
        if _, shape_ok := shape.inner.(Ir_Scalar_Type); !shape_ok {
            lower_report(l, span, "type-mismatch", "cannot convert composite value to scalar type")
            return Ir_Const_Zero{}, false
        }
        source := lower_const_expand_zero(l, target_ty, value)
        scalar, is_scalar := source.(Ir_Const_Scalar)
        if !is_scalar {
            lower_report(l, span, "type-mismatch", "invalid scalar constant")
            return Ir_Const_Zero{}, false
        }
        converted, ok := lower_convert_abstract_scalar_leaf(
            l,
            scalar.value,
            abstract,
            tinner.kind,
            span,
        )
        if !ok {
            return Ir_Const_Zero{}, false
        }
        return Ir_Const_Scalar{converted}, true

    case Ir_Vector_Type:
        shape_vec, shape_ok := shape.inner.(Ir_Vector_Type)
        if !shape_ok || shape_vec.size != tinner.size {
            lower_report(l, span, "type-mismatch", "value shape does not match target vector type")
            return Ir_Const_Zero{}, false
        }
        comps, count_ok := lower_const_value_components(value)
        if !count_ok || len(comps) != int(tinner.size) {
            lower_report(l, span, "type-mismatch", "invalid vector constant")
            return Ir_Const_Zero{}, false
        }
        out := make([]Ir_Const_Value, len(comps))
        for comp, i in comps {
            scalar, is_scalar := comp.(Ir_Const_Scalar)
            if !is_scalar {
                lower_report(l, span, "type-mismatch", "invalid vector component")
                return Ir_Const_Zero{}, false
            }
            converted, ok := lower_convert_abstract_scalar_leaf(
                l,
                scalar.value,
                abstract,
                tinner.scalar,
                span,
            )
            if !ok {
                return Ir_Const_Zero{}, false
            }
            out[i] = Ir_Const_Scalar{converted}
        }
        return Ir_Const_Composite{components = out}, true

    case Ir_Matrix_Type:
        shape_mat, shape_ok := shape.inner.(Ir_Matrix_Type)
        if !shape_ok || shape_mat.columns != tinner.columns || shape_mat.rows != tinner.rows {
            lower_report(l, span, "type-mismatch", "value shape does not match target matrix type")
            return Ir_Const_Zero{}, false
        }
        count := int(tinner.columns) * int(tinner.rows)
        comps, count_ok := lower_const_value_components(value)
        if !count_ok || len(comps) != count {
            lower_report(l, span, "type-mismatch", "invalid matrix constant")
            return Ir_Const_Zero{}, false
        }
        out := make([]Ir_Const_Value, count)
        for comp, i in comps {
            scalar, is_scalar := comp.(Ir_Const_Scalar)
            if !is_scalar {
                lower_report(l, span, "type-mismatch", "invalid matrix component")
                return Ir_Const_Zero{}, false
            }
            converted, ok := lower_convert_abstract_scalar_leaf(
                l,
                scalar.value,
                abstract,
                tinner.scalar,
                span,
            )
            if !ok {
                return Ir_Const_Zero{}, false
            }
            out[i] = Ir_Const_Scalar{converted}
        }
        return Ir_Const_Composite{components = out}, true

    case Ir_Array_Type:
        shape_arr, shape_ok := shape.inner.(Ir_Array_Type)
        if !shape_ok {
            lower_report(l, span, "type-mismatch", "value shape does not match target array type")
            return Ir_Const_Zero{}, false
        }
        shape_size, shape_const := shape_arr.size.(Ir_Array_Const)
        target_size, target_const := tinner.size.(Ir_Array_Const)
        if shape_const != target_const {
            lower_report(l, span, "type-mismatch", "array kind does not match target array type")
            return Ir_Const_Zero{}, false
        }
        if shape_const && target_const && shape_size.count != target_size.count {
            lower_report(l, span, "type-mismatch", "array length does not match target array type")
            return Ir_Const_Zero{}, false
        }
        comps, is_comp := value.(Ir_Const_Composite)
        if !is_comp {
            lower_report(l, span, "type-mismatch", "invalid array constant")
            return Ir_Const_Zero{}, false
        }
        out := make([]Ir_Const_Value, len(comps.components))
        for comp, i in comps.components {
            converted, ok := lower_const_convert_abstract(
                l,
                comp,
                abstract,
                shape_arr.base,
                tinner.base,
                span,
            )
            if !ok {
                return Ir_Const_Zero{}, false
            }
            out[i] = converted
        }
        return Ir_Const_Composite{components = out}, true

    case Ir_Struct_Type:
        shape_st, shape_ok := shape.inner.(Ir_Struct_Type)
        if !shape_ok || len(shape_st.members) != len(tinner.members) {
            lower_report(l, span, "type-mismatch", "value shape does not match target struct type")
            return Ir_Const_Zero{}, false
        }
        comps, is_comp := value.(Ir_Const_Composite)
        if !is_comp {
            lower_report(l, span, "type-mismatch", "invalid struct constant")
            return Ir_Const_Zero{}, false
        }
        if len(comps.components) != len(tinner.members) {
            lower_report(l, span, "type-mismatch", "invalid struct constant")
            return Ir_Const_Zero{}, false
        }
        out := make([]Ir_Const_Value, len(tinner.members))
        for i in 0 ..< len(tinner.members) {
            converted, ok := lower_const_convert_abstract(
                l,
                comps.components[i],
                abstract,
                shape_st.members[i].ty,
                tinner.members[i].ty,
                span,
            )
            if !ok {
                return Ir_Const_Zero{}, false
            }
            out[i] = converted
        }
        return Ir_Const_Composite{components = out}, true
    }
    lower_report(
        l,
        span,
        "type-mismatch",
        "cannot materialize an abstract value to this target type",
    )
    return Ir_Const_Zero{}, false
}

/*
Returns the components of a composite constant.

Returns `ok = false` for scalar and zero constants.
*/
@(private = "file")
lower_const_value_components :: proc(value: Ir_Const_Value) -> ([]Ir_Const_Value, bool) {
    // Scalar and zero constants have no component list; callers read that as
    // "not a composite" rather than as an error.
    if comp, is_comp := value.(Ir_Const_Composite); is_comp {
        return comp.components, true
    }
    return nil, false
}

/*
Converts an abstract value to its default concrete type (i32/f32 shapes).
*/
lower_materialize_default :: proc(
    l: ^Lower_Context,
    val: Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // A concrete value is already materialized; the default shape of an abstract
    // value is its target type, so only the leaves have to be narrowed.
    if val.ty.abstract == .None {
        return val, true
    }
    if !val.is_const {
        lower_report(l, span, "internal-error", "internal error: abstract value without constant")
        return {}, false
    }
    target := val.ty.ty
    converted, ok := lower_const_convert_abstract(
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
    result := Lower_Value {
        ty = Lower_VType{ty = target},
        is_const = true,
        const_expr = val.const_expr,
        const_val = converted,
    }
    return result, true
}

/*
Attempts to materialize an abstract constant with its default concrete
type without emitting diagnostics. Abstract integers fall back to u32 when
the value does not fit i32; abstract floats that cannot round to a finite
f32 have no default representation and fail.
*/
lower_materialize_abstract_default_silent :: proc(
    l: ^Lower_Context,
    val: Lower_Value,
) -> (
    Lower_Value,
    bool,
) {
    // Nothing to do for a concrete value, and a silent failure has to stay
    // silent, so this never reports.
    if val.ty.abstract == .None {
        return val, true
    }
    if !val.is_const {
        return {}, false
    }
    target_kind: Ir_Scalar_Kind
    if val.ty.abstract == .Float {
        target_kind = .F32
    } else {
        target_kind = .I32
    }

    leaves: []Ir_Scalar_Value
    if _, is_zero := val.const_val.(Ir_Const_Zero); !is_zero {
        leaves_ok: bool
        leaves, leaves_ok = lower_const_leaves(l, val.ty.ty, val.const_val)
        if !leaves_ok || len(leaves) == 0 {
            return {}, false
        }
        // An abstract float needs a finite f32; anything wider has no default
        // representation.
        if val.ty.abstract == .Float {
            for leaf in leaves {
                f, is_f64 := leaf.(f64)
                if !is_f64 || abs(f) >= 3.4028235677973366e38 {
                    return {}, false
                }
            }
        } else {
            // Abstract integers default to i32 and fall back to u32 only when the
            // whole value is too large for i32.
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

    // The shape is rebuilt with the chosen kind; a shape that has no default
    // representation (a struct, for example) fails here.
    target_shape := lower_replace_scalar_kind_shape(l, val.ty.ty, target_kind)
    if target_shape == INVALID_TYPE {
        return {}, false
    }
    if _, is_zero := val.const_val.(Ir_Const_Zero); is_zero {
        return Lower_Value {
                ty = Lower_VType{ty = target_shape},
                is_const = true,
                const_expr = val.const_expr,
                const_val = Ir_Const_Zero{},
            }, true
    }

    converted, converted_ok := lower_convert_abstract_const_shape(
        l,
        val.const_val,
        val.ty.ty,
        val.ty.abstract,
        target_kind,
    )
    if !converted_ok {
        return {}, false
    }
    return Lower_Value {
            ty = Lower_VType{ty = target_shape},
            is_const = true,
            const_expr = val.const_expr,
            const_val = converted,
        }, true
}

/*
Converts the leaves of an abstract constant to `target_kind` silently.

Inputs:

- `value`: abstract constant to convert.
- `shape_ty`: composite shape of the value.
- `abstract`: numeric kind of the value.
- `target_kind`: concrete scalar kind to convert to.

Returns the converted constant and whether conversion succeeded.

Note: used by `materialize_abstract_default_silent`, which has to fail
without reporting a diagnostic.
*/
@(private = "file")
lower_convert_abstract_const_shape :: proc(
    l: ^Lower_Context,
    value: Ir_Const_Value,
    shape_ty: Ir_Type_Handle,
    abstract: Lower_Abstract_Kind,
    target_kind: Ir_Scalar_Kind,
) -> (
    Ir_Const_Value,
    bool,
) {
    // The diagnostic-free twin of `lower_const_convert_abstract`: every failure is
    // reported as `false`, never as a diagnostic.
    shape := ir_type_get(l.module, shape_ty)
    #partial switch inner in shape.inner {
    case Ir_Scalar_Type:
        scalar, ok := value.(Ir_Const_Scalar)
        if !ok {
            return {}, false
        }
        return lower_convert_abstract_scalar_leaf_silent(scalar.value, abstract, target_kind)
    case Ir_Vector_Type, Ir_Matrix_Type:
        // Vectors and matrices are flat leaf lists, so one pass covers both.
        comps, ok := value.(Ir_Const_Composite)
        if !ok {
            return {}, false
        }
        out := make([]Ir_Const_Value, len(comps.components))
        for comp, i in comps.components {
            scalar, is_scalar := comp.(Ir_Const_Scalar)
            if !is_scalar {
                return {}, false
            }
            conv, conv_ok := lower_convert_abstract_scalar_leaf_silent(
                scalar.value,
                abstract,
                target_kind,
            )
            if !conv_ok {
                return {}, false
            }
            out[i] = conv
        }
        return Ir_Const_Composite{components = out}, true
    case Ir_Array_Type:
        if _, is_zero := value.(Ir_Const_Zero); is_zero {
            return value, true
        }
        comps, ok := value.(Ir_Const_Composite)
        if !ok {
            return {}, false
        }
        out := make([]Ir_Const_Value, len(comps.components))
        for comp, i in comps.components {
            conv, conv_ok := lower_convert_abstract_const_shape(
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
        return Ir_Const_Composite{components = out}, true
    }
    return {}, false
}

/*
Converts one abstract scalar leaf to `target_kind` silently.

Returns the converted constant and whether conversion succeeded.
*/
@(private = "file")
lower_convert_abstract_scalar_leaf_silent :: proc(
    value: Ir_Scalar_Value,
    abstract: Lower_Abstract_Kind,
    target_kind: Ir_Scalar_Kind,
) -> (
    Ir_Const_Value,
    bool,
) {
    // No range checks here: the caller has already validated every leaf, and this
    // helper must not report.
    switch abstract {
    case .Float:
        f, ok := value.(f64)
        if !ok {
            return {}, false
        }
        #partial switch target_kind {
        case .F32:
            return Ir_Const_Scalar{f32(f)}, true
        case .F64:
            return Ir_Const_Scalar{f}, true
        }
    case .Int:
        v, ok := value.(i64)
        if !ok {
            return {}, false
        }
        #partial switch target_kind {
        case .I32:
            return Ir_Const_Scalar{i32(v)}, true
        case .U32:
            return Ir_Const_Scalar{u32(v)}, true
        case .I64:
            return Ir_Const_Scalar{v}, true
        }
    case .None:
    }
    return {}, false
}

/*
Rebuilds `ty` with every scalar leaf replaced by `kind`.

Inputs:

- `ty`: scalar, vector, matrix or array type.
- `kind`: scalar kind to use for the leaves.

Returns `INVALID_TYPE` when `ty` is not one of those shapes.
*/
lower_replace_scalar_kind_shape :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
    kind: Ir_Scalar_Kind,
) -> Ir_Type_Handle {
    if ty == INVALID_TYPE {
        return INVALID_TYPE
    }
    // The type is rebuilt through the interning helpers, so the result is the
    // handle the equivalent written type would resolve to.
    t := ir_type_get(l.module, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        return lower_type_scalar(l, kind)
    case Ir_Vector_Type:
        return lower_type_vector(l, inner.size, kind)
    case Ir_Matrix_Type:
        return lower_type_matrix(l, inner.columns, inner.rows, kind)
    case Ir_Array_Type:
        base := lower_replace_scalar_kind_shape(l, inner.base, kind)
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        return lower_type_array(l, base, inner.size)
    }
    return INVALID_TYPE
}

/*
Converts `val` to `target_ty`, materializing abstract values when allowed.
*/
lower_coerce_value :: proc(
    l: ^Lower_Context,
    val: Lower_Value,
    target_ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    if target_ty == INVALID_TYPE {
        return {}, false
    }
    // An abstract value converts by materializing its leaves into the target
    // shape; a concrete value only converts when the types are already equal.
    if val.ty.abstract != .None {
        if !lower_shape_compatible(l, val.ty.ty, target_ty) {
            lower_report(
                l,
                span,
                "type-mismatch",
                "cannot convert value of type %s to %s",
                ir_type_name(l.module, val.ty.ty),
                ir_type_name(l.module, target_ty),
            )
            return {}, false
        }
        if !val.is_const {
            lower_report(l, span, "internal-error", "internal error: abstract runtime value")
            return {}, false
        }
        converted, ok := lower_const_convert_abstract(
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
        return Lower_Value {
                ty = Lower_VType{ty = target_ty},
                is_const = true,
                const_expr = val.const_expr,
                const_val = converted,
            }, true
    }
    if val.ty.ty == target_ty {
        return val, true
    }
    lower_report(
        l,
        span,
        "type-mismatch",
        "type mismatch: expected %s, found %s",
        ir_type_name(l.module, target_ty),
        ir_type_name(l.module, val.ty.ty),
    )
    return {}, false
}

/*
Converts abstract values to u32 for array sizes and attribute arguments.
*/
lower_const_abstract_to_u32 :: proc(l: ^Lower_Context, val: ^Lower_Value) -> (u32, bool) {
    // Abstract integers are the usual case (array sizes, attribute arguments);
    // concrete masks come from an explicit `u32(...)` in the source.
    _ = l
    if !val.is_const {
        return 0, false
    }
    if val.ty.abstract == .Int {
        scalar, is_scalar := val.const_val.(Ir_Const_Scalar)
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
    scalar, is_scalar := val.const_val.(Ir_Const_Scalar)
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

/*
Converts a numeric scalar value to `f64`.

Returns `ok = false` for `bool`, which has no numeric value.
*/
lower_scalar_value_to_f64 :: proc(v: Ir_Scalar_Value) -> (f64, bool) {
    // Every numeric leaf widens exactly; booleans fall through to `false`.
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

/*
Converts a floating-point value to an integer type, truncating toward zero
and clamping out-of-range values to the largest value representable by both
the source and destination types. NaN converts to zero.
*/
lower_float_to_int_saturating :: proc(
    value: f64,
    from: Ir_Scalar_Kind,
    to: Ir_Scalar_Kind,
) -> Ir_Scalar_Value {
    if math.is_nan(value) {
        return lower_zero_scalar_value(to)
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
        return lower_zero_scalar_value(to)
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
        return lower_zero_scalar_value(to)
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
    return lower_zero_scalar_value(to)
}

/*
Performs an explicit WGSL conversion between two scalar kinds.

Inputs:

- `src`: source scalar value.
- `from`, `to`: source and destination scalar kinds.
- `span`: span used for diagnostics.

Returns the converted value and whether the conversion is supported.

Note: this is the conversion behind `T(x)` constructor syntax. Integer to
integer conversions wrap and float to integer conversions saturate.
*/
lower_explicit_scalar_convert :: proc(
    l: ^Lower_Context,
    src: Ir_Scalar_Value,
    from: Ir_Scalar_Kind,
    to: Ir_Scalar_Kind,
    span: Diag_Span,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Both kinds are concrete here: abstract operands are converted by the const
    // helpers before they reach a conversion constructor.
    if from == .Bool {
        b, is_bool := src.(bool)
        if !is_bool {
            lower_report(l, span, "internal-error", "internal error: boolean conversion operand")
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
    // Converting to `bool` is a non-zero test for every numeric kind.
    if to == .Bool {
        switch v in src {
        case bool:
            return v, true
        case f32, f16, f64:
            value, _ := lower_scalar_value_to_f64(src)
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
        lower_report(l, span, "invalid-conversion", "unsupported conversion to bool")
        return nil, false
    }
    // Integer to integer conversions keep the low bits or widen with sign or
    // zero extension; float to integer saturates instead of wrapping.
    #partial switch s in src {
    case f32, f16, f64:
        value, _ := lower_scalar_value_to_f64(src)
        #partial switch to {
        case .F32:
            return f32(value), true
        case .F16:
            return f16(value), true
        case .F64:
            return value, true
        case .I32, .U32, .I64, .U64:
            return lower_float_to_int_saturating(value, from, to), true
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
    lower_report(l, span, "invalid-conversion", "unsupported scalar conversion")
    return nil, false
}

/*
Returns true when a folded floating-point result is representable in `kind`
without rounding to infinity or NaN.

Inputs:

- `r`: Folded result value.
- `kind`: Concrete result scalar kind.
- `abstract`: Numeric kind of the operands; `.Float` means the result only has
  to be finite, because the value has no concrete type yet.
*/
lower_const_float_representable :: proc(
    r: f64,
    kind: Ir_Scalar_Kind,
    abstract: Lower_Abstract_Kind,
) -> bool {
    // NaN and infinities are never representable, whatever the target kind is.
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

/*
Narrows an abstract integer result to `i64`.

Reports a diagnostic and returns false when the value does not fit.
*/
lower_const_i64_checked :: proc(l: ^Lower_Context, value: i128, span: Diag_Span) -> (i64, bool) {
    // Abstract integers fold in i128 precisely so the overflow check can happen
    // before narrowing to the i64 leaf representation.
    if value < i128(min(i64)) || value > i128(max(i64)) {
        lower_report(l, span, "const-eval", "abstract integer result overflows i64")
        return 0, false
    }
    return i64(value), true
}

/*
Evaluates one scalar binary operation on constant operands.

Inputs:

- `op`: operator to apply.
- `lhs`, `rhs`: operand leaves.
- `kind`: concrete result scalar kind.
- `abstract`: set when the operands are abstract, in which case the
  operation is performed in i64 or f64.
- `span`: span used for diagnostics.

Returns the result leaf and whether evaluation succeeded.
*/
lower_scalar_binary_op :: proc(
    l: ^Lower_Context,
    op: Ir_Binary_Op,
    lhs: Ir_Scalar_Value,
    rhs: Ir_Scalar_Value,
    kind: Ir_Scalar_Kind,
    abstract: Lower_Abstract_Kind,
    span: Diag_Span,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Abstract arithmetic is performed in i64/f64, so overflow is only detected
    // when the result is narrowed back.
    if abstract == .Int {
        a, a_ok := lower_scalar_numeric_to_i64(lhs)
        if !a_ok {
            lower_report(l, span, "internal-error", "internal error: abstract integer operand")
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
                lower_report(l, span, "internal-error", "internal error: shift amount type")
                return nil, false
            }
            if op == .Shift_Left {
                if shift >= 64 {
                    lower_report(l, span, "const-eval", "shift amount must be less than 64")
                    return nil, false
                }
                res := i128(a) << uint(shift)
                checked, ok := lower_const_i64_checked(l, res, span)
                if !ok {
                    return nil, false
                }
                return checked, true
            }
            // An abstract integer is 64 bits wide, so a larger shift amount is a
            // const-eval error exactly as it is for the left shift above.
            if shift >= 64 {
                lower_report(l, span, "const-eval", "shift amount must be less than 64")
                return nil, false
            }
            return a >> shift, true
        }
        b, b_ok := lower_scalar_numeric_to_i64(rhs)
        if !b_ok {
            lower_report(l, span, "internal-error", "internal error: abstract integer operand")
            return nil, false
        }
        #partial switch op {
        case .Add:
            res, ok := lower_const_i64_checked(l, i128(a) + i128(b), span)
            if !ok {
                return nil, false
            }
            return res, true
        case .Subtract:
            res, ok := lower_const_i64_checked(l, i128(a) - i128(b), span)
            if !ok {
                return nil, false
            }
            return res, true
        case .Multiply:
            res, ok := lower_const_i64_checked(l, i128(a) * i128(b), span)
            if !ok {
                return nil, false
            }
            return res, true
        case .Divide:
            if b == 0 {
                lower_report(l, span, "division-by-zero", "division by zero in constant expression")
                return nil, false
            }
            res, ok := lower_const_i64_checked(l, i128(a) / i128(b), span)
            if !ok {
                return nil, false
            }
            return res, true
        case .Modulo:
            if b == 0 {
                lower_report(
                    l,
                    span,
                    "division-by-zero",
                    "remainder by zero in constant expression",
                )
                return nil, false
            }
            res := i128(a) % i128(b)
            checked, ok := lower_const_i64_checked(l, res, span)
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
            lower_report(l, span, "internal-error", "internal error: logical operator on integers")
            return nil, false
        }
    }
    if abstract == .Float {
        a, a_ok := lower_scalar_value_to_f64(lhs)
        b, b_ok := lower_scalar_value_to_f64(rhs)
        if !a_ok || !b_ok {
            lower_report(l, span, "internal-error", "internal error: abstract float operand")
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
            lower_report(l, span, "invalid-operator", "invalid operator for abstract float")
            return nil, false
        }
        if !lower_const_float_representable(result, .F32, .Float) {
            lower_report(l, span, "const-eval", "floating-point constant result is not finite")
            return nil, false
        }
        return result, true
    }

    // Concrete scalar kinds.
    if kind == .Bool {
        a, a_ok := lhs.(bool)
        b, b_ok := rhs.(bool)
        if !a_ok || !b_ok {
            lower_report(l, span, "internal-error", "internal error: boolean operand")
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
            lower_report(l, span, "invalid-operator", "invalid operator for boolean values")
            return nil, false
        }
    }

    if ir_scalar_kind_is_float(kind) {
        a, _ := lower_scalar_value_to_f64(lhs)
        b, _ := lower_scalar_value_to_f64(rhs)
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
            lower_report(l, span, "invalid-operator", "invalid operator for floating-point values")
            return nil, false
        }
        if !lower_const_float_representable(result, kind, .None) {
            lower_report(
                l,
                span,
                "const-eval",
                "floating-point constant result is not representable",
            )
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
    if ir_scalar_kind_is_integer(kind) {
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
                lower_report(l, span, "internal-error", "internal error: shift amount type")
                return nil, false
            }
            width: u64 = kind == .I64 || kind == .U64 ? 64 : 32
            if shift >= width {
                lower_report(l, span, "const-eval", "shift amount must be less than %d", width)
                return nil, false
            }
            #partial switch kind {
            case .I32:
                a, a_ok := lhs.(i32)
                if !a_ok {
                    lower_report(l, span, "internal-error", "internal error: shift operand")
                    return nil, false
                }
                if op == .Shift_Left {
                    res := i128(a) << uint(shift)
                    if res < i128(min(i32)) || res > i128(max(i32)) {
                        lower_report(l, span, "const-eval", "left shift overflows i32")
                        return nil, false
                    }
                    return i32(res), true
                }
                return a >> u32(shift), true
            case .U32:
                a, a_ok := lhs.(u32)
                if !a_ok {
                    lower_report(l, span, "internal-error", "internal error: shift operand")
                    return nil, false
                }
                if op == .Shift_Left {
                    res := u64(a) << uint(shift)
                    if res > u64(max(u32)) {
                        lower_report(l, span, "const-eval", "left shift overflows u32")
                        return nil, false
                    }
                    return u32(res), true
                }
                return a >> u32(shift), true
            case .I64:
                a, a_ok := lhs.(i64)
                if !a_ok {
                    lower_report(l, span, "internal-error", "internal error: shift operand")
                    return nil, false
                }
                if op == .Shift_Left {
                    res := i128(a) << uint(shift)
                    if res < i128(min(i64)) || res > i128(max(i64)) {
                        lower_report(l, span, "const-eval", "left shift overflows i64")
                        return nil, false
                    }
                    return i64(res), true
                }
                return a >> shift, true
            case .U64:
                a, a_ok := lhs.(u64)
                if !a_ok {
                    lower_report(l, span, "internal-error", "internal error: shift operand")
                    return nil, false
                }
                if op == .Shift_Left {
                    res := u128(a) << uint(shift)
                    if res > u128(max(u64)) {
                        lower_report(l, span, "const-eval", "left shift overflows u64")
                        return nil, false
                    }
                    return u64(res), true
                }
                return a >> shift, true
            }
        }

        // Comparison operators work on same-type operands; the signedness of the
        // result kind decides which comparison is performed.
        if op == .Equal ||
           op == .Not_Equal ||
           op == .Less ||
           op == .Less_Equal ||
           op == .Greater ||
           op == .Greater_Equal {
            a_i, a_ok := lower_scalar_signed_value(lhs)
            b_i, b_ok := lower_scalar_signed_value(rhs)
            if !a_ok || !b_ok {
                lower_report(
                    l,
                    span,
                    "internal-error",
                    "internal error: integer comparison operand",
                )
                return nil, false
            }
            unsigned := kind == .U32 || kind == .U64
            if unsigned {
                a_u := lower_scalar_to_u64(lhs)
                b_u := lower_scalar_to_u64(rhs)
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

        // Integer arithmetic wraps in the width of the result kind, except for the
        // signed division and remainder corner case that traps in hardware.
        if kind == .I32 {
            a, a_ok := lhs.(i32)
            b, b_ok := rhs.(i32)
            if !a_ok || !b_ok {
                lower_report(l, span, "internal-error", "internal error: integer operand")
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
                    lower_report(
                        l,
                        span,
                        "division-by-zero",
                        "division by zero in constant expression",
                    )
                    return nil, false
                }
                if a == min(i32) && b == -1 {
                    return min(i32), true
                }
                return a / b, true
            case .Modulo:
                if b == 0 {
                    lower_report(
                        l,
                        span,
                        "division-by-zero",
                        "remainder by zero in constant expression",
                    )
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
                lower_report(l, span, "invalid-operator", "invalid operator for i32 values")
                return nil, false
            }
        }
        if kind == .U32 {
            a, a_ok := lhs.(u32)
            b, b_ok := rhs.(u32)
            if !a_ok || !b_ok {
                lower_report(l, span, "internal-error", "internal error: integer operand")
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
                    lower_report(
                        l,
                        span,
                        "division-by-zero",
                        "division by zero in constant expression",
                    )
                    return nil, false
                }
                return a / b, true
            case .Modulo:
                if b == 0 {
                    lower_report(
                        l,
                        span,
                        "division-by-zero",
                        "remainder by zero in constant expression",
                    )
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
                lower_report(l, span, "invalid-operator", "invalid operator for u32 values")
                return nil, false
            }
        }
        if kind == .I64 {
            a, a_ok := lhs.(i64)
            b, b_ok := rhs.(i64)
            if !a_ok || !b_ok {
                lower_report(l, span, "internal-error", "internal error: integer operand")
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
                    lower_report(
                        l,
                        span,
                        "division-by-zero",
                        "division by zero in constant expression",
                    )
                    return nil, false
                }
                if a == min(i64) && b == -1 {
                    return min(i64), true
                }
                return a / b, true
            case .Modulo:
                if b == 0 {
                    lower_report(
                        l,
                        span,
                        "division-by-zero",
                        "remainder by zero in constant expression",
                    )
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
                lower_report(l, span, "invalid-operator", "invalid operator for i64 values")
                return nil, false
            }
        }
        if kind == .U64 {
            a, a_ok := lhs.(u64)
            b, b_ok := rhs.(u64)
            if !a_ok || !b_ok {
                lower_report(l, span, "internal-error", "internal error: integer operand")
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
                    lower_report(
                        l,
                        span,
                        "division-by-zero",
                        "division by zero in constant expression",
                    )
                    return nil, false
                }
                return a / b, true
            case .Modulo:
                if b == 0 {
                    lower_report(
                        l,
                        span,
                        "division-by-zero",
                        "remainder by zero in constant expression",
                    )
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
                lower_report(l, span, "invalid-operator", "invalid operator for u64 values")
                return nil, false
            }
        }
    }
    lower_report(l, span, "invalid-operator", "unsupported constant operation")
    return nil, false
}

/*
Widens an integer scalar value to `i64` without range checking.

Returns `ok = false` for floats and booleans.
*/
@(private = "file")
lower_scalar_numeric_to_i64 :: proc(v: Ir_Scalar_Value) -> (i64, bool) {
    // A u64 keeps its bit pattern, so the caller sees the two's complement value
    // instead of a range error.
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
Converts an integer scalar value to `i64` for signed comparison.

Returns `ok = false` for floats and booleans.
*/
@(private = "file")
lower_scalar_signed_value :: proc(v: Ir_Scalar_Value) -> (i64, bool) {
    // Same widening as `lower_scalar_numeric_to_i64`; the name says how the caller
    // uses the result, namely for signed comparisons.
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
Converts an integer scalar value to `u64` for unsigned comparison.

Note: values that are not integers convert to zero, so callers check the
kind first.
*/
@(private = "file")
lower_scalar_to_u64 :: proc(v: Ir_Scalar_Value) -> u64 {
    // Signed values are truncated to the width of their own type before widening,
    // so the unsigned comparison sees the right bit pattern.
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
Normalizes scalar leaves produced from a default-shaped abstract constant
(for example a zero-expanded abstract vector) back to the abstract
representation (f64 for abstract float, i64 for abstract int).
*/
lower_abstract_normalize_const :: proc(
    value: Ir_Const_Value,
    abstract: Lower_Abstract_Kind,
) -> Ir_Const_Value {
    // Leaves of a zero-expanded default-shaped constant arrive concrete (f32, i32,
    // ...), while the abstract kinds are f64 and i64, so those are what the leaves
    // are converted to.
    if abstract == .None {
        return value
    }
    #partial switch v in value {
    case Ir_Const_Scalar:
        if abstract == .Float {
            if _, is_f64 := v.value.(f64); is_f64 {
                return v
            }
            if f, ok := lower_scalar_value_to_f64(v.value); ok {
                return Ir_Const_Scalar{f}
            }
        } else {
            #partial switch x in v.value {
            case i64:
                return v
            case i32:
                return Ir_Const_Scalar{i64(x)}
            case u32:
                return Ir_Const_Scalar{i64(x)}
            case u64:
                return Ir_Const_Scalar{i64(x)}
            }
        }
    case Ir_Const_Composite:
        comps := make([]Ir_Const_Value, len(v.components))
        for comp, i in v.components {
            comps[i] = lower_abstract_normalize_const(comp, abstract)
        }
        return Ir_Const_Composite{components = comps}
    }
    return value
}

/*
Returns the scalar leaf of an abstract scalar value.

A zero-valued abstract scalar, such as the result of `vec2().x`, carries no
leaf yet; it becomes the abstract zero leaf, `i64` or `f64`.

Returns:

- `leaf`: Scalar leaf of the value.
- `ok`: false when the payload is not a scalar at all.
*/
lower_abstract_scalar_leaf :: proc(val: Lower_Value) -> (leaf: Ir_Scalar_Value, ok: bool) {
    #partial switch v in val.const_val {
    case Ir_Const_Scalar:
        return v.value, true
    case Ir_Const_Zero:
        // The abstract kinds are the widenest ones, so the zero leaf matches them.
        if val.ty.abstract == .Float {
            return f64(0), true
        }
        return i64(0), true
    }
    return nil, false
}

/*
Flattens a constant into its scalar leaves, in declaration order.

Note: a symbolic zero is expanded through `ty` first, but a zero nested
inside a composite cannot be expanded here and fails the collection.
*/
lower_const_leaves :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
    value: Ir_Const_Value,
) -> (
    []Ir_Scalar_Value,
    bool,
) {
    // Expanding first means a symbolic zero of a known type still yields usable
    // leaves. The result is arena allocated, like every other lowering value.
    expanded := lower_const_expand_zero(l, ty, value)
    leaves: [dynamic]Ir_Scalar_Value
    leaves.allocator = l.module.allocator
    if !lower_collect_leaves_into(expanded, &leaves) {
        return nil, false
    }
    return leaves[:], true
}

/*
Appends the scalar leaves of `value` to `out`.

Returns false when a leaf cannot be expanded, which happens for `Const_Zero`
and for an empty union.
*/
@(private = "file")
lower_collect_leaves_into :: proc(value: Ir_Const_Value, out: ^[dynamic]Ir_Scalar_Value) -> bool {
    // A symbolic zero needs its type to expand, which this walk does not have, so
    // it stops the collection.
    #partial switch v in value {
    case Ir_Const_Scalar:
        append(out, v.value)
        return true
    case Ir_Const_Composite:
        for comp in v.components {
            if !lower_collect_leaves_into(comp, out) {
                return false
            }
        }
        return true
    case Ir_Const_Zero:
        return false
    }
    return false
}

/*
Folds a binary operator over constant operands.

Inputs:

- `op`: operator to apply.
- `a`, `b`: constant operand values.
- `a_ty`, `b_ty`: operand types.
- `result_ty`: type of the result expression.
- `span`: span used for diagnostics.

Returns the folded constant and whether folding succeeded.

Note: matrix products with non-scalar operands are not element-wise and are
left to the backend, so this returns false for them.
*/
lower_const_binary_fold :: proc(
    l: ^Lower_Context,
    op: Ir_Binary_Op,
    a, b: ^Lower_Value,
    a_ty, b_ty: Ir_Type_Handle,
    result_ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    Ir_Const_Value,
    bool,
) {
    a_leaves, a_ok := lower_const_leaves(l, a_ty, a.const_val)
    b_leaves, b_ok := lower_const_leaves(l, b_ty, b.const_val)
    if !a_ok || !b_ok {
        return Ir_Const_Zero{}, false
    }
    if len(a_leaves) == 0 || len(b_leaves) == 0 {
        return Ir_Const_Zero{}, false
    }

    // Matrix multiplication with non-scalar operands is not element-wise.
    if op == .Multiply {
        a_is_matrix := lower_type_is_matrix(l, a_ty)
        b_is_matrix := lower_type_is_matrix(l, b_ty)
        if a_is_matrix && b_is_matrix {
            return Ir_Const_Zero{}, false
        }
        if a_is_matrix || b_is_matrix {
            other_count := a_is_matrix ? len(b_leaves) : len(a_leaves)
            if other_count > 1 {
                return Ir_Const_Zero{}, false
            }
        }
    }

    // Determine scalar kind of the operation from the operand shapes.
    op_kind, op_kind_ok := lower_type_scalar_kind(l, a_ty)
    if !op_kind_ok {
        lower_report(l, span, "invalid-operator", "unsupported constant operand type")
        return Ir_Const_Zero{}, false
    }
    abstract := Lower_Abstract_Kind.None
    if a.ty.abstract != .None {
        abstract = a.ty.abstract
    } else if b.ty.abstract != .None {
        abstract = b.ty.abstract
    }

    result_inner := ir_type_get(l.module, result_ty).inner
    result_is_vector := false
    if _, is_vec := result_inner.(Ir_Vector_Type); is_vec {
        result_is_vector = true
    }

    count := max(len(a_leaves), len(b_leaves))
    if len(a_leaves) != len(b_leaves) && len(a_leaves) != 1 && len(b_leaves) != 1 {
        lower_report(l, span, "type-mismatch", "operand shapes do not match")
        return Ir_Const_Zero{}, false
    }

    out_leaves := make([]Ir_Scalar_Value, count)
    for i in 0 ..< count {
        lhs := a_leaves[len(a_leaves) == 1 ? 0 : i]
        rhs := b_leaves[len(b_leaves) == 1 ? 0 : i]
        result, ok := lower_scalar_binary_op(l, op, lhs, rhs, op_kind, abstract, span)
        if !ok {
            return Ir_Const_Zero{}, false
        }
        out_leaves[i] = result
    }

    if count == 1 && !result_is_vector {
        return Ir_Const_Scalar{out_leaves[0]}, true
    }
    comps := make([]Ir_Const_Value, count)
    for leaf, i in out_leaves {
        comps[i] = Ir_Const_Scalar{leaf}
    }
    return Ir_Const_Composite{components = comps}, true
}

/*
Folds a unary operator over a constant operand.

Inputs:

- `op`: operator to apply.
- `val`: constant operand.
- `ty`: operand type.
- `span`: span used for diagnostics.

Returns the folded constant and whether folding succeeded.
*/
lower_const_unary_fold :: proc(
    l: ^Lower_Context,
    op: Ir_Unary_Op,
    val: ^Lower_Value,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    Ir_Const_Value,
    bool,
) {
    // Every leaf of the operand is folded with the same operator, so scalars and
    // vectors share one code path.
    leaves, leaves_ok := lower_const_leaves(l, ty, val.const_val)
    if !leaves_ok {
        return Ir_Const_Zero{}, false
    }
    kind, kind_ok := lower_type_scalar_kind(l, ty)
    if !kind_ok {
        lower_report(l, span, "invalid-operator", "unsupported unary operand type")
        return Ir_Const_Zero{}, false
    }
    out := make([]Ir_Scalar_Value, len(leaves))
    for leaf, i in leaves {
        #partial switch op {
        case .Logical_Not:
            b, is_bool := leaf.(bool)
            if !is_bool {
                lower_report(l, span, "invalid-operator", "'!' requires a boolean operand")
                return Ir_Const_Zero{}, false
            }
            out[i] = !b
        case .Bitwise_Not:
            // An abstract integer has no width yet, so `~` folds in i64.
            if val.ty.abstract == .Int {
                v, ok := lower_scalar_numeric_to_i64(leaf)
                if !ok {
                    return Ir_Const_Zero{}, false
                }
                out[i] = ~v
                continue
            }
            #partial switch kind {
            case .I32:
                v, ok := leaf.(i32)
                if !ok {
                    return Ir_Const_Zero{}, false
                }
                out[i] = ~v
            case .U32:
                v, ok := leaf.(u32)
                if !ok {
                    return Ir_Const_Zero{}, false
                }
                out[i] = ~v
            case .I64:
                v, ok := leaf.(i64)
                if !ok {
                    return Ir_Const_Zero{}, false
                }
                out[i] = ~v
            case .U64:
                v, ok := leaf.(u64)
                if !ok {
                    return Ir_Const_Zero{}, false
                }
                out[i] = ~v
            case:
                lower_report(l, span, "invalid-operator", "'~' requires an integer operand")
                return Ir_Const_Zero{}, false
            }
        case .Negate:
            // Abstract operands negate in their own fold width; concrete operands
            // negate in theirs, and unsigned kinds are rejected below because WGSL
            // has no unary minus for them.
            if val.ty.abstract == .Int {
                v, ok := lower_scalar_numeric_to_i64(leaf)
                if !ok {
                    return Ir_Const_Zero{}, false
                }
                out[i] = -v
            } else if val.ty.abstract == .Float {
                v, ok := lower_scalar_value_to_f64(leaf)
                if !ok {
                    return Ir_Const_Zero{}, false
                }
                out[i] = -v
            } else {
                #partial switch kind {
                case .I32:
                    v, ok := leaf.(i32)
                    if !ok {
                        return Ir_Const_Zero{}, false
                    }
                    out[i] = -v
                case .F32:
                    v, ok := leaf.(f32)
                    if !ok {
                        return Ir_Const_Zero{}, false
                    }
                    out[i] = -v
                case .F16:
                    v, ok := leaf.(f16)
                    if !ok {
                        return Ir_Const_Zero{}, false
                    }
                    out[i] = -v
                case .I64:
                    v, ok := leaf.(i64)
                    if !ok {
                        return Ir_Const_Zero{}, false
                    }
                    out[i] = -v
                case .F64:
                    v, ok := leaf.(f64)
                    if !ok {
                        return Ir_Const_Zero{}, false
                    }
                    out[i] = -v
                case:
                    lower_report(
                        l,
                        span,
                        "invalid-operator",
                        "unary '-' requires a signed numeric operand",
                    )
                    return Ir_Const_Zero{}, false
                }
            }
        }
    }
    // A scalar operand folds back into a scalar constant; anything else keeps its
    // composite shape.
    if len(out) == 1 && lower_type_is_scalar(l, ty) {
        return Ir_Const_Scalar{out[0]}, true
    }
    comps := make([]Ir_Const_Value, len(out))
    for leaf, i in out {
        comps[i] = Ir_Const_Scalar{leaf}
    }
    return Ir_Const_Composite{components = comps}, true
}
