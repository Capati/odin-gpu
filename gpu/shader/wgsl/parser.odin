package wgsl

import "core:fmt"
import "core:mem"
import "core:strings"

import d "../diag"

DEFAULT_MAX_DEPTH :: 64

Parse_Options :: struct {
    // Maximum nesting depth for statements and expressions. Zero selects
    // DEFAULT_MAX_DEPTH. This bounds parser recursion on adversarial input.
    max_depth: int,
}

Parse_Result :: struct {
    unit:        ^Translation_Unit,
    src:         string,
    tokens:      []Token,
    diagnostics: []d.Diagnostic,
    arena:       mem.Dynamic_Arena,
}

// Frees every allocation made by `parse`. The source string itself is not
// owned and must outlive the result.
parse_result_destroy :: proc(result: ^Parse_Result) {
    mem.dynamic_arena_destroy(&result.arena)
    result^ = {}
}

// True when parsing produced no error diagnostics.
parse_ok :: proc(result: ^Parse_Result) -> bool {
    for d in result.diagnostics {
        if d.severity == .Error {
            return false
        }
    }
    return true
}

// Lexes and parses a WGSL translation unit.
//
// The returned unit, tokens and diagnostics live in `result.arena`. Token
// texts and AST identifiers are slices of `src`.
parse :: proc(src: string, options := Parse_Options{}) -> Parse_Result {
    result: Parse_Result
    result.src = src
    mem.dynamic_arena_init(&result.arena)
    allocator := mem.dynamic_arena_allocator(&result.arena)

    tokens, lex_diags := lex(src, allocator)
    result.tokens = tokens

    diagnostics: [dynamic]d.Diagnostic
    diagnostics.allocator = allocator
    for d in lex_diags {
        append(&diagnostics, d)
    }

    max_depth := options.max_depth
    if max_depth <= 0 {
        max_depth = DEFAULT_MAX_DEPTH
    }

    p := Parser {
        src         = src,
        tokens      = tokens,
        diagnostics = &diagnostics,
        allocator   = allocator,
        max_depth   = max_depth,
    }
    result.unit = parse_translation_unit(&p)
    result.diagnostics = diagnostics[:]
    return result
}

@(private = "file")
Parser :: struct {
    src:            string,
    tokens:         []Token,
    diagnostics:    ^[dynamic]d.Diagnostic,
    allocator:      mem.Allocator,
    pos:            int,
    depth:          int,
    max_depth:      int,
    depth_reported: bool,
}

// -----------------------------------------------------------------------------
// Token and diagnostic helpers
// -----------------------------------------------------------------------------

@(private = "file")
peek :: #force_inline proc(p: ^Parser) -> Token {
    return p.tokens[p.pos]
}

@(private = "file")
peek_n :: #force_inline proc(p: ^Parser, n: int) -> Token {
    idx := p.pos + n
    if idx >= len(p.tokens) {
        idx = len(p.tokens) - 1
    }
    return p.tokens[idx]
}

@(private = "file")
advance :: #force_inline proc(p: ^Parser) -> Token {
    tok := p.tokens[p.pos]
    if tok.kind != .Eof {
        p.pos += 1
    }
    return tok
}

@(private = "file")
at :: #force_inline proc(p: ^Parser, kind: Token_Kind) -> bool {
    return p.tokens[p.pos].kind == kind
}

@(private = "file")
eat :: #force_inline proc(p: ^Parser, kind: Token_Kind) -> (Token, bool) {
    if p.tokens[p.pos].kind == kind {
        return advance(p), true
    }
    return Token{}, false
}

@(private = "file")
is_keyword_kind :: proc(kind: Token_Kind) -> bool {
    return kind >= .Kw_Alias && kind <= .Kw_While
}

@(private = "file")
describe_token :: proc(tok: Token) -> string {
    #partial switch tok.kind {
    case .Eof:
        return "end of file"
    case .Ident, .Reserved, .Int_Literal, .Float_Literal, .String_Literal:
        return tok.text
    }
    return token_kind_name(tok.kind)
}

@(private = "file")
add_error :: proc(p: ^Parser, span: d.Span, code: string, format: string, args: ..any) {
    message := fmt.aprintf(format, ..args, allocator = p.allocator)
    append(p.diagnostics, d.Diagnostic {
        severity = .Error,
        code     = code,
        span     = span,
        message  = message,
    })
}

@(private = "file")
expect_token :: proc(p: ^Parser, kind: Token_Kind, after: string) -> (tok: Token, ok: bool) {
    if p.tokens[p.pos].kind == kind {
        return advance(p), true
    }
    got := p.tokens[p.pos]
    if len(after) > 0 {
        add_error(
            p,
            got.span,
            "expected-token",
            "expected %s %s, found %s",
            token_kind_name(kind),
            after,
            describe_token(got),
        )
    } else {
        add_error(
            p,
            got.span,
            "expected-token",
            "expected %s, found %s",
            token_kind_name(kind),
            describe_token(got),
        )
    }
    return got, false
}

@(private = "file")
expect_ident :: proc(p: ^Parser, after: string) -> (ident: Ident, ok: bool) {
    tok := peek(p)
    if tok.kind == .Ident {
        advance(p)
        return Ident{name = tok.text, span = tok.span}, true
    }
    if len(after) > 0 {
        add_error(
            p,
            tok.span,
            "expected-identifier",
            "expected identifier %s, found %s",
            after,
            describe_token(tok),
        )
    } else {
        add_error(
            p,
            tok.span,
            "expected-identifier",
            "expected identifier, found %s",
            describe_token(tok),
        )
    }
    return {}, false
}

@(private = "file")
enter_depth :: proc(p: ^Parser, span: d.Span) -> bool {
    if p.depth >= p.max_depth {
        if !p.depth_reported {
            add_error(
                p,
                span,
                "nesting-too-deep",
                "maximum nesting depth (%d) exceeded",
                p.max_depth,
            )
            p.depth_reported = true
        }
        return false
    }
    p.depth += 1
    return true
}

@(private = "file")
leave_depth :: proc(p: ^Parser) {
    p.depth -= 1
}

// -----------------------------------------------------------------------------
// Allocation helpers
// -----------------------------------------------------------------------------

@(private = "file")
alloc_expr :: proc(p: ^Parser, span: d.Span, kind: Expr_Kind) -> ^Expr {
    e := new(Expr, p.allocator)
    e.span = span
    e.kind = kind
    return e
}

@(private = "file")
alloc_stmt :: proc(p: ^Parser, span: d.Span, kind: Statement_Kind) -> ^Statement {
    s := new(Statement, p.allocator)
    s.span = span
    s.kind = kind
    return s
}

@(private = "file")
alloc_decl :: proc(p: ^Parser, span: d.Span, attrs: []Attribute, kind: Decl_Kind) -> ^Decl {
    dcl := new(Decl, p.allocator)
    dcl.span = span
    dcl.attrs = attrs
    dcl.kind = kind
    return dcl
}

// -----------------------------------------------------------------------------
// Recovery helpers
// -----------------------------------------------------------------------------

