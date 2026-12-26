package shader

/*
Structural equivalence between two IR modules, independent of arena handle
numbering. Used by round-trip tests and tooling that must decide whether two
lowerings produced the same program.

Everything here is private to this file: callers only use
`ir_modules_equivalent`. Both modules are compared side by side, so every handle
from `a` is only ever compared with a handle from `b`.
*/

/*
Comparison state threaded through the equivalence helpers: the module pair, the
memo tables and the functions whose locals are currently being compared.
*/
@(private = "file")
Ir_Equiv :: struct {
    // Left-hand module.
    a:         ^Ir_Module,
    // Right-hand module.
    b:         ^Ir_Module,
    // Type pairs already decided, keyed by `ir_pair_key`.
    type_memo: map[u64]bool,
    // Expression pairs decided for the current function pair.
    expr_memo: map[u64]bool,
    // Function whose locals the left-hand expressions refer to.
    fa:        ^Ir_Function,
    // Function whose locals the right-hand expressions refer to.
    fb:        ^Ir_Function,
}

/*
Packs a pair of handles into the key used by the memo tables.

Inputs:

- `x`: handle from the left module.
- `y`: handle from the right module.

Returns:

- `x` in the high 32 bits and `y` in the low 32 bits.
*/
@(private = "file")
ir_pair_key :: proc(x, y: u32) -> u64 {
    // Pack the pair into one map key so memo lookups avoid a nested allocation.
    return (u64(x) << 32) | u64(y)
}

/*
Structural equivalence of two IR modules, independent of handle numbering.

Inputs:

- `a`, `b`: modules to compare; either may be empty or `nil`.

Returns:

- True when both modules declare the same named constants, overrides, globals,
  entry points and functions with equivalent types, values and bodies. Two `nil`
  modules are equivalent and a `nil` module matches nothing else.

Note:

- Anonymous constants are compared where they are used, and callees are matched
  by name, so a module is equivalent to any re-lowered copy of the same source.
- Spans, diagnostic modes, the recorded feature set and the validation metadata
  on a function (`evaluated_exprs`, `referenced_globals`,
  `stage_requirements`) are not compared.
- Entry point subgroup sizes (`subgroup_size`, `subgroup_size_expr`) are not
  compared; nothing needs the stricter answer today.
*/
ir_modules_equivalent :: proc(a, b: ^Ir_Module) -> bool {
    // A missing module has no declarations to walk, so it only matches another
    // missing one.
    if a == nil || b == nil {
        return a == b
    }
    e := Ir_Equiv {
        a = a,
        b = b,
    }
    e.type_memo = make(map[u64]bool)
    e.expr_memo = make(map[u64]bool)
    defer {
        delete(e.type_memo)
        delete(e.expr_memo)
    }

    // Named constants (anonymous constants are compared where they are used).
    named_a := 0
    named_b := 0
    for ca in a.constants {
        if len(ca.name) > 0 {
            named_a += 1
            found := false
            for cb in b.constants {
                if cb.name == ca.name {
                    found = true
                    if !ir_type_equiv(&e, ca.ty, cb.ty) ||
                       !ir_const_value_equiv(&e, ca.value, cb.value) {
                        return false
                    }
                    break
                }
            }
            if !found {
                return false
            }
        }
    }
    for cb in b.constants {
        if len(cb.name) > 0 {
            named_b += 1
        }
    }
    if named_a != named_b {
        return false
    }

    if len(a.overrides) != len(b.overrides) {
        return false
    }
    for oa, i in a.overrides {
        ob := b.overrides[i]
        if oa.name != ob.name || !ir_type_equiv(&e, oa.ty, ob.ty) {
            return false
        }
        id_a, has_a := oa.id.?
        id_b, has_b := ob.id.?
        if has_a != has_b || (has_a && id_a != id_b) {
            return false
        }
        init_a, has_init_a := oa.init_expr.?
        init_b, has_init_b := ob.init_expr.?
        if has_init_a != has_init_b {
            return false
        }
        if has_init_a && !ir_expr_equiv(&e, init_a, init_b) {
            return false
        }
        ic_a, has_ic_a := oa.init_const.?
        ic_b, has_ic_b := ob.init_const.?
        if has_ic_a != has_ic_b {
            return false
        }
        if has_ic_a && !ir_const_value_equiv(&e, ic_a, ic_b) {
            return false
        }
    }

    if len(a.globals) != len(b.globals) {
        return false
    }
    for ga, i in a.globals {
        gb := b.globals[i]
        if ga.name != gb.name ||
           ga.address_space != gb.address_space ||
           ga.access != gb.access ||
           !ir_type_equiv(&e, ga.ty, gb.ty) {
            return false
        }
        if !ir_resource_binding_equiv(ga.binding, gb.binding) {
            return false
        }
        gi_a, has_gi_a := ga.init.?
        gi_b, has_gi_b := gb.init.?
        if has_gi_a != has_gi_b {
            return false
        }
        if has_gi_a && !ir_const_value_equiv(&e, gi_a, gi_b) {
            return false
        }
        gie_a, has_gie_a := ga.init_expr.?
        gie_b, has_gie_b := gb.init_expr.?
        if has_gie_a != has_gie_b {
            return false
        }
        if has_gie_a && !ir_expr_equiv(&e, gie_a, gie_b) {
            return false
        }
    }

    if len(a.entry_points) != len(b.entry_points) {
        return false
    }
    for ep_a, i in a.entry_points {
        ep_b := b.entry_points[i]
        if ep_a.name != ep_b.name ||
           ep_a.stage != ep_b.stage ||
           ep_a.workgroup_size != ep_b.workgroup_size {
            return false
        }
        for dim in 0 ..< 3 {
            we_a, has_we_a := ep_a.workgroup_size_exprs[dim].?
            we_b, has_we_b := ep_b.workgroup_size_exprs[dim].?
            if has_we_a != has_we_b {
                return false
            }
            if has_we_a && !ir_expr_equiv(&e, we_a, we_b) {
                return false
            }
        }
        if int(ep_a.function) >= len(a.functions) || int(ep_b.function) >= len(b.functions) {
            return false
        }
        if a.functions[int(ep_a.function)].name != b.functions[int(ep_b.function)].name {
            return false
        }
        ea, has_ea := ep_a.early_depth_test.?
        eb, has_eb := ep_b.early_depth_test.?
        if has_ea != has_eb {
            return false
        }
        if has_ea {
            if ea.force != eb.force {
                return false
            }
            ca, has_ca := ea.conservative.?
            cb, has_cb := eb.conservative.?
            if has_ca != has_cb || (has_ca && ca != cb) {
                return false
            }
        }
        if !ir_optional_global_equiv(&e, ep_a.mesh_output, ep_b.mesh_output) ||
           !ir_optional_global_equiv(&e, ep_a.task_payload, ep_b.task_payload) ||
           !ir_optional_global_equiv(&e, ep_a.incoming_payload, ep_b.incoming_payload) {
            return false
        }
    }

    if len(a.functions) != len(b.functions) {
        return false
    }
    for &fa, i in a.functions {
        fb := b.functions[i]
        if !ir_function_equiv(&e, &fa, &fb) {
            return false
        }
    }
    return true
}

