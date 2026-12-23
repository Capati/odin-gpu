package lower

import d "../diag"
import ir "../ir"
import wgsl "../wgsl"

Local_Value :: struct {
    is_pointer:    bool,
    is_const_expr: bool,
    ptr:           ir.Expr_Handle, // valid when is_pointer
    ty:            ir.Type_Handle, // pointer type when is_pointer, value type otherwise
    value:         Value, // valid when !is_pointer
}

Function_Ctx :: struct {
    scopes:                   [dynamic]map[string]Local_Value,
    pending:                  [dynamic]ir.Stmt_Handle,
    locals:                   [dynamic]ir.Local_Handle,
    referenced_globals:       [dynamic]ir.Global_Handle,
    referenced_global_seen:   map[ir.Global_Handle]bool,
    evaluated_exprs:          [dynamic]ir.Expr_Handle,
    stage_requirements:       ir.Stage_Requirements,
    expr_uniformity_required: bool,
    loop_depth:               int,
    switch_depth:             int,
    continuing_depth:         int,
    breakable_depth:          int,
    continuing_break_depths:  [dynamic]int,
}

// -----------------------------------------------------------------------------
// Scope helpers
// -----------------------------------------------------------------------------

push_scope :: proc(l: ^Lower) {
    append(&l.fn.scopes, make(map[string]Local_Value))
}

pop_scope :: proc(l: ^Lower) {
    if len(l.fn.scopes) > 0 {
        resize(&l.fn.scopes, len(l.fn.scopes) - 1)
    }
}

lookup_local :: proc(l: ^Lower, name: string) -> (Local_Value, bool) {
    if l.fn == nil {
        return {}, false
    }
    #reverse for scope in l.fn.scopes {
        if value, found := scope[name]; found {
            return value, true
        }
    }
    return {}, false
}

bind_local :: proc(l: ^Lower, name: string, value: Local_Value, span: d.Span) -> bool {
    if name == "_" {
        report(l, span, "invalid-identifier", "'_' cannot be used as a declaration name")
        return false
    }
    if len(l.fn.scopes) == 0 {
        push_scope(l)
    }
    top := &l.fn.scopes[len(l.fn.scopes) - 1]
    if _, exists := top[name]; exists {
        report(l, span, "redefinition", "redefinition of '%s' in the same scope", name)
        return false
    }
    top[name] = value
    return true
}

flush_pending :: proc(l: ^Lower, out: ^[dynamic]ir.Stmt_Handle) {
    if l.fn == nil {
        return
    }
    for handle in l.fn.pending {
        append(out, handle)
    }
    resize(&l.fn.pending, 0)
}

push_pending :: proc(l: ^Lower, handle: ir.Stmt_Handle) {
    if l.fn != nil {
        append(&l.fn.pending, handle)
    }
}

record_global_ref :: proc(l: ^Lower, handle: ir.Global_Handle) {
    if l.fn == nil {
        return
    }
    if !l.fn.referenced_global_seen[handle] {
        l.fn.referenced_global_seen[handle] = true
        append(&l.fn.referenced_globals, handle)
    }
}