@(private = "file")
synchronize_to_semicolon :: proc(p: ^Parser) {
    for {
        tok := peek(p)
        #partial switch tok.kind {
        case .Semicolon:
            advance(p)
            return
        case .Eof, .RBrace:
            return
        case:
            advance(p)
        }
    }
}

@(private = "file")
is_global_start :: proc(kind: Token_Kind) -> bool {
    #partial switch kind {
    case .At,
         .Kw_Fn,
         .Kw_Struct,
         .Kw_Var,
         .Kw_Const,
         .Kw_Override,
         .Kw_Alias,
         .Kw_Const_Assert,
         .Kw_Enable,
         .Kw_Requires,
         .Kw_Diagnostic:
        return true
    }
    return false
}

@(private = "file")
synchronize_global :: proc(p: ^Parser) {
    for {
        tok := peek(p)
        if tok.kind == .Eof || is_global_start(tok.kind) {
            return
        }
        advance(p)
    }
}

@(private = "file")
synchronize_struct_member :: proc(p: ^Parser) {
    for {
        tok := peek(p)
        #partial switch tok.kind {
        case .Comma:
            advance(p)
            return
        case .RBrace, .Eof, .At:
            return
        case:
            advance(p)
        }
    }
}

@(private = "file")
skip_until_template_end :: proc(p: ^Parser) {
    // Consumes tokens until the matching Template_Args_End, tracking nested
    // template argument lists.
    nested := 1
    for peek(p).kind != .Eof && nested > 0 {
        tok := advance(p)
        #partial switch tok.kind {
        case .Template_Args_Start:
            nested += 1
        case .Template_Args_End:
            nested -= 1
        }
    }
}

// -----------------------------------------------------------------------------
// Translation unit
// -----------------------------------------------------------------------------

@(private = "file")
parse_translation_unit :: proc(p: ^Parser) -> ^Translation_Unit {
    unit := new(Translation_Unit, p.allocator)

    directives: [dynamic]Directive
    directives.allocator = p.allocator
    decls: [dynamic]^Decl
    decls.allocator = p.allocator

    for peek(p).kind != .Eof {
        start_pos := p.pos
        tok := peek(p)
        #partial switch tok.kind {
        case .Semicolon:
            advance(p)
        case .Kw_Enable, .Kw_Requires, .Kw_Diagnostic:
            parse_directive(p, &directives)
        case:
            dcl := parse_global_decl(p)
            if dcl != nil {
                append(&decls, dcl)
            } else {
                synchronize_global(p)
            }
        }
        if p.pos == start_pos {
            advance(p)
        }
    }

    unit.directives = directives[:]
    unit.decls = decls[:]
    return unit
}

@(private = "file")
parse_directive :: proc(p: ^Parser, out: ^[dynamic]Directive) {
    tok := advance(p)
    #partial switch tok.kind {
    case .Kw_Diagnostic:
        if _, ok := expect_token(p, .LParen, "after 'diagnostic'"); !ok {
            synchronize_to_semicolon(p)
            return
        }
        severity, sev_ok := expect_word(p, "for diagnostic severity")
        if !sev_ok {
            synchronize_to_semicolon(p)
            return
        }
        if !is_valid_diagnostic_severity(severity.text) {
            add_error(
                p,
                severity.span,
                "invalid-severity",
                "unknown diagnostic severity '%s'",
                severity.text,
            )
        }
        if _, ok := expect_token(p, .Comma, "after diagnostic severity"); !ok {
            synchronize_to_semicolon(p)
            return
        }
        first_rule, rule_ok := expect_word(p, "for diagnostic rule name")
        if !rule_ok {
            synchronize_to_semicolon(p)
            return
        }
        rule_name := first_rule.text
        if at(p, .Period) {
            sb := strings.builder_make(p.allocator)
            strings.write_string(&sb, first_rule.text)
            for at(p, .Period) {
                advance(p)
                seg, seg_ok := expect_word(p, "after '.' in diagnostic rule name")
                if !seg_ok {
                    synchronize_to_semicolon(p)
                    return
                }
                strings.write_byte(&sb, '.')
                strings.write_string(&sb, seg.text)
            }
            rule_name = strings.to_string(sb)
        }
        if _, ok := expect_token(p, .RParen, "after diagnostic directive"); !ok {
            synchronize_to_semicolon(p)
            return
        }
        semi, semi_ok := expect_token(p, .Semicolon, "after diagnostic directive")
        if !semi_ok {
            synchronize_to_semicolon(p)
            return
        }
        append(out, Directive {
            kind = .Diagnostic,
            name = severity.text,
            rule = rule_name,
            span = d.span_join(tok.span, semi.span),
        })

    case .Kw_Enable, .Kw_Requires:
        kind := tok.kind == .Kw_Enable ? Directive_Kind.Enable : .Requires
        for {
            name, ok := expect_ident(p, "after directive")
            if !ok {
                synchronize_to_semicolon(p)
                return
            }
            append(out, Directive {
                kind = kind,
                name = name.name,
                span = d.span_join(tok.span, name.span),
            })
            if _, comma := eat(p, .Comma); comma {
                continue
            }
            break
        }
        semi, semi_ok := expect_token(p, .Semicolon, "after directive")
        if semi_ok && len(out) > 0 {
            out[len(out) - 1].span = d.span_join(out[len(out) - 1].span, semi.span)
        } else if !semi_ok {
            synchronize_to_semicolon(p)
        }
    }
}

// Like `expect_ident`, but also accepts keywords and reserved words. Used
// where the grammar names an identifier but the word may be a keyword or
// reserved word whose meaning depends on context, such as attribute names
// (`@const`, `@coherent`); semantic analysis validates the value.
@(private = "file")
expect_word :: proc(p: ^Parser, after: string) -> (tok: Token, ok: bool) {
    tok = peek(p)
    if tok.kind == .Ident || tok.kind == .Reserved || is_keyword_kind(tok.kind) {
        advance(p)
        return tok, true
    }
    if len(after) > 0 {
        add_error(
            p,
            tok.span,
            "expected-identifier",
            "expected identifier %s, found %s",
            after,
            describe_token(tok),
        )
    } else {
        add_error(
            p,
            tok.span,
            "expected-identifier",
            "expected identifier, found %s",
            describe_token(tok),
        )
    }
    return {}, false
}

// -----------------------------------------------------------------------------
// Attributes
// -----------------------------------------------------------------------------

is_valid_diagnostic_severity :: proc(name: string) -> bool {
    switch name {
    case "error", "warning", "info", "off":
        return true
    }
    return false
}

expr_dotted_name :: proc(p: ^Parser, expr: ^Expr) -> (name: string, ok: bool) {
    if expr == nil {
        return "", false
    }
    #partial switch kind in expr.kind {
    case Expr_Ident:
        if len(kind.ident.template_args) != 0 {
            return "", false
        }
        return kind.ident.name, true
    case Expr_Member:
        base, base_ok := expr_dotted_name(p, kind.base)
        if !base_ok {
            return "", false
        }
        sb := strings.builder_make(p.allocator)
        strings.write_string(&sb, base)
        strings.write_byte(&sb, '.')
        strings.write_string(&sb, kind.field.name)
        return strings.to_string(sb), true
    }
    return "", false
}

