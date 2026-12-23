package lower

import d "../diag"
import ir "../ir"
import wgsl "../wgsl"

Abstract_Kind :: enum u8 {
    None,
    Int,
    Float,
}

VType :: struct {
    // Concrete IR type. For abstract values this is the default concrete shape
    // (i32/f32-based) used to describe the value's shape.
    ty:       ir.Type_Handle,
    abstract: Abstract_Kind,
}

Value :: struct {
    ty:         VType,
    expr:       ir.Expr_Handle,
    has_expr:   bool,
    is_const:   bool,
    const_expr: bool, // expression is a WGSL const-expression (early evaluation applies)
    const_val:  ir.Const_Value,
}

value_void :: proc() -> Value {
    return Value{ty = VType{ty = INVALID_TYPE}}
}

value_runtime :: proc(ty: ir.Type_Handle, expr: ir.Expr_Handle) -> Value {
    return Value{ty = VType{ty = ty}, expr = expr, has_expr = true}
}

value_const :: proc(ty: ir.Type_Handle, cv: ir.Const_Value) -> Value {
    return Value{ty = VType{ty = ty}, is_const = true, const_expr = true, const_val = cv}
}

value_is_void :: proc(v: Value) -> bool {
    return v.ty.ty == INVALID_TYPE
}

// -----------------------------------------------------------------------------
// Entry point
// -----------------------------------------------------------------------------

eval_expr :: proc(l: ^Lower, expr: ^wgsl.Expr) -> (Value, bool) {
    val, ok := eval_expr_impl(l, expr)
    if ok && val.is_const {
        val.const_expr = expr_is_const_expr(l, expr)
    }
    return val, ok
}

@(private = "file")
eval_expr_impl :: proc(l: ^Lower, expr: ^wgsl.Expr) -> (Value, bool) {
    #partial switch kind in expr.kind {
    case wgsl.Expr_Literal:
        return lower_literal(l, kind, expr.span)
    case wgsl.Expr_Ident:
        return lower_ident_value(l, kind.ident, expr.span)
    case wgsl.Expr_Call:
        return lower_call(l, kind, expr.span)
    case wgsl.Expr_Unary:
        return lower_unary_expr(l, kind, expr.span)
    case wgsl.Expr_Binary:
        return lower_binary_expr(l, kind, expr.span)
    case wgsl.Expr_Index:
        return lower_index_value(l, kind, expr.span)
    case wgsl.Expr_Member:
        return lower_member_value(l, kind, expr.span)
    }
    report(l, expr.span, "internal-error", "internal error: unhandled expression")
    return {}, false
}

// Evaluates `expr` with a contextual type hint. The hint is used to resolve
// zero-value constructors such as `vec2()` in `let v: vec2<f32> = vec2();`.
// Incompatible hints are ignored.
eval_expr_hint :: proc(l: ^Lower, expr: ^wgsl.Expr, hint: ir.Type_Handle) -> (Value, bool) {
    val, ok := eval_expr_hint_impl(l, expr, hint)
    if ok && val.is_const {
        val.const_expr = expr_is_const_expr(l, expr)
    }
    return val, ok
}

@(private = "file")
eval_expr_hint_impl :: proc(l: ^Lower, expr: ^wgsl.Expr, hint: ir.Type_Handle) -> (Value, bool) {
    if hint == INVALID_TYPE {
        return eval_expr(l, expr)
    }
    #partial switch kind in expr.kind {
    case wgsl.Expr_Call:
        return lower_call_hinted(l, kind, hint, expr.span)
    case:
        return eval_expr(l, expr)
    }
}

// Returns whether `expr` is a const-expression in the current context. Runtime
// `let` bindings are intentionally not const-expressions even if their value
// is known, so early-evaluation errors only trigger for actual const/override
// contexts.
expr_is_const_expr :: proc(l: ^Lower, expr: ^wgsl.Expr) -> bool {
    if expr == nil {
        return false
    }
    #partial switch kind in expr.kind {
    case wgsl.Expr_Literal:
        return true
    case wgsl.Expr_Ident:
        if len(kind.ident.template_args) > 0 {
            return false
        }
        if l.fn != nil {
            if local, found := lookup_local(l, kind.ident.name); found {
                return local.is_const_expr
            }
        }
        if sym, found := l.symbols[kind.ident.name]; found {
            return sym.kind == .Const
        }
        return false
    case wgsl.Expr_Unary:
        return expr_is_const_expr(l, kind.operand)
    case wgsl.Expr_Binary:
        return expr_is_const_expr(l, kind.left) && expr_is_const_expr(l, kind.right)
    case wgsl.Expr_Index:
        return expr_is_const_expr(l, kind.base) && expr_is_const_expr(l, kind.index)
    case wgsl.Expr_Member:
        return expr_is_const_expr(l, kind.base)
    case wgsl.Expr_Call:
        if sym, found := l.symbols[kind.callee.name]; found && sym.kind == .Function {
            return false
        }
        for arg in kind.args {
            if !expr_is_const_expr(l, arg) {
                return false
            }
        }
        return true
    }
    return false
}

// -----------------------------------------------------------------------------
// Literals
// -----------------------------------------------------------------------------

lower_literal :: proc(l: ^Lower, lit: wgsl.Expr_Literal, span: d.Span) -> (Value, bool) {
    if lit.is_bool {
        return Value {
                ty = VType{ty = type_scalar(l, .Bool)},
                is_const = true,
                const_val = ir.Const_Scalar{lit.bool_value},
            }, true
    }
    if lit.is_string {
        report(l, span, "unsupported", "string literals are not supported yet")
        return {}, false
    }
    if lit.is_float {
        #partial switch lit.number_kind {
        case .Abstract_Float:
            return Value {
                    ty = VType{ty = type_scalar(l, .F32), abstract = .Float},
                    is_const = true,
                    const_val = ir.Const_Scalar{lit.float_value},
                }, true
        case .F32:
            value := lit.float_value
            if abs(value) >= 3.4028235677973366e38 {
                report(l, span, "out-of-range", "floating-point literal is out of range for f32")
                return {}, false
            }
            return value_const(type_scalar(l, .F32), ir.Const_Scalar{f32(value)}), true
        case .F16:
            value := lit.float_value
            if abs(value) >= 65520.0 {
                report(l, span, "out-of-range", "floating-point literal is out of range for f16")
                return {}, false
            }
            return value_const(type_scalar(l, .F16), ir.Const_Scalar{f16(value)}), true
        case:
            report(l, span, "unsupported", "64-bit floating-point literals are not supported")
            return {}, false
        }
    }

    // Integer literal.
    raw := lit.int_value
    #partial switch lit.number_kind {
    case .Abstract_Int:
        if raw > u64(max(i64)) {
            report(
                l,
                span,
                "out-of-range",
                "integer literal is out of range for an abstract integer",
            )
            return {}, false
        }
        return Value {
                ty = VType{ty = type_scalar(l, .I32), abstract = .Int},
                is_const = true,
                const_val = ir.Const_Scalar{i64(raw)},
            }, true
    case .I32:
        if raw > u64(max(i32)) {
            report(l, span, "out-of-range", "integer literal is out of range for i32")
            return {}, false
        }
        return value_const(type_scalar(l, .I32), ir.Const_Scalar{i32(raw)}), true
    case .U32:
        if raw > u64(max(u32)) {
            report(l, span, "out-of-range", "integer literal is out of range for u32")
            return {}, false
        }
        return value_const(type_scalar(l, .U32), ir.Const_Scalar{u32(raw)}), true
    case .I64:
        if raw > u64(max(i64)) {
            report(l, span, "out-of-range", "integer literal is out of range for i64")
            return {}, false
        }
        return value_const(type_scalar(l, .I64), ir.Const_Scalar{i64(raw)}), true
    case .U64:
        return value_const(type_scalar(l, .U64), ir.Const_Scalar{u64(raw)}), true
    case:
        report(l, span, "unsupported", "64-bit integer literals are not supported")
        return {}, false
    }
}

// -----------------------------------------------------------------------------
// Identifiers and local bindings
// -----------------------------------------------------------------------------