set_stage_requirements :: proc(
    l: ^Lower,
    fragment_only := false,
    compute_only := false,
    not_vertex := false,
) {
    if l.fn == nil {
        return
    }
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

mark_expr_uniformity_required :: proc(l: ^Lower) {
    if l.fn != nil {
        l.fn.expr_uniformity_required = true
    }
}

// -----------------------------------------------------------------------------
// Function signatures
// -----------------------------------------------------------------------------

resolve_function_signatures :: proc(l: ^Lower) {
    for sym in l.symbol_order {
        if sym.kind == .Function {
            resolve_function_signature(l, sym)
        }
    }
}

@(private = "file")
is_io_attr_name :: proc(name: string) -> bool {
    switch name {
    case "location", "builtin", "interpolate", "invariant", "blend_src", "per_primitive":
        return true
    }
    return false
}

@(private = "file")
resolve_external_global_attr :: proc(
    l: ^Lower,
    attr: wgsl.Attribute,
    arg_index: int,
    kind_name: string,
) -> (
    handle: ir.Global_Handle,
    ok: bool,
) {
    if len(attr.args) != 1 {
        report(l, attr.span, "attribute-argument", "'@%s' expects one argument", kind_name)
        return 0, false
    }
    name, is_ident := expr_ident_name(attr.args[arg_index])
    if !is_ident {
        report(
            l,
            attr.args[arg_index].span,
            "attribute-argument",
            "'@%s' expects a variable name",
            kind_name,
        )
        return 0, false
    }
    sym, found := l.symbols[name]
    if !found || sym.kind != .Global {
        report(
            l,
            attr.args[arg_index].span,
            "unknown-identifier",
            "'%s' is not a module-scope variable",
            name,
        )
        return 0, false
    }
    resolve_global_symbol(l, sym)
    if sym.state != 2 {
        return 0, false
    }
    return sym.global_handle, true
}

resolve_function_signature :: proc(l: ^Lower, sym: ^Symbol) {
    if sym.state == 2 {
        return
    }
    sym.state = 1
    dcl := sym.decl.kind.(wgsl.Decl_Function)

    // Function attributes.
    has_stage := false
    stage: ir.Shader_Stage
    early_depth_test: Maybe(ir.Early_Depth_Test)
    mesh_output_global: Maybe(ir.Global_Handle)
    task_payload_global: Maybe(ir.Global_Handle)
    incoming_payload_global: Maybe(ir.Global_Handle)
    workgroup_args: [3]^wgsl.Expr
    workgroup_count := 0
    workgroup_span: d.Span
    subgroup_size_attr: Maybe(wgsl.Attribute)
    must_use := false
    seen_must_use := false
    for attr in sym.decl.attrs {
        switch attr.name {
        case "vertex", "fragment", "compute":
            if attr.has_parens {
                report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@%s' does not take arguments",
                    attr.name,
                )
                return
            }
            if has_stage {
                report(l, attr.span, "duplicate-attribute", "duplicate shader stage attribute")
                return
            }
            has_stage = true
            stage =
                attr.name == "vertex" ? .Vertex : attr.name == "fragment" ? .Fragment : .Compute
        case "task", "mesh", "ray_generation", "miss", "any_hit", "closest_hit":
            if attr.name == "task" || attr.name == "mesh" {
                require_module_feature(l, .Mesh_Shader, attr.span)
            } else {
                require_module_feature(l, .Ray_Tracing_Pipeline, attr.span)
            }
            if attr.name != "mesh" && attr.has_parens {
                report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@%s' does not take arguments",
                    attr.name,
                )
                return
            }
            if has_stage {
                report(l, attr.span, "duplicate-attribute", "duplicate shader stage attribute")
                return
            }
            has_stage = true
            switch attr.name {
            case "task":
                stage = .Task
            case "mesh":
                stage = .Mesh
                handle, ok := resolve_external_global_attr(l, attr, 0, "mesh")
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
            require_module_feature(l, .Mesh_Shader, attr.span)
            if task_payload_global != nil {
                report(l, attr.span, "duplicate-attribute", "duplicate '@payload' attribute")
                return
            }
            handle, ok := resolve_external_global_attr(l, attr, 0, "payload")
            if !ok {
                return
            }
            task_payload_global = handle
        case "incoming_payload":
            require_module_feature(l, .Ray_Tracing_Pipeline, attr.span)
            if incoming_payload_global != nil {
                report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate '@incoming_payload' attribute",
                )
                return
            }
            handle, ok := resolve_external_global_attr(l, attr, 0, "incoming_payload")
            if !ok {
                return
            }
            incoming_payload_global = handle
        case "workgroup_size":
            if workgroup_count > 0 {
                report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate '@workgroup_size' attribute",
                )
                return
            }
            if len(attr.args) < 1 || len(attr.args) > 3 {
                report(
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
                report(l, attr.span, "duplicate-attribute", "duplicate '@must_use' attribute")
                return
            }
            seen_must_use = true
            if attr.has_parens {
                report(l, attr.span, "attribute-argument", "'@must_use' does not take arguments")
                return
            }
            if dcl.result == nil {
                report(
                    l,
                    attr.span,
                    "invalid-attribute",
                    "'@must_use' requires the function to return a value",
                )
                return
            }
            must_use = true
        case "subgroup_size":
            require_module_feature(l, .Subgroup_Size_Control, attr.span)
            if _, has := subgroup_size_attr.?; has {
                report(l, attr.span, "duplicate-attribute", "duplicate '@subgroup_size' attribute")
                return
            }
            if len(attr.args) != 1 {
                report(l, attr.span, "attribute-argument", "'@subgroup_size' expects one argument")
                return
            }
            subgroup_size_attr = attr
        case "diagnostic":
        // Informational diagnostic control attribute.
        case "early_depth_test":
            if len(attr.args) != 1 {
                report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@early_depth_test' expects one argument",
                )
                return
            }
            name, is_ident := expr_ident_name(attr.args[0])
            if !is_ident {
                report(
                    l,
                    attr.args[0].span,
                    "attribute-argument",
                    "expected early depth test mode",
                )
                return
            }
            edt := ir.Early_Depth_Test{}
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
                report(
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
            report(
                l,
                attr.span,
                "unknown-attribute",
                "unknown attribute '@%s' on function",
                attr.name,
            )
            return
        }
    }

    workgroup_size := [3]u32{0, 0, 0}
    workgroup_size_exprs: [3]Maybe(ir.Expr_Handle)
    has_workgroup_size := workgroup_count > 0
    needs_workgroup_size := has_stage && (stage == .Compute || stage == .Task || stage == .Mesh)
    if workgroup_count > 0 && !needs_workgroup_size {
        report(
            l,
            workgroup_span,
            "invalid-attribute",
            "'@workgroup_size' is only valid on compute, task and mesh entry points",
        )
        return
    }
    if needs_workgroup_size {
        if workgroup_count == 0 {
            report(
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
        common_kind: ir.Scalar_Kind
        for i in 0 ..< workgroup_count {
            old_const := l.const_ctx
            old_overrides := l.allow_overrides
            l.const_ctx = true
            l.allow_overrides = true
            val, ok := eval_expr(l, workgroup_args[i])
            l.const_ctx = old_const
            l.allow_overrides = old_overrides
            if !ok {
                return
            }
            if val.ty.abstract == .None {
                kind, kind_ok := type_scalar_kind(l, val.ty.ty)
                if !kind_ok || (kind != .I32 && kind != .U32) || !type_is_scalar(l, val.ty.ty) {
                    report(
                        l,
                        workgroup_args[i].span,
                        "attribute-argument",
                        "'@workgroup_size' arguments must be integer scalar values",
                    )
                    return
                }
                if have_kind && kind != common_kind {
                    report(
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
                    report(
                        l,
                        workgroup_args[i].span,
                        "attribute-argument",
                        "override-dependent '@workgroup_size' arguments must be i32 or u32 values",
                    )
                    return
                }
                expr, expr_ok := ensure_expr(l, &val, workgroup_args[i].span)
                if !expr_ok {
                    return
                }
                workgroup_size_exprs[i] = expr
                continue
            }
            value, value_ok := const_abstract_to_u32(l, &val)
            if !value_ok || value == 0 {
                report(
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

    subgroup_size: Maybe(u32)
    subgroup_size_expr: Maybe(ir.Expr_Handle)
    if attr, has_subgroup_size := subgroup_size_attr.?; has_subgroup_size {
        if !has_stage || stage != .Compute {
            report(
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
        val, ok := eval_expr(l, val_expr)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if !ok {
            return
        }
        if val.ty.abstract == .None {
            kind, kind_ok := type_scalar_kind(l, val.ty.ty)
            if !kind_ok || (kind != .I32 && kind != .U32) || !type_is_scalar(l, val.ty.ty) {
                report(
                    l,
                    val_expr.span,
                    "attribute-argument",
                    "'@subgroup_size' argument must be an i32 or u32 value",
                )
                return
            }
        } else if val.ty.abstract != .Int {
            report(
                l,
                val_expr.span,
                "attribute-argument",
                "'@subgroup_size' argument must be an integer value",
            )
            return
        }
        if val.is_const {
            value, vok := const_abstract_to_u32(l, &val)
            if !vok || value == 0 || !is_power_of_two(value) {
                report(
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
                report(
                    l,
                    val_expr.span,
                    "attribute-argument",
                    "override-dependent '@subgroup_size' arguments must be i32 or u32 values",
                )
                return
            }
            expr, eok := ensure_expr(l, &val, val_expr.span)
            if !eok {
                return
            }
            subgroup_size_expr = expr
        }
    }

    // Parameters.
    params := make([]ir.Function_Argument, len(dcl.params))
    param_types := make([]ir.Type_Handle, len(dcl.params))
    param_bindings := make([]Maybe(ir.Io_Binding), len(dcl.params))
    for param, i in dcl.params {
        ty := resolve_type_expr(l, param.ty)
        if ty == INVALID_TYPE {
            return
        }
        if type_contains_override_array(l, ty) {
            report(
                l,
                param.span,
                "invalid-type",
                "override-sized arrays are only allowed in workgroup variables and pointers",
            )
            return
        }
        if type_is_buffer(l, ty) {
            report(
                l,
                param.span,
                "invalid-type",
                "buffer types cannot be used as function parameters",
            )
            return
        }
        if type_is_pointer(l, ty) {
            info, _ := type_pointer_info(l, ty)
            core_allowed :=
                (info.address_space == .Function || info.address_space == .Private) &&
                type_constructible(l, info.base)
            if !core_allowed {
                require_module_feature(l, .Unrestricted_Pointer_Parameters, param.span)
            }
        } else if !type_constructible(l, ty) && !type_is_handle(l, ty) {
            report(l, param.span, "invalid-type", "function parameter type is not constructible")
            return
        }
        // Handle types (textures/samplers) and pointer types are valid
        // function parameters.
        binding: Maybe(ir.Io_Binding)
        if has_stage {
            for attr in param.attrs {
                if !is_io_attr_name(attr.name) {
                    report(
                        l,
                        attr.span,
                        "unknown-attribute",
                        "unknown attribute '@%s' on parameter",
                        attr.name,
                    )
                    return
                }
            }
            binding = parse_io_binding(l, param.attrs, ty, param.span)
        } else if len(param.attrs) > 0 {
            report(
                l,
                param.attrs[0].span,
                "invalid-attribute",
                "attributes on parameters are only valid on entry points",
            )
            return
        }
        param_types[i] = ty
        param_bindings[i] = binding
        params[i] = ir.Function_Argument {
            name    = param.name.name,
            ty      = ty,
            binding = binding,
            span    = param.span,
        }
    }

    // Result.
    has_result := dcl.result != nil
    result_ty: ir.Type_Handle = INVALID_TYPE
    result_binding: Maybe(ir.Io_Binding)
    result_obj: Maybe(ir.Function_Result)
    if dcl.result != nil {
        result_ty = resolve_type_expr(l, dcl.result.ty)
        if result_ty == INVALID_TYPE {
            return
        }
        if type_is_image(l, result_ty) ||
           type_is_sampler(l, result_ty) ||
           type_is_acceleration_structure(l, result_ty) {
            report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "functions cannot return handle types",
            )
            return
        }
        if type_contains_override_array(l, result_ty) {
            report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "functions cannot return override-sized arrays",
            )
            return
        }
        if type_is_buffer(l, result_ty) {
            report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "functions cannot return buffer types",
            )
            return
        }
        if type_is_pointer(l, result_ty) {
            report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "functions cannot return pointer types",
            )
            return
        }
        if !type_constructible(l, result_ty) {
            report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "function return type is not constructible",
            )
            return
        }
        if has_stage {
            for attr in dcl.result.attrs {
                if !is_io_attr_name(attr.name) {
                    report(
                        l,
                        attr.span,
                        "unknown-attribute",
                        "unknown attribute '@%s' on function result",
                        attr.name,
                    )
                    return
                }
            }
            result_binding = parse_io_binding(l, dcl.result.attrs, result_ty, dcl.result.span)
        } else if len(dcl.result.attrs) > 0 {
            report(
                l,
                dcl.result.attrs[0].span,
                "invalid-attribute",
                "attributes on function results are only valid on entry points",
            )
            return
        }
        result_obj = ir.Function_Result {
            ty      = result_ty,
            binding = result_binding,
            span    = dcl.result.span,
        }
    }

    if has_stage {
        if stage == .Mesh && has_result {
            report(
                l,
                dcl.result.span,
                "invalid-return-type",
                "mesh entry points cannot return a value",
            )
            return
        }
        if stage == .Task {
            if !has_result {
                report(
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
                report(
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
                report(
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
                report(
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
                report(
                    l,
                    sym.decl.span,
                    "invalid-attribute",
                    "'@incoming_payload' is only valid on miss, any-hit and closest-hit entry points",
                )
                return
            }
            g := l.module.globals[int(incoming_handle)]
            if g.address_space != .Incoming_Ray_Payload {
                report(
                    l,
                    sym.decl.span,
                    "invalid-address-space",
                    "'@incoming_payload' variable '%s' must be in the incoming_ray_payload address space",
                    g.name,
                )
                return
            }
        }
    }

    function_handle := ir.add_function(l.module, ir.Function {
            name      = sym.name,
            arguments = ir.module_alloc_slice(l.module, params),
            result    = result_obj,
            span      = sym.decl.span,
        })
    sym.function_handle = function_handle
    sym.param_types = ir.module_alloc_slice(l.module, param_types)
    sym.param_bindings = ir.module_alloc_slice(l.module, param_bindings)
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

// -----------------------------------------------------------------------------
// Function bodies
// -----------------------------------------------------------------------------

lower_function_bodies :: proc(l: ^Lower) {
    for sym in l.symbol_order {
        if sym.kind != .Function || sym.state != 2 {
            continue
        }
        lower_function_body(l, sym)
    }
}

lower_function_body :: proc(l: ^Lower, sym: ^Symbol) {
    dcl := sym.decl.kind.(wgsl.Decl_Function)
    fn := ir.Function {
        name      = sym.name,
        arguments = l.module.functions[int(sym.function_handle)].arguments,
        result    = l.module.functions[int(sym.function_handle)].result,
        span      = sym.decl.span,
    }

    ctx: Function_Ctx
    ctx.scopes.allocator = l.module.allocator
    ctx.pending.allocator = l.module.allocator
    ctx.locals.allocator = l.module.allocator
    ctx.referenced_globals.allocator = l.module.allocator
    ctx.evaluated_exprs.allocator = l.module.allocator
    ctx.continuing_break_depths.allocator = l.module.allocator
    ctx.referenced_global_seen = make(map[ir.Global_Handle]bool)
    l.fn = &ctx
    l.current_function = sym
    defer {
        l.fn = nil
        l.current_function = nil
    }

    push_scope(l)
    // Bind parameters.
    for param, i in dcl.params {
        if param.name.name == "_" {
            continue
        }
        arg_expr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Function_Argument{index = u32(i)},
            ty = sym.param_types[i],
            span = param.name.span,
        })
        value := Value {
            ty = VType{ty = sym.param_types[i]},
            expr = arg_expr,
            has_expr = true,
        }
        bind_local(l, param.name.name, Local_Value {
                is_pointer = false,
                ty         = sym.param_types[i],
                value      = value,
            }, param.name.span)
    }

    saved_derivative := l.derivative_mode
    saved_subgroup := l.subgroup_mode
    apply_diagnostic_attrs(l, sym.decl.attrs)
    defer {
        l.derivative_mode = saved_derivative
        l.subgroup_mode = saved_subgroup
    }
    // Lower the body block without introducing an extra scope: parameters and
    // top-level declarations share the function scope.
    body := dcl.body.kind.(wgsl.Stmt_Block)
    out: [dynamic]ir.Stmt_Handle
    out.allocator = l.module.allocator
    for stmt in body.stmts {
        lower_stmt(l, stmt, &out)
    }
    flush_pending(l, &out)
    pop_scope(l)

    fn.locals = ctx.locals[:]
    fn.body = out[:]
    fn.evaluated_exprs = ctx.evaluated_exprs[:]
    fn.referenced_globals = ctx.referenced_globals[:]
    fn.stage_requirements = ctx.stage_requirements
    l.module.functions[int(sym.function_handle)] = fn

    if sym.has_stage {
        ir.add_entry_point(l.module, ir.Entry_Point {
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

// -----------------------------------------------------------------------------
// Statements
// -----------------------------------------------------------------------------

lower_stmt :: proc(l: ^Lower, stmt: ^wgsl.Statement, out: ^[dynamic]ir.Stmt_Handle) {
    saved_derivative := l.derivative_mode
    saved_subgroup := l.subgroup_mode
    apply_diagnostic_attrs(l, stmt.attrs)
    defer {
        l.derivative_mode = saved_derivative
        l.subgroup_mode = saved_subgroup
    }
    #partial switch kind in stmt.kind {
    case wgsl.Stmt_Block:
        // A nested block introduces a scope; its statements are flattened into
        // the enclosing list because IR locals are unique handles.
        push_scope(l)
        blk := kind
        for inner in blk.stmts {
            lower_stmt(l, inner, out)
        }
        pop_scope(l)
        flush_pending(l, out)

    case wgsl.Stmt_Local_Decl:
        lower_local_decl(l, kind, stmt.span, out)
        flush_pending(l, out)

    case wgsl.Stmt_Assign:
        lower_assign_stmt(l, kind, stmt.span, out)
        flush_pending(l, out)

    case wgsl.Stmt_Inc_Dec:
        lower_inc_dec_stmt(l, kind, stmt.span, out)
        flush_pending(l, out)

    case wgsl.Stmt_Phony:
        lower_phony_stmt(l, kind.expr, out)

    case wgsl.Stmt_Expr:
        lower_expr_stmt(l, kind.expr, out)

    case wgsl.Stmt_If:
        lower_if_stmt(l, kind, stmt.span, out)

    case wgsl.Stmt_Switch:
        lower_switch_stmt(l, kind, stmt.span, out)

    case wgsl.Stmt_Loop:
        lower_loop_stmt(l, kind, stmt.span, out)

    case wgsl.Stmt_While:
        lower_while_stmt(l, kind, stmt.span, out)

    case wgsl.Stmt_For:
        lower_for_stmt(l, kind, stmt.span, out)

    case wgsl.Stmt_Break:
        if l.fn.loop_depth == 0 && l.fn.switch_depth == 0 {
            report(l, stmt.span, "invalid-break", "'break' is only valid inside a loop or switch")
            return
        }
        if len(l.fn.continuing_break_depths) > 0 {
            current := l.fn.continuing_break_depths[len(l.fn.continuing_break_depths) - 1]
            if l.fn.breakable_depth <= current {
                report(
                    l,
                    stmt.span,
                    "invalid-break",
                    "'break' cannot be used inside a continuing block",
                )
                return
            }
        }
        handle := ir.add_statement(
            l.module,
            ir.Statement{kind = ir.Stmt_Break{}, span = stmt.span},
        )
        flush_pending(l, out)
        append(out, handle)

    case wgsl.Stmt_Continue:
        if l.fn.loop_depth == 0 {
            report(l, stmt.span, "invalid-continue", "'continue' is only valid inside a loop")
            return
        }
        if l.fn.loop_depth <= l.fn.continuing_depth {
            report(
                l,
                stmt.span,
                "invalid-continue",
                "'continue' cannot be used inside a continuing block",
            )
            return
        }
        handle := ir.add_statement(
            l.module,
            ir.Statement{kind = ir.Stmt_Continue{}, span = stmt.span},
        )
        flush_pending(l, out)
        append(out, handle)

    case wgsl.Stmt_Return:
        lower_return_stmt(l, kind, stmt.span, out)

    case wgsl.Stmt_Discard:
        set_stage_requirements(l, fragment_only = true)
        handle := ir.add_statement(
            l.module,
            ir.Statement{kind = ir.Stmt_Discard{}, span = stmt.span},
        )
        flush_pending(l, out)
        append(out, handle)

    case wgsl.Stmt_Const_Assert:
        old_const := l.const_ctx
        old_overrides := l.allow_overrides
        l.const_ctx = true
        l.allow_overrides = false
        val, ok := eval_expr(l, kind.expr)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if ok {
            if !val.is_const {
                report(
                    l,
                    kind.expr.span,
                    "const-assert",
                    "const_assert expression is not constant",
                )
            } else {
                cv := const_of_value(l, &val)
                scalar, is_scalar := cv.(ir.Const_Scalar)
                b, is_bool := scalar.value.(bool)
                if !is_scalar || !is_bool {
                    report(
                        l,
                        kind.expr.span,
                        "const-assert",
                        "const_assert expression must be boolean",
                    )
                } else if !b {
                    report(l, kind.expr.span, "const-assert", "const assertion failed")
                }
            }
        }
    }
}

@(private = "file")
lower_phony_stmt :: proc(l: ^Lower, expr: ^wgsl.Expr, out: ^[dynamic]ir.Stmt_Handle) {
    val, ok := lower_discarded_expr_value(l, expr)
    defer flush_pending(l, out)
    if !ok {
        return
    }
    if value_is_void(val) {
        report(l, expr.span, "invalid-phony", "phony assignment requires a non-void expression")
        return
    }
    if type_contains_atomic(l, val.ty.ty) {
        report(l, expr.span, "invalid-phony", "phony assignment cannot use an atomic value")
        return
    }
    if type_contains_runtime_array(l, val.ty.ty) {
        report(
            l,
            expr.span,
            "invalid-phony",
            "phony assignment cannot use a runtime-sized array value",
        )
        return
    }
}

@(private = "file")
lower_expr_stmt :: proc(l: ^Lower, expr: ^wgsl.Expr, out: ^[dynamic]ir.Stmt_Handle) {
    val, ok := lower_discarded_expr_value(l, expr)
    defer flush_pending(l, out)
    if !ok {
        return
    }
    call, is_call := expr.kind.(wgsl.Expr_Call)
    if !is_call {
        report(l, expr.span, "invalid-statement", "expression statement must be a function call")
        return
    }
    if value_is_void(val) {
        return
    }
    if sym, found := l.symbols[call.callee.name]; found && sym.kind == .Function {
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
    report(l, expr.span, "must-use", "result of '%s' call must be used", call.callee.name)
}

@(private = "file")
lower_discarded_expr_value :: proc(l: ^Lower, expr: ^wgsl.Expr) -> (Value, bool) {
    old_required := false
    if l.fn != nil {
        old_required = l.fn.expr_uniformity_required
        l.fn.expr_uniformity_required = false
    }
    val, ok := eval_expr(l, expr)
    required := false
    if l.fn != nil {
        required = l.fn.expr_uniformity_required
        l.fn.expr_uniformity_required = old_required
    }
    if ok && val.has_expr && !value_is_void(val) {
        if l.fn != nil {
            append(&l.fn.evaluated_exprs, val.expr)
        }
        if required {
            stmt := ir.add_statement(l.module, ir.Statement {
                kind = ir.Stmt_Eval{expr = val.expr},
                span = expr.span,
            })
            push_pending(l, stmt)
        }
    }
    return val, ok
}

lower_local_decl :: proc(
    l: ^Lower,
    decl: wgsl.Stmt_Local_Decl,
    span: d.Span,
    out: ^[dynamic]ir.Stmt_Handle,
) {
    switch decl.decl_kind {
    case .Let:
        if decl.init == nil {
            report(l, span, "missing-initializer", "'let' declaration requires an initializer")
            return
        }
        hint: ir.Type_Handle = INVALID_TYPE
        if decl.ty != nil {
            hint = resolve_type_expr(l, decl.ty)
            if hint == INVALID_TYPE {
                return
            }
            if type_contains_atomic(l, hint) {
                report(l, span, "invalid-local", "'let' cannot bind an atomic type")
                return
            }
            if type_contains_override_array(l, hint) {
                report(l, span, "invalid-local", "'let' cannot bind an override-sized array")
                return
            }
            if type_is_hit_object(l, hint) {
                report(
                    l,
                    span,
                    "invalid-local",
                    "variables of type 'hit_object' must be declared with 'var'",
                )
                return
            }
            if type_is_buffer(l, hint) {
                report(l, span, "invalid-local", "'let' cannot bind a buffer type")
                return
            }
        }
        old_required := false
        if l.fn != nil {
            old_required = l.fn.expr_uniformity_required
            l.fn.expr_uniformity_required = false
        }
        val, ok := eval_expr_hint(l, decl.init, hint)
        required := false
        if l.fn != nil {
            required = l.fn.expr_uniformity_required
            l.fn.expr_uniformity_required = old_required
        }
        if !ok {
            return
        }
        if value_is_void(val) {
            report(l, decl.init.span, "type-mismatch", "cannot bind a void expression")
            return
        }
        if hint != INVALID_TYPE {
            val, ok = coerce_value(l, val, hint, decl.init.span)
            if !ok {
                return
            }
        } else {
            if val.ty.abstract != .None {
                val, ok = materialize_default(l, val, decl.init.span)
                if !ok {
                    return
                }
            }
            if type_is_buffer(l, val.ty.ty) {
                report(l, span, "invalid-local", "'let' cannot bind a buffer type")
                return
            }
        }
        if type_is_image(l, val.ty.ty) || type_is_sampler(l, val.ty.ty) {
            require_module_feature(l, .Texture_And_Sampler_Let, span)
        }
        if required {
            // Expressions that require uniform control flow (derivatives,
            // implicit-derivative sampling, workgroupUniformLoad) must be
            // evaluated where they are declared, not inlined into the control
            // flow of later uses. Materialize them in a local variable.
            local := ir.add_local(l.module, ir.Local_Variable {
                name = decl.name.name,
                ty   = val.ty.ty,
                span = decl.name.span,
            })
            append(&l.fn.locals, local)
            ptr_ty := type_pointer(l, val.ty.ty, .Function, .Read_Write)
            ptr := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Local_Variable{local = local},
                ty = ptr_ty,
                span = decl.name.span,
            })
            bind_local(l, decl.name.name, Local_Value {
                    is_pointer = true,
                    ptr        = ptr,
                    ty         = ptr_ty,
                }, decl.name.span)
            val_expr, val_ok := ensure_expr(l, &val, decl.init.span)
            if !val_ok {
                return
            }
            flush_pending(l, out)
            store := ir.add_statement(l.module, ir.Statement {
                kind = ir.Stmt_Store{pointer = ptr, value = val_expr},
                span = span,
            })
            append(out, store)
        } else {
            // `let` bindings are runtime values even when initialized by a
            // constant expression; `Local_Value.is_const_expr` stays false.
            bind_local(l, decl.name.name, Local_Value {
                    is_pointer = false,
                    ty         = val.ty.ty,
                    value      = val,
                }, decl.name.span)
            if l.fn != nil && val.has_expr {
                append(&l.fn.evaluated_exprs, val.expr)
            }
        }

    case .Const:
        if decl.init == nil {
            report(l, span, "missing-initializer", "'const' declaration requires an initializer")
            return
        }
        old_const := l.const_ctx
        old_overrides := l.allow_overrides
        l.const_ctx = true
        l.allow_overrides = false
        hint: ir.Type_Handle = INVALID_TYPE
        if decl.ty != nil {
            hint = resolve_type_expr(l, decl.ty)
            if hint == INVALID_TYPE {
                l.const_ctx = old_const
                l.allow_overrides = old_overrides
                return
            }
            if type_contains_atomic(l, hint) {
                report(l, span, "invalid-local", "'const' cannot have an atomic type")
                l.const_ctx = old_const
                l.allow_overrides = old_overrides
                return
            }
            if type_contains_override_array(l, hint) {
                report(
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
        val, ok := eval_expr_hint(l, decl.init, hint)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if !ok {
            return
        }
        if !val.is_const || !val.const_expr {
            report(
                l,
                decl.init.span,
                "not-constant",
                "initializer of local constant '%s' is not a constant expression",
                decl.name.name,
            )
            return
        }
        if hint != INVALID_TYPE {
            val, ok = coerce_value(l, val, hint, decl.init.span)
            if !ok {
                return
            }
        }
        // Unannotated local constants keep abstract values until they are
        // used, matching module-scope constants.
        bind_local(l, decl.name.name, Local_Value {
                is_pointer    = false,
                is_const_expr = true,
                ty            = val.ty.ty,
                value         = val,
            }, decl.name.span)

    case .Var:
        if len(decl.template_args) > 0 {
            if len(decl.template_args) != 1 {
                report(
                    l,
                    span,
                    "invalid-address-space",
                    "local 'var' only accepts the function address space",
                )
                return
            }
            space_name, is_ident := expr_ident_name(decl.template_args[0])
            if !is_ident || space_name != "function" {
                report(
                    l,
                    span,
                    "invalid-address-space",
                    "local 'var' only accepts the function address space",
                )
                return
            }
        }

        var_ty: ir.Type_Handle = INVALID_TYPE
        has_init := decl.init != nil
        if decl.ty != nil {
            var_ty = resolve_type_expr(l, decl.ty)
            if var_ty == INVALID_TYPE {
                return
            }
            if type_is_binding_array(l, var_ty) {
                report(
                    l,
                    span,
                    "invalid-local",
                    "binding arrays are only allowed as module-scope resource variables",
                )
                return
            }
            if type_is_buffer(l, var_ty) {
                report(l, span, "invalid-local", "local variables cannot have a buffer type")
                return
            }
            if type_is_pointer(l, var_ty) {
                report(l, span, "invalid-local", "local variables cannot have a pointer type")
                return
            }
            if type_contains_runtime_array(l, var_ty) {
                report(
                    l,
                    span,
                    "invalid-type",
                    "local variables cannot have a runtime-sized array type",
                )
                return
            }
            if type_is_ray_query(l, var_ty) && decl.init != nil {
                report(
                    l,
                    span,
                    "invalid-local",
                    "variables of type 'ray_query' cannot have an initializer",
                )
                return
            }
            if type_is_hit_object(l, var_ty) && decl.init != nil {
                report(
                    l,
                    span,
                    "invalid-local",
                    "variables of type 'hit_object' cannot have an initializer",
                )
                return
            }
            if type_contains_atomic(l, var_ty) {
                report(
                    l,
                    span,
                    "invalid-type",
                    "atomic types are not allowed in function variables",
                )
                return
            }
            if type_contains_override_array(l, var_ty) {
                report(
                    l,
                    span,
                    "invalid-type",
                    "function variables cannot have override-sized arrays",
                )
                return
            }
        }
        init_val: Value
        if has_init {
            iv, ok := eval_expr_hint(l, decl.init, var_ty)
            if !ok {
                return
            }
            if value_is_void(iv) {
                report(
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
            if has_init {
                coerced, ok := coerce_value(l, init_val, var_ty, decl.init.span)
                if !ok {
                    return
                }
                init_val = coerced
            }
        } else {
            if !has_init {
                report(l, span, "missing-type", "variable requires a type or an initializer")
                return
            }
            if init_val.ty.abstract != .None {
                coerced, ok := materialize_default(l, init_val, decl.init.span)
                if !ok {
                    return
                }
                init_val = coerced
            }
            var_ty = init_val.ty.ty
        }
        if type_is_image(l, var_ty) ||
           type_is_sampler(l, var_ty) ||
           type_is_acceleration_structure(l, var_ty) {
            report(l, span, "invalid-local", "local variables cannot have handle types")
            return
        }
        if type_is_pointer(l, var_ty) {
            report(l, span, "invalid-local", "local variables cannot have a pointer type")
            return
        }
        if type_contains_runtime_array(l, var_ty) {
            report(
                l,
                span,
                "invalid-type",
                "local variables cannot have a runtime-sized array type",
            )
            return
        }

        local := ir.add_local(l.module, ir.Local_Variable {
                name = decl.name.name,
                ty   = var_ty,
                span = decl.name.span,
            })
        append(&l.fn.locals, local)
        ptr_ty := type_pointer(l, var_ty, .Function, .Read_Write)
        ptr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Local_Variable{local = local},
            ty = ptr_ty,
            span = decl.name.span,
        })
        bind_local(l, decl.name.name, Local_Value {
                is_pointer = true,
                ptr        = ptr,
                ty         = ptr_ty,
            }, decl.name.span)

        if has_init {
            val_expr, ok := ensure_expr(l, &init_val, decl.init.span)
            if !ok {
                return
            }
            flush_pending(l, out)
            store := ir.add_statement(l.module, ir.Statement {
                kind = ir.Stmt_Store{pointer = ptr, value = val_expr},
                span = span,
            })
            append(out, store)
        }
        if type_is_hit_object(l, var_ty) && l.fn.loop_depth > 0 {
            flush_pending(l, out)
            reset_stmt := ir.add_statement(l.module, ir.Statement {
                kind = ir.Stmt_Hit_Object {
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

@(private = "file")
store_check_writable :: proc(l: ^Lower, ptr: Pointer_Result, span: d.Span) -> bool {
    info, _ := type_pointer_info(l, ptr.ptr_ty)
    if info.access == .Read {
        report(l, span, "read-only", "cannot write through a read-only pointer")
        return false
    }
    return true
}

Swizzle_Source :: struct {
    ptr:                   Pointer_Result,
    mapping:               [4]u8,
    count:                 int,
    handled:               bool,
    ok:                    bool,
    needs_feature:         bool,
    needs_pointer_feature: bool,
}

Swizzle_Target :: struct {
    ptr:                   Pointer_Result,
    mapping:               [4]u8,
    count:                 int,
    view_count:            int,
    is_dynamic:            bool,
    index_expr:            ir.Expr_Handle,
    needs_feature:         bool,
    needs_pointer_feature: bool,
}

swizzle_binary_op :: proc(op: wgsl.Binary_Op) -> (wgsl.Binary_Op, bool) {
    #partial switch op {
    case .Add, .Sub, .Mul, .Div, .Rem, .And, .Or, .Xor, .Shift_Left, .Shift_Right:
        return op, true
    }
    return {}, false
}

swizzle_const_u32 :: proc(v: Value) -> (u32, bool) {
    if !v.is_const {
        return 0, false
    }
    scalar, is_scalar := v.const_val.(ir.Const_Scalar)
    if !is_scalar {
        return 0, false
    }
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

@(private = "file")
resolve_swizzle_chain :: proc(l: ^Lower, expr: ^wgsl.Expr) -> Swizzle_Source {
    if expr == nil {
        return {}
    }
    member, is_member := expr.kind.(wgsl.Expr_Member)
    if !is_member {
        return {}
    }
    // Nested swizzle chain on the same vector reference.
    sub := resolve_swizzle_chain(l, member.base)
    if sub.handled {
        if !sub.ok {
            return sub
        }
        if sub.count <= 1 {
            report(
                l,
                member.field.span,
                "invalid-swizzle",
                "cannot apply a swizzle to a scalar value",
            )
            return Swizzle_Source{handled = true}
        }
        components, size, valid := parse_swizzle(member.field.name, u8(sub.count))
        if !valid {
            report(
                l,
                member.field.span,
                "invalid-swizzle",
                "invalid swizzle '%s' for a %d-component swizzle view",
                member.field.name,
                sub.count,
            )
            return Swizzle_Source{handled = true}
        }
        result: Swizzle_Source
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
    base_ptr, pok := try_eval_pointer(l, member.base)
    if !pok {
        return {}
    }
    if int(base_ptr.pointee_ty) >= len(l.module.types) {
        return {}
    }
    vec, is_vec := ir.type_get(l.module, base_ptr.pointee_ty).inner.(ir.Vector_Type)
    if !is_vec {
        return {}
    }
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
        return Swizzle_Source{handled = true}
    }
    result: Swizzle_Source
    result.ptr = base_ptr
    result.count = int(size)
    for i in 0 ..< int(size) {
        result.mapping[i] = components[i]
    }
    result.handled = true
    result.ok = true
    result.needs_feature = size > 1
    result.needs_pointer_feature = expr_is_pointer_value_without_deref(l, member.base)
    return result
}

@(private = "file")
resolve_swizzle_target :: proc(
    l: ^Lower,
    expr: ^wgsl.Expr,
) -> (
    target: Swizzle_Target,
    handled: bool,
    ok: bool,
) {
    if expr == nil {
        return {}, false, true
    }
    #partial switch kind in expr.kind {
    case wgsl.Expr_Member:
        src := resolve_swizzle_chain(l, expr)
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
                        report(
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

    case wgsl.Expr_Index:
        base_member, is_member := kind.base.kind.(wgsl.Expr_Member)
        if !is_member {
            return {}, false, true
        }
        _ = base_member
        src := resolve_swizzle_chain(l, kind.base)
        if !src.handled {
            return {}, false, true
        }
        if !src.ok {
            return {}, true, false
        }
        if src.count <= 1 {
            report(l, expr.span, "invalid-index", "cannot index a scalar swizzle view")
            return {}, true, false
        }
        idx_val, idx_ok := eval_expr(l, kind.index)
        if !idx_ok {
            return {}, true, false
        }
        idx_mat, idx_conv := materialize_index(l, idx_val, kind.index.span)
        if !idx_conv {
            return {}, true, false
        }
        if idx_mat.is_const && expr_is_const_expr(l, kind.index) {
            if idx_const, has_const := swizzle_const_u32(idx_mat); has_const {
                if int(idx_const) >= src.count {
                    report(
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
        }
        idx_handle, idx_expr_ok := ensure_expr(l, &idx_mat, kind.index.span)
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

@(private = "file")
swizzle_mapped_index_expr :: proc(
    l: ^Lower,
    target: Swizzle_Target,
    span: d.Span,
) -> ir.Expr_Handle {
    u32_ty := type_scalar(l, .U32)
    count := target.is_dynamic ? target.view_count : target.count
    comps := make([]ir.Expr_Handle, count)
    for i in 0 ..< count {
        comps[i] = ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Literal{value = ir.Scalar_Value(u32(target.mapping[i]))},
                ty = u32_ty,
                span = span,
            })
    }
    map_vec_ty := type_vector(l, u8(count), .U32)
    map_vec := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Compose{components = comps},
            ty = map_vec_ty,
            span = span,
        })
    return ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Access_Index_Value{base = map_vec, index = target.index_expr},
        ty = u32_ty,
        span = span,
    })
}

@(private = "file")
apply_swizzle_assignment :: proc(
    l: ^Lower,
    target: Swizzle_Target,
    stmt: wgsl.Stmt_Assign,
    span: d.Span,
    out: ^[dynamic]ir.Stmt_Handle,
) -> bool {
    if !store_check_writable(l, target.ptr, stmt.target.span) {
        return false
    }
    vec, is_vec := ir.type_get(l.module, target.ptr.pointee_ty).inner.(ir.Vector_Type)
    if !is_vec {
        report(
            l,
            stmt.target.span,
            "invalid-swizzle",
            "swizzle assignment requires a vector reference",
        )
        return false
    }
    scalar_ty := type_scalar(l, vec.scalar)
    result_ty: ir.Type_Handle
    if target.count == 1 {
        result_ty = scalar_ty
    } else {
        result_ty = type_vector(l, u8(target.count), vec.scalar)
    }

    rhs, rhs_ok := eval_expr_hint(l, stmt.value, result_ty)
    if !rhs_ok {
        return false
    }
    if value_is_void(rhs) {
        report(l, stmt.value.span, "type-mismatch", "cannot assign a void expression")
        return false
    }
    if op, has_op := stmt.op.?; has_op {
        bop, bop_ok := swizzle_binary_op(op)
        if !bop_ok {
            report(l, stmt.target.span, "invalid-operator", "invalid compound assignment operator")
            return false
        }
        lhs_val: Value
        if target.is_dynamic {
            base_val, lok := load_from_pointer(l, target.ptr, stmt.target.span)
            if !lok {
                return false
            }
            base_expr, beok := ensure_expr(l, &base_val, stmt.target.span)
            if !beok {
                return false
            }
            mapped := swizzle_mapped_index_expr(l, target, span)
            old_expr := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Access_Index_Value{base = base_expr, index = mapped},
                ty = scalar_ty,
                span = span,
            })
            lhs_val = value_runtime(scalar_ty, old_expr)
        } else if target.count == 1 {
            idx := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Literal{value = ir.Scalar_Value(u32(target.mapping[0]))},
                ty = type_scalar(l, .U32),
                span = span,
            })
            comp_ty := inherit_pointer_type(l, target.ptr.ptr_ty, scalar_ty)
            comp_ptr := ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Access_Index{base = target.ptr.expr, index = idx},
                ty = comp_ty,
                span = span,
            })
            old_val, lok := load_from_pointer(
                l,
                Pointer_Result{expr = comp_ptr, ptr_ty = comp_ty, pointee_ty = scalar_ty},
                span,
            )
            if !lok {
                return false
            }
            lhs_val = old_val
        } else {
            base_val, lok := load_from_pointer(l, target.ptr, stmt.target.span)
            if !lok {
                return false
            }
            base_expr, beok := ensure_expr(l, &base_val, stmt.target.span)
            if !beok {
                return false
            }
            swz := ir.add_expression(l.module, ir.Expression {
                    kind = ir.Expr_Swizzle {
                        base       = base_expr,
                        components = target.mapping,
                        size       = u8(target.count),
                    },
                    ty = result_ty,
                    span = span,
                })
            lhs_val = value_runtime(result_ty, swz)
        }
        combined, cok := lower_binary_values(l, bop, lhs_val, rhs, stmt.value.span)
        if !cok {
            return false
        }
        rhs = combined
    }
    coerced, cok := coerce_value(l, rhs, result_ty, stmt.value.span)
    if !cok {
        return false
    }
    if target.is_dynamic || target.count == 1 {
        idx: ir.Expr_Handle
        if target.is_dynamic {
            idx = swizzle_mapped_index_expr(l, target, span)
        } else {
            idx = ir.add_expression(l.module, ir.Expression {
                kind = ir.Expr_Literal{value = ir.Scalar_Value(u32(target.mapping[0]))},
                ty = type_scalar(l, .U32),
                span = span,
            })
        }
        dest_ty := inherit_pointer_type(l, target.ptr.ptr_ty, scalar_ty)
        dest := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Access_Index{base = target.ptr.expr, index = idx},
            ty = dest_ty,
            span = span,
        })
        val_expr, eok := ensure_expr(l, &coerced, stmt.value.span)
        if !eok {
            return false
        }
        flush_pending(l, out)
        append(out, ir.add_statement(l.module, ir.Statement {
                kind = ir.Stmt_Store{pointer = dest, value = val_expr},
                span = span,
            }))
        return true
    }
    // Multi-component static swizzle: materialize RHS once, then store each
    // component into the underlying vector.
    tmp_local := ir.add_local(l.module, ir.Local_Variable {
        name = "__swizzle_tmp",
        ty   = result_ty,
        span = span,
    })
    append(&l.fn.locals, tmp_local)
    tmp_ptr_ty := type_pointer(l, result_ty, .Function, .Read_Write)
    tmp_ptr := ir.add_expression(l.module, ir.Expression {
        kind = ir.Expr_Local_Variable{local = tmp_local},
        ty = tmp_ptr_ty,
        span = span,
    })
    val_expr, eok := ensure_expr(l, &coerced, stmt.value.span)
    if !eok {
        return false
    }
    flush_pending(l, out)
    append(out, ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Store{pointer = tmp_ptr, value = val_expr},
            span = span,
        }))
    u32_ty := type_scalar(l, .U32)
    for i in 0 ..< target.count {
        tmp_idx := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Literal{value = ir.Scalar_Value(u32(i))},
            ty = u32_ty,
            span = span,
        })
        tmp_comp_ty := type_pointer(l, scalar_ty, .Function, .Read_Write)
        tmp_comp_ptr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Access_Index{base = tmp_ptr, index = tmp_idx},
            ty = tmp_comp_ty,
            span = span,
        })
        comp_val := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Load{pointer = tmp_comp_ptr},
            ty = scalar_ty,
            span = span,
        })
        map_idx := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Literal{value = ir.Scalar_Value(u32(target.mapping[i]))},
            ty = u32_ty,
            span = span,
        })
        dest_ty := inherit_pointer_type(l, target.ptr.ptr_ty, scalar_ty)
        dest_ptr := ir.add_expression(l.module, ir.Expression {
            kind = ir.Expr_Access_Index{base = target.ptr.expr, index = map_idx},
            ty = dest_ty,
            span = span,
        })
        append(out, ir.add_statement(l.module, ir.Statement {
                kind = ir.Stmt_Store {
                    pointer    = dest_ptr,
                    value      = comp_val,
                    full_write = target.count == int(vec.size),
                },
                span = span,
            }))
    }
    return true
}

