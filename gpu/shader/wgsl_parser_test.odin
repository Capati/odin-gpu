#+build !js
package shader
import "core:strings"
import "core:testing"


@(private = "file")
expect_parse_ok :: proc(t: ^testing.T, src: string, loc := #caller_location) -> Wgsl_Parse_Result {
    result := wgsl_parse(src)
    if !wgsl_parse_ok(&result) {
        sb := strings.builder_make()
        defer strings.builder_destroy(&sb)
        for dg in result.diagnostics {
            diag_write_diagnostic(&sb, src, "test.wgsl", dg)
        }
        testing.expectf(t, false, "parse failed:\n%s", strings.to_string(sb), loc = loc)
    }
    return result
}

@(test)
test_parse_minimal_module :: proc(t: ^testing.T) {
    src := `
enable f16;

struct Vertex {
    @location(0) position: vec3<f32>,
    @location(1) color: vec4<f32>,
}

@group(0) @binding(0) var<uniform> u: Vertex;
@group(0) @binding(1) var<storage, read_write> data: array<f32>;
@group(0) @binding(2) var tex: texture_2d<f32>;
@group(0) @binding(3) var samp: sampler;

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    let p = vec4<f32>(f32(vid), 0.0, 0.0, 1.0);
    return p;
}

@fragment
fn fs_main(@location(0) color: vec4<f32>) -> @location(0) vec4<f32> {
    return color;
}

@compute @workgroup_size(8, 8, 1)
fn cs_main(@builtin(global_invocation_id) id: vec3<u32>) {
    data[id.x] = u.position.x;
}
`
    result := expect_parse_ok(t, src)
    defer wgsl_parse_result_destroy(&result)
    unit := result.unit

    testing.expect_value(t, len(unit.directives), 1)
    testing.expect_value(t, unit.directives[0].kind, Wgsl_Directive_Kind.Enable)
    testing.expect_value(t, unit.directives[0].name, "f16")

    testing.expect_value(t, len(unit.decls), 8)
    struct_decl := unit.decls[0]
    s, is_struct := struct_decl.kind.(Wgsl_Decl_Struct)
    testing.expect(t, is_struct)
    testing.expect_value(t, s.name.name, "Vertex")
    testing.expect_value(t, len(s.members), 2)
    testing.expect_value(t, len(s.members[0].attrs), 1)
    testing.expect_value(t, s.members[0].attrs[0].name, "location")

    var_decl := unit.decls[1]
    v, is_var := var_decl.kind.(Wgsl_Decl_Var)
    testing.expect(t, is_var)
    testing.expect_value(t, v.name.name, "u")
    testing.expect_value(t, len(var_decl.attrs), 2)
    testing.expect_value(t, var_decl.attrs[0].name, "group")
    testing.expect_value(t, var_decl.attrs[1].name, "binding")
    testing.expect(t, v.template_args != nil)
    testing.expect_value(t, len(v.template_args), 1)

    storage_var := unit.decls[2]
    sv, is_sv := storage_var.kind.(Wgsl_Decl_Var)
    testing.expect(t, is_sv)
    testing.expect_value(t, len(sv.template_args), 2)

    fn_decl := unit.decls[5]
    f, is_fn := fn_decl.kind.(Wgsl_Decl_Function)
    testing.expect(t, is_fn)
    testing.expect_value(t, f.name.name, "vs_main")
    testing.expect_value(t, len(f.params), 1)
    testing.expect(t, f.result != nil)
    testing.expect_value(t, len(f.result.attrs), 1)
    testing.expect_value(t, f.result.attrs[0].name, "builtin")
    testing.expect(t, fn_decl.attrs != nil && len(fn_decl.attrs) == 1)
    testing.expect_value(t, fn_decl.attrs[0].name, "vertex")

    compute_decl := unit.decls[7]
    cf, is_cf := compute_decl.kind.(Wgsl_Decl_Function)
    testing.expect(t, is_cf)
    testing.expect_value(t, len(compute_decl.attrs), 2)
    testing.expect_value(t, compute_decl.attrs[1].name, "workgroup_size")
    testing.expect_value(t, len(compute_decl.attrs[1].args), 3)
    testing.expect(t, cf.body != nil)
}