lower_ident_value :: proc(l: ^Lower, ident: wgsl.Ident_Template, span: d.Span) -> (Value, bool) {
    if len(ident.template_args) > 0 {
        report(l, span, "invalid-expression", "unexpected template arguments on '%s'", ident.name)
        return {}, false
    }
    name := ident.name

    if l.fn != nil {
        if local, found := lookup_local(l, name); found {
            if l.const_ctx && !local.is_const_expr {
                report(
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
                    report(
                        l,
                        span,
                        "not-constant",
                        "variable '%s' cannot be used in a constant expression",
                        name,
                    )
                    return {}, false
                }
                ptr_info, _ := type_pointer_info(l, local.ty)
                load := ir.add_expression(l.module, ir.Expression {
                        kind = ir.Expr_Load{pointer = local.ptr},
                        ty = ptr_info.base,
                        span = span,
                    })
                return value_runtime(ptr_info.base, load), true
            }
            return local.value, true
        }
    }

    if value, is_ray_constant := ray_query_predeclared_constant(name); is_ray_constant {
        return value_const(type_scalar(l, .U32), ir.Const_Scalar{value}), true
    }

    if sym, found := l.symbols[name]; found {
        #partial switch sym.kind {
        case .Const:
            resolve_const_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            if sym.const_value.ty.abstract != .None {
                return Value {
                        ty        = sym.const_value.ty,
                        is_const  = true,
                        const_val = sym.const_value.const_val,
                    }, true
            }
            c := l.module.constants[int(sym.const_handle)]
            expr := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Constant{constant = sym.const_handle},
                ty = sym.ty,
                span = span,
            })
            return Value {
                    ty = VType{ty = sym.ty},
                    expr = expr,
                    has_expr = true,
                    is_const = true,
                    const_val = c.value,
                }, true
        case .Override:
            if l.const_ctx && !l.allow_overrides {
                report(
                    l,
                    span,
                    "not-constant",
                    "override '%s' cannot be used in a constant expression",
                    name,
                )
                return {}, false
            }
            resolve_override_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            expr := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Override{handle = sym.override_handle},
                ty = sym.ty,
                span = span,
            })
            return value_runtime(sym.ty, expr), true
        case .Global:
            resolve_global_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            g := l.module.globals[int(sym.global_handle)]
            record_global_ref(l, sym.global_handle)
            if g.address_space == .Handle {
                expr := ir.add_expression(l.module, ir.Expression {
                    kind = ir.Expr_Global_Reference{global = sym.global_handle},
                    ty = g.ty,
                    span = span,
                })
                return value_runtime(g.ty, expr), true
            }
            if l.const_ctx {
                report(
                    l,
                    span,
                    "not-constant",
                    "variable '%s' cannot be used in a constant expression",
                    name,
                )
                return {}, false
            }
            ptr_ty := type_pointer(l, g.ty, g.address_space, g.access)
            ptr := ir.add_expression(l.module, ir.Expression {
                    kind = ir.Expr_Global_Reference{global = sym.global_handle},
                    ty = ptr_ty,
                    span = span,
                })
            load := ir.add_expression(l.module, ir.Expression {
                    kind = ir.Expr_Load{pointer = ptr},
                    ty = g.ty,
                    span = span,
                })
            return value_runtime(g.ty, load), true
        case .Function:
            report(l, span, "invalid-expression", "function '%s' must be called", name)
            return {}, false
        case .Struct, .Alias:
            report(l, span, "invalid-expression", "type '%s' cannot be used as a value", name)
            return {}, false
        }
    }

    report(l, span, "unknown-identifier", "unknown identifier '%s'", name)
    return {}, false
}

ray_query_predeclared_constant :: proc(name: string) -> (u32, bool) {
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

// -----------------------------------------------------------------------------
// Pointers and lvalues
// -----------------------------------------------------------------------------

Pointer_Result :: struct {
    expr:       ir.Expr_Handle,
    ptr_ty:     ir.Type_Handle,
    pointee_ty: ir.Type_Handle,
}

inherit_pointer_type :: proc(
    l: ^Lower,
    base_ptr_ty: ir.Type_Handle,
    pointee: ir.Type_Handle,
) -> ir.Type_Handle {
    info, _ := type_pointer_info(l, base_ptr_ty)
    return type_pointer(l, pointee, info.address_space, info.access)
}

@(private = "file")
make_pointer_expr :: proc(
    l: ^Lower,
    base_expr: ir.Expr_Handle,
    base_ptr_ty: ir.Type_Handle,
    pointee: ir.Type_Handle,
    access_kind: ir.Expr_Kind,
    span: d.Span,
) -> Pointer_Result {
    ptr_ty := inherit_pointer_type(l, base_ptr_ty, pointee)
    ptr := ir.add_expression(l.module, ir.Expression {
        kind = access_kind,
        ty   = ptr_ty,
        span = span,
    })
    return Pointer_Result{expr = ptr, ptr_ty = ptr_ty, pointee_ty = pointee}
}

call_returns_pointer :: proc(l: ^Lower, call: wgsl.Expr_Call) -> bool {
    name := call.callee.name
    if name == "bufferView" || name == "bufferArrayView" {
        return true
    }
    if sym, found := l.symbols[name]; found && sym.kind == .Function {
        if sym.state != 2 {
            resolve_function_signature(l, sym)
        }
        if sym.state != 2 || !sym.has_result {
            return false
        }
        _, is_ptr := type_pointer_info(l, sym.result_ty)
        return is_ptr
    }
    return false
}

// Attempts to evaluate `expr` as a pointer (address) without reporting errors.
try_eval_pointer :: proc(l: ^Lower, expr: ^wgsl.Expr) -> (Pointer_Result, bool) {
    #partial switch kind in expr.kind {
    case wgsl.Expr_Ident:
        if len(kind.ident.template_args) > 0 {
            return {}, false
        }
        name := kind.ident.name
        if l.fn != nil {
            if local, found := lookup_local(l, name); found {
                if local.is_pointer {
                    info, ok := type_pointer_info(l, local.ty)
                    if !ok {
                        return {}, false
                    }
                    return Pointer_Result {
                            expr       = local.ptr,
                            ptr_ty     = local.ty,
                            pointee_ty = info.base,
                        }, true
                }
                // A value binding whose type is a pointer (a pointer parameter
                // or a let-bound pointer) can also be used as an address.
                if info, is_ptr := type_pointer_info(l, local.ty); is_ptr {
                    value := local.value
                    pe, ok := ensure_expr(l, &value, expr.span)
                    if !ok {
                        return {}, false
                    }
                    return Pointer_Result{expr = pe, ptr_ty = local.ty, pointee_ty = info.base},
                        true
                }
            }
        }
        if sym, found := l.symbols[name]; found && sym.kind == .Global {
            resolve_global_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            g := l.module.globals[int(sym.global_handle)]
            record_global_ref(l, sym.global_handle)
            if g.address_space == .Handle {
                return {}, false
            }
            ptr_ty := type_pointer(l, g.ty, g.address_space, g.access)
            ptr := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Global_Reference{global = sym.global_handle},
                ty = ptr_ty,
                span = expr.span,
            })
            return Pointer_Result{expr = ptr, ptr_ty = ptr_ty, pointee_ty = g.ty}, true
        }
        return {}, false

    case wgsl.Expr_Unary:
        if kind.op == .Deref {
            val, ok := eval_expr(l, kind.operand)
            if !ok {
                return {}, false
            }
            if val.ty.abstract != .None {
                return {}, false
            }
            info, is_ptr := type_pointer_info(l, val.ty.ty)
            if !is_ptr {
                return {}, false
            }
            pe, eok := ensure_expr(l, &val, expr.span)
            if !eok {
                return {}, false
            }
            return Pointer_Result{expr = pe, ptr_ty = val.ty.ty, pointee_ty = info.base}, true
        }
        if kind.op == .Addr_Of {
            return try_eval_pointer(l, kind.operand)
        }
        return {}, false

    case wgsl.Expr_Member:
        return try_eval_pointer_member(l, kind, expr.span)

    case wgsl.Expr_Index:
        return try_eval_pointer_index(l, kind, expr.span)

    case wgsl.Expr_Call:
        if !call_returns_pointer(l, kind) {
            return {}, false
        }
        val, ok := eval_expr(l, expr)
        if !ok || val.ty.abstract != .None || value_is_void(val) {
            return {}, false
        }
        info, is_ptr := type_pointer_info(l, val.ty.ty)
        if !is_ptr {
            return {}, false
        }
        pe, eok := ensure_expr(l, &val, expr.span)
        if !eok {
            return {}, false
        }
        return Pointer_Result{expr = pe, ptr_ty = val.ty.ty, pointee_ty = info.base}, true
    }
    return {}, false
}

