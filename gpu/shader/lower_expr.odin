package shader

/*
Expression lowering for the WGSL front end.

Walks parsed WGSL expression syntax and produces typed IR values, folding
constants and abstract numerics where WGSL requires it. The file is laid out in
the order lowering follows: value and type representation, literals and
identifiers, pointer (lvalue) analysis used by assignments and address-of, then
unary and binary operators with their shape and abstract-kind rules.

Diagnostics are reported through `lower_report` on `l`. Lowering routines return
a `Lower_Value` plus an `ok` flag; the flag is the authority on whether the value
can be used, because a failed routine has already reported why.
*/

/*
Abstract numeric kind of a value. `None` means concrete; `Int` and `Float`
mark abstract-int and abstract-float values that only materialize to their
default concrete type when needed.
*/
Lower_Abstract_Kind :: enum u8 {
    // concrete value
    None,
    // abstract-int (defaults to i32)
    Int,
    // abstract-float (defaults to f32)
    Float,
}

/*
Value type: the concrete IR type plus its abstractness. `ty` carries the shape
used by operators and layout; `abstract` records whether the value still takes
part in abstract numeric inference.
*/
Lower_VType :: struct {
    // Concrete IR type. For abstract values this is the default concrete shape
    // (i32/f32-based) used to describe the value's shape.
    ty:       Ir_Type_Handle,
    // Abstract kind of the value; `None` when concrete.
    abstract: Lower_Abstract_Kind,
}

/*
Lowered expression value. A value can be known at lowering time (`is_const`)
without carrying an IR expression; `expr` is only valid when `has_expr` is
set. `const_expr` marks real WGSL const-expressions, where early evaluation
rules apply.
*/
Lower_Value :: struct {
    // value type including abstractness
    ty:         Lower_VType,
    // IR expression when `has_expr`
    expr:       Ir_Expr_Handle,
    // whether `expr` is valid
    has_expr:   bool,
    // value is known at lowering time
    is_const:   bool,
    // expression is a WGSL const-expression (early evaluation applies)
    const_expr: bool,
    // constant payload when `is_const`
    const_val:  Ir_Const_Value,
}

/*
Returns the void value used for statements and void-returning calls.
*/
lower_value_void :: proc() -> Lower_Value {
    // Void is encoded as the invalid type sentinel with no payload.
    return Lower_Value{ty = Lower_VType{ty = INVALID_TYPE}}
}

/*
Wraps an IR expression handle as a runtime value.

Returns:

- A `Lower_Value` with `has_expr` set and no constant payload.
*/
lower_value_runtime :: proc(ty: Ir_Type_Handle, expr: Ir_Expr_Handle) -> Lower_Value {
    // Runtime values carry an expression and no constant payload.
    return Lower_Value{ty = Lower_VType{ty = ty}, expr = expr, has_expr = true}
}

/*
Wraps a constant payload as a value with no IR expression.

Note:

- Sets both `is_const` and `const_expr`, so the result is usable in constant
  contexts.
*/
lower_value_const :: proc(ty: Ir_Type_Handle, cv: Ir_Const_Value) -> Lower_Value {
    // Constant payloads are usable in const contexts without materialization.
    return Lower_Value {
        ty         = Lower_VType{ty = ty},
        is_const   = true,
        const_expr = true,
        const_val  = cv,
    }
}

/*
Reports whether `v` is the void value (an invalid type handle).
*/
lower_value_is_void :: proc(v: Lower_Value) -> bool {
    // Only the invalid type sentinel marks a void value.
    return v.ty.ty == INVALID_TYPE
}

// Entry point

/*
Lowers `expr` to a value.

Returns:

- The lowered value and whether lowering succeeded.

Note:

- `const_expr` is refreshed from the syntax tree, so runtime `let` bindings
  never count as const-expressions.
*/
lower_eval_expr :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr) -> (Lower_Value, bool) {
    val, ok := lower_eval_expr_impl(l, expr)
    // Refresh `const_expr` now that the syntax node is known.
    if ok && val.is_const {
        val.const_expr = lower_expr_is_const_expr(l, expr)
    }
    return val, ok
}

/*
Dispatches one expression syntax node to its lowering routine.

Returns:

- The lowered value and success flag; unhandled kinds report an internal
  error.
*/
@(private = "file")
lower_eval_expr_impl :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr) -> (Lower_Value, bool) {
    // Dispatch on the syntax node kind.
    #partial switch kind in expr.kind {
    case Wgsl_Expr_Literal:
        return lower_literal(l, kind, expr.span)
    case Wgsl_Expr_Ident:
        return lower_ident_value(l, kind.ident, expr.span)
    case Wgsl_Expr_Call:
        return lower_call(l, kind, expr.span)
    case Wgsl_Expr_Unary:
        return lower_unary_expr(l, kind, expr.span)
    case Wgsl_Expr_Binary:
        return lower_binary_expr(l, kind, expr.span)
    case Wgsl_Expr_Index:
        return lower_index_value(l, kind, expr.span)
    case Wgsl_Expr_Member:
        return lower_member_value(l, kind, expr.span)
    }
    lower_report(l, expr.span, "internal-error", "internal error: unhandled expression")
    return {}, false
}

/*
Evaluates `expr` with a contextual type hint. The hint is used to resolve
zero-value constructors such as `vec2()` in `let v: vec2<f32> = vec2();`.
Incompatible hints are ignored.
*/
lower_eval_expr_hint :: proc(
    l: ^Lower_Context,
    expr: ^Wgsl_Expr,
    hint: Ir_Type_Handle,
) -> (Lower_Value, bool) {
    val, ok := lower_eval_expr_hint_impl(l, expr, hint)
    // Refresh `const_expr` now that the syntax node is known.
    if ok && val.is_const {
        val.const_expr = lower_expr_is_const_expr(l, expr)
    }
    return val, ok
}

/*
Applies a contextual type hint before lowering `expr`.

Only constructor calls consume the hint (zero-value constructors such as
`vec2()`); all other expressions lower through `lower_eval_expr`.
*/
@(private = "file")
lower_eval_expr_hint_impl :: proc(
    l: ^Lower_Context,
    expr: ^Wgsl_Expr,
    hint: Ir_Type_Handle,
) -> (Lower_Value, bool) {
    if hint == INVALID_TYPE {
        return lower_eval_expr(l, expr)
    }
    // Only constructor calls can consume the hint.
    #partial switch kind in expr.kind {
    case Wgsl_Expr_Call:
        return lower_call_hinted(l, kind, hint, expr.span)
    case:
        return lower_eval_expr(l, expr)
    }
}

/*
Returns whether `expr` is a const-expression in the current context. Runtime
`let` bindings are intentionally not const-expressions even if their value is
known, so early-evaluation errors only trigger for actual const/override
contexts.
*/
lower_expr_is_const_expr :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr) -> bool {
    if expr == nil {
        return false
    }
    // An expression is const only when every part of it is.
    #partial switch kind in expr.kind {
    case Wgsl_Expr_Literal:
        return true
    case Wgsl_Expr_Ident:
        if len(kind.ident.template_args) > 0 {
            return false
        }
        if l.fn != nil {
            if local, found := lower_lookup_local(l, kind.ident.name); found {
                return local.is_const_expr
            }
        }
        if sym, found := l.symbols[kind.ident.name]; found {
            return sym.kind == .Const
        }
        return false
    case Wgsl_Expr_Unary:
        return lower_expr_is_const_expr(l, kind.operand)
    case Wgsl_Expr_Binary:
        return lower_expr_is_const_expr(l, kind.left) && lower_expr_is_const_expr(l, kind.right)
    case Wgsl_Expr_Index:
        return lower_expr_is_const_expr(l, kind.base) && lower_expr_is_const_expr(l, kind.index)
    case Wgsl_Expr_Member:
        return lower_expr_is_const_expr(l, kind.base)
    case Wgsl_Expr_Call:
        // User function calls are never const-expressions.
        if sym, found := l.symbols[kind.callee.name]; found && sym.kind == .Ir_Function {
            return false
        }
        for arg in kind.args {
            if !lower_expr_is_const_expr(l, arg) {
                return false
            }
        }
        return true
    }
    return false
}

// Literals

/*
Lowers a scalar literal, applying range checks and abstract typing.

Returns:

- The constant value and `true`, or a zero value and `false` after reporting a
  diagnostic.

Note:

- String literals and 64-bit floating-point literals are rejected as
  unsupported; 64-bit integer literals are accepted.
*/
lower_literal :: proc(
    l: ^Lower_Context,
    lit: Wgsl_Expr_Literal,
    span: Diag_Span,
) -> (Lower_Value, bool) {
    // Booleans are always concrete constants.
    if lit.is_bool {
        return Lower_Value {
                ty = Lower_VType{ty = lower_type_scalar(l, .Bool)},
                is_const = true,
                const_val = Ir_Const_Scalar{lit.bool_value},
            }, true
    }
    if lit.is_string {
        lower_report(l, span, "unsupported", "string literals are not supported yet")
        return {}, false
    }
    // Floating-point literal with range checks per kind.
    if lit.is_float {
        #partial switch lit.number_kind {
        // An abstract float keeps its f64 payload until materialized.
        case .Abstract_Float:
            return Lower_Value {
                    ty = Lower_VType{ty = lower_type_scalar(l, .F32), abstract = .Float},
                    is_const = true,
                    const_val = Ir_Const_Scalar{lit.float_value},
                }, true
        case .F32:
            value := lit.float_value
            if abs(value) >= 3.4028235677973366e38 {
                lower_report(
                    l,
                    span,
                    "out-of-range",
                    "floating-point literal is out of range for f32",
                )
                return {}, false
            }
            return lower_value_const(lower_type_scalar(l, .F32), Ir_Const_Scalar{f32(value)}), true
        case .F16:
            value := lit.float_value
            if abs(value) >= 65520.0 {
                lower_report(
                    l,
                    span,
                    "out-of-range",
                    "floating-point literal is out of range for f16",
                )
                return {}, false
            }
            return lower_value_const(lower_type_scalar(l, .F16), Ir_Const_Scalar{f16(value)}), true
        case:
            lower_report(l, span, "unsupported", "64-bit floating-point literals are not supported")
            return {}, false
        }
    }

    // Integer literal.
    raw := lit.int_value
    #partial switch lit.number_kind {
    case .Abstract_Int:
        if raw > u64(max(i64)) {
            lower_report(
                l,
                span,
                "out-of-range",
                "integer literal is out of range for an abstract integer",
            )
            return {}, false
        }
        return Lower_Value {
                ty = Lower_VType{ty = lower_type_scalar(l, .I32), abstract = .Int},
                is_const = true,
                const_val = Ir_Const_Scalar{i64(raw)},
            }, true
    case .I32:
        if raw > u64(max(i32)) {
            lower_report(l, span, "out-of-range", "integer literal is out of range for i32")
            return {}, false
        }
        return lower_value_const(lower_type_scalar(l, .I32), Ir_Const_Scalar{i32(raw)}), true
    case .U32:
        if raw > u64(max(u32)) {
            lower_report(l, span, "out-of-range", "integer literal is out of range for u32")
            return {}, false
        }
        return lower_value_const(lower_type_scalar(l, .U32), Ir_Const_Scalar{u32(raw)}), true
    case .I64:
        if raw > u64(max(i64)) {
            lower_report(l, span, "out-of-range", "integer literal is out of range for i64")
            return {}, false
        }
        return lower_value_const(lower_type_scalar(l, .I64), Ir_Const_Scalar{i64(raw)}), true
    case .U64:
        return lower_value_const(lower_type_scalar(l, .U64), Ir_Const_Scalar{u64(raw)}), true
    case:
        lower_report(l, span, "unsupported", "64-bit integer literals are not supported")
        return {}, false
    }
}