lower_assign_stmt :: proc(
    l: ^Lower,
    stmt: wgsl.Stmt_Assign,
    span: d.Span,
    out: ^[dynamic]ir.Stmt_Handle,
) {
    swizzle_target, swizzle_handled, swizzle_ok := resolve_swizzle_target(l, stmt.target)
    if swizzle_handled {
        if !swizzle_ok {
            return
        }
        if swizzle_target.needs_feature {
            require_module_feature(l, .Swizzle_Assignment, stmt.target.span)
        }
        if swizzle_target.needs_pointer_feature {
            require_module_feature(l, .Pointer_Composite_Access, stmt.target.span)
        }
        _ = apply_swizzle_assignment(l, swizzle_target, stmt, span, out)
        return
    }
    target, target_ok := eval_pointer_required(l, stmt.target)
    if !target_ok {
        return
    }
    if !store_check_writable(l, target, stmt.target.span) {
        return
    }
    rhs, rhs_ok := eval_expr_hint(l, stmt.value, target.pointee_ty)
    if !rhs_ok {
        return
    }
    if value_is_void(rhs) {
        report(l, stmt.value.span, "type-mismatch", "cannot assign a void expression")
        return
    }
    value := rhs
    if op, has_op := stmt.op.?; has_op {
        lhs_val, load_ok := load_from_pointer(l, target, stmt.target.span)
        if !load_ok {
            return
        }
        bop: wgsl.Binary_Op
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
    coerced, coerce_ok := coerce_value(l, value, target.pointee_ty, stmt.value.span)
    if !coerce_ok {
        return
    }
    val_expr, expr_ok := ensure_expr(l, &coerced, stmt.value.span)
    if !expr_ok {
        return
    }
    flush_pending(l, out)
    store := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Store{pointer = target.expr, value = val_expr},
        span = span,
    })
    append(out, store)
}