@(private = "file")
try_eval_pointer_member :: proc(
    l: ^Lower,
    member: wgsl.Expr_Member,
    span: d.Span,
    allow_vector_swizzle := true,
) -> (
    Pointer_Result,
    bool,
) {
    if expr_is_pointer_value_without_deref(l, member.base) {
        require_module_feature(l, .Pointer_Composite_Access, span)
    }
    base, ok := try_eval_pointer(l, member.base)
    if !ok {
        return {}, false
    }
    base_inner := ir.type_get(l.module, base.pointee_ty).inner
    if st, is_struct := base_inner.(ir.Struct_Type); is_struct {
        for member_def, i in st.members {
            if member_def.name == member.field.name {
                ptr_ty := inherit_pointer_type(l, base.ptr_ty, member_def.ty)
                ptr := ir.add_expression(l.module, ir.Expression {
                    kind = ir.Expr_Access{base = base.expr, index = u32(i)},
                    ty = ptr_ty,
                    span = span,
                })
                return Pointer_Result{expr = ptr, ptr_ty = ptr_ty, pointee_ty = member_def.ty},
                    true
            }
        }
        return {}, false
    }
    if vec, is_vec := base_inner.(ir.Vector_Type); is_vec {
        if !allow_vector_swizzle {
            return {}, false
        }
        components, size, valid := parse_swizzle(member.field.name, vec.size)
        if !valid || size != 1 {
            return {}, false
        }
        elem_ty := type_scalar(l, vec.scalar)
        idx_ty := type_scalar(l, .U32)
        idx_expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Literal{value = ir.Scalar_Value(u32(components[0]))},
            ty = idx_ty,
            span = member.field.span,
        })
        ptr_ty := inherit_pointer_type(l, base.ptr_ty, elem_ty)
        ptr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Access_Index{base = base.expr, index = idx_expr},
            ty = ptr_ty,
            span = span,
        })
        return Pointer_Result{expr = ptr, ptr_ty = ptr_ty, pointee_ty = elem_ty}, true
    }
    return {}, false
}

check_index_bounds :: proc(
    l: ^Lower,
    base_ty: ir.Type_Handle,
    index_val: Value,
    index_expr: ^wgsl.Expr,
    span: d.Span,
) -> bool {
    if !index_val.is_const || !expr_is_const_expr(l, index_expr) {
        return true
    }
    scalar, is_scalar := index_val.const_val.(ir.Const_Scalar)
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
            report(l, span, "index-out-of-bounds", "index is out of bounds")
            return false
        }
        num = i64(v)
    }
    // Resolve pointers to their pointee type.
    t := ir.type_get(l.module, base_ty)
    resolved_ty := base_ty
    if ptr, is_ptr := t.inner.(ir.Pointer_Type); is_ptr {
        resolved_ty = ptr.base
        t = ir.type_get(l.module, resolved_ty)
    }
    has_bound := false
    bound: u32
    #partial switch inner in t.inner {
    case ir.Vector_Type:
        has_bound = true
        bound = u32(inner.size)
    case ir.Matrix_Type:
        has_bound = true
        bound = u32(inner.columns)
    case ir.Array_Type:
        if size, ok := inner.size.(ir.Array_Const); ok {
            has_bound = true
            bound = size.count
        }
    case ir.Binding_Array_Type:
        if size, ok := inner.size.(ir.Array_Const); ok {
            has_bound = true
            bound = size.count
        }
    }
    if num < 0 {
        report(l, span, "index-out-of-bounds", "index is out of bounds")
        return false
    }
    if has_bound && u64(num) >= u64(bound) {
        report(l, span, "index-out-of-bounds", "index is out of bounds")
        return false
    }
    return true
}

expr_is_pointer_value_without_deref :: proc(l: ^Lower, expr: ^wgsl.Expr) -> bool {
    if expr == nil {
        return false
    }
    #partial switch kind in expr.kind {
    case wgsl.Expr_Ident:
        if len(kind.ident.template_args) > 0 {
            return false
        }
        if l.fn != nil {
            if local, found := lookup_local(l, kind.ident.name); found {
                if local.is_pointer {
                    return false
                }
                if _, is_ptr := type_pointer_info(l, local.ty); is_ptr {
                    return true
                }
            }
        }
        return false
    case wgsl.Expr_Unary:
        if kind.op == .Deref {
            return false
        }
        if kind.op == .Addr_Of {
            return true
        }
        return false
    case wgsl.Expr_Index:
        return expr_is_pointer_value_without_deref(l, kind.base)
    case wgsl.Expr_Member:
        return expr_is_pointer_value_without_deref(l, kind.base)
    case wgsl.Expr_Call:
        return call_returns_pointer(l, kind)
    }
    return false
}

@(private = "file")
try_eval_pointer_index :: proc(
    l: ^Lower,
    index_expr: wgsl.Expr_Index,
    span: d.Span,
) -> (
    Pointer_Result,
    bool,
) {
    if expr_is_pointer_value_without_deref(l, index_expr.base) {
        require_module_feature(l, .Pointer_Composite_Access, span)
    }
    base, ok := try_eval_pointer(l, index_expr.base)
    if !ok {
        return {}, false
    }
    base_inner := ir.type_get(l.module, base.pointee_ty).inner
    elem_ty: ir.Type_Handle = INVALID_TYPE
    #partial switch inner in base_inner {
    case ir.Array_Type:
        elem_ty = inner.base
    case ir.Binding_Array_Type:
        elem_ty = inner.base
    case ir.Vector_Type:
        elem_ty = type_scalar(l, inner.scalar)
    case ir.Matrix_Type:
        elem_ty = type_vector(l, inner.rows, inner.scalar)
    }
    if elem_ty == INVALID_TYPE {
        return {}, false
    }
    idx_val, idx_ok := eval_expr(l, index_expr.index)
    if !idx_ok {
        return {}, false
    }
    if !check_index_bounds(l, base.pointee_ty, idx_val, index_expr.index, index_expr.index.span) {
        return {}, false
    }
    idx_val__v24, idx_conv := materialize_index(l, idx_val, index_expr.index.span)
    idx_val = idx_val__v24
    if !idx_conv {
        return {}, false
    }
    idx_expr, expr_ok := ensure_expr(l, &idx_val, index_expr.index.span)
    if !expr_ok {
        return {}, false
    }
    ptr_ty := inherit_pointer_type(l, base.ptr_ty, elem_ty)
    ptr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Access_Index{base = base.expr, index = idx_expr},
        ty = ptr_ty,
        span = span,
    })
    return Pointer_Result{expr = ptr, ptr_ty = ptr_ty, pointee_ty = elem_ty}, true
}

materialize_index :: proc(l: ^Lower, val_in: Value, span: d.Span) -> (Value, bool) {
    val := val_in
    if val.ty.abstract != .None {
        if !type_is_scalar(l, val.ty.ty) {
            report(l, span, "type-mismatch", "index must be an integer scalar")
            return {}, false
        }
        // Default materialization yields i32, which is a valid index type.
        materialized, ok := materialize_default(l, val, span)
        if !ok {
            return {}, false
        }
        val = materialized
    }
    if val.ty.ty == INVALID_TYPE || !type_is_scalar(l, val.ty.ty) {
        report(l, span, "type-mismatch", "index must be an integer scalar")
        return {}, false
    }
    kind, kind_ok := type_scalar_kind(l, val.ty.ty)
    if !kind_ok || !ir.scalar_kind_is_integer(kind) {
        report(l, span, "type-mismatch", "index must be an integer scalar")
        return {}, false
    }
    return val, true
}

// Evaluates an expression that must produce a pointer (assignment target,
// address-of operand, etc.).
eval_pointer_required :: proc(l: ^Lower, expr: ^wgsl.Expr) -> (Pointer_Result, bool) {
    if result, ok := try_eval_pointer(l, expr); ok {
        return result, true
    }
    report(l, expr.span, "not-assignable", "expression is not assignable")
    return {}, false
}

