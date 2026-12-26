package shader

/*
Statement and function-body lowering for the WGSL front end.

Turns parsed statements into IR statements, manages lexical scopes and local
bindings, resolves function signatures and entry-point attributes, and lowers
assignments, swizzle targets, control flow and loops. Statement routines append
to an output statement list instead of returning values, while conditions and
expressions go through the expression lowerer.

Diagnostics are reported through `lower_report` on `l`. A routine that cannot
finish has already reported the reason and leaves the output list with whatever
was lowered before the failure.
*/

/*
Binding stored for a local name inside a function body. Pointer bindings
(`is_pointer`) address a local variable through `ptr`; value bindings carry
`value`. `is_const_expr` is true only for local `const` declarations, which
may be used inside constant expressions.
*/
Lower_Local_Value :: struct {
    // Pointer bindings address a local variable; value bindings hold a value.
    is_pointer:    bool,
    // usable in constant expressions (local `const`)
    is_const_expr: bool,
    // valid when is_pointer
    ptr:           Ir_Expr_Handle,
    // pointer type when is_pointer, value type otherwise
    ty:            Ir_Type_Handle,
    // valid when !is_pointer
    value:         Lower_Value,
}

/*
Per-function lowering state attached to `Lower_Context.fn`. Tracks lexical
scopes, deferred statements, locals, referenced globals and the control-flow
nesting depths used to validate `break` and `continue`.
*/
Lower_Function_Ctx :: struct {
    // lexical scopes, innermost last
    scopes:                   [dynamic]map[string]Lower_Local_Value,
    // deferred statements for the next flush
    pending:                  [dynamic]Ir_Stmt_Handle,
    // locals owned by the function
    locals:                   [dynamic]Ir_Local_Handle,
    // module-scope globals referenced by the body
    referenced_globals:       [dynamic]Ir_Global_Handle,
    // dedup set for referenced_globals
    referenced_global_seen:   map[Ir_Global_Handle]bool,
    // expressions lowered for this function
    evaluated_exprs:          [dynamic]Ir_Expr_Handle,
    // stage restrictions required by the body
    stage_requirements:       Ir_Stage_Requirements,
    // current expression needs uniform control flow
    expr_uniformity_required: bool,
    // loop nesting depth
    loop_depth:               int,
    // switch nesting depth
    switch_depth:             int,
    // continuing-block nesting depth
    continuing_depth:         int,
    // loop and switch nesting depth
    breakable_depth:          int,
    // breakable depth per active continuing
    continuing_break_depths:  [dynamic]int,
}

// Scope helpers

/*
Pushes a fresh lexical scope onto the current function.

Note:

- The scope map uses the active context allocator, which lowering binds to the
  module allocator.
*/
lower_push_scope :: proc(l: ^Lower_Context) {
    // Each scope is its own name table.
    append(&l.fn.scopes, make(map[string]Lower_Local_Value))
}

/*
Pops the innermost lexical scope; ignored when no scope is active.
*/
lower_pop_scope :: proc(l: ^Lower_Context) {
    // Popping drops the map handle; storage stays with the module allocator.
    if len(l.fn.scopes) > 0 {
        resize(&l.fn.scopes, len(l.fn.scopes) - 1)
    }
}

/*
Looks up `name` from the innermost scope outwards.

Returns:

- The binding and whether it was found.
*/
lower_lookup_local :: proc(l: ^Lower_Context, name: string) -> (Lower_Local_Value, bool) {
    if l.fn == nil {
        return {}, false
    }
    // Search from the innermost scope outwards.
    #reverse for scope in l.fn.scopes {
        if value, found := scope[name]; found {
            return value, true
        }
    }
    return {}, false
}

/*
Binds `name` in the innermost scope, reporting duplicate names.

Returns:

- `true` on success.

Note:

- `_` is rejected as a declaration name.
*/
lower_bind_local :: proc(
    l: ^Lower_Context,
    name: string,
    value: Lower_Local_Value,
    span: Diag_Span,
) -> bool {
    // `_` cannot be declared as a name.
    if name == "_" {
        lower_report(l, span, "invalid-identifier", "'_' cannot be used as a declaration name")
        return false
    }
    // Ensure a scope exists even if the caller forgot to push one.
    if len(l.fn.scopes) == 0 {
        lower_push_scope(l)
    }
    top := &l.fn.scopes[len(l.fn.scopes) - 1]
    // Redeclaration in the same scope is an error.
    if _, exists := top[name]; exists {
        lower_report(l, span, "redefinition", "redefinition of '%s' in the same scope", name)
        return false
    }
    top[name] = value
    return true
}

/*
Moves deferred statements from the function context into `out`.

Note:

- Does nothing outside a function body.
*/
lower_flush_pending :: proc(l: ^Lower_Context, out: ^[dynamic]Ir_Stmt_Handle) {
    if l.fn == nil {
        return
    }
    // Move all deferred statements in order.
    for handle in l.fn.pending {
        append(out, handle)
    }
    resize(&l.fn.pending, 0)
}

/*
Defers `handle` so the next flush emits it before the following statement.
*/
lower_push_pending :: proc(l: ^Lower_Context, handle: Ir_Stmt_Handle) {
    // Deferred statements only exist while a function body is being lowered.
    if l.fn != nil {
        append(&l.fn.pending, handle)
    }
}

/*
Records `handle` as referenced by the current function body, at most once.
*/
lower_record_global_ref :: proc(l: ^Lower_Context, handle: Ir_Global_Handle) {
    if l.fn == nil {
        return
    }
    // Only the first reference is recorded.
    if !l.fn.referenced_global_seen[handle] {
        l.fn.referenced_global_seen[handle] = true
        append(&l.fn.referenced_globals, handle)
    }
}

/*
Marks pipeline-stage restrictions discovered while lowering a statement.

Note:

- Ignored outside a function body.
*/
lower_set_stage_requirements :: proc(
    l: ^Lower_Context,
    fragment_only := false,
    compute_only := false,
    not_vertex := false,
) {
    if l.fn == nil {
        return
    }
    // Each requirement is sticky for the function being lowered.
    if fragment_only {
        l.fn.stage_requirements.fragment_only = true
    }
    if compute_only {
        l.fn.stage_requirements.compute_only = true
    }
    if not_vertex {
        l.fn.stage_requirements.not_vertex = true
    }
}

/*
Flags that the expression being lowered requires uniform control flow.
*/
lower_mark_expr_uniformity_required :: proc(l: ^Lower_Context) {
    // The requirement is collected on the function currently being lowered.
    if l.fn != nil {
        l.fn.expr_uniformity_required = true
    }
}

// Function signatures

/*
Resolves the signature of every function symbol in declaration order.

Note:

- Resolved signatures are cached on the symbol (`state == 2`).
*/
lower_resolve_function_signatures :: proc(l: ^Lower_Context) {
    // Walk symbols in declaration order.
    for sym in l.symbol_order {
        if sym.kind == .Ir_Function {
            lower_resolve_function_signature(l, sym)
        }
    }
}

/*
Reports whether `name` is an IO attribute allowed on entry point parameters
and results.
*/
@(private = "file")
lower_is_io_attr_name :: proc(name: string) -> bool {
    // Only entry point IO decorations are accepted here.
    switch name {
    case "location", "builtin", "interpolate", "invariant", "blend_src", "per_primitive":
        return true
    }
    return false
}

/*
Resolves the single module-scope variable named by an external mesh or payload
attribute.

Inputs:

- `attr`: Attribute whose argument names the variable.
- `arg_index`: Index of the argument naming the variable.
- `kind_name`: Attribute name used in diagnostics.

Returns:

- `handle`: The resolved global handle.
- `ok`: Whether resolution succeeded.

Note:

- Reports diagnostics on the attribute or its argument.
*/
@(private = "file")
lower_resolve_external_global_attr :: proc(
    l: ^Lower_Context,
    attr: Wgsl_Attribute,
    arg_index: int,
    kind_name: string,
) -> (
    handle: Ir_Global_Handle,
    ok: bool,
) {
    // The attribute takes exactly one variable name.
    if len(attr.args) != 1 {
        lower_report(l, attr.span, "attribute-argument", "'@%s' expects one argument", kind_name)
        return 0, false
    }
    name, is_ident := lower_expr_ident_name(attr.args[arg_index])
    if !is_ident {
        lower_report(
            l,
            attr.args[arg_index].span,
            "attribute-argument",
            "'@%s' expects a variable name",
            kind_name,
        )
        return 0, false
    }
    // The argument must name a module-scope variable.
    sym, found := l.symbols[name]
    if !found || sym.kind != .Global {
        lower_report(
            l,
            attr.args[arg_index].span,
            "unknown-identifier",
            "'%s' is not a module-scope variable",
            name,
        )
        return 0, false
    }
    // Resolve the variable so its handle is available.
    lower_resolve_global_symbol(l, sym)
    if sym.state != 2 {
        return 0, false
    }
    return sym.global_handle, true
}