lower_inc_dec_stmt :: proc(
    l: ^Lower,
    stmt: wgsl.Stmt_Inc_Dec,
    span: d.Span,
    out: ^[dynamic]ir.Stmt_Handle,
) {
    target, target_ok := eval_pointer_required(l, stmt.target)
    if !target_ok {
        return
    }
    if !store_check_writable(l, target, stmt.target.span) {
        return
    }
    target_shape, shape_ok := get_shape_info(l, target.pointee_ty)
    if !shape_ok ||
       target_shape.kind != .Scalar ||
       (target_shape.scalar_kind != .I32 && target_shape.scalar_kind != .U32) {
        report(
            l,
            stmt.target.span,
            "invalid-operand",
            "increment and decrement require an i32 or u32 target",
        )
        return
    }
    current, load_ok := load_from_pointer(l, target, stmt.target.span)
    if !load_ok {
        return
    }
    one := Value {
        ty = VType{ty = type_scalar(l, .I32), abstract = .Int},
        is_const = true,
        const_val = ir.Const_Scalar{i64(1)},
    }
    op: wgsl.Binary_Op = stmt.increment ? .Add : .Sub
    updated, op_ok := lower_binary_values(l, op, current, one, span)
    if !op_ok {
        return
    }
    coerced, coerce_ok := coerce_value(l, updated, target.pointee_ty, span)
    if !coerce_ok {
        return
    }
    val_expr, expr_ok := ensure_expr(l, &coerced, span)
    if !expr_ok {
        return
    }
    flush_pending(l, out)
    store := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Store{pointer = target.expr, value = val_expr},
        span = span,
    })
    append(out, store)
}