load_from_pointer :: proc(l: ^Lower, ptr: Pointer_Result, span: d.Span) -> (Value, bool) {
    if l.const_ctx {
        report(l, span, "not-constant", "indirect access is not allowed in a constant expression")
        return {}, false
    }
    load := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Load{pointer = ptr.expr},
        ty = ptr.pointee_ty,
        span = span,
    })
    return value_runtime(ptr.pointee_ty, load), true
}

// -----------------------------------------------------------------------------
// Swizzles
// -----------------------------------------------------------------------------

parse_swizzle :: proc(name: string, vector_size: u8) -> (components: [4]u8, size: u8, ok: bool) {
    if len(name) == 0 || len(name) > 4 {
        return {}, 0, false
    }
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

// -----------------------------------------------------------------------------
// Member and index access on values
// -----------------------------------------------------------------------------

lower_member_value :: proc(l: ^Lower, member: wgsl.Expr_Member, span: d.Span) -> (Value, bool) {
    // Pointer chains first: `u.field`, etc. Vector swizzles are left to the
    // value path below so that rvalue swizzles always lower the same way
    // regardless of whether the base happens to be addressable.
    if ptr, ok := try_eval_pointer_member(l, member, span, false); ok {
        return load_from_pointer(l, ptr, span)
    }

    // Pointer composite access also allows vector swizzles directly on a
    // pointer value (`p.xy`).
    if expr_is_pointer_value_without_deref(l, member.base) {
        if base_ptr, pok := try_eval_pointer(l, member.base); pok {
            if vec, is_vec := ir.type_get(l.module, base_ptr.pointee_ty).inner.(ir.Vector_Type);
               is_vec {
                components, size, valid := parse_swizzle(member.field.name, vec.size)
                if valid {
                    require_module_feature(l, .Pointer_Composite_Access, span)
                    base_loaded, load_ok := load_from_pointer(l, base_ptr, span)
                    if !load_ok {
                        return {}, false
                    }
                    result_ty: ir.Type_Handle
                    if size == 1 {
                        result_ty = type_scalar(l, vec.scalar)
                    } else {
                        result_ty = type_vector(l, size, vec.scalar)
                    }
                    base_expr, expr_ok := ensure_expr(l, &base_loaded, member.base.span)
                    if !expr_ok {
                        return {}, false
                    }
                    swizzle := ir.add_expression(l.module, ir.Expression {
                        kind = ir.Expr_Swizzle {
                            base       = base_expr,
                            components = components,
                            size       = size,
                        },
                        ty = result_ty,
                        span = span,
                    })
                    return value_runtime(result_ty, swizzle), true
                }
            }
        }
    }

    base, ok := eval_expr(l, member.base)
    if !ok {
        return {}, false
    }
    if base.ty.abstract != .None && !base.is_const {
        report(
            l,
            member.base.span,
            "internal-error",
            "internal error: abstract non-constant value",
        )
        return {}, false
    }
    base_inner := ir.type_get(l.module, base.ty.ty).inner

    if st, is_struct := base_inner.(ir.Struct_Type); is_struct {
        for member_def, index in st.members {
            if member_def.name != member.field.name {
                continue
            }
            if base.is_const {
                extracted, eok := const_extract_field(
                    l,
                    base.ty.ty,
                    base.const_val,
                    u32(index),
                    member_def.ty,
                )
                if eok {
                    return value_const(member_def.ty, extracted), true
                }
            }
            base_expr, expr_ok := ensure_expr(l, &base, member.base.span)
            if !expr_ok {
                return {}, false
            }
            access := ir.add_expression(l.module, ir.Expression {
                    kind = ir.Expr_Access_Value{base = base_expr, index = u32(index)},
                    ty = member_def.ty,
                    span = span,
                })
            return value_runtime(member_def.ty, access), true
        }
        report(
            l,
            member.field.span,
            "unknown-member",
            "struct '%s' has no member '%s'",
            st.name,
            member.field.name,
        )
        return {}, false
    }

    if vec, is_vec := base_inner.(ir.Vector_Type); is_vec {
        components, size, valid := parse_swizzle(member.field.name, vec.size)
        if !valid {
            report(
                l,
                member.field.span,
                "invalid-swizzle",
                "invalid swizzle '%s' for a %d-component vector",
                member.field.name,
                vec.size,
            )
            return {}, false
        }
        result_ty: ir.Type_Handle
        if size == 1 {
            result_ty = type_scalar(l, vec.scalar)
        } else {
            result_ty = type_vector(l, size, vec.scalar)
        }
        if base.is_const {
            if _, is_zero := base.const_val.(ir.Const_Zero); is_zero && base.ty.abstract != .None {
                return Value {
                        ty = VType{ty = result_ty, abstract = base.ty.abstract},
                        is_const = true,
                        const_val = ir.Const_Zero{},
                    }, true
            }
            leaves, leaves_ok := const_leaves(l, base.ty.ty, base.const_val)
            if !leaves_ok || len(leaves) != int(vec.size) {
                report(l, span, "internal-error", "internal error: invalid vector constant")
                return {}, false
            }
            if size == 1 {
                leaf := leaves[components[0]]
                return Value {
                        ty = VType{ty = result_ty, abstract = base.ty.abstract},
                        is_const = true,
                        const_val = abstract_normalize_const(
                            ir.Const_Scalar{leaf},
                            base.ty.abstract,
                        ),
                    }, true
            }
            comps := make([]ir.Const_Value, int(size))
            for i in 0 ..< int(size) {
                comps[i] = abstract_normalize_const(
                    ir.Const_Scalar{leaves[components[i]]},
                    base.ty.abstract,
                )
            }
            return Value {
                    ty = VType{ty = result_ty, abstract = base.ty.abstract},
                    is_const = true,
                    const_val = ir.Const_Composite{components = comps},
                }, true
        }
        base_expr, expr_ok := ensure_expr(l, &base, member.base.span)
        if !expr_ok {
            return {}, false
        }
        swizzle := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Swizzle{base = base_expr, components = components, size = size},
                ty = result_ty,
                span = span,
            })
        return value_runtime(result_ty, swizzle), true
    }

    report(
        l,
        member.field.span,
        "invalid-member",
        "type %s has no member '%s'",
        ir.type_name(l.module, base.ty.ty),
        member.field.name,
    )
    return {}, false
}

lower_index_value :: proc(l: ^Lower, index_expr: wgsl.Expr_Index, span: d.Span) -> (Value, bool) {
    if ptr, ok := try_eval_pointer_index(l, index_expr, span); ok {
        return load_from_pointer(l, ptr, span)
    }

    base, base_ok := eval_expr(l, index_expr.base)
    if !base_ok {
        return {}, false
    }
    if base.ty.abstract != .None && !base.is_const {
        report(
            l,
            index_expr.base.span,
            "internal-error",
            "internal error: abstract non-constant value",
        )
        return {}, false
    }
    base_inner := ir.type_get(l.module, base.ty.ty).inner

    elem_ty: ir.Type_Handle = INVALID_TYPE
    #partial switch inner in base_inner {
    case ir.Vector_Type:
        elem_ty = type_scalar(l, inner.scalar)
    case ir.Matrix_Type:
        elem_ty = type_vector(l, inner.rows, inner.scalar)
    case ir.Array_Type:
        elem_ty = inner.base
    case ir.Binding_Array_Type:
        elem_ty = inner.base
    }
    if elem_ty == INVALID_TYPE {
        report(
            l,
            index_expr.base.span,
            "invalid-index",
            "type %s cannot be indexed",
            ir.type_name(l.module, base.ty.ty),
        )
        return {}, false
    }

    index_val, idx_ok := eval_expr(l, index_expr.index)
    if !idx_ok {
        return {}, false
    }
    if !check_index_bounds(l, base.ty.ty, index_val, index_expr.index, index_expr.index.span) {
        return {}, false
    }
    index_val__v25, idx_conv := materialize_index(l, index_val, index_expr.index.span)
    index_val = index_val__v25
    if !idx_conv {
        return {}, false
    }

    index_is_const_expr := expr_is_const_expr(l, index_expr.index)

    if base.is_const && index_val.is_const && index_is_const_expr {
        if _, is_zero := base.const_val.(ir.Const_Zero); is_zero && base.ty.abstract != .None {
            return Value {
                    ty = VType{ty = elem_ty, abstract = base.ty.abstract},
                    is_const = true,
                    const_val = ir.Const_Zero{},
                }, true
        }
        index_scalar, is_scalar := index_val.const_val.(ir.Const_Scalar)
        if is_scalar {
            index_num, num_ok := ir.scalar_value_to_i64(index_scalar.value)
            if num_ok && index_num >= 0 {
                extracted, eok := const_extract_field(
                    l,
                    base.ty.ty,
                    base.const_val,
                    u32(index_num),
                    elem_ty,
                )
                if !eok {
                    report(
                        l,
                        index_expr.index.span,
                        "index-out-of-bounds",
                        "index is out of bounds",
                    )
                    return {}, false
                }
                if base.ty.abstract != .None {
                    return Value {
                            ty = VType{ty = elem_ty, abstract = base.ty.abstract},
                            is_const = true,
                            const_val = abstract_normalize_const(extracted, base.ty.abstract),
                        }, true
                }
                return value_const(elem_ty, extracted), true
            }
        }
    }

    base_expr, base_ok2 := ensure_expr(l, &base, index_expr.base.span)
    if !base_ok2 {
        return {}, false
    }
    idx_expr_handle, idx_ok2 := ensure_expr(l, &index_val, index_expr.index.span)
    if !idx_ok2 {
        return {}, false
    }
    access := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Access_Index_Value{base = base_expr, index = idx_expr_handle},
        ty = elem_ty,
        span = span,
    })
    return value_runtime(elem_ty, access), true
}