/*
Resolves and caches a function's signature, attributes and entry point
metadata.

Note:

- `sym.state` is 1 while resolving and 2 when complete; callers treat `state
  != 2` as an already-reported failure.
*/
lower_resolve_function_signature :: proc(l: ^Lower_Context, sym: ^Lower_Symbol) {
    // Signatures resolve once; state 2 means already cached.
    if sym.state == 2 {
        return
    }
    // Mark in-progress so recursive references do not loop.
    sym.state = 1
    dcl := sym.decl.kind.(Wgsl_Decl_Function)

    // Function attributes.
    has_stage := false
    stage: Ir_Shader_Stage
    early_depth_test: Maybe(Ir_Early_Depth_Test)
    mesh_output_global: Maybe(Ir_Global_Handle)
    task_payload_global: Maybe(Ir_Global_Handle)
    incoming_payload_global: Maybe(Ir_Global_Handle)
    workgroup_args: [3]^Wgsl_Expr
    workgroup_count := 0
    workgroup_span: Diag_Span
    subgroup_size_attr: Maybe(Wgsl_Attribute)
    must_use := false
    seen_must_use := false
    // Stage, resource and hint attributes are validated together.
    for attr in sym.decl.attrs {
        switch attr.name {
        case "vertex", "fragment", "compute":
            if attr.has_parens {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@%s' does not take arguments",
                    attr.name,
                )
                return
            }
            if has_stage {
                lower_report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate shader stage attribute",
                )
                return
            }
            has_stage = true
            stage =
                attr.name == "vertex" ? .Vertex : attr.name == "fragment" ? .Fragment : .Compute
        case "task", "mesh", "ray_generation", "miss", "any_hit", "closest_hit":
            if attr.name == "task" || attr.name == "mesh" {
                lower_require_module_feature(l, .Mesh_Shader, attr.span)
            } else {
                lower_require_module_feature(l, .Ray_Tracing_Pipeline, attr.span)
            }
            if attr.name != "mesh" && attr.has_parens {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@%s' does not take arguments",
                    attr.name,
                )
                return
            }
            if has_stage {
                lower_report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate shader stage attribute",
                )
                return
            }
            has_stage = true
            switch attr.name {
            case "task":
                stage = .Task
            case "mesh":
                stage = .Mesh
                handle, ok := lower_resolve_external_global_attr(l, attr, 0, "mesh")
                if !ok {
                    return
                }
                mesh_output_global = handle
            case "ray_generation":
                stage = .Ray_Generation
            case "miss":
                stage = .Miss
            case "any_hit":
                stage = .Any_Hit
            case "closest_hit":
                stage = .Closest_Hit
            }
        case "payload":
            lower_require_module_feature(l, .Mesh_Shader, attr.span)
            if task_payload_global != nil {
                lower_report(l, attr.span, "duplicate-attribute", "duplicate '@payload' attribute")
                return
            }
            handle, ok := lower_resolve_external_global_attr(l, attr, 0, "payload")
            if !ok {
                return
            }
            task_payload_global = handle
        case "incoming_payload":
            lower_require_module_feature(l, .Ray_Tracing_Pipeline, attr.span)
            if incoming_payload_global != nil {
                lower_report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate '@incoming_payload' attribute",
                )
                return
            }
            handle, ok := lower_resolve_external_global_attr(l, attr, 0, "incoming_payload")
            if !ok {
                return
            }
            incoming_payload_global = handle
        case "workgroup_size":
            if workgroup_count > 0 {
                lower_report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate '@workgroup_size' attribute",
                )
                return
            }
            if len(attr.args) < 1 || len(attr.args) > 3 {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@workgroup_size' expects one to three arguments",
                )
                return
            }
            for i in 0 ..< len(attr.args) {
                workgroup_args[i] = attr.args[i]
            }
            workgroup_count = len(attr.args)
            workgroup_span = attr.span
        case "must_use":
            if seen_must_use {
                lower_report(l, attr.span, "duplicate-attribute", "duplicate '@must_use' attribute")
                return
            }
            seen_must_use = true
            if attr.has_parens {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@must_use' does not take arguments",
                )
                return
            }
            if dcl.result == nil {
                lower_report(
                    l,
                    attr.span,
                    "invalid-attribute",
                    "'@must_use' requires the function to return a value",
                )
                return
            }
            must_use = true
        case "subgroup_size":
            lower_require_module_feature(l, .Subgroup_Size_Control, attr.span)
            if _, has := subgroup_size_attr.?; has {
                lower_report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate '@subgroup_size' attribute",
                )
                return
            }
            if len(attr.args) != 1 {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@subgroup_size' expects one argument",
                )
                return
            }
            subgroup_size_attr = attr
        // Diagnostic control attributes are informational for lowering.
        case "diagnostic":
        case "early_depth_test":
            if len(attr.args) != 1 {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@early_depth_test' expects one argument",
                )
                return
            }
            name, is_ident := lower_expr_ident_name(attr.args[0])
            if !is_ident {
                lower_report(
                    l,
                    attr.args[0].span,
                    "attribute-argument",
                    "expected early depth test mode",
                )
                return
            }
            edt := Ir_Early_Depth_Test{}
            switch name {
            case "force":
                edt.force = true
            case "greater_equal":
                edt.conservative = .Greater
            case "less_equal":
                edt.conservative = .Less
            case "unchanged":
                edt.conservative = .Unchanged
            case:
                lower_report(
                    l,
                    attr.args[0].span,
                    "attribute-argument",
                    "unknown early depth test mode '%s'",
                    name,
                )
                return
            }
            early_depth_test = edt
        case:
            lower_report(
                l,
                attr.span,
                "unknown-attribute",
                "unknown attribute '@%s' on function",
                attr.name,
            )
            return
        }
    }

    // Validate the workgroup size against the entry point stage.
    workgroup_size := [3]u32{0, 0, 0}
    workgroup_size_exprs: [3]Maybe(Ir_Expr_Handle)
    has_workgroup_size := workgroup_count > 0
    needs_workgroup_size := has_stage && (stage == .Compute || stage == .Task || stage == .Mesh)
    if workgroup_count > 0 && !needs_workgroup_size {
        lower_report(
            l,
            workgroup_span,
            "invalid-attribute",
            "'@workgroup_size' is only valid on compute, task and mesh entry points",
        )
        return
    }
    if needs_workgroup_size {
        if workgroup_count == 0 {
            lower_report(
                l,
                sym.decl.span,
                "missing-attribute",
                "entry point '%s' requires '@workgroup_size'",
                sym.name,
            )
            return
        }
        for i in 0 ..< 3 {
            workgroup_size[i] = 1
        }
        have_kind := false
        common_kind: Ir_Scalar_Kind
        for i in 0 ..< workgroup_count {
            old_const := l.const_ctx
            old_overrides := l.allow_overrides
            l.const_ctx = true
            l.allow_overrides = true
            val, ok := lower_eval_expr(l, workgroup_args[i])
            l.const_ctx = old_const
            l.allow_overrides = old_overrides
            if !ok {
                return
            }
            if val.ty.abstract == .None {
                kind, kind_ok := lower_type_scalar_kind(l, val.ty.ty)
                if !kind_ok ||
                   (kind != .I32 && kind != .U32) ||
                   !lower_type_is_scalar(l, val.ty.ty) {
                    lower_report(
                        l,
                        workgroup_args[i].span,
                        "attribute-argument",
                        "'@workgroup_size' arguments must be integer scalar values",
                    )
                    return
                }
                if have_kind && kind != common_kind {
                    lower_report(
                        l,
                        workgroup_args[i].span,
                        "attribute-argument",
                        "'@workgroup_size' arguments cannot mix signed and unsigned integer types",
                    )
                    return
                }
                common_kind = kind
                have_kind = true
            }
            if !val.is_const {
                if val.ty.abstract != .None {
                    lower_report(
                        l,
                        workgroup_args[i].span,
                        "attribute-argument",
                        "override-dependent '@workgroup_size' arguments must be i32 or u32 values",
                    )
                    return
                }
                expr, expr_ok := lower_ensure_expr(l, &val, workgroup_args[i].span)
                if !expr_ok {
                    return
                }
                workgroup_size_exprs[i] = expr
                continue
            }
            value, value_ok := lower_const_abstract_to_u32(l, &val)
            if !value_ok || value == 0 {
                lower_report(
                    l,
                    workgroup_args[i].span,
                    "attribute-argument",
                    "'@workgroup_size' arguments must be positive u32 values",
                )
                return
            }
            workgroup_size[i] = value
        }
    }

    // Subgroup size is only meaningful on compute entry points.
    subgroup_size: Maybe(u32)
    subgroup_size_expr: Maybe(Ir_Expr_Handle)
    if attr, has_subgroup_size := subgroup_size_attr.?; has_subgroup_size {
        if !has_stage || stage != .Compute {
            lower_report(
                l,
                attr.span,
                "invalid-attribute",
                "'@subgroup_size' is only valid on compute entry points",
            )
            return
        }
        val_expr := attr.args[0]
        old_const := l.const_ctx
        old_overrides := l.allow_overrides
        l.const_ctx = true
        l.allow_overrides = true
        val, ok := lower_eval_expr(l, val_expr)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if !ok {
            return
        }
        if val.ty.abstract == .None {
            kind, kind_ok := lower_type_scalar_kind(l, val.ty.ty)
            if !kind_ok || (kind != .I32 && kind != .U32) || !lower_type_is_scalar(l, val.ty.ty) {
                lower_report(
                    l,
                    val_expr.span,
                    "attribute-argument",
                    "'@subgroup_size' argument must be an i32 or u32 value",
                )
                return
            }
        } else if val.ty.abstract != .Int {
            lower_report(
                l,
                val_expr.span,
                "attribute-argument",
                "'@subgroup_size' argument must be an integer value",
            )
            return
        }
        if val.is_const {
            value, vok := lower_const_abstract_to_u32(l, &val)
            if !vok || value == 0 || !lower_is_power_of_two(value) {
                lower_report(
                    l,
                    val_expr.span,
                    "attribute-argument",
                    "'@subgroup_size' constant must be a positive power of two",
                )
                return
            }
            subgroup_size = value
        } else {
            if val.ty.abstract != .None {
                lower_report(
                    l,
                    val_expr.span,
                    "attribute-argument",
                    "override-dependent '@subgroup_size' arguments must be i32 or u32 values",
                )
                return
            }
            expr, eok := lower_ensure_expr(l, &val, val_expr.span)
            if !eok {
                return
            }
            subgroup_size_expr = expr
        }
    }

    // Parameters.
    params := make([]Ir_Function_Argument, len(dcl.params))
    param_types := make([]Ir_Type_Handle, len(dcl.params))
    param_bindings := make([]Maybe(Ir_Io_Binding), len(dcl.params))
    for param, i in dcl.params {
        ty := lower_resolve_type_expr(l, param.ty)
        if ty == INVALID_TYPE {
            return
        }
        if lower_type_contains_override_array(l, ty) {
            lower_report(
                l,
                param.span,
                "invalid-type",
                "override-sized arrays are only allowed in workgroup variables and pointers",
            )
            return
        }
        if lower_type_is_buffer(l, ty) {
            lower_report(
                l,
                param.span,
                "invalid-type",
                "buffer types cannot be used as function parameters",
            )
            return
        }
        if lower_type_is_pointer(l, ty) {
            info, _ := lower_type_pointer_info(l, ty)
            core_allowed :=
                (info.address_space == .Ir_Function || info.address_space == .Private) &&
                lower_type_constructible(l, info.base)
            if !core_allowed {
                lower_require_module_feature(l, .Unrestricted_Pointer_Parameters, param.span)
            }
        } else if !lower_type_constructible(l, ty) && !lower_type_is_handle(l, ty) {
            lower_report(
                l,
                param.span,
                "invalid-type",
                "function parameter type is not constructible",
            )
            return
        }
        // Handle types (textures/samplers) and pointer types are valid
        // function parameters.
        binding: Maybe(Ir_Io_Binding)
        if has_stage {
            for attr in param.attrs {
                if !lower_is_io_attr_name(attr.name) {
                    lower_report(
                        l,
                        attr.span,
                        "unknown-attribute",
                        "unknown attribute '@%s' on parameter",
                        attr.name,
                    )
                    return
                }
            }
            binding = lower_parse_io_binding(l, param.attrs, ty, param.span)
        } else if len(param.attrs) > 0 {
            lower_report(
                l,
                param.attrs[0].span,
                "invalid-attribute",
                "attributes on parameters are only valid on entry points",
            )
            return
        }
        param_types[i] = ty
        param_bindings[i] = binding
        params[i] = Ir_Function_Argument {
            name    = param.name.name,
            ty      = ty,
            binding = binding,
            span    = param.span,
        }
    }

    // Result.
    // Validate the optional result type and its IO binding.
    has_result := dcl.result != nil
    result_ty: Ir_Type_Handle = INVALID_TYPE
    result_binding: Maybe(Ir_Io_Binding)
    result_obj: Maybe(Ir_Function_Result)
    if dcl.result != nil {
        result_ty = lower_resolve_type_expr(l, dcl.result.ty)
        if result_ty == INVALID_TYPE {
            return
        }
        if lower_type_is_image(l, result_ty) ||
           lower_type_is_sampler(l, result_ty) ||
           lower_type_is_acceleration_structure(l, result_ty) {
            lower_report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "functions cannot return handle types",
            )
            return
        }
        if lower_type_contains_override_array(l, result_ty) {
            lower_report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "functions cannot return override-sized arrays",
            )
            return
        }
        if lower_type_is_buffer(l, result_ty) {
            lower_report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "functions cannot return buffer types",
            )
            return
        }
        if lower_type_is_pointer(l, result_ty) {
            lower_report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "functions cannot return pointer types",
            )
            return
        }
        if !lower_type_constructible(l, result_ty) {
            lower_report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "function return type is not constructible",
            )
            return
        }
        if has_stage {
            for attr in dcl.result.attrs {
                if !lower_is_io_attr_name(attr.name) {
                    lower_report(
                        l,
                        attr.span,
                        "unknown-attribute",
                        "unknown attribute '@%s' on function result",
                        attr.name,
                    )
                    return
                }
            }
            result_binding = lower_parse_io_binding(l, dcl.result.attrs, result_ty, dcl.result.span)
        } else if len(dcl.result.attrs) > 0 {
            lower_report(
                l,
                dcl.result.attrs[0].span,
                "invalid-attribute",
                "attributes on function results are only valid on entry points",
            )
            return
        }
        result_obj = Ir_Function_Result {
            ty      = result_ty,
            binding = result_binding,
            span    = dcl.result.span,
        }
    }

    if has_stage {
        if stage == .Mesh && has_result {
            lower_report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "mesh entry points cannot return a value",
            )
            return
        }
        if stage == .Task {
            if !has_result {
                lower_report(
                    l,
                    sym.decl.span,
                    "invalid-return-type",
                    "task entry points must return mesh_task_size",
                )
                return
            }
        }
        if stage == .Ray_Generation ||
           stage == .Miss ||
           stage == .Any_Hit ||
           stage == .Closest_Hit {
            if has_result {
                lower_report(
                    l,
                    dcl.result.span,
                    "invalid-return-type",
                    "ray tracing entry points cannot return a value",
                )
                return
            }
        }
        if mesh_handle, has_mesh := mesh_output_global.?; has_mesh {
            g := l.module.globals[int(mesh_handle)]
            if g.address_space != .Work_Group {
                lower_report(
                    l,
                    sym.decl.span,
                    "invalid-address-space",
                    "'@mesh' variable '%s' must be in the workgroup address space",
                    g.name,
                )
                return
            }
        }
        if payload_handle, has_payload := task_payload_global.?; has_payload {
            g := l.module.globals[int(payload_handle)]
            if g.address_space != .Task_Payload {
                lower_report(
                    l,
                    sym.decl.span,
                    "invalid-address-space",
                    "'@payload' variable '%s' must be in the task_payload address space",
                    g.name,
                )
                return
            }
        }
        if incoming_handle, has_incoming := incoming_payload_global.?; has_incoming {
            if stage != .Miss && stage != .Any_Hit && stage != .Closest_Hit {
                lower_report(
                    l,
                    sym.decl.span,
                    "invalid-attribute",
                    "'@incoming_payload' is only valid on miss, any-hit and " +
                    "closest-hit entry points",
                )
                return
            }
            g := l.module.globals[int(incoming_handle)]
            if g.address_space != .Incoming_Ray_Payload {
                lower_report(
                    l,
                    sym.decl.span,
                    "invalid-address-space",
                    "'@incoming_payload' variable '%s' must be in the " +
                    "incoming_ray_payload address space",
                    g.name,
                )
                return
            }
        }
    }

    // Commit the resolved signature to the module and the symbol.
    function_handle := ir_add_function(l.module, Ir_Function {
            name      = sym.name,
            arguments = ir_module_alloc_slice(l.module, params),
            result    = result_obj,
            span      = sym.decl.span,
        })
    sym.function_handle = function_handle
    sym.param_types = ir_module_alloc_slice(l.module, param_types)
    sym.param_bindings = ir_module_alloc_slice(l.module, param_bindings)
    sym.result_ty = result_ty
    sym.has_result = has_result
    sym.result_binding = result_binding
    sym.has_stage = has_stage
    sym.stage = stage
    sym.workgroup_size = workgroup_size
    sym.workgroup_size_exprs = workgroup_size_exprs
    sym.has_workgroup_size = has_workgroup_size
    sym.subgroup_size = subgroup_size
    sym.subgroup_size_expr = subgroup_size_expr
    sym.early_depth_test = early_depth_test
    sym.mesh_output_global = mesh_output_global
    sym.task_payload_global = task_payload_global
    sym.incoming_payload_global = incoming_payload_global
    sym.must_use = must_use
    sym.state = 2
}

