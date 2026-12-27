package shader
import "core:fmt"

/*
AST -> IR lowering driver for the WGSL front end.

This file owns the lowering pipeline: module directives and symbol
collection, resolution of module-scope declarations (structs, aliases,
constants, overrides and globals), the pass that validates interprocedural
`buffer` view call requirements, and `const_assert` evaluation. It also
holds the shared `Lower` context, the type interning keys and the small
helpers the other `lower_*.odin` files build on.

Everything allocated while lowering comes from the module arena, so one
`result_destroy` frees the IR, the diagnostics and all intermediate state.
*/

/*
Sentinel handle meaning "no type"; also used for void expressions.
*/
INVALID_TYPE :: Ir_Type_Handle(0xFFFF_FFFF)

/*
Sentinel handle meaning "no expression"; returned by a failed lowering.
*/
INVALID_EXPR :: Ir_Expr_Handle(0xFFFF_FFFF)

/*
Options for `lower`.

Note: lowering has no tunables yet; the struct exists so callers can pass
options once it grows without changing the `lower` signature.
*/
Lower_Options :: struct {}

/*
Result of lowering one parsed translation unit.

`module` owns the arena that backs the IR, the diagnostics and every
intermediate allocation, so `lower_result_destroy` only needs the module
handle.
*/
Lower_Result :: struct {
    module:      ^Ir_Module,
    diagnostics: []Diag_Diagnostic,
}

/*
Releases everything `lower` allocated and resets `result` to zero.

Inputs:

- `result`: Result to destroy. A zero value or a nil module is accepted.
*/
lower_result_destroy :: proc(result: ^Lower_Result) {
    // The module arena owns the diagnostics slice as well, so destroying the
    // module releases everything the result points at.
    if result.module != nil {
        ir_module_destroy(result.module)
    }
    result^ = {}
}

/*
Kind of a module-scope declaration in the symbol table.

Each member maps onto one variant of `Wgsl_Decl` and onto the resolution step
`lower_resolve_module_declarations` runs for it: types (`Struct`, `Alias`),
constants, overrides, module-scope variables (`Global`) and functions.
*/
Lower_Symbol_Kind :: enum u8 {
    Struct,
    Alias,
    Const,
    Ir_Override,
    Global,
    Ir_Function,
}

/*
Bookkeeping for one module-scope declaration.

`state` drives cycle detection: 0 unresolved, 1 resolving, 2 resolved and 3
failed, the last meaning a diagnostic was already reported for the
declaration so later uses stay quiet.
`const_value` keeps the abstract value of a `const` declaration so each use
can convert it in its own context, while `const_handle` points at the
concrete IR constant. The signature and entry point fields are filled in
by the function pass.
*/
Lower_Symbol :: struct {
    kind:            Lower_Symbol_Kind,
    name:            string,
    decl:            ^Wgsl_Decl,
    // 0 unresolved, 1 resolving, 2 resolved, 3 failed
    state:           u8,
    ty:              Ir_Type_Handle,
    const_handle:    Ir_Const_Handle,
    // preserves abstract constants before materialization
    const_value:     Lower_Value,
    override_handle: Ir_Override_Handle,
    global_handle:   Ir_Global_Handle,
    function_handle: Ir_Function_Handle,

    // Function signature / entry point information.
    param_types:             []Ir_Type_Handle,
    param_bindings:          []Maybe(Ir_Io_Binding),
    result_ty:               Ir_Type_Handle,
    has_result:              bool,
    result_binding:          Maybe(Ir_Io_Binding),
    has_stage:               bool,
    stage:                   Ir_Shader_Stage,
    workgroup_size:          [3]u32,
    workgroup_size_exprs:    [3]Maybe(Ir_Expr_Handle),
    has_workgroup_size:      bool,
    subgroup_size:           Maybe(u32),
    subgroup_size_expr:      Maybe(Ir_Expr_Handle),
    early_depth_test:        Maybe(Ir_Early_Depth_Test),
    mesh_output_global:      Maybe(Ir_Global_Handle),
    task_payload_global:     Maybe(Ir_Global_Handle),
    incoming_payload_global: Maybe(Ir_Global_Handle),
    must_use:                bool,
}

/*
Intern key for `vecN<T>`: component count and scalar kind.
*/
Lower_Vector_Key :: struct {
    size:   u8,
    scalar: Ir_Scalar_Kind,
}

/*
Intern key for `matCxR<T>`: column count, row count and scalar kind.
*/
Lower_Matrix_Key :: struct {
    columns: u8,
    rows:    u8,
    scalar:  Ir_Scalar_Kind,
}

/*
Intern key for `ptr<space, T, access>`: pointee, address space and access
mode.
*/
Lower_Pointer_Key :: struct {
    base:   Ir_Type_Handle,
    space:  Ir_Address_Space,
    access: Ir_Access_Mode,
}

/*
Intern key for `array<T, N>`, and also for `buffer<N>` (whose base is
always zeroed, since buffers have no element type).
*/
Lower_Array_Key :: struct {
    base:      Ir_Type_Handle,
    // 0 const, 1 override, 2 dynamic
    size_kind: u8,
    count:     u32,
    override:  Ir_Override_Handle,
}

/*
Intern key for texture types: class, dimension, sampled scalar kind, texel
format and access mode.
*/
Lower_Image_Key :: struct {
    class:     Ir_Image_Class,
    dimension: Ir_Image_Dimension,
    scalar:    Ir_Scalar_Kind,
    format:    Ir_Texel_Format,
    access:    Ir_Access_Mode,
}

/*
Intern key for cooperative matrix types: shape, scalar kind and role.
*/
Lower_Coop_Matrix_Key :: struct {
    columns: u8,
    rows:    u8,
    scalar:  Ir_Scalar_Kind,
    role:    Ir_Cooperative_Role,
}

/*
Intern key for `binding_array<T, N>`: element type and array size.
*/
Lower_Binding_Array_Key :: struct {
    base:      Ir_Type_Handle,
    // 0 const, 1 override, 2 dynamic
    size_kind: u8,
    count:     u32,
    override:  Ir_Override_Handle,
}

