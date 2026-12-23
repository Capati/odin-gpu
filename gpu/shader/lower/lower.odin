package lower

import "core:fmt"

import d "../diag"
import features "../features"
import ir "../ir"
import wgsl "../wgsl"

INVALID_TYPE :: ir.Type_Handle(0xFFFF_FFFF)
INVALID_EXPR :: ir.Expr_Handle(0xFFFF_FFFF)

Options :: struct {}

Result :: struct {
    module:      ^ir.Module,
    diagnostics: []d.Diagnostic,
}

result_destroy :: proc(result: ^Result) {
    if result.module != nil {
        ir.module_destroy(result.module)
    }
    result^ = {}
}

Symbol_Kind :: enum u8 {
    Struct,
    Alias,
    Const,
    Override,
    Global,
    Function,
}

Symbol :: struct {
    kind:            Symbol_Kind,
    name:            string,
    decl:            ^wgsl.Decl,
    state:           u8, // 0 unresolved, 1 resolving, 2 resolved
    ty:              ir.Type_Handle,
    const_handle:    ir.Const_Handle,
    const_value:     Value, // preserves abstract constants before materialization
    override_handle: ir.Override_Handle,
    global_handle:   ir.Global_Handle,
    function_handle: ir.Function_Handle,

    // Function signature / entry point information.
    param_types:             []ir.Type_Handle,
    param_bindings:          []Maybe(ir.Io_Binding),
    result_ty:               ir.Type_Handle,
    has_result:              bool,
    result_binding:          Maybe(ir.Io_Binding),
    has_stage:               bool,
    stage:                   ir.Shader_Stage,
    workgroup_size:          [3]u32,
    workgroup_size_exprs:    [3]Maybe(ir.Expr_Handle),
    has_workgroup_size:      bool,
    subgroup_size:           Maybe(u32),
    subgroup_size_expr:      Maybe(ir.Expr_Handle),
    early_depth_test:        Maybe(ir.Early_Depth_Test),
    mesh_output_global:      Maybe(ir.Global_Handle),
    task_payload_global:     Maybe(ir.Global_Handle),
    incoming_payload_global: Maybe(ir.Global_Handle),
    must_use:                bool,
}

Vector_Key :: struct {
    size:   u8,
    scalar: ir.Scalar_Kind,
}

Matrix_Key :: struct {
    columns: u8,
    rows:    u8,
    scalar:  ir.Scalar_Kind,
}

Pointer_Key :: struct {
    base:   ir.Type_Handle,
    space:  ir.Address_Space,
    access: ir.Access_Mode,
}

Array_Key :: struct {
    base:      ir.Type_Handle,
    size_kind: u8, // 0 const, 1 override, 2 dynamic
    count:     u32,
    override:  ir.Override_Handle,
}

Image_Key :: struct {
    class:     ir.Image_Class,
    dimension: ir.Image_Dimension,
    scalar:    ir.Scalar_Kind,
    format:    ir.Texel_Format,
    access:    ir.Access_Mode,
}

Coop_Matrix_Key :: struct {
    columns: u8,
    rows:    u8,
    scalar:  ir.Scalar_Kind,
    role:    ir.Cooperative_Role,
}

Binding_Array_Key :: struct {
    base:      ir.Type_Handle,
    size_kind: u8, // 0 const, 1 override, 2 dynamic
    count:     u32,
    override:  ir.Override_Handle,
}

Lower :: struct {
    src:           string,
    unit:          ^wgsl.Translation_Unit,
    module:        ^ir.Module,
    diags:         [dynamic]d.Diagnostic,
    symbols:       map[string]^Symbol,
    symbol_order:  [dynamic]^Symbol,
    const_asserts: [dynamic]^wgsl.Decl,
    extensions:    map[string]bool,

    // Type interning caches.
    scalar_cache:                    [ir.Scalar_Kind]ir.Type_Handle,
    scalar_cache_ok:                 [ir.Scalar_Kind]bool,
    vector_cache:                    map[Vector_Key]ir.Type_Handle,
    matrix_cache:                    map[Matrix_Key]ir.Type_Handle,
    atomic_cache:                    [ir.Scalar_Kind][2]ir.Type_Handle,
    atomic_cache_ok:                 [ir.Scalar_Kind][2]bool,
    pointer_cache:                   map[Pointer_Key]ir.Type_Handle,
    array_cache:                     map[Array_Key]ir.Type_Handle,
    buffer_cache:                    map[Array_Key]ir.Type_Handle,
    image_cache:                     map[Image_Key]ir.Type_Handle,
    coop_matrix_cache:               map[Coop_Matrix_Key]ir.Type_Handle,
    binding_array_cache:             map[Binding_Array_Key]ir.Type_Handle,
    acceleration_structure_type:     ir.Type_Handle,
    has_acceleration_structure_type: bool,
    ray_query_type:                  ir.Type_Handle,
    has_ray_query_type:              bool,
    hit_object_type:                 ir.Type_Handle,
    has_hit_object_type:             bool,
    sampler_cache:                   [2]ir.Type_Handle,
    sampler_cache_ok:                [2]bool,
    predeclared_types:               map[string]ir.Type_Handle,

    // Expression lowering state.
    fn:                         ^Function_Ctx, // nil outside function bodies
    current_function:           ^Symbol, // function being lowered (for return types)
    const_ctx:                  bool, // only constant expressions are allowed
    allow_overrides:            bool, // overrides may be referenced (override initializers)
    in_global_init:             bool,
    suppress_const_errors:      int, // >0 while evaluating a guarded short-circuit RHS
    derivative_mode:            ir.Diagnostic_Mode,
    subgroup_mode:              ir.Diagnostic_Mode,
    synthetic_override_counter: u32,
    buffer_view_reqs:           map[u64]u64,
}