// Function bodies

/*
Lowers the body of every resolved function symbol and registers entry points
for staged functions.
*/
lower_function_bodies :: proc(l: ^Lower_Context) {
    // Only fully resolved functions can be lowered.
    for sym in l.symbol_order {
        if sym.kind != .Ir_Function || sym.state != 2 {
            continue
        }
        lower_function_body(l, sym)
    }
}

/*
Lowers one function body into IR and records it on the module function.

Inputs:

- `sym`: Function symbol with a resolved signature.

Note:

- Parameters share the outermost scope with top-level body declarations.
*/
lower_function_body :: proc(l: ^Lower_Context, sym: ^Lower_Symbol) {
    dcl := sym.decl.kind.(Wgsl_Decl_Function)
    fn := Ir_Function {
        name      = sym.name,
        arguments = l.module.functions[int(sym.function_handle)].arguments,
        result    = l.module.functions[int(sym.function_handle)].result,
        span      = sym.decl.span,
    }

    // The per-function context is arena-allocated with the module.
    ctx: Lower_Function_Ctx
    ctx.scopes.allocator = l.module.allocator
    ctx.pending.allocator = l.module.allocator
    ctx.locals.allocator = l.module.allocator
    ctx.referenced_globals.allocator = l.module.allocator
    ctx.evaluated_exprs.allocator = l.module.allocator
    ctx.continuing_break_depths.allocator = l.module.allocator
    ctx.referenced_global_seen = make(map[Ir_Global_Handle]bool)
    l.fn = &ctx
    l.current_function = sym
    defer {
        l.fn = nil
        l.current_function = nil
    }

    // Parameters share the outer function scope.
    lower_push_scope(l)
    // Bind parameters.
    for param, i in dcl.params {
        if param.name.name == "_" {
            continue
        }
        arg_expr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Function_Argument{index = u32(i)},
            ty = sym.param_types[i],
            span = param.name.span,
        })
        value := Lower_Value {
            ty = Lower_VType{ty = sym.param_types[i]},
            expr = arg_expr,
            has_expr = true,
        }
        lower_bind_local(l, param.name.name, Lower_Local_Value {
                is_pointer = false,
                ty         = sym.param_types[i],
                value      = value,
            }, param.name.span)
    }

    // Function-level diagnostic attributes apply to the whole body.
    saved_derivative := l.derivative_mode
    saved_subgroup := l.subgroup_mode
    lower_apply_diagnostic_attrs(l, sym.decl.attrs)
    defer {
        l.derivative_mode = saved_derivative
        l.subgroup_mode = saved_subgroup
    }
    // Lower the body block without introducing an extra scope: parameters and
    // top-level declarations share the function scope.
    body := dcl.body.kind.(Wgsl_Stmt_Block)
    out: [dynamic]Ir_Stmt_Handle
    out.allocator = l.module.allocator
    for stmt in body.stmts {
        lower_stmt(l, stmt, &out)
    }
    lower_flush_pending(l, &out)
    lower_pop_scope(l)

    // Record the collected function metadata.
    fn.locals = ctx.locals[:]
    fn.body = out[:]
    fn.evaluated_exprs = ctx.evaluated_exprs[:]
    fn.referenced_globals = ctx.referenced_globals[:]
    fn.stage_requirements = ctx.stage_requirements
    l.module.functions[int(sym.function_handle)] = fn

    // Staged functions also produce an entry point.
    if sym.has_stage {
        ir_add_entry_point(l.module, Ir_Entry_Point {
            name                 = sym.name,
            stage                = sym.stage,
            function             = sym.function_handle,
            workgroup_size       = sym.workgroup_size,
            workgroup_size_exprs = sym.workgroup_size_exprs,
            subgroup_size        = sym.subgroup_size,
            subgroup_size_expr   = sym.subgroup_size_expr,
            early_depth_test     = sym.early_depth_test,
            mesh_output          = sym.mesh_output_global,
            task_payload         = sym.task_payload_global,
            incoming_payload     = sym.incoming_payload_global,
            span                 = sym.decl.span,
        })
    }
}

// Statements

/*
Lowers a single statement into `out`. Applies statement-level `@diagnostic`
attributes for the duration of the statement, then dispatches on the statement
kind.

Note:

- Nested blocks are flattened into the enclosing statement list because IR
  locals are unique handles.
*/
lower_stmt :: proc(l: ^Lower_Context, stmt: ^Wgsl_Statement, out: ^[dynamic]Ir_Stmt_Handle) {
    // Statement-level diagnostic attributes are scoped to this statement.
    saved_derivative := l.derivative_mode
    saved_subgroup := l.subgroup_mode
    lower_apply_diagnostic_attrs(l, stmt.attrs)
    defer {
        l.derivative_mode = saved_derivative
        l.subgroup_mode = saved_subgroup
    }
    // Dispatch on the statement kind.
    #partial switch kind in stmt.kind {
    // A nested block opens a scope and flattens into the same list.
    case Wgsl_Stmt_Block:
        // A nested block introduces a scope; its statements are flattened into
        // the enclosing list because IR locals are unique handles.
        lower_push_scope(l)
        blk := kind
        for inner in blk.stmts {
            lower_stmt(l, inner, out)
        }
        lower_pop_scope(l)
        lower_flush_pending(l, out)

    case Wgsl_Stmt_Local_Decl:
        lower_local_decl(l, kind, stmt.span, out)
        lower_flush_pending(l, out)

    case Wgsl_Stmt_Assign:
        lower_assign_stmt(l, kind, stmt.span, out)
        lower_flush_pending(l, out)

    case Wgsl_Stmt_Inc_Dec:
        lower_inc_dec_stmt(l, kind, stmt.span, out)
        lower_flush_pending(l, out)

    case Wgsl_Stmt_Phony:
        lower_phony_stmt(l, kind.expr, out)

    case Wgsl_Stmt_Expr:
        lower_expr_stmt(l, kind.expr, out)

    case Wgsl_Stmt_If:
        lower_if_stmt(l, kind, stmt.span, out)

    case Wgsl_Stmt_Switch:
        lower_switch_stmt(l, kind, stmt.span, out)

    case Wgsl_Stmt_Loop:
        lower_loop_stmt(l, kind, stmt.span, out)

    case Wgsl_Stmt_While:
        lower_while_stmt(l, kind, stmt.span, out)

    case Wgsl_Stmt_For:
        lower_for_stmt(l, kind, stmt.span, out)

    // `break` must target a loop or switch outside any continuing block.
    case Wgsl_Stmt_Break:
        if l.fn.loop_depth == 0 && l.fn.switch_depth == 0 {
            lower_report(
                l,
                stmt.span,
                "invalid-break",
                "'break' is only valid inside a loop or switch",
            )
            return
        }
        if len(l.fn.continuing_break_depths) > 0 {
            current := l.fn.continuing_break_depths[len(l.fn.continuing_break_depths) - 1]
            if l.fn.breakable_depth <= current {
                lower_report(
                    l,
                    stmt.span,
                    "invalid-break",
                    "'break' cannot be used inside a continuing block",
                )
                return
            }
        }
        handle := ir_add_statement(
            l.module,
            Ir_Statement{kind = Ir_Stmt_Break{}, span = stmt.span},
        )
        lower_flush_pending(l, out)
        append(out, handle)

    // `continue` must target a loop and not a continuing block.
    case Wgsl_Stmt_Continue:
        if l.fn.loop_depth == 0 {
            lower_report(l, stmt.span, "invalid-continue", "'continue' is only valid inside a loop")
            return
        }
        if l.fn.loop_depth <= l.fn.continuing_depth {
            lower_report(
                l,
                stmt.span,
                "invalid-continue",
                "'continue' cannot be used inside a continuing block",
            )
            return
        }
        handle := ir_add_statement(
            l.module,
            Ir_Statement{kind = Ir_Stmt_Continue{}, span = stmt.span},
        )
        lower_flush_pending(l, out)
        append(out, handle)

    case Wgsl_Stmt_Return:
        lower_return_stmt(l, kind, stmt.span, out)

    // `discard` is only valid in fragment shaders.
    case Wgsl_Stmt_Discard:
        lower_set_stage_requirements(l, fragment_only = true)
        handle := ir_add_statement(
            l.module,
            Ir_Statement{kind = Ir_Stmt_Discard{}, span = stmt.span},
        )
        lower_flush_pending(l, out)
        append(out, handle)

    // `const_assert` is evaluated at lowering time.
    case Wgsl_Stmt_Const_Assert:
        old_const := l.const_ctx
        old_overrides := l.allow_overrides
        l.const_ctx = true
        l.allow_overrides = false
        val, ok := lower_eval_expr(l, kind.expr)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if ok {
            if !val.is_const {
                lower_report(
                    l,
                    kind.expr.span,
                    "const-assert",
                    "const_assert expression is not constant",
                )
            } else {
                cv := lower_const_of_value(l, &val)
                scalar, is_scalar := cv.(Ir_Const_Scalar)
                b, is_bool := scalar.value.(bool)
                if !is_scalar || !is_bool {
                    lower_report(
                        l,
                        kind.expr.span,
                        "const-assert",
                        "const_assert expression must be boolean",
                    )
                } else if !b {
                    lower_report(l, kind.expr.span, "const-assert", "const assertion failed")
                }
            }
        }
    }
}