validate_diagnostic_attributes :: proc(p: ^Parser, attrs: []Attribute) {
    seen_rules: [dynamic]string
    seen_rules.allocator = p.allocator
    for attr in attrs {
        if attr.name != "diagnostic" {
            continue
        }
        if !attr.has_parens || len(attr.args) != 2 {
            add_error(p, attr.span, "invalid-attribute", "'@diagnostic' expects two arguments")
            continue
        }
        sev_name, sev_ident := expr_ident_name_for_parser(attr.args[0])
        if !sev_ident || !is_valid_diagnostic_severity(sev_name) {
            add_error(p, attr.args[0].span, "invalid-severity", "invalid diagnostic severity")
        }
        rule_name, rule_ok := expr_dotted_name(p, attr.args[1])
        if !rule_ok {
            add_error(p, attr.args[1].span, "invalid-attribute", "invalid diagnostic rule name")
            continue
        }
        for previous in seen_rules {
            if previous == rule_name {
                add_error(
                    p,
                    attr.span,
                    "duplicate-diagnostic",
                    "duplicate diagnostic rule '%s' in the same attribute list",
                    rule_name,
                )
                break
            }
        }
        append(&seen_rules, rule_name)
    }
}

expr_ident_name_for_parser :: proc(expr: ^Expr) -> (string, bool) {
    if expr == nil {
        return "", false
    }
    ident, is_ident := expr.kind.(Expr_Ident)
    if !is_ident || len(ident.ident.template_args) != 0 {
        return "", false
    }
    return ident.ident.name, true
}

@(private = "file")
parse_attributes :: proc(p: ^Parser) -> []Attribute {
    list: [dynamic]Attribute
    list.allocator = p.allocator

    for peek(p).kind == .At {
        start_pos := p.pos
        at_tok := advance(p)
        name_tok, ok := expect_word(p, "after '@'")
        if !ok {
            if p.pos == start_pos {
                advance(p)
            }
            break
        }
        args: []^Expr
        end_span := name_tok.span
        has_parens := false
        if peek(p).kind == .LParen {
            call_args, close, args_ok := parse_argument_list(p)
            if !args_ok {
                break
            }
            args = call_args
            end_span = close.span
            has_parens = true
        }
        append(&list, Attribute {
            name       = name_tok.text,
            name_span  = name_tok.span,
            args       = args,
            has_parens = has_parens,
            span       = d.span_join(at_tok.span, end_span),
        })
    }
    attrs := list[:]
    validate_diagnostic_attributes(p, attrs)
    return attrs
}

// -----------------------------------------------------------------------------
// Global declarations
// -----------------------------------------------------------------------------

@(private = "file")
parse_global_decl :: proc(p: ^Parser) -> ^Decl {
    attrs := parse_attributes(p)
    tok := peek(p)
    #partial switch tok.kind {
    case .Kw_Struct:
        return parse_struct_decl(p, attrs)
    case .Kw_Alias:
        return parse_alias_decl(p, attrs)
    case .Kw_Const:
        return parse_const_decl(p, attrs)
    case .Kw_Override:
        return parse_override_decl(p, attrs)
    case .Kw_Var:
        return parse_var_decl(p, attrs)
    case .Kw_Fn:
        return parse_fn_decl(p, attrs)
    case .Kw_Const_Assert:
        return parse_const_assert_decl(p, attrs)
    case:
        add_error(
            p,
            tok.span,
            "unexpected-token",
            "expected global declaration, found %s",
            describe_token(tok),
        )
        return nil
    }
}

@(private = "file")
parse_struct_decl :: proc(p: ^Parser, attrs: []Attribute) -> ^Decl {
    kw := advance(p) // struct
    name, name_ok := expect_ident(p, "after 'struct'")
    if !name_ok {
        return nil
    }
    if _, ok := expect_token(p, .LBrace, "after struct name"); !ok {
        return nil
    }

    members: [dynamic]Struct_Member
    members.allocator = p.allocator

    for !at(p, .RBrace) && !at(p, .Eof) {
        start_pos := p.pos
        member_attrs := parse_attributes(p)
        member_name, mname_ok := expect_ident(p, "for struct member name")
        if !mname_ok {
            synchronize_struct_member(p)
            if p.pos == start_pos {
                advance(p)
            }
            continue
        }
        if _, ok := expect_token(p, .Colon, "after struct member name"); !ok {
            synchronize_struct_member(p)
            continue
        }
        ty := parse_type_spec(p)
        if ty == nil {
            synchronize_struct_member(p)
            continue
        }
        append(&members, Struct_Member {
            name  = member_name,
            attrs = member_attrs,
            ty    = ty,
            span  = d.span_join(member_name.span, ty.span),
        })
        if _, comma := eat(p, .Comma); comma {
            continue
        }
        if at(p, .RBrace) {
            break
        }
        add_error(
            p,
            peek(p).span,
            "expected-token",
            "expected ',' or '}' after struct member, found %s",
            describe_token(peek(p)),
        )
        synchronize_struct_member(p)
    }

    close, close_ok := expect_token(p, .RBrace, "to close struct")
    span := d.span_join(kw.span, close_ok ? close.span : peek(p).span)
    return alloc_decl(p, span, attrs, Decl_Struct{name = name, members = members[:]})
}

@(private = "file")
parse_alias_decl :: proc(p: ^Parser, attrs: []Attribute) -> ^Decl {
    kw := advance(p) // alias
    name, ok := expect_ident(p, "after 'alias'")
    if !ok {
        return nil
    }
    if _, assign_ok := expect_token(p, .Assign, "after alias name"); !assign_ok {
        return nil
    }
    ty := parse_type_spec(p)
    if ty == nil {
        return nil
    }
    semi, semi_ok := expect_token(p, .Semicolon, "after alias declaration")
    if !semi_ok {
        return nil
    }
    return alloc_decl(
        p,
        d.span_join(kw.span, semi.span),
        attrs,
        Decl_Type_Alias{name = name, ty = ty},
    )
}

@(private = "file")
parse_const_decl :: proc(p: ^Parser, attrs: []Attribute) -> ^Decl {
    kw := advance(p) // const
    name, ok := expect_ident(p, "after 'const'")
    if !ok {
        return nil
    }
    ty: ^Expr
    if _, colon := eat(p, .Colon); colon {
        ty = parse_type_spec(p)
        if ty == nil {
            return nil
        }
    }
    if _, assign_ok := expect_token(p, .Assign, "after const name"); !assign_ok {
        return nil
    }
    init := parse_expression(p)
    if init == nil {
        return nil
    }
    semi, semi_ok := expect_token(p, .Semicolon, "after const declaration")
    if !semi_ok {
        return nil
    }
    return alloc_decl(
        p,
        d.span_join(kw.span, semi.span),
        attrs,
        Decl_Const{name = name, ty = ty, init = init},
    )
}