// Lowers a parsed WGSL translation unit to typed IR.
//
// The returned module owns every IR allocation and the diagnostics slice.
// Destroy the result with `result_destroy`.
lower :: proc(unit: ^wgsl.Translation_Unit, src: string, options := Options{}) -> Result {
    m := ir.module_create()
    old_allocator := context.allocator
    context.allocator = m.allocator
    defer context.allocator = old_allocator

    l: Lower
    l.src = src
    l.unit = unit
    l.module = m
    l.diags.allocator = m.allocator
    l.symbol_order.allocator = m.allocator
    l.const_asserts.allocator = m.allocator
    l.symbols = make(map[string]^Symbol)
    l.extensions = make(map[string]bool)
    l.vector_cache = make(map[Vector_Key]ir.Type_Handle)
    l.matrix_cache = make(map[Matrix_Key]ir.Type_Handle)
    l.pointer_cache = make(map[Pointer_Key]ir.Type_Handle)
    l.array_cache = make(map[Array_Key]ir.Type_Handle)
    l.buffer_cache = make(map[Array_Key]ir.Type_Handle)
    l.image_cache = make(map[Image_Key]ir.Type_Handle)
    l.coop_matrix_cache = make(map[Coop_Matrix_Key]ir.Type_Handle)
    l.binding_array_cache = make(map[Binding_Array_Key]ir.Type_Handle)
    l.predeclared_types = make(map[string]ir.Type_Handle)
    l.buffer_view_reqs = make(map[u64]u64)

    collect_symbols(&l)
    resolve_module_declarations(&l)
    resolve_function_signatures(&l)
    lower_function_bodies(&l)
    validate_buffer_view_calls(&l)
    check_const_asserts(&l)

    return Result {
        module      = m,
        diagnostics = l.diags[:],
    }
}

// -----------------------------------------------------------------------------
// Diagnostics
// -----------------------------------------------------------------------------

report :: proc(l: ^Lower, span: d.Span, code: string, format: string, args: ..any) {
    if l.suppress_const_errors > 0 {
        switch code {
        case "const-eval", "division-by-zero", "out-of-range", "index-out-of-bounds":
            return
        }
    }
    message := fmt.aprintf(format, ..args, allocator = l.module.allocator)
    append(&l.diags, d.Diagnostic {
        severity = .Error,
        code     = code,
        span     = span,
        message  = message,
    })
}

has_errors :: proc(l: ^Lower) -> bool {
    return len(l.diags) > 0
}

require_module_feature :: proc(l: ^Lower, feature: ir.Extension_Feature, span: d.Span) {
    if feature not_in l.module.required_features {
        l.module.required_features |= {feature}
        l.module.required_feature_spans[feature] = span
    }
}

diagnostic_mode_from_name :: proc(name: string) -> ir.Diagnostic_Mode {
    switch name {
    case "error":
        return .Error
    case "warning":
        return .Warning
    case "info":
        return .Info
    case "off":
        return .Off
    }
    return .Default
}

lower_diagnostic_attr_mode :: proc(
    attrs: []wgsl.Attribute,
    rule: string,
) -> (
    mode: ir.Diagnostic_Mode,
    found: bool,
) {
    for attr in attrs {
        if attr.name != "diagnostic" || len(attr.args) != 2 {
            continue
        }
        // Rule names are identifiers or dotted member chains.
        rule_name, ok := lower_diagnostic_expr_name(attr.args[1])
        if !ok || rule_name != rule {
            continue
        }
        sev_name, sev_ok := expr_ident_name(attr.args[0])
        if !sev_ok {
            continue
        }
        return diagnostic_mode_from_name(sev_name), true
    }
    return .Default, false
}

lower_diagnostic_expr_name :: proc(expr: ^wgsl.Expr) -> (name: string, ok: bool) {
    if expr == nil {
        return "", false
    }
    ident, is_ident := expr.kind.(wgsl.Expr_Ident)
    if is_ident && len(ident.ident.template_args) == 0 {
        return ident.ident.name, true
    }
    member, is_member := expr.kind.(wgsl.Expr_Member)
    if is_member {
        _, _ = member, is_member
        // Dotted rule names are only compared against the two core rules, which
        // are single identifiers; any dotted rule is unknown and not matched.
        return "", false
    }
    return "", false
}

apply_diagnostic_attrs :: proc(l: ^Lower, attrs: []wgsl.Attribute) {
    if mode, found := lower_diagnostic_attr_mode(attrs, "derivative_uniformity"); found {
        l.derivative_mode = mode
    }
    if mode, found := lower_diagnostic_attr_mode(attrs, "subgroup_uniformity"); found {
        l.subgroup_mode = mode
    }
}