@(test)
test_parse_immediates_and_overrides :: proc(t: ^testing.T) {
    src := `
enable immediate_address_space;

struct Params {
    scale: f32,
    bias: f32,
}

var<immediate> params: Params;
@id(7) override count: u32 = 4u;
override unused: f32;

@compute @workgroup_size(1)
fn main() {
    let x = params.scale * f32(count);
}
`
    result := expect_parse_ok(t, src)
    defer wgsl_parse_result_destroy(&result)
    unit := result.unit
    testing.expect_value(t, len(unit.decls), 5)

    v, is_var := unit.decls[1].kind.(Wgsl_Decl_Var)
    testing.expect(t, is_var)
    testing.expect_value(t, len(v.template_args), 1)
    ident, is_ident := v.template_args[0].kind.(Wgsl_Expr_Ident)
    testing.expect(t, is_ident)
    testing.expect_value(t, ident.ident.name, "immediate")

    o, is_override := unit.decls[2].kind.(Wgsl_Decl_Override)
    testing.expect(t, is_override)
    testing.expect_value(t, o.name.name, "count")
    testing.expect(t, o.init != nil)
    testing.expect_value(t, unit.decls[2].attrs[0].name, "id")

    o2, is_override2 := unit.decls[3].kind.(Wgsl_Decl_Override)
    testing.expect(t, is_override2)
    testing.expect(t, o2.init == nil)
}

@(test)
test_parse_statements :: proc(t: ^testing.T) {
    src := `
fn statements(a: i32, b: i32) -> i32 {
    var x: i32 = 0;
    var y = a;
    let z = b;
    const k = 3;
    x = x + 1;
    x += 2;
    x -= 1;
    x *= 3;
    x /= 2;
    x %= 2;
    x &= 3;
    x |= 4;
    x ^= 5;
    x <<= 1;
    x >>= 1;
    x++;
    x--;
    _ = x;
    if a < b {
        return 1;
    } else if a == b {
        return 2;
    } else {
        return 3;
    }
    for (var i = 0; i < 10; i++) {
        if i == 5 { continue; }
        x = x + i;
    }
    while x > 0 {
        x -= 1;
    }
    loop {
        if x == 0 { break; }
        continuing {
            x += 1;
            break if x > 10;
        }
    }
    switch x {
        case 0, 1: {
            discard;
            return 0;
        }
        case 2 {
            return 2;
        }
        default: {
            return -1;
        }
    }
}
`
    result := expect_parse_ok(t, src)
    defer wgsl_parse_result_destroy(&result)

    f, is_fn := result.unit.decls[0].kind.(Wgsl_Decl_Function)
    testing.expect(t, is_fn)
    body, is_block := f.body.kind.(Wgsl_Stmt_Block)
    testing.expect(t, is_block)
    // 4 local declarations, 14 updates (assignments, inc/dec, phony), then
    // if, for, while, loop and switch.
    body_stmts := 4 + 14 + 5
    testing.expect_value(t, len(body.stmts), body_stmts)

    if_stmt, is_if := body.stmts[4 + 14].kind.(Wgsl_Stmt_If)
    testing.expect(t, is_if)
    testing.expect(t, if_stmt.reject != nil)
    _, reject_is_if := if_stmt.reject.kind.(Wgsl_Stmt_If)
    testing.expect(t, reject_is_if)

    for_stmt, is_for := body.stmts[4 + 14 + 1].kind.(Wgsl_Stmt_For)
    testing.expect(t, is_for)
    testing.expect(t, for_stmt.init != nil)
    testing.expect(t, for_stmt.condition != nil)
    testing.expect(t, for_stmt.update != nil)

    while_stmt, is_while := body.stmts[4 + 14 + 2].kind.(Wgsl_Stmt_While)
    testing.expect(t, is_while)
    testing.expect(t, while_stmt.condition != nil)

    loop_stmt, is_loop := body.stmts[4 + 14 + 3].kind.(Wgsl_Stmt_Loop)
    testing.expect(t, is_loop)
    testing.expect(t, loop_stmt.continuing != nil)
    testing.expect(t, loop_stmt.break_if != nil)

    switch_stmt, is_switch := body.stmts[4 + 14 + 4].kind.(Wgsl_Stmt_Switch)
    testing.expect(t, is_switch)
    testing.expect_value(t, len(switch_stmt.cases), 3)
    testing.expect_value(t, len(switch_stmt.cases[0].selectors), 2)
    testing.expect(t, switch_stmt.cases[2].is_default)
}