@(private = "file")
parse_override_decl :: proc(p: ^Parser, attrs: []Attribute) -> ^Decl {
    kw := advance(p) // override
    name, ok := expect_ident(p, "after 'override'")
    if !ok {
        return nil
    }
    ty: ^Expr
    if _, colon := eat(p, .Colon); colon {
        ty = parse_type_spec(p)
        if ty == nil {
            return nil
        }
    }
    init: ^Expr
    if _, assign := eat(p, .Assign); assign {
        init = parse_expression(p)
        if init == nil {
            return nil
        }
    }
    semi, semi_ok := expect_token(p, .Semicolon, "after override declaration")
    if !semi_ok {
        return nil
    }
    return alloc_decl(
        p,
        d.span_join(kw.span, semi.span),
        attrs,
        Decl_Override{name = name, ty = ty, init = init},
    )
}

@(private = "file")
parse_var_decl :: proc(p: ^Parser, attrs: []Attribute) -> ^Decl {
    kw := advance(p) // var
    template_args: []^Expr
    if at(p, .Template_Args_Start) {
        args, _, ok := parse_template_args(p)
        if !ok {
            return nil
        }
        template_args = args
    }
    name, ok := expect_ident(p, "after 'var'")
    if !ok {
        return nil
    }
    ty: ^Expr
    if _, colon := eat(p, .Colon); colon {
        ty = parse_type_spec(p)
        if ty == nil {
            return nil
        }
    }
    init: ^Expr
    if _, assign := eat(p, .Assign); assign {
        init = parse_expression(p)
        if init == nil {
            return nil
        }
    }
    semi, semi_ok := expect_token(p, .Semicolon, "after variable declaration")
    if !semi_ok {
        return nil
    }
    return alloc_decl(
        p,
        d.span_join(kw.span, semi.span),
        attrs,
        Decl_Var{name = name, template_args = template_args, ty = ty, init = init},
    )
}

@(private = "file")
parse_const_assert_decl :: proc(p: ^Parser, attrs: []Attribute) -> ^Decl {
    kw := advance(p) // const_assert
    expr := parse_expression(p)
    if expr == nil {
        return nil
    }
    semi, semi_ok := expect_token(p, .Semicolon, "after const_assert")
    if !semi_ok {
        return nil
    }
    return alloc_decl(p, d.span_join(kw.span, semi.span), attrs, Decl_Const_Assert{expr = expr})
}

@(private = "file")
parse_fn_decl :: proc(p: ^Parser, attrs: []Attribute) -> ^Decl {
    kw := advance(p) // fn
    name, name_ok := expect_ident(p, "after 'fn'")
    if !name_ok {
        return nil
    }
    if _, ok := expect_token(p, .LParen, "after function name"); !ok {
        return nil
    }

    params: [dynamic]Param
    params.allocator = p.allocator

    if !at(p, .RParen) {
        for {
            param_attrs := parse_attributes(p)
            param_name, name_ok2 := expect_ident(p, "for parameter name")
            if !name_ok2 {
                return nil
            }
            if _, ok := expect_token(p, .Colon, "after parameter name"); !ok {
                return nil
            }
            param_ty := parse_type_spec(p)
            if param_ty == nil {
                return nil
            }
            append(&params, Param {
                name  = param_name,
                attrs = param_attrs,
                ty    = param_ty,
                span  = d.span_join(param_name.span, param_ty.span),
            })
            if _, comma := eat(p, .Comma); comma {
                if at(p, .RParen) {
                    break
                }
                continue
            }
            break
        }
    }

    if _, ok := expect_token(p, .RParen, "after parameter list"); !ok {
        return nil
    }

    result: ^Function_Result
    if arrow, has_result := eat(p, .Arrow); has_result {
        result_attrs := parse_attributes(p)
        result_ty := parse_type_spec(p)
        if result_ty == nil {
            return nil
        }
        res := new(Function_Result, p.allocator)
        res^ = Function_Result {
            attrs = result_attrs,
            ty    = result_ty,
            span  = d.span_join(arrow.span, result_ty.span),
        }
        result = res
    }

    body := parse_block(p)
    if body == nil {
        return nil
    }
    return alloc_decl(
        p,
        d.span_join(kw.span, body.span),
        attrs,
        Decl_Function{name = name, params = params[:], result = result, body = body},
    )
}

// -----------------------------------------------------------------------------
// Type specifiers, template argument lists and call argument lists
// -----------------------------------------------------------------------------

@(private = "file")
parse_type_spec :: proc(p: ^Parser) -> ^Expr {
    tok := peek(p)
    if tok.kind != .Ident {
        add_error(p, tok.span, "expected-type", "expected type, found %s", describe_token(tok))
        return nil
    }
    return parse_ident_or_call(p, true)
}

@(private = "file")
parse_template_args :: proc(p: ^Parser) -> (args: []^Expr, span: d.Span, ok: bool) {
    open := advance(p) // Template_Args_Start
    if at(p, .Template_Args_End) {
        close := advance(p)
        add_error(p, open.span, "empty-template", "template argument list cannot be empty")
        return nil, d.span_join(open.span, close.span), false
    }

    list: [dynamic]^Expr
    list.allocator = p.allocator

    for {
        arg := parse_expression(p)
        if arg == nil {
            skip_until_template_end(p)
            return nil, open.span, false
        }
        append(&list, arg)
        if _, comma := eat(p, .Comma); comma {
            if at(p, .Template_Args_End) {
                break
            }
            continue
        }
        break
    }

    close, close_ok := expect_token(p, .Template_Args_End, "to close template argument list")
    if !close_ok {
        skip_until_template_end(p)
        return list[:], d.span_join(open.span, peek(p).span), false
    }
    return list[:], d.span_join(open.span, close.span), true
}

@(private = "file")
parse_argument_list :: proc(p: ^Parser) -> ([]^Expr, Token, bool) {
    open := advance(p) // LParen
    list: [dynamic]^Expr
    list.allocator = p.allocator

    if !at(p, .RParen) {
        for {
            arg := parse_expression(p)
            if arg == nil {
                // Recovery: consume until the closing ')' at this nesting level.
                nested := 0
                for !at(p, .Eof) {
                    if at(p, .LParen) {
                        nested += 1
                    } else if at(p, .RParen) {
                        if nested == 0 {
                            break
                        }
                        nested -= 1
                    }
                    advance(p)
                }
                return nil, open, false
            }
            append(&list, arg)
            if _, comma := eat(p, .Comma); comma {
                if at(p, .RParen) {
                    break
                }
                continue
            }
            break
        }
    }

    close, close_ok := expect_token(p, .RParen, "after argument list")
    return list[:], close, close_ok
}

// -----------------------------------------------------------------------------
// Statements
// -----------------------------------------------------------------------------