// -----------------------------------------------------------------------------
// Symbol collection
// -----------------------------------------------------------------------------

@(private = "file")
directive_extension_supported :: proc(name: string) -> bool {
    // Probe with a throwaway feature set so this stays in sync with the shared
    // directive registry.
    temp: features.Features
    return features.apply_directive(&temp, name)
}

collect_symbols :: proc(l: ^Lower) {
    min_decl_offset: Maybe(u32)
    for decl in l.unit.decls {
        if offset, has := min_decl_offset.?; !has || decl.span.offset < offset {
            min_decl_offset = decl.span.offset
        }
    }

    for directive in l.unit.directives {
        if offset, has := min_decl_offset.?; has && directive.span.offset > offset {
            report(
                l,
                directive.span,
                "invalid-directive-order",
                "module directives must appear before all declarations and const_assert statements",
            )
            continue
        }
        switch directive.kind {
        case .Enable, .Requires:
            if !directive_extension_supported(directive.name) {
                report(
                    l,
                    directive.span,
                    "unknown-extension",
                    "unknown or unsupported %s extension '%s'",
                    directive.kind == .Enable ? "enable" : "requires",
                    directive.name,
                )
                continue
            }
            l.extensions[directive.name] = true
            if feature, has_feature := features.directive_extension_feature(directive.name);
               has_feature {
                require_module_feature(l, feature, directive.span)
                if feature == .Subgroup_Size_Control {
                    require_module_feature(l, .Subgroups, directive.span)
                }
            }
        case .Diagnostic:
            mode := diagnostic_mode_from_name(directive.name)
            if directive.name != "error" &&
               directive.name != "warning" &&
               directive.name != "info" &&
               directive.name != "off" {
                // Parser normally rejects this; keep lowering robust.
                report(
                    l,
                    directive.span,
                    "invalid-severity",
                    "unknown diagnostic severity '%s'",
                    directive.name,
                )
            } else if directive.rule == "derivative_uniformity" {
                if l.module.derivative_uniformity_mode != .Default &&
                   l.module.derivative_uniformity_mode != mode {
                    report(
                        l,
                        directive.span,
                        "conflicting-diagnostic",
                        "conflicting diagnostic directives for derivative_uniformity",
                    )
                } else {
                    l.module.derivative_uniformity_mode = mode
                }
            } else if directive.rule == "subgroup_uniformity" {
                if l.module.subgroup_uniformity_mode != .Default &&
                   l.module.subgroup_uniformity_mode != mode {
                    report(
                        l,
                        directive.span,
                        "conflicting-diagnostic",
                        "conflicting diagnostic directives for subgroup_uniformity",
                    )
                } else {
                    l.module.subgroup_uniformity_mode = mode
                }
            }
        }
    }

    l.derivative_mode =
        l.module.derivative_uniformity_mode != .Default ? l.module.derivative_uniformity_mode : .Error
    l.subgroup_mode =
        l.module.subgroup_uniformity_mode != .Default ? l.module.subgroup_uniformity_mode : .Error

    for decl in l.unit.decls {
        name: string
        kind: Symbol_Kind
        switch dcl in decl.kind {
        case wgsl.Decl_Struct:
            name = dcl.name.name
            kind = .Struct
        case wgsl.Decl_Type_Alias:
            name = dcl.name.name
            kind = .Alias
        case wgsl.Decl_Const:
            name = dcl.name.name
            kind = .Const
        case wgsl.Decl_Override:
            name = dcl.name.name
            kind = .Override
        case wgsl.Decl_Var:
            name = dcl.name.name
            kind = .Global
        case wgsl.Decl_Function:
            name = dcl.name.name
            kind = .Function
        case wgsl.Decl_Const_Assert:
            append(&l.const_asserts, decl)
            continue
        }
        if existing, exists := l.symbols[name]; exists {
            report(
                l,
                decl.span,
                "redefinition",
                "redefinition of '%s' (previous declaration at offset %d)",
                name,
                existing.decl.span.offset,
            )
            continue
        }
        sym := new(Symbol)
        sym^ = Symbol {
            kind = kind,
            name = name,
            decl = decl,
            ty   = INVALID_TYPE,
        }
        l.symbols[name] = sym
        append(&l.symbol_order, sym)
    }
}

resolve_module_declarations :: proc(l: ^Lower) {
    for sym in l.symbol_order {
        #partial switch sym.kind {
        case .Struct, .Alias:
            resolve_symbol_type(l, sym)
        case .Const:
            resolve_const_symbol(l, sym)
        case .Override:
            resolve_override_symbol(l, sym)
        case .Global:
            resolve_global_symbol(l, sym)
        case .Function:
        // Signatures are resolved in a second pass so functions can call
        // each other regardless of declaration order.
        }
    }
}