/*
State shared by every lowering pass.

The interning caches keep exactly one `Type_Handle` per distinct type
shape, so type identity is handle equality. The expression lowering fields
describe the context a function body is lowered in and are saved and
restored by the statement lowerer around the scopes that change them.
*/
Lower_Context :: struct {
    src:           string,
    unit:          ^Wgsl_Translation_Unit,
    module:        ^Ir_Module,
    diags:         [dynamic]Diag_Diagnostic,
    symbols:       map[string]^Lower_Symbol,
    symbol_order:  [dynamic]^Lower_Symbol,
    const_asserts: [dynamic]^Wgsl_Decl,
    extensions:    map[string]bool,

    // Type interning caches.
    scalar_cache:                    [Ir_Scalar_Kind]Ir_Type_Handle,
    scalar_cache_ok:                 [Ir_Scalar_Kind]bool,
    vector_cache:                    map[Lower_Vector_Key]Ir_Type_Handle,
    matrix_cache:                    map[Lower_Matrix_Key]Ir_Type_Handle,
    atomic_cache:                    [Ir_Scalar_Kind][2]Ir_Type_Handle,
    atomic_cache_ok:                 [Ir_Scalar_Kind][2]bool,
    pointer_cache:                   map[Lower_Pointer_Key]Ir_Type_Handle,
    array_cache:                     map[Lower_Array_Key]Ir_Type_Handle,
    buffer_cache:                    map[Lower_Array_Key]Ir_Type_Handle,
    image_cache:                     map[Lower_Image_Key]Ir_Type_Handle,
    coop_matrix_cache:               map[Lower_Coop_Matrix_Key]Ir_Type_Handle,
    binding_array_cache:             map[Lower_Binding_Array_Key]Ir_Type_Handle,
    acceleration_structure_type:     Ir_Type_Handle,
    has_acceleration_structure_type: bool,
    ray_query_type:                  Ir_Type_Handle,
    has_ray_query_type:              bool,
    hit_object_type:                 Ir_Type_Handle,
    has_hit_object_type:             bool,
    sampler_cache:                   [2]Ir_Type_Handle,
    sampler_cache_ok:                [2]bool,
    // Cache for `__frexp_result_*`, `__modf_result_*` and `__atomic_*` structs.
    predeclared_types:               map[string]Ir_Type_Handle,

    // Expression lowering state.
    // nil outside function bodies
    fn:                         ^Lower_Function_Ctx,
    // function being lowered (for return types)
    current_function:           ^Lower_Symbol,
    // only constant expressions are allowed
    const_ctx:                  bool,
    // overrides may be referenced (override initializers)
    allow_overrides:            bool,
    // True while a module-scope variable initializer is being lowered.
    in_global_init:             bool,
    // >0 while evaluating a guarded short-circuit RHS
    suppress_const_errors:      int,
    derivative_mode:            Ir_Diagnostic_Mode,
    subgroup_mode:              Ir_Diagnostic_Mode,
    synthetic_override_counter: u32,
    // Highest byte extent each `buffer` view call needs, keyed by
    // `buffer_view_req_key` (callee handle, argument index).
    buffer_view_reqs:           map[u64]u64,
}

/*
Lowers a parsed WGSL translation unit to typed IR.

The passes run in dependency order: directives and symbols, declaration types
and values, function signatures, function bodies, then the cross-cutting
buffer view and `const_assert` checks.

Inputs:

- `unit`: Parsed translation unit.
- `src`: Source text the unit was parsed from, kept for diagnostics.
- `options`: Lowering tunables; none exist yet.

Returns:

- The module that owns the IR and the diagnostics slice.

Note: the module arena is installed as `context.allocator` for the whole
lowering pass, so `lower_result_destroy` frees the IR, the diagnostics and
every intermediate allocation in one step.
*/
lower_module :: proc(
    unit: ^Wgsl_Translation_Unit,
    src: string,
    // Lowering tunables; none exist yet, so the parameter only keeps the entry
    // point stable while options are added.
    options := Lower_Options{},
) -> Lower_Result {
    // Every allocation from here on belongs to the module arena, so the IR, the
    // diagnostics and the lowering scratch memory share one lifetime.
    m := ir_module_create(context.allocator)
    old_allocator := context.allocator
    context.allocator = m.allocator
    defer context.allocator = old_allocator

    l: Lower_Context
    l.src = src
    l.unit = unit
    l.module = m
    l.diags.allocator = m.allocator
    l.symbol_order.allocator = m.allocator
    l.const_asserts.allocator = m.allocator
    l.symbols = make(map[string]^Lower_Symbol)
    l.extensions = make(map[string]bool)
    l.vector_cache = make(map[Lower_Vector_Key]Ir_Type_Handle)
    l.matrix_cache = make(map[Lower_Matrix_Key]Ir_Type_Handle)
    l.pointer_cache = make(map[Lower_Pointer_Key]Ir_Type_Handle)
    l.array_cache = make(map[Lower_Array_Key]Ir_Type_Handle)
    l.buffer_cache = make(map[Lower_Array_Key]Ir_Type_Handle)
    l.image_cache = make(map[Lower_Image_Key]Ir_Type_Handle)
    l.coop_matrix_cache = make(map[Lower_Coop_Matrix_Key]Ir_Type_Handle)
    l.binding_array_cache = make(map[Lower_Binding_Array_Key]Ir_Type_Handle)
    l.predeclared_types = make(map[string]Ir_Type_Handle)
    l.buffer_view_reqs = make(map[u64]u64)

    // Passes run in dependency order: symbols and directives, declaration
    // types and values, function signatures, function bodies, then the
    // cross-cutting buffer view and const_assert checks.
    lower_collect_symbols(&l)
    lower_resolve_module_declarations(&l)
    lower_resolve_function_signatures(&l)
    lower_function_bodies(&l)
    lower_validate_buffer_view_calls(&l)
    lower_check_const_asserts(&l)

    return Lower_Result {
        module      = m,
        diagnostics = l.diags[:],
    }
}

/*
Reports one lowering error anchored to `span`.

Inputs:

- `code`: stable diagnostic category, for example "type-mismatch".
- `format`, `args`: `fmt` format string and arguments, formatted into the
  module arena.

Note: while a guarded short-circuit right-hand side is being lowered
(`suppress_const_errors`), constant-evaluation codes are dropped instead
of being reported.
*/
lower_report :: proc(
    l: ^Lower_Context,
    span: Diag_Span,
    code: string,
    format: string,
    args: ..any,
) {
    // Constant-evaluation failures inside a guarded short-circuit right-hand
    // side are expected, so those codes stay silent.
    if l.suppress_const_errors > 0 {
        switch code {
        case "const-eval", "division-by-zero", "out-of-range", "index-out-of-bounds":
            return
        }
    }
    message := fmt.aprintf(format, ..args, allocator = l.module.allocator)
    append(&l.diags, Diag_Diagnostic {
        severity = .Error,
        code     = code,
        span     = span,
        message  = message,
    })
}