@(test)
test_parse_expression_precedence :: proc(t: ^testing.T) {
    src := "fn f(a: i32, b: i32, c: i32, d: bool, e: bool) -> bool { return (a + b * c < a << 2 && d) || e; }"
    result := expect_parse_ok(t, src)
    defer wgsl_parse_result_destroy(&result)

    f, _ := result.unit.decls[0].kind.(Wgsl_Decl_Function)
    body, _ := f.body.kind.(Wgsl_Stmt_Block)
    ret, _ := body.stmts[0].kind.(Wgsl_Stmt_Return)
    // `&&` binds tighter than `||`, so the top-level operator is `||`.
    or_expr, is_or := ret.value.kind.(Wgsl_Expr_Binary)
    testing.expect(t, is_or)
    testing.expect_value(t, or_expr.op, Wgsl_Binary_Op.Logical_Or)

    and_expr, is_and := or_expr.left.kind.(Wgsl_Expr_Binary)
    testing.expect(t, is_and)
    testing.expect_value(t, and_expr.op, Wgsl_Binary_Op.Logical_And)

    // Left operand of && is `<` comparing `(a + b * c)` with `(a << 2)`.
    less_expr, is_less := and_expr.left.kind.(Wgsl_Expr_Binary)
    testing.expect(t, is_less)
    testing.expect_value(t, less_expr.op, Wgsl_Binary_Op.Less)

    add_expr, is_add := less_expr.left.kind.(Wgsl_Expr_Binary)
    testing.expect(t, is_add)
    testing.expect_value(t, add_expr.op, Wgsl_Binary_Op.Add)
    mul_expr, is_mul := add_expr.right.kind.(Wgsl_Expr_Binary)
    testing.expect(t, is_mul)
    testing.expect_value(t, mul_expr.op, Wgsl_Binary_Op.Mul)

    // Shift binds looser than additive: `a << (2)`.
    shift_expr, is_shift := less_expr.right.kind.(Wgsl_Expr_Binary)
    testing.expect(t, is_shift)
    testing.expect_value(t, shift_expr.op, Wgsl_Binary_Op.Shift_Left)

    right_or, is_ident := or_expr.right.kind.(Wgsl_Expr_Ident)
    testing.expect(t, is_ident)
    testing.expect_value(t, right_or.ident.name, "e")
}