@(private = "file")
lower_bool_condition :: proc(l: ^Lower, expr: ^wgsl.Expr) -> (ir.Expr_Handle, bool) {
    val, ok := eval_expr(l, expr)
    if !ok {
        return INVALID_EXPR, false
    }
    coerced, cok := coerce_value(l, val, type_scalar(l, .Bool), expr.span)
    if !cok {
        report(l, expr.span, "type-mismatch", "condition must be a boolean scalar")
        return INVALID_EXPR, false
    }
    return ensure_expr(l, &coerced, expr.span)
}

@(private = "file")
lower_block_into :: proc(l: ^Lower, block: ^wgsl.Statement, out: ^[dynamic]ir.Stmt_Handle) {
    saved_derivative := l.derivative_mode
    saved_subgroup := l.subgroup_mode
    if block != nil {
        apply_diagnostic_attrs(l, block.attrs)
    }
    defer {
        l.derivative_mode = saved_derivative
        l.subgroup_mode = saved_subgroup
    }
    push_scope(l)
    if block != nil {
        #partial switch kind in block.kind {
        case wgsl.Stmt_Block:
            for stmt in kind.stmts {
                lower_stmt(l, stmt, out)
            }
        case:
            lower_stmt(l, block, out)
        }
    }
    flush_pending(l, out)
    pop_scope(l)
}