// Identifiers and local bindings

/*
Lowers an identifier used as a value. Resolution order: locals (loading
through pointers), ray-query predeclared constants, then module-scope `const`,
`override` and global variables.

Returns:

- The value, or `false` after reporting a diagnostic.
*/
lower_ident_value :: proc(
    l: ^Lower_Context,
    ident: Wgsl_Ident_Template,
    span: Diag_Span,
) -> (Lower_Value, bool) {
    if len(ident.template_args) > 0 {
        lower_report(
            l,
            span,
            "invalid-expression",
            "unexpected template arguments on '%s'",
            ident.name,
        )
        return {}, false
    }
    // Locals shadow module-scope names and load through their pointer.
    name := ident.name

    if l.fn != nil {
        if local, found := lower_lookup_local(l, name); found {
            if l.const_ctx && !local.is_const_expr {
                lower_report(
                    l,
                    span,
                    "not-constant",
                    "'%s' cannot be used in a constant expression",
                    name,
                )
                return {}, false
            }
            if local.is_pointer {
                if l.const_ctx {
                    lower_report(
                        l,
                        span,
                        "not-constant",
                        "variable '%s' cannot be used in a constant expression",
                        name,
                    )
                    return {}, false
                }
                ptr_info, _ := lower_type_pointer_info(l, local.ty)
                load := ir_add_expression(l.module, Ir_Expression {
                        kind = Ir_Expr_Load{pointer = local.ptr},
                        ty = ptr_info.base,
                        span = span,
                    })
                return lower_value_runtime(ptr_info.base, load), true
            }
            return local.value, true
        }
    }

    // Ray-query flag and intersection constants are plain u32 values.
    if value, is_ray_constant := lower_ray_query_predeclared_constant(name); is_ray_constant {
        return lower_value_const(lower_type_scalar(l, .U32), Ir_Const_Scalar{value}), true
    }

    // Module-scope declarations.
    if sym, found := l.symbols[name]; found {
        #partial switch sym.kind {
        case .Const:
            // Resolve on demand; a failed resolution has already reported an error.
            lower_resolve_const_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            if sym.const_value.ty.abstract != .None {
                return Lower_Value {
                        ty        = sym.const_value.ty,
                        is_const  = true,
                        const_val = sym.const_value.const_val,
                    }, true
            }
            c := l.module.constants[int(sym.const_handle)]
            expr := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Constant{constant = sym.const_handle},
                ty = sym.ty,
                span = span,
            })
            return Lower_Value {
                    ty = Lower_VType{ty = sym.ty},
                    expr = expr,
                    has_expr = true,
                    is_const = true,
                    const_val = c.value,
                }, true
        case .Ir_Override:
            if l.const_ctx && !l.allow_overrides {
                lower_report(
                    l,
                    span,
                    "not-constant",
                    "override '%s' cannot be used in a constant expression",
                    name,
                )
                return {}, false
            }
            lower_resolve_override_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            expr := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Override{handle = sym.override_handle},
                ty = sym.ty,
                span = span,
            })
            return lower_value_runtime(sym.ty, expr), true
        case .Global:
            lower_resolve_global_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            g := l.module.globals[int(sym.global_handle)]
            lower_record_global_ref(l, sym.global_handle)
            // Handles are referenced directly; other globals load through a pointer.
            if g.address_space == .Handle {
                expr := ir_add_expression(l.module, Ir_Expression {
                    kind = Ir_Expr_Global_Reference{global = sym.global_handle},
                    ty = g.ty,
                    span = span,
                })
                return lower_value_runtime(g.ty, expr), true
            }
            if l.const_ctx {
                lower_report(
                    l,
                    span,
                    "not-constant",
                    "variable '%s' cannot be used in a constant expression",
                    name,
                )
                return {}, false
            }
            ptr_ty := lower_type_pointer(l, g.ty, g.address_space, g.access)
            ptr := ir_add_expression(l.module, Ir_Expression {
                    kind = Ir_Expr_Global_Reference{global = sym.global_handle},
                    ty = ptr_ty,
                    span = span,
                })
            load := ir_add_expression(l.module, Ir_Expression {
                    kind = Ir_Expr_Load{pointer = ptr},
                    ty = g.ty,
                    span = span,
                })
            return lower_value_runtime(g.ty, load), true
        case .Ir_Function:
            lower_report(l, span, "invalid-expression", "function '%s' must be called", name)
            return {}, false
        case .Struct, .Alias:
            lower_report(l, span, "invalid-expression", "type '%s' cannot be used as a value", name)
            return {}, false
        }
    }

    lower_report(l, span, "unknown-identifier", "unknown identifier '%s'", name)
    return {}, false
}

/*
Maps a predeclared ray-query constant name to its `u32` value.

Returns:

- The constant value and whether `name` is one of them.
*/
lower_ray_query_predeclared_constant :: proc(name: string) -> (u32, bool) {
    // Values match the WGSL ray-query flag and intersection enumerants.
    switch name {
    case "RAY_FLAG_NONE":
        return 0x00, true
    case "RAY_FLAG_FORCE_OPAQUE":
        return 0x01, true
    case "RAY_FLAG_FORCE_NO_OPAQUE":
        return 0x02, true
    case "RAY_FLAG_TERMINATE_ON_FIRST_HIT":
        return 0x04, true
    case "RAY_FLAG_SKIP_CLOSEST_HIT_SHADER":
        return 0x08, true
    case "RAY_FLAG_CULL_BACK_FACING":
        return 0x10, true
    case "RAY_FLAG_CULL_FRONT_FACING":
        return 0x20, true
    case "RAY_FLAG_CULL_OPAQUE":
        return 0x40, true
    case "RAY_FLAG_CULL_NO_OPAQUE":
        return 0x80, true
    case "RAY_FLAG_SKIP_TRIANGLES":
        return 0x100, true
    case "RAY_FLAG_SKIP_AABBS":
        return 0x200, true
    case "RAY_QUERY_INTERSECTION_NONE":
        return 0, true
    case "RAY_QUERY_INTERSECTION_TRIANGLE":
        return 1, true
    case "RAY_QUERY_INTERSECTION_GENERATED":
        return 2, true
    case "RAY_QUERY_INTERSECTION_AABB":
        return 3, true
    }
    return 0, false
}

// Pointers and lvalues

/*
Result of evaluating an expression as an address (pointer).
*/
Lower_Pointer_Result :: struct {
    // IR expression producing the pointer
    expr:       Ir_Expr_Handle,
    // pointer type of `expr`
    ptr_ty:     Ir_Type_Handle,
    // type the pointer points to
    pointee_ty: Ir_Type_Handle,
}

/*
Rebuilds a pointer type for `pointee` with the address space and access mode
of `base_ptr_ty`.
*/
lower_inherit_pointer_type :: proc(
    l: ^Lower_Context,
    base_ptr_ty: Ir_Type_Handle,
    pointee: Ir_Type_Handle,
) -> Ir_Type_Handle {
    // Keep the address space and access mode of the base pointer.
    info, _ := lower_type_pointer_info(l, base_ptr_ty)
    return lower_type_pointer(l, pointee, info.address_space, info.access)
}

/*
Builds a pointer expression at an inherited pointer type.

`ptr_ty` keeps the address space and access mode of `base_ptr_ty`; `access_kind`
and `span` describe the emitted access expression.

Inputs:

- `base_expr`: Reserved for a future base expression; unused today.
- `base_ptr_ty`: Pointer type whose address space and access mode are inherited.
- `pointee`: Type the new pointer points to.
- `access_kind`: Expression kind of the emitted pointer access.
- `span`: Source span recorded on the expression.

Note:

- The routine has no callers yet.
*/
@(private = "file")
lower_make_pointer_expr :: proc(
    l: ^Lower_Context,
    base_expr: Ir_Expr_Handle,
    base_ptr_ty: Ir_Type_Handle,
    pointee: Ir_Type_Handle,
    access_kind: Ir_Expr_Kind,
    span: Diag_Span,
) -> Lower_Pointer_Result {
    // Inherit the address space and access mode from the base pointer.
    ptr_ty := lower_inherit_pointer_type(l, base_ptr_ty, pointee)
    // Emit the access expression at the inherited pointer type.
    ptr := ir_add_expression(l.module, Ir_Expression {
        kind = access_kind,
        ty   = ptr_ty,
        span = span,
    })
    return Lower_Pointer_Result{expr = ptr, ptr_ty = ptr_ty, pointee_ty = pointee}
}

/*
Reports whether calling `call` yields a pointer value. Buffer-view builtins
always do; user functions are tested through their resolved result type.

Note:

- May resolve and cache the callee signature.
*/
lower_call_returns_pointer :: proc(l: ^Lower_Context, call: Wgsl_Expr_Call) -> bool {
    name := call.callee.name
    // Builtin buffer views always produce pointers.
    if name == "bufferView" || name == "bufferArrayView" {
        return true
    }
    // User functions are inspected through their resolved result type.
    if sym, found := l.symbols[name]; found && sym.kind == .Ir_Function {
        if sym.state != 2 {
            lower_resolve_function_signature(l, sym)
        }
        if sym.state != 2 || !sym.has_result {
            return false
        }
        _, is_ptr := lower_type_pointer_info(l, sym.result_ty)
        return is_ptr
    }
    return false
}

/*
Attempts to evaluate `expr` as a pointer (address) without reporting errors of
its own; nested lowering may still emit diagnostics, and callers fall back to
the value path when the result is `false`.
*/
lower_try_eval_pointer :: proc(
    l: ^Lower_Context,
    expr: ^Wgsl_Expr,
) -> (Lower_Pointer_Result, bool) {
    #partial switch kind in expr.kind {
    case Wgsl_Expr_Ident:
        if len(kind.ident.template_args) > 0 {
            return {}, false
        }
        name := kind.ident.name
        if l.fn != nil {
            if local, found := lower_lookup_local(l, name); found {
                if local.is_pointer {
                    info, ok := lower_type_pointer_info(l, local.ty)
                    if !ok {
                        return {}, false
                    }
                    return Lower_Pointer_Result {
                            expr       = local.ptr,
                            ptr_ty     = local.ty,
                            pointee_ty = info.base,
                        }, true
                }
                // A value binding whose type is a pointer (a pointer parameter
                // or a let-bound pointer) can also be used as an address.
                if info, is_ptr := lower_type_pointer_info(l, local.ty); is_ptr {
                    value := local.value
                    pe, ok := lower_ensure_expr(l, &value, expr.span)
                    if !ok {
                        return {}, false
                    }
                    return Lower_Pointer_Result {
                            expr       = pe,
                            ptr_ty     = local.ty,
                            pointee_ty = info.base,
                        },
                        true
                }
            }
        }
        if sym, found := l.symbols[name]; found && sym.kind == .Global {
            lower_resolve_global_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            g := l.module.globals[int(sym.global_handle)]
            lower_record_global_ref(l, sym.global_handle)
            if g.address_space == .Handle {
                return {}, false
            }
            ptr_ty := lower_type_pointer(l, g.ty, g.address_space, g.access)
            ptr := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Global_Reference{global = sym.global_handle},
                ty = ptr_ty,
                span = expr.span,
            })
            return Lower_Pointer_Result{expr = ptr, ptr_ty = ptr_ty, pointee_ty = g.ty}, true
        }
        return {}, false

    case Wgsl_Expr_Unary:
        if kind.op == .Deref {
            val, ok := lower_eval_expr(l, kind.operand)
            if !ok {
                return {}, false
            }
            if val.ty.abstract != .None {
                return {}, false
            }
            info, is_ptr := lower_type_pointer_info(l, val.ty.ty)
            if !is_ptr {
                return {}, false
            }
            pe, eok := lower_ensure_expr(l, &val, expr.span)
            if !eok {
                return {}, false
            }
            return Lower_Pointer_Result{expr = pe, ptr_ty = val.ty.ty, pointee_ty = info.base}, true
        }
        if kind.op == .Addr_Of {
            return lower_try_eval_pointer(l, kind.operand)
        }
        return {}, false

    case Wgsl_Expr_Member:
        return lower_try_eval_pointer_member(l, kind, expr.span)

    case Wgsl_Expr_Index:
        return lower_try_eval_pointer_index(l, kind, expr.span)

    case Wgsl_Expr_Call:
        if !lower_call_returns_pointer(l, kind) {
            return {}, false
        }
        val, ok := lower_eval_expr(l, expr)
        if !ok || val.ty.abstract != .None || lower_value_is_void(val) {
            return {}, false
        }
        info, is_ptr := lower_type_pointer_info(l, val.ty.ty)
        if !is_ptr {
            return {}, false
        }
        pe, eok := lower_ensure_expr(l, &val, expr.span)
        if !eok {
            return {}, false
        }
        return Lower_Pointer_Result{expr = pe, ptr_ty = val.ty.ty, pointee_ty = info.base}, true
    }
    return {}, false
}

