#+build !js
package shader
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"


@(private = "file")
tokens_debug :: proc(tokens: []Wgsl_Token) -> string {
    sb := strings.builder_make()
    defer strings.builder_destroy(&sb)
    for tok, i in tokens {
        if i > 0 {
            strings.write_string(&sb, " ")
        }
        fmt.sbprintf(&sb, "%v(%s)", tok.kind, tok.text)
    }
    return strings.clone(strings.to_string(sb))
}

@(private = "file")
expect_kinds :: proc(
    t: ^testing.T,
    tokens: []Wgsl_Token,
    expected: []Wgsl_Token_Kind,
    loc := #caller_location,
) {
    if len(tokens) != len(expected) + 1 || tokens[len(tokens) - 1].kind != .Eof {
        testing.expectf(
            t,
            false,
            "expected %d tokens plus EOF, got %s",
            len(expected),
            tokens_debug(tokens),
            loc = loc,
        )
        return
    }
    for i in 0 ..< len(expected) {
        if tokens[i].kind != expected[i] {
            testing.expectf(
                t,
                false,
                "token %d: expected %v, got %v (tokens: %s)",
                i,
                expected[i],
                tokens[i].kind,
                tokens_debug(tokens),
                loc = loc,
            )
            return
        }
    }
}

@(test)
test_lex_words_and_punctuation :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)

    src := "fn main() -> vec4<f32> { let x = 1; return vec4<f32>(1.0); }"
    tokens, diags := wgsl_lex(src, allocator)
    testing.expect_value(t, len(diags), 0)

    expect_kinds(t, tokens, {
        .Kw_Fn,
        .Wgsl_Ident,
        .LParen,
        .RParen,
        .Arrow,
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Template_Args_End,
        .LBrace,
        .Kw_Let,
        .Wgsl_Ident,
        .Assign,
        .Int_Literal,
        .Semicolon,
        .Kw_Return,
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Template_Args_End,
        .LParen,
        .Float_Literal,
        .RParen,
        .Semicolon,
        .RBrace,
    })
    testing.expect_value(t, tokens[1].text, "main")
    testing.expect_value(t, tokens[3].text, ")")
}

@(test)
test_lex_keywords_and_reserved :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)

    src := "alias break case const const_assert continue continuing default diagnostic discard else enable false fn for if let loop override requires return struct switch true var while"
    tokens, diags := wgsl_lex(src, allocator)
    testing.expect_value(t, len(diags), 0)
    expect_kinds(t, tokens, {
        .Kw_Alias,
        .Kw_Break,
        .Kw_Case,
        .Kw_Const,
        .Kw_Const_Assert,
        .Kw_Continue,
        .Kw_Continuing,
        .Kw_Default,
        .Kw_Diagnostic,
        .Kw_Discard,
        .Kw_Else,
        .Kw_Enable,
        .Kw_False,
        .Kw_Fn,
        .Kw_For,
        .Kw_If,
        .Kw_Let,
        .Kw_Loop,
        .Kw_Override,
        .Kw_Requires,
        .Kw_Return,
        .Kw_Struct,
        .Kw_Switch,
        .Kw_True,
        .Kw_Var,
        .Kw_While,
    })

    reserved_src := "NULL Self abstract active alignas fallthrough mod wgsl"
    rtokens, rdiags := wgsl_lex(reserved_src, allocator)
    testing.expect_value(t, len(rdiags), 0)
    expect_kinds(t, rtokens, {
        .Reserved,
        .Reserved,
        .Reserved,
        .Reserved,
        .Reserved,
        .Reserved,
        .Reserved,
        .Reserved,
    })
}