lower_if_stmt :: proc(l: ^Lower, stmt: wgsl.Stmt_If, span: d.Span, out: ^[dynamic]ir.Stmt_Handle) {
    condition, cond_ok := lower_bool_condition(l, stmt.condition)
    if !cond_ok {
        return
    }
    flush_pending(l, out)

    accept: [dynamic]ir.Stmt_Handle
    accept.allocator = l.module.allocator
    lower_block_into(l, stmt.accept, &accept)

    reject: [dynamic]ir.Stmt_Handle
    reject.allocator = l.module.allocator
    if stmt.reject != nil {
        #partial switch rejected in stmt.reject.kind {
        case wgsl.Stmt_If:
            // else-if chain: lower the nested if statement (which creates its
            // own scope for its blocks).
            lower_if_stmt(l, rejected, stmt.reject.span, &reject)
        case:
            lower_block_into(l, stmt.reject, &reject)
        }
    }

    handle := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_If {
            condition = condition,
            accept    = accept[:],
            reject    = reject[:],
        },
        span = span,
    })
    append(out, handle)
}

lower_switch_stmt :: proc(
    l: ^Lower,
    stmt: wgsl.Stmt_Switch,
    span: d.Span,
    out: ^[dynamic]ir.Stmt_Handle,
) {
    // A switch must have exactly one default clause.
    default_count := 0
    for case_ast in stmt.cases {
        if case_ast.is_default || case_ast.includes_default {
            default_count += 1
        }
    }
    if default_count != 1 {
        report(l, span, "invalid-switch", "switch statement must have exactly one default clause")
        return
    }

    // Selector and case selectors are evaluated first so their common concrete
    // integer type can be determined (e.g. `switch (0) { case 0u: ... }`).
    Selector_Value :: struct {
        value: Value,
        ok:    bool,
    }
    evaluated: [dynamic]Selector_Value
    evaluated.allocator = l.module.allocator
    offsets := make([]int, len(stmt.cases) + 1)

    selector, sel_ok := eval_expr(l, stmt.selector)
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
            sel_val, ok := eval_expr(l, sel_ast)
            l.const_ctx = old_const
            l.allow_overrides = old_overrides
            append(&evaluated, Selector_Value{value = sel_val, ok = ok})
        }
    }
    offsets[len(stmt.cases)] = len(evaluated)

    common_ty: ir.Type_Handle = INVALID_TYPE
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
        common_ty = type_scalar(l, .I32)
    }
    common_kind, common_ok := type_scalar_kind(l, common_ty)
    if !common_ok || !ir.scalar_kind_is_integer(common_kind) {
        report(
            l,
            stmt.selector.span,
            "type-mismatch",
            "switch selector must be an i32 or u32 scalar",
        )
        return
    }

    if selector.ty.abstract != .None {
        converted, ok := coerce_value(l, selector, common_ty, stmt.selector.span)
        if !ok {
            return
        }
        selector = converted
    } else if selector.ty.ty != common_ty {
        report(
            l,
            stmt.selector.span,
            "type-mismatch",
            "type mismatch: expected %s, found %s",
            ir.type_name(l.module, common_ty),
            ir.type_name(l.module, selector.ty.ty),
        )
        return
    }
    selector_expr, sel_expr_ok := ensure_expr(l, &selector, stmt.selector.span)
    if !sel_expr_ok {
        return
    }
    flush_pending(l, out)

    cases: [dynamic]ir.Switch_Case
    cases.allocator = l.module.allocator

    for case_ast, case_index in stmt.cases {
        selectors_dyn: [dynamic]ir.Switch_Selector
        selectors_dyn.allocator = l.module.allocator

        for sel_ast, sel_index in case_ast.selectors {
            idx := offsets[case_index] + sel_index
            ev := evaluated[idx]
            if !ev.ok {
                continue
            }
            sel_val := ev.value
            if !sel_val.is_const {
                report(
                    l,
                    sel_ast.span,
                    "not-constant",
                    "switch case selector must be a constant expression",
                )
                continue
            }
            sel_conv_val, conv_ok := coerce_value(l, sel_val, common_ty, sel_ast.span)
            if !conv_ok {
                continue
            }
            sel_expr, expr_ok := ensure_expr(l, &sel_conv_val, sel_ast.span)
            if !expr_ok {
                continue
            }
            append(&selectors_dyn, ir.Switch_Selector{value = sel_expr, span = sel_ast.span})
        }

        l.fn.switch_depth += 1
        l.fn.breakable_depth += 1
        body: [dynamic]ir.Stmt_Handle
        body.allocator = l.module.allocator
        lower_block_into(l, case_ast.body, &body)
        l.fn.breakable_depth -= 1
        l.fn.switch_depth -= 1

        append(&cases, ir.Switch_Case {
            selectors  = selectors_dyn[:],
            is_default = case_ast.is_default || case_ast.includes_default,
            body       = body[:],
            span       = case_ast.span,
        })
        _ = case_index
    }

    handle := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Switch{selector = selector_expr, cases = cases[:]},
        span = span,
    })
    append(out, handle)
}