@(private = "file")
parse_block :: proc(p: ^Parser) -> ^Statement {
    open, open_ok := expect_token(p, .LBrace, "to start block")
    if !open_ok {
        return nil
    }

    stmts: [dynamic]^Statement
    stmts.allocator = p.allocator

    for !at(p, .RBrace) && !at(p, .Eof) {
        start_pos := p.pos
        stmt := parse_statement(p)
        if stmt != nil {
            append(&stmts, stmt)
        }
        if p.pos == start_pos {
            advance(p)
        }
    }

    close, close_ok := expect_token(p, .RBrace, "to close block")
    span := close_ok ? d.span_join(open.span, close.span) : d.span_join(open.span, peek(p).span)
    return alloc_stmt(p, span, Stmt_Block{stmts = stmts[:], span = span})
}

// Parses statement-level attributes and validates that only diagnostic
// attributes are used there.
@(private = "file")
parse_statement_attributes :: proc(p: ^Parser) -> []Attribute {
    attrs := parse_attributes(p)
    for attr in attrs {
        if attr.name != "diagnostic" {
            add_error(
                p,
                attr.span,
                "invalid-attribute",
                "attribute '@%s' is not allowed on a statement",
                attr.name,
            )
        }
    }
    return attrs
}

// Parses attributes that precede a statement block in compound statements
// (`if true @diagnostic(...) { ... }`). They are accepted and currently have
// no semantic effect in the IR.
@(private = "file")
parse_block_with_attrs :: proc(p: ^Parser) -> ^Statement {
    attrs: []Attribute
    if at(p, .At) {
        attrs = parse_statement_attributes(p)
    }
    block := parse_block(p)
    if block != nil && len(attrs) > 0 {
        if _, is_block := block.kind.(Stmt_Block); is_block {
            block.attrs = attrs
        }
    }
    return block
}

@(private = "file")
parse_statement :: proc(p: ^Parser) -> ^Statement {
    tok := peek(p)
    if !enter_depth(p, tok.span) {
        return nil
    }
    defer leave_depth(p)

    #partial switch tok.kind {
    case .LBrace:
        return parse_block(p)
    case .Semicolon:
        advance(p)
        return nil
    case .At:
        // Diagnostic attributes are allowed on compound statements and
        // control-flow statements. Other statement-level attributes or
        // locations (e.g. before var/let/const) are rejected.
        attrs := parse_statement_attributes(p)
        next := peek(p).kind
        #partial switch next {
        case .LBrace, .Kw_If, .Kw_Switch, .Kw_Loop, .Kw_While, .Kw_For:
            inner := parse_statement(p)
            if inner != nil && len(attrs) > 0 {
                if len(inner.attrs) == 0 {
                    inner.attrs = attrs
                } else {
                    combined := make([]Attribute, len(attrs) + len(inner.attrs), p.allocator)
                    copy(combined, attrs)
                    copy(combined[len(attrs):], inner.attrs)
                    inner.attrs = combined
                }
            }
            return inner
        case:
            add_error(
                p,
                tok.span,
                "invalid-attribute",
                "attributes are not allowed on this statement",
            )
            if next == .Kw_Var || next == .Kw_Let || next == .Kw_Const {
                synchronize_to_semicolon(p)
            }
            return nil
        }
    case .Kw_If:
        return parse_if_statement(p)
    case .Kw_Switch:
        return parse_switch_statement(p)
    case .Kw_Loop:
        return parse_loop_statement(p)
    case .Kw_Continuing:
        kw := advance(p)
        add_error(
            p,
            kw.span,
            "invalid-continuing",
            "'continuing' is only valid in a 'loop' statement",
        )
        if at(p, .LBrace) {
            _ = parse_block(p)
        }
        return nil
    case .Kw_While:
        return parse_while_statement(p)
    case .Kw_For:
        return parse_for_statement(p)
    case .Kw_Break:
        break_tok := advance(p)
        if at(p, .Kw_If) {
            advance(p) // if
            _ = parse_expression(p)
            add_error(
                p,
                d.span_join(break_tok.span, peek(p).span),
                "invalid-break-if",
                "'break if' is only valid in a 'continuing' block",
            )
            semi, _ := expect_token(p, .Semicolon, "after 'break if'")
            return alloc_stmt(p, d.span_join(break_tok.span, semi.span), Stmt_Break{})
        }
        semi, semi_ok := expect_token(p, .Semicolon, "after 'break'")
        if !semi_ok {
            synchronize_to_semicolon(p)
        }
        return alloc_stmt(p, d.span_join(break_tok.span, semi.span), Stmt_Break{})
    case .Kw_Continue:
        kw := advance(p)
        semi, semi_ok := expect_token(p, .Semicolon, "after 'continue'")
        if !semi_ok {
            synchronize_to_semicolon(p)
        }
        return alloc_stmt(p, d.span_join(kw.span, semi.span), Stmt_Continue{})
    case .Kw_Discard:
        kw := advance(p)
        semi, semi_ok := expect_token(p, .Semicolon, "after 'discard'")
        if !semi_ok {
            synchronize_to_semicolon(p)
        }
        return alloc_stmt(p, d.span_join(kw.span, semi.span), Stmt_Discard{})
    case .Kw_Return:
        kw := advance(p)
        value: ^Expr
        if !at(p, .Semicolon) {
            value = parse_expression(p)
            if value == nil {
                synchronize_to_semicolon(p)
                return nil
            }
        }
        semi, semi_ok := expect_token(p, .Semicolon, "after 'return'")
        if !semi_ok {
            synchronize_to_semicolon(p)
        }
        return alloc_stmt(p, d.span_join(kw.span, semi.span), Stmt_Return{value = value})
    case .Kw_Const_Assert:
        kw := advance(p)
        expr := parse_expression(p)
        if expr == nil {
            synchronize_to_semicolon(p)
            return nil
        }
        semi, semi_ok := expect_token(p, .Semicolon, "after const_assert")
        if !semi_ok {
            synchronize_to_semicolon(p)
        }
        return alloc_stmt(p, d.span_join(kw.span, semi.span), Stmt_Const_Assert{expr = expr})
    case:
        stmt := parse_simple_statement(p, true)
        if stmt == nil {
            synchronize_to_semicolon(p)
            return nil
        }
        semi, semi_ok := expect_token(p, .Semicolon, "after statement")
        if semi_ok {
            stmt.span = d.span_join(stmt.span, semi.span)
        } else {
            synchronize_to_semicolon(p)
        }
        return stmt
    }
}

@(private = "file")
parse_if_statement :: proc(p: ^Parser) -> ^Statement {
    kw := advance(p) // if
    condition := parse_expression(p)
    if condition == nil {
        return nil
    }
    accept := parse_block_with_attrs(p)
    if accept == nil {
        return nil
    }
    reject: ^Statement
    if _, has_else := eat(p, .Kw_Else); has_else {
        if at(p, .Kw_If) {
            reject = parse_if_statement(p)
        } else {
            reject = parse_block_with_attrs(p)
        }
        if reject == nil {
            return nil
        }
    }
    span := reject != nil ? d.span_join(kw.span, reject.span) : d.span_join(kw.span, accept.span)
    return alloc_stmt(p, span, Stmt_If{condition = condition, accept = accept, reject = reject})
}