resolve_const_symbol :: proc(l: ^Lower, sym: ^Symbol) {
    if sym.state == 2 {
        return
    }
    if sym.state == 1 {
        report(l, sym.decl.span, "recursive-const", "constant '%s' depends on itself", sym.name)
        return
    }
    sym.state = 1
    for attr in sym.decl.attrs {
        report(l, attr.span, "unknown-attribute", "unknown attribute '@%s' on constant", attr.name)
        return
    }
    dcl := sym.decl.kind.(wgsl.Decl_Const)

    target_ty := INVALID_TYPE
    if dcl.ty != nil {
        target_ty = resolve_type_expr(l, dcl.ty)
        if target_ty == INVALID_TYPE {
            return
        }
    }

    old_const := l.const_ctx
    old_overrides := l.allow_overrides
    l.const_ctx = true
    l.allow_overrides = false
    val, ok := eval_expr_hint(l, dcl.init, target_ty)
    l.const_ctx = old_const
    l.allow_overrides = old_overrides
    if !ok {
        return
    }
    if !val.is_const {
        report(
            l,
            dcl.init.span,
            "not-constant",
            "initializer of constant '%s' is not a constant expression",
            sym.name,
        )
        return
    }
    ir_value := val
    if target_ty != INVALID_TYPE {
        val, ok = coerce_value(l, val, target_ty, dcl.init.span)
        if !ok {
            return
        }
        ir_value = val
    } else if val.ty.abstract != .None {
        // `const` declarations without a type keep abstract numeric values;
        // the IR constant uses the default concrete type, while uses convert
        // according to their context. An abstract value with no default
        // concrete representation (for example a huge abstract float) stays
        // usable through explicit conversions and is omitted from the IR
        // constant list.
        ir_value, ok = materialize_abstract_default_silent(l, val)
        if !ok {
            if !val.is_const {
                report(
                    l,
                    dcl.init.span,
                    "not-constant",
                    "constant '%s' is not a constant",
                    sym.name,
                )
                return
            }
            sym.const_value = val
            sym.ty = val.ty.ty
            sym.state = 2
            return
        }
    }
    if !val.is_const {
        report(l, dcl.init.span, "not-constant", "constant '%s' is not a constant", sym.name)
        return
    }
    constant := ir.add_constant(l.module, ir.Constant {
        name  = sym.name,
        ty    = ir_value.ty.ty,
        value = const_of_value(l, &ir_value),
        span  = sym.decl.span,
    })
    sym.const_handle = constant
    sym.const_value = val
    sym.ty = ir_value.ty.ty
    sym.state = 2
}

resolve_override_symbol :: proc(l: ^Lower, sym: ^Symbol) {
    if sym.state == 2 {
        return
    }
    if sym.state == 1 {
        report(l, sym.decl.span, "recursive-override", "override '%s' depends on itself", sym.name)
        return
    }
    sym.state = 1
    dcl := sym.decl.kind.(wgsl.Decl_Override)

    // Reserve the handle first so initializers can reference other overrides
    // (including forward references).
    override_handle := ir.add_override(l.module, ir.Override {
        name = sym.name,
        ty   = INVALID_TYPE,
        span = sym.decl.span,
    })
    sym.override_handle = override_handle

    id: Maybe(u32)
    seen_id := false
    for attr in sym.decl.attrs {
        if attr.name == "id" {
            if seen_id {
                report(l, attr.span, "duplicate-attribute", "duplicate '@id' attribute")
                return
            }
            seen_id = true
            if len(attr.args) != 1 {
                report(l, attr.span, "attribute-argument", "'@id' expects one argument")
                return
            }
            value, ok := eval_attr_u32(l, attr, 0)
            if ok {
                id = value
            } else {
                return
            }
        } else {
            report(
                l,
                attr.span,
                "unknown-attribute",
                "unknown attribute '@%s' on override",
                attr.name,
            )
            return
        }
    }

    target_ty := INVALID_TYPE
    if dcl.ty != nil {
        target_ty = resolve_type_expr(l, dcl.ty)
        if target_ty == INVALID_TYPE {
            return
        }
    }

    init_expr: Maybe(ir.Expr_Handle)
    init_const: Maybe(ir.Const_Value)
    final_ty := target_ty

    if dcl.init != nil {
        old_const := l.const_ctx
        old_overrides := l.allow_overrides
        l.const_ctx = true
        l.allow_overrides = true
        val, ok := eval_expr_hint(l, dcl.init, target_ty)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if !ok {
            return
        }
        if target_ty != INVALID_TYPE {
            val, ok = coerce_value(l, val, target_ty, dcl.init.span)
            if !ok {
                return
            }
        } else {
            // No type annotation: infer. Abstract values default to i32/f32.
            val, ok = materialize_default(l, val, dcl.init.span)
            if !ok {
                return
            }
            final_ty = val.ty.ty
        }
        expr, expr_ok := ensure_expr(l, &val, dcl.init.span)
        if !expr_ok {
            return
        }
        init_expr = expr
        if val.is_const {
            init_const = const_of_value(l, &val)
        }
    }

    if final_ty == INVALID_TYPE {
        report(
            l,
            sym.decl.span,
            "missing-type",
            "override '%s' requires a type annotation or an initializer",
            sym.name,
        )
        return
    }

    l.module.overrides[int(override_handle)] = ir.Override {
        name       = sym.name,
        ty         = final_ty,
        id         = id,
        span       = sym.decl.span,
        init_expr  = init_expr,
        init_const = init_const,
    }
    sym.ty = final_ty
    sym.state = 2
}