// Extracts member/element `index` from a constant aggregate value.
const_extract_field :: proc(
    l: ^Lower,
    ty: ir.Type_Handle,
    value: ir.Const_Value,
    index: u32,
    elem_ty: ir.Type_Handle,
) -> (
    ir.Const_Value,
    bool,
) {
    expanded := const_expand_zero(l, ty, value)
    comp, is_comp := expanded.(ir.Const_Composite)
    if !is_comp {
        return ir.Const_Zero{}, false
    }
    t := ir.type_get(l.module, ty)
    #partial switch inner in t.inner {
    case ir.Struct_Type, ir.Array_Type:
        if int(index) >= len(comp.components) {
            return ir.Const_Zero{}, false
        }
        return comp.components[index], true
    case ir.Vector_Type:
        if int(index) >= len(comp.components) {
            return ir.Const_Zero{}, false
        }
        return comp.components[index], true
    case ir.Matrix_Type:
        if int(index) >= int(inner.columns) {
            return ir.Const_Zero{}, false
        }
        rows := int(inner.rows)
        col := make([]ir.Const_Value, rows)
        for r in 0 ..< rows {
            pos := int(index) * rows + r
            if pos >= len(comp.components) {
                return ir.Const_Zero{}, false
            }
            col[r] = comp.components[pos]
        }
        return ir.Const_Composite{components = col}, true
    }
    _ = elem_ty
    return ir.Const_Zero{}, false
}

// -----------------------------------------------------------------------------
// Unary and binary operators
// -----------------------------------------------------------------------------

to_ir_unary_op :: proc(op: wgsl.Unary_Op) -> ir.Unary_Op {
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

lower_unary_expr :: proc(l: ^Lower, unary: wgsl.Expr_Unary, span: d.Span) -> (Value, bool) {
    switch unary.op {
    case .Addr_Of:
        ptr, ok := eval_pointer_required(l, unary.operand)
        if !ok {
            return {}, false
        }
        return value_runtime(ptr.ptr_ty, ptr.expr), true
    case .Deref:
        operand, ok := eval_expr(l, unary.operand)
        if !ok {
            return {}, false
        }
        if operand.ty.abstract != .None {
            report(l, unary.operand.span, "invalid-deref", "cannot dereference a scalar value")
            return {}, false
        }
        info, is_ptr := type_pointer_info(l, operand.ty.ty)
        if !is_ptr {
            report(
                l,
                unary.operand.span,
                "invalid-deref",
                "type %s is not a pointer",
                ir.type_name(l.module, operand.ty.ty),
            )
            return {}, false
        }
        operand_expr, expr_ok := ensure_expr(l, &operand, unary.operand.span)
        if !expr_ok {
            return {}, false
        }
        return load_from_pointer(
            l,
            Pointer_Result{expr = operand_expr, ptr_ty = operand.ty.ty, pointee_ty = info.base},
            span,
        )
    case .Negate, .Not, .Bitwise_Not:
        operand, ok := eval_expr(l, unary.operand)
        if !ok {
            return {}, false
        }
        return lower_unary_apply(l, unary.op, operand, span)
    }
    return {}, false
}

lower_unary_apply :: proc(
    l: ^Lower,
    op: wgsl.Unary_Op,
    operand_in: Value,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    operand := operand_in
    if value_is_void(operand) {
        report(l, span, "invalid-operand", "unary operator applied to void expression")
        return {}, false
    }
    if !unary_operand_valid(l, op, operand, span) {
        return {}, false
    }
    if operand.ty.abstract != .None {
        folded, fold_ok := const_unary_fold(l, to_ir_unary_op(op), &operand, operand.ty.ty, span)
        if !fold_ok {
            return {}, false
        }
        return Value {
                ty = VType{ty = operand.ty.ty, abstract = operand.ty.abstract},
                is_const = true,
                const_expr = operand.const_expr,
                const_val = folded,
            }, true
    }
    if operand.is_const {
        old_suppress := l.suppress_const_errors
        before := len(l.diags)
        if !operand.const_expr {
            l.suppress_const_errors += 1
        }
        folded, fold_ok := const_unary_fold(l, to_ir_unary_op(op), &operand, operand.ty.ty, span)
        l.suppress_const_errors = old_suppress
        if fold_ok {
            result := value_const(operand.ty.ty, folded)
            result.const_expr = operand.const_expr
            return result, true
        }
        if operand.const_expr || len(l.diags) > before {
            return {}, false
        }
    }
    operand_expr, expr_ok := ensure_expr(l, &operand, span)
    if !expr_ok {
        return {}, false
    }
    result := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Unary{op = to_ir_unary_op(op), operand = operand_expr},
        ty = operand.ty.ty,
        span = span,
    })
    return value_runtime(operand.ty.ty, result), true
}

@(private = "file")
unary_operand_valid :: proc(l: ^Lower, op: wgsl.Unary_Op, operand: Value, span: d.Span) -> bool {
    scalar_kind: ir.Scalar_Kind
    has_scalar := false
    if operand.ty.abstract == .None {
        if !type_is_scalar(l, operand.ty.ty) && !type_is_vector(l, operand.ty.ty) {
            report(l, span, "invalid-operand", "invalid operand type for unary operator")
            return false
        }
        kind, ok := type_scalar_kind(l, operand.ty.ty)
        if !ok {
            report(l, span, "invalid-operand", "invalid operand type for unary operator")
            return false
        }
        scalar_kind = kind
        has_scalar = true
    }
    switch op {
    case .Not:
        if operand.ty.abstract != .None || scalar_kind != .Bool {
            report(l, span, "invalid-operand", "'!' requires a boolean operand")
            return false
        }
        return true
    case .Bitwise_Not:
        if operand.ty.abstract == .Int {
            return true
        }
        if !has_scalar || !ir.scalar_kind_is_integer(scalar_kind) {
            report(l, span, "invalid-operand", "'~' requires an integer operand")
            return false
        }
        return true
    case .Negate:
        if operand.ty.abstract != .None {
            return true
        }
        if !has_scalar ||
           ir.scalar_kind_is_signed(scalar_kind) ||
           ir.scalar_kind_is_float(scalar_kind) {
            return true
        }
        report(l, span, "invalid-operand", "unary '-' requires a signed numeric operand")
        return false
    case .Addr_Of, .Deref:
        return true
    }
    return false
}

Binary_Category :: enum u8 {
    Arithmetic,
    Bitwise,
    Shift,
    Comparison,
    Logical,
}