@(private = "file")
parse_while_statement :: proc(p: ^Parser) -> ^Statement {
    kw := advance(p) // while
    condition := parse_expression(p)
    if condition == nil {
        return nil
    }
    body := parse_block_with_attrs(p)
    if body == nil {
        return nil
    }
    return alloc_stmt(
        p,
        d.span_join(kw.span, body.span),
        Stmt_While{condition = condition, body = body},
    )
}

@(private = "file")
parse_loop_statement :: proc(p: ^Parser) -> ^Statement {
    kw := advance(p) // loop
    body_attrs: []Attribute
    if at(p, .At) {
        body_attrs = parse_statement_attributes(p)
    }
    open, open_ok := expect_token(p, .LBrace, "to start loop body")
    if !open_ok {
        return nil
    }

    stmts: [dynamic]^Statement
    stmts.allocator = p.allocator
    continuing: ^Statement
    break_if: ^Expr

    for !at(p, .RBrace) && !at(p, .Eof) {
        if at(p, .Kw_Continuing) {
            continuing_block, has_break_if := parse_continuing_block(p)
            if continuing_block != nil {
                continuing = continuing_block
            }
            break_if = has_break_if
            break
        }
        start_pos := p.pos
        stmt := parse_statement(p)
        if stmt != nil {
            append(&stmts, stmt)
        }
        if p.pos == start_pos {
            advance(p)
        }
    }

    close, close_ok := expect_token(p, .RBrace, "to close loop body")
    body_span :=
        close_ok ? d.span_join(open.span, close.span) : d.span_join(open.span, peek(p).span)
    body := alloc_stmt(p, body_span, Stmt_Block{stmts = stmts[:], span = body_span})
    body.attrs = body_attrs
    span := close_ok ? d.span_join(kw.span, close.span) : d.span_join(kw.span, peek(p).span)
    return alloc_stmt(
        p,
        span,
        Stmt_Loop{body = body, continuing = continuing, break_if = break_if},
    )
}

// Parses `continuing { ... }` and an optional trailing `break if <expr>;`
// inside it. The closing brace of the continuing block is consumed.
@(private = "file")
parse_continuing_block :: proc(p: ^Parser) -> (block: ^Statement, break_if: ^Expr) {
    cont_tok := advance(p) // continuing
    block_attrs: []Attribute
    if at(p, .At) {
        block_attrs = parse_statement_attributes(p)
    }
    _, open_ok := expect_token(p, .LBrace, "to start continuing block")
    if !open_ok {
        return nil, nil
    }

    stmts: [dynamic]^Statement
    stmts.allocator = p.allocator

    for !at(p, .RBrace) && !at(p, .Eof) {
        if at(p, .Kw_Break) && peek_n(p, 1).kind == .Kw_If {
            advance(p) // break
            advance(p) // if
            break_if = parse_expression(p)
            if break_if == nil {
                break
            }
            if _, ok := expect_token(p, .Semicolon, "after 'break if' condition"); !ok {
                synchronize_to_semicolon(p)
            }
            break
        }
        start_pos := p.pos
        stmt := parse_statement(p)
        if stmt != nil {
            append(&stmts, stmt)
        }
        if p.pos == start_pos {
            advance(p)
        }
    }

    close, close_ok := expect_token(p, .RBrace, "to close continuing block")
    span :=
        close_ok ? d.span_join(cont_tok.span, close.span) : d.span_join(cont_tok.span, peek(p).span)
    block = alloc_stmt(p, span, Stmt_Block{stmts = stmts[:], span = span})
    block.attrs = block_attrs
    return block, break_if
}

@(private = "file")
parse_for_statement :: proc(p: ^Parser) -> ^Statement {
    kw := advance(p) // for
    if _, ok := expect_token(p, .LParen, "after 'for'"); !ok {
        return nil
    }

    init: ^Statement
    if !at(p, .Semicolon) {
        init = parse_simple_statement(p, true)
        if init == nil {
            synchronize_to_semicolon(p)
            return nil
        }
    }
    if _, ok := expect_token(p, .Semicolon, "after for-loop initializer"); !ok {
        return nil
    }

    condition: ^Expr
    if !at(p, .Semicolon) {
        condition = parse_expression(p)
        if condition == nil {
            synchronize_to_semicolon(p)
            return nil
        }
    }
    if _, ok := expect_token(p, .Semicolon, "after for-loop condition"); !ok {
        return nil
    }

    update: ^Statement
    if !at(p, .RParen) {
        update = parse_simple_statement(p, false)
        if update == nil {
            return nil
        }
    }
    if _, ok := expect_token(p, .RParen, "after for-loop update"); !ok {
        return nil
    }

    body := parse_block_with_attrs(p)
    if body == nil {
        return nil
    }
    return alloc_stmt(
        p,
        d.span_join(kw.span, body.span),
        Stmt_For{init = init, condition = condition, update = update, body = body},
    )
}

@(private = "file")
parse_switch_statement :: proc(p: ^Parser) -> ^Statement {
    kw := advance(p) // switch
    selector := parse_expression(p)
    if selector == nil {
        return nil
    }
    switch_body_attrs: []Attribute
    if at(p, .At) {
        switch_body_attrs = parse_statement_attributes(p)
    }
    if _, ok := expect_token(p, .LBrace, "to start switch body"); !ok {
        return nil
    }

    cases: [dynamic]Switch_Case
    cases.allocator = p.allocator

    for !at(p, .RBrace) && !at(p, .Eof) {
        start_pos := p.pos
        tok := peek(p)
        if tok.kind == .Kw_Case {
            case_tok := advance(p)
            selectors: [dynamic]^Expr
            selectors.allocator = p.allocator
            includes_default := false
            for {
                if at(p, .Kw_Default) {
                    advance(p)
                    includes_default = true
                } else {
                    expr := parse_expression(p)
                    if expr == nil {
                        break
                    }
                    append(&selectors, expr)
                }
                if _, comma := eat(p, .Comma); comma {
                    if at(p, .Colon) || at(p, .LBrace) {
                        break
                    }
                    continue
                }
                break
            }
            if len(selectors) == 0 && !includes_default {
                synchronize_switch_clause(p)
                if p.pos == start_pos {
                    advance(p)
                }
                continue
            }
            _, _ = eat(p, .Colon)
            body := parse_block_with_attrs(p)
            if body == nil {
                synchronize_switch_clause(p)
                if p.pos == start_pos {
                    advance(p)
                }
                continue
            }
            append(&cases, Switch_Case {
                includes_default = includes_default,
                selectors        = selectors[:],
                body             = body,
                span             = d.span_join(case_tok.span, body.span),
            })
        } else if tok.kind == .Kw_Default {
            default_tok := advance(p)
            _, _ = eat(p, .Colon)
            body := parse_block_with_attrs(p)
            if body == nil {
                synchronize_switch_clause(p)
                if p.pos == start_pos {
                    advance(p)
                }
                continue
            }
            append(&cases, Switch_Case {
                is_default = true,
                body       = body,
                span       = d.span_join(default_tok.span, body.span),
            })
        } else {
            add_error(
                p,
                tok.span,
                "unexpected-token",
                "expected 'case', 'default' or '}', found %s",
                describe_token(tok),
            )
            advance(p)
        }
    }

    close, close_ok := expect_token(p, .RBrace, "to close switch body")
    span := close_ok ? d.span_join(kw.span, close.span) : d.span_join(kw.span, peek(p).span)
    sw := alloc_stmt(p, span, Stmt_Switch{selector = selector, cases = cases[:]})
    sw.attrs = switch_body_attrs
    return sw
}