/*
Compares two optional global handles by the name of the global they name.

Inputs:

- `e`: comparison state.
- `a`, `b`: optional global handles.

Returns:

- True when both are absent, or both name globals with the same name inside
  their own module.
*/
@(private = "file")
ir_optional_global_equiv :: proc(e: ^Ir_Equiv, a, b: Maybe(Ir_Global_Handle)) -> bool {
    // A global handle only means something through its module, so compare names.
    va, has_a := a.?
    vb, has_b := b.?
    if has_a != has_b {
        return false
    }
    if !has_a {
        return true
    }
    if int(va) >= len(e.a.globals) || int(vb) >= len(e.b.globals) {
        return false
    }
    return e.a.globals[int(va)].name == e.b.globals[int(vb)].name
}

/*
Compares the IO bindings of two arguments, results or struct members.

Inputs:

- `a`, `b`: optional IO bindings.

Returns:

- True when both are absent, or both describe the same binding: builtin,
  invariance and depth mode for builtins; location, interpolation, invariance,
  blend source and per-primitive flag for locations.
*/
@(private = "file")
ir_io_binding_equiv :: proc(a, b: Maybe(Ir_Io_Binding)) -> bool {
    va, has_a := a.?
    vb, has_b := b.?
    if has_a != has_b {
        return false
    }
    if !has_a {
        return true
    }
    // Builtins and locations carry disjoint attribute sets, so the active
    // member decides which attributes have to match.
    switch x in va {
    case Ir_Io_Builtin:
        y, ok := vb.(Ir_Io_Builtin)
        return(
            ok &&
            x.builtin == y.builtin &&
            x.invariant == y.invariant &&
            x.depth_mode == y.depth_mode \
        )
    case Ir_Io_Location:
        y, ok := vb.(Ir_Io_Location)
        if !ok ||
           x.location != y.location ||
           x.invariant != y.invariant ||
           x.per_primitive != y.per_primitive {
            return false
        }
        ba, has_ba := x.blend_src.?
        bb, has_bb := y.blend_src.?
        if has_ba != has_bb || (has_ba && ba != bb) {
            return false
        }
        ia, has_ia := x.interpolation.?
        ib, has_ib := y.interpolation.?
        if has_ia != has_ib {
            return false
        }
        if has_ia {
            if ia.type != ib.type || ia.sampling != ib.sampling {
                return false
            }
        }
        return true
    }
    return false
}

/*
Compares two optional `@group`/`@binding` pairs.

Inputs:

- `a`, `b`: optional resource bindings.

Returns:

- True when both are absent, or both carry the same group and binding indices.
*/
@(private = "file")
ir_resource_binding_equiv :: proc(a, b: Maybe(Ir_Resource_Binding)) -> bool {
    // Group and binding both have to match, not just the presence of a binding.
    va, has_a := a.?
    vb, has_b := b.?
    if has_a != has_b {
        return false
    }
    if !has_a {
        return true
    }
    return va.group == vb.group && va.binding == vb.binding
}