resolve_global_symbol :: proc(l: ^Lower, sym: ^Symbol) {
    if sym.state == 2 {
        return
    }
    if sym.state == 1 {
        report(l, sym.decl.span, "recursive-global", "global '%s' depends on itself", sym.name)
        return
    }
    sym.state = 1
    dcl := sym.decl.kind.(wgsl.Decl_Var)

    // Attributes: @group / @binding.
    group: Maybe(u32)
    binding_index: Maybe(u32)
    for attr in sym.decl.attrs {
        switch attr.name {
        case "group":
            if g, already := group.?; already {
                _ = g
                report(l, attr.span, "duplicate-attribute", "duplicate '@group' attribute")
                return
            }
            if len(attr.args) != 1 {
                report(l, attr.span, "attribute-argument", "'@group' expects one argument")
                return
            }
            if value, ok := eval_attr_u32(l, attr, 0); ok {
                group = value
            } else {
                return
            }
        case "binding":
            if _, already := binding_index.?; already {
                report(l, attr.span, "duplicate-attribute", "duplicate '@binding' attribute")
                return
            }
            if len(attr.args) != 1 {
                report(l, attr.span, "attribute-argument", "'@binding' expects one argument")
                return
            }
            if value, ok := eval_attr_u32(l, attr, 0); ok {
                binding_index = value
            } else {
                return
            }
        case "coherent", "volatile":
        // Memory decorations are not represented in the IR yet.
        case:
            report(
                l,
                attr.span,
                "unknown-attribute",
                "unknown attribute '@%s' on variable",
                attr.name,
            )
            return
        }
    }

    // Address space and access mode from `var<...>`.
    address_space := ir.Address_Space.Private
    access := ir.Access_Mode.Read
    has_space := false
    has_access := false
    if len(dcl.template_args) > 0 {
        space_expr := dcl.template_args[0]
        space_name, is_ident := expr_ident_name(space_expr)
        if !is_ident {
            report(l, space_expr.span, "invalid-address-space", "expected address space name")
            return
        }
        space_ok: bool
        address_space, space_ok = parse_address_space(space_name)
        if !space_ok {
            report(
                l,
                space_expr.span,
                "invalid-address-space",
                "unknown address space '%s'",
                space_name,
            )
            return
        }
        has_space = true
        #partial switch address_space {
        case .Task_Payload:
            require_module_feature(l, .Mesh_Shader, space_expr.span)
        case .Ray_Payload, .Incoming_Ray_Payload:
            require_module_feature(l, .Ray_Tracing_Pipeline, space_expr.span)
        }
        if len(dcl.template_args) > 2 {
            report(l, sym.decl.span, "invalid-declaration", "too many template arguments on 'var'")
            return
        }
        if len(dcl.template_args) == 2 {
            access_expr := dcl.template_args[1]
            access_name, access_is_ident := expr_ident_name(access_expr)
            if !access_is_ident {
                report(l, access_expr.span, "invalid-access-mode", "expected access mode name")
                return
            }
            if access_mode_is_shadowed(l, access_name) {
                report(
                    l,
                    access_expr.span,
                    "invalid-access-mode",
                    "unknown access mode '%s'",
                    access_name,
                )
                return
            }
            access_ok: bool
            access, access_ok = parse_access_mode(access_name)
            if !access_ok {
                report(
                    l,
                    access_expr.span,
                    "invalid-access-mode",
                    "unknown access mode '%s'",
                    access_name,
                )
                return
            }
            has_access = true
        }
    }

    // Type: annotated or inferred from the initializer.
    ty := INVALID_TYPE
    if dcl.ty != nil {
        ty = resolve_type_expr(l, dcl.ty)
        if ty == INVALID_TYPE {
            return
        }
    }
    if address_space == .Private && !has_space {
        // Default module-scope address space is private, unless the type is a
        // handle type (texture/sampler), which is implicitly in handle space.
        if dcl.ty != nil && is_handle_type(l, ty) {
            address_space = .Handle
        }
    }
    if type_contains_override_array(l, ty) && address_space != .Work_Group {
        report(
            l,
            sym.decl.span,
            "invalid-type",
            "override-sized arrays are only allowed in the workgroup address space",
        )
        return
    }
    if ty != INVALID_TYPE {
        if type_is_pointer(l, ty) {
            report(l, sym.decl.span, "invalid-type", "variables cannot have pointer types")
            return
        }
        if buf, is_buffer := ir.type_get(l.module, ty).inner.(ir.Buffer_Type); is_buffer {
            #partial switch address_space {
            case .Storage, .Uniform, .Work_Group:
            case:
                report(
                    l,
                    sym.decl.span,
                    "invalid-address-space",
                    "buffer types cannot be declared in the '%s' address space",
                    ir.address_space_name(address_space),
                )
                return
            }
            if address_space != .Storage {
                if _, is_dyn := buf.size.(ir.Array_Dynamic); is_dyn {
                    report(
                        l,
                        sym.decl.span,
                        "invalid-type",
                        "variables in '%s' address space must have a fixed footprint",
                        ir.address_space_name(address_space),
                    )
                    return
                }
            }
            if _, is_override := buf.size.(ir.Array_Override);
               is_override && address_space != .Work_Group {
                report(
                    l,
                    sym.decl.span,
                    "invalid-type",
                    "override-sized buffers can only be used in the workgroup address space",
                )
                return
            }
            // Buffer variables are raw memory blocks and cannot have initializers.
            if dcl.init != nil {
                report(
                    l,
                    sym.decl.span,
                    "invalid-initializer",
                    "buffer variables cannot have initializers",
                )
                return
            }
        }
    }

    init: Maybe(ir.Const_Value)
    init_expr: Maybe(ir.Expr_Handle)
    if dcl.init != nil {
        old_const := l.const_ctx
        old_overrides := l.allow_overrides
        l.const_ctx = true
        l.allow_overrides = true
        val, ok := eval_expr_hint(l, dcl.init, ty)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if !ok {
            return
        }
        if !val.is_const {
            // Module-scope variable initializers may be override expressions.
            if ty == INVALID_TYPE {
                if val.ty.abstract != .None {
                    materialized, mok := materialize_default(l, val, dcl.init.span)
                    if !mok {
                        return
                    }
                    val = materialized
                }
                ty = val.ty.ty
            } else {
                coerced, cok := coerce_value(l, val, ty, dcl.init.span)
                if !cok {
                    return
                }
                val = coerced
            }
            expr, expr_ok := ensure_expr(l, &val, dcl.init.span)
            if !expr_ok {
                return
            }
            init_expr = expr
        } else {
            if ty == INVALID_TYPE {
                val, ok = materialize_default(l, val, dcl.init.span)
                if !ok {
                    return
                }
                ty = val.ty.ty
            } else {
                val, ok = coerce_value(l, val, ty, dcl.init.span)
                if !ok {
                    return
                }
            }
            init = const_of_value(l, &val)
        }
    } else if ty == INVALID_TYPE {
        report(l, sym.decl.span, "missing-type", "variable '%s' requires a type", sym.name)
        return
    } else if is_handle_type(l, ty) && !has_space {
        address_space = .Handle
    }

    if is_handle_type(l, ty) {
        if !has_space {
            address_space = .Handle
        }
        if address_space != .Handle {
            report(
                l,
                sym.decl.span,
                "invalid-address-space",
                "texture and sampler types require the handle address space",
            )
            return
        }
    } else if address_space == .Handle {
        report(
            l,
            sym.decl.span,
            "invalid-address-space",
            "handle address space requires a texture or sampler type",
        )
        return
    }

    if address_space != .Storage && has_access {
        report(
            l,
            sym.decl.span,
            "invalid-access-mode",
            "access mode is only valid for the storage address space",
        )
        return
    }
    #partial switch address_space {
    case .Uniform, .Immediate, .Handle:
        access = .Read
    case .Storage:
        if !has_access {
            access = .Read
        }
    case .Private, .Work_Group, .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
        access = .Read_Write
    case .Function:
        report(
            l,
            sym.decl.span,
            "invalid-address-space",
            "module-scope variables cannot use the function address space",
        )
        return
    }

    resource_binding: Maybe(ir.Resource_Binding)
    if g, has_g := group.?; has_g {
        if _, has_b := binding_index.?; !has_b {
            report(
                l,
                sym.decl.span,
                "missing-attribute",
                "missing '@binding' attribute for '@group'",
            )
            return
        }
        resource_binding = ir.Resource_Binding {
            group   = g,
            binding = binding_index.?,
        }
    } else if _, has_b := binding_index.?; has_b {
        report(l, sym.decl.span, "missing-attribute", "missing '@group' attribute for '@binding'")
        return
    }

    needs_binding :=
        address_space == .Uniform || address_space == .Storage || address_space == .Handle
    if needs_binding && resource_binding == nil {
        report(
            l,
            sym.decl.span,
            "missing-binding",
            "resource variable '%s' requires '@group' and '@binding' attributes",
            sym.name,
        )
        return
    }
    if !needs_binding && resource_binding != nil {
        report(
            l,
            sym.decl.span,
            "unexpected-binding",
            "'@group' and '@binding' are not valid for the %s address space",
            ir.address_space_name(address_space),
        )
        return
    }
    if (init != nil || init_expr != nil) &&
       (address_space == .Uniform ||
               address_space == .Storage ||
               address_space == .Handle ||
               address_space == .Immediate ||
               address_space == .Work_Group) {
        report(
            l,
            sym.decl.span,
            "invalid-initializer",
            "the %s address space cannot have an initializer in WGSL",
            ir.address_space_name(address_space),
        )
        return
    }

    #partial switch address_space {
    case .Uniform, .Storage, .Immediate:
        if !type_is_buffer(l, ty) && !type_host_shareable(l, ty) {
            report(
                l,
                sym.decl.span,
                "not-host-shareable",
                "type of '%s' is not host-shareable",
                sym.name,
            )
            return
        }
    case:
    }

    handle := ir.add_global(l.module, ir.Global_Variable {
            name          = sym.name,
            ty            = ty,
            address_space = address_space,
            access        = access,
            binding       = resource_binding,
            init          = init,
            init_expr     = init_expr,
            span          = sym.decl.span,
        })
    sym.global_handle = handle
    sym.ty = ty
    sym.state = 2
}