/*
Attempts to evaluate a member access as a pointer (lvalue). Struct fields
yield a member pointer; single-component vector swizzles yield an element
pointer when `allow_vector_swizzle` is set.

Returns:

- The pointer result and whether the member is addressable.
*/
@(private = "file")
lower_try_eval_pointer_member :: proc(
    l: ^Lower_Context,
    member: Wgsl_Expr_Member,
    span: Diag_Span,
    allow_vector_swizzle := true,
) -> (
    Lower_Pointer_Result,
    bool,
) {
    // Using a pointer value without a dereference needs an extension.
    if lower_expr_is_pointer_value_without_deref(l, member.base) {
        lower_require_module_feature(l, .Pointer_Composite_Access, span)
    }
    base, ok := lower_try_eval_pointer(l, member.base)
    if !ok {
        return {}, false
    }
    base_inner := ir_type_get(l.module, base.pointee_ty).inner
    // Struct members yield a member pointer.
    if st, is_struct := base_inner.(Ir_Struct_Type); is_struct {
        for member_def, i in st.members {
            if member_def.name == member.field.name {
                ptr_ty := lower_inherit_pointer_type(l, base.ptr_ty, member_def.ty)
                ptr := ir_add_expression(l.module, Ir_Expression {
                    kind = Ir_Expr_Access{base = base.expr, index = u32(i)},
                    ty = ptr_ty,
                    span = span,
                })
                return Lower_Pointer_Result {
                        expr       = ptr,
                        ptr_ty     = ptr_ty,
                        pointee_ty = member_def.ty,
                    },
                    true
            }
        }
        return {}, false
    }
    // Only single-component swizzles name an addressable element.
    if vec, is_vec := base_inner.(Ir_Vector_Type); is_vec {
        if !allow_vector_swizzle {
            return {}, false
        }
        components, size, valid := lower_parse_swizzle(member.field.name, vec.size)
        if !valid || size != 1 {
            return {}, false
        }
        elem_ty := lower_type_scalar(l, vec.scalar)
        idx_ty := lower_type_scalar(l, .U32)
        idx_expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Literal{value = Ir_Scalar_Value(u32(components[0]))},
            ty = idx_ty,
            span = member.field.span,
        })
        ptr_ty := lower_inherit_pointer_type(l, base.ptr_ty, elem_ty)
        ptr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Access_Index{base = base.expr, index = idx_expr},
            ty = ptr_ty,
            span = span,
        })
        return Lower_Pointer_Result{expr = ptr, ptr_ty = ptr_ty, pointee_ty = elem_ty}, true
    }
    return {}, false
}

/*
Bounds-checks a constant index against the static extent of `base_ty`. Vector
and matrix extents are their component and column counts; fixed-size arrays
use their declared length. Pointers resolve to their pointee.

Returns:

- `true` when the index is in range or cannot be checked.
*/
lower_check_index_bounds :: proc(
    l: ^Lower_Context,
    base_ty: Ir_Type_Handle,
    index_val: Lower_Value,
    index_expr: ^Wgsl_Expr,
    span: Diag_Span,
) -> bool {
    if !index_val.is_const || !lower_expr_is_const_expr(l, index_expr) {
        return true
    }
    scalar, is_scalar := index_val.const_val.(Ir_Const_Scalar)
    if !is_scalar {
        return true
    }
    num: i64
    #partial switch v in scalar.value {
    case i32:
        num = i64(v)
    case u32:
        num = i64(v)
    case i64:
        num = v
    case u64:
        if v > u64(max(i64)) {
            lower_report(l, span, "index-out-of-bounds", "index is out of bounds")
            return false
        }
        num = i64(v)
    }
    // Resolve pointers to their pointee type.
    t := ir_type_get(l.module, base_ty)
    resolved_ty := base_ty
    if ptr, is_ptr := t.inner.(Ir_Pointer_Type); is_ptr {
        resolved_ty = ptr.base
        t = ir_type_get(l.module, resolved_ty)
    }
    has_bound := false
    bound: u32
    #partial switch inner in t.inner {
    case Ir_Vector_Type:
        has_bound = true
        bound = u32(inner.size)
    case Ir_Matrix_Type:
        has_bound = true
        bound = u32(inner.columns)
    case Ir_Array_Type:
        if size, ok := inner.size.(Ir_Array_Const); ok {
            has_bound = true
            bound = size.count
        }
    case Ir_Binding_Array_Type:
        if size, ok := inner.size.(Ir_Array_Const); ok {
            has_bound = true
            bound = size.count
        }
    }
    if num < 0 {
        lower_report(l, span, "index-out-of-bounds", "index is out of bounds")
        return false
    }
    if has_bound && u64(num) >= u64(bound) {
        lower_report(l, span, "index-out-of-bounds", "index is out of bounds")
        return false
    }
    return true
}

/*
Reports whether `expr` denotes a pointer value that has not been dereferenced,
so composite access on it needs the pointer-composite extension.

Note:

- Only the syntactic shape is inspected; nothing is reported.
*/
lower_expr_is_pointer_value_without_deref :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr) -> bool {
    if expr == nil {
        return false
    }
    // Only syntactic shapes that still denote an address qualify.
    #partial switch kind in expr.kind {
    case Wgsl_Expr_Ident:
        if len(kind.ident.template_args) > 0 {
            return false
        }
        if l.fn != nil {
            if local, found := lower_lookup_local(l, kind.ident.name); found {
                if local.is_pointer {
                    return false
                }
                // A pointer-typed binding holds an address as its value.
                if _, is_ptr := lower_type_pointer_info(l, local.ty); is_ptr {
                    return true
                }
            }
        }
        return false
    case Wgsl_Expr_Unary:
        if kind.op == .Deref {
            return false
        }
        if kind.op == .Addr_Of {
            return true
        }
        return false
    case Wgsl_Expr_Index:
        return lower_expr_is_pointer_value_without_deref(l, kind.base)
    case Wgsl_Expr_Member:
        return lower_expr_is_pointer_value_without_deref(l, kind.base)
    case Wgsl_Expr_Call:
        return lower_call_returns_pointer(l, kind)
    }
    return false
}

/*
Attempts to evaluate `index_expr` as a pointer (lvalue index). Vectors,
matrices, arrays and binding arrays produce a pointer inherited from the base
pointer.

Returns:

- The pointer result and whether indexing succeeded.

Note:

- Requires the pointer-composite feature when the base is a pointer value used
  without an explicit dereference.
*/
@(private = "file")
lower_try_eval_pointer_index :: proc(
    l: ^Lower_Context,
    index_expr: Wgsl_Expr_Index,
    span: Diag_Span,
) -> (
    Lower_Pointer_Result,
    bool,
) {
    if lower_expr_is_pointer_value_without_deref(l, index_expr.base) {
        lower_require_module_feature(l, .Pointer_Composite_Access, span)
    }
    base, ok := lower_try_eval_pointer(l, index_expr.base)
    if !ok {
        return {}, false
    }
    base_inner := ir_type_get(l.module, base.pointee_ty).inner
    // Resolve the indexed element type from the pointee shape.
    elem_ty: Ir_Type_Handle = INVALID_TYPE
    #partial switch inner in base_inner {
    case Ir_Array_Type:
        elem_ty = inner.base
    case Ir_Binding_Array_Type:
        elem_ty = inner.base
    case Ir_Vector_Type:
        elem_ty = lower_type_scalar(l, inner.scalar)
    case Ir_Matrix_Type:
        elem_ty = lower_type_vector(l, inner.rows, inner.scalar)
    }
    if elem_ty == INVALID_TYPE {
        return {}, false
    }
    // The index is evaluated once and must be an in-range integer.
    idx_val, idx_ok := lower_eval_expr(l, index_expr.index)
    if !idx_ok {
        return {}, false
    }
    if !lower_check_index_bounds(
        l,
        base.pointee_ty,
        idx_val,
        index_expr.index,
        index_expr.index.span,
    ) {
        return {}, false
    }
    idx_mat, idx_conv := lower_materialize_index(l, idx_val, index_expr.index.span)
    if !idx_conv {
        return {}, false
    }
    idx_val = idx_mat
    idx_expr, expr_ok := lower_ensure_expr(l, &idx_val, index_expr.index.span)
    if !expr_ok {
        return {}, false
    }
    ptr_ty := lower_inherit_pointer_type(l, base.ptr_ty, elem_ty)
    ptr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Access_Index{base = base.expr, index = idx_expr},
        ty = ptr_ty,
        span = span,
    })
    return Lower_Pointer_Result{expr = ptr, ptr_ty = ptr_ty, pointee_ty = elem_ty}, true
}

/*
Validates an index value and materializes abstract integers to their default
concrete type.

Returns:

- The usable index value and a success flag.

Note:

- Non-scalar or non-integer indices report a type mismatch.
*/
lower_materialize_index :: proc(
    l: ^Lower_Context,
    val_in: Lower_Value,
    span: Diag_Span,
) -> (Lower_Value, bool) {
    val := val_in
    if val.ty.abstract != .None {
        if !lower_type_is_scalar(l, val.ty.ty) {
            lower_report(l, span, "type-mismatch", "index must be an integer scalar")
            return {}, false
        }
        // Default materialization yields i32, which is a valid index type.
        materialized, ok := lower_materialize_default(l, val, span)
        if !ok {
            return {}, false
        }
        val = materialized
    }
    if val.ty.ty == INVALID_TYPE || !lower_type_is_scalar(l, val.ty.ty) {
        lower_report(l, span, "type-mismatch", "index must be an integer scalar")
        return {}, false
    }
    kind, kind_ok := lower_type_scalar_kind(l, val.ty.ty)
    if !kind_ok || !ir_scalar_kind_is_integer(kind) {
        lower_report(l, span, "type-mismatch", "index must be an integer scalar")
        return {}, false
    }
    return val, true
}

/*
Evaluates an expression that must produce a pointer (assignment target,
address-of operand, etc.).
*/
lower_eval_pointer_required :: proc(
    l: ^Lower_Context,
    expr: ^Wgsl_Expr,
) -> (Lower_Pointer_Result, bool) {
    // A successful probe already produced the address; nothing else to check.
    if result, ok := lower_try_eval_pointer(l, expr); ok {
        return result, true
    }
    // Every other expression shape is rejected as an assignment target.
    lower_report(l, expr.span, "not-assignable", "expression is not assignable")
    return {}, false
}