/*
Lowers a phony assignment (`_ = expr;`), evaluating `expr` for its side
effects only.

Note:

- Void, atomic and runtime-sized array values are rejected.
*/
@(private = "file")
lower_phony_stmt :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr, out: ^[dynamic]Ir_Stmt_Handle) {
    // The expression is evaluated for its side effects only.
    val, ok := lower_discarded_expr_value(l, expr)
    defer lower_flush_pending(l, out)
    if !ok {
        return
    }
    if lower_value_is_void(val) {
        lower_report(
            l,
            expr.span,
            "invalid-phony",
            "phony assignment requires a non-void expression",
        )
        return
    }
    // Atomics and runtime-sized arrays cannot be discarded into `_`.
    if lower_type_contains_atomic(l, val.ty.ty) {
        lower_report(l, expr.span, "invalid-phony", "phony assignment cannot use an atomic value")
        return
    }
    if lower_type_contains_runtime_array(l, val.ty.ty) {
        lower_report(
            l,
            expr.span,
            "invalid-phony",
            "phony assignment cannot use a runtime-sized array value",
        )
        return
    }
}

/*
Lowers an expression statement, which must be a function call. The result
value is discarded unless the callee is marked `@must_use`.

Note:

- Atomics and ray-query builtins may be used as statements even though they
  produce a value.
*/
@(private = "file")
lower_expr_stmt :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr, out: ^[dynamic]Ir_Stmt_Handle) {
    val, ok := lower_discarded_expr_value(l, expr)
    defer lower_flush_pending(l, out)
    if !ok {
        return
    }
    // Only call expressions are valid as expression statements.
    call, is_call := expr.kind.(Wgsl_Expr_Call)
    if !is_call {
        lower_report(
            l,
            expr.span,
            "invalid-statement",
            "expression statement must be a function call",
        )
        return
    }
    // Void calls are always fine to discard.
    if lower_value_is_void(val) {
        return
    }
    if sym, found := l.symbols[call.callee.name]; found && sym.kind == .Ir_Function {
        if !sym.must_use {
            return
        }
    } else {
        // Atomic read-modify-write builtins may be used as statements even
        // though they produce a value.
        switch call.callee.name {
        case "atomicLoad",
             "atomicAdd",
             "atomicSub",
             "atomicMax",
             "atomicMin",
             "atomicAnd",
             "atomicOr",
             "atomicXor",
             "atomicExchange",
             "atomicCompareExchangeWeak",
             "rayQueryProceed",
             "rayQueryGetCommittedIntersection",
             "rayQueryGetCandidateIntersection":
            return
        }
    }
    lower_report(l, expr.span, "must-use", "result of '%s' call must be used", call.callee.name)
}

/*
Evaluates an expression whose value is discarded.

Returns:

- The lowered value and whether evaluation succeeded.

Note:

- When the expression requires uniform control flow, an `Ir_Stmt_Eval` is
  queued so the evaluation is not lost.
*/
@(private = "file")
lower_discarded_expr_value :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr) -> (Lower_Value, bool) {
    // Track whether the discarded expression needs uniform control flow.
    old_required := false
    if l.fn != nil {
        old_required = l.fn.expr_uniformity_required
        l.fn.expr_uniformity_required = false
    }
    // Evaluate once and collect the resulting expression.
    val, ok := lower_eval_expr(l, expr)
    required := false
    if l.fn != nil {
        required = l.fn.expr_uniformity_required
        l.fn.expr_uniformity_required = old_required
    }
    // Record the evaluation so later passes keep it alive.
    if ok && val.has_expr && !lower_value_is_void(val) {
        if l.fn != nil {
            append(&l.fn.evaluated_exprs, val.expr)
        }
        if required {
            stmt := ir_add_statement(l.module, Ir_Statement {
                kind = Ir_Stmt_Eval{expr = val.expr},
                span = expr.span,
            })
            lower_push_pending(l, stmt)
        }
    }
    return val, ok
}

/*
Lowers `let`, `const` and `var` declarations. Validates the declared type,
applies contextual type hints, folds constants and emits the initialization
store for `var` declarations.

Note:

- `hit_object` variables declared in a loop are reset each iteration.
*/
lower_local_decl :: proc(
    l: ^Lower_Context,
    decl: Wgsl_Stmt_Local_Decl,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) {
    // `let`, `const` and `var` differ in constantness and storage.
    switch decl.decl_kind {
    // `let` infers a runtime value, optionally coerced to the declared type.
    case .Let:
        if decl.init == nil {
            lower_report(
                l,
                span,
                "missing-initializer",
                "'let' declaration requires an initializer",
            )
            return
        }
        hint: Ir_Type_Handle = INVALID_TYPE
        if decl.ty != nil {
            hint = lower_resolve_type_expr(l, decl.ty)
            if hint == INVALID_TYPE {
                return
            }
            if lower_type_contains_atomic(l, hint) {
                lower_report(l, span, "invalid-local", "'let' cannot bind an atomic type")
                return
            }
            if lower_type_contains_override_array(l, hint) {
                lower_report(l, span, "invalid-local", "'let' cannot bind an override-sized array")
                return
            }
            if lower_type_is_hit_object(l, hint) {
                lower_report(
                    l,
                    span,
                    "invalid-local",
                    "variables of type 'hit_object' must be declared with 'var'",
                )
                return
            }
            if lower_type_is_buffer(l, hint) {
                lower_report(l, span, "invalid-local", "'let' cannot bind a buffer type")
                return
            }
        }
        old_required := false
        if l.fn != nil {
            old_required = l.fn.expr_uniformity_required
            l.fn.expr_uniformity_required = false
        }
        val, ok := lower_eval_expr_hint(l, decl.init, hint)
        required := false
        if l.fn != nil {
            required = l.fn.expr_uniformity_required
            l.fn.expr_uniformity_required = old_required
        }
        if !ok {
            return
        }
        if lower_value_is_void(val) {
            lower_report(l, decl.init.span, "type-mismatch", "cannot bind a void expression")
            return
        }
        if hint != INVALID_TYPE {
            val, ok = lower_coerce_value(l, val, hint, decl.init.span)
            if !ok {
                return
            }
        } else {
            if val.ty.abstract != .None {
                val, ok = lower_materialize_default(l, val, decl.init.span)
                if !ok {
                    return
                }
            }
            if lower_type_is_buffer(l, val.ty.ty) {
                lower_report(l, span, "invalid-local", "'let' cannot bind a buffer type")
                return
            }
        }
        if lower_type_is_image(l, val.ty.ty) || lower_type_is_sampler(l, val.ty.ty) {
            lower_require_module_feature(l, .Texture_And_Sampler_Let, span)
        }
        if required {
            // Expressions that require uniform control flow (derivatives,
            // implicit-derivative sampling, workgroupUniformLoad) must be
            // evaluated where they are declared, not inlined into the control
            // flow of later uses. Materialize them in a local variable.
            local := ir_add_local(l.module, Ir_Local_Variable {
                name = decl.name.name,
                ty   = val.ty.ty,
                span = decl.name.span,
            })
            append(&l.fn.locals, local)
            ptr_ty := lower_type_pointer(l, val.ty.ty, .Ir_Function, .Read_Write)
            ptr := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Local_Variable{local = local},
                ty = ptr_ty,
                span = decl.name.span,
            })
            lower_bind_local(l, decl.name.name, Lower_Local_Value {
                    is_pointer = true,
                    ptr        = ptr,
                    ty         = ptr_ty,
                }, decl.name.span)
            val_expr, val_ok := lower_ensure_expr(l, &val, decl.init.span)
            if !val_ok {
                return
            }
            lower_flush_pending(l, out)
            store := ir_add_statement(l.module, Ir_Statement {
                kind = Ir_Stmt_Store{pointer = ptr, value = val_expr},
                span = span,
            })
            append(out, store)
        } else {
            // `let` bindings are runtime values even when initialized by a
            // constant expression; `Local_Value.is_const_expr` stays false.
            lower_bind_local(l, decl.name.name, Lower_Local_Value {
                    is_pointer = false,
                    ty         = val.ty.ty,
                    value      = val,
                }, decl.name.span)
            if l.fn != nil && val.has_expr {
                append(&l.fn.evaluated_exprs, val.expr)
            }
        }

    // `const` must be a const-expression and stays foldable.
    case .Const:
        if decl.init == nil {
            lower_report(
                l,
                span,
                "missing-initializer",
                "'const' declaration requires an initializer",
            )
            return
        }
        old_const := l.const_ctx
        old_overrides := l.allow_overrides
        l.const_ctx = true
        l.allow_overrides = false
        hint: Ir_Type_Handle = INVALID_TYPE
        if decl.ty != nil {
            hint = lower_resolve_type_expr(l, decl.ty)
            if hint == INVALID_TYPE {
                l.const_ctx = old_const
                l.allow_overrides = old_overrides
                return
            }
            if lower_type_contains_atomic(l, hint) {
                lower_report(l, span, "invalid-local", "'const' cannot have an atomic type")
                l.const_ctx = old_const
                l.allow_overrides = old_overrides
                return
            }
            if lower_type_contains_override_array(l, hint) {
                lower_report(
                    l,
                    span,
                    "invalid-local",
                    "'const' cannot have an override-sized array type",
                )
                l.const_ctx = old_const
                l.allow_overrides = old_overrides
                return
            }
        }
        val, ok := lower_eval_expr_hint(l, decl.init, hint)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if !ok {
            return
        }
        if !val.is_const || !val.const_expr {
            lower_report(
                l,
                decl.init.span,
                "not-constant",
                "initializer of local constant '%s' is not a constant expression",
                decl.name.name,
            )
            return
        }
        if hint != INVALID_TYPE {
            val, ok = lower_coerce_value(l, val, hint, decl.init.span)
            if !ok {
                return
            }
        }
        // Unannotated local constants keep abstract values until they are
        // used, matching module-scope constants.
        lower_bind_local(l, decl.name.name, Lower_Local_Value {
                is_pointer    = false,
                is_const_expr = true,
                ty            = val.ty.ty,
                value         = val,
            }, decl.name.span)

    // `var` allocates a function-scope local variable.
    case .Var:
        if len(decl.template_args) > 0 {
            if len(decl.template_args) != 1 {
                lower_report(
                    l,
                    span,
                    "invalid-address-space",
                    "local 'var' only accepts the function address space",
                )
                return
            }
            space_name, is_ident := lower_expr_ident_name(decl.template_args[0])
            if !is_ident || space_name != "function" {
                lower_report(
                    l,
                    span,
                    "invalid-address-space",
                    "local 'var' only accepts the function address space",
                )
                return
            }
        }

        var_ty: Ir_Type_Handle = INVALID_TYPE
        has_init := decl.init != nil
        if decl.ty != nil {
            var_ty = lower_resolve_type_expr(l, decl.ty)
            if var_ty == INVALID_TYPE {
                return
            }
            if lower_type_is_binding_array(l, var_ty) {
                lower_report(
                    l,
                    span,
                    "invalid-local",
                    "binding arrays are only allowed as module-scope resource variables",
                )
                return
            }
            if lower_type_is_buffer(l, var_ty) {
                lower_report(l, span, "invalid-local", "local variables cannot have a buffer type")
                return
            }
            if lower_type_is_pointer(l, var_ty) {
                lower_report(l, span, "invalid-local", "local variables cannot have a pointer type")
                return
            }
            if lower_type_contains_runtime_array(l, var_ty) {
                lower_report(
                    l,
                    span,
                    "invalid-type",
                    "local variables cannot have a runtime-sized array type",
                )
                return
            }
            if lower_type_is_ray_query(l, var_ty) && decl.init != nil {
                lower_report(
                    l,
                    span,
                    "invalid-local",
                    "variables of type 'ray_query' cannot have an initializer",
                )
                return
            }
            if lower_type_is_hit_object(l, var_ty) && decl.init != nil {
                lower_report(
                    l,
                    span,
                    "invalid-local",
                    "variables of type 'hit_object' cannot have an initializer",
                )
                return
            }
            if lower_type_contains_atomic(l, var_ty) {
                lower_report(
                    l,
                    span,
                    "invalid-type",
                    "atomic types are not allowed in function variables",
                )
                return
            }
            if lower_type_contains_override_array(l, var_ty) {
                lower_report(
                    l,
                    span,
                    "invalid-type",
                    "function variables cannot have override-sized arrays",
                )
                return
            }
        }
        init_val: Lower_Value
        // Evaluate the initializer with the declared type as a hint.
        if has_init {
            iv, ok := lower_eval_expr_hint(l, decl.init, var_ty)
            if !ok {
                return
            }
            if lower_value_is_void(iv) {
                lower_report(
                    l,
                    decl.init.span,
                    "type-mismatch",
                    "cannot initialize variable with void expression",
                )
                return
            }
            init_val = iv
        }
        if var_ty != INVALID_TYPE {
            // Store the initializer when present.
            if has_init {
                coerced, ok := lower_coerce_value(l, init_val, var_ty, decl.init.span)
                if !ok {
                    return
                }
                init_val = coerced
            }
        } else {
            if !has_init {
                lower_report(l, span, "missing-type", "variable requires a type or an initializer")
                return
            }
            if init_val.ty.abstract != .None {
                coerced, ok := lower_materialize_default(l, init_val, decl.init.span)
                if !ok {
                    return
                }
                init_val = coerced
            }
            var_ty = init_val.ty.ty
        }
        if lower_type_is_image(l, var_ty) ||
           lower_type_is_sampler(l, var_ty) ||
           lower_type_is_acceleration_structure(l, var_ty) {
            lower_report(l, span, "invalid-local", "local variables cannot have handle types")
            return
        }
        if lower_type_is_pointer(l, var_ty) {
            lower_report(l, span, "invalid-local", "local variables cannot have a pointer type")
            return
        }
        if lower_type_contains_runtime_array(l, var_ty) {
            lower_report(
                l,
                span,
                "invalid-type",
                "local variables cannot have a runtime-sized array type",
            )
            return
        }

        local := ir_add_local(l.module, Ir_Local_Variable {
                name = decl.name.name,
                ty   = var_ty,
                span = decl.name.span,
            })
        append(&l.fn.locals, local)
        ptr_ty := lower_type_pointer(l, var_ty, .Ir_Function, .Read_Write)
        ptr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Local_Variable{local = local},
            ty = ptr_ty,
            span = decl.name.span,
        })
        lower_bind_local(l, decl.name.name, Lower_Local_Value {
                is_pointer = true,
                ptr        = ptr,
                ty         = ptr_ty,
            }, decl.name.span)

        if has_init {
            val_expr, ok := lower_ensure_expr(l, &init_val, decl.init.span)
            if !ok {
                return
            }
            lower_flush_pending(l, out)
            store := ir_add_statement(l.module, Ir_Statement {
                kind = Ir_Stmt_Store{pointer = ptr, value = val_expr},
                span = span,
            })
            append(out, store)
        }
        if lower_type_is_hit_object(l, var_ty) && l.fn.loop_depth > 0 {
            lower_flush_pending(l, out)
            reset_stmt := ir_add_statement(l.module, Ir_Statement {
                kind = Ir_Stmt_Hit_Object {
                    hit_object = ptr,
                    kind       = .Record_Empty,
                },
                span = span,
            })
            append(out, reset_stmt)
        }
    // Uninitialized local variables are zero-initialized by semantics; the
    // IR keeps that implicit so round-tripping through source does not
    // duplicate zero stores.
    }
}