@(private = "file")
collect_idents_expr :: proc(expr: ^wgsl.Expr, used: ^map[string]bool) {
    if expr == nil {
        return
    }
    #partial switch kind in expr.kind {
    case wgsl.Expr_Ident:
        used[kind.ident.name] = true
        for arg in kind.ident.template_args {
            collect_idents_expr(arg, used)
        }
    case wgsl.Expr_Call:
        for arg in kind.callee.template_args {
            collect_idents_expr(arg, used)
        }
        for arg in kind.args {
            collect_idents_expr(arg, used)
        }
    case wgsl.Expr_Unary:
        collect_idents_expr(kind.operand, used)
    case wgsl.Expr_Binary:
        collect_idents_expr(kind.left, used)
        collect_idents_expr(kind.right, used)
    case wgsl.Expr_Index:
        collect_idents_expr(kind.base, used)
        collect_idents_expr(kind.index, used)
    case wgsl.Expr_Member:
        collect_idents_expr(kind.base, used)
    }
}

@(private = "file")
collect_idents_stmt :: proc(stmt: ^wgsl.Statement, used: ^map[string]bool) {
    if stmt == nil {
        return
    }
    #partial switch kind in stmt.kind {
    case wgsl.Stmt_Block:
        for child in kind.stmts {
            collect_idents_stmt(child, used)
        }
    case wgsl.Stmt_Local_Decl:
        collect_idents_expr(kind.init, used)
    case wgsl.Stmt_Assign:
        collect_idents_expr(kind.target, used)
        collect_idents_expr(kind.value, used)
    case wgsl.Stmt_Inc_Dec:
        collect_idents_expr(kind.target, used)
    case wgsl.Stmt_Expr:
        collect_idents_expr(kind.expr, used)
    case wgsl.Stmt_Phony:
        collect_idents_expr(kind.expr, used)
    case wgsl.Stmt_If:
        collect_idents_expr(kind.condition, used)
        collect_idents_stmt(kind.accept, used)
        collect_idents_stmt(kind.reject, used)
    case wgsl.Stmt_Switch:
        collect_idents_expr(kind.selector, used)
        for c in kind.cases {
            for sel in c.selectors {
                collect_idents_expr(sel, used)
            }
            collect_idents_stmt(c.body, used)
        }
    case wgsl.Stmt_Loop:
        collect_idents_stmt(kind.body, used)
        collect_idents_stmt(kind.continuing, used)
        collect_idents_expr(kind.break_if, used)
    case wgsl.Stmt_While:
        collect_idents_expr(kind.condition, used)
        collect_idents_stmt(kind.body, used)
    case wgsl.Stmt_For:
        collect_idents_stmt(kind.init, used)
        collect_idents_expr(kind.condition, used)
        collect_idents_stmt(kind.update, used)
        collect_idents_stmt(kind.body, used)
    case wgsl.Stmt_Return:
        collect_idents_expr(kind.value, used)
    case wgsl.Stmt_Const_Assert:
        collect_idents_expr(kind.expr, used)
    }
}