/*
Loads the pointee of `ptr` with an `Ir_Expr_Load`.

Returns:

- A runtime value of the pointee type, or `false` in a constant context, where
  indirect access is not a const-expression.
*/
lower_load_from_pointer :: proc(
    l: ^Lower_Context,
    ptr: Lower_Pointer_Result,
    span: Diag_Span,
) -> (Lower_Value, bool) {
    // Indirect access is never a const-expression.
    if l.const_ctx {
        lower_report(
            l,
            span,
            "not-constant",
            "indirect access is not allowed in a constant expression",
        )
        return {}, false
    }
    load := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Load{pointer = ptr.expr},
        ty = ptr.pointee_ty,
        span = span,
    })
    return lower_value_runtime(ptr.pointee_ty, load), true
}

// Swizzles

/*
Parses a vector swizzle such as `xy`, `zyx` or `r`.

Inputs:

- `name`: Swizzle text.
- `vector_size`: Component count of the source vector.

Returns:

- `components`: Component indices in source order.
- `size`: Number of components in the swizzle.
- `ok`: Whether the swizzle is valid for `vector_size`.

Note:

- Mixing `xyzw` and `rgba` letters is rejected.
*/
lower_parse_swizzle :: proc(
    name: string,
    vector_size: u8,
) -> (components: [4]u8, size: u8, ok: bool) {
    // A swizzle is one to four letters long.
    if len(name) == 0 || len(name) > 4 {
        return {}, 0, false
    }
    // All letters must come from a single naming scheme.
    is_rgba := false
    is_xyzw := false
    for i in 0 ..< len(name) {
        c := name[i]
        switch c {
        case 'x', 'y', 'z', 'w':
            is_xyzw = true
        case 'r', 'g', 'b', 'a':
            is_rgba = true
        case:
            return {}, 0, false
        }
    }
    if is_rgba && is_xyzw {
        return {}, 0, false
    }
    // Map each letter to its component index and check the vector width.
    for i in 0 ..< len(name) {
        index: u8
        switch name[i] {
        case 'x', 'r':
            index = 0
        case 'y', 'g':
            index = 1
        case 'z', 'b':
            index = 2
        case 'w', 'a':
            index = 3
        }
        if index >= vector_size {
            return {}, 0, false
        }
        components[i] = index
    }
    return components, u8(len(name)), true
}

// Member and index access on values

/*
Lowers `base.field` to a value. Pointer bases are handled first (struct
members and swizzles through pointers), then constant struct/vector bases fold
at lowering time, and finally a runtime access or swizzle expression is
emitted.

Returns:

- The lowered value or `false` after reporting a diagnostic.
*/
lower_member_value :: proc(
    l: ^Lower_Context,
    member: Wgsl_Expr_Member,
    span: Diag_Span,
) -> (Lower_Value, bool) {
    // Pointer chains first: `u.field`, etc. Vector swizzles are left to the
    // value path below so that rvalue swizzles always lower the same way
    // regardless of whether the base happens to be addressable.
    if ptr, ok := lower_try_eval_pointer_member(l, member, span, false); ok {
        return lower_load_from_pointer(l, ptr, span)
    }

    // Pointer composite access also allows vector swizzles directly on a
    // pointer value (`p.xy`).
    if lower_expr_is_pointer_value_without_deref(l, member.base) {
        if base_ptr, pok := lower_try_eval_pointer(l, member.base); pok {
            if vec, is_vec := ir_type_get(l.module, base_ptr.pointee_ty).inner.(Ir_Vector_Type);
               is_vec {
                components, size, valid := lower_parse_swizzle(member.field.name, vec.size)
                if valid {
                    lower_require_module_feature(l, .Pointer_Composite_Access, span)
                    base_loaded, load_ok := lower_load_from_pointer(l, base_ptr, span)
                    if !load_ok {
                        return {}, false
                    }
                    result_ty: Ir_Type_Handle
                    if size == 1 {
                        result_ty = lower_type_scalar(l, vec.scalar)
                    } else {
                        result_ty = lower_type_vector(l, size, vec.scalar)
                    }
                    base_expr, expr_ok := lower_ensure_expr(l, &base_loaded, member.base.span)
                    if !expr_ok {
                        return {}, false
                    }
                    swizzle := ir_add_expression(l.module, Ir_Expression {
                        kind = Ir_Expr_Swizzle {
                            base       = base_expr,
                            components = components,
                            size       = size,
                        },
                        ty = result_ty,
                        span = span,
                    })
                    return lower_value_runtime(result_ty, swizzle), true
                }
            }
        }
    }

    // Fall back to value member access on the lowered base.
    base, ok := lower_eval_expr(l, member.base)
    if !ok {
        return {}, false
    }
    if base.ty.abstract != .None && !base.is_const {
        lower_report(
            l,
            member.base.span,
            "internal-error",
            "internal error: abstract non-constant value",
        )
        return {}, false
    }
    base_inner := ir_type_get(l.module, base.ty.ty).inner

    if st, is_struct := base_inner.(Ir_Struct_Type); is_struct {
        for member_def, index in st.members {
            if member_def.name != member.field.name {
                continue
            }
            if base.is_const {
                extracted, eok := lower_const_extract_field(
                    l,
                    base.ty.ty,
                    base.const_val,
                    u32(index),
                    member_def.ty,
                )
                if eok {
                    return lower_value_const(member_def.ty, extracted), true
                }
            }
            base_expr, expr_ok := lower_ensure_expr(l, &base, member.base.span)
            if !expr_ok {
                return {}, false
            }
            access := ir_add_expression(l.module, Ir_Expression {
                    kind = Ir_Expr_Access_Value{base = base_expr, index = u32(index)},
                    ty = member_def.ty,
                    span = span,
                })
            return lower_value_runtime(member_def.ty, access), true
        }
        lower_report(
            l,
            member.field.span,
            "unknown-member",
            "struct '%s' has no member '%s'",
            st.name,
            member.field.name,
        )
        return {}, false
    }

    if vec, is_vec := base_inner.(Ir_Vector_Type); is_vec {
        components, size, valid := lower_parse_swizzle(member.field.name, vec.size)
        if !valid {
            lower_report(
                l,
                member.field.span,
                "invalid-swizzle",
                "invalid swizzle '%s' for a %d-component vector",
                member.field.name,
                vec.size,
            )
            return {}, false
        }
        result_ty: Ir_Type_Handle
        if size == 1 {
            result_ty = lower_type_scalar(l, vec.scalar)
        } else {
            result_ty = lower_type_vector(l, size, vec.scalar)
        }
        if base.is_const {
            if _, is_zero := base.const_val.(Ir_Const_Zero); is_zero && base.ty.abstract != .None {
                return Lower_Value {
                        ty = Lower_VType{ty = result_ty, abstract = base.ty.abstract},
                        is_const = true,
                        const_val = Ir_Const_Zero{},
                    }, true
            }
            leaves, leaves_ok := lower_const_leaves(l, base.ty.ty, base.const_val)
            if !leaves_ok || len(leaves) != int(vec.size) {
                lower_report(l, span, "internal-error", "internal error: invalid vector constant")
                return {}, false
            }
            if size == 1 {
                leaf := leaves[components[0]]
                return Lower_Value {
                        ty = Lower_VType{ty = result_ty, abstract = base.ty.abstract},
                        is_const = true,
                        const_val = lower_abstract_normalize_const(
                            Ir_Const_Scalar{leaf},
                            base.ty.abstract,
                        ),
                    }, true
            }
            comps := make([]Ir_Const_Value, int(size))
            for i in 0 ..< int(size) {
                comps[i] = lower_abstract_normalize_const(
                    Ir_Const_Scalar{leaves[components[i]]},
                    base.ty.abstract,
                )
            }
            return Lower_Value {
                    ty = Lower_VType{ty = result_ty, abstract = base.ty.abstract},
                    is_const = true,
                    const_val = Ir_Const_Composite{components = comps},
                }, true
        }
        base_expr, expr_ok := lower_ensure_expr(l, &base, member.base.span)
        if !expr_ok {
            return {}, false
        }
        swizzle := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Swizzle{base = base_expr, components = components, size = size},
                ty = result_ty,
                span = span,
            })
        return lower_value_runtime(result_ty, swizzle), true
    }

    lower_report(
        l,
        member.field.span,
        "invalid-member",
        "type %s has no member '%s'",
        ir_type_name(l.module, base.ty.ty),
        member.field.name,
    )
    return {}, false
}

/*
Lowers `base[index]` to a value. Constant aggregates with a constant index are
extracted at lowering time; otherwise an `Ir_Expr_Access_Index_Value` is
emitted.

Returns:

- The lowered value or `false` after reporting a diagnostic.
*/
lower_index_value :: proc(
    l: ^Lower_Context,
    index_expr: Wgsl_Expr_Index,
    span: Diag_Span,
) -> (Lower_Value, bool) {
    // Pointer bases are handled first; otherwise index the value directly.
    if ptr, ok := lower_try_eval_pointer_index(l, index_expr, span); ok {
        return lower_load_from_pointer(l, ptr, span)
    }

    base, base_ok := lower_eval_expr(l, index_expr.base)
    if !base_ok {
        return {}, false
    }
    if base.ty.abstract != .None && !base.is_const {
        lower_report(
            l,
            index_expr.base.span,
            "internal-error",
            "internal error: abstract non-constant value",
        )
        return {}, false
    }
    base_inner := ir_type_get(l.module, base.ty.ty).inner

    // Resolve the element type from the base shape.
    elem_ty: Ir_Type_Handle = INVALID_TYPE
    #partial switch inner in base_inner {
    case Ir_Vector_Type:
        elem_ty = lower_type_scalar(l, inner.scalar)
    case Ir_Matrix_Type:
        elem_ty = lower_type_vector(l, inner.rows, inner.scalar)
    case Ir_Array_Type:
        elem_ty = inner.base
    case Ir_Binding_Array_Type:
        elem_ty = inner.base
    }
    if elem_ty == INVALID_TYPE {
        lower_report(
            l,
            index_expr.base.span,
            "invalid-index",
            "type %s cannot be indexed",
            ir_type_name(l.module, base.ty.ty),
        )
        return {}, false
    }

    // The index must be an in-range integer scalar.
    index_val, idx_ok := lower_eval_expr(l, index_expr.index)
    if !idx_ok {
        return {}, false
    }
    if !lower_check_index_bounds(
        l,
        base.ty.ty,
        index_val,
        index_expr.index,
        index_expr.index.span,
    ) {
        return {}, false
    }
    index_mat, idx_conv := lower_materialize_index(l, index_val, index_expr.index.span)
    if !idx_conv {
        return {}, false
    }
    index_val = index_mat

    index_is_const_expr := lower_expr_is_const_expr(l, index_expr.index)

    // Constant aggregates with constant indices fold at lowering time.
    if base.is_const && index_val.is_const && index_is_const_expr {
        if _, is_zero := base.const_val.(Ir_Const_Zero); is_zero && base.ty.abstract != .None {
            return Lower_Value {
                    ty = Lower_VType{ty = elem_ty, abstract = base.ty.abstract},
                    is_const = true,
                    const_val = Ir_Const_Zero{},
                }, true
        }
        index_scalar, is_scalar := index_val.const_val.(Ir_Const_Scalar)
        if is_scalar {
            index_num, num_ok := ir_scalar_value_to_i64(index_scalar.value)
            if num_ok && index_num >= 0 {
                extracted, eok := lower_const_extract_field(
                    l,
                    base.ty.ty,
                    base.const_val,
                    u32(index_num),
                    elem_ty,
                )
                if !eok {
                    lower_report(
                        l,
                        index_expr.index.span,
                        "index-out-of-bounds",
                        "index is out of bounds",
                    )
                    return {}, false
                }
                if base.ty.abstract != .None {
                    return Lower_Value {
                            ty = Lower_VType{ty = elem_ty, abstract = base.ty.abstract},
                            is_const = true,
                            const_val = lower_abstract_normalize_const(extracted, base.ty.abstract),
                        }, true
                }
                return lower_value_const(elem_ty, extracted), true
            }
        }
    }

    // Otherwise emit a runtime element access.
    base_expr, base_ok2 := lower_ensure_expr(l, &base, index_expr.base.span)
    if !base_ok2 {
        return {}, false
    }
    idx_expr_handle, idx_ok2 := lower_ensure_expr(l, &index_val, index_expr.index.span)
    if !idx_ok2 {
        return {}, false
    }
    access := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Access_Index_Value{base = base_expr, index = idx_expr_handle},
        ty = elem_ty,
        span = span,
    })
    return lower_value_runtime(elem_ty, access), true
}