/*
Reports an error when a store would pass through a read-only pointer.

Returns:

- `true` when the store is allowed.
*/
@(private = "file")
lower_store_check_writable :: proc(
    l: ^Lower_Context,
    ptr: Lower_Pointer_Result,
    span: Diag_Span,
) -> bool {
    // Read-only pointers reject stores.
    info, _ := lower_type_pointer_info(l, ptr.ptr_ty)
    if info.access == .Read {
        lower_report(l, span, "read-only", "cannot write through a read-only pointer")
        return false
    }
    return true
}

/*
Resolved multi-component swizzle view over a vector pointer. `mapping` maps
each view component to a component of the source vector.
*/
Lower_Swizzle_Source :: struct {
    // vector pointer the view aliases
    ptr:                   Lower_Pointer_Result,
    // view component -> source component
    mapping:               [4]u8,
    // number of view components
    count:                 int,
    // expression was a swizzle chain (invalid when !ok)
    handled:               bool,
    // chain resolved without error
    ok:                    bool,
    // requires the swizzle-assignment feature
    needs_feature:         bool,
    // requires pointer composite access
    needs_pointer_feature: bool,
}

/*
Assignment target resolved from a swizzle or indexed swizzle view.
`is_dynamic` selects a runtime index into `view_count` components through
`index_expr`; otherwise `mapping[0..count]` is static.
*/
Lower_Swizzle_Target :: struct {
    // vector pointer being assigned
    ptr:                   Lower_Pointer_Result,
    // target component -> source component
    mapping:               [4]u8,
    // components written when static
    count:                 int,
    // swizzle view size used by a dynamic index
    view_count:            int,
    // view index is a runtime value
    is_dynamic:            bool,
    // runtime view index when `is_dynamic`
    index_expr:            Ir_Expr_Handle,
    // requires the swizzle-assignment feature
    needs_feature:         bool,
    // requires pointer composite access
    needs_pointer_feature: bool,
}

/*
Maps a compound assignment operator to the binary operator it applies.

Returns:

- The mapped operator and whether it is allowed on a swizzle target.
*/
lower_swizzle_binary_op :: proc(op: Wgsl_Binary_Op) -> (Wgsl_Binary_Op, bool) {
    // Only arithmetic, bitwise and shift operators combine swizzles.
    #partial switch op {
    case .Add, .Sub, .Mul, .Div, .Rem, .And, .Or, .Xor, .Shift_Left, .Shift_Right:
        return op, true
    }
    return {}, false
}

/*
Converts a constant value to `u32` when it fits and is non-negative.

Returns:

- The converted value and whether conversion succeeded.
*/
lower_swizzle_const_u32 :: proc(v: Lower_Value) -> (u32, bool) {
    // Only constant scalar values can index a swizzle view.
    if !v.is_const {
        return 0, false
    }
    scalar, is_scalar := v.const_val.(Ir_Const_Scalar)
    if !is_scalar {
        return 0, false
    }
    // Accept the integer scalar kinds that fit a component index.
    #partial switch x in scalar.value {
    case i64:
        if x < 0 || x > i64(max(u32)) {
            return 0, false
        }
        return u32(x), true
    case i32:
        if x < 0 {
            return 0, false
        }
        return u32(x), true
    case u32:
        return x, true
    case u64:
        if x > u64(max(u32)) {
            return 0, false
        }
        return u32(x), true
    }
    return 0, false
}

/*
Resolves a member chain rooted at a vector pointer into a swizzle view.

Returns:

- The resolved view; `handled` is false when the expression is not a swizzle
  chain, and `ok` is false after a reported error.
*/
@(private = "file")
lower_resolve_swizzle_chain :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr) -> Lower_Swizzle_Source {
    if expr == nil {
        return {}
    }
    // A swizzle chain is made of member accesses only.
    member, is_member := expr.kind.(Wgsl_Expr_Member)
    if !is_member {
        return {}
    }
    // Nested swizzle chain on the same vector reference.
    sub := lower_resolve_swizzle_chain(l, member.base)
    if sub.handled {
        if !sub.ok {
            return sub
        }
        if sub.count <= 1 {
            lower_report(
                l,
                member.field.span,
                "invalid-swizzle",
                "cannot apply a swizzle to a scalar value",
            )
            return Lower_Swizzle_Source{handled = true}
        }
        components, size, valid := lower_parse_swizzle(member.field.name, u8(sub.count))
        if !valid {
            lower_report(
                l,
                member.field.span,
                "invalid-swizzle",
                "invalid swizzle '%s' for a %d-component swizzle view",
                member.field.name,
                sub.count,
            )
            return Lower_Swizzle_Source{handled = true}
        }
        result: Lower_Swizzle_Source
        result.ptr = sub.ptr
        result.count = int(size)
        for i in 0 ..< int(size) {
            result.mapping[i] = sub.mapping[components[i]]
        }
        result.handled = true
        result.ok = true
        result.needs_feature = true
        result.needs_pointer_feature = sub.needs_pointer_feature
        return result
    }
    // Otherwise the base must be a vector pointer.
    base_ptr, pok := lower_try_eval_pointer(l, member.base)
    if !pok {
        return {}
    }
    if int(base_ptr.pointee_ty) >= len(l.module.types) {
        return {}
    }
    vec, is_vec := ir_type_get(l.module, base_ptr.pointee_ty).inner.(Ir_Vector_Type)
    if !is_vec {
        return {}
    }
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
        return Lower_Swizzle_Source{handled = true}
    }
    result: Lower_Swizzle_Source
    result.ptr = base_ptr
    result.count = int(size)
    for i in 0 ..< int(size) {
        result.mapping[i] = components[i]
    }
    result.handled = true
    result.ok = true
    result.needs_feature = size > 1
    result.needs_pointer_feature = lower_expr_is_pointer_value_without_deref(l, member.base)
    return result
}

/*
Classifies an assignment target as a swizzle or indexed-swizzle view.

Returns:

- The target, whether the expression was handled as a swizzle, and whether it
  is valid.

Note:

- Plain single-component swizzles stay on the core assignment path.
*/
@(private = "file")
lower_resolve_swizzle_target :: proc(
    l: ^Lower_Context,
    expr: ^Wgsl_Expr,
) -> (
    target: Lower_Swizzle_Target,
    handled: bool,
    ok: bool,
) {
    // Only member and indexed-member targets can be swizzles.
    if expr == nil {
        return {}, false, true
    }
    #partial switch kind in expr.kind {
    // Member targets resolve through the swizzle chain.
    case Wgsl_Expr_Member:
        src := lower_resolve_swizzle_chain(l, expr)
        if !src.handled {
            return {}, false, true
        }
        if !src.ok {
            return {}, true, false
        }
        // A plain single-component swizzle stays on the core path.
        if src.count == 1 && !src.needs_feature && !src.needs_pointer_feature {
            return {}, false, true
        }
        if src.count > 1 {
            for i in 0 ..< src.count {
                for j in i + 1 ..< src.count {
                    if src.mapping[i] == src.mapping[j] {
                        lower_report(
                            l,
                            expr.span,
                            "invalid-swizzle",
                            "swizzle assignment has duplicate components",
                        )
                        return {}, true, false
                    }
                }
            }
        }
        target.ptr = src.ptr
        target.mapping = src.mapping
        target.count = src.count
        target.needs_feature = src.needs_feature
        target.needs_pointer_feature = src.needs_pointer_feature
        return target, true, true

    // Indexing a swizzle view selects one component.
    case Wgsl_Expr_Index:
        if _, is_member := kind.base.kind.(Wgsl_Expr_Member); !is_member {
            return {}, false, true
        }
        src := lower_resolve_swizzle_chain(l, kind.base)
        if !src.handled {
            return {}, false, true
        }
        if !src.ok {
            return {}, true, false
        }
        if src.count <= 1 {
            lower_report(l, expr.span, "invalid-index", "cannot index a scalar swizzle view")
            return {}, true, false
        }
        idx_val, idx_ok := lower_eval_expr(l, kind.index)
        if !idx_ok {
            return {}, true, false
        }
        idx_mat, idx_conv := lower_materialize_index(l, idx_val, kind.index.span)
        if !idx_conv {
            return {}, true, false
        }
        if idx_mat.is_const && lower_expr_is_const_expr(l, kind.index) {
            // A constant index must convert to a u32 and fall inside the view;
            // negatives and oversized values are out-of-bounds, not dynamic.
            idx_const, has_const := lower_swizzle_const_u32(idx_mat)
            if !has_const || int(idx_const) >= src.count {
                lower_report(
                    l,
                    kind.index.span,
                    "index-out-of-bounds",
                    "swizzle view index is out of bounds",
                )
                return {}, true, false
            }
            target.ptr = src.ptr
            target.mapping[0] = src.mapping[idx_const]
            target.count = 1
            target.needs_feature = true
            target.needs_pointer_feature = src.needs_pointer_feature
            return target, true, true
        }
        idx_handle, idx_expr_ok := lower_ensure_expr(l, &idx_mat, kind.index.span)
        if !idx_expr_ok {
            return {}, true, false
        }
        target.ptr = src.ptr
        target.mapping = src.mapping
        target.count = 1
        target.view_count = src.count
        target.is_dynamic = true
        target.index_expr = idx_handle
        target.needs_feature = true
        target.needs_pointer_feature = src.needs_pointer_feature
        return target, true, true
    }
    return {}, false, true
}