/*
Compares two types structurally, memoising every pair it has decided.

Inputs:

- `e`: comparison state holding the memo table.
- `a`, `b`: type handles from `e.a` and `e.b`.

Returns:

- True when both types have the same kind and payload: stride and element count
  for arrays, size, alignment and members for structs, and the referenced
  declaration name for override-sized arrays and binding arrays.

Note:

- A pair is recorded as equal before recursing, so self-referential struct
  types terminate; the verdict then overwrites the optimistic entry.
*/
@(private = "file")
ir_type_equiv :: proc(e: ^Ir_Equiv, a, b: Ir_Type_Handle) -> bool {
    key := ir_pair_key(u32(a), u32(b))
    if known, ok := e.type_memo[key]; ok {
        return known
    }
    // Record the pair as equal before recursing: self-referential struct types
    // can only be compared coinductively. The verdict below overwrites this.
    e.type_memo[key] = true
    ta := ir_type_get(e.a, a)
    tb := ir_type_get(e.b, b)
    result := false
    switch ia in ta.inner {
    case Ir_Scalar_Type:
        if ib, ok := tb.inner.(Ir_Scalar_Type); ok {
            result = ia.kind == ib.kind
        }
    case Ir_Vector_Type:
        if ib, ok := tb.inner.(Ir_Vector_Type); ok {
            result = ia.size == ib.size && ia.scalar == ib.scalar
        }
    case Ir_Matrix_Type:
        if ib, ok := tb.inner.(Ir_Matrix_Type); ok {
            result = ia.columns == ib.columns && ia.rows == ib.rows && ia.scalar == ib.scalar
        }
    case Ir_Atomic_Type:
        if ib, ok := tb.inner.(Ir_Atomic_Type); ok {
            result = ia.scalar == ib.scalar && ia.vector_size == ib.vector_size
        }
    case Ir_Pointer_Type:
        if ib, ok := tb.inner.(Ir_Pointer_Type); ok {
            result =
                ia.address_space == ib.address_space &&
                ia.access == ib.access &&
                ir_type_equiv(e, ia.base, ib.base)
        }
    case Ir_Array_Type:
        if ib, ok := tb.inner.(Ir_Array_Type); ok {
            result = ia.stride == ib.stride && ir_type_equiv(e, ia.base, ib.base)
            if result {
                sa := ia.size
                sb := ib.size
                switch x in sa {
                case Ir_Array_Const:
                    y, ok2 := sb.(Ir_Array_Const)
                    result = ok2 && x.count == y.count
                case Ir_Array_Override:
                    y, ok2 := sb.(Ir_Array_Override)
                    result =
                        ok2 &&
                        int(x.handle) < len(e.a.overrides) &&
                        int(y.handle) < len(e.b.overrides) &&
                        e.a.overrides[int(x.handle)].name == e.b.overrides[int(y.handle)].name
                case Ir_Array_Dynamic:
                    _, ok2 := sb.(Ir_Array_Dynamic)
                    result = ok2
                }
            }
        }
    case Ir_Struct_Type:
        if ib, ok := tb.inner.(Ir_Struct_Type); ok {
            result =
                ia.name == ib.name &&
                ia.size == ib.size &&
                ia.alignment == ib.alignment &&
                len(ia.members) == len(ib.members)
            if result {
                // Members are compared in declaration order: a struct with the
                // same fields in another order is a different type.
                for ia_member, i in ia.members {
                    ib_member := ib.members[i]
                    if ia_member.name != ib_member.name ||
                       ia_member.offset != ib_member.offset ||
                       !ir_io_binding_equiv(ia_member.binding, ib_member.binding) ||
                       !ir_type_equiv(e, ia_member.ty, ib_member.ty) {
                        result = false
                        break
                    }
                }
            }
        }
    case Ir_Image_Type:
        if ib, ok := tb.inner.(Ir_Image_Type); ok {
            result =
                ia.class == ib.class &&
                ia.dimension == ib.dimension &&
                ia.scalar == ib.scalar &&
                ia.format == ib.format &&
                ia.access == ib.access
        }
    case Ir_Sampler_Type:
        if ib, ok := tb.inner.(Ir_Sampler_Type); ok {
            result = ia.comparison == ib.comparison
        }
    case Ir_Cooperative_Matrix_Type:
        if ib, ok := tb.inner.(Ir_Cooperative_Matrix_Type); ok {
            result =
                ia.columns == ib.columns &&
                ia.rows == ib.rows &&
                ia.scalar == ib.scalar &&
                ia.role == ib.role
        }
    case Ir_Acceleration_Structure_Type:
        _, result = tb.inner.(Ir_Acceleration_Structure_Type)
    case Ir_Ray_Query_Type:
        _, result = tb.inner.(Ir_Ray_Query_Type)
    case Ir_Hit_Object_Type:
        _, result = tb.inner.(Ir_Hit_Object_Type)
    case Ir_Buffer_Type:
        if ib, ok := tb.inner.(Ir_Buffer_Type); ok {
            result = true
            switch x in ia.size {
            case Ir_Array_Const:
                y, ok2 := ib.size.(Ir_Array_Const)
                result = ok2 && x.count == y.count
            case Ir_Array_Override:
                y, ok2 := ib.size.(Ir_Array_Override)
                result =
                    ok2 &&
                    int(x.handle) < len(e.a.overrides) &&
                    int(y.handle) < len(e.b.overrides) &&
                    e.a.overrides[int(x.handle)].name == e.b.overrides[int(y.handle)].name
            case Ir_Array_Dynamic:
                _, ok2 := ib.size.(Ir_Array_Dynamic)
                result = ok2
            }
        }
    case Ir_Binding_Array_Type:
        if ib, ok := tb.inner.(Ir_Binding_Array_Type); ok {
            result = ir_type_equiv(e, ia.base, ib.base)
            if result {
                switch x in ia.size {
                case Ir_Array_Const:
                    y, ok2 := ib.size.(Ir_Array_Const)
                    result = ok2 && x.count == y.count
                case Ir_Array_Override:
                    y, ok2 := ib.size.(Ir_Array_Override)
                    result =
                        ok2 &&
                        int(x.handle) < len(e.a.overrides) &&
                        int(y.handle) < len(e.b.overrides) &&
                        e.a.overrides[int(x.handle)].name == e.b.overrides[int(y.handle)].name
                case Ir_Array_Dynamic:
                    _, ok2 := ib.size.(Ir_Array_Dynamic)
                    result = ok2
                }
            }
        }
    }
    // Publish the verdict, replacing the optimistic entry made on entry.
    e.type_memo[key] = result
    return result
}

/*
Compares two scalar constant values, including which variant they hold.

Inputs:

- `a`, `b`: scalar values.

Returns:

- True when both hold the same variant with equal payloads. NaN payloads of the
  same float kind compare equal, so a module stays equivalent to a copy of
  itself.
*/
@(private = "file")
ir_scalar_value_equiv :: proc(a, b: Ir_Scalar_Value) -> bool {
    // The variant is part of the value: `1i32` and `1u32` are not equivalent.
    switch x in a {
    case bool:
        y, ok := b.(bool)
        return ok && x == y
    case i32:
        y, ok := b.(i32)
        return ok && x == y
    case u32:
        y, ok := b.(u32)
        return ok && x == y
    case i64:
        y, ok := b.(i64)
        return ok && x == y
    case u64:
        y, ok := b.(u64)
        return ok && x == y
    case f32:
        y, ok := b.(f32)
        if !ok {
            return false
        }
        if x != x && y != y {
            return true
        }
        return x == y
    case f16:
        y, ok := b.(f16)
        if !ok {
            return false
        }
        if x != x && y != y {
            return true
        }
        return x == y
    case f64:
        y, ok := b.(f64)
        if !ok {
            return false
        }
        if x != x && y != y {
            return true
        }
        return x == y
    }
    return false
}