buffer_view_req_key :: proc(fh: ir.Function_Handle, arg: u32) -> u64 {
    return (u64(u32(fh)) << 32) | u64(arg)
}

buffer_type_const_size :: proc(l: ^Lower, ty: ir.Type_Handle) -> (u64, bool) {
    if ty == INVALID_TYPE || int(ty) >= len(l.module.types) {
        return 0, false
    }
    buf, is_buf := ir.type_get(l.module, ty).inner.(ir.Buffer_Type)
    if !is_buf {
        return 0, false
    }
    cs, is_const := buf.size.(ir.Array_Const)
    if !is_const {
        return 0, false
    }
    return u64(cs.count), true
}

buffer_view_check_requirement :: proc(
    l: ^Lower,
    ptr_expr: ir.Expr_Handle,
    required_end: u64,
    span: d.Span,
) {
    if int(ptr_expr) >= len(l.module.expressions) {
        return
    }
    e := l.module.expressions[int(ptr_expr)]
    #partial switch kind in e.kind {
    case ir.Expr_Global_Reference:
        if int(kind.global) < len(l.module.globals) {
            g := l.module.globals[int(kind.global)]
            if size, ok := buffer_type_const_size(l, g.ty); ok && required_end > size {
                report(
                    l,
                    span,
                    "invalid-argument",
                    "buffer view requires %d bytes, but buffer '%s' is only %d bytes",
                    required_end,
                    g.name,
                    size,
                )
            }
        }
    case ir.Expr_Function_Argument:
        if l.current_function != nil {
            sym := l.current_function
            if int(kind.index) < len(sym.param_types) {
                ptr_info, is_ptr := type_pointer_info(l, sym.param_types[int(kind.index)])
                if is_ptr {
                    if size, ok := buffer_type_const_size(l, ptr_info.base);
                       ok && required_end > size {
                        report(
                            l,
                            span,
                            "invalid-argument",
                            "buffer view requires %d bytes, but buffer parameter is only %d bytes",
                            required_end,
                            size,
                        )
                    }
                }
            }
            key := buffer_view_req_key(sym.function_handle, kind.index)
            old, has_old := l.buffer_view_reqs[key]
            if !has_old || required_end > old {
                l.buffer_view_reqs[key] = required_end
            }
        }
    }
}