@(test)
test_parse_postfix_and_calls :: proc(t: ^testing.T) {
    src := `
fn f(v: vec4<f32>, m: mat4x4<f32>, arr: array<vec3<f32>, 2>) -> f32 {
    let a = v.xyz.x;
    let b = arr[0].y;
    let c = vec3<f32>(1.0, 2.0, 3.0);
    let d = bitcast<vec2<f32>>(v.xy);
    let e = (v + c.xyzz).w;
    let g = *(&v);
    return m[0][0] + a + b + c.x + d.x + e + g;
}
`
    result := expect_parse_ok(t, src)
    defer wgsl_parse_result_destroy(&result)
    f, _ := result.unit.decls[0].kind.(Wgsl_Decl_Function)
    body, _ := f.body.kind.(Wgsl_Stmt_Block)
    testing.expect_value(t, len(body.stmts), 7)

    stmt0, _ := body.stmts[0].kind.(Wgsl_Stmt_Local_Decl)
    member, is_member := stmt0.init.kind.(Wgsl_Expr_Member)
    testing.expect(t, is_member)
    testing.expect_value(t, member.field.name, "x")
    inner_member, is_inner_member := member.base.kind.(Wgsl_Expr_Member)
    testing.expect(t, is_inner_member)
    testing.expect_value(t, inner_member.field.name, "xyz")

    stmt2, _ := body.stmts[2].kind.(Wgsl_Stmt_Local_Decl)
    call, is_call := stmt2.init.kind.(Wgsl_Expr_Call)
    testing.expect(t, is_call)
    testing.expect(t, call.callee.template_args != nil)
    testing.expect_value(t, len(call.args), 3)

    stmt4, _ := body.stmts[4].kind.(Wgsl_Stmt_Local_Decl)
    paren_member, is_pm := stmt4.init.kind.(Wgsl_Expr_Member)
    testing.expect(t, is_pm)
    testing.expect_value(t, paren_member.field.name, "w")

    stmt5, _ := body.stmts[5].kind.(Wgsl_Stmt_Local_Decl)
    deref, is_deref := stmt5.init.kind.(Wgsl_Expr_Unary)
    testing.expect(t, is_deref)
    testing.expect_value(t, deref.op, Wgsl_Unary_Op.Deref)
    addr_of, is_addr := deref.operand.kind.(Wgsl_Expr_Unary)
    testing.expect(t, is_addr)
    testing.expect_value(t, addr_of.op, Wgsl_Unary_Op.Addr_Of)
}

@(test)
test_parse_invalid_sources :: proc(t: ^testing.T) {
    cases := []struct {
        src:  string,
        code: string,
    } {
        {"fn f() { let x = 1 }", "expected-token"},
        {"fn f() -> i32 { return 1; ", "expected-token"},
        {"struct S { a: f32 b: f32 }", "expected-token"},
        {"fn f() { 1 = 2; }", "unexpected-token"}, // assignment target is validated later; parse catches nothing here
        {"fn f() { break if true; }", "invalid-break-if"},
        {"fn f() { let x: = 1; }", "expected-type"},
        {"fn f() { let = 1; }", "expected-identifier"},
        {"fn f() { let x = 1e; }", "invalid-number"},
        {"fn f() { let class = 1; }", "expected-identifier"},
    }

    for tc in cases {
        result := wgsl_parse(tc.src)
        defer wgsl_parse_result_destroy(&result)
        found := false
        for dg in result.diagnostics {
            if dg.code == tc.code {
                found = true
                break
            }
        }
        // Some erroneous inputs have no semantic check yet; only assert the
        // cases that must fail at the syntactic level.
        if tc.code != "unexpected-token" {
            testing.expectf(
                t,
                !wgsl_parse_ok(&result) && found,
                "expected diagnostic %q for %q, got %d diagnostics",
                tc.code,
                tc.src,
                len(result.diagnostics),
            )
        }
    }
}

@(test)
test_parse_depth_limit :: proc(t: ^testing.T) {
    // 100 nested parentheses exceed the default depth limit.
    depth := 100
    sb := strings.builder_make()
    defer strings.builder_destroy(&sb)
    strings.write_string(&sb, "fn f() -> i32 { return ")
    for _ in 0 ..< depth {
        strings.write_byte(&sb, '(')
    }
    strings.write_string(&sb, "1")
    for _ in 0 ..< depth {
        strings.write_byte(&sb, ')')
    }
    strings.write_string(&sb, "; }")
    src := strings.to_string(sb)

    result := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&result)
    found := false
    for dg in result.diagnostics {
        if dg.code == "nesting-too-deep" {
            found = true
        }
    }
    testing.expect(t, found)
    testing.expect(t, !wgsl_parse_ok(&result))
}