/*
Builds the runtime index expression for a dynamic swizzle view index.

Returns:

- An expression indexing the constant mapping vector.
*/
@(private = "file")
lower_swizzle_mapped_index_expr :: proc(
    l: ^Lower_Context,
    target: Lower_Swizzle_Target,
    span: Diag_Span,
) -> Ir_Expr_Handle {
    // Materialize the mapping as a vector and index it at runtime.
    u32_ty := lower_type_scalar(l, .U32)
    count := target.is_dynamic ? target.view_count : target.count
    comps := make([]Ir_Expr_Handle, count)
    for i in 0 ..< count {
        comps[i] = ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Literal{value = Ir_Scalar_Value(u32(target.mapping[i]))},
                ty = u32_ty,
                span = span,
            })
    }
    // Compose the mapping vector from u32 literal components.
    map_vec_ty := lower_type_vector(l, u8(count), .U32)
    map_vec := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Compose{components = comps},
            ty = map_vec_ty,
            span = span,
        })
    return ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Access_Index_Value{base = map_vec, index = target.index_expr},
        ty = u32_ty,
        span = span,
    })
}

/*
Lowers an assignment whose target is a swizzle view. Static multi-component
swizzles are materialized into a temporary local and stored component by
component; dynamic and single-component targets store a direct element write.

Returns:

- `true` when the assignment was lowered.
*/
@(private = "file")
lower_apply_swizzle_assignment :: proc(
    l: ^Lower_Context,
    target: Lower_Swizzle_Target,
    stmt: Wgsl_Stmt_Assign,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) -> bool {
    // The underlying vector must be writable.
    if !lower_store_check_writable(l, target.ptr, stmt.target.span) {
        return false
    }
    vec, is_vec := ir_type_get(l.module, target.ptr.pointee_ty).inner.(Ir_Vector_Type)
    if !is_vec {
        lower_report(
            l,
            stmt.target.span,
            "invalid-swizzle",
            "swizzle assignment requires a vector reference",
        )
        return false
    }
    scalar_ty := lower_type_scalar(l, vec.scalar)
    result_ty: Ir_Type_Handle
    if target.count == 1 {
        result_ty = scalar_ty
    } else {
        result_ty = lower_type_vector(l, u8(target.count), vec.scalar)
    }

    // The right-hand side is lowered at the swizzle result type.
    rhs, rhs_ok := lower_eval_expr_hint(l, stmt.value, result_ty)
    if !rhs_ok {
        return false
    }
    if lower_value_is_void(rhs) {
        lower_report(l, stmt.value.span, "type-mismatch", "cannot assign a void expression")
        return false
    }
    // Compound assignments read the current value first.
    if op, has_op := stmt.op.?; has_op {
        bop, bop_ok := lower_swizzle_binary_op(op)
        if !bop_ok {
            lower_report(
                l,
                stmt.target.span,
                "invalid-operator",
                "invalid compound assignment operator",
            )
            return false
        }
        lhs_val: Lower_Value
        if target.is_dynamic {
            base_val, lok := lower_load_from_pointer(l, target.ptr, stmt.target.span)
            if !lok {
                return false
            }
            base_expr, beok := lower_ensure_expr(l, &base_val, stmt.target.span)
            if !beok {
                return false
            }
            mapped := lower_swizzle_mapped_index_expr(l, target, span)
            old_expr := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Access_Index_Value{base = base_expr, index = mapped},
                ty = scalar_ty,
                span = span,
            })
            lhs_val = lower_value_runtime(scalar_ty, old_expr)
        } else if target.count == 1 {
            idx := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Literal{value = Ir_Scalar_Value(u32(target.mapping[0]))},
                ty = lower_type_scalar(l, .U32),
                span = span,
            })
            comp_ty := lower_inherit_pointer_type(l, target.ptr.ptr_ty, scalar_ty)
            comp_ptr := ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Access_Index{base = target.ptr.expr, index = idx},
                ty = comp_ty,
                span = span,
            })
            old_val, lok := lower_load_from_pointer(
                l,
                Lower_Pointer_Result{expr = comp_ptr, ptr_ty = comp_ty, pointee_ty = scalar_ty},
                span,
            )
            if !lok {
                return false
            }
            lhs_val = old_val
        } else {
            base_val, lok := lower_load_from_pointer(l, target.ptr, stmt.target.span)
            if !lok {
                return false
            }
            base_expr, beok := lower_ensure_expr(l, &base_val, stmt.target.span)
            if !beok {
                return false
            }
            swz := ir_add_expression(l.module, Ir_Expression {
                    kind = Ir_Expr_Swizzle {
                        base       = base_expr,
                        components = target.mapping,
                        size       = u8(target.count),
                    },
                    ty = result_ty,
                    span = span,
                })
            lhs_val = lower_value_runtime(result_ty, swz)
        }
        combined, cok := lower_binary_values(l, bop, lhs_val, rhs, stmt.value.span)
        if !cok {
            return false
        }
        rhs = combined
    }
    // Coerce before the component stores.
    coerced, cok := lower_coerce_value(l, rhs, result_ty, stmt.value.span)
    if !cok {
        return false
    }
    // Single-element target: a direct indexed store.
    if target.is_dynamic || target.count == 1 {
        idx: Ir_Expr_Handle
        if target.is_dynamic {
            idx = lower_swizzle_mapped_index_expr(l, target, span)
        } else {
            idx = ir_add_expression(l.module, Ir_Expression {
                kind = Ir_Expr_Literal{value = Ir_Scalar_Value(u32(target.mapping[0]))},
                ty = lower_type_scalar(l, .U32),
                span = span,
            })
        }
        dest_ty := lower_inherit_pointer_type(l, target.ptr.ptr_ty, scalar_ty)
        dest := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Access_Index{base = target.ptr.expr, index = idx},
            ty = dest_ty,
            span = span,
        })
        val_expr, eok := lower_ensure_expr(l, &coerced, stmt.value.span)
        if !eok {
            return false
        }
        lower_flush_pending(l, out)
        append(out, ir_add_statement(l.module, Ir_Statement {
                kind = Ir_Stmt_Store{pointer = dest, value = val_expr},
                span = span,
            }))
        return true
    }
    // Multi-component static swizzle: materialize RHS once, then store each
    // component into the underlying vector.
    tmp_local := ir_add_local(l.module, Ir_Local_Variable {
        name = "__swizzle_tmp",
        ty   = result_ty,
        span = span,
    })
    append(&l.fn.locals, tmp_local)
    tmp_ptr_ty := lower_type_pointer(l, result_ty, .Ir_Function, .Read_Write)
    tmp_ptr := ir_add_expression(l.module, Ir_Expression {
        kind = Ir_Expr_Local_Variable{local = tmp_local},
        ty = tmp_ptr_ty,
        span = span,
    })
    val_expr, eok := lower_ensure_expr(l, &coerced, stmt.value.span)
    if !eok {
        return false
    }
    lower_flush_pending(l, out)
    append(out, ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Store{pointer = tmp_ptr, value = val_expr},
            span = span,
        }))
    u32_ty := lower_type_scalar(l, .U32)
    for i in 0 ..< target.count {
        tmp_idx := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Literal{value = Ir_Scalar_Value(u32(i))},
            ty = u32_ty,
            span = span,
        })
        tmp_comp_ty := lower_type_pointer(l, scalar_ty, .Ir_Function, .Read_Write)
        tmp_comp_ptr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Access_Index{base = tmp_ptr, index = tmp_idx},
            ty = tmp_comp_ty,
            span = span,
        })
        comp_val := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Load{pointer = tmp_comp_ptr},
            ty = scalar_ty,
            span = span,
        })
        map_idx := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Literal{value = Ir_Scalar_Value(u32(target.mapping[i]))},
            ty = u32_ty,
            span = span,
        })
        dest_ty := lower_inherit_pointer_type(l, target.ptr.ptr_ty, scalar_ty)
        dest_ptr := ir_add_expression(l.module, Ir_Expression {
            kind = Ir_Expr_Access_Index{base = target.ptr.expr, index = map_idx},
            ty = dest_ty,
            span = span,
        })
        append(out, ir_add_statement(l.module, Ir_Statement {
                kind = Ir_Stmt_Store {
                    pointer    = dest_ptr,
                    value      = comp_val,
                    full_write = target.count == int(vec.size),
                },
                span = span,
            }))
    }
    return true
}

/*
Lowers an assignment, including compound assignments. Swizzle targets take the
dedicated path; otherwise the target is evaluated as a pointer, the right-hand
side is lowered with a type hint, and the compound operator is applied through
the binary lowering path.
*/
lower_assign_stmt :: proc(
    l: ^Lower_Context,
    stmt: Wgsl_Stmt_Assign,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) {
    // Swizzle targets need component-wise handling.
    swizzle_target, swizzle_handled, swizzle_ok := lower_resolve_swizzle_target(l, stmt.target)
    if swizzle_handled {
        if !swizzle_ok {
            return
        }
        if swizzle_target.needs_feature {
            lower_require_module_feature(l, .Swizzle_Assignment, stmt.target.span)
        }
        if swizzle_target.needs_pointer_feature {
            lower_require_module_feature(l, .Pointer_Composite_Access, stmt.target.span)
        }
        _ = lower_apply_swizzle_assignment(l, swizzle_target, stmt, span, out)
        return
    }
    // Plain target: evaluate it as a pointer.
    target, target_ok := lower_eval_pointer_required(l, stmt.target)
    if !target_ok {
        return
    }
    if !lower_store_check_writable(l, target, stmt.target.span) {
        return
    }
    // The right-hand side is lowered at the pointee type.
    rhs, rhs_ok := lower_eval_expr_hint(l, stmt.value, target.pointee_ty)
    if !rhs_ok {
        return
    }
    if lower_value_is_void(rhs) {
        lower_report(l, stmt.value.span, "type-mismatch", "cannot assign a void expression")
        return
    }
    value := rhs
    // Compound assignment reads the target before applying the operator.
    if op, has_op := stmt.op.?; has_op {
        lhs_val, load_ok := lower_load_from_pointer(l, target, stmt.target.span)
        if !load_ok {
            return
        }
        bop: Wgsl_Binary_Op
        #partial switch op {
        case .Add:
            bop = .Add
        case .Sub:
            bop = .Sub
        case .Mul:
            bop = .Mul
        case .Div:
            bop = .Div
        case .Rem:
            bop = .Rem
        case .And:
            bop = .And
        case .Or:
            bop = .Or
        case .Xor:
            bop = .Xor
        case .Shift_Left:
            bop = .Shift_Left
        case .Shift_Right:
            bop = .Shift_Right
        }
        combined, combined_ok := lower_binary_values(l, bop, lhs_val, rhs, stmt.value.span)
        if !combined_ok {
            return
        }
        value = combined
    }
    coerced, coerce_ok := lower_coerce_value(l, value, target.pointee_ty, stmt.value.span)
    if !coerce_ok {
        return
    }
    val_expr, expr_ok := lower_ensure_expr(l, &coerced, stmt.value.span)
    if !expr_ok {
        return
    }
    lower_flush_pending(l, out)
    // Emit deferred statements, then store the result.
    store := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Store{pointer = target.expr, value = val_expr},
        span = span,
    })
    append(out, store)
}