@(private = "file")
buffer_view_walk_propagate :: proc(
    l: ^Lower,
    sh: ir.Stmt_Handle,
    caller: ir.Function_Handle,
    changed: ^bool,
) {
    m := l.module
    if int(sh) >= len(m.statements) {
        return
    }
    stmt := ir.statement_get(m, sh)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Call:
        if int(kind.function) >= len(m.functions) {
            return
        }
        for arg, index in kind.args {
            req, has := l.buffer_view_reqs[buffer_view_req_key(kind.function, u32(index))]
            if !has || int(arg) >= len(m.expressions) {
                continue
            }
            e := m.expressions[int(arg)]
            if ea, is_arg := e.kind.(ir.Expr_Function_Argument); is_arg {
                key := buffer_view_req_key(caller, ea.index)
                old, has_old := l.buffer_view_reqs[key]
                if !has_old || req > old {
                    l.buffer_view_reqs[key] = req
                    changed^ = true
                }
            }
        }
    case ir.Stmt_Block:
        for inner in kind.stmts {
            buffer_view_walk_propagate(l, inner, caller, changed)
        }
    case ir.Stmt_If:
        for inner in kind.accept {
            buffer_view_walk_propagate(l, inner, caller, changed)
        }
        for inner in kind.reject {
            buffer_view_walk_propagate(l, inner, caller, changed)
        }
    case ir.Stmt_Switch:
        for c in kind.cases {
            for inner in c.body {
                buffer_view_walk_propagate(l, inner, caller, changed)
            }
        }
    case ir.Stmt_Loop:
        for inner in kind.body {
            buffer_view_walk_propagate(l, inner, caller, changed)
        }
        for inner in kind.continuing {
            buffer_view_walk_propagate(l, inner, caller, changed)
        }
    }
}

@(private = "file")
buffer_view_walk_check :: proc(l: ^Lower, sh: ir.Stmt_Handle) {
    m := l.module
    if int(sh) >= len(m.statements) {
        return
    }
    stmt := ir.statement_get(m, sh)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Call:
        if int(kind.function) >= len(m.functions) {
            return
        }
        for arg, index in kind.args {
            req, has := l.buffer_view_reqs[buffer_view_req_key(kind.function, u32(index))]
            if !has || int(arg) >= len(m.expressions) {
                continue
            }
            e := m.expressions[int(arg)]
            if eg, is_global := e.kind.(ir.Expr_Global_Reference); is_global {
                if int(eg.global) < len(m.globals) {
                    g := m.globals[int(eg.global)]
                    if size, ok := buffer_type_const_size(l, g.ty); ok && req > size {
                        report(
                            l,
                            e.span,
                            "invalid-argument",
                            "buffer view requires %d bytes, but buffer '%s' is only %d bytes",
                            req,
                            g.name,
                            size,
                        )
                    }
                }
            }
        }
    case ir.Stmt_Block:
        for inner in kind.stmts {
            buffer_view_walk_check(l, inner)
        }
    case ir.Stmt_If:
        for inner in kind.accept {
            buffer_view_walk_check(l, inner)
        }
        for inner in kind.reject {
            buffer_view_walk_check(l, inner)
        }
    case ir.Stmt_Switch:
        for c in kind.cases {
            for inner in c.body {
                buffer_view_walk_check(l, inner)
            }
        }
    case ir.Stmt_Loop:
        for inner in kind.body {
            buffer_view_walk_check(l, inner)
        }
        for inner in kind.continuing {
            buffer_view_walk_check(l, inner)
        }
    }
}