/*
Extracts member/element `index` from a constant aggregate value.
*/
lower_const_extract_field :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
    value: Ir_Const_Value,
    index: u32,
    elem_ty: Ir_Type_Handle,
) -> (
    Ir_Const_Value,
    bool,
) {
    // Zero components are expanded so `index` always addresses a component.
    expanded := lower_const_expand_zero(l, ty, value)
    comp, is_comp := expanded.(Ir_Const_Composite)
    if !is_comp {
        return Ir_Const_Zero{}, false
    }
    t := ir_type_get(l.module, ty)
    #partial switch inner in t.inner {
    case Ir_Struct_Type, Ir_Array_Type:
        if int(index) >= len(comp.components) {
            return Ir_Const_Zero{}, false
        }
        return comp.components[index], true
    case Ir_Vector_Type:
        if int(index) >= len(comp.components) {
            return Ir_Const_Zero{}, false
        }
        return comp.components[index], true
    case Ir_Matrix_Type:
        if int(index) >= int(inner.columns) {
            return Ir_Const_Zero{}, false
        }
        rows := int(inner.rows)
        col := make([]Ir_Const_Value, rows)
        for r in 0 ..< rows {
            pos := int(index) * rows + r
            if pos >= len(comp.components) {
                return Ir_Const_Zero{}, false
            }
            col[r] = comp.components[pos]
        }
        return Ir_Const_Composite{components = col}, true
    }
    _ = elem_ty
    return Ir_Const_Zero{}, false
}

// Unary and binary operators

/*
Maps a WGSL unary operator to the IR unary opcode.

Note:

- `.Deref` and `.Addr_Of` never reach the IR and are unreachable.
*/
lower_to_ir_unary_op :: proc(op: Wgsl_Unary_Op) -> Ir_Unary_Op {
    // One-to-one mapping for the operators that reach the IR.
    switch op {
    case .Negate:
        return .Negate
    case .Not:
        return .Logical_Not
    case .Bitwise_Not:
        return .Bitwise_Not
    case .Deref, .Addr_Of:
        unreachable()
    }
    return .Negate
}

/*
Lowers a unary expression. `&` produces a pointer value, `*` loads through a
pointer, and the arithmetic, bitwise and logical operators go through
`lower_unary_apply`.

Returns:

- The lowered value or `false` on error.
*/
lower_unary_expr :: proc(
    l: ^Lower_Context,
    unary: Wgsl_Expr_Unary,
    span: Diag_Span,
) -> (Lower_Value, bool) {
    // `&` and `*` are address operations; the rest are value operators.
    switch unary.op {
    case .Addr_Of:
        ptr, ok := lower_eval_pointer_required(l, unary.operand)
        if !ok {
            return {}, false
        }
        return lower_value_runtime(ptr.ptr_ty, ptr.expr), true
    case .Deref:
        operand, ok := lower_eval_expr(l, unary.operand)
        if !ok {
            return {}, false
        }
        if operand.ty.abstract != .None {
            lower_report(
                l,
                unary.operand.span,
                "invalid-deref",
                "cannot dereference a scalar value",
            )
            return {}, false
        }
        // The operand must have a pointer type.
        info, is_ptr := lower_type_pointer_info(l, operand.ty.ty)
        if !is_ptr {
            lower_report(
                l,
                unary.operand.span,
                "invalid-deref",
                "type %s is not a pointer",
                ir_type_name(l.module, operand.ty.ty),
            )
            return {}, false
        }
        operand_expr, expr_ok := lower_ensure_expr(l, &operand, unary.operand.span)
        if !expr_ok {
            return {}, false
        }
        return lower_load_from_pointer(
            l,
            Lower_Pointer_Result {
                expr       = operand_expr,
                ptr_ty     = operand.ty.ty,
                pointee_ty = info.base,
            },
            span,
        )
    case .Negate, .Not, .Bitwise_Not:
        operand, ok := lower_eval_expr(l, unary.operand)
        if !ok {
            return {}, false
        }
        return lower_unary_apply(l, unary.op, operand, span)
    }
    return {}, false
}

/*
Applies a unary operator to an already-lowered operand. Abstract operands fold
immediately; constant operands fold when the fold succeeds and otherwise fall
back to a runtime expression.

Returns:

- The result value or `false` on error.
*/
lower_unary_apply :: proc(
    l: ^Lower_Context,
    op: Wgsl_Unary_Op,
    operand_in: Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    operand := operand_in
    // Void operands have no result type.
    if lower_value_is_void(operand) {
        lower_report(l, span, "invalid-operand", "unary operator applied to void expression")
        return {}, false
    }
    // Enforce the per-operator operand type rules.
    if !lower_unary_operand_valid(l, op, operand, span) {
        return {}, false
    }
    // Abstract operands always fold.
    if operand.ty.abstract != .None {
        folded, fold_ok := lower_const_unary_fold(
            l,
            lower_to_ir_unary_op(op),
            &operand,
            operand.ty.ty,
            span,
        )
        if !fold_ok {
            return {}, false
        }
        return Lower_Value {
                ty = Lower_VType{ty = operand.ty.ty, abstract = operand.ty.abstract},
                is_const = true,
                const_expr = operand.const_expr,
                const_val = folded,
            }, true
    }
    // Concrete constants fold leniently; failures fall back to a runtime op.
    if operand.is_const {
        old_suppress := l.suppress_const_errors
        before := len(l.diags)
        if !operand.const_expr {
            l.suppress_const_errors += 1
        }
        folded, fold_ok := lower_const_unary_fold(
            l,
            lower_to_ir_unary_op(op),
            &operand,
            operand.ty.ty,
            span,
        )
        l.suppress_const_errors = old_suppress
        if fold_ok {
            result := lower_value_const(operand.ty.ty, folded)
            result.const_expr = operand.const_expr
            return result, true
        }
        if operand.const_expr || len(l.diags) > before {
            return {}, false
        }
    }
    // Materialize the operand and emit the runtime unary expression.
    operand_expr, expr_ok := lower_ensure_expr(l, &operand, span)
    if !expr_ok {
        return {}, false
    }
    result := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Unary{op = lower_to_ir_unary_op(op), operand = operand_expr},
        ty = operand.ty.ty,
        span = span,
    })
    return lower_value_runtime(operand.ty.ty, result), true
}

/*
Validates that `operand` is acceptable for unary `op`, reporting a diagnostic
when it is not.

Returns:

- `true` when the operand type is allowed.
*/
@(private = "file")
lower_unary_operand_valid :: proc(
    l: ^Lower_Context,
    op: Wgsl_Unary_Op,
    operand: Lower_Value,
    span: Diag_Span,
) -> bool {
    // Concrete operands must be scalar or vector with a known scalar kind.
    scalar_kind: Ir_Scalar_Kind
    has_scalar := false
    if operand.ty.abstract == .None {
        if !lower_type_is_scalar(l, operand.ty.ty) && !lower_type_is_vector(l, operand.ty.ty) {
            lower_report(l, span, "invalid-operand", "invalid operand type for unary operator")
            return false
        }
        kind, ok := lower_type_scalar_kind(l, operand.ty.ty)
        if !ok {
            lower_report(l, span, "invalid-operand", "invalid operand type for unary operator")
            return false
        }
        scalar_kind = kind
        has_scalar = true
    }
    // Per-operator rules; abstract operands are accepted optimistically.
    switch op {
    case .Not:
        if operand.ty.abstract != .None || scalar_kind != .Bool {
            lower_report(l, span, "invalid-operand", "'!' requires a boolean operand")
            return false
        }
        return true
    case .Bitwise_Not:
        if operand.ty.abstract == .Int {
            return true
        }
        if !has_scalar || !ir_scalar_kind_is_integer(scalar_kind) {
            lower_report(l, span, "invalid-operand", "'~' requires an integer operand")
            return false
        }
        return true
    case .Negate:
        if operand.ty.abstract != .None {
            return true
        }
        if !has_scalar ||
           ir_scalar_kind_is_signed(scalar_kind) ||
           ir_scalar_kind_is_float(scalar_kind) {
            return true
        }
        lower_report(l, span, "invalid-operand", "unary '-' requires a signed numeric operand")
        return false
    case .Addr_Of, .Deref:
        return true
    }
    return false
}

/*
Grouping of binary operators that selects the lowering path.
*/
Lower_Binary_Category :: enum u8 {
    // `+`, `-`, `*`, `/`, `%`
    Arithmetic,
    // `&`, `|`, `^`
    Bitwise,
    // `<<`, `>>`
    Shift,
    // `==`, `!=`, `<`, `<=`, `>`, `>=`
    Comparison,
    // `&&`, `||`
    Logical,
}

/*
Returns the category of `op`: arithmetic, bitwise, shift, comparison or
logical.
*/
lower_binary_category :: proc(op: Wgsl_Binary_Op) -> Lower_Binary_Category {
    // Group operators by the lowering rule they follow.
    switch op {
    case .Add, .Sub, .Mul, .Div, .Rem:
        return .Arithmetic
    case .And, .Or, .Xor:
        return .Bitwise
    case .Shift_Left, .Shift_Right:
        return .Shift
    case .Equal, .Not_Equal, .Less, .Less_Equal, .Greater, .Greater_Equal:
        return .Comparison
    case .Logical_And, .Logical_Or:
        return .Logical
    }
    return .Arithmetic
}

/*
Maps a WGSL binary operator to the IR binary opcode.
*/
lower_to_ir_binary_op :: proc(op: Wgsl_Binary_Op) -> Ir_Binary_Op {
    // Every WGSL operator maps to a single IR opcode.
    switch op {
    case .Add:
        return .Add
    case .Sub:
        return .Subtract
    case .Mul:
        return .Multiply
    case .Div:
        return .Divide
    case .Rem:
        return .Modulo
    case .And:
        return .And
    case .Or:
        return .Or
    case .Xor:
        return .Xor
    case .Shift_Left:
        return .Shift_Left
    case .Shift_Right:
        return .Shift_Right
    case .Logical_And:
        return .Logical_And
    case .Logical_Or:
        return .Logical_Or
    case .Equal:
        return .Equal
    case .Not_Equal:
        return .Not_Equal
    case .Less:
        return .Less
    case .Less_Equal:
        return .Less_Equal
    case .Greater:
        return .Greater
    case .Greater_Equal:
        return .Greater_Equal
    }
    return .Add
}