@(private = "file")
synchronize_switch_clause :: proc(p: ^Parser) {
    // Skip to the next `case`, `default` or the closing `}` at this level.
    nested := 0
    for !at(p, .Eof) {
        #partial switch peek(p).kind {
        case .LBrace:
            nested += 1
            advance(p)
        case .RBrace:
            if nested == 0 {
                return
            }
            nested -= 1
            advance(p)
        case .Kw_Case, .Kw_Default:
            if nested == 0 {
                return
            }
            advance(p)
        case:
            advance(p)
        }
    }
}

@(private = "file")
parse_local_decl_statement :: proc(p: ^Parser) -> ^Statement {
    kw := advance(p)
    decl_kind: Local_Decl_Kind
    #partial switch kw.kind {
    case .Kw_Var:
        decl_kind = .Var
    case .Kw_Let:
        decl_kind = .Let
    case .Kw_Const:
        decl_kind = .Const
    }

    template_args: []^Expr
    if decl_kind == .Var && at(p, .Template_Args_Start) {
        args, _, ok := parse_template_args(p)
        if !ok {
            return nil
        }
        template_args = args
    }

    name, name_ok := expect_ident(p, "in local declaration")
    if !name_ok {
        return nil
    }

    ty: ^Expr
    if _, colon := eat(p, .Colon); colon {
        ty = parse_type_spec(p)
        if ty == nil {
            return nil
        }
    }

    init: ^Expr
    if decl_kind == .Var {
        if _, assign := eat(p, .Assign); assign {
            init = parse_expression(p)
            if init == nil {
                return nil
            }
        }
    } else {
        if _, ok := expect_token(p, .Assign, "in local declaration"); !ok {
            return nil
        }
        init = parse_expression(p)
        if init == nil {
            return nil
        }
    }

    end_span := init != nil ? init.span : name.span
    return alloc_stmt(p, d.span_join(kw.span, end_span), Stmt_Local_Decl {
        decl_kind     = decl_kind,
        template_args = template_args,
        name          = name,
        ty            = ty,
        init          = init,
    })
}

@(private = "file")
compound_assign_op :: proc(kind: Token_Kind) -> (op: Binary_Op, ok: bool) {
    #partial switch kind {
    case .Plus_Assign:
        return .Add, true
    case .Minus_Assign:
        return .Sub, true
    case .Star_Assign:
        return .Mul, true
    case .Slash_Assign:
        return .Div, true
    case .Percent_Assign:
        return .Rem, true
    case .Amp_Assign:
        return .And, true
    case .Pipe_Assign:
        return .Or, true
    case .Caret_Assign:
        return .Xor, true
    case .Shift_Left_Assign:
        return .Shift_Left, true
    case .Shift_Right_Assign:
        return .Shift_Right, true
    }
    return {}, false
}

// Parses a local declaration, assignment, increment/decrement, function call
// or phony assignment without consuming a terminating semicolon. Used for
// statements (the caller consumes ';') and for the for-loop header.
@(private = "file")
parse_simple_statement :: proc(p: ^Parser, allow_decl: bool) -> ^Statement {
    tok := peek(p)
    if allow_decl && (tok.kind == .Kw_Var || tok.kind == .Kw_Let || tok.kind == .Kw_Const) {
        return parse_local_decl_statement(p)
    }

    start_pos := p.pos
    lhs := parse_expression(p)
    if lhs == nil {
        return nil
    }

    next := peek(p)
    if next.kind == .Assign {
        // Phony assignment: `_ = expr;`
        if tok.kind == .Ident {
            if ident_expr, is_ident := lhs.kind.(Expr_Ident);
               is_ident && ident_expr.ident.name == "_" {
                advance(p) // =
                value := parse_expression(p)
                if value == nil {
                    return nil
                }
                return alloc_stmt(p, d.span_join(lhs.span, value.span), Stmt_Phony{expr = value})
            }
        }
        advance(p) // =
        value := parse_expression(p)
        if value == nil {
            return nil
        }
        return alloc_stmt(
            p,
            d.span_join(lhs.span, value.span),
            Stmt_Assign{target = lhs, op = nil, value = value},
        )
    }

    if op, is_compound := compound_assign_op(next.kind); is_compound {
        advance(p)
        value := parse_expression(p)
        if value == nil {
            return nil
        }
        return alloc_stmt(
            p,
            d.span_join(lhs.span, value.span),
            Stmt_Assign{target = lhs, op = op, value = value},
        )
    }

    if next.kind == .Increment || next.kind == .Decrement {
        op_tok := advance(p)
        return alloc_stmt(
            p,
            d.span_join(lhs.span, op_tok.span),
            Stmt_Inc_Dec{target = lhs, increment = next.kind == .Increment},
        )
    }

    if p.pos == start_pos {
        // Defense in depth: never loop without progress.
        advance(p)
    }
    return alloc_stmt(p, lhs.span, Stmt_Expr{expr = lhs})
}

// -----------------------------------------------------------------------------
// Expressions
// -----------------------------------------------------------------------------

@(private = "file")
binary_precedence :: proc(kind: Token_Kind) -> (op: Binary_Op, precedence: int, ok: bool) {
    #partial switch kind {
    case .Logical_Or:
        return .Logical_Or, 1, true
    case .Logical_And:
        return .Logical_And, 2, true
    case .Pipe:
        return .Or, 3, true
    case .Caret:
        return .Xor, 4, true
    case .Amp:
        return .And, 5, true
    case .Equal_Equal:
        return .Equal, 6, true
    case .Not_Equal:
        return .Not_Equal, 6, true
    case .Less:
        return .Less, 7, true
    case .Greater:
        return .Greater, 7, true
    case .Less_Equal:
        return .Less_Equal, 7, true
    case .Greater_Equal:
        return .Greater_Equal, 7, true
    case .Shift_Left:
        return .Shift_Left, 8, true
    case .Shift_Right:
        return .Shift_Right, 8, true
    case .Plus:
        return .Add, 9, true
    case .Minus:
        return .Sub, 9, true
    case .Star:
        return .Mul, 10, true
    case .Slash:
        return .Div, 10, true
    case .Percent:
        return .Rem, 10, true
    }
    return {}, 0, false
}

@(private = "file")
parse_expression :: proc(p: ^Parser) -> ^Expr {
    return parse_binary(p, 1)
}