validate_buffer_view_calls :: proc(l: ^Lower) {
    for _ in 0 ..< 16 {
        changed := false
        for &fn, fi in l.module.functions {
            for sh in fn.body {
                buffer_view_walk_propagate(l, sh, ir.Function_Handle(fi), &changed)
            }
        }
        if !changed {
            break
        }
    }
    for &fn in l.module.functions {
        for sh in fn.body {
            buffer_view_walk_check(l, sh)
        }
    }
}

check_const_asserts :: proc(l: ^Lower) {
    old_const := l.const_ctx
    old_overrides := l.allow_overrides
    l.const_ctx = true
    l.allow_overrides = false
    defer {
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
    }

    for decl in l.const_asserts {
        dcl := decl.kind.(wgsl.Decl_Const_Assert)
        for attr in decl.attrs {
            report(
                l,
                attr.span,
                "unknown-attribute",
                "unknown attribute '@%s' on const_assert",
                attr.name,
            )
            return
        }
        val, ok := eval_expr(l, dcl.expr)
        if !ok {
            continue
        }
        if !val.is_const {
            report(l, dcl.expr.span, "const-assert", "const_assert expression is not constant")
            continue
        }
        cv := const_of_value(l, &val)
        scalar, is_scalar := cv.(ir.Const_Scalar)
        if !is_scalar {
            report(l, dcl.expr.span, "const-assert", "const_assert expression must be boolean")
            continue
        }
        b, is_bool := scalar.value.(bool)
        if !is_bool {
            report(l, dcl.expr.span, "const-assert", "const_assert expression must be boolean")
            continue
        }
        if !b {
            report(l, dcl.expr.span, "const-assert", "const assertion failed")
        }
    }
}

// -----------------------------------------------------------------------------
// Small helpers shared by the rest of the package
// -----------------------------------------------------------------------------

expr_ident_name :: proc(expr: ^wgsl.Expr) -> (name: string, ok: bool) {
    if ident, is_ident := expr.kind.(wgsl.Expr_Ident); is_ident {
        if len(ident.ident.template_args) == 0 {
            return ident.ident.name, true
        }
    }
    return "", false
}

parse_address_space :: proc(name: string) -> (space: ir.Address_Space, ok: bool) {
    switch name {
    case "function":
        return .Function, true
    case "private":
        return .Private, true
    case "workgroup":
        return .Work_Group, true
    case "uniform":
        return .Uniform, true
    case "storage":
        return .Storage, true
    case "handle":
        return .Handle, true
    case "immediate":
        return .Immediate, true
    case "task_payload":
        return .Task_Payload, true
    case "ray_payload":
        return .Ray_Payload, true
    case "incoming_ray_payload":
        return .Incoming_Ray_Payload, true
    }
    return .Private, false
}

parse_access_mode :: proc(name: string) -> (access: ir.Access_Mode, ok: bool) {
    switch name {
    case "read":
        return .Read, true
    case "write":
        return .Write, true
    case "read_write":
        return .Read_Write, true
    case "atomic":
        return .Atomic, true
    }
    return .Read, false
}

find_attr :: proc(attrs: []wgsl.Attribute, name: string) -> (^wgsl.Attribute, bool) {
    for i in 0 ..< len(attrs) {
        if attrs[i].name == name {
            return &attrs[i], true
        }
    }
    return nil, false
}

// Evaluates a constant u32 attribute argument (for example @group(0)).
eval_attr_u32 :: proc(l: ^Lower, attr: wgsl.Attribute, index: int) -> (value: u32, ok: bool) {
    if index >= len(attr.args) {
        report(l, attr.span, "attribute-argument", "@%s expects an argument", attr.name)
        return 0, false
    }
    old_const := l.const_ctx
    old_overrides := l.allow_overrides
    l.const_ctx = true
    l.allow_overrides = false
    val, eval_ok := eval_expr(l, attr.args[index])
    l.const_ctx = old_const
    l.allow_overrides = old_overrides
    if !eval_ok {
        return 0, false
    }
    if !val.is_const {
        report(
            l,
            attr.args[index].span,
            "not-constant",
            "@%s argument must be constant",
            attr.name,
        )
        return 0, false
    }
    v, v_ok := const_abstract_to_u32(l, &val)
    if !v_ok {
        report(
            l,
            attr.args[index].span,
            "attribute-argument",
            "@%s argument must be a u32 value",
            attr.name,
        )
        return 0, false
    }
    return v, true
}

// Returns the first attribute with the given name and validates that no other
// attributes are present. `context` is used in diagnostics.
check_only_attrs :: proc(l: ^Lower, attrs: []wgsl.Attribute, allowed: []string, ctx_name: string) {
    for attr in attrs {
        found := false
        for name in allowed {
            if attr.name == name {
                found = true
                break
            }
        }
        if !found {
            report(
                l,
                attr.span,
                "unknown-attribute",
                "unknown attribute '@%s' on %s",
                attr.name,
                ctx_name,
            )
        }
    }
}