/*
Converts an abstract integer value to an abstract float value of the same
shape (scalar/vector/matrix), preserving constantness.
*/
lower_abstract_int_to_float :: proc(
    l: ^Lower_Context,
    val: Lower_Value,
    span: Diag_Span,
) -> (Lower_Value, bool) {
    // Only abstract integers need conversion.
    if val.ty.abstract != .Int {
        return val, true
    }
    if !val.is_const {
        lower_report(l, span, "internal-error", "internal error: non-constant abstract int")
        return {}, false
    }
    converted, ok := lower_abstract_value_convert_to_float(val.const_val, val.ty.ty)
    if !ok {
        lower_report(l, span, "internal-error", "internal error: invalid abstract int constant")
        return {}, false
    }
    // Convert the payload first, then the aggregate shape.
    new_shape := lower_abstract_shape_to_float(l, val.ty.ty)
    if new_shape == INVALID_TYPE {
        lower_report(l, span, "type-mismatch", "cannot convert abstract integer aggregate to float")
        return {}, false
    }
    return Lower_Value {
            ty = Lower_VType{ty = new_shape, abstract = .Float},
            is_const = true,
            const_expr = val.const_expr,
            const_val = converted,
        }, true
}

/*
Builds the abstract-float default shape matching `ty` (scalar, vector, matrix,
or array of those).

Returns:

- The f32-based type or `INVALID_TYPE` when not convertible.
*/
@(private = "file")
lower_abstract_shape_to_float :: proc(l: ^Lower_Context, ty: Ir_Type_Handle) -> Ir_Type_Handle {
    // Rebuild the same aggregate shape with f32 elements.
    if ty == INVALID_TYPE {
        return INVALID_TYPE
    }
    t := ir_type_get(l.module, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        return lower_type_scalar(l, .F32)
    case Ir_Vector_Type:
        return lower_type_vector(l, inner.size, .F32)
    case Ir_Matrix_Type:
        return lower_type_matrix(l, inner.columns, inner.rows, .F32)
    case Ir_Array_Type:
        base := lower_abstract_shape_to_float(l, inner.base)
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        return lower_type_array(l, base, inner.size)
    }
    return INVALID_TYPE
}

/*
Converts an abstract-int constant payload to abstract floats, preserving its
aggregate shape.

Returns:

- The converted constant and whether conversion succeeded.

Note:

- `ty` is only forwarded to recursive calls.
*/
@(private = "file")
lower_abstract_value_convert_to_float :: proc(
    value: Ir_Const_Value,
    ty: Ir_Type_Handle,
) -> (
    Ir_Const_Value,
    bool,
) {
    // Convert scalars and composites recursively.
    #partial switch v in value {
    case Ir_Const_Scalar:
        // Abstract ints are stored as i64 scalars.
        i, ok := v.value.(i64)
        if !ok {
            return Ir_Const_Zero{}, false
        }
        return Ir_Const_Scalar{f64(i)}, true
    case Ir_Const_Composite:
        comps := make([]Ir_Const_Value, len(v.components))
        for comp, i in v.components {
            converted, ok := lower_abstract_value_convert_to_float(comp, ty)
            if !ok {
                return Ir_Const_Zero{}, false
            }
            comps[i] = converted
        }
        return Ir_Const_Composite{components = comps}, true
    case Ir_Const_Zero:
        return Ir_Const_Zero{}, true
    }
    return Ir_Const_Zero{}, false
}

/*
Shape helpers for binary operand combination.
*/
Lower_Shape_Info :: struct {
    // Shape category of the value.
    kind:        enum {
        // single scalar
        Scalar,
        // `size`-component vector
        Vector,
        // `columns` by `rows` matrix
        Matrix,
    },
    // scalar type handle of the elements
    scalar:      Ir_Type_Handle,
    // element scalar kind
    scalar_kind: Ir_Scalar_Kind,
    // vector size
    size:        u8,
    // matrix column count
    columns:     u8,
    // matrix row count
    rows:        u8,
}

/*
Describes the scalar, vector or matrix shape of `ty`.

Returns:

- The shape info and whether `ty` is a supported numeric shape.
*/
lower_get_shape_info :: proc(
    l: ^Lower_Context,
    ty: Ir_Type_Handle,
) -> (info: Lower_Shape_Info, ok: bool) {
    // Unresolved types have no shape.
    if ty == INVALID_TYPE {
        return {}, false
    }
    t := ir_type_get(l.module, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        // Scalar: kind and element type are both direct.
        info.kind = .Scalar
        info.scalar_kind = inner.kind
        info.scalar = lower_type_scalar(l, inner.kind)
        return info, true
    case Ir_Vector_Type:
        // Vector: element kind plus component count.
        info.kind = .Vector
        info.scalar_kind = inner.scalar
        info.size = inner.size
        info.scalar = lower_type_scalar(l, inner.scalar)
        return info, true
    case Ir_Matrix_Type:
        // Matrix: element kind plus column/row counts.
        info.kind = .Matrix
        info.scalar_kind = inner.scalar
        info.columns = inner.columns
        info.rows = inner.rows
        info.scalar = lower_type_scalar(l, inner.scalar)
        return info, true
    }
    return {}, false
}

/*
Lowers a binary expression, evaluating the left operand first. A
short-circuiting constant `&&`/`||` accepts a failing right operand as long as
no new diagnostic was produced.

Returns:

- The result value or `false` on error.
*/
lower_binary_expr :: proc(
    l: ^Lower_Context,
    binary: Wgsl_Expr_Binary,
    span: Diag_Span,
) -> (Lower_Value, bool) {
    left, left_ok := lower_eval_expr(l, binary.left)
    if !left_ok {
        return {}, false
    }
    // Constant logical operators short-circuit: the right operand is still
    // type-checked, but constant-evaluation errors in it are guarded.
    if binary.op == .Logical_And || binary.op == .Logical_Or {
        if kind, kind_ok := lower_type_scalar_kind(l, left.ty.ty);
           kind_ok && kind == .Bool && lower_type_is_scalar(l, left.ty.ty) && left.is_const {
            expanded := lower_const_expand_zero(l, left.ty.ty, left.const_val)
            if scalar, is_scalar := expanded.(Ir_Const_Scalar); is_scalar {
                if b, is_bool := scalar.value.(bool); is_bool {
                    if (binary.op == .Logical_And && !b) || (binary.op == .Logical_Or && b) {
                        old_suppress := l.suppress_const_errors
                        l.suppress_const_errors += 1
                        before := len(l.diags)
                        right, right_ok := lower_eval_expr(l, binary.right)
                        if right_ok {
                            result, res_ok := lower_binary_values(l, binary.op, left, right, span)
                            l.suppress_const_errors = old_suppress
                            if res_ok {
                                return result, true
                            }
                        } else {
                            l.suppress_const_errors = old_suppress
                        }
                        if len(l.diags) > before {
                            return {}, false
                        }
                        return lower_value_const(
                            lower_type_scalar(l, .Bool),
                            Ir_Const_Scalar{b},
                        ), true
                    }
                }
            }
        }
    }
    right, right_ok := lower_eval_expr(l, binary.right)
    if !right_ok {
        return {}, false
    }
    return lower_binary_values(l, binary.op, left, right, span)
}

/*
Applies binary `op` to two lowered operands by operator category.

Returns:

- The result value or `false` on error.
*/
lower_binary_values :: proc(
    l: ^Lower_Context,
    op: Wgsl_Binary_Op,
    left, right: Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Void operands cannot take any binary operator.
    if lower_value_is_void(left) || lower_value_is_void(right) {
        lower_report(l, span, "invalid-operand", "binary operator applied to void expression")
        return {}, false
    }

    // Pick the lowering rule from the operator category.
    category := lower_binary_category(op)

    switch category {
    case .Logical:
        return lower_logical_binary(l, op, left, right, span)

    case .Shift:
        return lower_shift_binary(l, op, left, right, span)

    case .Comparison:
        return lower_comparison_binary(l, op, left, right, span)

    case .Arithmetic, .Bitwise:
        return lower_arith_binary(l, op, left, right, category == .Bitwise, span)
    }
    return {}, false
}

/*
Outcome of an opportunistic constant fold. `ok` means folding succeeded;
`fallback` means the operands may still be lowered as a runtime expression.
*/
Lower_Fold_Attempt :: struct {
    // folded constant when `ok`
    value:    Ir_Const_Value,
    // fold succeeded
    ok:       bool,
    // runtime fallback allowed
    fallback: bool,
}

/*
Folds a binary operator on constant operands, suppressing constant diagnostics
unless both operands are true const-expressions.

Returns:

- A `Lower_Fold_Attempt` telling whether folding succeeded, failed hard, or
  may fall back to runtime lowering.
*/
@(private = "file")
lower_const_binary_fold_lenient :: proc(
    l: ^Lower_Context,
    op: Ir_Binary_Op,
    a, b: ^Lower_Value,
    a_ty, b_ty, result_ty: Ir_Type_Handle,
    span: Diag_Span,
) -> Lower_Fold_Attempt {
    // Early evaluation errors only escape for true const-expressions.
    early := a.const_expr && b.const_expr
    old_suppress := l.suppress_const_errors
    before := len(l.diags)
    if !early {
        l.suppress_const_errors += 1
    }
    folded, fold_ok := lower_const_binary_fold(l, op, a, b, a_ty, b_ty, result_ty, span)
    l.suppress_const_errors = old_suppress
    if fold_ok {
        return Lower_Fold_Attempt{value = folded, ok = true}
    }
    if early || len(l.diags) > before {
        return Lower_Fold_Attempt{}
    }
    return Lower_Fold_Attempt{fallback = true}
}

/*
Lowers `&&` or `||` on boolean scalars.

Returns:

- A folded boolean constant when possible, otherwise an `Ir_Expr_Binary` with
  `.Logical_And` or `.Logical_Or`.
*/
@(private = "file")
lower_logical_binary :: proc(
    l: ^Lower_Context,
    op: Wgsl_Binary_Op,
    left, right: Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    // Both operands must be boolean scalars.
    left_m, lok := lower_coerce_value(l, left, lower_type_scalar(l, .Bool), span)
    if !lok {
        lower_report(l, span, "invalid-operand", "logical operators require boolean operands")
        return {}, false
    }
    right_m, rok := lower_coerce_value(l, right, lower_type_scalar(l, .Bool), span)
    if !rok {
        lower_report(l, span, "invalid-operand", "logical operators require boolean operands")
        return {}, false
    }
    // Fold when both sides are known constants.
    if left_m.is_const && right_m.is_const {
        attempt := lower_const_binary_fold_lenient(
            l,
            lower_to_ir_binary_op(op),
            &left_m,
            &right_m,
            lower_type_scalar(l, .Bool),
            lower_type_scalar(l, .Bool),
            lower_type_scalar(l, .Bool),
            span,
        )
        if attempt.ok {
            result := lower_value_const(lower_type_scalar(l, .Bool), attempt.value)
            result.const_expr = left_m.const_expr && right_m.const_expr
            return result, true
        }
        if !attempt.fallback {
            return {}, false
        }
    }
    // Runtime `&&` or `||` expression.
    left_expr, leok := lower_ensure_expr(l, &left_m, lower_binary_operand_span(left, span))
    if !leok {
        return {}, false
    }
    right_expr, reok := lower_ensure_expr(l, &right_m, span)
    if !reok {
        return {}, false
    }
    result := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Binary {
                op    = lower_to_ir_binary_op(op),
                left  = left_expr,
                right = right_expr,
            },
            ty = lower_type_scalar(l, .Bool),
            span = span,
        })
    return lower_value_runtime(lower_type_scalar(l, .Bool), result), true
}