binary_group_can_precede_without_parens :: proc(first, second: Binary_Op) -> bool {
    Multiplicative :: 1 << 0
    Additive       :: 1 << 1
    Shift          :: 1 << 2
    Relational     :: 1 << 3
    Binary_And     :: 1 << 4
    Binary_Xor     :: 1 << 5
    Binary_Or      :: 1 << 6
    Logical        :: 1 << 7

    group :: proc(op: Binary_Op) -> int {
        #partial switch op {
        case .Mul, .Div, .Rem:
            return Multiplicative
        case .Add, .Sub:
            return Additive
        case .Shift_Left, .Shift_Right:
            return Shift
        case .Equal, .Not_Equal, .Less, .Less_Equal, .Greater, .Greater_Equal:
            return Relational
        case .And:
            return Binary_And
        case .Xor:
            return Binary_Xor
        case .Or:
            return Binary_Or
        case .Logical_And, .Logical_Or:
            return Logical
        }
        return 0
    }

    g1 := group(first)
    g2 := group(second)
    if g1 == Logical && g2 == Logical {
        return first == second
    }
    allowed: int
    switch g1 {
    case Multiplicative:
        allowed = Multiplicative | Additive | Relational
    case Additive:
        allowed = Multiplicative | Additive | Relational
    case Shift:
        allowed = Relational | Logical
    case Relational:
        allowed = Multiplicative | Additive | Shift | Logical
    case Binary_And:
        allowed = Binary_And
    case Binary_Xor:
        allowed = Binary_Xor
    case Binary_Or:
        allowed = Binary_Or
    case Logical:
        allowed = Relational
    }
    return (allowed & g2) != 0
}

@(private = "file")
parse_binary :: proc(p: ^Parser, min_precedence: int) -> ^Expr {
    left := parse_unary(p)
    if left == nil {
        return nil
    }
    for {
        op, precedence, ok := binary_precedence(peek(p).kind)
        if !ok || precedence < min_precedence {
            break
        }
        advance(p)
        right := parse_binary(p, precedence + 1)
        if right == nil {
            return nil
        }
        expr_span := d.span_join(left.span, right.span)
        if left_bin, is_bin := left.kind.(Expr_Binary); is_bin && !left.parenthesized {
            if !binary_group_can_precede_without_parens(left_bin.op, op) {
                add_error(
                    p,
                    expr_span,
                    "invalid-precedence",
                    "binary operators of these kinds require parentheses",
                )
            }
        }
        if right_bin, is_bin := right.kind.(Expr_Binary); is_bin && !right.parenthesized {
            if !binary_group_can_precede_without_parens(op, right_bin.op) {
                add_error(
                    p,
                    expr_span,
                    "invalid-precedence",
                    "binary operators of these kinds require parentheses",
                )
            }
        }
        next_left := alloc_expr(p, expr_span, Expr_Binary{op = op, left = left, right = right})
        left = next_left
    }
    return left
}

@(private = "file")
parse_unary :: proc(p: ^Parser) -> ^Expr {
    tok := peek(p)
    op: Unary_Op
    is_unary := true
    #partial switch tok.kind {
    case .Minus:
        op = .Negate
    case .Bang:
        op = .Not
    case .Tilde:
        op = .Bitwise_Not
    case .Star:
        op = .Deref
    case .Amp:
        op = .Addr_Of
    case:
        is_unary = false
    }
    if is_unary {
        advance(p)
        if !enter_depth(p, tok.span) {
            return nil
        }
        defer leave_depth(p)
        operand := parse_unary(p)
        if operand == nil {
            return nil
        }
        return alloc_expr(
            p,
            d.span_join(tok.span, operand.span),
            Expr_Unary{op = op, operand = operand},
        )
    }
    return parse_postfix(p)
}

@(private = "file")
parse_postfix :: proc(p: ^Parser) -> ^Expr {
    expr := parse_primary(p)
    if expr == nil {
        return nil
    }
    for {
        tok := peek(p)
        if tok.kind == .LBracket {
            advance(p)
            index := parse_expression(p)
            if index == nil {
                return nil
            }
            close, close_ok := expect_token(p, .RBracket, "after index expression")
            if !close_ok {
                return nil
            }
            expr = alloc_expr(
                p,
                d.span_join(expr.span, close.span),
                Expr_Index{base = expr, index = index},
            )
            continue
        }
        if tok.kind == .Period {
            advance(p)
            field, field_ok := expect_ident(p, "after '.'")
            if !field_ok {
                return nil
            }
            expr = alloc_expr(
                p,
                d.span_join(expr.span, field.span),
                Expr_Member{base = expr, field = field},
            )
            continue
        }
        break
    }
    return expr
}

@(private = "file")
parse_primary :: proc(p: ^Parser) -> ^Expr {
    tok := peek(p)
    #partial switch tok.kind {
    case .Int_Literal:
        advance(p)
        return alloc_expr(p, tok.span, Expr_Literal {
            int_value   = tok.int_value,
            number_kind = tok.number_kind,
        })
    case .Float_Literal:
        advance(p)
        return alloc_expr(p, tok.span, Expr_Literal {
            is_float    = true,
            float_value = tok.float_value,
            number_kind = tok.number_kind,
        })
    case .Kw_True, .Kw_False:
        advance(p)
        return alloc_expr(p, tok.span, Expr_Literal {
            is_bool    = true,
            bool_value = tok.kind == .Kw_True,
        })
    case .String_Literal:
        advance(p)
        return alloc_expr(p, tok.span, Expr_Literal {
            is_string    = true,
            string_value = tok.text,
        })
    case .LParen:
        advance(p)
        if !enter_depth(p, tok.span) {
            return nil
        }
        defer leave_depth(p)
        inner := parse_expression(p)
        if inner == nil {
            return nil
        }
        _, _ = expect_token(p, .RParen, "after parenthesized expression")
        inner.parenthesized = true
        return inner
    case .Ident:
        return parse_ident_or_call(p, false)
    case .Reserved:
        add_error(
            p,
            tok.span,
            "reserved-word",
            "'%s' is a reserved word and cannot be used as an identifier",
            tok.text,
        )
        advance(p)
        return nil
    case .Invalid:
        // The lexer already reported the problem; consume the token so the
        // parser can keep going.
        advance(p)
        return nil
    case:
        add_error(
            p,
            tok.span,
            "unexpected-token",
            "expected expression, found %s",
            describe_token(tok),
        )
        return nil
    }
}

@(private = "file")
parse_ident_or_call :: proc(p: ^Parser, type_only: bool) -> ^Expr {
    name_tok := advance(p) // Ident
    ident := Ident_Template {
        name      = name_tok.text,
        name_span = name_tok.span,
        span      = name_tok.span,
    }

    if at(p, .Template_Args_Start) {
        args, template_span, ok := parse_template_args(p)
        if !ok {
            return nil
        }
        ident.template_args = args
        ident.span = d.Span {
            offset = name_tok.span.offset,
            length = d.span_end(template_span) - name_tok.span.offset,
        }
    }

    if !type_only && at(p, .LParen) {
        args, close, args_ok := parse_argument_list(p)
        if !args_ok {
            return nil
        }
        return alloc_expr(
            p,
            d.span_join(ident.span, close.span),
            Expr_Call{callee = ident, args = args},
        )
    }

    return alloc_expr(p, ident.span, Expr_Ident{ident = ident})
}