binary_category :: proc(op: wgsl.Binary_Op) -> Binary_Category {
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

to_ir_binary_op :: proc(op: wgsl.Binary_Op) -> ir.Binary_Op {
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

// Converts an abstract integer value to an abstract float value of the same
// shape (scalar/vector/matrix), preserving constantness.
abstract_int_to_float :: proc(l: ^Lower, val: Value, span: d.Span) -> (Value, bool) {
    if val.ty.abstract != .Int {
        return val, true
    }
    if !val.is_const {
        report(l, span, "internal-error", "internal error: non-constant abstract int")
        return {}, false
    }
    converted, ok := abstract_value_convert_to_float(val.const_val, val.ty.ty)
    if !ok {
        report(l, span, "internal-error", "internal error: invalid abstract int constant")
        return {}, false
    }
    new_shape := abstract_shape_to_float(l, val.ty.ty)
    if new_shape == INVALID_TYPE {
        report(l, span, "type-mismatch", "cannot convert abstract integer aggregate to float")
        return {}, false
    }
    return Value {
            ty = VType{ty = new_shape, abstract = .Float},
            is_const = true,
            const_expr = val.const_expr,
            const_val = converted,
        }, true
}

@(private = "file")
abstract_shape_to_float :: proc(l: ^Lower, ty: ir.Type_Handle) -> ir.Type_Handle {
    if ty == INVALID_TYPE {
        return INVALID_TYPE
    }
    t := ir.type_get(l.module, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return type_scalar(l, .F32)
    case ir.Vector_Type:
        return type_vector(l, inner.size, .F32)
    case ir.Matrix_Type:
        return type_matrix(l, inner.columns, inner.rows, .F32)
    case ir.Array_Type:
        base := abstract_shape_to_float(l, inner.base)
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        return type_array(l, base, inner.size)
    }
    return INVALID_TYPE
}

@(private = "file")
abstract_value_convert_to_float :: proc(
    value: ir.Const_Value,
    ty: ir.Type_Handle,
) -> (
    ir.Const_Value,
    bool,
) {
    #partial switch v in value {
    case ir.Const_Scalar:
        i, ok := v.value.(i64)
        if !ok {
            return ir.Const_Zero{}, false
        }
        return ir.Const_Scalar{f64(i)}, true
    case ir.Const_Composite:
        comps := make([]ir.Const_Value, len(v.components))
        for comp, i in v.components {
            converted, ok := abstract_value_convert_to_float(comp, ty)
            if !ok {
                return ir.Const_Zero{}, false
            }
            comps[i] = converted
        }
        return ir.Const_Composite{components = comps}, true
    case ir.Const_Zero:
        return ir.Const_Zero{}, true
    }
    return ir.Const_Zero{}, false
}

// Shape helpers for binary operand combination.
Shape_Info :: struct {
    kind:        enum {
        Scalar,
        Vector,
        Matrix,
    },
    scalar:      ir.Type_Handle, // scalar type handle of the elements
    scalar_kind: ir.Scalar_Kind,
    size:        u8, // vector size
    columns:     u8,
    rows:        u8,
}

get_shape_info :: proc(l: ^Lower, ty: ir.Type_Handle) -> (info: Shape_Info, ok: bool) {
    if ty == INVALID_TYPE {
        return {}, false
    }
    t := ir.type_get(l.module, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        info.kind = .Scalar
        info.scalar_kind = inner.kind
        info.scalar = type_scalar(l, inner.kind)
        return info, true
    case ir.Vector_Type:
        info.kind = .Vector
        info.scalar_kind = inner.scalar
        info.size = inner.size
        info.scalar = type_scalar(l, inner.scalar)
        return info, true
    case ir.Matrix_Type:
        info.kind = .Matrix
        info.scalar_kind = inner.scalar
        info.columns = inner.columns
        info.rows = inner.rows
        info.scalar = type_scalar(l, inner.scalar)
        return info, true
    }
    return {}, false
}

lower_binary_expr :: proc(l: ^Lower, binary: wgsl.Expr_Binary, span: d.Span) -> (Value, bool) {
    left, left_ok := eval_expr(l, binary.left)
    if !left_ok {
        return {}, false
    }
    // Constant logical operators short-circuit: the right operand is still
    // type-checked, but constant-evaluation errors in it are guarded.
    guarded_short_circuit := false
    if binary.op == .Logical_And || binary.op == .Logical_Or {
        if kind, kind_ok := type_scalar_kind(l, left.ty.ty);
           kind_ok && kind == .Bool && type_is_scalar(l, left.ty.ty) && left.is_const {
            expanded := const_expand_zero(l, left.ty.ty, left.const_val)
            if scalar, is_scalar := expanded.(ir.Const_Scalar); is_scalar {
                if b, is_bool := scalar.value.(bool); is_bool {
                    if (binary.op == .Logical_And && !b) || (binary.op == .Logical_Or && b) {
                        guarded_short_circuit = true
                        old_suppress := l.suppress_const_errors
                        l.suppress_const_errors += 1
                        before := len(l.diags)
                        right, right_ok := eval_expr(l, binary.right)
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
                        return value_const(type_scalar(l, .Bool), ir.Const_Scalar{b}), true
                    }
                }
            }
        }
    }
    _ = guarded_short_circuit
    right, right_ok := eval_expr(l, binary.right)
    if !right_ok {
        return {}, false
    }
    return lower_binary_values(l, binary.op, left, right, span)
}

lower_binary_values :: proc(
    l: ^Lower,
    op: wgsl.Binary_Op,
    left, right: Value,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    if value_is_void(left) || value_is_void(right) {
        report(l, span, "invalid-operand", "binary operator applied to void expression")
        return {}, false
    }

    category := binary_category(op)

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

Fold_Attempt :: struct {
    value:    ir.Const_Value,
    ok:       bool,
    fallback: bool,
}

@(private = "file")
const_binary_fold_lenient :: proc(
    l: ^Lower,
    op: ir.Binary_Op,
    a, b: ^Value,
    a_ty, b_ty, result_ty: ir.Type_Handle,
    span: d.Span,
) -> Fold_Attempt {
    early := a.const_expr && b.const_expr
    old_suppress := l.suppress_const_errors
    before := len(l.diags)
    if !early {
        l.suppress_const_errors += 1
    }
    folded, fold_ok := const_binary_fold(l, op, a, b, a_ty, b_ty, result_ty, span)
    l.suppress_const_errors = old_suppress
    if fold_ok {
        return Fold_Attempt{value = folded, ok = true}
    }
    if early || len(l.diags) > before {
        return Fold_Attempt{}
    }
    return Fold_Attempt{fallback = true}
}

@(private = "file")
lower_logical_binary :: proc(
    l: ^Lower,
    op: wgsl.Binary_Op,
    left, right: Value,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    left_m, lok := coerce_value(l, left, type_scalar(l, .Bool), span)
    if !lok {
        report(l, span, "invalid-operand", "logical operators require boolean operands")
        return {}, false
    }
    right_m, rok := coerce_value(l, right, type_scalar(l, .Bool), span)
    if !rok {
        report(l, span, "invalid-operand", "logical operators require boolean operands")
        return {}, false
    }
    if left_m.is_const && right_m.is_const {
        attempt := const_binary_fold_lenient(
            l,
            to_ir_binary_op(op),
            &left_m,
            &right_m,
            type_scalar(l, .Bool),
            type_scalar(l, .Bool),
            type_scalar(l, .Bool),
            span,
        )
        if attempt.ok {
            result := value_const(type_scalar(l, .Bool), attempt.value)
            result.const_expr = left_m.const_expr && right_m.const_expr
            return result, true
        }
        if !attempt.fallback {
            return {}, false
        }
    }
    left_expr, leok := ensure_expr(l, &left_m, binary_operand_span(left, span))
    if !leok {
        return {}, false
    }
    right_expr, reok := ensure_expr(l, &right_m, span)
    if !reok {
        return {}, false
    }
    result := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Binary{op = to_ir_binary_op(op), left = left_expr, right = right_expr},
            ty = type_scalar(l, .Bool),
            span = span,
        })
    return value_runtime(type_scalar(l, .Bool), result), true
}

binary_operand_span :: proc(v: Value, fallback: d.Span) -> d.Span {
    _ = v
    return fallback
}