@(test)
test_lex_numbers :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)

    src := "0 42 0x2a 1i 2u 3.5 4. .5 6e3 7.5e-2 8f 9h 0x1p4 0x1.8p1 0x1.8 0x1f 0x10u"
    tokens, diags := wgsl_lex(src, allocator)
    testing.expect_value(t, len(diags), 0)
    expect_kinds(t, tokens, {
        .Int_Literal,
        .Int_Literal,
        .Int_Literal,
        .Int_Literal,
        .Int_Literal,
        .Float_Literal,
        .Float_Literal,
        .Float_Literal,
        .Float_Literal,
        .Float_Literal,
        .Float_Literal,
        .Float_Literal,
        .Float_Literal,
        .Float_Literal,
        .Float_Literal,
        .Int_Literal,
        .Int_Literal,
    })

    testing.expect_value(t, tokens[0].number_kind, Wgsl_Number_Kind.Abstract_Int)
    testing.expect_value(t, tokens[0].int_value, u64(0))
    testing.expect_value(t, tokens[1].int_value, u64(42))
    testing.expect_value(t, tokens[2].int_value, u64(42))
    testing.expect_value(t, tokens[3].number_kind, Wgsl_Number_Kind.I32)
    testing.expect_value(t, tokens[4].number_kind, Wgsl_Number_Kind.U32)
    testing.expect_value(t, tokens[5].number_kind, Wgsl_Number_Kind.Abstract_Float)
    testing.expect_value(t, tokens[5].float_value, f64(3.5))
    testing.expect_value(t, tokens[6].float_value, f64(4.0))
    testing.expect_value(t, tokens[7].float_value, f64(0.5))
    testing.expect_value(t, tokens[8].float_value, f64(6000.0))
    testing.expect_value(t, tokens[9].float_value, f64(0.075))
    testing.expect_value(t, tokens[10].number_kind, Wgsl_Number_Kind.F32)
    testing.expect_value(t, tokens[11].number_kind, Wgsl_Number_Kind.F16)
    testing.expect_value(t, tokens[12].float_value, f64(16.0))
    testing.expect_value(t, tokens[13].float_value, f64(3.0))
    testing.expect_value(t, tokens[14].float_value, f64(1.5))
    testing.expect_value(t, tokens[15].int_value, u64(0x1f))
    testing.expect_value(t, tokens[16].int_value, u64(16))
}

@(test)
test_lex_invalid_numbers :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)

    cases := [?]string {
        "0123",
        "1e",
        "1e+",
        "0x",
        "0x.",
        "0x1p",
        "0x1p+",
        "99999999999999999999999999",
    }
    for src in cases {
        tokens, diags := wgsl_lex(src, allocator)
        ok := len(diags) > 0 && (tokens[0].kind == .Invalid || !tokens[0].number_ok)
        testing.expectf(t, ok, "expected invalid number for %q (diags: %d)", src, len(diags))
    }
}

@(test)
test_lex_comments :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)

    src := "// line comment\n/* outer /* nested */ still comment */ fn /* x */ main"
    tokens, diags := wgsl_lex(src, allocator)
    testing.expect_value(t, len(diags), 0)
    expect_kinds(t, tokens, {.Kw_Fn, .Wgsl_Ident})

    // Every WGSL line-break code point ends a line comment, including the
    // UTF-8 NEL and line/paragraph separators handled by the byte fast path.
    unicode_breaks :=
        "// a\u0085fn // b\u2028fn // c\u2029fn // d\vfn // e\f fn // f"
    break_tokens, break_diags := wgsl_lex(unicode_breaks, allocator)
    testing.expect_value(t, len(break_diags), 0)
    testing.expect_value(t, len(break_tokens), 6)
    for i in 0 ..< 5 {
        testing.expect_value(t, break_tokens[i].kind, .Kw_Fn)
    }
    testing.expect_value(t, break_tokens[5].kind, .Eof)

    bad := "fn main() { /* unterminated"
    btokens, bdiags := wgsl_lex(bad, allocator)
    testing.expect_value(t, len(bdiags), 1)
    testing.expect_value(t, bdiags[0].code, "unterminated-comment")
    testing.expect_value(t, btokens[len(btokens) - 2].kind, .Invalid)
    testing.expect_value(t, bdiags[0].span.offset, u32(12))
}

@(test)
test_lex_invalid_character :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)

    tokens, diags := wgsl_lex("let x = 1 $ 2;", allocator)
    testing.expect_value(t, len(diags), 1)
    testing.expect_value(t, diags[0].code, "invalid-character")
    testing.expect_value(t, tokens[4].kind, .Invalid)
    testing.expect_value(t, tokens[4].span.offset, u32(10))
}