/*
Lowers `++` and `--` on an i32 or u32 scalar target.

Note:

- The update is an ordinary add/subtract with an abstract-int one.
*/
lower_inc_dec_stmt :: proc(
    l: ^Lower_Context,
    stmt: Wgsl_Stmt_Inc_Dec,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) {
    // The target must be a writable integer scalar pointer.
    target, target_ok := lower_eval_pointer_required(l, stmt.target)
    if !target_ok {
        return
    }
    if !lower_store_check_writable(l, target, stmt.target.span) {
        return
    }
    target_shape, shape_ok := lower_get_shape_info(l, target.pointee_ty)
    if !shape_ok ||
       target_shape.kind != .Scalar ||
       (target_shape.scalar_kind != .I32 && target_shape.scalar_kind != .U32) {
        lower_report(
            l,
            stmt.target.span,
            "invalid-operand",
            "increment and decrement require an i32 or u32 target",
        )
        return
    }
    current, load_ok := lower_load_from_pointer(l, target, stmt.target.span)
    if !load_ok {
        return
    }
    // `++`/`--` add or subtract the abstract-int value one.
    one := Lower_Value {
        ty = Lower_VType{ty = lower_type_scalar(l, .I32), abstract = .Int},
        is_const = true,
        const_val = Ir_Const_Scalar{i64(1)},
    }
    op: Wgsl_Binary_Op = stmt.increment ? .Add : .Sub
    // Reuse the shared binary lowering path.
    updated, op_ok := lower_binary_values(l, op, current, one, span)
    if !op_ok {
        return
    }
    coerced, coerce_ok := lower_coerce_value(l, updated, target.pointee_ty, span)
    if !coerce_ok {
        return
    }
    val_expr, expr_ok := lower_ensure_expr(l, &coerced, span)
    if !expr_ok {
        return
    }
    lower_flush_pending(l, out)
    // Write the updated value back through the pointer.
    store := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Store{pointer = target.expr, value = val_expr},
        span = span,
    })
    append(out, store)
}

/*
Lowers a condition expression to a boolean scalar.

Returns:

- The condition expression handle and whether it is valid.
*/
@(private = "file")
lower_bool_condition :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr) -> (Ir_Expr_Handle, bool) {
    // A condition must lower to a boolean scalar.
    val, ok := lower_eval_expr(l, expr)
    if !ok {
        return INVALID_EXPR, false
    }
    // Reject non-boolean conditions.
    coerced, cok := lower_coerce_value(l, val, lower_type_scalar(l, .Bool), expr.span)
    if !cok {
        lower_report(l, expr.span, "type-mismatch", "condition must be a boolean scalar")
        return INVALID_EXPR, false
    }
    return lower_ensure_expr(l, &coerced, expr.span)
}

/*
Lowers a block or single statement into `out` in a fresh scope, applying
block-level `@diagnostic` attributes.
*/
@(private = "file")
lower_block_into :: proc(l: ^Lower_Context, block: ^Wgsl_Statement, out: ^[dynamic]Ir_Stmt_Handle) {
    // Block attributes are scoped to the block.
    saved_derivative := l.derivative_mode
    saved_subgroup := l.subgroup_mode
    if block != nil {
        lower_apply_diagnostic_attrs(l, block.attrs)
    }
    defer {
        l.derivative_mode = saved_derivative
        l.subgroup_mode = saved_subgroup
    }
    // Blocks get their own scope; attribute state is restored on exit.
    lower_push_scope(l)
    if block != nil {
        // Blocks are lowered inline; other statements go through `lower_stmt`.
        #partial switch kind in block.kind {
        case Wgsl_Stmt_Block:
            for stmt in kind.stmts {
                lower_stmt(l, stmt, out)
            }
        case:
            lower_stmt(l, block, out)
        }
    }
    lower_flush_pending(l, out)
    lower_pop_scope(l)
}

/*
Lowers an `if`/`else if`/`else` statement into a single `Ir_Stmt_If`.

Note:

- `else if` chains lower recursively into the reject list.
*/
lower_if_stmt :: proc(
    l: ^Lower_Context,
    stmt: Wgsl_Stmt_If,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) {
    condition, cond_ok := lower_bool_condition(l, stmt.condition)
    if !cond_ok {
        return
    }
    lower_flush_pending(l, out)

    // Each branch is lowered into its own statement list.
    accept: [dynamic]Ir_Stmt_Handle
    accept.allocator = l.module.allocator
    lower_block_into(l, stmt.accept, &accept)

    reject: [dynamic]Ir_Stmt_Handle
    reject.allocator = l.module.allocator
    if stmt.reject != nil {
        #partial switch rejected in stmt.reject.kind {
        case Wgsl_Stmt_If:
            // else-if chain: lower the nested if statement (which creates its
            // own scope for its blocks).
            lower_if_stmt(l, rejected, stmt.reject.span, &reject)
        case:
            lower_block_into(l, stmt.reject, &reject)
        }
    }

    // Emit a single `if` statement with both branches.
    handle := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_If {
            condition = condition,
            accept    = accept[:],
            reject    = reject[:],
        },
        span = span,
    })
    append(out, handle)
}

/*
Lowers a `switch` statement. Evaluates the selector and every case selector
first so a common concrete integer type can be chosen, then lowers each case
body in its own scope.

Note:

- Exactly one `default` clause is required.
*/
lower_switch_stmt :: proc(
    l: ^Lower_Context,
    stmt: Wgsl_Stmt_Switch,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) {
    // A switch must have exactly one default clause.
    default_count := 0
    for case_ast in stmt.cases {
        if case_ast.is_default || case_ast.includes_default {
            default_count += 1
        }
    }
    if default_count != 1 {
        lower_report(
            l,
            span,
            "invalid-switch",
            "switch statement must have exactly one default clause",
        )
        return
    }

    // Selector and case selectors are evaluated first so their common concrete
    // integer type can be determined (e.g. `switch (0) { case 0u: ... }`).
    Selector_Value :: struct {
        // lowered selector value
        value: Lower_Value,
        // evaluation succeeded
        ok:    bool,
    }
    evaluated: [dynamic]Selector_Value
    evaluated.allocator = l.module.allocator
    offsets := make([]int, len(stmt.cases) + 1)

    // Evaluate the selector, then every case selector as a constant.
    selector, sel_ok := lower_eval_expr(l, stmt.selector)
    if !sel_ok {
        return
    }
    for case_ast, case_index in stmt.cases {
        offsets[case_index] = len(evaluated)
        for sel_ast in case_ast.selectors {
            old_const := l.const_ctx
            old_overrides := l.allow_overrides
            l.const_ctx = true
            l.allow_overrides = false
            sel_val, ok := lower_eval_expr(l, sel_ast)
            l.const_ctx = old_const
            l.allow_overrides = old_overrides
            append(&evaluated, Selector_Value{value = sel_val, ok = ok})
        }
    }
    offsets[len(stmt.cases)] = len(evaluated)

    // Pick the common concrete type from the selector or case selectors.
    common_ty: Ir_Type_Handle = INVALID_TYPE
    if selector.ty.abstract == .None {
        common_ty = selector.ty.ty
    }
    if common_ty == INVALID_TYPE {
        for ev in evaluated {
            if ev.ok && ev.value.ty.abstract == .None {
                common_ty = ev.value.ty.ty
                break
            }
        }
    }
    if common_ty == INVALID_TYPE {
        common_ty = lower_type_scalar(l, .I32)
    }
    // Only concrete i32/u32 scalars are legal switch selectors; vectors,
    // matrices and 64-bit integers are rejected here.
    common_kind, common_ok := lower_type_scalar_kind(l, common_ty)
    if !common_ok ||
       !lower_type_is_scalar(l, common_ty) ||
       (common_kind != .I32 && common_kind != .U32) {
        lower_report(
            l,
            stmt.selector.span,
            "type-mismatch",
            "switch selector must be an i32 or u32 scalar",
        )
        return
    }

    if selector.ty.abstract != .None {
        converted, ok := lower_coerce_value(l, selector, common_ty, stmt.selector.span)
        if !ok {
            return
        }
        selector = converted
    } else if selector.ty.ty != common_ty {
        lower_report(
            l,
            stmt.selector.span,
            "type-mismatch",
            "type mismatch: expected %s, found %s",
            ir_type_name(l.module, common_ty),
            ir_type_name(l.module, selector.ty.ty),
        )
        return
    }
    selector_expr, sel_expr_ok := lower_ensure_expr(l, &selector, stmt.selector.span)
    if !sel_expr_ok {
        return
    }
    lower_flush_pending(l, out)

    // Lower each case body in its own scope.
    cases: [dynamic]Ir_Switch_Case
    cases.allocator = l.module.allocator

    for case_ast, case_index in stmt.cases {
        selectors_dyn: [dynamic]Ir_Switch_Selector
        selectors_dyn.allocator = l.module.allocator

        for sel_ast, sel_index in case_ast.selectors {
            idx := offsets[case_index] + sel_index
            ev := evaluated[idx]
            if !ev.ok {
                continue
            }
            sel_val := ev.value
            if !sel_val.is_const {
                lower_report(
                    l,
                    sel_ast.span,
                    "not-constant",
                    "switch case selector must be a constant expression",
                )
                continue
            }
            sel_conv_val, conv_ok := lower_coerce_value(l, sel_val, common_ty, sel_ast.span)
            if !conv_ok {
                continue
            }
            sel_expr, expr_ok := lower_ensure_expr(l, &sel_conv_val, sel_ast.span)
            if !expr_ok {
                continue
            }
            append(&selectors_dyn, Ir_Switch_Selector{value = sel_expr, span = sel_ast.span})
        }

        // `break` inside the body targets this switch.
        l.fn.switch_depth += 1
        l.fn.breakable_depth += 1
        body: [dynamic]Ir_Stmt_Handle
        body.allocator = l.module.allocator
        lower_block_into(l, case_ast.body, &body)
        l.fn.breakable_depth -= 1
        l.fn.switch_depth -= 1

        append(&cases, Ir_Switch_Case {
            selectors  = selectors_dyn[:],
            is_default = case_ast.is_default || case_ast.includes_default,
            body       = body[:],
            span       = case_ast.span,
        })
    }

    // Emit the assembled switch statement.
    handle := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Switch{selector = selector_expr, cases = cases[:]},
        span = span,
    })
    append(out, handle)
}

/*
Collects every identifier name referenced by `expr` into `used`.

Note:

- Callee names are not collected; arguments and template arguments are walked.
*/
@(private = "file")
lower_collect_idents_expr :: proc(expr: ^Wgsl_Expr, used: ^map[string]bool) {
    // Walk each expression form; only identifiers count as uses.
    if expr == nil {
        return
    }
    #partial switch kind in expr.kind {
    case Wgsl_Expr_Ident:
        used[kind.ident.name] = true
        for arg in kind.ident.template_args {
            lower_collect_idents_expr(arg, used)
        }
    case Wgsl_Expr_Call:
        // Calls contribute their arguments and template arguments.
        for arg in kind.callee.template_args {
            lower_collect_idents_expr(arg, used)
        }
        for arg in kind.args {
            lower_collect_idents_expr(arg, used)
        }
    case Wgsl_Expr_Unary:
        lower_collect_idents_expr(kind.operand, used)
    case Wgsl_Expr_Binary:
        lower_collect_idents_expr(kind.left, used)
        lower_collect_idents_expr(kind.right, used)
    case Wgsl_Expr_Index:
        lower_collect_idents_expr(kind.base, used)
        lower_collect_idents_expr(kind.index, used)
    case Wgsl_Expr_Member:
        lower_collect_idents_expr(kind.base, used)
    }
}

/*
Collects every identifier name referenced by `stmt` into `used`.

Note:

- Declaration names themselves are not collected.
*/
@(private = "file")
lower_collect_idents_stmt :: proc(stmt: ^Wgsl_Statement, used: ^map[string]bool) {
    // Walk the statement tree; declaration names are not uses.
    if stmt == nil {
        return
    }
    #partial switch kind in stmt.kind {
    case Wgsl_Stmt_Block:
        for child in kind.stmts {
            lower_collect_idents_stmt(child, used)
        }
    case Wgsl_Stmt_Local_Decl:
        lower_collect_idents_expr(kind.init, used)
    case Wgsl_Stmt_Assign:
        lower_collect_idents_expr(kind.target, used)
        lower_collect_idents_expr(kind.value, used)
    case Wgsl_Stmt_Inc_Dec:
        lower_collect_idents_expr(kind.target, used)
    case Wgsl_Stmt_Expr:
        lower_collect_idents_expr(kind.expr, used)
    case Wgsl_Stmt_Phony:
        lower_collect_idents_expr(kind.expr, used)
    case Wgsl_Stmt_If:
        lower_collect_idents_expr(kind.condition, used)
        lower_collect_idents_stmt(kind.accept, used)
        lower_collect_idents_stmt(kind.reject, used)
    case Wgsl_Stmt_Switch:
        lower_collect_idents_expr(kind.selector, used)
        for c in kind.cases {
            for sel in c.selectors {
                lower_collect_idents_expr(sel, used)
            }
            lower_collect_idents_stmt(c.body, used)
        }
    // Loop bodies, continuings and `break if` conditions are walked.
    case Wgsl_Stmt_Loop:
        lower_collect_idents_stmt(kind.body, used)
        lower_collect_idents_stmt(kind.continuing, used)
        lower_collect_idents_expr(kind.break_if, used)
    case Wgsl_Stmt_While:
        lower_collect_idents_expr(kind.condition, used)
        lower_collect_idents_stmt(kind.body, used)
    case Wgsl_Stmt_For:
        lower_collect_idents_stmt(kind.init, used)
        lower_collect_idents_expr(kind.condition, used)
        lower_collect_idents_stmt(kind.update, used)
        lower_collect_idents_stmt(kind.body, used)
    case Wgsl_Stmt_Return:
        lower_collect_idents_expr(kind.value, used)
    case Wgsl_Stmt_Const_Assert:
        lower_collect_idents_expr(kind.expr, used)
    }
}