@(private = "file")
lower_shift_binary :: proc(
    l: ^Lower,
    op: wgsl.Binary_Op,
    left_in, right_in: Value,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    left := left_in
    right := right_in
    // Left operand: integer scalar or vector.
    left_shape, left_shape_ok := get_shape_info(l, left.ty.ty)
    if !left_shape_ok ||
       left_shape.kind == .Matrix ||
       left.ty.abstract == .Float ||
       (left.ty.abstract == .None && !ir.scalar_kind_is_integer(left_shape.scalar_kind)) {
        report(l, span, "invalid-operand", "shift operators require integer operands")
        return {}, false
    }

    // Right operand: u32 scalar or vecN<u32> matching left vector size.
    right_target: ir.Type_Handle
    #partial switch left_shape.kind {
    case .Scalar:
        right_target = type_scalar(l, .U32)
    case .Vector:
        right_target = type_vector(l, left_shape.size, .U32)
    case .Matrix:
        unreachable()
    }
    if right.ty.abstract != .None {
        // Abstract shift amounts convert to u32.
        converted, cok := coerce_value(l, right, right_target, span)
        if !cok {
            return {}, false
        }
        right = converted
    } else if right.ty.ty != right_target {
        report(
            l,
            span,
            "invalid-operand",
            "shift amount must be %s, found %s",
            ir.type_name(l.module, right_target),
            ir.type_name(l.module, right.ty.ty),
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
            leaves, leaves_ok := const_leaves(l, right.ty.ty, right.const_val)
            if !leaves_ok {
                report(l, span, "internal-error", "internal error: invalid shift amount constant")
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
                    report(l, span, "const-eval", "shift amount must be less than %d", width)
                    return {}, false
                }
            }
        }
    }

    if left.ty.abstract == .Int && left.is_const && right.is_const {
        attempt := const_binary_fold_lenient(
            l,
            to_ir_binary_op(op),
            &left,
            &right,
            left.ty.ty,
            right_target,
            left.ty.ty,
            span,
        )
        if attempt.ok {
            result := Value {
                ty = VType{ty = left.ty.ty, abstract = .Int},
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
        attempt := const_binary_fold_lenient(
            l,
            to_ir_binary_op(op),
            &left,
            &right,
            left.ty.ty,
            right_target,
            left.ty.ty,
            span,
        )
        if attempt.ok {
            result := value_const(left.ty.ty, attempt.value)
            result.const_expr = left.const_expr && right.const_expr
            return result, true
        }
        if !attempt.fallback {
            return {}, false
        }
    }

    left_expr, leok := ensure_expr(l, &left, span)
    if !leok {
        return {}, false
    }
    right_expr, reok := ensure_expr(l, &right, span)
    if !reok {
        return {}, false
    }
    result := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Binary{op = to_ir_binary_op(op), left = left_expr, right = right_expr},
            ty = left.ty.ty,
            span = span,
        })
    return value_runtime(left.ty.ty, result), true
}


@(private = "file")
lower_comparison_binary :: proc(
    l: ^Lower,
    op: wgsl.Binary_Op,
    left_in, right_in: Value,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    left := left_in
    right := right_in
    // Comparisons require both operands to have the same shape.
    left_shape, left_shape_ok := get_shape_info(l, left.ty.ty)
    right_shape, right_shape_ok := get_shape_info(l, right.ty.ty)
    if !left_shape_ok || !right_shape_ok || left_shape.kind != right_shape.kind {
        report(l, span, "invalid-operand", "comparison operands must have the same type")
        return {}, false
    }
    if left_shape.kind == .Vector && left_shape.size != right_shape.size {
        report(l, span, "invalid-operand", "comparison operands must have the same type")
        return {}, false
    }
    if left_shape.kind == .Matrix &&
       (left_shape.columns != right_shape.columns || left_shape.rows != right_shape.rows) {
        report(l, span, "invalid-operand", "comparison operands must have the same type")
        return {}, false
    }

    // Resolve abstract operands.
    if left.ty.abstract != .None || right.ty.abstract != .None {
        if left.ty.abstract == .Int && right.ty.abstract == .Float {
            converted, ok := abstract_int_to_float(l, left, span)
            if !ok {
                return {}, false
            }
            left = converted
        } else if left.ty.abstract == .Float && right.ty.abstract == .Int {
            converted, ok := abstract_int_to_float(l, right, span)
            if !ok {
                return {}, false
            }
            right = converted
        }
        // If one side is concrete, materialize the abstract side to it.
        if left.ty.abstract == .None && right.ty.abstract != .None {
            converted, ok := coerce_value(l, right, left.ty.ty, span)
            if !ok {
                return {}, false
            }
            right = converted
        } else if right.ty.abstract == .None && left.ty.abstract != .None {
            converted, ok := coerce_value(l, left, right.ty.ty, span)
            if !ok {
                return {}, false
            }
            left = converted
        } else if left.ty.abstract != .None && right.ty.abstract != .None {
            // Same abstract kind; shapes already match.
        }
    } else if left.ty.ty != right.ty.ty {
        report(
            l,
            span,
            "invalid-operand",
            "comparison operands must have the same type, found %s and %s",
            ir.type_name(l.module, left.ty.ty),
            ir.type_name(l.module, right.ty.ty),
        )
        return {}, false
    }

    ordered := op != .Equal && op != .Not_Equal
    operand_abstract := left.ty.abstract != .None ? left.ty.abstract : right.ty.abstract
    if ordered {
        if left_shape.scalar_kind == .Bool ||
           (left_shape.scalar_kind == .Bool && operand_abstract == .None) {
            report(l, span, "invalid-operand", "ordered comparisons require numeric operands")
            return {}, false
        }
    }

    result_ty: ir.Type_Handle
    if left_shape.kind == .Vector {
        result_ty = type_vector(l, left_shape.size, .Bool)
    } else if left_shape.kind == .Matrix {
        report(l, span, "invalid-operand", "matrices cannot be compared")
        return {}, false
    } else {
        result_ty = type_scalar(l, .Bool)
    }

    if left.is_const && right.is_const {
        attempt := const_binary_fold_lenient(
            l,
            to_ir_binary_op(op),
            &left,
            &right,
            left.ty.ty,
            right.ty.ty,
            result_ty,
            span,
        )
        if attempt.ok {
            result := value_const(result_ty, attempt.value)
            result.const_expr = left.const_expr && right.const_expr
            return result, true
        }
        if !attempt.fallback {
            return {}, false
        }
    }

    // Non-constant comparisons are never abstract.
    left_expr, leok := ensure_expr(l, &left, span)
    if !leok {
        return {}, false
    }
    right_expr, reok := ensure_expr(l, &right, span)
    if !reok {
        return {}, false
    }
    result := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Binary{op = to_ir_binary_op(op), left = left_expr, right = right_expr},
            ty = result_ty,
            span = span,
        })
    return value_runtime(result_ty, result), true
}