/*
Compares two constant values recursively.

Inputs:

- `e`: comparison state; only forwarded to nested components.
- `a`, `b`: constant values.

Returns:

- True when both are zero, both are equal scalars, or both are composites with
  the same number of equivalent components.
*/
@(private = "file")
ir_const_value_equiv :: proc(e: ^Ir_Equiv, a, b: Ir_Const_Value) -> bool {
    _ = e
    // Composites are compared component by component in construction order.
    switch x in a {
    case Ir_Const_Zero:
        _, ok := b.(Ir_Const_Zero)
        return ok
    case Ir_Const_Scalar:
        y, ok := b.(Ir_Const_Scalar)
        return ok && ir_scalar_value_equiv(x.value, y.value)
    case Ir_Const_Composite:
        y, ok := b.(Ir_Const_Composite)
        if !ok || len(x.components) != len(y.components) {
            return false
        }
        for comp, i in x.components {
            if !ir_const_value_equiv(e, comp, y.components[i]) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Compares two functions: signature, locals and body statements.

Inputs:

- `e`: comparison state; the current function pair is installed for the body
  comparison so `Ir_Expr_Local_Variable` can map handles to local indices.
- `fa`, `fb`: functions from `e.a` and `e.b`.

Returns:

- True when names, argument names/types/bindings, result type/binding, local
  types and every body statement match.

Note:

- Local names are not part of the IR, so locals are matched by type only.
*/
@(private = "file")
ir_function_equiv :: proc(e: ^Ir_Equiv, fa, fb: ^Ir_Function) -> bool {
    // Signatures (and the local table) are compared before walking the body.
    if fa.name != fb.name || len(fa.arguments) != len(fb.arguments) {
        return false
    }
    for arg_a, i in fa.arguments {
        arg_b := fb.arguments[i]
        if arg_a.name != arg_b.name ||
           !ir_type_equiv(e, arg_a.ty, arg_b.ty) ||
           !ir_io_binding_equiv(arg_a.binding, arg_b.binding) {
            return false
        }
    }
    ra, has_ra := fa.result.?
    rb, has_rb := fb.result.?
    if has_ra != has_rb {
        return false
    }
    if has_ra && (!ir_type_equiv(e, ra.ty, rb.ty) || !ir_io_binding_equiv(ra.binding, rb.binding)) {
        return false
    }
    if len(fa.locals) != len(fb.locals) {
        return false
    }
    // Locals carry no names in the IR, so only their types are compared. A
    // handle that does not resolve means the module and the function disagree,
    // which no pair of equivalent modules can do.
    for local_a, i in fa.locals {
        local_b := fb.locals[i]
        if int(local_a) >= len(e.a.locals) || int(local_b) >= len(e.b.locals) {
            return false
        }
        va := e.a.locals[int(local_a)]
        vb := e.b.locals[int(local_b)]
        if !ir_type_equiv(e, va.ty, vb.ty) {
            return false
        }
    }

    old_fa := e.fa
    old_fb := e.fb
    e.fa = fa
    e.fb = fb
    defer {
        e.fa = old_fa
        e.fb = old_fb
    }
    // Expression equivalence depends on the function pair in `e` because locals
    // are matched by position, so results memoised under another pair must not be
    // reused. Clearing keeps the memo valid for this body only.
    clear(&e.expr_memo)
    return ir_stmt_list_equiv(e, fa.body, fb.body)
}

/*
Position of a local handle inside a function's local list.

Inputs:

- `fn`: function whose locals are searched; `nil` yields -1.
- `handle`: local handle to look up.

Returns:

- The index of `handle` in `fn.locals`, or -1 when it is absent. A `nil`
  function means "outside any function", which never matches.
*/
@(private = "file")
ir_local_index :: proc(fn: ^Ir_Function, handle: Ir_Local_Handle) -> int {
    // Local handles are module-wide, so the index has to come from the function
    // that owns them.
    if fn == nil {
        return -1
    }
    for local, i in fn.locals {
        if local == handle {
            return i
        }
    }
    return -1
}

/*
Compares two statement lists element by element.

Inputs:

- `e`: comparison state.
- `a`, `b`: statement handle slices.

Returns:

- True when both lists have the same length and equivalent statements.
*/
@(private = "file")
ir_stmt_list_equiv :: proc(e: ^Ir_Equiv, a, b: []Ir_Stmt_Handle) -> bool {
    // No statement is ever elided from a lowered body, so lengths must match.
    if len(a) != len(b) {
        return false
    }
    for i in 0 ..< len(a) {
        if !ir_stmt_equiv(e, a[i], b[i]) {
            return false
        }
    }
    return true
}

/*
Compares two statements of any kind.

Inputs:

- `e`: comparison state.
- `ha`, `hb`: statement handles from `e.a` and `e.b`.

Returns:

- True when both statements are the same kind and every operand is equivalent.
  Callees are matched by name and placement results by their expression type.

Note:

- The statement handles themselves are trusted to come from the two modules
  being compared. A placement result or local handle that points past the end of
  its module's table fails the match instead of indexing out of bounds.
*/
@(private = "file")
ir_stmt_equiv :: proc(e: ^Ir_Equiv, ha, hb: Ir_Stmt_Handle) -> bool {
    sa := &e.a.statements[int(ha)]
    sb := &e.b.statements[int(hb)]
    // Only statements of the same kind can be equivalent; each case below then
    // compares the operands that kind actually carries.
    switch ka in sa.kind {
    case Ir_Stmt_Store:
        kb, ok := sb.kind.(Ir_Stmt_Store)
        return(
            ok &&
            ir_expr_equiv(e, ka.pointer, kb.pointer) &&
            ir_expr_equiv(e, ka.value, kb.value) \
        )
    case Ir_Stmt_Block:
        kb, ok := sb.kind.(Ir_Stmt_Block)
        return ok && ir_stmt_list_equiv(e, ka.stmts, kb.stmts)
    case Ir_Stmt_If:
        kb, ok := sb.kind.(Ir_Stmt_If)
        return(
            ok &&
            ir_expr_equiv(e, ka.condition, kb.condition) &&
            ir_stmt_list_equiv(e, ka.accept, kb.accept) &&
            ir_stmt_list_equiv(e, ka.reject, kb.reject) \
        )
    case Ir_Stmt_Switch:
        kb, ok := sb.kind.(Ir_Stmt_Switch)
        if !ok || !ir_expr_equiv(e, ka.selector, kb.selector) || len(ka.cases) != len(kb.cases) {
            return false
        }
        for case_a, i in ka.cases {
            case_b := kb.cases[i]
            if case_a.is_default != case_b.is_default ||
               len(case_a.selectors) != len(case_b.selectors) {
                return false
            }
            for sel_a, j in case_a.selectors {
                if !ir_expr_equiv(e, sel_a.value, case_b.selectors[j].value) {
                    return false
                }
            }
            if !ir_stmt_list_equiv(e, case_a.body, case_b.body) {
                return false
            }
        }
        return true
    case Ir_Stmt_Loop:
        kb, ok := sb.kind.(Ir_Stmt_Loop)
        if !ok ||
           !ir_stmt_list_equiv(e, ka.body, kb.body) ||
           !ir_stmt_list_equiv(e, ka.continuing, kb.continuing) {
            return false
        }
        ba, has_ba := ka.break_if.?
        bb, has_bb := kb.break_if.?
        if has_ba != has_bb {
            return false
        }
        if has_ba && !ir_expr_equiv(e, ba, bb) {
            return false
        }
        return true
    case Ir_Stmt_Return:
        kb, ok := sb.kind.(Ir_Stmt_Return)
        if !ok {
            return false
        }
        va, has_va := ka.value.?
        vb, has_vb := kb.value.?
        if has_va != has_vb {
            return false
        }
        if has_va && !ir_expr_equiv(e, va, vb) {
            return false
        }
        return true
    case Ir_Stmt_Call:
        kb, ok := sb.kind.(Ir_Stmt_Call)
        if !ok || len(ka.args) != len(kb.args) {
            return false
        }
        if int(ka.function) >= len(e.a.functions) || int(kb.function) >= len(e.b.functions) {
            return false
        }
        if e.a.functions[int(ka.function)].name != e.b.functions[int(kb.function)].name {
            return false
        }
        for arg_a, i in ka.args {
            if !ir_expr_equiv(e, arg_a, kb.args[i]) {
                return false
            }
        }
        ra, has_ra := ka.result.?
        rb, has_rb := kb.result.?
        if has_ra != has_rb {
            return false
        }
        if has_ra {
            // The placement result is an ordinary expression node, so its type
            // is all there is to compare; a handle outside the module means the
            // two statements cannot come from equivalent modules.
            if int(ra) >= len(e.a.expressions) || int(rb) >= len(e.b.expressions) {
                return false
            }
            ta := e.a.expressions[int(ra)].ty
            tb := e.b.expressions[int(rb)].ty
            if !ir_type_equiv(e, ta, tb) {
                return false
            }
        }
        return true
    case Ir_Stmt_Image_Store:
        kb, ok := sb.kind.(Ir_Stmt_Image_Store)
        if !ok ||
           !ir_expr_equiv(e, ka.image, kb.image) ||
           !ir_expr_equiv(e, ka.coordinate, kb.coordinate) ||
           !ir_expr_equiv(e, ka.value, kb.value) {
            return false
        }
        aa, has_aa := ka.array_index.?
        ab, has_ab := kb.array_index.?
        if has_aa != has_ab {
            return false
        }
        if has_aa && !ir_expr_equiv(e, aa, ab) {
            return false
        }
        return true
    case Ir_Stmt_Image_Atomic:
        kb, ok := sb.kind.(Ir_Stmt_Image_Atomic)
        if !ok ||
           ka.fun != kb.fun ||
           !ir_expr_equiv(e, ka.image, kb.image) ||
           !ir_expr_equiv(e, ka.coordinate, kb.coordinate) ||
           !ir_expr_equiv(e, ka.value, kb.value) {
            return false
        }
        aa, has_aa := ka.array_index.?
        ab, has_ab := kb.array_index.?
        if has_aa != has_ab {
            return false
        }
        if has_aa && !ir_expr_equiv(e, aa, ab) {
            return false
        }
        return true
    case Ir_Stmt_Debug_Printf:
        kb, ok := sb.kind.(Ir_Stmt_Debug_Printf)
        if !ok || ka.format != kb.format || len(ka.args) != len(kb.args) {
            return false
        }
        for arg, i in ka.args {
            if !ir_expr_equiv(e, arg, kb.args[i]) {
                return false
            }
        }
        return true
    case Ir_Stmt_Cooperative_Store:
        kb, ok := sb.kind.(Ir_Stmt_Cooperative_Store)
        if !ok ||
           ka.row_major != kb.row_major ||
           !ir_expr_equiv(e, ka.target, kb.target) ||
           !ir_expr_equiv(e, ka.pointer, kb.pointer) ||
           !ir_expr_equiv(e, ka.stride, kb.stride) {
            return false
        }
        return true
    case Ir_Stmt_Ray_Query:
        kb, ok := sb.kind.(Ir_Stmt_Ray_Query)
        if !ok || ka.kind != kb.kind || !ir_expr_equiv(e, ka.query, kb.query) {
            return false
        }
        if !ir_opt_expr_equiv(e, ka.acceleration_structure, kb.acceleration_structure) ||
           !ir_opt_expr_equiv(e, ka.descriptor, kb.descriptor) ||
           !ir_opt_expr_equiv(e, ka.hit_t, kb.hit_t) {
            return false
        }
        ra, has_ra := ka.result.?; rb, has_rb := kb.result.?
        if has_ra != has_rb {
            return false
        }
        if has_ra && !ir_expr_equiv(e, ra, rb) {
            return false
        }
        return true
    case Ir_Stmt_Trace_Ray:
        kb, ok := sb.kind.(Ir_Stmt_Trace_Ray)
        if !ok {
            return false
        }
        return(
            ir_expr_equiv(e, ka.acceleration_structure, kb.acceleration_structure) &&
            ir_expr_equiv(e, ka.descriptor, kb.descriptor) &&
            ir_expr_equiv(e, ka.payload, kb.payload) \
        )
    case Ir_Stmt_Hit_Object:
        kb, ok := sb.kind.(Ir_Stmt_Hit_Object)
        if !ok || ka.kind != kb.kind || !ir_expr_equiv(e, ka.hit_object, kb.hit_object) {
            return false
        }
        if !ir_opt_expr_equiv(e, ka.acceleration_structure, kb.acceleration_structure) ||
           !ir_opt_expr_equiv(e, ka.descriptor, kb.descriptor) ||
           !ir_opt_expr_equiv(e, ka.payload, kb.payload) ||
           !ir_opt_expr_equiv(e, ka.query, kb.query) ||
           !ir_opt_expr_equiv(e, ka.hint, kb.hint) ||
           !ir_opt_expr_equiv(e, ka.bits, kb.bits) {
            return false
        }
        return true
    case Ir_Stmt_Reorder_Thread:
        kb, ok := sb.kind.(Ir_Stmt_Reorder_Thread)
        return ok && ir_expr_equiv(e, ka.hint, kb.hint) && ir_expr_equiv(e, ka.bits, kb.bits)
    case Ir_Stmt_Barrier:
        kb, ok := sb.kind.(Ir_Stmt_Barrier)
        return ok && ka.kind == kb.kind
    case Ir_Stmt_Atomic:
        kb, ok := sb.kind.(Ir_Stmt_Atomic)
        if !ok || ka.fun != kb.fun || !ir_expr_equiv(e, ka.pointer, kb.pointer) {
            return false
        }
        va, has_va := ka.value.?
        vb, has_vb := kb.value.?
        if has_va != has_vb || (has_va && !ir_expr_equiv(e, va, vb)) {
            return false
        }
        ca, has_ca := ka.compare.?
        cb, has_cb := kb.compare.?
        if has_ca != has_cb || (has_ca && !ir_expr_equiv(e, ca, cb)) {
            return false
        }
        ra, has_ra := ka.result.?
        rb, has_rb := kb.result.?
        if has_ra != has_rb {
            return false
        }
        if has_ra {
            // Same as a call result: the atomic result expression is matched
            // through its type, and a stray handle cannot match.
            if int(ra) >= len(e.a.expressions) || int(rb) >= len(e.b.expressions) {
                return false
            }
            ta := e.a.expressions[int(ra)].ty
            tb := e.b.expressions[int(rb)].ty
            if !ir_type_equiv(e, ta, tb) {
                return false
            }
        }
        return true
    case Ir_Stmt_Break:
        _, ok := sb.kind.(Ir_Stmt_Break)
        return ok
    case Ir_Stmt_Continue:
        _, ok := sb.kind.(Ir_Stmt_Continue)
        return ok
    case Ir_Stmt_Discard:
        _, ok := sb.kind.(Ir_Stmt_Discard)
        return ok
    case Ir_Stmt_Eval:
        kb, ok := sb.kind.(Ir_Stmt_Eval)
        return ok && ir_expr_equiv(e, ka.expr, kb.expr)
    }
    return false
}

/*
Compares two optional expression handles.

Inputs:

- `e`: comparison state.
- `a`, `b`: optional expression handles.

Returns:

- True when both are absent, or both are present and equivalent.
*/
@(private = "file")
ir_opt_expr_equiv :: proc(e: ^Ir_Equiv, a, b: Maybe(Ir_Expr_Handle)) -> bool {
    // `nil` on both sides is the only match for an absent optional operand.
    va, has_a := a.?
    vb, has_b := b.?
    if has_a != has_b {
        return false
    }
    if !has_a {
        return true
    }
    return ir_expr_equiv(e, va, vb)
}

/*
Compares two expressions, memoising every pair it has decided.

Inputs:

- `e`: comparison state holding the memo table and the current function pair.
- `ha`, `hb`: expression handles from `e.a` and `e.b`.

Returns:

- True when the result types are equivalent and both expressions have the same
  kind with equivalent operands. Constants and globals are compared by value and
  name, locals by their position in the enclosing function.

Note:

- A pair is recorded as equal before recursing so shared sub-expressions are
  compared once; the verdict then overwrites the optimistic entry.
*/
@(private = "file")
ir_expr_equiv :: proc(e: ^Ir_Equiv, ha: Ir_Expr_Handle, hb: Ir_Expr_Handle) -> bool {
    key := ir_pair_key(u32(ha), u32(hb))
    if known, ok := e.expr_memo[key]; ok {
        return known
    }
    // Optimistically record the pair so shared sub-expressions are compared
    // once; the verdict at the end of this procedure overwrites it.
    e.expr_memo[key] = true
    ea := &e.a.expressions[int(ha)]
    eb := &e.b.expressions[int(hb)]
    result := false
    // Expressions of different result types are never equivalent, independently
    // of their kind.
    if !ir_type_equiv(e, ea.ty, eb.ty) {
        e.expr_memo[key] = false
        return false
    }
    switch ka in ea.kind {
    case Ir_Expr_Literal:
        if kb, ok := eb.kind.(Ir_Expr_Literal); ok {
            result = ir_scalar_value_equiv(ka.value, kb.value)
        }
    case Ir_Expr_Zero_Value:
        _, result = eb.kind.(Ir_Expr_Zero_Value)
    case Ir_Expr_Compose:
        if kb, ok := eb.kind.(Ir_Expr_Compose); ok && len(ka.components) == len(kb.components) {
            result = true
            for comp, i in ka.components {
                if !ir_expr_equiv(e, comp, kb.components[i]) {
                    result = false
                    break
                }
            }
        }
    case Ir_Expr_Constant:
        if kb, ok := eb.kind.(Ir_Expr_Constant); ok {
            ca := e.a.constants[int(ka.constant)]
            cb := e.b.constants[int(kb.constant)]
            result = ir_const_value_equiv(e, ca.value, cb.value)
        }
    case Ir_Expr_Override:
        if kb, ok := eb.kind.(Ir_Expr_Override); ok {
            oa := e.a.overrides[int(ka.handle)]
            ob := e.b.overrides[int(kb.handle)]
            result = oa.name == ob.name
        }
    case Ir_Expr_Global_Reference:
        if kb, ok := eb.kind.(Ir_Expr_Global_Reference); ok {
            ga := e.a.globals[int(ka.global)]
            gb := e.b.globals[int(kb.global)]
            result = ga.name == gb.name
        }
    case Ir_Expr_Local_Variable:
        // Locals are matched by their position in the enclosing function pair.
        if kb, ok := eb.kind.(Ir_Expr_Local_Variable); ok {
            ia := ir_local_index(e.fa, ka.local)
            ib := ir_local_index(e.fb, kb.local)
            result = ia >= 0 && ia == ib
        }
    case Ir_Expr_Function_Argument:
        if kb, ok := eb.kind.(Ir_Expr_Function_Argument); ok {
            result = ka.index == kb.index
        }
    case Ir_Expr_Load:
        if kb, ok := eb.kind.(Ir_Expr_Load); ok {
            result = ir_expr_equiv(e, ka.pointer, kb.pointer)
        }
    case Ir_Expr_Access:
        if kb, ok := eb.kind.(Ir_Expr_Access); ok {
            result = ka.index == kb.index && ir_expr_equiv(e, ka.base, kb.base)
        }
    case Ir_Expr_Access_Index:
        if kb, ok := eb.kind.(Ir_Expr_Access_Index); ok {
            result = ir_expr_equiv(e, ka.base, kb.base) && ir_expr_equiv(e, ka.index, kb.index)
        }
    case Ir_Expr_Access_Value:
        if kb, ok := eb.kind.(Ir_Expr_Access_Value); ok {
            result = ka.index == kb.index && ir_expr_equiv(e, ka.base, kb.base)
        }
    case Ir_Expr_Access_Index_Value:
        if kb, ok := eb.kind.(Ir_Expr_Access_Index_Value); ok {
            result = ir_expr_equiv(e, ka.base, kb.base) && ir_expr_equiv(e, ka.index, kb.index)
        }
    case Ir_Expr_Swizzle:
        if kb, ok := eb.kind.(Ir_Expr_Swizzle); ok {
            // Only the first `size` slots of `components` hold lane indices; the
            // rest of the fixed array is padding that lowering never initialises,
            // so comparing it would reject equivalent swizzles.
            if ka.size == kb.size && ka.size <= 4 && ir_expr_equiv(e, ka.base, kb.base) {
                result = true
                for i in 0 ..< int(ka.size) {
                    if ka.components[i] != kb.components[i] {
                        result = false
                        break
                    }
                }
            }
        }
    case Ir_Expr_Splat:
        if kb, ok := eb.kind.(Ir_Expr_Splat); ok {
            result = ir_expr_equiv(e, ka.value, kb.value)
        }
    case Ir_Expr_Unary:
        if kb, ok := eb.kind.(Ir_Expr_Unary); ok {
            result = ka.op == kb.op && ir_expr_equiv(e, ka.operand, kb.operand)
        }
    case Ir_Expr_Binary:
        if kb, ok := eb.kind.(Ir_Expr_Binary); ok {
            result =
                ka.op == kb.op &&
                ir_expr_equiv(e, ka.left, kb.left) &&
                ir_expr_equiv(e, ka.right, kb.right)
        }
    case Ir_Expr_Select:
        if kb, ok := eb.kind.(Ir_Expr_Select); ok {
            result =
                ir_expr_equiv(e, ka.condition, kb.condition) &&
                ir_expr_equiv(e, ka.accept, kb.accept) &&
                ir_expr_equiv(e, ka.reject, kb.reject)
        }
    case Ir_Expr_Call_Result:
        if kb, ok := eb.kind.(Ir_Expr_Call_Result); ok {
            if int(ka.function) < len(e.a.functions) && int(kb.function) < len(e.b.functions) {
                result =
                    e.a.functions[int(ka.function)].name == e.b.functions[int(kb.function)].name
            }
        }
    case Ir_Expr_Math:
        if kb, ok := eb.kind.(Ir_Expr_Math); ok &&
           ka.fun == kb.fun &&
           len(ka.args) == len(kb.args) {
            result = true
            for arg, i in ka.args {
                if !ir_expr_equiv(e, arg, kb.args[i]) {
                    result = false
                    break
                }
            }
        }
    case Ir_Expr_Relational:
        if kb, ok := eb.kind.(Ir_Expr_Relational); ok {
            result = ka.fun == kb.fun && ir_expr_equiv(e, ka.argument, kb.argument)
        }
    case Ir_Expr_Derivative:
        if kb, ok := eb.kind.(Ir_Expr_Derivative); ok {
            result =
                ka.axis == kb.axis && ka.control == kb.control && ir_expr_equiv(e, ka.expr, kb.expr)
        }
    case Ir_Expr_As:
        if kb, ok := eb.kind.(Ir_Expr_As); ok {
            result = ir_expr_equiv(e, ka.expr, kb.expr)
        }
    case Ir_Expr_Bitcast:
        if kb, ok := eb.kind.(Ir_Expr_Bitcast); ok {
            result = ir_expr_equiv(e, ka.expr, kb.expr)
        }
    case Ir_Expr_Array_Length:
        if kb, ok := eb.kind.(Ir_Expr_Array_Length); ok {
            result = ir_expr_equiv(e, ka.array, kb.array)
        }
    case Ir_Expr_Image_Sample:
        result = ir_image_sample_equiv(e, ka, eb)
    case Ir_Expr_Image_Load:
        result = ir_image_load_equiv(e, ka, eb)
    case Ir_Expr_Image_Query:
        result = ir_image_query_equiv(e, ka, eb)
    case Ir_Expr_Image_Gather:
        result = ir_image_gather_equiv(e, ka, eb)
    case Ir_Expr_Atomic_Result:
        _, result = eb.kind.(Ir_Expr_Atomic_Result)
    case Ir_Expr_Workgroup_Uniform_Load:
        if kb, ok := eb.kind.(Ir_Expr_Workgroup_Uniform_Load); ok {
            result = ir_expr_equiv(e, ka.pointer, kb.pointer)
        }
    case Ir_Expr_Subgroup_Collective:
        if kb, ok := eb.kind.(Ir_Expr_Subgroup_Collective); ok {
            result =
                ka.op == kb.op &&
                ka.collective_op == kb.collective_op &&
                ir_expr_equiv(e, ka.argument, kb.argument)
        }
    case Ir_Expr_Subgroup_Ballot:
        if kb, ok := eb.kind.(Ir_Expr_Subgroup_Ballot); ok {
            result = ir_opt_expr_equiv(e, ka.predicate, kb.predicate)
        }
    case Ir_Expr_Subgroup_Elect:
        _, result = eb.kind.(Ir_Expr_Subgroup_Elect)
    case Ir_Expr_Subgroup_Gather:
        if kb, ok := eb.kind.(Ir_Expr_Subgroup_Gather); ok {
            result =
                ka.mode == kb.mode &&
                ir_expr_equiv(e, ka.argument, kb.argument) &&
                ir_opt_expr_equiv(e, ka.index, kb.index)
        }
    case Ir_Expr_Cooperative_Load:
        if kb, ok := eb.kind.(Ir_Expr_Cooperative_Load); ok {
            result =
                ka.row_major == kb.row_major &&
                ir_expr_equiv(e, ka.pointer, kb.pointer) &&
                ir_expr_equiv(e, ka.stride, kb.stride)
        }
    case Ir_Expr_Cooperative_Multiply_Add:
        if kb, ok := eb.kind.(Ir_Expr_Cooperative_Multiply_Add); ok {
            result =
                ir_expr_equiv(e, ka.a, kb.a) &&
                ir_expr_equiv(e, ka.b, kb.b) &&
                ir_expr_equiv(e, ka.c, kb.c)
        }
    case Ir_Expr_Ray_Query_Result:
        _, result = eb.kind.(Ir_Expr_Ray_Query_Result)
    case Ir_Expr_Ray_Query_Get_Intersection:
        if kb, ok := eb.kind.(Ir_Expr_Ray_Query_Get_Intersection); ok {
            result = ka.committed == kb.committed && ir_expr_equiv(e, ka.query, kb.query)
        }
    case Ir_Expr_Hit_Object_Query:
        if kb, ok := eb.kind.(Ir_Expr_Hit_Object_Query); ok {
            result =
                ka.query == kb.query && ir_expr_equiv(e, ka.hit_object, kb.hit_object)
        }
    case Ir_Expr_Buffer_View:
        if kb, ok := eb.kind.(Ir_Expr_Buffer_View); ok {
            result =
                ir_expr_equiv(e, ka.buffer, kb.buffer) && ir_expr_equiv(e, ka.offset, kb.offset)
        }
    case Ir_Expr_Buffer_Array_View:
        if kb, ok := eb.kind.(Ir_Expr_Buffer_Array_View); ok {
            result =
                ir_expr_equiv(e, ka.buffer, kb.buffer) &&
                ir_expr_equiv(e, ka.offset, kb.offset) &&
                ir_expr_equiv(e, ka.size, kb.size)
        }
    case Ir_Expr_Buffer_Length:
        if kb, ok := eb.kind.(Ir_Expr_Buffer_Length); ok {
            result = ir_expr_equiv(e, ka.buffer, kb.buffer)
        }
    }
    e.expr_memo[key] = result
    return result
}

/*
Compares the level-of-detail operand of two image samples.

Inputs:

- `e`: comparison state.
- `a`, `b`: sample levels.

Returns:

- True when both select the same level kind and their operand expressions are
  equivalent.
*/
@(private = "file")
ir_sample_level_equiv :: proc(e: ^Ir_Equiv, a, b: Ir_Sample_Level) -> bool {
    // The operand-free levels only have to agree on which level they select.
    switch x in a {
    case Ir_Sample_Auto:
        _, ok := b.(Ir_Sample_Auto)
        return ok
    case Ir_Sample_Zero:
        _, ok := b.(Ir_Sample_Zero)
        return ok
    case Ir_Sample_One:
        _, ok := b.(Ir_Sample_One)
        return ok
    case Ir_Sample_Exact:
        y, ok := b.(Ir_Sample_Exact)
        return ok && ir_expr_equiv(e, x.expr, y.expr)
    case Ir_Sample_Bias:
        y, ok := b.(Ir_Sample_Bias)
        return ok && ir_expr_equiv(e, x.expr, y.expr)
    case Ir_Sample_Gradient:
        y, ok := b.(Ir_Sample_Gradient)
        return ok && ir_expr_equiv(e, x.dx, y.dx) && ir_expr_equiv(e, x.dy, y.dy)
    case Ir_Sample_Base_Clamp:
        _, ok := b.(Ir_Sample_Base_Clamp)
        return ok
    }
    return false
}

/*
Compares an image sample with the expression on the right-hand side.

Inputs:

- `e`: comparison state.
- `ka`: image sample from the left module.
- `eb`: candidate expression from the right module.

Returns:

- True when `eb` holds an `Ir_Expr_Image_Sample` with equivalent operands.
*/
@(private = "file")
ir_image_sample_equiv :: proc(e: ^Ir_Equiv, ka: Ir_Expr_Image_Sample, eb: ^Ir_Expression) -> bool {
    kb, ok := eb.kind.(Ir_Expr_Image_Sample)
    if !ok {
        return false
    }
    // Optional operands (array index, offset, depth reference) must be present on
    // both sides or on neither.
    return(
        ir_expr_equiv(e, ka.image, kb.image) &&
        ir_expr_equiv(e, ka.sampler, kb.sampler) &&
        ir_expr_equiv(e, ka.coordinate, kb.coordinate) &&
        ir_opt_expr_equiv(e, ka.array_index, kb.array_index) &&
        ir_opt_expr_equiv(e, ka.offset, kb.offset) &&
        ir_sample_level_equiv(e, ka.level, kb.level) &&
        ir_opt_expr_equiv(e, ka.depth_ref, kb.depth_ref) \
    )
}

/*
Compares an image load with the expression on the right-hand side.

Inputs:

- `e`: comparison state.
- `ka`: image load from the left module.
- `eb`: candidate expression from the right module.

Returns:

- True when `eb` holds an `Ir_Expr_Image_Load` with equivalent operands.
*/
@(private = "file")
ir_image_load_equiv :: proc(e: ^Ir_Equiv, ka: Ir_Expr_Image_Load, eb: ^Ir_Expression) -> bool {
    kb, ok := eb.kind.(Ir_Expr_Image_Load)
    if !ok {
        return false
    }
    // Optional operands (array index, level, sample index, depth reference) must
    // be present on both sides or on neither.
    return(
        ir_expr_equiv(e, ka.image, kb.image) &&
        ir_expr_equiv(e, ka.coordinate, kb.coordinate) &&
        ir_opt_expr_equiv(e, ka.array_index, kb.array_index) &&
        ir_opt_expr_equiv(e, ka.level, kb.level) &&
        ir_opt_expr_equiv(e, ka.sample_index, kb.sample_index) &&
        ir_opt_expr_equiv(e, ka.depth_ref, kb.depth_ref) \
    )
}

/*
Compares an image query with the expression on the right-hand side.

Inputs:

- `e`: comparison state.
- `ka`: image query from the left module.
- `eb`: candidate expression from the right module.

Returns:

- True when `eb` holds an `Ir_Expr_Image_Query` of the same kind with
  equivalent operands.
*/
@(private = "file")
ir_image_query_equiv :: proc(e: ^Ir_Equiv, ka: Ir_Expr_Image_Query, eb: ^Ir_Expression) -> bool {
    kb, ok := eb.kind.(Ir_Expr_Image_Query)
    if !ok {
        return false
    }
    // The queried property is part of the expression: `textureDimensions` and
    // `textureNumLevels` are different expressions even for the same texture.
    return(
        ka.kind == kb.kind &&
        ir_expr_equiv(e, ka.image, kb.image) &&
        ir_opt_expr_equiv(e, ka.level, kb.level) \
    )
}

/*
Compares an image gather with the expression on the right-hand side.

Inputs:

- `e`: comparison state.
- `ka`: image gather from the left module.
- `eb`: candidate expression from the right module.

Returns:

- True when `eb` holds an `Ir_Expr_Image_Gather` with the same component and
  equivalent operands.
*/
@(private = "file")
ir_image_gather_equiv :: proc(e: ^Ir_Equiv, ka: Ir_Expr_Image_Gather, eb: ^Ir_Expression) -> bool {
    kb, ok := eb.kind.(Ir_Expr_Image_Gather)
    if !ok {
        return false
    }
    // The gathered component and the optional operands must both match.
    return(
        ka.component == kb.component &&
        ir_expr_equiv(e, ka.image, kb.image) &&
        ir_expr_equiv(e, ka.sampler, kb.sampler) &&
        ir_expr_equiv(e, ka.coordinate, kb.coordinate) &&
        ir_opt_expr_equiv(e, ka.array_index, kb.array_index) &&
        ir_opt_expr_equiv(e, ka.offset, kb.offset) &&
        ir_opt_expr_equiv(e, ka.depth_ref, kb.depth_ref) \
    )
}