/*
Returns true when lowering recorded at least one diagnostic.
*/
lower_has_errors :: proc(l: ^Lower_Context) -> bool {
    // Lowering only records failures, so a non-empty list is always an error.
    return len(l.diags) > 0
}

/*
Records that the module needs `feature`.

Note: the span of the first request is kept so the backend can point at
where the requirement came from.
*/
lower_require_module_feature :: proc(
    l: ^Lower_Context,
    feature: Ir_Extension_Feature,
    span: Diag_Span,
) {
    // Later requests for the same feature are dropped: the first span is the one
    // that points at where the requirement came from.
    if feature not_in l.module.required_features {
        l.module.required_features |= {feature}
        l.module.required_feature_spans[feature] = span
    }
}

/*
Maps a WGSL diagnostic severity name to a `Diagnostic_Mode`.

Returns `.Default` for names that are not "error", "warning", "info" or
"off".
*/
lower_diagnostic_mode_from_name :: proc(name: string) -> Ir_Diagnostic_Mode {
    switch name {
    // Only the four severity names WGSL defines are accepted.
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

/*
Finds `@diagnostic(severity, rule)` in `attrs` for `rule`.

Inputs:

- `attrs`: attributes of a function, statement or compound statement.
- `rule`: diagnostic rule name to look for.

Returns:

- `mode`: severity requested for `rule`.
- `found`: true when a matching attribute was present.

Note: rule names that are not a single identifier never match, because
only the two core rules (`derivative_uniformity` and `subgroup_uniformity`)
are supported.
*/
lower_diagnostic_attr_mode :: proc(
    attrs: []Wgsl_Attribute,
    rule: string,
) -> (
    mode: Ir_Diagnostic_Mode,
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
        sev_name, sev_ok := lower_expr_ident_name(attr.args[0])
        if !sev_ok {
            continue
        }
        return lower_diagnostic_mode_from_name(sev_name), true
    }
    return .Default, false
}

/*
Returns the identifier text of a diagnostic rule argument.

Returns:

- `name`: identifier text when `ok` is true.
- `ok`: false for nil expressions, templated identifiers and member
  accesses.
*/
lower_diagnostic_expr_name :: proc(expr: ^Wgsl_Expr) -> (name: string, ok: bool) {
    if expr == nil {
        return "", false
    }
    ident, is_ident := expr.kind.(Wgsl_Expr_Ident)
    if is_ident && len(ident.ident.template_args) == 0 {
        return ident.ident.name, true
    }
    // Dotted rule names are only compared against the two core rules, which are
    // single identifiers; a member access never matches.
    if _, is_member := expr.kind.(Wgsl_Expr_Member); is_member {
        return "", false
    }
    return "", false
}

/*
Applies the `@diagnostic` attributes in `attrs` to `l`.

Note: the caller saves and restores `l.derivative_mode` and
`l.subgroup_mode` around the scope the attributes cover.
*/
lower_apply_diagnostic_attrs :: proc(l: ^Lower_Context, attrs: []Wgsl_Attribute) {
    // Each rule is applied on its own: an attribute that names one rule leaves
    // the other rule's mode at whatever the enclosing scope set.
    if mode, found := lower_diagnostic_attr_mode(attrs, "derivative_uniformity"); found {
        l.derivative_mode = mode
    }
    if mode, found := lower_diagnostic_attr_mode(attrs, "subgroup_uniformity"); found {
        l.subgroup_mode = mode
    }
}

/*
Returns true when `name` is an extension the directive registry accepts.

Note: probes a throwaway feature set so this stays in sync with the shared
directive registry instead of duplicating the list of supported names.
*/
@(private = "file")
lower_directive_extension_supported :: proc(name: string) -> bool {
    // Probe with a throwaway feature set so this stays in sync with the shared
    // directive registry.
    temp: Features_Features
    return features_apply_directive(&temp, name)
}

/*
Validates module directives and builds the module-scope symbol table.

Inputs:

- `l`: lowering state; `l.unit` is the parsed translation unit.

Note: directives must appear before every declaration and `const_assert`.
A declaration whose name is already taken is reported as a redefinition
and only the first one becomes a symbol.
*/
lower_collect_symbols :: proc(l: ^Lower_Context) {
    // Directives must precede every declaration, so the earliest declaration
    // offset is the cut-off point.
    min_decl_offset: Maybe(u32)
    for decl in l.unit.decls {
        if offset, has := min_decl_offset.?; !has || decl.span.offset < offset {
            min_decl_offset = decl.span.offset
        }
    }

    for directive in l.unit.directives {
        if offset, has := min_decl_offset.?; has && directive.span.offset > offset {
            lower_report(
                l,
                directive.span,
                "invalid-directive-order",
                "module directives must appear before all declarations and const_assert statements",
            )
            continue
        }
        switch directive.kind {
        case .Enable, .Requires:
            if !lower_directive_extension_supported(directive.name) {
                lower_report(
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
            if feature, has_feature := features_directive_extension_feature(directive.name);
               has_feature {
                lower_require_module_feature(l, feature, directive.span)
                if feature == .Subgroup_Size_Control {
                    lower_require_module_feature(l, .Subgroups, directive.span)
                }
            }
        case .Diag_Diagnostic:
            mode := lower_diagnostic_mode_from_name(directive.name)
            if directive.name != "error" &&
               directive.name != "warning" &&
               directive.name != "info" &&
               directive.name != "off" {
                // Parser normally rejects this; keep lowering robust.
                lower_report(
                    l,
                    directive.span,
                    "invalid-severity",
                    "unknown diagnostic severity '%s'",
                    directive.name,
                )
            } else if directive.rule == "derivative_uniformity" {
                if l.module.derivative_uniformity_mode != .Default &&
                   l.module.derivative_uniformity_mode != mode {
                    lower_report(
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
                    lower_report(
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

    // Module-level diagnostic directives are the modes every scope starts from;
    // a function, statement or compound statement may still override them with
    // `@diagnostic` attributes.
    l.derivative_mode = .Error
    if l.module.derivative_uniformity_mode != .Default {
        l.derivative_mode = l.module.derivative_uniformity_mode
    }
    l.subgroup_mode = .Error
    if l.module.subgroup_uniformity_mode != .Default {
        l.subgroup_mode = l.module.subgroup_uniformity_mode
    }

    // Second pass: name every declaration and reject duplicates, keeping the first
    // declaration so later passes have one stable symbol per name.
    for decl in l.unit.decls {
        name: string
        kind: Lower_Symbol_Kind
        switch dcl in decl.kind {
        case Wgsl_Decl_Struct:
            name = dcl.name.name
            kind = .Struct
        case Wgsl_Decl_Type_Alias:
            name = dcl.name.name
            kind = .Alias
        case Wgsl_Decl_Const:
            name = dcl.name.name
            kind = .Const
        case Wgsl_Decl_Override:
            name = dcl.name.name
            kind = .Ir_Override
        case Wgsl_Decl_Var:
            name = dcl.name.name
            kind = .Global
        case Wgsl_Decl_Function:
            name = dcl.name.name
            kind = .Ir_Function
        case Wgsl_Decl_Const_Assert:
            append(&l.const_asserts, decl)
            continue
        }
        if existing, exists := l.symbols[name]; exists {
            lower_report(
                l,
                decl.span,
                "redefinition",
                "redefinition of '%s' (previous declaration at offset %d)",
                name,
                existing.decl.span.offset,
            )
            continue
        }
        sym := new(Lower_Symbol)
        sym^ = Lower_Symbol {
            kind = kind,
            name = name,
            decl = decl,
            ty   = INVALID_TYPE,
        }
        l.symbols[name] = sym
        append(&l.symbol_order, sym)
    }
}

/*
Resolves every module-scope declaration that is not a function.

Note: function signatures are resolved by the separate signature pass so
functions can call each other regardless of declaration order.
*/
lower_resolve_module_declarations :: proc(l: ^Lower_Context) {
    // Declaration order is enough here: forward references between constants,
    // overrides and globals are resolved recursively by each resolver.
    for sym in l.symbol_order {
        #partial switch sym.kind {
        case .Struct, .Alias:
            lower_resolve_symbol_type(l, sym)
        case .Const:
            lower_resolve_const_symbol(l, sym)
        case .Ir_Override:
            lower_resolve_override_symbol(l, sym)
        case .Global:
            lower_resolve_global_symbol(l, sym)
        case .Ir_Function:
        // Signatures are resolved in a second pass so functions can call
        // each other regardless of declaration order.
        }
    }
}

/*
Resolves a `const` declaration to an IR constant.

Inputs:

- `sym`: symbol of the constant to resolve.

Note: the abstract value stays in `sym.const_value` so each use can convert
it in its own context, while the IR constant uses the default concrete
type. A value with no default concrete representation (for example a huge
abstract float) is kept only in the symbol.
*/
lower_resolve_const_symbol :: proc(l: ^Lower_Context, sym: ^Lower_Symbol) {
    // A resolved or already failed symbol needs no work; `state` is 1 only while
    // this symbol is on the resolution stack, which is the cycle case.
    if sym.state == 2 || sym.state == 3 {
        return
    }
    defer {
        // Leaving without reaching `state = 2` means a diagnostic was reported;
        // mark the symbol failed so later uses do not report a bogus cycle.
        if sym.state != 2 {
            sym.state = 3
        }
    }
    if sym.state == 1 {
        lower_report(
            l,
            sym.decl.span,
            "recursive-const",
            "constant '%s' depends on itself",
            sym.name,
        )
        return
    }
    sym.state = 1
    for attr in sym.decl.attrs {
        lower_report(
            l,
            attr.span,
            "unknown-attribute",
            "unknown attribute '@%s' on constant",
            attr.name,
        )
        return
    }
    dcl := sym.decl.kind.(Wgsl_Decl_Const)

    // An explicit type annotation fixes the context the initializer is evaluated
    // in, which is what makes `const K: u32 = 1` concrete.
    target_ty := INVALID_TYPE
    if dcl.ty != nil {
        target_ty = lower_resolve_type_expr(l, dcl.ty)
        if target_ty == INVALID_TYPE {
            return
        }
    }

    // Constants are evaluated as constant expressions, where overrides are not
    // visible, so a `const` can never depend on a pipeline-creation value.
    old_const := l.const_ctx
    old_overrides := l.allow_overrides
    l.const_ctx = true
    l.allow_overrides = false
    val, ok := lower_eval_expr_hint(l, dcl.init, target_ty)
    l.const_ctx = old_const
    l.allow_overrides = old_overrides
    if !ok {
        return
    }
    if !val.is_const {
        lower_report(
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
        val, ok = lower_coerce_value(l, val, target_ty, dcl.init.span)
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
        ir_value, ok = lower_materialize_abstract_default_silent(l, val)
        if !ok {
            if !val.is_const {
                lower_report(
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
        lower_report(l, dcl.init.span, "not-constant", "constant '%s' is not a constant", sym.name)
        return
    }
    // Both forms are kept: `const_value` stays abstract so each use converts it
    // in its own context, while the IR constant holds the default concrete value.
    constant := ir_add_constant(l.module, Ir_Constant {
        name  = sym.name,
        ty    = ir_value.ty.ty,
        value = lower_const_of_value(l, &ir_value),
        span  = sym.decl.span,
    })
    sym.const_handle = constant
    sym.const_value = val
    sym.ty = ir_value.ty.ty
    sym.state = 2
}

/*
Resolves an `override` declaration to an IR override.

Inputs:

- `sym`: symbol of the override to resolve.

Note: the override handle is reserved before the initializer is lowered so
an initializer may reference other overrides, including later ones.
*/
lower_resolve_override_symbol :: proc(l: ^Lower_Context, sym: ^Lower_Symbol) {
    if sym.state == 2 || sym.state == 3 {
        return
    }
    defer {
        // A failed override keeps its reserved handle, but the state keeps later
        // uses from reporting the same problem as a cycle.
        if sym.state != 2 {
            sym.state = 3
        }
    }
    if sym.state == 1 {
        lower_report(
            l,
            sym.decl.span,
            "recursive-override",
            "override '%s' depends on itself",
            sym.name,
        )
        return
    }
    sym.state = 1
    dcl := sym.decl.kind.(Wgsl_Decl_Override)

    // Reserve the handle first so initializers can reference other overrides
    // (including forward references).
    override_handle := ir_add_override(l.module, Ir_Override {
        name = sym.name,
        ty   = INVALID_TYPE,
        span = sym.decl.span,
    })
    sym.override_handle = override_handle

    // `@id` is the only attribute an override accepts, and at most once.
    id: Maybe(u32)
    seen_id := false
    for attr in sym.decl.attrs {
        if attr.name == "id" {
            if seen_id {
                lower_report(l, attr.span, "duplicate-attribute", "duplicate '@id' attribute")
                return
            }
            seen_id = true
            if len(attr.args) != 1 {
                lower_report(l, attr.span, "attribute-argument", "'@id' expects one argument")
                return
            }
            value, ok := lower_eval_attr_u32(l, attr, 0)
            if ok {
                id = value
            } else {
                return
            }
        } else {
            lower_report(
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
        target_ty = lower_resolve_type_expr(l, dcl.ty)
        if target_ty == INVALID_TYPE {
            return
        }
    }

    init_expr: Maybe(Ir_Expr_Handle)
    init_const: Maybe(Ir_Const_Value)
    final_ty := target_ty

    if dcl.init != nil {
        // An override initializer is an override expression: other overrides may
        // be referenced, including ones declared after this one.
        old_const := l.const_ctx
        old_overrides := l.allow_overrides
        l.const_ctx = true
        l.allow_overrides = true
        val, ok := lower_eval_expr_hint(l, dcl.init, target_ty)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if !ok {
            return
        }
        if target_ty != INVALID_TYPE {
            val, ok = lower_coerce_value(l, val, target_ty, dcl.init.span)
            if !ok {
                return
            }
        } else {
            // No type annotation: infer. Abstract values default to i32/f32.
            val, ok = lower_materialize_default(l, val, dcl.init.span)
            if !ok {
                return
            }
            final_ty = val.ty.ty
        }
        expr, expr_ok := lower_ensure_expr(l, &val, dcl.init.span)
        if !expr_ok {
            return
        }
        init_expr = expr
        if val.is_const {
            init_const = lower_const_of_value(l, &val)
        }
    }

    if final_ty == INVALID_TYPE {
        lower_report(
            l,
            sym.decl.span,
            "missing-type",
            "override '%s' requires a type annotation or an initializer",
            sym.name,
        )
        return
    }

    // Fill in the handle that was reserved above now that the type and the
    // initializer are known; references taken earlier keep pointing at this slot.
    l.module.overrides[int(override_handle)] = Ir_Override {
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

/*
Resolves a module-scope `var` declaration to an IR global.

Inputs:

- `sym`: symbol of the variable to resolve.

Note: validates the address space, access mode, binding attributes and
initializer combination before recording the global. Handle types
(textures, samplers, acceleration structures) default to the handle address
space when none was written.
*/
lower_resolve_global_symbol :: proc(l: ^Lower_Context, sym: ^Lower_Symbol) {
    if sym.state == 2 || sym.state == 3 {
        return
    }
    defer {
        // Only a fully validated global reaches `state = 2`; anything else already
        // reported a diagnostic, so later uses must not report a cycle.
        if sym.state != 2 {
            sym.state = 3
        }
    }
    if sym.state == 1 {
        lower_report(
            l,
            sym.decl.span,
            "recursive-global",
            "global '%s' depends on itself",
            sym.name,
        )
        return
    }
    sym.state = 1
    dcl := sym.decl.kind.(Wgsl_Decl_Var)

    // Attributes: @group / @binding.
    group: Maybe(u32)
    binding_index: Maybe(u32)
    for attr in sym.decl.attrs {
        switch attr.name {
        case "group":
            if g, already := group.?; already {
                _ = g
                lower_report(l, attr.span, "duplicate-attribute", "duplicate '@group' attribute")
                return
            }
            if len(attr.args) != 1 {
                lower_report(l, attr.span, "attribute-argument", "'@group' expects one argument")
                return
            }
            if value, ok := lower_eval_attr_u32(l, attr, 0); ok {
                group = value
            } else {
                return
            }
        case "binding":
            if _, already := binding_index.?; already {
                lower_report(l, attr.span, "duplicate-attribute", "duplicate '@binding' attribute")
                return
            }
            if len(attr.args) != 1 {
                lower_report(l, attr.span, "attribute-argument", "'@binding' expects one argument")
                return
            }
            if value, ok := lower_eval_attr_u32(l, attr, 0); ok {
                binding_index = value
            } else {
                return
            }
        case "coherent", "volatile":
        // Memory decorations are not represented in the IR yet.
        case:
            lower_report(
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
    address_space := Ir_Address_Space.Private
    access := Ir_Access_Mode.Read
    has_space := false
    has_access := false
    if len(dcl.template_args) > 0 {
        space_expr := dcl.template_args[0]
        space_name, is_ident := lower_expr_ident_name(space_expr)
        if !is_ident {
            lower_report(l, space_expr.span, "invalid-address-space", "expected address space name")
            return
        }
        space_ok: bool
        address_space, space_ok = lower_parse_address_space(space_name)
        if !space_ok {
            lower_report(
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
            lower_require_module_feature(l, .Mesh_Shader, space_expr.span)
        case .Ray_Payload, .Incoming_Ray_Payload:
            lower_require_module_feature(l, .Ray_Tracing_Pipeline, space_expr.span)
        }
        if len(dcl.template_args) > 2 {
            lower_report(
                l,
                sym.decl.span,
                "invalid-declaration",
                "too many template arguments on 'var'",
            )
            return
        }
        if len(dcl.template_args) == 2 {
            access_expr := dcl.template_args[1]
            access_name, access_is_ident := lower_expr_ident_name(access_expr)
            if !access_is_ident {
                lower_report(
                    l,
                    access_expr.span,
                    "invalid-access-mode",
                    "expected access mode name",
                )
                return
            }
            if lower_access_mode_is_shadowed(l, access_name) {
                lower_report(
                    l,
                    access_expr.span,
                    "invalid-access-mode",
                    "unknown access mode '%s'",
                    access_name,
                )
                return
            }
            access_ok: bool
            access, access_ok = lower_parse_access_mode(access_name)
            if !access_ok {
                lower_report(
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
        ty = lower_resolve_type_expr(l, dcl.ty)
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
    if lower_type_contains_override_array(l, ty) && address_space != .Work_Group {
        lower_report(
            l,
            sym.decl.span,
            "invalid-type",
            "override-sized arrays are only allowed in the workgroup address space",
        )
        return
    }
    if ty != INVALID_TYPE {
        if lower_type_is_pointer(l, ty) {
            lower_report(l, sym.decl.span, "invalid-type", "variables cannot have pointer types")
            return
        }
        if buf, is_buffer := ir_type_get(l.module, ty).inner.(Ir_Buffer_Type); is_buffer {
            #partial switch address_space {
            case .Storage, .Uniform, .Work_Group:
            case:
                lower_report(
                    l,
                    sym.decl.span,
                    "invalid-address-space",
                    "buffer types cannot be declared in the '%s' address space",
                    ir_address_space_name(address_space),
                )
                return
            }
            if address_space != .Storage {
                if _, is_dyn := buf.size.(Ir_Array_Dynamic); is_dyn {
                    lower_report(
                        l,
                        sym.decl.span,
                        "invalid-type",
                        "variables in '%s' address space must have a fixed footprint",
                        ir_address_space_name(address_space),
                    )
                    return
                }
            }
            if _, is_override := buf.size.(Ir_Array_Override);
               is_override && address_space != .Work_Group {
                lower_report(
                    l,
                    sym.decl.span,
                    "invalid-type",
                    "override-sized buffers can only be used in the workgroup address space",
                )
                return
            }
            // Buffer variables are raw memory blocks and cannot have initializers.
            if dcl.init != nil {
                lower_report(
                    l,
                    sym.decl.span,
                    "invalid-initializer",
                    "buffer variables cannot have initializers",
                )
                return
            }
        }
    }

    init: Maybe(Ir_Const_Value)
    init_expr: Maybe(Ir_Expr_Handle)
    if dcl.init != nil {
        old_const := l.const_ctx
        old_overrides := l.allow_overrides
        l.const_ctx = true
        l.allow_overrides = true
        val, ok := lower_eval_expr_hint(l, dcl.init, ty)
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
        if !ok {
            return
        }
        if !val.is_const {
            // Module-scope variable initializers may be override expressions.
            if ty == INVALID_TYPE {
                if val.ty.abstract != .None {
                    materialized, mok := lower_materialize_default(l, val, dcl.init.span)
                    if !mok {
                        return
                    }
                    val = materialized
                }
                ty = val.ty.ty
            } else {
                coerced, cok := lower_coerce_value(l, val, ty, dcl.init.span)
                if !cok {
                    return
                }
                val = coerced
            }
            expr, expr_ok := lower_ensure_expr(l, &val, dcl.init.span)
            if !expr_ok {
                return
            }
            init_expr = expr
        } else {
            if ty == INVALID_TYPE {
                val, ok = lower_materialize_default(l, val, dcl.init.span)
                if !ok {
                    return
                }
                ty = val.ty.ty
            } else {
                val, ok = lower_coerce_value(l, val, ty, dcl.init.span)
                if !ok {
                    return
                }
            }
            init = lower_const_of_value(l, &val)
        }
    } else if ty == INVALID_TYPE {
        lower_report(l, sym.decl.span, "missing-type", "variable '%s' requires a type", sym.name)
        return
    } else if is_handle_type(l, ty) && !has_space {
        address_space = .Handle
    }

    if is_handle_type(l, ty) {
        if !has_space {
            address_space = .Handle
        }
        if address_space != .Handle {
            lower_report(
                l,
                sym.decl.span,
                "invalid-address-space",
                "texture and sampler types require the handle address space",
            )
            return
        }
    } else if address_space == .Handle {
        lower_report(
            l,
            sym.decl.span,
            "invalid-address-space",
            "handle address space requires a texture or sampler type",
        )
        return
    }

    if address_space != .Storage && has_access {
        lower_report(
            l,
            sym.decl.span,
            "invalid-access-mode",
            "access mode is only valid for the storage address space",
        )
        return
    }
    // The resource spaces are read-only, the programmable spaces are read_write,
    // and storage keeps whatever access mode was written.
    #partial switch address_space {
    case .Uniform, .Immediate, .Handle:
        access = .Read
    case .Storage:
        if !has_access {
            access = .Read
        }
    case .Private, .Work_Group, .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
        access = .Read_Write
    case .Ir_Function:
        lower_report(
            l,
            sym.decl.span,
            "invalid-address-space",
            "module-scope variables cannot use the function address space",
        )
        return
    }

    resource_binding: Maybe(Ir_Resource_Binding)
    if g, has_g := group.?; has_g {
        if _, has_b := binding_index.?; !has_b {
            lower_report(
                l,
                sym.decl.span,
                "missing-attribute",
                "missing '@binding' attribute for '@group'",
            )
            return
        }
        resource_binding = Ir_Resource_Binding {
            group   = g,
            binding = binding_index.?,
        }
    } else if _, has_b := binding_index.?; has_b {
        lower_report(
            l,
            sym.decl.span,
            "missing-attribute",
            "missing '@group' attribute for '@binding'",
        )
        return
    }

    // Only the resource spaces are bound through the pipeline layout; `@group` and
    // `@binding` on a private or workgroup variable is a mistake.
    needs_binding :=
        address_space == .Uniform || address_space == .Storage || address_space == .Handle
    if needs_binding && resource_binding == nil {
        lower_report(
            l,
            sym.decl.span,
            "missing-binding",
            "resource variable '%s' requires '@group' and '@binding' attributes",
            sym.name,
        )
        return
    }
    if !needs_binding && resource_binding != nil {
        lower_report(
            l,
            sym.decl.span,
            "unexpected-binding",
            "'@group' and '@binding' are not valid for the %s address space",
            ir_address_space_name(address_space),
        )
        return
    }
    if (init != nil || init_expr != nil) &&
       (address_space == .Uniform ||
               address_space == .Storage ||
               address_space == .Handle ||
               address_space == .Immediate ||
               address_space == .Work_Group) {
        lower_report(
            l,
            sym.decl.span,
            "invalid-initializer",
            "the %s address space cannot have an initializer in WGSL",
            ir_address_space_name(address_space),
        )
        return
    }

    #partial switch address_space {
    case .Uniform, .Storage, .Immediate:
        if !lower_type_is_buffer(l, ty) && !lower_type_host_shareable(l, ty) {
            lower_report(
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

    handle := ir_add_global(l.module, Ir_Global_Variable {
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

/*
Packs a callee function handle and an argument index into one map key.
*/
lower_buffer_view_req_key :: proc(fh: Ir_Function_Handle, arg: u32) -> u64 {
    // The callee handle takes the high half and the argument index the low half,
    // so one map covers every (function, parameter) pair.
    return (u64(u32(fh)) << 32) | u64(arg)
}

/*
Returns the byte size of a `buffer<N>` type with a constant size.

Returns:

- `size`: byte size of the buffer view type.
- `ok`: false when `ty` is not a buffer view or its size is not constant.
*/
lower_buffer_type_const_size :: proc(l: ^Lower_Context, ty: Ir_Type_Handle) -> (u64, bool) {
    if ty == INVALID_TYPE || int(ty) >= len(l.module.types) {
        return 0, false
    }
    // A buffer view keeps its byte size as an array size, so only the
    // constant form has a statically known extent.
    buf, is_buf := ir_type_get(l.module, ty).inner.(Ir_Buffer_Type)
    if !is_buf {
        return 0, false
    }
    cs, is_const := buf.size.(Ir_Array_Const)
    if !is_const {
        return 0, false
    }
    return u64(cs.count), true
}

/*
Checks that a `buffer` view call fits in the buffer it is applied to.

Inputs:

- `ptr_expr`: expression of the buffer or buffer pointer argument.
- `required_end`: byte extent the call needs.
- `span`: source span used for the diagnostic.

Note: when the argument is a function parameter the requirement is recorded
in `buffer_view_reqs` and propagated to every call site by
`lower_validate_buffer_view_calls`, which is what makes the check work
across calls.
*/
lower_buffer_view_check_requirement :: proc(
    l: ^Lower_Context,
    ptr_expr: Ir_Expr_Handle,
    required_end: u64,
    span: Diag_Span,
) {
    // An out-of-range handle means an earlier diagnostic already failed; there
    // is nothing left to check.
    if int(ptr_expr) >= len(l.module.expressions) {
        return
    }
    e := l.module.expressions[int(ptr_expr)]
    #partial switch kind in e.kind {
    // A literal global argument can be checked immediately, because the size of
    // the underlying buffer view type is known here.
    case Ir_Expr_Global_Reference:
        if int(kind.global) < len(l.module.globals) {
            g := l.module.globals[int(kind.global)]
            if size, ok := lower_buffer_type_const_size(l, g.ty); ok && required_end > size {
                lower_report(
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
    // A forwarded parameter is checked at the call sites instead: remember the
    // required extent for this (function, parameter) pair.
    case Ir_Expr_Function_Argument:
        if l.current_function != nil {
            sym := l.current_function
            if int(kind.index) < len(sym.param_types) {
                ptr_info, is_ptr := lower_type_pointer_info(l, sym.param_types[int(kind.index)])
                if is_ptr {
                    if size, ok := lower_buffer_type_const_size(l, ptr_info.base);
                       ok && required_end > size {
                        lower_report(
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
            key := lower_buffer_view_req_key(sym.function_handle, kind.index)
            old, has_old := l.buffer_view_reqs[key]
            if !has_old || required_end > old {
                l.buffer_view_reqs[key] = required_end
            }
        }
    }
}

/*
Propagates buffer view requirements from callees to callers.

Inputs:

- `sh`: statement to walk.
- `caller`: function whose parameters collect the requirements.
- `changed`: set to true when a requirement grew, so the caller knows to run
  another pass.

Note: only requirements that flow through a forwarded parameter travel up
the call chain; direct global arguments are checked separately.
*/
@(private = "file")
lower_buffer_view_walk_propagate :: proc(
    l: ^Lower_Context,
    sh: Ir_Stmt_Handle,
    caller: Ir_Function_Handle,
    changed: ^bool,
) {
    m := l.module
    if int(sh) >= len(m.statements) {
        return
    }
    stmt := ir_statement_get(m, sh)
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Call:
        if int(kind.function) >= len(m.functions) {
            return
        }
        for arg, index in kind.args {
            req, has := l.buffer_view_reqs[lower_buffer_view_req_key(kind.function, u32(index))]
            if !has || int(arg) >= len(m.expressions) {
                continue
            }
            e := m.expressions[int(arg)]
            // The caller forwards one of its own parameters into the callee
            // argument, so its parameter inherits the requirement.
            if ea, is_arg := e.kind.(Ir_Expr_Function_Argument); is_arg {
                key := lower_buffer_view_req_key(caller, ea.index)
                old, has_old := l.buffer_view_reqs[key]
                if !has_old || req > old {
                    l.buffer_view_reqs[key] = req
                    changed^ = true
                }
            }
        }
    // Only calls carry requirements; everything else is walked to reach them.
    case Ir_Stmt_Block:
        for inner in kind.stmts {
            lower_buffer_view_walk_propagate(l, inner, caller, changed)
        }
    case Ir_Stmt_If:
        for inner in kind.accept {
            lower_buffer_view_walk_propagate(l, inner, caller, changed)
        }
        for inner in kind.reject {
            lower_buffer_view_walk_propagate(l, inner, caller, changed)
        }
    case Ir_Stmt_Switch:
        for c in kind.cases {
            for inner in c.body {
                lower_buffer_view_walk_propagate(l, inner, caller, changed)
            }
        }
    case Ir_Stmt_Loop:
        for inner in kind.body {
            lower_buffer_view_walk_propagate(l, inner, caller, changed)
        }
        for inner in kind.continuing {
            lower_buffer_view_walk_propagate(l, inner, caller, changed)
        }
    }
}

/*
Reports buffer view requirements that a direct global argument cannot meet.

Note: forwarded parameters were already checked where the requirement was
first recorded; this walk covers arguments that name a global directly.
*/
@(private = "file")
lower_buffer_view_walk_check :: proc(l: ^Lower_Context, sh: Ir_Stmt_Handle) {
    m := l.module
    if int(sh) >= len(m.statements) {
        return
    }
    stmt := ir_statement_get(m, sh)
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Call:
        if int(kind.function) >= len(m.functions) {
            return
        }
        for arg, index in kind.args {
            req, has := l.buffer_view_reqs[lower_buffer_view_req_key(kind.function, u32(index))]
            if !has || int(arg) >= len(m.expressions) {
                continue
            }
            e := m.expressions[int(arg)]
            // The call site passes the buffer itself, so the required extent must
            // fit in that concrete global.
            if eg, is_global := e.kind.(Ir_Expr_Global_Reference); is_global {
                if int(eg.global) < len(m.globals) {
                    g := m.globals[int(eg.global)]
                    if size, ok := lower_buffer_type_const_size(l, g.ty); ok && req > size {
                        lower_report(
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
    // Only calls carry requirements; everything else is walked to reach them.
    case Ir_Stmt_Block:
        for inner in kind.stmts {
            lower_buffer_view_walk_check(l, inner)
        }
    case Ir_Stmt_If:
        for inner in kind.accept {
            lower_buffer_view_walk_check(l, inner)
        }
        for inner in kind.reject {
            lower_buffer_view_walk_check(l, inner)
        }
    case Ir_Stmt_Switch:
        for c in kind.cases {
            for inner in c.body {
                lower_buffer_view_walk_check(l, inner)
            }
        }
    case Ir_Stmt_Loop:
        for inner in kind.body {
            lower_buffer_view_walk_check(l, inner)
        }
        for inner in kind.continuing {
            lower_buffer_view_walk_check(l, inner)
        }
    }
}

/*
Validates every `buffer` view call against the buffer it is applied to.

Note: requirement propagation runs to a fixed point with a bounded number
of passes, so mutually recursive functions cannot loop forever.
*/
lower_validate_buffer_view_calls :: proc(l: ^Lower_Context) {
    // Requirements only move from callees to callers, so the loop converges;
    // the pass cap keeps malformed input from spinning.
    for _ in 0 ..< 16 {
        changed := false
        for &fn, fi in l.module.functions {
            for sh in fn.body {
                lower_buffer_view_walk_propagate(l, sh, Ir_Function_Handle(fi), &changed)
            }
        }
        if !changed {
            break
        }
    }
    // Requirements are final now, so check the call sites that pass a global.
    for &fn in l.module.functions {
        for sh in fn.body {
            lower_buffer_view_walk_check(l, sh)
        }
    }
}

/*
Evaluates every module-scope `const_assert`.

Note: runs after function bodies so builtin calls inside an assertion can
use the same lowering machinery the bodies use.
*/
lower_check_const_asserts :: proc(l: ^Lower_Context) {
    // Assertions are constant expressions: overrides are not allowed.
    old_const := l.const_ctx
    old_overrides := l.allow_overrides
    l.const_ctx = true
    l.allow_overrides = false
    defer {
        l.const_ctx = old_const
        l.allow_overrides = old_overrides
    }

    for decl in l.const_asserts {
        dcl := decl.kind.(Wgsl_Decl_Const_Assert)
        unknown_attr := false
        for attr in decl.attrs {
            lower_report(
                l,
                attr.span,
                "unknown-attribute",
                "unknown attribute '@%s' on const_assert",
                attr.name,
            )
            unknown_attr = true
            break
        }
        if unknown_attr {
            // Skip only the offending assertion so the remaining ones are still
            // evaluated and can report their own failures.
            continue
        }
        val, ok := lower_eval_expr(l, dcl.expr)
        if !ok {
            continue
        }
        if !val.is_const {
            lower_report(
                l,
                dcl.expr.span,
                "const-assert",
                "const_assert expression is not constant",
            )
            continue
        }
        // The result must be a boolean scalar; anything else is malformed. A
        // failing assertion is reported once and the remaining ones still run.
        cv := lower_const_of_value(l, &val)
        scalar, is_scalar := cv.(Ir_Const_Scalar)
        if !is_scalar {
            lower_report(
                l,
                dcl.expr.span,
                "const-assert",
                "const_assert expression must be boolean",
            )
            continue
        }
        b, is_bool := scalar.value.(bool)
        if !is_bool {
            lower_report(
                l,
                dcl.expr.span,
                "const-assert",
                "const_assert expression must be boolean",
            )
            continue
        }
        if !b {
            lower_report(l, dcl.expr.span, "const-assert", "const assertion failed")
        }
    }
}

/*
Returns the name of a plain identifier expression.

Returns:

- `name`: identifier text when `ok` is true.
- `ok`: false for non-identifiers and identifiers with template arguments.
*/
lower_expr_ident_name :: proc(expr: ^Wgsl_Expr) -> (name: string, ok: bool) {
    // A templated identifier is not a plain name, so it reports `ok = false`.
    if ident, is_ident := expr.kind.(Wgsl_Expr_Ident); is_ident {
        if len(ident.ident.template_args) == 0 {
            return ident.ident.name, true
        }
    }
    return "", false
}

/*
Maps a WGSL address space name to an `Address_Space`.

Returns `.Private` and false when the name is not a known address space.
*/
lower_parse_address_space :: proc(name: string) -> (space: Ir_Address_Space, ok: bool) {
    // Address space names are contextual keywords; enabling the feature they
    // imply (mesh, ray tracing) is checked by the callers that have a span.
    switch name {
    case "function":
        return .Ir_Function, true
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

/*
Maps a WGSL access mode name to an `Access_Mode`.

Returns `.Read` and false when the name is not a known access mode.
*/
lower_parse_access_mode :: proc(name: string) -> (access: Ir_Access_Mode, ok: bool) {
    // Access mode names are contextual keywords too; callers reject shadowed ones.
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

/*
Returns the first attribute named `name`.

Returns:

- pointer into `attrs`, or nil when no attribute matches.
- `ok`: whether a matching attribute was found.
*/
lower_find_attr :: proc(attrs: []Wgsl_Attribute, name: string) -> (^Wgsl_Attribute, bool) {
    // The result points into `attrs`, so the caller must not grow the slice while
    // it still holds the attribute.
    for i in 0 ..< len(attrs) {
        if attrs[i].name == name {
            return &attrs[i], true
        }
    }
    return nil, false
}

/*
Evaluates a constant u32 attribute argument (for example @group(0)).
*/
lower_eval_attr_u32 :: proc(
    l: ^Lower_Context,
    attr: Wgsl_Attribute,
    index: int,
) -> (
    value: u32,
    ok: bool,
) {
    // A missing argument is reported here so callers only handle one failure
    // path.
    if index >= len(attr.args) {
        lower_report(l, attr.span, "attribute-argument", "@%s expects an argument", attr.name)
        return 0, false
    }
    old_const := l.const_ctx
    old_overrides := l.allow_overrides
    l.const_ctx = true
    l.allow_overrides = false
    val, eval_ok := lower_eval_expr(l, attr.args[index])
    l.const_ctx = old_const
    l.allow_overrides = old_overrides
    if !eval_ok {
        return 0, false
    }
    if !val.is_const {
        lower_report(
            l,
            attr.args[index].span,
            "not-constant",
            "@%s argument must be constant",
            attr.name,
        )
        return 0, false
    }
    // Attribute arguments are integers; anything that cannot become a u32 is
    // rejected with the attribute name in the message.
    v, v_ok := lower_const_abstract_to_u32(l, &val)
    if !v_ok {
        lower_report(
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

/*
Reports every attribute in `attrs` that is not listed in `allowed`.

Inputs:

- `allowed`: attribute names the declaration accepts.
- `ctx_name`: declaration kind used in the diagnostic, for example "function".

Note: valid attributes are ignored here; the caller still parses their values.
*/
lower_check_only_attrs :: proc(
    l: ^Lower_Context,
    attrs: []Wgsl_Attribute,
    allowed: []string,
    ctx_name: string,
) {
    // Any attribute outside `allowed` is reported with `ctx_name` so the message
    // names the declaration kind it appeared on.
    for attr in attrs {
        found := false
        for name in allowed {
            if attr.name == name {
                found = true
                break
            }
        }
        if !found {
            lower_report(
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