@(private = "file")
lower_arith_binary :: proc(
    l: ^Lower,
    op: wgsl.Binary_Op,
    left_in, right_in: Value,
    is_bitwise: bool,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    left := left_in
    right := right_in
    left_shape, left_shape_ok := get_shape_info(l, left.ty.ty)
    right_shape, right_shape_ok := get_shape_info(l, right.ty.ty)
    if !left_shape_ok || !right_shape_ok {
        report(l, span, "invalid-operand", "invalid operands for arithmetic operator")
        return {}, false
    }

    // Matrix operands: division and remainder are not defined for matrices.
    if (op == .Div || op == .Rem) && (left_shape.kind == .Matrix || right_shape.kind == .Matrix) {
        report(l, span, "invalid-operand", "division and remainder are not defined for matrices")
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
            report(l, span, "invalid-operand", "matrix operands must have matching types")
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
    combined, combined_ok := combine_binary_shapes(l, left_shape, right_shape, span)
    if !combined_ok {
        return {}, false
    }

    // Abstract kinds: align abstract int with abstract float first.
    left_abstract := left.ty.abstract
    right_abstract := right.ty.abstract
    if left_abstract == .Int && right_abstract == .Float {
        converted, ok := abstract_int_to_float(l, left, span)
        if !ok {
            return {}, false
        }
        left = converted
        left_abstract = .Float
    } else if left_abstract == .Float && right_abstract == .Int {
        converted, ok := abstract_int_to_float(l, right, span)
        if !ok {
            return {}, false
        }
        right = converted
        right_abstract = .Float
    }

    // Determine the element scalar kind.
    result_abstract := Abstract_Kind.None
    element_kind: ir.Scalar_Kind
    if left_abstract != .None && right_abstract != .None {
        if left_abstract != right_abstract {
            report(l, span, "invalid-operand", "operand types do not match")
            return {}, false
        }
        result_abstract = left_abstract
        element_kind = left_abstract == .Float ? .F32 : .I32
    } else {
        concrete_kind: ir.Scalar_Kind
        have_concrete := false
        if left_abstract == .None {
            concrete_kind = left_shape.scalar_kind
            have_concrete = true
        }
        if right_abstract == .None {
            if have_concrete && right_shape.scalar_kind != concrete_kind {
                report(l, span, "invalid-operand", "operand types do not match")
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
            target := scalar_aggregate_type(l, left_shape, element_kind)
            if target == INVALID_TYPE {
                report(l, span, "invalid-operand", "operand shapes do not match")
                return {}, false
            }
            converted, ok := coerce_value(l, left, target, span)
            if !ok {
                return {}, false
            }
            left = converted
            left_shape, _ = get_shape_info(l, left.ty.ty)
        }
        if right_abstract != .None {
            target := scalar_aggregate_type(l, right_shape, element_kind)
            if target == INVALID_TYPE {
                report(l, span, "invalid-operand", "operand shapes do not match")
                return {}, false
            }
            converted, ok := coerce_value(l, right, target, span)
            if !ok {
                return {}, false
            }
            right = converted
            right_shape, _ = get_shape_info(l, right.ty.ty)
        }

        // Concrete operands must be either the combined shape or a scalar with
        // the same element kind.
        if !operand_matches_combined(l, left, left_shape, combined, element_kind) {
            report(l, span, "invalid-operand", "operand shapes do not match")
            return {}, false
        }
        if !operand_matches_combined(l, right, right_shape, combined, element_kind) {
            report(l, span, "invalid-operand", "operand shapes do not match")
            return {}, false
        }
    } else {
        // Both abstract: scalar broadcast of a scalar with an aggregate is not
        // possible for abstract values (the abstract scalar shape is scalar);
        // combined shape comes from the aggregate operand's default shape.
        if left_shape.kind != combined.kind || right_shape.kind != combined.kind {
            // Allow scalar broadcast: the scalar stays scalar, the aggregate
            // keeps its default shape.
        }
    }

    // Validate the operator for the element kind.
    if result_abstract == .Int {
        // Abstract integers support all integer operators; `%` is integer.
    } else if result_abstract == .Float {
        if is_bitwise {
            report(l, span, "invalid-operand", "operator is not defined for floating-point values")
            return {}, false
        }
    } else {
        switch {
        case is_bitwise:
            if !ir.scalar_kind_is_integer(element_kind) && element_kind != .Bool {
                report(
                    l,
                    span,
                    "invalid-operand",
                    "bitwise operators require integer or boolean operands",
                )
                return {}, false
            }
        case:
            if element_kind == .Bool {
                report(l, span, "invalid-operand", "arithmetic operators require numeric operands")
                return {}, false
            }
        }
    }

    result_shape := combined
    result_shape.scalar_kind = element_kind
    result_ty := combined_result_type(l, result_shape, result_abstract)
    if result_ty == INVALID_TYPE {
        report(l, span, "invalid-operand", "invalid operand shape")
        return {}, false
    }

    if left.is_const && right.is_const {
        attempt := const_binary_fold_lenient(
            l,
            to_ir_binary_op(op),
            &left,
            &right,
            left.ty.ty,
            right.ty.ty,
            result_ty,
            span,
        )
        if attempt.ok {
            if result_abstract != .None {
                result := Value {
                    ty = VType{ty = result_ty, abstract = result_abstract},
                    is_const = true,
                    const_expr = left.const_expr && right.const_expr,
                    const_val = attempt.value,
                }
                return result, true
            }
            result := value_const(result_ty, attempt.value)
            result.const_expr = left.const_expr && right.const_expr
            return result, true
        }
        if !attempt.fallback {
            return {}, false
        }
    }

    left_expr, leok := ensure_expr(l, &left, span)
    if !leok {
        return {}, false
    }
    right_expr, reok := ensure_expr(l, &right, span)
    if !reok {
        return {}, false
    }
    result := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Binary{op = to_ir_binary_op(op), left = left_expr, right = right_expr},
            ty = result_ty,
            span = span,
        })
    return value_runtime(result_ty, result), true
}

@(private = "file")
scalar_aggregate_type :: proc(
    l: ^Lower,
    shape: Shape_Info,
    kind: ir.Scalar_Kind,
) -> ir.Type_Handle {
    #partial switch shape.kind {
    case .Scalar:
        return type_scalar(l, kind)
    case .Vector:
        return type_vector(l, shape.size, kind)
    case .Matrix:
        return type_matrix(l, shape.columns, shape.rows, kind)
    }
    return INVALID_TYPE
}

@(private = "file")
operand_matches_combined :: proc(
    l: ^Lower,
    val: Value,
    shape: Shape_Info,
    combined: Shape_Info,
    element_kind: ir.Scalar_Kind,
) -> bool {
    if shape.kind == .Scalar && combined.kind != .Scalar {
        return shape.scalar_kind == element_kind
    }
    if combined.kind == .Scalar {
        return shape.kind == .Scalar && shape.scalar_kind == element_kind
    }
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

@(private = "file")
lower_matrix_mul :: proc(
    l: ^Lower,
    left_in: Value,
    right_in: Value,
    span: d.Span,
) -> (
    Value,
    bool,
) {
    left := left_in
    right := right_in
    left_shape, lok := get_shape_info(l, left.ty.ty)
    right_shape, rok := get_shape_info(l, right.ty.ty)
    if !lok || !rok || left.ty.abstract != .None || right.ty.abstract != .None {
        report(l, span, "invalid-operand", "unsupported matrix multiplication operands")
        return {}, false
    }
    if left_shape.scalar_kind != right_shape.scalar_kind ||
       !ir.scalar_kind_is_float(left_shape.scalar_kind) {
        report(l, span, "invalid-operand", "matrix operands must have the same float scalar type")
        return {}, false
    }
    result_ty: ir.Type_Handle = INVALID_TYPE
    if left_shape.kind == .Matrix && right_shape.kind == .Vector {
        if left_shape.columns != right_shape.size {
            report(l, span, "invalid-operand", "matrix and vector dimensions do not match")
            return {}, false
        }
        result_ty = type_vector(l, left_shape.rows, left_shape.scalar_kind)
    } else if left_shape.kind == .Vector && right_shape.kind == .Matrix {
        if left_shape.size != right_shape.rows {
            report(l, span, "invalid-operand", "vector and matrix dimensions do not match")
            return {}, false
        }
        result_ty = type_vector(l, right_shape.columns, left_shape.scalar_kind)
    } else if left_shape.kind == .Matrix && right_shape.kind == .Matrix {
        if left_shape.columns != right_shape.rows {
            report(l, span, "invalid-operand", "matrix dimensions do not match")
            return {}, false
        }
        result_ty = type_matrix(l, right_shape.columns, left_shape.rows, left_shape.scalar_kind)
    } else {
        report(l, span, "invalid-operand", "invalid operands for '*'")
        return {}, false
    }

    left_expr, leok := ensure_expr(l, &left, span)
    if !leok {
        return {}, false
    }
    right_expr, reok := ensure_expr(l, &right, span)
    if !reok {
        return {}, false
    }
    result := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Binary{op = .Multiply, left = left_expr, right = right_expr},
        ty = result_ty,
        span = span,
    })
    return value_runtime(result_ty, result), true
}

@(private = "file")
combine_binary_shapes :: proc(
    l: ^Lower,
    a, b: Shape_Info,
    span: d.Span,
) -> (
    info: Shape_Info,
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
        report(l, span, "invalid-operand", "operand shapes do not match")
        return {}, false
    }
    // Scalar with vector/matrix broadcasts the scalar.
    if a.kind == .Scalar && b.kind != .Scalar {
        return b, true
    }
    if b.kind == .Scalar && a.kind != .Scalar {
        return a, true
    }
    report(l, span, "invalid-operand", "operand shapes do not match")
    return {}, false
}

@(private = "file")
combined_result_type :: proc(
    l: ^Lower,
    shape: Shape_Info,
    abstract: Abstract_Kind,
) -> ir.Type_Handle {
    scalar_kind := shape.scalar_kind
    if abstract == .Int {
        scalar_kind = .I32
    } else if abstract == .Float {
        scalar_kind = .F32
    }
    #partial switch shape.kind {
    case .Scalar:
        return type_scalar(l, scalar_kind)
    case .Vector:
        return type_vector(l, shape.size, scalar_kind)
    case .Matrix:
        return type_matrix(l, shape.columns, shape.rows, scalar_kind)
    }
    return INVALID_TYPE
}