/*
Span helper for binary operands.

Note:

- `Lower_Value` carries no span, so `fallback` is always returned.
*/
lower_binary_operand_span :: proc(v: Lower_Value, fallback: Diag_Span) -> Diag_Span {
    // `Lower_Value` carries no span, so the caller's fallback is the result.
    _ = v
    return fallback
}

/*
Lowers a shift expression. The right operand must be `u32` (or `vecN<u32>`),
constant shift amounts must be smaller than the operand width, and
abstract-int shifts fold before materialization.

Returns:

- The result value or `false` on error.
*/
@(private = "file")
lower_shift_binary :: proc(
    l: ^Lower_Context,
    op: Wgsl_Binary_Op,
    left_in, right_in: Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    left := left_in
    right := right_in
    // Left operand: integer scalar or vector.
    left_shape, left_shape_ok := lower_get_shape_info(l, left.ty.ty)
    if !left_shape_ok ||
       left_shape.kind == .Matrix ||
       left.ty.abstract == .Float ||
       (left.ty.abstract == .None && !ir_scalar_kind_is_integer(left_shape.scalar_kind)) {
        lower_report(l, span, "invalid-operand", "shift operators require integer operands")
        return {}, false
    }

    // Right operand: u32 scalar or vecN<u32> matching left vector size.
    right_target: Ir_Type_Handle
    #partial switch left_shape.kind {
    case .Scalar:
        right_target = lower_type_scalar(l, .U32)
    case .Vector:
        right_target = lower_type_vector(l, left_shape.size, .U32)
    case .Matrix:
        unreachable()
    }
    if right.ty.abstract != .None {
        // Abstract shift amounts convert to u32.
        converted, cok := lower_coerce_value(l, right, right_target, span)
        if !cok {
            return {}, false
        }
        right = converted
    } else if right.ty.ty != right_target {
        lower_report(
            l,
            span,
            "invalid-operand",
            "shift amount must be %s, found %s",
            ir_type_name(l.module, right_target),
            ir_type_name(l.module, right.ty.ty),
        )
        return {}, false
    }

    // A constant shift amount must be smaller than the width of the type.
    if right.is_const && right.const_expr {
        width: u64 = 32
        if left.ty.abstract == .Int {
            width = 64
        } else {
            width = left_shape.scalar_kind == .I64 || left_shape.scalar_kind == .U64 ? 64 : 32
        }
        allow_wide := left.ty.abstract == .Int && op == .Shift_Right
        if !allow_wide {
            leaves, leaves_ok := lower_const_leaves(l, right.ty.ty, right.const_val)
            if !leaves_ok {
                lower_report(
                    l,
                    span,
                    "internal-error",
                    "internal error: invalid shift amount constant",
                )
                return {}, false
            }
            for leaf in leaves {
                value: u64
                #partial switch x in leaf {
                case i32:
                    value = u64(u32(x))
                case u32:
                    value = u64(x)
                case i64:
                    value = u64(x)
                case u64:
                    value = x
                }
                if value >= width {
                    lower_report(l, span, "const-eval", "shift amount must be less than %d", width)
                    return {}, false
                }
            }
        }
    }

    if left.ty.abstract == .Int && left.is_const && right.is_const {
        attempt := lower_const_binary_fold_lenient(
            l,
            lower_to_ir_binary_op(op),
            &left,
            &right,
            left.ty.ty,
            right_target,
            left.ty.ty,
            span,
        )
        if attempt.ok {
            result := Lower_Value {
                ty = Lower_VType{ty = left.ty.ty, abstract = .Int},
                is_const = true,
                const_expr = left.const_expr && right.const_expr,
                const_val = attempt.value,
            }
            return result, true
        }
        if !attempt.fallback {
            return {}, false
        }
    }

    if left.is_const && right.is_const {
        attempt := lower_const_binary_fold_lenient(
            l,
            lower_to_ir_binary_op(op),
            &left,
            &right,
            left.ty.ty,
            right_target,
            left.ty.ty,
            span,
        )
        if attempt.ok {
            result := lower_value_const(left.ty.ty, attempt.value)
            result.const_expr = left.const_expr && right.const_expr
            return result, true
        }
        if !attempt.fallback {
            return {}, false
        }
    }

    left_expr, leok := lower_ensure_expr(l, &left, span)
    if !leok {
        return {}, false
    }
    right_expr, reok := lower_ensure_expr(l, &right, span)
    if !reok {
        return {}, false
    }
    result := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Binary {
                op    = lower_to_ir_binary_op(op),
                left  = left_expr,
                right = right_expr,
            },
            ty = left.ty.ty,
            span = span,
        })
    return lower_value_runtime(left.ty.ty, result), true
}

/*
Lowers a comparison expression. Shapes must match; abstract-int with
abstract-float converts to float, and an abstract operand is materialized to a
concrete counterpart.

Returns:

- A `bool` scalar or vector result, or `false` on error.
*/
@(private = "file")
lower_comparison_binary :: proc(
    l: ^Lower_Context,
    op: Wgsl_Binary_Op,
    left_in, right_in: Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    left := left_in
    right := right_in
    // Comparisons require both operands to have the same shape.
    left_shape, left_shape_ok := lower_get_shape_info(l, left.ty.ty)
    right_shape, right_shape_ok := lower_get_shape_info(l, right.ty.ty)
    if !left_shape_ok || !right_shape_ok || left_shape.kind != right_shape.kind {
        lower_report(l, span, "invalid-operand", "comparison operands must have the same type")
        return {}, false
    }
    if left_shape.kind == .Vector && left_shape.size != right_shape.size {
        lower_report(l, span, "invalid-operand", "comparison operands must have the same type")
        return {}, false
    }
    if left_shape.kind == .Matrix &&
       (left_shape.columns != right_shape.columns || left_shape.rows != right_shape.rows) {
        lower_report(l, span, "invalid-operand", "comparison operands must have the same type")
        return {}, false
    }

    // Resolve abstract operands.
    if left.ty.abstract != .None || right.ty.abstract != .None {
        if left.ty.abstract == .Int && right.ty.abstract == .Float {
            converted, ok := lower_abstract_int_to_float(l, left, span)
            if !ok {
                return {}, false
            }
            left = converted
        } else if left.ty.abstract == .Float && right.ty.abstract == .Int {
            converted, ok := lower_abstract_int_to_float(l, right, span)
            if !ok {
                return {}, false
            }
            right = converted
        }
        // If one side is concrete, materialize the abstract side to it.
        if left.ty.abstract == .None && right.ty.abstract != .None {
            converted, ok := lower_coerce_value(l, right, left.ty.ty, span)
            if !ok {
                return {}, false
            }
            right = converted
        } else if right.ty.abstract == .None && left.ty.abstract != .None {
            converted, ok := lower_coerce_value(l, left, right.ty.ty, span)
            if !ok {
                return {}, false
            }
            left = converted
        } else if left.ty.abstract != .None && right.ty.abstract != .None {
            // Same abstract kind; shapes already match.
        }
    } else if left.ty.ty != right.ty.ty {
        lower_report(
            l,
            span,
            "invalid-operand",
            "comparison operands must have the same type, found %s and %s",
            ir_type_name(l.module, left.ty.ty),
            ir_type_name(l.module, right.ty.ty),
        )
        return {}, false
    }

    ordered := op != .Equal && op != .Not_Equal
    if ordered {
        // Booleans only support equality comparisons.
        if left_shape.scalar_kind == .Bool {
            lower_report(l, span, "invalid-operand", "ordered comparisons require numeric operands")
            return {}, false
        }
    }

    result_ty: Ir_Type_Handle
    if left_shape.kind == .Vector {
        result_ty = lower_type_vector(l, left_shape.size, .Bool)
    } else if left_shape.kind == .Matrix {
        lower_report(l, span, "invalid-operand", "matrices cannot be compared")
        return {}, false
    } else {
        result_ty = lower_type_scalar(l, .Bool)
    }

    if left.is_const && right.is_const {
        attempt := lower_const_binary_fold_lenient(
            l,
            lower_to_ir_binary_op(op),
            &left,
            &right,
            left.ty.ty,
            right.ty.ty,
            result_ty,
            span,
        )
        if attempt.ok {
            result := lower_value_const(result_ty, attempt.value)
            result.const_expr = left.const_expr && right.const_expr
            return result, true
        }
        if !attempt.fallback {
            return {}, false
        }
    }

    // Non-constant comparisons are never abstract.
    left_expr, leok := lower_ensure_expr(l, &left, span)
    if !leok {
        return {}, false
    }
    right_expr, reok := lower_ensure_expr(l, &right, span)
    if !reok {
        return {}, false
    }
    result := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Binary {
                op    = lower_to_ir_binary_op(op),
                left  = left_expr,
                right = right_expr,
            },
            ty = result_ty,
            span = span,
        })
    return lower_value_runtime(result_ty, result), true
}

