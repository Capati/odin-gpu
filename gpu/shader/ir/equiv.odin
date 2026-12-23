package ir

// Structural equivalence between two IR modules, independent of arena handle
// numbering. Used by round-trip tests and later by tooling.

@(private = "file")
Equiv :: struct {
    a:         ^Module,
    b:         ^Module,
    type_memo: map[u64]bool,
    expr_memo: map[u64]bool,
    fa:        ^Function,
    fb:        ^Function,
}

@(private = "file")
pair_key :: proc(x, y: u32) -> u64 {
    return (u64(x) << 32) | u64(y)
}

modules_equivalent :: proc(a, b: ^Module) -> bool {
    e := Equiv {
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
                    if !type_equiv(&e, ca.ty, cb.ty) ||
                       !const_value_equiv(&e, ca.value, cb.value) {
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
        if oa.name != ob.name || !type_equiv(&e, oa.ty, ob.ty) {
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
        if has_init_a && !expr_equiv(&e, init_a, init_b) {
            return false
        }
        ic_a, has_ic_a := oa.init_const.?
        ic_b, has_ic_b := ob.init_const.?
        if has_ic_a != has_ic_b {
            return false
        }
        if has_ic_a && !const_value_equiv(&e, ic_a, ic_b) {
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
           !type_equiv(&e, ga.ty, gb.ty) {
            return false
        }
        if !resource_binding_equiv(ga.binding, gb.binding) {
            return false
        }
        gi_a, has_gi_a := ga.init.?
        gi_b, has_gi_b := gb.init.?
        if has_gi_a != has_gi_b {
            return false
        }
        if has_gi_a && !const_value_equiv(&e, gi_a, gi_b) {
            return false
        }
        gie_a, has_gie_a := ga.init_expr.?
        gie_b, has_gie_b := gb.init_expr.?
        if has_gie_a != has_gie_b {
            return false
        }
        if has_gie_a && !expr_equiv(&e, gie_a, gie_b) {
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
            if has_we_a && !expr_equiv(&e, we_a, we_b) {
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
        if !optional_global_equiv(&e, ep_a.mesh_output, ep_b.mesh_output) ||
           !optional_global_equiv(&e, ep_a.task_payload, ep_b.task_payload) ||
           !optional_global_equiv(&e, ep_a.incoming_payload, ep_b.incoming_payload) {
            return false
        }
    }

    if len(a.functions) != len(b.functions) {
        return false
    }
    for &fa, i in a.functions {
        fb := b.functions[i]
        if !function_equiv(&e, &fa, &fb) {
            return false
        }
    }
    return true
}

@(private = "file")
optional_global_equiv :: proc(e: ^Equiv, a, b: Maybe(Global_Handle)) -> bool {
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

@(private = "file")
io_binding_equiv :: proc(a, b: Maybe(Io_Binding)) -> bool {
    va, has_a := a.?
    vb, has_b := b.?
    if has_a != has_b {
        return false
    }
    if !has_a {
        return true
    }
    switch x in va {
    case Io_Builtin:
        y, ok := vb.(Io_Builtin)
        return ok && x.builtin == y.builtin && x.invariant == y.invariant
    case Io_Location:
        y, ok := vb.(Io_Location)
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

@(private = "file")
resource_binding_equiv :: proc(a, b: Maybe(Resource_Binding)) -> bool {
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

@(private = "file")
type_equiv :: proc(e: ^Equiv, a, b: Type_Handle) -> bool {
    key := pair_key(u32(a), u32(b))
    if known, ok := e.type_memo[key]; ok {
        return known
    }
    e.type_memo[key] = true
    ta := type_get(e.a, a)
    tb := type_get(e.b, b)
    result := false
    switch ia in ta.inner {
    case Scalar_Type:
        if ib, ok := tb.inner.(Scalar_Type); ok {
            result = ia.kind == ib.kind
        }
    case Vector_Type:
        if ib, ok := tb.inner.(Vector_Type); ok {
            result = ia.size == ib.size && ia.scalar == ib.scalar
        }
    case Matrix_Type:
        if ib, ok := tb.inner.(Matrix_Type); ok {
            result = ia.columns == ib.columns && ia.rows == ib.rows && ia.scalar == ib.scalar
        }
    case Atomic_Type:
        if ib, ok := tb.inner.(Atomic_Type); ok {
            result = ia.scalar == ib.scalar && ia.vector_size == ib.vector_size
        }
    case Pointer_Type:
        if ib, ok := tb.inner.(Pointer_Type); ok {
            result =
                ia.address_space == ib.address_space &&
                ia.access == ib.access &&
                type_equiv(e, ia.base, ib.base)
        }
    case Array_Type:
        if ib, ok := tb.inner.(Array_Type); ok {
            result = ia.stride == ib.stride && type_equiv(e, ia.base, ib.base)
            if result {
                sa := ia.size
                sb := ib.size
                switch x in sa {
                case Array_Const:
                    y, ok2 := sb.(Array_Const)
                    result = ok2 && x.count == y.count
                case Array_Override:
                    y, ok2 := sb.(Array_Override)
                    result =
                        ok2 &&
                        int(x.handle) < len(e.a.overrides) &&
                        int(y.handle) < len(e.b.overrides) &&
                        e.a.overrides[int(x.handle)].name == e.b.overrides[int(y.handle)].name
                case Array_Dynamic:
                    _, ok2 := sb.(Array_Dynamic)
                    result = ok2
                }
            }
        }
    case Struct_Type:
        if ib, ok := tb.inner.(Struct_Type); ok {
            result =
                ia.name == ib.name &&
                ia.size == ib.size &&
                ia.alignment == ib.alignment &&
                len(ia.members) == len(ib.members)
            if result {
                for ia_member, i in ia.members {
                    ib_member := ib.members[i]
                    if ia_member.name != ib_member.name ||
                       ia_member.offset != ib_member.offset ||
                       !io_binding_equiv(ia_member.binding, ib_member.binding) ||
                       !type_equiv(e, ia_member.ty, ib_member.ty) {
                        result = false
                        break
                    }
                }
            }
        }
    case Image_Type:
        if ib, ok := tb.inner.(Image_Type); ok {
            result =
                ia.class == ib.class &&
                ia.dimension == ib.dimension &&
                ia.scalar == ib.scalar &&
                ia.format == ib.format &&
                ia.access == ib.access
        }
    case Sampler_Type:
        if ib, ok := tb.inner.(Sampler_Type); ok {
            result = ia.comparison == ib.comparison
        }
    case Cooperative_Matrix_Type:
        if ib, ok := tb.inner.(Cooperative_Matrix_Type); ok {
            result =
                ia.columns == ib.columns &&
                ia.rows == ib.rows &&
                ia.scalar == ib.scalar &&
                ia.role == ib.role
        }
    case Acceleration_Structure_Type:
        _, result = tb.inner.(Acceleration_Structure_Type)
    case Ray_Query_Type:
        _, result = tb.inner.(Ray_Query_Type)
    case Hit_Object_Type:
        _, result = tb.inner.(Hit_Object_Type)
    case Buffer_Type:
        if ib, ok := tb.inner.(Buffer_Type); ok {
            result = true
            switch x in ia.size {
            case Array_Const:
                y, ok2 := ib.size.(Array_Const)
                result = ok2 && x.count == y.count
            case Array_Override:
                y, ok2 := ib.size.(Array_Override)
                result =
                    ok2 &&
                    int(x.handle) < len(e.a.overrides) &&
                    int(y.handle) < len(e.b.overrides) &&
                    e.a.overrides[int(x.handle)].name == e.b.overrides[int(y.handle)].name
            case Array_Dynamic:
                _, ok2 := ib.size.(Array_Dynamic)
                result = ok2
            }
        }
    case Binding_Array_Type:
        if ib, ok := tb.inner.(Binding_Array_Type); ok {
            result = type_equiv(e, ia.base, ib.base)
            if result {
                switch x in ia.size {
                case Array_Const:
                    y, ok2 := ib.size.(Array_Const)
                    result = ok2 && x.count == y.count
                case Array_Override:
                    y, ok2 := ib.size.(Array_Override)
                    result =
                        ok2 &&
                        int(x.handle) < len(e.a.overrides) &&
                        int(y.handle) < len(e.b.overrides) &&
                        e.a.overrides[int(x.handle)].name == e.b.overrides[int(y.handle)].name
                case Array_Dynamic:
                    _, ok2 := ib.size.(Array_Dynamic)
                    result = ok2
                }
            }
        }
    }
    e.type_memo[key] = result
    return result
}

@(private = "file")
scalar_value_equiv :: proc(a, b: Scalar_Value) -> bool {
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

@(private = "file")
const_value_equiv :: proc(e: ^Equiv, a, b: Const_Value) -> bool {
    _ = e
    switch x in a {
    case Const_Zero:
        _, ok := b.(Const_Zero)
        return ok
    case Const_Scalar:
        y, ok := b.(Const_Scalar)
        return ok && scalar_value_equiv(x.value, y.value)
    case Const_Composite:
        y, ok := b.(Const_Composite)
        if !ok || len(x.components) != len(y.components) {
            return false
        }
        for comp, i in x.components {
            if !const_value_equiv(e, comp, y.components[i]) {
                return false
            }
        }
        return true
    }
    return false
}

@(private = "file")
function_equiv :: proc(e: ^Equiv, fa, fb: ^Function) -> bool {
    if fa.name != fb.name || len(fa.arguments) != len(fb.arguments) {
        return false
    }
    for arg_a, i in fa.arguments {
        arg_b := fb.arguments[i]
        if arg_a.name != arg_b.name ||
           !type_equiv(e, arg_a.ty, arg_b.ty) ||
           !io_binding_equiv(arg_a.binding, arg_b.binding) {
            return false
        }
    }
    ra, has_ra := fa.result.?
    rb, has_rb := fb.result.?
    if has_ra != has_rb {
        return false
    }
    if has_ra && (!type_equiv(e, ra.ty, rb.ty) || !io_binding_equiv(ra.binding, rb.binding)) {
        return false
    }
    if len(fa.locals) != len(fb.locals) {
        return false
    }
    for local_a, i in fa.locals {
        local_b := fb.locals[i]
        va := e.a.locals[int(local_a)]
        vb := e.b.locals[int(local_b)]
        if !type_equiv(e, va.ty, vb.ty) {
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
    return stmt_list_equiv(e, fa.body, fb.body)
}

@(private = "file")
local_index :: proc(fn: ^Function, handle: Local_Handle) -> int {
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

@(private = "file")
stmt_list_equiv :: proc(e: ^Equiv, a, b: []Stmt_Handle) -> bool {
    if len(a) != len(b) {
        return false
    }
    for i in 0 ..< len(a) {
        if !stmt_equiv(e, a[i], b[i]) {
            return false
        }
    }
    return true
}

@(private = "file")
stmt_equiv :: proc(e: ^Equiv, ha, hb: Stmt_Handle) -> bool {
    sa := &e.a.statements[int(ha)]
    sb := &e.b.statements[int(hb)]
    switch ka in sa.kind {
    case Stmt_Store:
        kb, ok := sb.kind.(Stmt_Store)
        return ok && expr_equiv(e, ka.pointer, kb.pointer) && expr_equiv(e, ka.value, kb.value)
    case Stmt_Block:
        kb, ok := sb.kind.(Stmt_Block)
        return ok && stmt_list_equiv(e, ka.stmts, kb.stmts)
    case Stmt_If:
        kb, ok := sb.kind.(Stmt_If)
        return(
            ok &&
            expr_equiv(e, ka.condition, kb.condition) &&
            stmt_list_equiv(e, ka.accept, kb.accept) &&
            stmt_list_equiv(e, ka.reject, kb.reject) \
        )
    case Stmt_Switch:
        kb, ok := sb.kind.(Stmt_Switch)
        if !ok || !expr_equiv(e, ka.selector, kb.selector) || len(ka.cases) != len(kb.cases) {
            return false
        }
        for case_a, i in ka.cases {
            case_b := kb.cases[i]
            if case_a.is_default != case_b.is_default ||
               len(case_a.selectors) != len(case_b.selectors) {
                return false
            }
            for sel_a, j in case_a.selectors {
                if !expr_equiv(e, sel_a.value, case_b.selectors[j].value) {
                    return false
                }
            }
            if !stmt_list_equiv(e, case_a.body, case_b.body) {
                return false
            }
        }
        return true
    case Stmt_Loop:
        kb, ok := sb.kind.(Stmt_Loop)
        if !ok ||
           !stmt_list_equiv(e, ka.body, kb.body) ||
           !stmt_list_equiv(e, ka.continuing, kb.continuing) {
            return false
        }
        ba, has_ba := ka.break_if.?
        bb, has_bb := kb.break_if.?
        if has_ba != has_bb {
            return false
        }
        if has_ba && !expr_equiv(e, ba, bb) {
            return false
        }
        return true
    case Stmt_Return:
        kb, ok := sb.kind.(Stmt_Return)
        if !ok {
            return false
        }
        va, has_va := ka.value.?
        vb, has_vb := kb.value.?
        if has_va != has_vb {
            return false
        }
        if has_va && !expr_equiv(e, va, vb) {
            return false
        }
        return true
    case Stmt_Call:
        kb, ok := sb.kind.(Stmt_Call)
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
            if !expr_equiv(e, arg_a, kb.args[i]) {
                return false
            }
        }
        ra, has_ra := ka.result.?
        rb, has_rb := kb.result.?
        if has_ra != has_rb {
            return false
        }
        if has_ra {
            ta := e.a.expressions[int(ra)].ty
            tb := e.b.expressions[int(rb)].ty
            if !type_equiv(e, ta, tb) {
                return false
            }
        }
        return true
    case Stmt_Image_Store:
        kb, ok := sb.kind.(Stmt_Image_Store)
        if !ok ||
           !expr_equiv(e, ka.image, kb.image) ||
           !expr_equiv(e, ka.coordinate, kb.coordinate) ||
           !expr_equiv(e, ka.value, kb.value) {
            return false
        }
        aa, has_aa := ka.array_index.?
        ab, has_ab := kb.array_index.?
        if has_aa != has_ab {
            return false
        }
        if has_aa && !expr_equiv(e, aa, ab) {
            return false
        }
        return true
    case Stmt_Image_Atomic:
        kb, ok := sb.kind.(Stmt_Image_Atomic)
        if !ok ||
           ka.fun != kb.fun ||
           !expr_equiv(e, ka.image, kb.image) ||
           !expr_equiv(e, ka.coordinate, kb.coordinate) ||
           !expr_equiv(e, ka.value, kb.value) {
            return false
        }
        aa, has_aa := ka.array_index.?
        ab, has_ab := kb.array_index.?
        if has_aa != has_ab {
            return false
        }
        if has_aa && !expr_equiv(e, aa, ab) {
            return false
        }
        return true
    case Stmt_Debug_Printf:
        kb, ok := sb.kind.(Stmt_Debug_Printf)
        if !ok || ka.format != kb.format || len(ka.args) != len(kb.args) {
            return false
        }
        for arg, i in ka.args {
            if !expr_equiv(e, arg, kb.args[i]) {
                return false
            }
        }
        return true
    case Stmt_Cooperative_Store:
        kb, ok := sb.kind.(Stmt_Cooperative_Store)
        if !ok ||
           ka.row_major != kb.row_major ||
           !expr_equiv(e, ka.target, kb.target) ||
           !expr_equiv(e, ka.pointer, kb.pointer) ||
           !expr_equiv(e, ka.stride, kb.stride) {
            return false
        }
        return true
    case Stmt_Ray_Query:
        kb, ok := sb.kind.(Stmt_Ray_Query)
        if !ok || ka.kind != kb.kind || !expr_equiv(e, ka.query, kb.query) {
            return false
        }
        if !opt_expr_equiv(e, ka.acceleration_structure, kb.acceleration_structure) ||
           !opt_expr_equiv(e, ka.descriptor, kb.descriptor) ||
           !opt_expr_equiv(e, ka.hit_t, kb.hit_t) {
            return false
        }
        ra, has_ra := ka.result.?; rb, has_rb := kb.result.?
        if has_ra != has_rb {
            return false
        }
        if has_ra && !expr_equiv(e, ra, rb) {
            return false
        }
        return true
    case Stmt_Trace_Ray:
        kb, ok := sb.kind.(Stmt_Trace_Ray)
        if !ok {
            return false
        }
        return(
            expr_equiv(e, ka.acceleration_structure, kb.acceleration_structure) &&
            expr_equiv(e, ka.descriptor, kb.descriptor) &&
            expr_equiv(e, ka.payload, kb.payload) \
        )
    case Stmt_Hit_Object:
        kb, ok := sb.kind.(Stmt_Hit_Object)
        if !ok || ka.kind != kb.kind || !expr_equiv(e, ka.hit_object, kb.hit_object) {
            return false
        }
        if !opt_expr_equiv(e, ka.acceleration_structure, kb.acceleration_structure) ||
           !opt_expr_equiv(e, ka.descriptor, kb.descriptor) ||
           !opt_expr_equiv(e, ka.payload, kb.payload) ||
           !opt_expr_equiv(e, ka.query, kb.query) ||
           !opt_expr_equiv(e, ka.hint, kb.hint) ||
           !opt_expr_equiv(e, ka.bits, kb.bits) {
            return false
        }
        return true
    case Stmt_Reorder_Thread:
        kb, ok := sb.kind.(Stmt_Reorder_Thread)
        return ok && expr_equiv(e, ka.hint, kb.hint) && expr_equiv(e, ka.bits, kb.bits)
    case Stmt_Barrier:
        kb, ok := sb.kind.(Stmt_Barrier)
        return ok && ka.kind == kb.kind
    case Stmt_Atomic:
        kb, ok := sb.kind.(Stmt_Atomic)
        if !ok || ka.fun != kb.fun || !expr_equiv(e, ka.pointer, kb.pointer) {
            return false
        }
        va, has_va := ka.value.?
        vb, has_vb := kb.value.?
        if has_va != has_vb || (has_va && !expr_equiv(e, va, vb)) {
            return false
        }
        ca, has_ca := ka.compare.?
        cb, has_cb := kb.compare.?
        if has_ca != has_cb || (has_ca && !expr_equiv(e, ca, cb)) {
            return false
        }
        ra, has_ra := ka.result.?
        rb, has_rb := kb.result.?
        if has_ra != has_rb {
            return false
        }
        if has_ra {
            ta := e.a.expressions[int(ra)].ty
            tb := e.b.expressions[int(rb)].ty
            if !type_equiv(e, ta, tb) {
                return false
            }
        }
        return true
    case Stmt_Break:
        _, ok := sb.kind.(Stmt_Break)
        return ok
    case Stmt_Continue:
        _, ok := sb.kind.(Stmt_Continue)
        return ok
    case Stmt_Discard:
        _, ok := sb.kind.(Stmt_Discard)
        return ok
    case Stmt_Eval:
        kb, ok := sb.kind.(Stmt_Eval)
        return ok && expr_equiv(e, ka.expr, kb.expr)
    }
    return false
}

@(private = "file")
opt_expr_equiv :: proc(e: ^Equiv, a, b: Maybe(Expr_Handle)) -> bool {
    va, has_a := a.?
    vb, has_b := b.?
    if has_a != has_b {
        return false
    }
    if !has_a {
        return true
    }
    return expr_equiv(e, va, vb)
}

@(private = "file")
expr_equiv :: proc(e: ^Equiv, ha: Expr_Handle, hb: Expr_Handle) -> bool {
    key := pair_key(u32(ha), u32(hb))
    if known, ok := e.expr_memo[key]; ok {
        return known
    }
    e.expr_memo[key] = true
    ea := &e.a.expressions[int(ha)]
    eb := &e.b.expressions[int(hb)]
    result := false
    if !type_equiv(e, ea.ty, eb.ty) {
        e.expr_memo[key] = false
        return false
    }
    switch ka in ea.kind {
    case Expr_Literal:
        if kb, ok := eb.kind.(Expr_Literal); ok {
            result = scalar_value_equiv(ka.value, kb.value)
        }
    case Expr_Zero_Value:
        _, result = eb.kind.(Expr_Zero_Value)
    case Expr_Compose:
        if kb, ok := eb.kind.(Expr_Compose); ok && len(ka.components) == len(kb.components) {
            result = true
            for comp, i in ka.components {
                if !expr_equiv(e, comp, kb.components[i]) {
                    result = false
                    break
                }
            }
        }
    case Expr_Constant:
        if kb, ok := eb.kind.(Expr_Constant); ok {
            ca := e.a.constants[int(ka.constant)]
            cb := e.b.constants[int(kb.constant)]
            result = const_value_equiv(e, ca.value, cb.value)
        }
    case Expr_Override:
        if kb, ok := eb.kind.(Expr_Override); ok {
            oa := e.a.overrides[int(ka.handle)]
            ob := e.b.overrides[int(kb.handle)]
            result = oa.name == ob.name
        }
    case Expr_Global_Reference:
        if kb, ok := eb.kind.(Expr_Global_Reference); ok {
            ga := e.a.globals[int(ka.global)]
            gb := e.b.globals[int(kb.global)]
            result = ga.name == gb.name
        }
    case Expr_Local_Variable:
        if kb, ok := eb.kind.(Expr_Local_Variable); ok {
            ia := local_index(e.fa, ka.local)
            ib := local_index(e.fb, kb.local)
            result = ia >= 0 && ia == ib
        }
    case Expr_Function_Argument:
        if kb, ok := eb.kind.(Expr_Function_Argument); ok {
            result = ka.index == kb.index
        }
    case Expr_Load:
        if kb, ok := eb.kind.(Expr_Load); ok {
            result = expr_equiv(e, ka.pointer, kb.pointer)
        }
    case Expr_Access:
        if kb, ok := eb.kind.(Expr_Access); ok {
            result = ka.index == kb.index && expr_equiv(e, ka.base, kb.base)
        }
    case Expr_Access_Index:
        if kb, ok := eb.kind.(Expr_Access_Index); ok {
            result = expr_equiv(e, ka.base, kb.base) && expr_equiv(e, ka.index, kb.index)
        }
    case Expr_Access_Value:
        if kb, ok := eb.kind.(Expr_Access_Value); ok {
            result = ka.index == kb.index && expr_equiv(e, ka.base, kb.base)
        }
    case Expr_Access_Index_Value:
        if kb, ok := eb.kind.(Expr_Access_Index_Value); ok {
            result = expr_equiv(e, ka.base, kb.base) && expr_equiv(e, ka.index, kb.index)
        }
    case Expr_Swizzle:
        if kb, ok := eb.kind.(Expr_Swizzle); ok {
            result =
                ka.size == kb.size &&
                ka.components == kb.components &&
                expr_equiv(e, ka.base, kb.base)
        }
    case Expr_Splat:
        if kb, ok := eb.kind.(Expr_Splat); ok {
            result = expr_equiv(e, ka.value, kb.value)
        }
    case Expr_Unary:
        if kb, ok := eb.kind.(Expr_Unary); ok {
            result = ka.op == kb.op && expr_equiv(e, ka.operand, kb.operand)
        }
    case Expr_Binary:
        if kb, ok := eb.kind.(Expr_Binary); ok {
            result =
                ka.op == kb.op &&
                expr_equiv(e, ka.left, kb.left) &&
                expr_equiv(e, ka.right, kb.right)
        }
    case Expr_Select:
        if kb, ok := eb.kind.(Expr_Select); ok {
            result =
                expr_equiv(e, ka.condition, kb.condition) &&
                expr_equiv(e, ka.accept, kb.accept) &&
                expr_equiv(e, ka.reject, kb.reject)
        }
    case Expr_Call_Result:
        if kb, ok := eb.kind.(Expr_Call_Result); ok {
            if int(ka.function) < len(e.a.functions) && int(kb.function) < len(e.b.functions) {
                result =
                    e.a.functions[int(ka.function)].name == e.b.functions[int(kb.function)].name
            }
        }
    case Expr_Math:
        if kb, ok := eb.kind.(Expr_Math); ok && ka.fun == kb.fun && len(ka.args) == len(kb.args) {
            result = true
            for arg, i in ka.args {
                if !expr_equiv(e, arg, kb.args[i]) {
                    result = false
                    break
                }
            }
        }
    case Expr_Relational:
        if kb, ok := eb.kind.(Expr_Relational); ok {
            result = ka.fun == kb.fun && expr_equiv(e, ka.argument, kb.argument)
        }
    case Expr_Derivative:
        if kb, ok := eb.kind.(Expr_Derivative); ok {
            result =
                ka.axis == kb.axis && ka.control == kb.control && expr_equiv(e, ka.expr, kb.expr)
        }
    case Expr_As:
        if kb, ok := eb.kind.(Expr_As); ok {
            result = expr_equiv(e, ka.expr, kb.expr)
        }
    case Expr_Bitcast:
        if kb, ok := eb.kind.(Expr_Bitcast); ok {
            result = expr_equiv(e, ka.expr, kb.expr)
        }
    case Expr_Array_Length:
        if kb, ok := eb.kind.(Expr_Array_Length); ok {
            result = expr_equiv(e, ka.array, kb.array)
        }
    case Expr_Image_Sample:
        result = image_sample_equiv(e, ka, eb)
    case Expr_Image_Load:
        result = image_load_equiv(e, ka, eb)
    case Expr_Image_Query:
        result = image_query_equiv(e, ka, eb)
    case Expr_Image_Gather:
        result = image_gather_equiv(e, ka, eb)
    case Expr_Atomic_Result:
        _, result = eb.kind.(Expr_Atomic_Result)
    case Expr_Workgroup_Uniform_Load:
        if kb, ok := eb.kind.(Expr_Workgroup_Uniform_Load); ok {
            result = expr_equiv(e, ka.pointer, kb.pointer)
        }
    case Expr_Subgroup_Collective:
        if kb, ok := eb.kind.(Expr_Subgroup_Collective); ok {
            result =
                ka.op == kb.op &&
                ka.collective_op == kb.collective_op &&
                expr_equiv(e, ka.argument, kb.argument)
        }
    case Expr_Subgroup_Ballot:
        if kb, ok := eb.kind.(Expr_Subgroup_Ballot); ok {
            result = opt_expr_equiv(e, ka.predicate, kb.predicate)
        }
    case Expr_Subgroup_Elect:
        _, result = eb.kind.(Expr_Subgroup_Elect)
    case Expr_Subgroup_Gather:
        if kb, ok := eb.kind.(Expr_Subgroup_Gather); ok {
            result =
                ka.mode == kb.mode &&
                expr_equiv(e, ka.argument, kb.argument) &&
                opt_expr_equiv(e, ka.index, kb.index)
        }
    case Expr_Cooperative_Load:
        if kb, ok := eb.kind.(Expr_Cooperative_Load); ok {
            result =
                ka.row_major == kb.row_major &&
                expr_equiv(e, ka.pointer, kb.pointer) &&
                expr_equiv(e, ka.stride, kb.stride)
        }
    case Expr_Cooperative_Multiply_Add:
        if kb, ok := eb.kind.(Expr_Cooperative_Multiply_Add); ok {
            result =
                expr_equiv(e, ka.a, kb.a) && expr_equiv(e, ka.b, kb.b) && expr_equiv(e, ka.c, kb.c)
        }
    case Expr_Ray_Query_Result:
        _, result = eb.kind.(Expr_Ray_Query_Result)
    case Expr_Ray_Query_Get_Intersection:
        if kb, ok := eb.kind.(Expr_Ray_Query_Get_Intersection); ok {
            result = ka.committed == kb.committed && expr_equiv(e, ka.query, kb.query)
        }
    case Expr_Hit_Object_Query:
        if kb, ok := eb.kind.(Expr_Hit_Object_Query); ok {
            result = ka.query == kb.query && expr_equiv(e, ka.hit_object, kb.hit_object)
        }
    case Expr_Buffer_View:
        if kb, ok := eb.kind.(Expr_Buffer_View); ok {
            result = expr_equiv(e, ka.buffer, kb.buffer) && expr_equiv(e, ka.offset, kb.offset)
        }
    case Expr_Buffer_Array_View:
        if kb, ok := eb.kind.(Expr_Buffer_Array_View); ok {
            result =
                expr_equiv(e, ka.buffer, kb.buffer) &&
                expr_equiv(e, ka.offset, kb.offset) &&
                expr_equiv(e, ka.size, kb.size)
        }
    case Expr_Buffer_Length:
        if kb, ok := eb.kind.(Expr_Buffer_Length); ok {
            result = expr_equiv(e, ka.buffer, kb.buffer)
        }
    }
    e.expr_memo[key] = result
    return result
}

@(private = "file")
sample_level_equiv :: proc(e: ^Equiv, a, b: Sample_Level) -> bool {
    switch x in a {
    case Sample_Auto:
        _, ok := b.(Sample_Auto)
        return ok
    case Sample_Zero:
        _, ok := b.(Sample_Zero)
        return ok
    case Sample_One:
        _, ok := b.(Sample_One)
        return ok
    case Sample_Exact:
        y, ok := b.(Sample_Exact)
        return ok && expr_equiv(e, x.expr, y.expr)
    case Sample_Bias:
        y, ok := b.(Sample_Bias)
        return ok && expr_equiv(e, x.expr, y.expr)
    case Sample_Gradient:
        y, ok := b.(Sample_Gradient)
        return ok && expr_equiv(e, x.dx, y.dx) && expr_equiv(e, x.dy, y.dy)
    case Sample_Base_Clamp:
        _, ok := b.(Sample_Base_Clamp)
        return ok
    }
    return false
}

@(private = "file")
image_sample_equiv :: proc(e: ^Equiv, ka: Expr_Image_Sample, eb: ^Expression) -> bool {
    kb, ok := eb.kind.(Expr_Image_Sample)
    if !ok {
        return false
    }
    return(
        expr_equiv(e, ka.image, kb.image) &&
        expr_equiv(e, ka.sampler, kb.sampler) &&
        expr_equiv(e, ka.coordinate, kb.coordinate) &&
        opt_expr_equiv(e, ka.array_index, kb.array_index) &&
        opt_expr_equiv(e, ka.offset, kb.offset) &&
        sample_level_equiv(e, ka.level, kb.level) &&
        opt_expr_equiv(e, ka.depth_ref, kb.depth_ref) \
    )
}

@(private = "file")
image_load_equiv :: proc(e: ^Equiv, ka: Expr_Image_Load, eb: ^Expression) -> bool {
    kb, ok := eb.kind.(Expr_Image_Load)
    if !ok {
        return false
    }
    return(
        expr_equiv(e, ka.image, kb.image) &&
        expr_equiv(e, ka.coordinate, kb.coordinate) &&
        opt_expr_equiv(e, ka.array_index, kb.array_index) &&
        opt_expr_equiv(e, ka.level, kb.level) &&
        opt_expr_equiv(e, ka.sample_index, kb.sample_index) &&
        opt_expr_equiv(e, ka.depth_ref, kb.depth_ref) \
    )
}

@(private = "file")
image_query_equiv :: proc(e: ^Equiv, ka: Expr_Image_Query, eb: ^Expression) -> bool {
    kb, ok := eb.kind.(Expr_Image_Query)
    if !ok {
        return false
    }
    return(
        ka.kind == kb.kind &&
        expr_equiv(e, ka.image, kb.image) &&
        opt_expr_equiv(e, ka.level, kb.level) \
    )
}

@(private = "file")
image_gather_equiv :: proc(e: ^Equiv, ka: Expr_Image_Gather, eb: ^Expression) -> bool {
    kb, ok := eb.kind.(Expr_Image_Gather)
    if !ok {
        return false
    }
    return(
        ka.component == kb.component &&
        expr_equiv(e, ka.image, kb.image) &&
        expr_equiv(e, ka.sampler, kb.sampler) &&
        expr_equiv(e, ka.coordinate, kb.coordinate) &&
        opt_expr_equiv(e, ka.array_index, kb.array_index) &&
        opt_expr_equiv(e, ka.offset, kb.offset) &&
        opt_expr_equiv(e, ka.depth_ref, kb.depth_ref) \
    )
}