@(private = "file")
collect_loop_body_continues :: proc(stmt: ^wgsl.Statement, out: ^[dynamic]^wgsl.Statement) {
    if stmt == nil {
        return
    }
    #partial switch kind in stmt.kind {
    case wgsl.Stmt_Continue:
        append(out, stmt)
    case wgsl.Stmt_Block:
        for child in kind.stmts {
            collect_loop_body_continues(child, out)
        }
    case wgsl.Stmt_If:
        collect_loop_body_continues(kind.accept, out)
        collect_loop_body_continues(kind.reject, out)
    case wgsl.Stmt_Switch:
        for c in kind.cases {
            collect_loop_body_continues(c.body, out)
        }
    case wgsl.Stmt_Loop, wgsl.Stmt_While, wgsl.Stmt_For:
    // Continues inside nested loops target those loops.
    }
}

@(private = "file")
check_continue_past_declaration :: proc(l: ^Lower, stmt: wgsl.Stmt_Loop) {
    body_block, is_block := stmt.body.kind.(wgsl.Stmt_Block)
    if !is_block || stmt.continuing == nil {
        return
    }
    used: map[string]bool
    used.allocator = l.module.allocator
    collect_idents_stmt(stmt.continuing, &used)
    collect_idents_expr(stmt.break_if, &used)
    if len(used) == 0 {
        return
    }
    for body_stmt, decl_index in body_block.stmts {
        decl, is_decl := body_stmt.kind.(wgsl.Stmt_Local_Decl)
        if !is_decl {
            continue
        }
        if !used[decl.name.name] {
            continue
        }
        for prev_index in 0 ..< decl_index {
            continues: [dynamic]^wgsl.Statement
            continues.allocator = l.module.allocator
            collect_loop_body_continues(body_block.stmts[prev_index], &continues)
            if len(continues) > 0 {
                report(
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

lower_loop_stmt :: proc(
    l: ^Lower,
    stmt: wgsl.Stmt_Loop,
    span: d.Span,
    out: ^[dynamic]ir.Stmt_Handle,
) {
    check_continue_past_declaration(l, stmt)
    body: [dynamic]ir.Stmt_Handle
    body.allocator = l.module.allocator
    continuing: [dynamic]ir.Stmt_Handle
    continuing.allocator = l.module.allocator
    break_if: Maybe(ir.Expr_Handle)

    // The loop body's scope encloses the continuing block, which in turn
    // encloses the `break if` condition.
    push_scope(l)
    l.fn.loop_depth += 1
    l.fn.breakable_depth += 1

    saved_loop_derivative := l.derivative_mode
    saved_loop_subgroup := l.subgroup_mode
    if stmt.body != nil {
        apply_diagnostic_attrs(l, stmt.body.attrs)
    }
    if body_stmt, is_block := stmt.body.kind.(wgsl.Stmt_Block); is_block {
        for inner in body_stmt.stmts {
            lower_stmt(l, inner, &body)
        }
    } else if stmt.body != nil {
        lower_stmt(l, stmt.body, &body)
    }
    flush_pending(l, &body)
    l.derivative_mode = saved_loop_derivative
    l.subgroup_mode = saved_loop_subgroup

    if stmt.continuing != nil {
        push_scope(l)
        l.fn.continuing_depth += 1
        append(&l.fn.continuing_break_depths, l.fn.breakable_depth)
        apply_diagnostic_attrs(l, stmt.continuing.attrs)
        if cont_stmt, is_block := stmt.continuing.kind.(wgsl.Stmt_Block); is_block {
            for inner in cont_stmt.stmts {
                lower_stmt(l, inner, &continuing)
            }
        } else {
            lower_stmt(l, stmt.continuing, &continuing)
        }
        flush_pending(l, &continuing)
        if stmt.break_if != nil {
            cond, cond_ok := lower_bool_condition(l, stmt.break_if)
            if cond_ok {
                flush_pending(l, &continuing)
                break_if = cond
            }
        }
        l.derivative_mode = saved_loop_derivative
        l.subgroup_mode = saved_loop_subgroup
        l.fn.continuing_depth -= 1
        pop(&l.fn.continuing_break_depths)
        pop_scope(l)
    }
    l.fn.breakable_depth -= 1
    l.fn.loop_depth -= 1
    pop_scope(l)

    handle := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Loop {
            body       = body[:],
            continuing = continuing[:],
            break_if   = break_if,
        },
        span = span,
    })
    flush_pending(l, out)
    append(out, handle)
}

lower_while_stmt :: proc(
    l: ^Lower,
    stmt: wgsl.Stmt_While,
    span: d.Span,
    out: ^[dynamic]ir.Stmt_Handle,
) {
    push_scope(l)

    // Inside the loop: evaluate the condition (and any calls it needs), then
    // either run the body or break.
    loop_body: [dynamic]ir.Stmt_Handle
    loop_body.allocator = l.module.allocator

    condition, cond_ok := lower_bool_condition(l, stmt.condition)
    if !cond_ok {
        pop_scope(l)
        return
    }
    flush_pending(l, &loop_body)

    accept: [dynamic]ir.Stmt_Handle
    accept.allocator = l.module.allocator
    l.fn.loop_depth += 1
    l.fn.breakable_depth += 1
    lower_block_into(l, stmt.body, &accept)
    l.fn.breakable_depth -= 1
    l.fn.loop_depth -= 1

    break_stmt := ir.add_statement(
        l.module,
        ir.Statement{kind = ir.Stmt_Break{}, span = stmt.condition.span},
    )
    reject := make([]ir.Stmt_Handle, 1)
    reject[0] = break_stmt

    if_stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_If{condition = condition, accept = accept[:], reject = reject},
            span = stmt.condition.span,
        })
    append(&loop_body, if_stmt)

    handle := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Loop{body = loop_body[:]},
        span = span,
    })
    flush_pending(l, out)
    append(out, handle)
    pop_scope(l)
}

lower_for_stmt :: proc(
    l: ^Lower,
    stmt: wgsl.Stmt_For,
    span: d.Span,
    out: ^[dynamic]ir.Stmt_Handle,
) {
    push_scope(l)

    if stmt.init != nil {
        lower_stmt(l, stmt.init, out)
        flush_pending(l, out)
    }

    loop_body: [dynamic]ir.Stmt_Handle
    loop_body.allocator = l.module.allocator
    continuing: [dynamic]ir.Stmt_Handle
    continuing.allocator = l.module.allocator

    l.fn.loop_depth += 1
    l.fn.breakable_depth += 1

    accept: [dynamic]ir.Stmt_Handle
    accept.allocator = l.module.allocator
    lower_block_into(l, stmt.body, &accept)

    if stmt.condition != nil {
        condition, cond_ok := lower_bool_condition(l, stmt.condition)
        if !cond_ok {
            l.fn.breakable_depth -= 1
            l.fn.loop_depth -= 1
            pop_scope(l)
            return
        }
        flush_pending(l, &loop_body)
        break_stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_Break{},
            span = stmt.condition.span,
        })
        reject := make([]ir.Stmt_Handle, 1)
        reject[0] = break_stmt
        if_stmt := ir.add_statement(l.module, ir.Statement {
            kind = ir.Stmt_If{condition = condition, accept = accept[:], reject = reject},
            span = stmt.condition.span,
        })
        append(&loop_body, if_stmt)
    } else {
        for stmt_handle in accept {
            append(&loop_body, stmt_handle)
        }
    }

    if stmt.update != nil {
        lower_stmt(l, stmt.update, &continuing)
        flush_pending(l, &continuing)
    }

    l.fn.breakable_depth -= 1
    l.fn.loop_depth -= 1

    handle := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Loop{body = loop_body[:], continuing = continuing[:]},
        span = span,
    })
    flush_pending(l, out)
    append(out, handle)
    pop_scope(l)
}

lower_return_stmt :: proc(
    l: ^Lower,
    stmt: wgsl.Stmt_Return,
    span: d.Span,
    out: ^[dynamic]ir.Stmt_Handle,
) {
    // The return type is tracked on the symbol being lowered.
    sym := l.current_function
    if sym == nil {
        return
    }
    if l.fn != nil && l.fn.continuing_depth > 0 {
        report(l, span, "invalid-return", "'return' cannot be used inside a continuing block")
        return
    }
    value: Maybe(ir.Expr_Handle)
    if sym.has_result {
        if stmt.value == nil {
            report(
                l,
                span,
                "missing-return-value",
                "function must return a value of type %s",
                ir.type_name(l.module, sym.result_ty),
            )
            return
        }
        val, ok := eval_expr_hint(l, stmt.value, sym.result_ty)
        if !ok {
            return
        }
        coerced, cok := coerce_value(l, val, sym.result_ty, stmt.value.span)
        if !cok {
            return
        }
        expr, eok := ensure_expr(l, &coerced, stmt.value.span)
        if !eok {
            return
        }
        value = expr
    } else if stmt.value != nil {
        report(l, stmt.value.span, "invalid-return", "void function cannot return a value")
        return
    }
    handle := ir.add_statement(l.module, ir.Statement {
        kind = ir.Stmt_Return{value = value},
        span = span,
    })
    flush_pending(l, out)
    append(out, handle)
}