/*
Lowers arithmetic and bitwise binary operators. Handles matrix operand rules,
scalar broadcast, abstract operand alignment and materialization, and operator
validity per element kind.

Returns:

- The result value or `false` on error.
*/
@(private = "file")
lower_arith_binary :: proc(
    l: ^Lower_Context,
    op: Wgsl_Binary_Op,
    left_in, right_in: Lower_Value,
    is_bitwise: bool,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    left := left_in
    right := right_in
    left_shape, left_shape_ok := lower_get_shape_info(l, left.ty.ty)
    right_shape, right_shape_ok := lower_get_shape_info(l, right.ty.ty)
    if !left_shape_ok || !right_shape_ok {
        lower_report(l, span, "invalid-operand", "invalid operands for arithmetic operator")
        return {}, false
    }

    // Matrix operands: division and remainder are not defined for matrices.
    if (op == .Div || op == .Rem) && (left_shape.kind == .Matrix || right_shape.kind == .Matrix) {
        lower_report(
            l,
            span,
            "invalid-operand",
            "division and remainder are not defined for matrices",
        )
        return {}, false
    }
    // Addition and subtraction require matrices of identical shape; scalar
    // broadcast with matrices is not allowed.
    if (op == .Add || op == .Sub) && (left_shape.kind == .Matrix || right_shape.kind == .Matrix) {
        if left_shape.kind != .Matrix ||
           right_shape.kind != .Matrix ||
           left_shape.columns != right_shape.columns ||
           left_shape.rows != right_shape.rows ||
           left_shape.scalar_kind != right_shape.scalar_kind {
            lower_report(l, span, "invalid-operand", "matrix operands must have matching types")
            return {}, false
        }
    }

    // Matrix multiply needs special shape handling.
    is_mul := op == .Mul
    if is_mul &&
       (left_shape.kind == .Matrix || right_shape.kind == .Matrix) &&
       !(left_shape.kind == .Scalar || right_shape.kind == .Scalar) {
        return lower_matrix_mul(l, left, right, span)
    }

    // Determine the combined shape (scalar broadcast is allowed).
    combined, combined_ok := lower_combine_binary_shapes(l, left_shape, right_shape, span)
    if !combined_ok {
        return {}, false
    }

    // Abstract kinds: align abstract int with abstract float first.
    left_abstract := left.ty.abstract
    right_abstract := right.ty.abstract
    if left_abstract == .Int && right_abstract == .Float {
        converted, ok := lower_abstract_int_to_float(l, left, span)
        if !ok {
            return {}, false
        }
        left = converted
        left_abstract = .Float
    } else if left_abstract == .Float && right_abstract == .Int {
        converted, ok := lower_abstract_int_to_float(l, right, span)
        if !ok {
            return {}, false
        }
        right = converted
        right_abstract = .Float
    }

    // Determine the element scalar kind.
    result_abstract := Lower_Abstract_Kind.None
    element_kind: Ir_Scalar_Kind
    if left_abstract != .None && right_abstract != .None {
        if left_abstract != right_abstract {
            lower_report(l, span, "invalid-operand", "operand types do not match")
            return {}, false
        }
        result_abstract = left_abstract
        element_kind = left_abstract == .Float ? .F32 : .I32
    } else {
        concrete_kind: Ir_Scalar_Kind
        have_concrete := false
        if left_abstract == .None {
            concrete_kind = left_shape.scalar_kind
            have_concrete = true
        }
        if right_abstract == .None {
            if have_concrete && right_shape.scalar_kind != concrete_kind {
                lower_report(l, span, "invalid-operand", "operand types do not match")
                return {}, false
            }
            concrete_kind = right_shape.scalar_kind
            have_concrete = true
        }
        if !have_concrete {
            result_abstract = left_abstract != .None ? left_abstract : right_abstract
            element_kind = result_abstract == .Float ? .F32 : .I32
        } else {
            element_kind = concrete_kind
        }
    }

    // Materialize abstract operands when mixed with concrete operands.
    if result_abstract == .None {
        if left_abstract != .None {
            target := lower_scalar_aggregate_type(l, left_shape, element_kind)
            if target == INVALID_TYPE {
                lower_report(l, span, "invalid-operand", "operand shapes do not match")
                return {}, false
            }
            converted, ok := lower_coerce_value(l, left, target, span)
            if !ok {
                return {}, false
            }
            left = converted
            left_shape, _ = lower_get_shape_info(l, left.ty.ty)
        }
        if right_abstract != .None {
            target := lower_scalar_aggregate_type(l, right_shape, element_kind)
            if target == INVALID_TYPE {
                lower_report(l, span, "invalid-operand", "operand shapes do not match")
                return {}, false
            }
            converted, ok := lower_coerce_value(l, right, target, span)
            if !ok {
                return {}, false
            }
            right = converted
            right_shape, _ = lower_get_shape_info(l, right.ty.ty)
        }

        // Concrete operands must be either the combined shape or a scalar with
        // the same element kind.
        if !lower_operand_matches_combined(l, left, left_shape, combined, element_kind) {
            lower_report(l, span, "invalid-operand", "operand shapes do not match")
            return {}, false
        }
        if !lower_operand_matches_combined(l, right, right_shape, combined, element_kind) {
            lower_report(l, span, "invalid-operand", "operand shapes do not match")
            return {}, false
        }
    } else {
        // Both abstract: scalar broadcast of a scalar with an aggregate is not
        // possible for abstract values (the abstract scalar shape is scalar);
        // the combined shape comes from the aggregate operand's default shape,
        // so no extra shape check is needed here.
    }

    // Validate the operator for the element kind.
    if result_abstract == .Int {
        // Abstract integers support all integer operators; `%` is integer.
    } else if result_abstract == .Float {
        if is_bitwise {
            lower_report(
                l,
                span,
                "invalid-operand",
                "operator is not defined for floating-point values",
            )
            return {}, false
        }
    } else {
        switch {
        case is_bitwise:
            // Bitwise operators accept integer elements and booleans (boolean
            // `&`, `|` and `^` are defined by WGSL).
            if !ir_scalar_kind_is_integer(element_kind) && element_kind != .Bool {
                lower_report(
                    l,
                    span,
                    "invalid-operand",
                    "bitwise operators require integer operands",
                )
                return {}, false
            }
        case:
            if element_kind == .Bool {
                lower_report(
                    l,
                    span,
                    "invalid-operand",
                    "arithmetic operators require numeric operands",
                )
                return {}, false
            }
        }
    }

    result_shape := combined
    result_shape.scalar_kind = element_kind
    result_ty := lower_combined_result_type(l, result_shape, result_abstract)
    if result_ty == INVALID_TYPE {
        lower_report(l, span, "invalid-operand", "invalid operand shape")
        return {}, false
    }

    if left.is_const && right.is_const {
        attempt := lower_const_binary_fold_lenient(
            l,
            lower_to_ir_binary_op(op),
            &left,
            &right,
            left.ty.ty,
            right.ty.ty,
            result_ty,
            span,
        )
        if attempt.ok {
            if result_abstract != .None {
                result := Lower_Value {
                    ty = Lower_VType{ty = result_ty, abstract = result_abstract},
                    is_const = true,
                    const_expr = left.const_expr && right.const_expr,
                    const_val = attempt.value,
                }
                return result, true
            }
            result := lower_value_const(result_ty, attempt.value)
            result.const_expr = left.const_expr && right.const_expr
            return result, true
        }
        if !attempt.fallback {
            return {}, false
        }
    }

    left_expr, leok := lower_ensure_expr(l, &left, span)
    if !leok {
        return {}, false
    }
    right_expr, reok := lower_ensure_expr(l, &right, span)
    if !reok {
        return {}, false
    }
    result := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Binary {
                op    = lower_to_ir_binary_op(op),
                left  = left_expr,
                right = right_expr,
            },
            ty = result_ty,
            span = span,
        })
    return lower_value_runtime(result_ty, result), true
}

/*
Builds the scalar, vector or matrix type with `shape` and scalar `kind`.
*/
@(private = "file")
lower_scalar_aggregate_type :: proc(
    l: ^Lower_Context,
    shape: Lower_Shape_Info,
    kind: Ir_Scalar_Kind,
) -> Ir_Type_Handle {
    // Rebuild the operand shape with the concrete element kind.
    #partial switch shape.kind {
    case .Scalar:
        return lower_type_scalar(l, kind)
    case .Vector:
        return lower_type_vector(l, shape.size, kind)
    case .Matrix:
        return lower_type_matrix(l, shape.columns, shape.rows, kind)
    }
    return INVALID_TYPE
}

/*
Reports whether a concrete operand matches `combined` (or is a scalar
broadcastable to it) for scalar kind `element_kind`.
*/
@(private = "file")
lower_operand_matches_combined :: proc(
    l: ^Lower_Context,
    val: Lower_Value,
    shape: Lower_Shape_Info,
    combined: Lower_Shape_Info,
    element_kind: Ir_Scalar_Kind,
) -> bool {
    // A scalar broadcasts to any aggregate of the same element kind.
    if shape.kind == .Scalar && combined.kind != .Scalar {
        return shape.scalar_kind == element_kind
    }
    if combined.kind == .Scalar {
        return shape.kind == .Scalar && shape.scalar_kind == element_kind
    }
    // Otherwise the operand must match the combined shape exactly.
    if shape.kind != combined.kind {
        return false
    }
    #partial switch combined.kind {
    case .Vector:
        return shape.size == combined.size && shape.scalar_kind == element_kind
    case .Matrix:
        return(
            shape.columns == combined.columns &&
            shape.rows == combined.rows &&
            shape.scalar_kind == element_kind \
        )
    }
    return false
}

/*
Lowers matrix multiplication for matrix/vector and matrix/matrix operands.

Returns:

- The resulting vector or matrix value, or `false` when dimensions or scalar
  kinds do not match.
*/
@(private = "file")
lower_matrix_mul :: proc(
    l: ^Lower_Context,
    left_in: Lower_Value,
    right_in: Lower_Value,
    span: Diag_Span,
) -> (
    Lower_Value,
    bool,
) {
    left := left_in
    right := right_in
    // Matrix multiplication only accepts concrete float operands.
    left_shape, lok := lower_get_shape_info(l, left.ty.ty)
    right_shape, rok := lower_get_shape_info(l, right.ty.ty)
    if !lok || !rok || left.ty.abstract != .None || right.ty.abstract != .None {
        lower_report(l, span, "invalid-operand", "unsupported matrix multiplication operands")
        return {}, false
    }
    if left_shape.scalar_kind != right_shape.scalar_kind ||
       !ir_scalar_kind_is_float(left_shape.scalar_kind) {
        lower_report(
            l,
            span,
            "invalid-operand",
            "matrix operands must have the same float scalar type",
        )
        return {}, false
    }
    // Validate dimensions for each matrix/vector combination.
    result_ty: Ir_Type_Handle = INVALID_TYPE
    if left_shape.kind == .Matrix && right_shape.kind == .Vector {
        if left_shape.columns != right_shape.size {
            lower_report(l, span, "invalid-operand", "matrix and vector dimensions do not match")
            return {}, false
        }
        result_ty = lower_type_vector(l, left_shape.rows, left_shape.scalar_kind)
    } else if left_shape.kind == .Vector && right_shape.kind == .Matrix {
        if left_shape.size != right_shape.rows {
            lower_report(l, span, "invalid-operand", "vector and matrix dimensions do not match")
            return {}, false
        }
        result_ty = lower_type_vector(l, right_shape.columns, left_shape.scalar_kind)
    } else if left_shape.kind == .Matrix && right_shape.kind == .Matrix {
        if left_shape.columns != right_shape.rows {
            lower_report(l, span, "invalid-operand", "matrix dimensions do not match")
            return {}, false
        }
        result_ty = lower_type_matrix(
            l,
            right_shape.columns,
            left_shape.rows,
            left_shape.scalar_kind,
        )
    } else {
        lower_report(l, span, "invalid-operand", "invalid operands for '*'")
        return {}, false
    }

    left_expr, leok := lower_ensure_expr(l, &left, span)
    if !leok {
        return {}, false
    }
    right_expr, reok := lower_ensure_expr(l, &right, span)
    if !reok {
        return {}, false
    }
    result := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Binary{op = .Multiply, left = left_expr, right = right_expr},
        ty = result_ty,
        span = span,
    })
    return lower_value_runtime(result_ty, result), true
}

/*
Combines the shapes of two binary operands, allowing a scalar to broadcast to
a vector or matrix.

Returns:

- The combined shape and whether the operands are compatible.
*/
@(private = "file")
lower_combine_binary_shapes :: proc(
    l: ^Lower_Context,
    a, b: Lower_Shape_Info,
    span: Diag_Span,
) -> (
    info: Lower_Shape_Info,
    ok: bool,
) {
    if a.kind == b.kind {
        if a.kind == .Scalar {
            return a, true
        }
        if a.kind == .Vector && a.size == b.size {
            return a, true
        }
        if a.kind == .Matrix && a.columns == b.columns && a.rows == b.rows {
            return a, true
        }
        lower_report(l, span, "invalid-operand", "operand shapes do not match")
        return {}, false
    }
    // Scalar with vector/matrix broadcasts the scalar.
    if a.kind == .Scalar && b.kind != .Scalar {
        return b, true
    }
    if b.kind == .Scalar && a.kind != .Scalar {
        return a, true
    }
    lower_report(l, span, "invalid-operand", "operand shapes do not match")
    return {}, false
}

/*
Builds the result type for a combined shape, overriding the element kind to
its abstract default when `abstract` is set.
*/
@(private = "file")
lower_combined_result_type :: proc(
    l: ^Lower_Context,
    shape: Lower_Shape_Info,
    abstract: Lower_Abstract_Kind,
) -> Ir_Type_Handle {
    // Abstract values take their default concrete scalar kind.
    scalar_kind := shape.scalar_kind
    if abstract == .Int {
        scalar_kind = .I32
    } else if abstract == .Float {
        scalar_kind = .F32
    }
    #partial switch shape.kind {
    case .Scalar:
        return lower_type_scalar(l, scalar_kind)
    case .Vector:
        return lower_type_vector(l, shape.size, scalar_kind)
    case .Matrix:
        return lower_type_matrix(l, shape.columns, shape.rows, scalar_kind)
    }
    return INVALID_TYPE
}