/*
Collects `continue` statements that target the enclosing loop.

Note:

- Nested loops stop the walk because their continues target themselves.
*/
@(private = "file")
lower_collect_loop_body_continues :: proc(stmt: ^Wgsl_Statement, out: ^[dynamic]^Wgsl_Statement) {
    if stmt == nil {
        return
    }
    #partial switch kind in stmt.kind {
    // A continue in this loop body targets the enclosing loop.
    case Wgsl_Stmt_Continue:
        append(out, stmt)
    case Wgsl_Stmt_Block:
        for child in kind.stmts {
            lower_collect_loop_body_continues(child, out)
        }
    case Wgsl_Stmt_If:
        lower_collect_loop_body_continues(kind.accept, out)
        lower_collect_loop_body_continues(kind.reject, out)
    case Wgsl_Stmt_Switch:
        for c in kind.cases {
            lower_collect_loop_body_continues(c.body, out)
        }
    // Nested loops own their continues, so the walk stops here.
    case Wgsl_Stmt_Loop, Wgsl_Stmt_While, Wgsl_Stmt_For:
    }
}

/*
Reports `continue` statements in a loop body that would bypass a declaration
used by the continuing block or the `break if` condition.
*/
@(private = "file")
lower_check_continue_past_declaration :: proc(l: ^Lower_Context, stmt: Wgsl_Stmt_Loop) {
    // Only a block body with a continuing block can violate the rule.
    body_block, is_block := stmt.body.kind.(Wgsl_Stmt_Block)
    if !is_block || stmt.continuing == nil {
        return
    }
    // Names referenced by the continuing block and `break if` condition.
    used: map[string]bool
    used.allocator = l.module.allocator
    lower_collect_idents_stmt(stmt.continuing, &used)
    lower_collect_idents_expr(stmt.break_if, &used)
    if len(used) == 0 {
        return
    }
    // Only declarations at the top of the body can be bypassed.
    for body_stmt, decl_index in body_block.stmts {
        decl, is_decl := body_stmt.kind.(Wgsl_Stmt_Local_Decl)
        if !is_decl {
            continue
        }
        if !used[decl.name.name] {
            continue
        }
        // A `continue` before the declaration would skip its scope.
        for prev_index in 0 ..< decl_index {
            continues: [dynamic]^Wgsl_Statement
            continues.allocator = l.module.allocator
            lower_collect_loop_body_continues(body_block.stmts[prev_index], &continues)
            if len(continues) > 0 {
                lower_report(
                    l,
                    continues[0].span,
                    "invalid-continue",
                    "'continue' bypasses the declaration of '%s' used in the continuing block",
                    decl.name.name,
                )
                return
            }
        }
    }
}

/*
Lowers a `loop` statement with an optional `continuing` block and `break if`
condition.

Note:

- The continuing block's scope encloses the `break if` condition.
*/
lower_loop_stmt :: proc(
    l: ^Lower_Context,
    stmt: Wgsl_Stmt_Loop,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) {
    // Validate the continuing block before lowering it.
    lower_check_continue_past_declaration(l, stmt)
    body: [dynamic]Ir_Stmt_Handle
    body.allocator = l.module.allocator
    continuing: [dynamic]Ir_Stmt_Handle
    continuing.allocator = l.module.allocator
    break_if: Maybe(Ir_Expr_Handle)

    // The loop body's scope encloses the continuing block, which in turn
    // encloses the `break if` condition.
    lower_push_scope(l)
    l.fn.loop_depth += 1
    l.fn.breakable_depth += 1

    saved_loop_derivative := l.derivative_mode
    saved_loop_subgroup := l.subgroup_mode
    if stmt.body != nil {
        lower_apply_diagnostic_attrs(l, stmt.body.attrs)
        // A block body is lowered inline in the loop scope so its declarations
        // stay visible to the continuing block.
        if body_stmt, is_block := stmt.body.kind.(Wgsl_Stmt_Block); is_block {
            for inner in body_stmt.stmts {
                lower_stmt(l, inner, &body)
            }
        } else {
            lower_stmt(l, stmt.body, &body)
        }
    }
    lower_flush_pending(l, &body)
    l.derivative_mode = saved_loop_derivative
    l.subgroup_mode = saved_loop_subgroup

    // The continuing block runs after every iteration.
    if stmt.continuing != nil {
        lower_push_scope(l)
        l.fn.continuing_depth += 1
        append(&l.fn.continuing_break_depths, l.fn.breakable_depth)
        lower_apply_diagnostic_attrs(l, stmt.continuing.attrs)
        if cont_stmt, is_block := stmt.continuing.kind.(Wgsl_Stmt_Block); is_block {
            for inner in cont_stmt.stmts {
                lower_stmt(l, inner, &continuing)
            }
        } else {
            lower_stmt(l, stmt.continuing, &continuing)
        }
        lower_flush_pending(l, &continuing)
        if stmt.break_if != nil {
            cond, cond_ok := lower_bool_condition(l, stmt.break_if)
            if cond_ok {
                lower_flush_pending(l, &continuing)
                break_if = cond
            }
        }
        l.derivative_mode = saved_loop_derivative
        l.subgroup_mode = saved_loop_subgroup
        l.fn.continuing_depth -= 1
        pop(&l.fn.continuing_break_depths)
        lower_pop_scope(l)
    }
    l.fn.breakable_depth -= 1
    l.fn.loop_depth -= 1
    lower_pop_scope(l)

    // Emit the loop statement.
    handle := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Loop {
            body       = body[:],
            continuing = continuing[:],
            break_if   = break_if,
        },
        span = span,
    })
    lower_flush_pending(l, out)
    append(out, handle)
}

/*
Lowers a `while` loop as a `loop` whose body starts with a condition test that
breaks out when the condition is false.
*/
lower_while_stmt :: proc(
    l: ^Lower_Context,
    stmt: Wgsl_Stmt_While,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) {
    lower_push_scope(l)

    // Inside the loop: evaluate the condition (and any calls it needs), then
    // either run the body or break.
    loop_body: [dynamic]Ir_Stmt_Handle
    loop_body.allocator = l.module.allocator

    condition, cond_ok := lower_bool_condition(l, stmt.condition)
    if !cond_ok {
        lower_pop_scope(l)
        return
    }
    lower_flush_pending(l, &loop_body)

    // Loop body runs only when the condition holds.
    accept: [dynamic]Ir_Stmt_Handle
    accept.allocator = l.module.allocator
    l.fn.loop_depth += 1
    l.fn.breakable_depth += 1
    lower_block_into(l, stmt.body, &accept)
    l.fn.breakable_depth -= 1
    l.fn.loop_depth -= 1

    // Otherwise the loop exits.
    break_stmt := ir_add_statement(
        l.module,
        Ir_Statement{kind = Ir_Stmt_Break{}, span = stmt.condition.span},
    )
    reject := make([]Ir_Stmt_Handle, 1)
    reject[0] = break_stmt

    // Wrap the test and body in an `if` inside the loop.
    if_stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_If{condition = condition, accept = accept[:], reject = reject},
            span = stmt.condition.span,
        })
    append(&loop_body, if_stmt)

    handle := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Loop{body = loop_body[:]},
        span = span,
    })
    lower_flush_pending(l, out)
    append(out, handle)
    lower_pop_scope(l)
}

/*
Lowers a `for` loop as a `loop` with the update in its continuing block.

Note:

- The initializer is lowered into the enclosing list so its scope stays
  limited to the loop.
*/
lower_for_stmt :: proc(
    l: ^Lower_Context,
    stmt: Wgsl_Stmt_For,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) {
    // The initializer shares the loop's scope.
    lower_push_scope(l)

    // The initializer runs once before the loop.
    if stmt.init != nil {
        lower_stmt(l, stmt.init, out)
        lower_flush_pending(l, out)
    }

    loop_body: [dynamic]Ir_Stmt_Handle
    loop_body.allocator = l.module.allocator
    continuing: [dynamic]Ir_Stmt_Handle
    continuing.allocator = l.module.allocator

    l.fn.loop_depth += 1
    l.fn.breakable_depth += 1

    // Body first; the condition wraps it below.
    accept: [dynamic]Ir_Stmt_Handle
    accept.allocator = l.module.allocator
    lower_block_into(l, stmt.body, &accept)

    // A condition becomes an `if` that breaks out when false.
    if stmt.condition != nil {
        condition, cond_ok := lower_bool_condition(l, stmt.condition)
        if !cond_ok {
            l.fn.breakable_depth -= 1
            l.fn.loop_depth -= 1
            lower_pop_scope(l)
            return
        }
        lower_flush_pending(l, &loop_body)
        break_stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_Break{},
            span = stmt.condition.span,
        })
        reject := make([]Ir_Stmt_Handle, 1)
        reject[0] = break_stmt
        if_stmt := ir_add_statement(l.module, Ir_Statement {
            kind = Ir_Stmt_If{condition = condition, accept = accept[:], reject = reject},
            span = stmt.condition.span,
        })
        append(&loop_body, if_stmt)
    } else {
        for stmt_handle in accept {
            append(&loop_body, stmt_handle)
        }
    }

    // The update becomes the loop's continuing block.
    if stmt.update != nil {
        lower_stmt(l, stmt.update, &continuing)
        lower_flush_pending(l, &continuing)
    }

    l.fn.breakable_depth -= 1
    l.fn.loop_depth -= 1

    // Reassemble the pieces as a `loop` statement.
    handle := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Loop{body = loop_body[:], continuing = continuing[:]},
        span = span,
    })
    lower_flush_pending(l, out)
    append(out, handle)
    lower_pop_scope(l)
}

/*
Lowers a `return` statement, checking the value against the current function's
return type.

Note:

- Returns inside a continuing block are rejected.
*/
lower_return_stmt :: proc(
    l: ^Lower_Context,
    stmt: Wgsl_Stmt_Return,
    span: Diag_Span,
    out: ^[dynamic]Ir_Stmt_Handle,
) {
    // The return type is tracked on the symbol being lowered.
    sym := l.current_function
    if sym == nil {
        return
    }
    // A continuing block cannot return out of the loop.
    if l.fn != nil && l.fn.continuing_depth > 0 {
        lower_report(l, span, "invalid-return", "'return' cannot be used inside a continuing block")
        return
    }
    // Check the returned value against the declared result type.
    value: Maybe(Ir_Expr_Handle)
    if sym.has_result {
        if stmt.value == nil {
            lower_report(
                l,
                span,
                "missing-return-value",
                "function must return a value of type %s",
                ir_type_name(l.module, sym.result_ty),
            )
            return
        }
        val, ok := lower_eval_expr_hint(l, stmt.value, sym.result_ty)
        if !ok {
            return
        }
        coerced, cok := lower_coerce_value(l, val, sym.result_ty, stmt.value.span)
        if !cok {
            return
        }
        expr, eok := lower_ensure_expr(l, &coerced, stmt.value.span)
        if !eok {
            return
        }
        value = expr
    } else if stmt.value != nil {
        lower_report(l, stmt.value.span, "invalid-return", "void function cannot return a value")
        return
    }
    // Emit the return statement.
    handle := ir_add_statement(l.module, Ir_Statement {
        kind = Ir_Stmt_Return{value = value},
        span = span,
    })
    lower_flush_pending(l, out)
    append(out, handle)
}