@(test)
test_lex_template_discovery :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)

    // Nested templates split `>>` into two Template_Args_End tokens.
    tokens, diags := wgsl_lex("vec2<vec2<f32>>", allocator)
    testing.expect_value(t, len(diags), 0)
    expect_kinds(t, tokens, {
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Template_Args_End,
        .Template_Args_End,
    })

    // `array<vec3<f32>, 4>`.
    tokens2, _ := wgsl_lex("array<vec3<f32>, 4>", allocator)
    expect_kinds(t, tokens2, {
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Template_Args_End,
        .Comma,
        .Int_Literal,
        .Template_Args_End,
    })

    // `ptr<function, vec4<f32>>` and `ptr<function, f32>`.
    tokens3, _ := wgsl_lex("ptr<function, vec4<f32>>", allocator)
    expect_kinds(t, tokens3, {
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Comma,
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Template_Args_End,
        .Template_Args_End,
    })

    // Comparisons stay Less/Greater.
    tokens4, _ := wgsl_lex("a < b;", allocator)
    expect_kinds(t, tokens4, {.Wgsl_Ident, .Less, .Wgsl_Ident, .Semicolon})

    tokens5, _ := wgsl_lex("a >> b;", allocator)
    expect_kinds(t, tokens5, {.Wgsl_Ident, .Shift_Right, .Wgsl_Ident, .Semicolon})

    tokens6, _ := wgsl_lex("a < b && c > d;", allocator)
    expect_kinds(t, tokens6, {
        .Wgsl_Ident,
        .Less,
        .Wgsl_Ident,
        .Logical_And,
        .Wgsl_Ident,
        .Greater,
        .Wgsl_Ident,
        .Semicolon,
    })

    tokens7, _ := wgsl_lex("if (a < b) { }", allocator)
    expect_kinds(t, tokens7, {
        .Kw_If,
        .LParen,
        .Wgsl_Ident,
        .Less,
        .Wgsl_Ident,
        .RParen,
        .LBrace,
        .RBrace,
    })

    tokens8, _ := wgsl_lex("x = a < b;", allocator)
    expect_kinds(t, tokens8, {.Wgsl_Ident, .Assign, .Wgsl_Ident, .Less, .Wgsl_Ident, .Semicolon})

    // Template inside parentheses/arguments.
    tokens9, _ := wgsl_lex("f(vec2<i32>(1), g<f32>())", allocator)
    expect_kinds(t, tokens9, {
        .Wgsl_Ident,
        .LParen,
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Template_Args_End,
        .LParen,
        .Int_Literal,
        .RParen,
        .Comma,
        .Wgsl_Ident,
        .Template_Args_Start,
        .Wgsl_Ident,
        .Template_Args_End,
        .LParen,
        .RParen,
        .RParen,
    })
}

@(test)
test_lex_unicode_identifiers :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)

    src := "let αβ = 1; let Δx = αβ;"
    tokens, diags := wgsl_lex(src, allocator)
    testing.expect_value(t, len(diags), 0)
    expect_kinds(t, tokens, {
        .Kw_Let,
        .Wgsl_Ident,
        .Assign,
        .Int_Literal,
        .Semicolon,
        .Kw_Let,
        .Wgsl_Ident,
        .Assign,
        .Wgsl_Ident,
        .Semicolon,
    })
    testing.expect_value(t, tokens[1].text, "αβ")
    testing.expect_value(t, tokens[6].text, "Δx")
}

@(test)
test_lex_spans_and_diagnostics_format :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)

    src := "fn main() {\n    let x = 1e;\n}\n"
    tokens, diags := wgsl_lex(src, allocator)
    testing.expect_value(t, len(diags), 1)
    dv := diags[0]
    testing.expect_value(t, dv.span.offset, u32(24))
    line, col := line_col_for_test(src, dv.span.offset)
    testing.expect_value(t, line, u32(2))
    testing.expect_value(t, col, u32(13))
    _ = tokens

    sb := strings.builder_make(allocator)
    diag_write_diagnostic(&sb, src, "shader.wgsl", dv)
    text := strings.to_string(sb)
    testing.expect(t, strings.contains(text, "shader.wgsl:2:13: error:"))
    testing.expect(t, strings.contains(text, "let x = 1e;"))
}

@(private = "file")
line_col_for_test :: proc(src: string, offset: u32) -> (line, col: u32) {
    line, col = 1, 1
    for i := 0; i < int(offset) && i < len(src); i += 1 {
        if src[i] == '\n' {
            line += 1
            col = 1
        } else {
            col += 1
        }
    }
    return
}
